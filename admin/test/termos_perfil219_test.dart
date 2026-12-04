import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:trato_admin/componentes/base.dart';
import 'package:trato_admin/dados/api_http.dart';
import 'package:trato_admin/dados/modelos.dart';
import 'package:trato_admin/telas/perfil_conteudo.dart';
import 'package:trato_admin/telas/portfolio_profissional.dart';

import 'ajuda.dart';
import 'apoio/api_fake.dart';

/// Termos 21.9: foto de perfil e biografia na ficha do usuário.
const motivo = 'O conteúdo copia material de outra pessoa.';

Finder noModal(String texto) => find.descendant(of: find.byType(CorpoModal), matching: find.text(texto));

PerfilConteudo _perfil({String? upload = 'up-1', String estado = 'visivel'}) {
  final removida = estado == 'removida';
  return PerfilConteudo(
    foto: FotoPerfil(uploadId: upload, estado: estado, medidaId: removida ? 'm-foto' : null),
    bio: BioPerfil(bioId: 'bio-1', texto: 'Pintor há dez anos (exemplo)', estado: estado,
        medidaId: removida ? 'm-bio' : null),
    medidasFoto: removida ? ['m-foto'] : const [],
    medidasBio: removida ? ['m-bio'] : const [],
  );
}

Future<void> _abrirFicha(WidgetTester tester, ApiFake api, {double largura = 1400}) async {
  api.fotosPortfolio = [];
  await abrirPainel(tester, papel: 'lider_suporte', api: api, largura: largura, secao: largura < 600 ? null : 'busca');
  if (largura < 600) {
    await tester.tap(find.byKey(const ValueKey('menu-busca')));
    await tester.pumpAndSettle();
  }
  await tester.tap(find.text('Carlos Pereira').first);
  await tester.pumpAndSettle();
}

Future<void> _tocar(WidgetTester tester, String rotulo) async {
  await rolarListaAte(tester, find.text(rotulo));
  await tester.tap(find.text(rotulo));
  await tester.pumpAndSettle();
}

Future<void> _clicar(WidgetTester tester, Finder alvo) async {
  await tester.ensureVisible(alvo);
  await tester.pump();
  await tester.tap(alvo);
  await tester.pumpAndSettle();
}

Future<void> _confirmar(WidgetTester tester) async {
  final campo = find.descendant(
      of: find.byType(CorpoModal), matching: find.widgetWithText(TextField, 'Motivo (o profissional lê)'));
  await tester.enterText(campo, '  $motivo  ');
  await tester.pumpAndSettle();
  await _clicar(tester, noModal('Revisar'));
  await _clicar(tester, noModal('Confirmar remoção'));
}

