import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:trato_admin/dados/api_http.dart';
import 'package:trato_admin/dados/modelos.dart';

import 'ajuda.dart';
import 'apoio/api_fake.dart';

Finder _contem(String texto) => find.textContaining(texto, findRichText: true);

Future<void> _clicar(WidgetTester tester, Finder alvo) async {
  await tester.ensureVisible(alvo);
  await tester.pump();
  await tester.tap(alvo);
  await tester.pumpAndSettle();
}

Future<void> _abrirProfissional(WidgetTester tester, ApiFake api, {String papel = 'cadastro'}) async {
  await abrirPainel(tester, papel: papel, api: api, secao: 'busca');
  final pro = api.usuariosFake.firstWhere((u) => u.tipo == 'Profissional');
  await _clicar(tester, find.text(pro.nome).first);
}

void main() {
  test('ApiAdminHttp chama resumoFundadores, definirFundador e trata 409', () async {
    final pedidos = <http.Request>[];
    var retornar409 = false;
    final api = ApiAdminHttp(
      urlApi: 'http://api.teste',
      urlSupabase: 'http://supa.teste',
      chaveAnonSupabase: 'anon',
      cliente: MockClient((r) async {
        if (r.url.path == '/auth/v1/token') return http.Response('{"access_token":"t"}', 200);
        if (r.url.path == '/v1/admin/eu') return http.Response('{"id":"u","papel":"administrador"}', 200);
        pedidos.add(r);
        if (r.url.path == '/v1/admin/profissionais/fundadores/resumo') {
          return http.Response(jsonEncode({'total': 18, 'limite': 50}), 200,
              headers: {'content-type': 'application/json'});
        }
        if (r.url.path == '/v1/admin/profissionais/p1/fundador') {
          if (retornar409) {
            return http.Response(jsonEncode({'detail': 'Limite atingido'}), 409,
                headers: {'content-type': 'application/json'});
          }
          final body = jsonDecode(r.body) as Map<String, dynamic>;
          return http.Response(jsonEncode({'fundador': body['fundador']}), 200,
              headers: {'content-type': 'application/json'});
        }
        if (r.url.path == '/v1/admin/usuarios/p1') {
          return http.Response(
            jsonEncode({'id': 'p1', 'nome': 'Pro', 'tipo': 'profissional', 'status': 'ativo', 'fundador': true}),
            200,
            headers: {'content-type': 'application/json'},
          );
        }
        return http.Response('{}', 404);
      }),
    );

    await api.entrar('adm@trato.app', 'senha');

    final resumo = await api.resumoFundadores();
    expect(resumo.total, 18);
    expect(resumo.limite, 50);

    final detalhe = await api.detalheUsuario('p1');
    expect(detalhe.fundador, isTrue);

    final ok = await api.definirFundador('p1', fundador: true, motivo: 'Turma inicial');
    expect(ok, isTrue);
    final post = pedidos.firstWhere((r) => r.url.path == '/v1/admin/profissionais/p1/fundador');
    expect(post.method, 'POST');
    expect(jsonDecode(post.body), {'fundador': true, 'motivo': 'Turma inicial'});

    retornar409 = true;
    await expectLater(
      api.definirFundador('p1', fundador: true, motivo: 'Turma inicial'),
      throwsA(
        isA<ErroApi>()
            .having((e) => e.status, 'status', 409)
            .having((e) => e.mensagem, 'mensagem', 'Limite de 50 fundadores atingido.'),
      ),
    );
  });

  testWidgets('exibe Selo Fundador (X/50), concede e remove com motivo obrigatório', (tester) async {
    final api = ApiFake()..fundadoresTotal = 12;
    final pro = api.usuariosFake.firstWhere((u) => u.tipo == 'Profissional');
    api.fundadoresPorUsuario[pro.id] = false;

    await _abrirProfissional(tester, api);

    await tester.ensureVisible(find.text('Selo Fundador (12/50)'));
    expect(find.text('Selo Fundador (12/50)'), findsOneWidget);
    expect(find.text('Não é fundador'), findsOneWidget);
    expect(find.text('12/50'), findsOneWidget);

    final campoMotivo = find.widgetWithText(TextField, 'Motivo do Selo Fundador');
    await tester.ensureVisible(campoMotivo);

    // Motivo curto (< 3 chars) mantém o botão desabilitado
    await tester.enterText(campoMotivo, 'ab');
    await tester.pump();
    await _clicar(tester, find.text('Conceder selo Fundador'));
    expect(api.chamadasFundador, isEmpty);

    // Motivo válido concede o selo e atualiza status + contador
    await tester.enterText(campoMotivo, 'Primeiro grupo de eletricistas');
    await tester.pump();
    await _clicar(tester, find.text('Conceder selo Fundador'));

    expect(api.chamadasFundador, hasLength(1));
    expect(api.chamadasFundador.single.usuarioId, pro.id);
    expect(api.chamadasFundador.single.fundador, isTrue);
    expect(api.chamadasFundador.single.motivo, 'Primeiro grupo de eletricistas');
    expect(find.text('Selo Fundador (13/50)'), findsOneWidget);
    expect(find.text('Fundador ativo'), findsOneWidget);
    expect(find.text('Remover selo Fundador'), findsOneWidget);

    // Remover o selo volta para 12/50
    await tester.enterText(campoMotivo, 'Correção de cadastro');
    await tester.pump();
    await _clicar(tester, find.text('Remover selo Fundador'));

    expect(api.chamadasFundador, hasLength(2));
    expect(api.chamadasFundador.last.fundador, isFalse);
    expect(find.text('Selo Fundador (12/50)'), findsOneWidget);
    expect(find.text('Não é fundador'), findsOneWidget);
  });

  testWidgets('409 ao atingir 50 fundadores exibe mensagem clara sem quebrar a tela', (tester) async {
    final api = ApiFake()..fundadoresTotal = 50;
    final pro = api.usuariosFake.firstWhere((u) => u.tipo == 'Profissional');
    api.fundadoresPorUsuario[pro.id] = false;

    await _abrirProfissional(tester, api);

    await tester.ensureVisible(find.text('Selo Fundador (50/50)'));
    final campoMotivo = find.widgetWithText(TextField, 'Motivo do Selo Fundador');
    await tester.ensureVisible(campoMotivo);
    await tester.enterText(campoMotivo, 'Solicitação acima do limite');
    await tester.pump();
    await _clicar(tester, find.text('Conceder selo Fundador'));

    expect(_contem('Limite de 50 fundadores atingido.'), findsOneWidget);
    expect(find.text('Não é fundador'), findsOneWidget);
    expect(find.text('Selo Fundador (50/50)'), findsOneWidget);
  });

  testWidgets('falha ao carregar resumo não derruba o cartão e permite tentar novamente', (tester) async {
    final api = ApiFake()
      ..falhaResumoFundadores = const ErroApi('Serviço indisponível.', status: 503);

    await _abrirProfissional(tester, api);

    await tester.ensureVisible(find.text('Selo Fundador (—/50)'));
    expect(_contem('Serviço indisponível.'), findsOneWidget);
    expect(find.text('Retirar selo'), findsOneWidget);

    api.falhaResumoFundadores = null;
    await _clicar(tester, find.text('Tentar novamente'));
    expect(find.text('Selo Fundador (12/50)'), findsOneWidget);
  });

  testWidgets('papel só com usuariosBuscar vê resumo do Fundador sem botões de alteração nem Selo de verificação',
      (tester) async {
    final api = ApiFake()..fundadoresTotal = 12;
    final pro = api.usuariosFake.firstWhere((u) => u.tipo == 'Profissional');
    api.fundadoresPorUsuario[pro.id] = false;

    await _abrirProfissional(tester, api, papel: 'atendente_n1');

    await tester.ensureVisible(find.text('Selo Fundador (12/50)'));
    expect(find.text('Selo Fundador (12/50)'), findsOneWidget);
    expect(find.text('Não é fundador'), findsOneWidget);
    expect(find.text('12/50'), findsOneWidget);
    expect(find.text('Selo de verificação'), findsNothing);
    expect(find.text('Conceder selo Fundador'), findsNothing);
    expect(find.text('Remover selo Fundador'), findsNothing);
    expect(find.widgetWithText(TextField, 'Motivo do Selo Fundador'), findsNothing);
  });
}