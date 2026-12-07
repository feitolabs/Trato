// APP-EMU-0612: correções do relatório do emulador completo (06/12/2026).
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:trato/componentes/componentes.dart';
import 'package:trato/dados/cliente_api.dart';
import 'package:trato/dados/repositorios_api.dart';
import 'package:trato/dados/sessao.dart';
import 'package:trato/telas/carteira/carteira_tela.dart';
import 'package:trato/telas/carteira/modelos.dart' as carteira;
import 'package:trato/telas/comuns/resultado_esperado.dart';
import 'package:trato/telas/conclusao/avaliacao_tela.dart';
import 'package:trato/telas/disputa_acordo/acordo.dart';
import 'package:trato/telas/disputa_acordo/secao_acordo.dart';
import 'package:trato/telas/pedidos/modelos.dart';
import 'package:trato/telas/pedidos/pedido_execucao_tela.dart';
import 'package:trato/telas/profissional_inicio/inicio_profissional_tela.dart';
import 'package:trato/telas/profissional_inicio/modelos.dart' as inicio;
import 'package:trato/tema/tema.dart';

import 'apoio/fontes.dart';

class _ServicoAcordoFake implements ServicoAcordoDisputa {
  const _ServicoAcordoFake(this._situacao);

  final SituacaoDisputa _situacao;

  @override
  Future<SituacaoDisputa> ver(String pedidoId) async => _situacao;

  @override
  Future<SituacaoDisputa?> aceitar(String pedidoId, PropostaDisputa proposta) async => _situacao;
}

http.Response _json(Object corpo, [int status = 200]) => http.Response.bytes(
      utf8.encode(jsonEncode(corpo)),
      status,
      headers: const {'content-type': 'application/json; charset=utf-8'},
    );

