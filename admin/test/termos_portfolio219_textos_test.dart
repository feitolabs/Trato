import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:trato_admin/componentes/base.dart';
import 'package:trato_admin/dados/api_http.dart';
import 'package:trato_admin/dados/modelos.dart';
import 'package:trato_admin/nucleo/escopo.dart';
import 'package:trato_admin/telas/portfolio_profissional.dart';

import 'ajuda.dart';
import 'apoio/api_fake.dart';

/// Termos 21.9: itens de texto do portfólio na ficha do profissional.
const motivo = 'O texto copia material protegido de outra pessoa.';

Finder noModal(String texto) => find.descendant(of: find.byType(CorpoModal), matching: find.text(texto));
Finder contem(String texto) => find.textContaining(texto, findRichText: true);
Finder contemNoModal(String texto) => find.descendant(of: find.byType(CorpoModal), matching: contem(texto));

ApiFake _fake({bool removido = false, bool noPerfil = true}) => ApiFake()
  ..fotosPortfolio = []
  ..textosPortfolio = [ApiFake.textoDeExemplo(removido: removido, noPerfil: noPerfil)];

class _ApiLenta extends ApiFake {
  final liberar = Completer<void>();

  @override
  Future<bool> removerTextoPortfolio(String profissionalId, String textoId,
      {required String motivo, String? notaInterna}) async {
    final r = super.removerTextoPortfolio(profissionalId, textoId, motivo: motivo, notaInterna: notaInterna);
    await liberar.future;
    return r;
  }
}

class _ApiListaLenta extends ApiFake {
  final liberar = Completer<void>();

