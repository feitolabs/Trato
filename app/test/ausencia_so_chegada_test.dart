// APP-VALOR-PRESO (Termos 7.6): o cliente respondeu no chat e o servidor mandou o caso para a
// equipe só com a chegada (`em_analise`, `registrada_em` vazio, 409 com `detail`).
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:trato/componentes/componentes.dart';
import 'package:trato/dados/cliente_api.dart';
import 'package:trato/dados/erros.dart';
import 'package:trato/dados/repositorios_api.dart';
import 'package:trato/dados/sessao.dart';
import 'package:trato/telas/ausencia/ausencia_tela.dart';
import 'package:trato/telas/ausencia/modelos.dart';
import 'package:trato/telas/desistencia/desistir_tela.dart';
import 'package:trato/telas/desistencia/modelos.dart';
import 'package:trato/telas/fluxo/rotas.dart';
import 'package:trato/telas/pedidos/modelos.dart';
import 'package:trato/telas/profissional/check_in_tela.dart';
import 'package:trato/tema/tema.dart';

import 'apoio/exemplos/dados/repositorios_fake.dart';
import 'apoio/exemplos/demo.dart';
import 'apoio/exemplos/telas/profissional/servico_check_in_fake.dart';
import 'apoio/fontes.dart';

const _detalhe = 'O cliente respondeu depois da sua chegada, então não cabe cliente ausente. '
    'O caso foi para a análise da equipe, com o registro da chegada e a conversa. Nada foi '
    'cobrado nem decidido. Se o cliente passar o Código de Início, faça o check-in.';

CasoAusencia _doServidor(String status, {String? registradaEm, String? decisao}) =>
    CasoAusencia.deJson({
      'status': status,
      'chegada_em': '2026-11-28T17:00:00Z',
      'pode_registrar_em': '2026-11-28T17:20:00Z',
      'registrada_em': registradaEm,
      'justificativa_ate': null,
      'justificativa_texto': null,
      'decisao': decisao,
    });

class _Servico extends ServicoCheckInFake implements ServicoChegadaAusencia {
  CasoAusencia caso = _doServidor('aguardando_espera');
  var tentativas = 0;

  @override
  Future<CasoAusencia?> casoDeAusencia() async => caso;

  @override
  Future<CasoAusencia?> registrarChegada() async => caso;

  @override
  Future<void> avisarClienteAusente() async {
    tentativas++;
    caso = _doServidor('em_analise');
    throw const ErroTrato(TipoErro.recusado, _detalhe, codigoHttp: 409);
  }
}

/// Pedido agendado do cliente, com o caso na equipe só com a chegada.
class _Pedidos extends RepositorioPedidosFake {
  _Pedidos({this.situacao});

  final SituacaoDesistencia? situacao;
  final cancelamentos = <(String, String)>[];
  final desistencias = <String>[];

  @override
  Future<PedidoEmExecucao> acompanhar(String pedidoId) async => const PedidoEmExecucao(
        numero: '#AB12',
        titulo: 'Visita marcada',
        etapas: [
          EtapaLinhaDoTempo(titulo: 'Contratado', detalhe: '', estado: EstadoEtapa.atual),
        ],
        fotos: [],
        estadoApi: 'agendado',
        // Como o repositório real em um pedido agendado.
        podeVerConclusao: false,
      );

  @override
  Future<CasoAusencia?> casoDeAusencia(String pedidoId) async => _doServidor('em_analise');

  @override
  Future<SituacaoDesistencia?> situacaoDesistencia(String pedidoId) async => situacao;

  @override
  Future<void> cancelar(String pedidoId, String motivo) async =>
      cancelamentos.add((pedidoId, motivo));

  @override
  Future<RegistroDesistencia> desistir(String pedidoId, String motivo) async {
    desistencias.add(pedidoId);
    return const RegistroDesistencia(protocolo: 'D-1', situacao: 'reembolso_integral');
  }
}

void _janela(WidgetTester t) {
  t.view.physicalSize = const Size(320, 568);
  t.view.devicePixelRatio = 1;
  t.platformDispatcher.textScaleFactorTestValue = 1.3;
  addTearDown(t.view.reset);
  addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
}

Widget _app(Widget tela) => MaterialApp(theme: TemaTrato.claro, home: tela);

Future<void> _tocar(WidgetTester t, Finder alvo) async {
  await t.ensureVisible(alvo);
  await t.pumpAndSettle();
  await t.tap(alvo);
  await t.pumpAndSettle();
}

