import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:trato_admin/componentes/base.dart';
import 'package:trato_admin/dados/api_http.dart';
import 'package:trato_admin/dados/modelos.dart';
import 'package:trato_admin/telas/ausencias_tela.dart';

import 'ajuda.dart';
import 'apoio/api_fake.dart';

/// Caso em análise sem registro de ausência: só dá para encerrar sem retenção.
const _motivo = 'Cliente respondeu no chat; encerrar.';

CasoAusencia _soChegada({List<String> anexos = const ['foto-da-chegada']}) => CasoAusencia(
      pedidoId: 'aus-chegada',
      status: CasoAusencia.emAnalise,
      chegadaEm: DateTime(2026, 11, 28, 9, 15),
      anexos: anexos,
    );

Finder _contem(String texto) => find.textContaining(texto, findRichText: true);
Finder _noModal(String texto) => find.descendant(of: find.byType(CorpoModal), matching: find.text(texto));

Future<void> _tocar(WidgetTester tester, Finder alvo) async {
  await rolarListaAte(tester, alvo);
  await tester.tap(alvo);
  await tester.pumpAndSettle();
}

Future<ApiFake> _abrir(WidgetTester tester, {String papel = 'mediador', double largura = 1400, ApiFake? api}) async {
  final fake = api ?? (ApiFake()..ausencias = [_soChegada()]);
  await abrirPainel(tester, papel: papel, api: fake, largura: largura, altura: largura < 600 ? 740 : 1000);
  if (largura < 600) {
    await tester.tap(find.byKey(const ValueKey('menu-mais')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Cliente ausente').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('PED-AUSCHEGA').first);
    await tester.pumpAndSettle();
  } else {
    await irPara(tester, 'ausencias');
  }
  return fake;
}

void main() {
  test('só é "só a chegada" em análise sem registro', () {
    expect(_soChegada().soAChegada, isTrue);
    expect(
        CasoAusencia(pedidoId: 'a', status: 'em_analise', chegadaEm: DateTime(2026), registradaEm: DateTime(2026))
            .soAChegada,
        isFalse);
    expect(CasoAusencia(pedidoId: 'a', status: 'aguardando_espera', chegadaEm: DateTime(2026)).soAChegada, isFalse);
  });

  for (final largura in [1400.0, 360.0]) {
    testWidgets('explica o caso e esconde aceitar e retenção em ${largura.toInt()} px', (tester) async {
      await _abrir(tester, largura: largura);
      await rolarListaAte(tester, _contem(kExplicacaoSoAChegada));
      expect(_contem(kExplicacaoSoAChegada), findsOneWidget);
      await rolarListaAte(tester, find.text('Revisar decisão'));
      for (final texto in ['Aceitar', 'Recusar', 'Escolher comprovantes', 'Escolha uma decisão.']) {
        expect(find.text(texto), findsNothing, reason: texto);
      }
      expect(find.widgetWithText(TextField, 'Retenção por custos comprovados (opcional)'), findsNothing);
      expect(_contem('Cliente justifica até'), findsNothing);
      expect(_contem('Nenhuma justificativa enviada'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('mostra a chegada, os anexos e abre as provas com motivo', (tester) async {
    await _abrir(tester);
    expect(_contem('28/11/2026'), findsWidgets);
    await rolarListaAte(tester, find.text('Anexos do caso'));
    expect(find.text('Anexos do caso'), findsOneWidget);
    await _tocar(tester, find.text('Ver provas'));
    expect(find.byType(CorpoModal), findsOneWidget);
  });

  // Termos 11.3: não há base para ler o chat neste caso, nem para quem tem a permissão.
  for (final papel in ['mediador', 'lider_suporte', 'administrador']) {
    testWidgets('$papel: sem botão nem texto que ofereça a conversa', (tester) async {
      final api = await _abrir(tester, papel: papel);
      await rolarListaAte(tester, find.text('Ver provas'));
      expect(find.text('Ver conversa'), findsNothing);
      await rolarListaAte(tester, find.text('Revisar decisão'));
      expect(find.text('Ver conversa'), findsNothing);
      expect(find.textContaining(RegExp(r'conversa|chat', caseSensitive: false), findRichText: true), findsNothing);
      expect(api.chamadasConversa, isEmpty);
    });
  }

  testWidgets('encerrar: pede motivo e confirmação e envia sem aceitar e sem retenção', (tester) async {
    final api = await _abrir(tester);
    await _tocar(tester, find.text('Revisar decisão'));
    expect(find.byType(CorpoModal), findsNothing); // sem motivo não abre
    final campo = find.widgetWithText(TextField, 'Motivo');
    await rolarListaAte(tester, campo);
    await tester.enterText(campo, _motivo);
    await tester.pumpAndSettle();
    await _tocar(tester, find.text('Revisar decisão'));
    expect(_noModal('Encerrar sem retenção?'), findsOneWidget);
    expect(_contem('justificativa?'), findsNothing);
    expect(api.ultimaDecisaoAusencia, isNull);
    await tester.tap(_noModal('Cancelar e reembolsar'));
    await tester.pumpAndSettle();
    final enviado = api.ultimaDecisaoAusencia!;
    expect((enviado['aceitar'], enviado['retencao'], enviado['retencaoJustificativa']), (false, 0, null));
    expect(enviado['comprovantes'], isEmpty);
    expect(enviado['justificativa'], _motivo);
  });

  testWidgets('quem só vê tem a explicação, sem decidir', (tester) async {
    await _abrir(tester, papel: 'atendente_n2');
    await rolarListaAte(tester, _contem('mas não decide'));
    expect(_contem(kExplicacaoSoAChegada), findsOneWidget);
    expect(find.text('Revisar decisão'), findsNothing);
    expect(find.text('Ver conversa'), findsNothing);
  });

  testWidgets('caso com ausência registrada continua com aceitar e recusar', (tester) async {
    await abrirPainel(tester, papel: 'mediador', secao: 'ausencias');
    await tester.tap(find.text('PED-AUSANALI').first);
    await tester.pumpAndSettle();
    await rolarListaAte(tester, find.text('Revisar decisão'));
    expect(find.text('Aceitar'), findsOneWidget);
    expect(find.text('Recusar'), findsOneWidget);
    expect(_contem(kExplicacaoSoAChegada), findsNothing);
    expect(find.text('Ver conversa'), findsNothing);
  });

  test('API: registrada_em nulo é lido como só a chegada', () async {
    final api = ApiAdminHttp(
      urlApi: 'http://api.teste',
      urlSupabase: 'http://supa.teste',
      chaveAnonSupabase: 'anon',
      cliente: MockClient((r) async {
        if (r.url.path == '/auth/v1/token') return http.Response('{"access_token":"t"}', 200);
        if (r.url.path == '/v1/admin/eu') return http.Response('{"id":"u","papel":"mediador"}', 200);
        return http.Response.bytes(
            utf8.encode(jsonEncode([
              {
                'pedido_id': 'p1',
                'status': 'em_analise',
                'chegada_em': '2026-11-28T12:15:00Z',
                'registrada_em': null,
                'justificativa_ate': null,
                'anexos': <String>[],
              }
            ])),
            200);
      }),
    );
    await api.entrar('a@teste.local', 'senha-de-teste');
    expect((await api.listarAusencias()).single.soAChegada, isTrue);
  });
}