  @override
  Future<List<TextoPortfolio>> listarTextosPortfolio(String profissionalId) async {
    final r = super.listarTextosPortfolio(profissionalId);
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

Future<void> _revisar(WidgetTester tester) async {
  await _tocar(tester, find.text('Remover texto'));
  await _escrever(tester, 'Motivo (o profissional lê)', '  $motivo  ');
  await _clicar(tester, noModal('Revisar'));
}

void main() {
  for (final largura in [1400.0, 360.0]) {
    testWidgets('mostra o texto, o estado e o aviso da trava em ${largura.toInt()} px', (tester) async {
      await _abrirFicha(tester, _fake(), largura: largura);
      await rolarListaAte(tester, find.text('Remover texto'));
      expect(contem(kAvisoTextoTravado), findsOneWidget);
      expect(contem('1 caractere'), findsNothing);
      expect(contem('Reforma de cozinha (exemplo)'), findsOneWidget);
      expect(find.text('Visível'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('removido que saiu do perfil mostra o aviso com o texto, sem título nem descrição', (tester) async {
    await _abrirFicha(tester, _fake(removido: true, noPerfil: false));
    await rolarListaAte(tester, find.text('Reverter remoção do texto'));
    expect(find.text('Removido'), findsOneWidget);
    expect(contem(kTextoForaDoPerfil), findsOneWidget);
    expect(find.text('Aviso ao profissional'), findsOneWidget);
    expect(find.text('Título'), findsNothing);
    expect(find.text('Descrição'), findsNothing);
    expect(find.text('Remover texto'), findsNothing);
  });

  testWidgets('remover: avisa de novo no modal, confirma, envia sem espaços e relê', (tester) async {
    final api = _fake();
    await _abrirFicha(tester, api);
    await _tocar(tester, find.text('Remover texto'));
    expect(contemNoModal(kAvisoTextoTravado), findsOneWidget);
    await _escrever(tester, 'Motivo (o profissional lê)', ' curto    ');
    await _clicar(tester, noModal('Revisar'));
    expect(noModal('Confirmar remoção'), findsNothing);
    await _escrever(tester, 'Motivo (o profissional lê)', '  $motivo  ');
    await _clicar(tester, noModal('Revisar'));
    expect(contemNoModal(kAvisoTextoTravado), findsOneWidget);
    expect(api.chamadasTexto, isEmpty);
    api.textosPortfolio = [ApiFake.textoDeExemplo(removido: true)];
    await _clicar(tester, noModal('Confirmar remoção'));
    final (prof, texto, corpo) = api.chamadasTexto.single;
    expect((prof, texto), ('u-2', 'txt-1'));
    expect(corpo, {'motivo': motivo, 'nota': null});
    expect(api.leiturasTexto, 2);
    await rolarListaAte(tester, find.text('Reverter remoção do texto'));
  });

  testWidgets('já removido: nada novo', (tester) async {
    await _abrirFicha(tester, _fake()..textoJaRemovido = true);
    await _revisar(tester);
    await _clicar(tester, noModal('Confirmar remoção'));
    expect(contem('já estava removido'), findsOneWidget);
  });

  for (final status in [403, 404, 422, 503, null]) {
    testWidgets('erro ${status ?? 'sem resposta'} ao remover preserva o motivo', (tester) async {
      final api = _fake()..falhaRemoverTexto = ErroApi('Recusa de exemplo.', status: status);
      await _abrirFicha(tester, api);
      await _revisar(tester);
      await _clicar(tester, noModal('Confirmar remoção'));
      expect(contem('Recusa de exemplo.'), findsOneWidget);
      expect(contem(kRepetirRemocaoTexto), status == null ? findsOneWidget : findsNothing);
      expect(contem(motivo), findsWidgets);
      await _clicar(tester, noModal('Cancelar'));
      expect(api.leiturasTexto, 2);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('toque duplo remove uma vez só', (tester) async {
    final api = _ApiLenta()
      ..fotosPortfolio = []
      ..textosPortfolio = [ApiFake.textoDeExemplo()];
    await _abrirFicha(tester, api);
    await _revisar(tester);
    final alvo = noModal('Confirmar remoção');
    await tester.ensureVisible(alvo);
    await tester.pump();
    final onde = tester.getCenter(alvo);
    await tester.tapAt(onde);
    await tester.tapAt(onde);
    await tester.pump();
    await tester.tapAt(onde);
    expect(api.chamadasTexto, hasLength(1));
    api.liberar.complete();
    await tester.pumpAndSettle();
    expect(api.chamadasTexto, hasLength(1));
  });

  testWidgets('reverter usa a rota de medida, com a frase de texto', (tester) async {
    final api = _fake(removido: true);
    await _abrirFicha(tester, api);
    await _tocar(tester, find.text('Reverter remoção do texto'));
    expect(contemNoModal(kEfeitoReverterRemocaoTexto), findsOneWidget);
    expect(contemNoModal('A foto volta'), findsNothing);
    api.textosPortfolio = [ApiFake.textoDeExemplo()];
    await confirmarMotivo(tester, 'Reverter medida');
    expect(api.chamadasMedida.single.$1, 'reverter');
    expect(api.leiturasTexto, 2);
  });

  testWidgets('falha dos textos fica na seção e dá para tentar de novo', (tester) async {
    final api = _fake()..falhaListaTextos = const ErroApi('Não foi possível ler o portfólio agora.', status: 503);
    await _abrirFicha(tester, api);
    await rolarListaAte(tester, find.text('Tentar novamente'));
    expect(contem('Não foi possível ler o portfólio agora.'), findsOneWidget);
    expect(contem('Nenhum item de texto'), findsNothing); // falha não vira lista vazia
    api.falhaListaTextos = null;
    await _tocar(tester, find.text('Tentar novamente'));
    await rolarListaAte(tester, find.text('Remover texto'));
  });

  testWidgets('sem medidas_aplicar não mostra nem pede os textos', (tester) async {
    final api = _fake();
    await _abrirFicha(tester, api, papel: 'cadastro');
    await rolarListaAte(tester, find.text('Categorias cadastradas'));
    expect(find.text('Textos do portfólio'), findsNothing);
    expect(api.leiturasTexto, 0);
  });

  for (final largura in [1400.0, 360.0]) {
    for (final comModal in [false, true]) {
      testWidgets('sessão cai ${comModal ? 'com o modal aberto' : 'na ficha'} em ${largura.toInt()} px: texto e aviso somem',
          (tester) async {
        final api = _fake(removido: !comModal);
        await _abrirFicha(tester, api, largura: largura);
        if (comModal) {
          await _tocar(tester, find.text('Remover texto'));
          expect(contemNoModal('Reforma de cozinha'), findsOneWidget);
        } else {
          await rolarListaAte(tester, find.text('Reverter remoção do texto'));
          expect(contem('Reforma de cozinha'), findsWidgets);
        }
        final ancora = comModal ? find.byType(CorpoModal) : find.byType(SecaoTextosPortfolio);
        tester.element(ancora).sessao.saiu();
        await tester.pumpAndSettle();
        expect(contem('Reforma de cozinha'), findsNothing);
        expect(find.text('Aviso ao profissional'), findsNothing);
        expect(find.byType(CorpoModal), findsNothing);
        expect(find.text('Esqueci a senha').hitTestable(), findsOneWidget);
        expect(api.chamadasTexto, isEmpty);
        expect(tester.takeException(), isNull);
      });
    }
  }

  testWidgets('sessão cai enquanto os textos carregam: a resposta é descartada', (tester) async {
    final api = _ApiListaLenta()
      ..fotosPortfolio = []
      ..textosPortfolio = [ApiFake.textoDeExemplo()];
    await abrirPainel(tester, papel: 'lider_suporte', api: api, secao: 'busca');
    await tester.tap(find.text('Carlos Pereira').first);
    // Há um indicador girando: avança quadro a quadro em vez de esperar assentar.
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    final lista = find.descendant(of: find.byType(ListView).last, matching: find.byType(Scrollable)).first;
    for (var i = 0; i < 10 && find.byType(SecaoTextosPortfolio).evaluate().isEmpty; i++) {
      await tester.drag(lista, const Offset(0, -300));
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(api.leiturasTexto, 1);
    tester.element(find.byType(SecaoTextosPortfolio)).sessao.saiu();
    api.liberar.complete();
    await tester.pumpAndSettle();
    expect(contem('Reforma de cozinha'), findsNothing);
    expect(find.text('Esqueci a senha'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  for (final largura in [360.0, 1400.0]) {
    testWidgets('várias versões e texto longo: todas na lista e no modal, em ${largura.toInt()} px', (tester) async {
      final longa = '${'Descrição muito longa do serviço feito na obra. ' * 60}FIM-DA-LONGA';
      final semEspaco = 'x' * 400;
      final api = _fake()
        ..textosPortfolio = [
          TextoPortfolio(
            textoId: 'txt-1',
            estado: 'visivel',
            noPerfil: true,
            titulo: 'Primeira versão (exemplo)',
            descricao: longa,
            variantes: [
              VarianteTexto(titulo: 'Primeira versão (exemplo)', descricao: longa),
              const VarianteTexto(titulo: 'SEGUNDA VERSÃO (exemplo)', descricao: 'Outra descrição.'),
              VarianteTexto(titulo: 'Terceira $semEspaco', descricao: ''),
            ],
          ),
        ];
      await _abrirFicha(tester, api, largura: largura);
      await rolarListaAte(tester, find.text('Remover texto'));

      void confereTodas(Finder Function(String) achar) {
        expect(achar(avisoDeVariantes(3)), findsOneWidget);
        for (var i = 1; i <= 3; i++) {
          expect(achar('Versão $i de 3'), findsOneWidget);
        }
        expect(achar('Primeira versão (exemplo)'), findsOneWidget, reason: 'o principal não se repete');
        expect(achar('FIM-DA-LONGA'), findsOneWidget);
        expect(achar('SEGUNDA VERSÃO (exemplo)'), findsOneWidget);
        expect(achar('Outra descrição.'), findsOneWidget);
        expect(achar('Terceira $semEspaco'), findsOneWidget);
      }

      confereTodas(contem);
      expect(tester.takeException(), isNull);
      await _tocar(tester, find.text('Remover texto'));
      confereTodas(contemNoModal);
      await _escrever(tester, 'Motivo (o profissional lê)', motivo);
      await _clicar(tester, noModal('Revisar'));
      confereTodas(contemNoModal);
      expect(api.chamadasTexto, isEmpty);
      expect(tester.takeException(), isNull);
      await _clicar(tester, noModal('Confirmar remoção'));
      expect(api.chamadasTexto, hasLength(1));
      expect(api.chamadasTexto.single.$2, 'txt-1');
    });
  }

  test('sem "variantes", ou sem o par principal nela, o texto não some', () {
    const antigo = TextoPortfolio(textoId: 't', estado: 'visivel', noPerfil: true, titulo: 'A', descricao: 'a');
    expect(antigo.textos, [const VarianteTexto(titulo: 'A', descricao: 'a')]);
    const incompleta = TextoPortfolio(
        textoId: 't', estado: 'visivel', noPerfil: true, titulo: 'A', descricao: 'a',
        variantes: [VarianteTexto(titulo: 'B', descricao: 'b')]);
    expect([for (final v in incompleta.textos) v.titulo], ['A', 'B']);
    const fora = TextoPortfolio(textoId: 't', estado: 'removido', noPerfil: false);
    expect(fora.textos, isEmpty);
  });

  test('API lê as variantes e aceita o campo ausente', () async {
    var comCampo = true;
    final api = ApiAdminHttp(
      urlApi: 'http://api.teste',
      urlSupabase: 'http://supa.teste',
      chaveAnonSupabase: 'anon',
      cliente: MockClient((r) async {
        if (r.url.path == '/auth/v1/token') return http.Response('{"access_token":"t"}', 200);
        if (r.url.path == '/v1/admin/eu') return http.Response('{"id":"u","papel":"mediador"}', 200);
        return http.Response.bytes(
            utf8.encode(jsonEncode({
              'profissional_id': 'p1',
              'itens': [
                {
                  'texto_id': 't1',
                  'estado': 'visivel',
                  'no_perfil': true,
                  'titulo': 'A',
                  'descricao': 'a',
                  if (comCampo)
                    'variantes': [
                      {'titulo': 'A', 'descricao': 'a'},
                      {'titulo': 'Á', 'descricao': null},
                    ],
                }
              ],
            })),
            200);
      }),
    );
    await api.entrar('a@teste.local', 'senha-de-teste');
    expect([for (final v in (await api.listarTextosPortfolio('p1')).single.textos) v.titulo], ['A', 'Á']);
    comCampo = false;
    final sem = (await api.listarTextosPortfolio('p1')).single;
    expect(sem.variantes, isEmpty);
    expect(sem.textos.single.titulo, 'A');
  });

  test('o aviso descreve a trava aprovada, sem a regra antiga', () {
    for (final trecho in [
      'pode apagar, reordenar e adicionar fotos',
      'não pode criar nem alterar textos',
      'maiúsculas, pontuação ou numeração não traz o texto de volta',
    ]) {
      expect(kAvisoTextoTravado.toLowerCase(), contains(trecho));
    }
    for (final texto in [kAvisoTextoTravado, kEfeitoRemoverTexto, kEfeitoReverterRemocaoTexto, kTextoForaDoPerfil]) {
      expect(texto, isNot(anyOf(contains('caractere'), contains('sem mudanças'), contains('mudou'))));
    }
  });

  test('a frase da reversão segue o tipo de conteúdo', () {
    expect(efeitoReverterRemocao('portfolio_foto'), kEfeitoReverterRemocaoFoto);
    expect(efeitoReverterRemocao('portfolio_texto'), kEfeitoReverterRemocaoTexto);
    expect(efeitoReverterRemocao(null), isNot(contains('foto')));
  });

  test('API: rotas, corpo, 201 x 200, nulos e erro', () async {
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
            ? {'detail': 'Item de texto não encontrado.', 'codigo': 'texto_nao_encontrado'}
            : r.method == 'GET'
                ? {
                    'profissional_id': 'p1',
                    'itens': [
                      {
                        'texto_id': 't1',
                        'estado': 'removido',
                        'no_perfil': false,
                        'titulo': null,
                        'descricao': null,
                        'medida_id': 'm1',
                        'removido_em': '2026-11-29T10:00:00Z',
                        'aviso': 'Aviso com o texto.',
                      }
                    ],
                  }
                : {'id': 'm1'};
        return http.Response.bytes(utf8.encode(jsonEncode(corpo)), status);
      }),
    );
    await api.entrar('a@teste.local', 'senha-de-teste');
    final item = (await api.listarTextosPortfolio('p1')).single;
    expect(pedidos.last.url.path, '/v1/admin/medidas/portfolio/p1/textos');
    expect((item.titulo, item.descricao, item.noPerfil, item.aviso), (null, null, false, 'Aviso com o texto.'));
    status = 201;
    expect(await api.removerTextoPortfolio('p1', 't1', motivo: motivo), isFalse);
    expect(pedidos.last.url.path, '/v1/admin/medidas/portfolio/p1/textos/t1/remover');
    expect(jsonDecode(pedidos.last.body), {'motivo': motivo});
    status = 200;
    expect(await api.removerTextoPortfolio('p1', 't1', motivo: motivo, notaInterna: 'n'), isTrue);
    expect(jsonDecode(pedidos.last.body), {'motivo': motivo, 'nota_interna': 'n'});
    status = 404;
    await expectLater(api.removerTextoPortfolio('p1', 't1', motivo: motivo),
        throwsA(isA<ErroApi>().having((e) => e.mensagem, 'mensagem', 'Item de texto não encontrado.')));
  });
}
