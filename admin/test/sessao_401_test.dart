import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:trato_admin/app.dart';
import 'package:trato_admin/componentes/base.dart';
import 'package:trato_admin/dados/api_http.dart';
import 'package:trato_admin/dados/modelos.dart';

import 'ajuda.dart';

/// 401 que encerra a sessão: o painel volta ao login, uma vez só.
const _aviso = 'Sua sessão acabou. Entre de novo.';

/// Servidor de mentira: [status] decide o que as rotas do painel respondem.
class _Servidor {
  int status = 200;
  int statusDoEu = 200;
  int statusDaSenha = 200;
  int logins = 0;

  /// Quando definido, as rotas do painel esperam esta liberação antes de responder 401.
  Completer<void>? segurar;
  final pedidos = <String>[];

  late final api = ApiAdminHttp(
    urlApi: 'http://api.teste',
    urlSupabase: 'http://supa.teste',
    chaveAnonSupabase: 'anon',
    cliente: MockClient(_responder),
  );

  http.Response _json(Object? corpo, int s) => http.Response.bytes(utf8.encode(jsonEncode(corpo)), s);

  Future<http.Response> _responder(http.Request r) async {
    pedidos.add('${r.url.path} ${r.headers['Authorization'] ?? ''}');
    if (r.url.path == '/auth/v1/token') {
      if (statusDaSenha != 200) return _json({'error': 'invalid_grant'}, statusDaSenha);
      return _json({'access_token': 't${++logins}'}, 200);
    }
    if (r.url.path.startsWith('/auth/v1/')) return _json({}, 401);
    if (r.url.path == '/v1/admin/eu') {
      return _json(statusDoEu == 200 ? {'id': 'u', 'papel': 'administrador'} : {'detail': 'x'}, statusDoEu);
    }
    final espera = segurar;
    if (espera != null) {
      await espera.future;
      return _json({'detail': 'expirado'}, 401);
    }
    if (status != 200) return _json({'detail': 'recusa $status'}, status);
    return _json({'itens': [], 'total': 0}, 200);
  }
}

Future<(_Servidor, List<int>)> _logado() async {
  final s = _Servidor();
  final quedas = <int>[];
  s.api.aoPerderSessao = () => quedas.add(1);
  await s.api.entrar('a@teste.local', 'senha-de-teste');
  return (s, quedas);
}

/// Deixa o aviso adiado (Timer zero) rodar.
Future<void> _girar() => Future<void>.delayed(const Duration(milliseconds: 5));

Future<Object?> _tentar(Future<Object?> chamada) async {
  try {
    await chamada;
    return null;
  } catch (e) {
    return e;
  }
}