void main() {
  setUpAll(carregarFontesTrato);

  testWidgets('profissional: 409 vira aviso com o detail e o check-in com código continua',
      (t) async {
    _janela(t);
    final s = _Servico();
    var iniciou = false;
    await t.pumpWidget(_app(CheckInTela(
      servico: s,
      tituloBarra: 'Pedido',
      aoIniciar: () => iniciou = true,
    )));
    await t.pumpAndSettle();
    await _tocar(t, find.byKey(const Key('registrar-cliente-ausente')));
    await t.tap(find.text('Confirmar ausência'));
    await t.pumpAndSettle();

    expect(s.tentativas, 1);
    expect(
      find.descendant(of: find.byKey(const Key('aviso-ausencia')), matching: find.text(_detalhe)),
      findsOneWidget,
    );
    expect(find.text('Em análise pela equipe'), findsOneWidget);
    expect(find.textContaining('Justificativa'), findsNothing);
    expect(find.textContaining('justificativa'), findsNothing);
    expect(find.byKey(const Key('erro-ausencia')), findsNothing);
    expect(find.byKey(const Key('registrar-cliente-ausente')), findsNothing);
    expect(find.byKey(const Key('cliente-ausente')), findsNothing);
    expect(find.textContaining('Ocorrência de cliente ausente registrada'), findsNothing);

    // O check-in segue na mesma tela.
    for (final acao in ['Tirar foto', 'Localizar']) {
      await _tocar(t, find.text(acao));
    }
    await t.ensureVisible(find.byType(TextField));
    await t.enterText(find.byType(TextField), '4821');
    await t.pumpAndSettle();
    await t.tap(find.widgetWithText(BotaoPrimario, 'Iniciar serviço'));
    await t.pumpAndSettle();
    expect(s.codigosEnviados, ['4821']);
    expect(iniciou, isTrue);
    expect(t.takeException(), isNull);
    await t.pumpWidget(const SizedBox());
  });

  for (final profissional in [true, false]) {
    final lado = profissional ? 'profissional' : 'cliente';

    testWidgets('$lado: em análise sem registro não tem formulário nem fala em justificativa',
        (t) async {
      _janela(t);
      var envios = 0;
      await t.pumpWidget(_app(AusenciaTela(
        carregar: () async => _doServidor('em_analise'),
        profissional: profissional,
        // Mesmo com as ações ligadas, o formulário não aparece.
        enviar: (_, __) async {
          envios++;
          return _doServidor('em_analise');
        },
        contestar: (_, __) async => _doServidor('em_analise'),
        capturarFoto: () async => null,
      )));
      await t.pumpAndSettle();
      expect(find.text('Análise da equipe'), findsOneWidget);
      expect(find.text('Cliente ausente'), findsNothing);
      expect(find.text('Em análise pela equipe'), findsOneWidget);
      expect(find.byType(TextField), findsNothing);
      expect(find.byKey(const Key('enviar-justificativa')), findsNothing);
      expect(find.textContaining('Justificativa', skipOffstage: false), findsNothing);
      expect(find.textContaining('justificativa', skipOffstage: false), findsNothing);
      expect(envios, 0);
      expect(t.takeException(), isNull);
    });

    testWidgets('$lado: no pedido, o cartão só oferece "Ver registro"', (t) async {
      _janela(t);
      await t.pumpWidget(_app(Scaffold(
        body: SingleChildScrollView(
          child: SecaoAusencia(
            carregar: () async => _doServidor('em_analise'),
            profissional: profissional,
            aoAbrir: () {},
          ),
        ),
      )));
      await t.pumpAndSettle();
      expect(find.text('Em análise pela equipe'), findsOneWidget);
      expect(find.text('Ver registro'), findsOneWidget);
      expect(find.text('Enviar justificativa'), findsNothing);
      expect(t.takeException(), isNull);
    });
  }

  testWidgets('barra da tela: troca só sem registro, antes e depois da análise', (t) async {
    _janela(t);
    const em = '2026-11-28T17:21:00Z';
    for (final (status, registrada, titulo) in [
      ('em_analise', null, 'Análise da equipe'),
      ('justificativa_recusada', null, 'Análise da equipe'),
      ('em_analise', em, 'Cliente ausente'),
      ('justificativa_recusada', em, 'Cliente ausente'),
      ('aguardando_espera', null, 'Cliente ausente'),
    ]) {
      await t.pumpWidget(const SizedBox());
      await t.pumpWidget(_app(AusenciaTela(
        carregar: () async => _doServidor(status, registradaEm: registrada),
        profissional: false,
      )));
      await t.pumpAndSettle();
      expect(find.text(titulo), findsOneWidget, reason: '$status $registrada');
      expect(
        find.text(titulo == 'Cliente ausente' ? 'Análise da equipe' : 'Cliente ausente'),
        findsNothing,
        reason: '$status $registrada',
      );
      expect(t.takeException(), isNull);
    }
  });

  group('cliente com o caso em análise sem registro ainda cancela (rota real do pedido)', () {
    Future<void> abrirPedido(WidgetTester t, _Pedidos repo) async {
      _janela(t);
      final antes = RotasTrato.repos;
      addTearDown(() => RotasTrato.repos = antes);
      RotasTrato.repos = repositoriosDemo(pedidos: repo);
      await t.pumpWidget(_app(Builder(
        builder: (c) => Scaffold(
          body: TextButton(
            onPressed: () => RotasTrato.abrirServico(c, 'ped-1'),
            child: const Text('abrir'),
          ),
        ),
      )));
      await t.tap(find.text('abrir'));
      await t.pumpAndSettle();
      // O cartão do caso está no pedido.
      await t.scrollUntilVisible(find.text('Em análise pela equipe'), 100,
          scrollable: find.byType(Scrollable).first);
    }

    Future<void> verETocar(WidgetTester t, Finder alvo) async {
      await t.scrollUntilVisible(alvo, 150, scrollable: find.byType(Scrollable).first);
      await _tocar(t, alvo);
    }

    testWidgets('sem desistência no servidor: "Cancelar pedido" envia o motivo', (t) async {
      final repo = _Pedidos();
      await abrirPedido(t, repo);
      await verETocar(t, find.text('Cancelar pedido'));
      expect(find.text('Cancelar o pedido?'), findsOneWidget);
      await t.enterText(
        find.widgetWithText(TextField, 'Motivo do cancelamento'),
        'Não vou poder receber',
      );
      await t.tap(find.widgetWithText(TextButton, 'Cancelar pedido').last);
      await t.pumpAndSettle();
      expect(repo.cancelamentos, [('ped-1', 'Não vou poder receber')]);
      expect(find.text('Pedido cancelado'), findsOneWidget);
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox());
    });

    testWidgets('servidor deixa desistir: "Desistir do pedido" confirma', (t) async {
      final repo = _Pedidos(
        situacao: const SituacaoDesistencia(
          efeito: EfeitoDesistencia.reembolsoIntegral,
          podeDesistir: true,
        ),
      );
      await abrirPedido(t, repo);
      await verETocar(t, find.byKey(const ValueKey('desistir-do-pedido')));
      expect(find.byType(DesistirTela), findsOneWidget);
      final confirmar = find.byKey(const Key('confirmar-desistencia'));
      await t.scrollUntilVisible(confirmar, 150,
          scrollable: find
              .descendant(of: find.byType(DesistirTela), matching: find.byType(Scrollable))
              .first);
      await _tocar(t, confirmar);
      expect(repo.desistencias, ['ped-1']);
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox());
    });
  });

  test('títulos: sem registro não há justificativa; com registro nada muda', () {
    String titulo(CasoAusencia c) => tituloAusencia(c, profissional: false);
    expect(titulo(_doServidor('em_analise')), 'Em análise pela equipe');
    expect(titulo(_doServidor('justificativa_recusada', decisao: 'Sem retenção.')),
        'Análise da equipe encerrada');
    const em = '2026-11-28T17:21:00Z';
    expect(titulo(_doServidor('em_analise', registradaEm: em)), 'Justificativa em análise');
    expect(titulo(_doServidor('justificativa_recusada', registradaEm: em)),
        'Justificativa não aceita');
  });

  test('API: o 409 chega com o detail e o código HTTP', () async {
    final api = ClienteApi(
      urlBase: 'https://api.teste',
      sessao: SessaoTrato()..entrar('t'),
      cliente: MockClient((r) async => http.Response.bytes(
          utf8.encode(jsonEncode({'detail': _detalhe})), 409,
          headers: const {'content-type': 'application/json'})),
    );
    final servico = RepositorioProfissionalApi(api).servicoCheckIn('p1', remoto: true);
    await expectLater(
      servico.avisarClienteAusente(),
      throwsA(isA<ErroTrato>()
          .having((e) => e.mensagem, 'mensagem', _detalhe)
          .having((e) => e.codigoHttp, 'codigoHttp', 409)),
    );
  });
}