void main() {
  for (final largura in [1400.0, 360.0]) {
    testWidgets('mostra foto e biografia em ${largura.toInt()} px', (tester) async {
      await _abrirFicha(tester, ApiFake()..conteudoPerfil = _perfil(), largura: largura);
      await rolarListaAte(tester, find.text('Remover biografia'));
      expect(find.textContaining('Pintor há dez anos', findRichText: true), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  for (final (rotulo, tipo, id) in [('Remover foto de perfil', 'foto', 'up-1'), ('Remover biografia', 'bio', 'bio-1')]) {
    testWidgets('$tipo: confirma, envia e relê', (tester) async {
      final api = ApiFake()..conteudoPerfil = _perfil();
      await _abrirFicha(tester, api);
      await _tocar(tester, rotulo);
      expect(api.chamadasPerfil, isEmpty);
      final antes = api.leiturasPerfil;
      await _confirmar(tester);
      final (t, alvo, corpo) = api.chamadasPerfil.single;
      expect((t, alvo), (tipo, id));
      expect(corpo, {'motivo': motivo, 'nota': null});
      expect(api.leiturasPerfil, antes + 1);
    });
  }

  testWidgets('erro do servidor aparece no modal', (tester) async {
    final api = ApiFake()
      ..conteudoPerfil = _perfil()
      ..falhaRemoverPerfil = const ErroApi('Biografia não encontrada.', status: 404);
    await _abrirFicha(tester, api);
    await _tocar(tester, 'Remover biografia');
    await _confirmar(tester);
    expect(find.textContaining('Biografia não encontrada.', findRichText: true), findsOneWidget);
  });

  testWidgets('foto sem envio não é removível', (tester) async {
    await _abrirFicha(tester, ApiFake()..conteudoPerfil = _perfil(upload: null));
    await rolarListaAte(tester, find.text('Remover biografia'));
    expect(find.text('Remover foto de perfil'), findsNothing);
    expect(find.text(kFotoNaoRemovivel), findsOneWidget);
  });

  testWidgets('removidas: oferece reverter e não remover', (tester) async {
    await _abrirFicha(tester, ApiFake()..conteudoPerfil = _perfil(estado: 'removida'));
    await rolarListaAte(tester, find.text('Reverter remoção da biografia'));
    expect(find.text('Reverter remoção da foto de perfil'), findsOneWidget);
    expect(find.text('Remover biografia'), findsNothing);
    expect(find.textContaining('remoção anterior'), findsNothing);
  });

  testWidgets('remoção anterior em vigor sem conteúdo atual pode ser revertida', (tester) async {
    await _abrirFicha(tester, ApiFake()..conteudoPerfil = const PerfilConteudo(medidasBio: ['m-velha']));
    await rolarListaAte(tester, find.text('Reverter remoção anterior (biografia)'));
    expect(find.text('Sem biografia.'), findsOneWidget);
  });

  testWidgets('falha ao carregar fica na seção', (tester) async {
    await _abrirFicha(tester, ApiFake()..falhaListaPerfil = const ErroApi('Não foi possível ler o perfil agora.'));
    await rolarListaAte(tester, find.text('Tentar novamente'));
    expect(find.textContaining('Não foi possível carregar o perfil.', findRichText: true), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('sem medidas_aplicar não carrega', (tester) async {
    final api = ApiFake()..conteudoPerfil = _perfil();
    await abrirPainel(tester, papel: 'cadastro', api: api, largura: 1400, secao: 'busca');
    await tester.tap(find.text('Carlos Pereira').first);
    await tester.pumpAndSettle();
    expect(find.text('Foto de perfil e biografia'), findsNothing);
    expect(api.leiturasPerfil, 0);
  });

  test('frase de reversão por tipo', () {
    expect(efeitoReverterRemocao('foto_perfil'), kEfeitoReverterRemocaoAvatar);
    expect(efeitoReverterRemocao('bio'), kEfeitoReverterRemocaoBio);
  });

  test('API: rotas, leitura com nulos e 201 x 200', () async {
    final pedidos = <String>[];
    var status = 201;
    final api = ApiAdminHttp(
      urlApi: 'http://api.teste',
      urlSupabase: 'http://supa.teste',
      chaveAnonSupabase: 'anon',
      cliente: MockClient((r) async {
        if (r.url.path == '/auth/v1/token') return http.Response('{"access_token":"t"}', 200);
        if (r.url.path == '/v1/admin/eu') return http.Response('{"id":"u","papel":"mediador"}', 200);
        pedidos.add('${r.method} ${r.url.path}');
        final Object corpo = r.method == 'GET'
            ? {
                'usuario_id': 'u1',
                'foto': {'upload_id': null, 'estado': 'visivel', 'url': null},
                'bio': null,
                'medidas_foto': <String>[],
                'medidas_bio': ['m1'],
              }
            : <String, Object>{};
        return http.Response(jsonEncode(corpo), r.method == 'GET' ? 200 : status,
            headers: {'content-type': 'application/json'});
      }),
    );
    await api.entrar('a@b.c', 'x');
    final p = await api.verConteudoPerfil('u1');
    expect((p.foto!.uploadId, p.bio, p.medidasBio.single), (null, null, 'm1'));
    expect(await api.removerFotoPerfil('u1', 'f1', motivo: motivo), isFalse);
    status = 200;
    expect(await api.removerBio('u1', 'b1', motivo: motivo), isTrue);
    expect(pedidos, [
      'GET /v1/admin/medidas/perfil/u1',
      'POST /v1/admin/medidas/perfil/u1/foto/f1/remover',
      'POST /v1/admin/medidas/perfil/u1/bio/b1/remover',
    ]);
  });
}