void main() {
  group('ApiAdminHttp', () {
    test('401 numa sessão aberta avisa uma vez e zera o token', () async {
      final (s, quedas) = await _logado();
      s.status = 401;
      final e = await _tentar(s.api.listarCompensacoes()) as ErroApi;
      expect((e.sessao, e.mensagem), (true, _aviso));
      await _girar();
      expect(quedas, hasLength(1));
      final antes = s.pedidos.length;
      await _tentar(s.api.listarCompensacoes());
      expect(s.pedidos.length, antes, reason: 'sem token, nada sai');
      await _girar();
      expect(quedas, hasLength(1));
    });

    test('várias respostas 401 ao mesmo tempo: uma queda', () async {
      final (s, quedas) = await _logado();
      s.segurar = Completer<void>();
      final chamadas = [for (var i = 0; i < 5; i++) _tentar(s.api.listarCompensacoes())];
      await _girar();
      s.segurar!.complete();
      final erros = await Future.wait(chamadas);
      expect(erros.whereType<ErroApi>().where((e) => e.sessao), hasLength(5));
      await _girar();
      expect(quedas, hasLength(1));
    });

    for (final status in [403, 404, 409, 422, 503, 500]) {
      test('$status não derruba e o token continua valendo', () async {
        final (s, quedas) = await _logado();
        s.status = status;
        await _tentar(s.api.listarCompensacoes());
        await _girar();
        expect(quedas, isEmpty);
        s.status = 200;
        await s.api.listarCompensacoes();
        expect(s.pedidos.last, endsWith('Bearer t1'));
      });
    }

    test('senha errada e 401 durante o login não avisam queda', () async {
      final s = _Servidor();
      var quedas = 0;
      s.api.aoPerderSessao = () => quedas++;
      for (final codigo in [400, 401]) {
        s.statusDaSenha = codigo;
        await expectLater(s.api.entrar('a@teste.local', 'errada-123'), throwsA(isA<ErroApi>()));
      }
      s
        ..statusDaSenha = 200
        ..statusDoEu = 401;
      await expectLater(s.api.entrar('a@teste.local', 'senha-de-teste'), throwsA(isA<ErroApi>()));
      await _girar();
      expect(quedas, 0);
    });

    test('401 da troca de senha (link vencido) não avisa queda', () async {
      final (s, quedas) = await _logado();
      await expectLater(s.api.definirNovaSenha('link', 'nova-senha-123'), throwsA(isA<ErroApi>()));
      await _girar();
      expect(quedas, isEmpty);
      await s.api.listarCompensacoes();
    });

    test('401 atrasado de um token antigo não derruba o login novo', () async {
      final (s, quedas) = await _logado();
      final lenta = s.segurar = Completer<void>();
      final antiga = _tentar(s.api.listarCompensacoes()); // sai com o t1
      await _girar();
      s.segurar = null;
      await s.api.sair();
      await s.api.entrar('a@teste.local', 'senha-de-teste'); // t2
      lenta.complete();
      await antiga;
      await _girar();
      expect(quedas, isEmpty);
      await s.api.listarCompensacoes();
      expect(s.pedidos.last, endsWith('Bearer t2'));
    });
  });

  group('painel com a API de verdade', () {
    Future<void> entrarNoPainel(WidgetTester tester, _Servidor s, {double largura = 1400}) async {
      tester.view.physicalSize = Size(largura, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(PainelApp(api: s.api));
      await entrar(tester, 'administrador');
    }

    void soOLogin(WidgetTester tester) {
      expect(find.text('Esqueci a senha').hitTestable(), findsOneWidget);
      expect(find.byType(CorpoModal), findsNothing);
      expect(find.byType(SnackBar), findsNothing);
      expect(Navigator.of(tester.element(find.text('Esqueci a senha'))).canPop(), isFalse);
      expect(tester.takeException(), isNull);
    }

    for (final largura in [1400.0, 360.0]) {
      testWidgets('401 numa ação com modal aberto leva ao login em ${largura.toInt()} px', (tester) async {
        final s = _Servidor();
        await entrarNoPainel(tester, s, largura: largura);
        expect(find.text('Esqueci a senha'), findsNothing);
        // Um modal aberto e um aviso do próprio chamador, mostrado ao tratar o erro.
        final contexto = tester.element(find.byType(Scaffold).first);
        pedirMotivo(contexto, titulo: 'Modal aberto (exemplo)');
        await tester.pumpAndSettle();
        s.status = 401;
        unawaited(s.api.listarCompensacoes().then((_) {}, onError: (Object e) {
          mostrarAviso(contexto, '$e');
        }));
        await tester.pumpAndSettle();
        soOLogin(tester);
        expect(find.textContaining(_aviso, findRichText: true), findsOneWidget);
      });
    }

    testWidgets('403 numa ação mantém o painel aberto', (tester) async {
      final s = _Servidor();
      await entrarNoPainel(tester, s);
      s.status = 403;
      await tester.runAsync(() => _tentar(s.api.listarCompensacoes()));
      await tester.pumpAndSettle();
      expect(find.text('Esqueci a senha'), findsNothing);
    });

    testWidgets('401 já na carga das telas leva ao login; entrar de novo funciona e o aviso não volta',
        (tester) async {
      final s = _Servidor()..status = 401;
      await entrarNoPainel(tester, s);
      await tester.pumpAndSettle();
      soOLogin(tester);
      expect(find.textContaining(_aviso, findRichText: true), findsOneWidget);
      s.status = 200;
      await entrar(tester, 'administrador');
      expect(find.text('Esqueci a senha'), findsNothing);
      await tester.tap(find.text('Sair'));
      await tester.pumpAndSettle();
      soOLogin(tester);
      expect(find.textContaining(_aviso, findRichText: true), findsNothing);
    });

    testWidgets('senha errada mostra o erro do login, sem "sessão acabou"', (tester) async {
      final s = _Servidor()..statusDaSenha = 401;
      await entrarNoPainel(tester, s);
      expect(find.text('E-mail ou senha incorretos.'), findsOneWidget);
      expect(find.textContaining(_aviso, findRichText: true), findsNothing);
    });
  });
}
