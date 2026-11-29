import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:trato_admin/componentes/base.dart';
import 'package:trato_admin/dados/api_http.dart';
import 'package:trato_admin/dados/modelos.dart';
import 'package:trato_admin/telas/portfolio_profissional.dart';
import 'package:trato_admin/telas/provas_modal.dart';

import 'ajuda.dart';
import 'apoio/api_fake.dart';

/// Termos 21.9: fotos de portfólio na ficha do profissional.
const motivo = 'A foto é de outra pessoa, que pediu a retirada.';

Finder noModal(String texto) => find.descendant(of: find.byType(CorpoModal), matching: find.text(texto));
Finder contem(String texto) => find.textContaining(texto, findRichText: true);

/// Segura a resposta para dar tempo de tocar de novo.
class _ApiLenta extends ApiFake {
  final liberar = Completer<void>();

  @override
  Future<bool> removerFotoPortfolio(String uploadId, {required String motivo, String? notaInterna}) async {
    final r = super.removerFotoPortfolio(uploadId, motivo: motivo, notaInterna: notaInterna);
    await liberar.future;
    return r;
  }
}

Future<void> _abrirFicha(WidgetTester tester, ApiFake api, {String papel = 'lider_suporte', double largura = 1400}) async {
  await abrirPainel(tester, papel: papel, api: api, largura: largura, secao: largura < 600 ? null : 'busca');
  if (largura < 600) {
    await tester.tap(find.byKey(const ValueKey('menu-busca')));
    await tester.pumpAndSettle();
  }
  await tester.tap(find.text('Carlos Pereira').first);
  await tester.pumpAndSettle();
}

Future<void> _tocar(WidgetTester tester, Finder alvo) async {
  await rolarListaAte(tester, alvo);
  await tester.tap(alvo);
  await tester.pumpAndSettle();
}

Future<void> _clicar(WidgetTester tester, Finder alvo) async {
  await tester.ensureVisible(alvo);
  await tester.pump();
  await tester.tap(alvo);
  await tester.pumpAndSettle();
}

Future<void> _escrever(WidgetTester tester, String rotulo, String texto) async {
  final campo = find.descendant(of: find.byType(CorpoModal), matching: find.widgetWithText(TextField, rotulo));
  await tester.ensureVisible(campo);
  await tester.enterText(campo, texto);
  await tester.pumpAndSettle();
}

Future<void> _revisarRemocao(WidgetTester tester) async {
  await _tocar(tester, find.text('Remover foto'));
  await _escrever(tester, 'Motivo (o profissional lê)', '  $motivo  ');
  await _clicar(tester, noModal('Revisar'));
}