void main() {
  setUpAll(carregarFontesTrato);

  group('1. Tema Escuro — Carteira e Início do profissional', () {
    testWidgets('Carteira no tema escuro mantém texto claro no card Disponível para saque',
        (tester) async {
      const dados = carteira.DadosCarteira(
        resumo: carteira.ResumoCarteira(
          disponivelCentavos: 0,
          textoPix: 'Cadastre sua conta Pix para receber',
          retidoCentavos: 41000,
          textoRetido: 'Serviços ainda não confirmados',
          aLiberarCentavos: 25000,
          textoALiberar: 'Automático em até 48 horas',
        ),
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: TemaTrato.escuro,
          home: const CarteiraTela(dados: dados, soExtrato: false),
        ),
      );
      await tester.pumpAndSettle();

      final rotulo = tester.widget<Text>(find.text('Disponível para saque'));
      final valor = tester.widget<Text>(find.text('R\$ 0,00'));
      final pix = tester.widget<Text>(find.text('Cadastre sua conta Pix para receber'));

      expect(rotulo.style?.color, CoresTrato.creme);
      expect(valor.style?.color, CoresTrato.creme);
      expect(pix.style?.color, CoresTrato.creme);
      expect(rotulo.style!.color!.computeLuminance(), greaterThan(0.7));
    });

    testWidgets(
        'Início do profissional no tema escuro mantém texto claro no card do próximo serviço',
        (tester) async {
      const dados = inicio.InicioProfissional(
        nome: 'Profissional',
        disponivelAgora: false,
        carteira: inicio.ResumoCarteira(retidoCentavos: 0, paraSacarCentavos: 0),
        pedidos: [],
        proximo: inicio.ProximoAtendimento(
          pedidoId: 'p1',
          quando: '06/12 · 00:24 às 01:24',
          titulo: 'Limpeza residencial · Cliente T.',
          endereco: 'Rua Teste, 100 · Centro',
          estadoApi: 'agendado',
        ),
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: TemaTrato.escuro,
          home: Scaffold(
            body: InicioProfissionalTela(
              dados: dados,
              aoAvisarACaminho: (_, __) async => const inicio.AvisoACaminho(enviado: true),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final titulo = tester.widget<Text>(find.text('Limpeza residencial · Cliente T.'));
      final endereco = tester.widget<Text>(find.text('Rua Teste, 100 · Centro'));
      final agora = tester.widget<Text>(find.byKey(const ValueKey('o-que-fazer-agora')));
      final chego = tester.widget<Text>(find.text('Chego em:'));

      expect(titulo.style?.color, CoresTrato.creme);
      expect(endereco.style?.color, CoresTrato.creme);
      expect(agora.style?.color, CoresTrato.creme);
      expect(chego.style?.color, CoresTrato.creme);
    });
  });

  group('2. Pedido em disputa (cliente)', () {
    testWidgets('PedidoExecucaoTela oculta Código de início e Relatar problema em em_disputa',
        (tester) async {
      const pedido = PedidoEmExecucao(
        numero: '#042B',
        titulo: 'Troca de chuveiro',
        etapas: [],
        fotos: [],
        estadoApi: 'em_disputa',
        codigoInicio: '123456',
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: TemaTrato.claro,
          home: PedidoExecucaoTela(
            pedido: pedido,
            aoAbrirProblema: () {},
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Código de início'), findsNothing);
      expect(find.text('123456'), findsNothing);
      expect(find.text('Relatar problema'), findsNothing);
    });

    test('RepositorioPedidosApi.acompanhar zera codigoInicio quando estado é em_disputa', () async {
      final api = ClienteApi(
        urlBase: 'https://api.teste',
        sessao: SessaoTrato()..entrar('token'),
        cliente: MockClient((req) async {
          if (req.url.path == '/v1/pedidos/p1') {
            return _json({
              'id': 'p1',
              'estado': 'em_disputa',
              'estado_nome': 'Em disputa',
              'cliente_id': 'c1',
              'aberto_em': '2026-12-05T10:00:00Z',
              'acoes_permitidas': <String>[],
              'descricao': 'Troca de chuveiro',
              'codigo_inicio': '654321',
            });
          }
          if (req.url.path.endsWith('/saldo')) {
            return _json({
              'cliente_pagou_centavos': 10000,
              'retido_centavos': 10000,
              'a_liberar_centavos': 0,
              'liberado_centavos': 0,
              'pago_centavos': 14000,
              'reembolsado_centavos': 4000,
            });
          }
          return _json([]);
        }),
      );
      final repo = RepositorioPedidosApi(api);
      final pedido = await repo.acompanhar('p1');
      expect(pedido.estadoApi, 'em_disputa');
      expect(pedido.codigoInicio, isNull);
    });
  });

  group('3. Fonte grande (1.3x) — Início do profissional', () {
    testWidgets('Badge de notificações não lidas (30) não fica cortado com textScaleFactor 1.3',
        (tester) async {
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = 1.3;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

      const dados = inicio.InicioProfissional(
        nome: 'Profissional',
        disponivelAgora: false,
        carteira: inicio.ResumoCarteira(retidoCentavos: 0, paraSacarCentavos: 0),
        pedidos: [],
        notificacoesNaoLidas: 30,
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: TemaTrato.claro,
          home: Scaffold(
            body: InicioProfissionalTela(
              dados: dados,
              aoAbrirNotificacoes: () {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      final badgeTexto = find.text('30');
      expect(badgeTexto, findsOneWidget);
      final rectTexto = tester.getRect(badgeTexto);
      expect(rectTexto.right, lessThanOrEqualTo(360));
      expect(rectTexto.top, greaterThanOrEqualTo(0));
      // O selo fica fora do CircleBorder do botão, para não recortar.
      final sino = find.byType(SinoNotificacoes);
      expect(sino, findsOneWidget);
      expect(find.descendant(of: sino, matching: find.byType(InkWell)), findsOneWidget);
    });
  });

  group('4. Avaliar após reembolso parcial', () {
    testWidgets(
        'dadosAvaliacao usa pago_centavos (bruto) quando disponível e exibe na AvaliacaoTela',
        (tester) async {
      final api = ClienteApi(
        urlBase: 'https://api.teste',
        sessao: SessaoTrato()..entrar('token'),
        cliente: MockClient((req) async {
          if (req.url.path == '/v1/pedidos/p1/saldo') {
            return _json({
              'cliente_pagou_centavos': 10000,
              'retido_centavos': 0,
              'a_liberar_centavos': 0,
              'liberado_centavos': 10000,
              'pago_centavos': 14000,
              'reembolsado_centavos': 4000,
            });
          }
          if (req.url.path == '/v1/pedidos/p1') {
            return _json({
              'id': 'p1',
              'estado': 'concluido',
              'estado_nome': 'Concluído',
              'cliente_id': 'c1',
              'aberto_em': '2026-12-05T10:00:00Z',
              'acoes_permitidas': <String>[],
              'descricao': 'Serviço',
              'profissional_nome': 'Carlos',
            });
          }
          if (req.url.path == '/v1/pedidos/p1/avaliacao') {
            return _json({'ja_avaliou': false});
          }
          return _json({});
        }),
      );
      final dados = await RepositorioPedidosApi(api).dadosAvaliacao('p1');
      expect(dados.valorLiberadoCentavos, 14000);

      await tester.pumpWidget(
        MaterialApp(
          theme: TemaTrato.claro,
          home: AvaliacaoTela(dados: dados),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Serviço confirmado · R\$ 140,00 pagos'), findsOneWidget);
    });

    test('dadosAvaliacao mantém fallback para cliente_pagou_centavos sem pago_centavos', () async {
      final api = ClienteApi(
        urlBase: 'https://api.teste',
        sessao: SessaoTrato()..entrar('token'),
        cliente: MockClient((req) async {
          if (req.url.path == '/v1/pedidos/p1/saldo') {
            return _json({
              'cliente_pagou_centavos': 10000,
              'retido_centavos': 0,
              'a_liberar_centavos': 0,
              'liberado_centavos': 10000,
            });
          }
          if (req.url.path == '/v1/pedidos/p1') {
            return _json({
              'id': 'p1',
              'estado': 'concluido',
              'estado_nome': 'Concluído',
              'cliente_id': 'c1',
              'aberto_em': '2026-12-05T10:00:00Z',
              'acoes_permitidas': <String>[],
              'descricao': 'Serviço',
              'profissional_nome': 'Carlos',
            });
          }
          return _json({});
        }),
      );
      final dados = await RepositorioPedidosApi(api).dadosAvaliacao('p1');
      expect(dados.valorLiberadoCentavos, 10000);
    });
  });

  group('5. Pedido após acordo de disputa', () {
    testWidgets('oculta subtítulo no futuro quando disputa está encerrada por acordo',
        (tester) async {
      const servico = _ServicoAcordoFake(
        SituacaoDisputa(
          estado: 'acordo',
          pedidoDoCliente: 'Devolução parcial',
          acordo: AcordoDisputa(reembolsoCentavos: 4000, liberadoCentavos: 10000),
        ),
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: TemaTrato.claro,
          home: const Scaffold(
            body: SecaoAcordoDisputa(
              servico: servico,
              pedidoId: 'p1',
              profissional: false,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Disputa encerrada por acordo'), findsOneWidget);
      expect(find.text('Você pediu: Devolução parcial'), findsOneWidget);
      expect(find.text(avisoEscolhaDoCliente), findsNothing);
    });

    testWidgets('mantém subtítulo no futuro enquanto disputa está aberta', (tester) async {
      const servico = _ServicoAcordoFake(
        SituacaoDisputa(
          estado: 'aberta',
          pedidoDoCliente: 'Devolução parcial',
        ),
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: TemaTrato.claro,
          home: const Scaffold(
            body: SecaoAcordoDisputa(
              servico: servico,
              pedidoId: 'p1',
              profissional: false,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Você pediu: Devolução parcial'), findsOneWidget);
      expect(find.text(avisoEscolhaDoCliente), findsOneWidget);
    });
  });

  group('6. Ações duplicadas de agenda no pedido', () {
    testWidgets('não duplica Remarcar visita quando secaoReagendamento está presente (agendado)',
        (tester) async {
      const pedido = PedidoEmExecucao(
        numero: '#6C0C',
        titulo: 'Troca de torneira',
        etapas: [],
        fotos: [],
        estadoApi: 'agendado',
        visita: 'Qui, 10/12 · 14h às 16h',
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: TemaTrato.claro,
          home: PedidoExecucaoTela(
            pedido: pedido,
            secaoReagendamento: const Text('Reagendar'),
            aoRemarcarVisita: () {},
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Reagendar'), findsOneWidget);
      expect(find.text('Remarcar visita'), findsNothing);
    });

    testWidgets(
        'não duplica Sugerir horário da visita quando secaoReagendamento está presente (pago sem data)',
        (tester) async {
      const pedido = PedidoEmExecucao(
        numero: '#C266',
        titulo: 'Troca de torneira',
        etapas: [],
        fotos: [],
        estadoApi: 'pago_e_retido',
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: TemaTrato.claro,
          home: PedidoExecucaoTela(
            pedido: pedido,
            secaoReagendamento: const Text('Agendar'),
            aoRemarcarVisita: () {},
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Agendar'), findsOneWidget);
      expect(find.text('Sugerir horário da visita'), findsNothing);
    });
  });
}
