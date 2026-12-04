// APP-MEI-30D: aviso da data em que o MEI passa a ser exigido.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:trato/telas/profissional_mei/aviso_bloqueio_mei.dart';
import 'package:trato/telas/profissional_mei/mei.dart';
import 'package:trato/telas/profissional_mei/meu_cnpj_tela.dart';
import 'package:trato/telas/fluxo/rotas.dart';
import 'package:trato/tema/tema.dart';

import 'apoio/exemplos/demo.dart';
import 'apoio/fontes.dart';

class _Mei implements ServicoMei {
  _Mei(this.json);

  Map<String, dynamic> json;

  @override
  Future<DadosMei> carregar() async => DadosMei.deJson(json);

  @override
  Future<DadosMei> validar(String cnpjSoDigitos) => carregar();
}

const _comData = <String, dynamic>{
  'mei_status': 'nao_informado',
  'pode_orcar_e_receber': true,
  'bloqueio_a_partir_de': '2027-01-05',
  'bloqueio_ativo': false,
};

final _aviso = find.byKey(const Key('aviso-bloqueio-mei'));

void main() {
  setUpAll(carregarFontesTrato);

  for (final (nome, json, aparece) in <(String, Map<String, dynamic>, bool)>[
    ('com data e sem MEI', _comData, true),
    ('MEI inválido', {..._comData, 'mei_status': 'invalido'}, true),
    ('MEI válido', {..._comData, 'mei_status': 'valido'}, false),
    ('bloqueio já ativo', {..._comData, 'bloqueio_ativo': true}, false),
    ('sem data', {..._comData, 'bloqueio_a_partir_de': null}, false),
    ('backend antigo', {'mei_status': 'nao_informado'}, false),
  ]) {
    testWidgets('aviso: $nome', (t) async {
      await t.pumpWidget(MaterialApp(
        theme: TemaTrato.claro,
        home: Scaffold(body: AvisoBloqueioMei(servico: _Mei(json))),
      ));
      await t.pumpAndSettle();
      expect(_aviso, aparece ? findsOneWidget : findsNothing);
      if (aparece) expect(find.textContaining('05/01/2027'), findsOneWidget);
    });
  }

  testWidgets(
      'início do profissional: aviso leva ao Meu MEI, com a ajuda para abrir',
      (t) async {
    t.view.physicalSize = const Size(320, 640);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    ligarDemoNosTestes();
    RotasTrato.repos = repositoriosDemo(mei: _Mei(_comData));
    await t.pumpWidget(
      MaterialApp(
          theme: TemaTrato.claro,
          home: RotasTrato.cascaProfissionalParaTeste()),
    );
    await t.pumpAndSettle();
    await t.ensureVisible(find.text('Abrir Meu MEI'));
    await t.pumpAndSettle();
    await t.tap(find.text('Abrir Meu MEI'));
    await t.pumpAndSettle();
    expect(find.byType(MeuCnpjTela), findsOneWidget);
    // Pode orçar (bloqueio não começou), mas sem MEI válido: a ajuda para abrir continua.
    expect(find.byKey(const Key('botao-abrir-mei'), skipOffstage: false),
        findsOneWidget);
    expect(t.takeException(), isNull);
    await t.pumpWidget(const SizedBox());
  });

  for (final (nome, extra, esperado)
      in <(String, Map<String, dynamic>, String?)>[
    (
      'antes, com data',
      {'bloqueio_ativo': false, 'bloqueio_a_partir_de': '2027-01-05'},
      'A partir de 05/01/2027, sem MEI você não poderá enviar orçamentos.',
    ),
    (
      'antes, sem data',
      {'bloqueio_ativo': false, 'bloqueio_a_partir_de': null},
      'O MEI será exigido para enviar orçamentos; avisaremos a data antes.',
    ),
    (
      'bloqueio ativo',
      {'bloqueio_ativo': true, 'bloqueio_a_partir_de': '2026-01-05'},
      null
    ),
    ('campos ausentes', <String, dynamic>{}, null),
  ]) {
    testWidgets('texto do Meu MEI: $nome', (t) async {
      t.view.physicalSize = const Size(390, 1600);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      await t.pumpWidget(MaterialApp(
        theme: TemaTrato.claro,
        home: MeuCnpjTela(
            servico: _Mei({'mei_status': 'nao_informado', ...extra})),
      ));
      await t.pumpAndSettle();
      for (final atual in const [
        'Sem MEI você não consegue enviar orçamentos.',
        'Sem um MEI ativo você não consegue enviar orçamentos.',
      ]) {
        expect(
            find.text(atual), esperado == null ? findsOneWidget : findsNothing);
      }
      if (esperado != null) expect(find.text(esperado), findsNWidgets(2));
    });
  }
}