void main() {
  for (final largura in [1400.0, 360.0]) {
    testWidgets('lista estado, url nula e "tem mais" em ${largura.toInt()} px', (tester) async {
      final api = ApiFake()
        ..portfolioTemMais = true
        ..fotosPortfolio = [ApiFake.fotoDeExemplo(), ApiFake.fotoDeExemplo(id: 'foto-2', removida: true, url: null)];
      await _abrirFicha(tester, api, largura: largura);
      await rolarListaAte(tester, find.text('Visível'));
      expect(find.text('Visível'), findsOneWidget);
      await rolarListaAte(tester, find.text('Reverter remoção'));
      expect(find.text('Removida'), findsOneWidget);
      expect(contem('Arquivo indisponível agora'), findsOneWidget);
      await rolarListaAte(tester, contem('Há fotos mais antigas'));
      expect(contem('A lista mostra 2'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('abre a foto; os links vencem em 300 s e somem', (tester) async {
    final abertas = <String>[];
    final original = abridorDeProva;
    abridorDeProva = (u) {
      abertas.add(u);
      return true;
    };
    addTearDown(() => abridorDeProva = original);
    final api = ApiFake();
    await _abrirFicha(tester, api);
    await _tocar(tester, find.text('Abrir foto'));
    expect(abertas, ['https://exemplo.supabase.co/ver/foto-1']);
    await tester.pump(const Duration(seconds: 301));
    await tester.pumpAndSettle();
    expect(find.text('Abrir foto'), findsNothing);
    await rolarListaAte(tester, contem(kLinksVencidos));
    expect(api.leiturasPortfolio, 1); // nada é pedido sozinho
    await _tocar(tester, find.text('Atualizar fotos'));
    await rolarListaAte(tester, find.text('Abrir foto'));
    expect(api.leiturasPortfolio, 2);
  });

  testWidgets('remover: motivo obrigatório, confirmação, envio sem espaços e releitura', (tester) async {
    final api = ApiFake();
    await _abrirFicha(tester, api);
    await _tocar(tester, find.text('Remover foto'));
    await _escrever(tester, 'Motivo (o profissional lê)', '   curto     ');
    await _clicar(tester, noModal('Revisar'));
    expect(noModal('Confirmar remoção'), findsNothing);
    await _escrever(tester, 'Motivo (o profissional lê)', '  $motivo  ');
    await _clicar(tester, noModal('Revisar'));
    expect(api.chamadasPortfolio, isEmpty);
    api.fotosPortfolio = [ApiFake.fotoDeExemplo(removida: true)];
    await _clicar(tester, noModal('Confirmar remoção'));
    expect(api.chamadasPortfolio.single.$1, 'foto-1');
    expect(api.chamadasPortfolio.single.$2, {'motivo': motivo, 'nota': null});
    expect(api.leiturasPortfolio, 2);
    await rolarListaAte(tester, find.text('Reverter remoção'));
    expect(find.text('Remover foto'), findsNothing);
  });

  testWidgets('já removida: avisa que nada novo foi criado', (tester) async {
    await _abrirFicha(tester, ApiFake()..fotoJaRemovida = true);
    await _revisarRemocao(tester);
    await _clicar(tester, noModal('Confirmar remoção'));
    expect(contem('já estava removida'), findsOneWidget);
  });

  for (final status in [403, 404, 422, 503, null]) {
    testWidgets('erro ${status ?? 'sem resposta'} ao remover preserva o motivo', (tester) async {
      final api = ApiFake()..falhaRemoverFoto = ErroApi('Recusa de exemplo.', status: status);
      await _abrirFicha(tester, api);
      await _revisarRemocao(tester);
      await _clicar(tester, noModal('Confirmar remoção'));
      expect(contem('Recusa de exemplo.'), findsOneWidget);
      expect(contem(kRepetirRemocao), status == null ? findsOneWidget : findsNothing);
      expect(contem(motivo), findsWidgets);
      await _clicar(tester, noModal('Cancelar'));
      expect(api.leiturasPortfolio, 2);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('toque duplo remove uma vez só', (tester) async {
    final api = _ApiLenta();
    await _abrirFicha(tester, api);
    await _revisarRemocao(tester);
    final alvo = noModal('Confirmar remoção');
    await tester.ensureVisible(alvo);
    await tester.pump();
    final onde = tester.getCenter(alvo);
    await tester.tapAt(onde);
    await tester.tapAt(onde);
    await tester.pump();
    await tester.tapAt(onde);
    expect(api.chamadasPortfolio, hasLength(1));
    api.liberar.complete();
    await tester.pumpAndSettle();
    expect(api.chamadasPortfolio, hasLength(1));
  });

  testWidgets('reverter usa a reversão de medida, com motivo, e relê', (tester) async {
    final api = ApiFake()..fotosPortfolio = [ApiFake.fotoDeExemplo(removida: true)];
    await _abrirFicha(tester, api);
    await _tocar(tester, find.text('Reverter remoção'));
    expect(find.descendant(of: find.byType(CorpoModal), matching: contem(kEfeitoReverterRemocaoFoto)), findsOneWidget);
    expect(api.chamadasMedida, isEmpty);
    api.fotosPortfolio = [ApiFake.fotoDeExemplo()];
    await confirmarMotivo(tester, 'Reverter medida');
    expect(api.chamadasMedida.single.$1, 'reverter');
    expect(api.leiturasPortfolio, 2);
    await rolarListaAte(tester, find.text('Remover foto'));
  });

  testWidgets('recusa ao reverter aparece na seção', (tester) async {
    final api = ApiFake()
      ..fotosPortfolio = [ApiFake.fotoDeExemplo(removida: true)]
      ..falhaMedida = const ErroApi('Esta medida já foi revertida.', status: 409);
    await _abrirFicha(tester, api);
    await _tocar(tester, find.text('Reverter remoção'));
    await confirmarMotivo(tester, 'Reverter medida');
    await rolarListaAte(tester, contem('Esta medida já foi revertida.'));
    expect(contem('Esta medida já foi revertida.'), findsWidgets);
  });

  testWidgets('falha da lista fica na seção, a ficha continua, e dá para tentar de novo', (tester) async {
    final api = ApiFake()..falhaListaPortfolio = const ErroApi('Ninguém aplica medida na própria conta.', status: 403);
    await _abrirFicha(tester, api);
    expect(find.textContaining('ID PRO-2281'), findsOneWidget);
    await rolarListaAte(tester, find.text('Categorias cadastradas'));
    await rolarListaAte(tester, contem('própria conta'));
    api.falhaListaPortfolio = null;
    await _tocar(tester, find.text('Tentar novamente'));
    await rolarListaAte(tester, find.text('Abrir foto'));
    expect(api.leiturasPortfolio, 2);
    expect(tester.takeException(), isNull);
  });

  testWidgets('lista vazia', (tester) async {
    await _abrirFicha(tester, ApiFake()..fotosPortfolio = []);
    await rolarListaAte(tester, find.text('Nenhuma foto no portfólio.'));
  });

  testWidgets('sem medidas_aplicar a ficha não mostra nem pede as fotos', (tester) async {
    final api = ApiFake();
    await _abrirFicha(tester, api, papel: 'cadastro');
    await rolarListaAte(tester, find.text('Categorias cadastradas'));
    expect(find.text('Fotos do portfólio'), findsNothing);
    expect(api.leiturasPortfolio, 0);
  });

  test('API: rotas, corpo, 201 x 200, url nula e erro', () async {
    final pedidos = <http.Request>[];
    var status = 200;
    final api = ApiAdminHttp(
      urlApi: 'http://api.teste',
      urlSupabase: 'http://supa.teste',
      chaveAnonSupabase: 'anon',
      cliente: MockClient((r) async {
        if (r.url.path == '/auth/v1/token') return http.Response('{"access_token":"t"}', 200);
        if (r.url.path == '/v1/admin/eu') return http.Response('{"id":"u","papel":"mediador"}', 200);
        pedidos.add(r);
        final Object corpo = status >= 400
            ? {'detail': 'Ninguém aplica medida na própria conta.', 'codigo': 'propria_conta'}
            : r.method == 'GET'
                ? {
                    'profissional_id': 'p1',
                    'fotos': [
                      {
                        'upload_id': 'f1',
                        'estado': 'removida',
                        'url': null,
                        'content_type': 'image/png',
                        'enviada_em': '2026-11-20T10:00:00Z',
                        'medida_id': 'm1',
                        'removida_em': '2026-11-28T10:00:00Z',
                      }
                    ],
                    'tem_mais': true,
                    'url_expira_em_segundos': 300,
                  }
                : {'id': 'm1'};
        return http.Response.bytes(utf8.encode(jsonEncode(corpo)), status);
      }),
    );
    await api.entrar('a@teste.local', 'senha-de-teste');
    final lista = await api.listarPortfolio('p1');
    expect((pedidos.last.url.path, pedidos.last.url.queryParameters['limite']),
        ('/v1/admin/medidas/portfolio/p1', '100'));
    expect((lista.fotos.single.url, lista.fotos.single.medidaId, lista.temMais), (null, 'm1', true));
    status = 201;
    expect(await api.removerFotoPortfolio('f1', motivo: motivo), isFalse);
    expect(pedidos.last.url.path, '/v1/admin/medidas/portfolio/f1/remover');
    expect(jsonDecode(pedidos.last.body), {'motivo': motivo});
    status = 200;
    expect(await api.removerFotoPortfolio('f1', motivo: motivo, notaInterna: 'nota'), isTrue);
    expect(jsonDecode(pedidos.last.body), {'motivo': motivo, 'nota_interna': 'nota'});
    status = 403;
    await expectLater(
      api.removerFotoPortfolio('f1', motivo: motivo),
      throwsA(isA<ErroApi>().having((e) => e.mensagem, 'mensagem', 'Ninguém aplica medida na própria conta.')),
    );
  });
}
