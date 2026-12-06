// APP-EMU-ADITIVO: aditivo 'aprovado' (não pago) aparece como "Aguardando pagamento"
// e não entra no "Total atualizado do pedido"; apenas 'pago' soma.
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:trato/componentes/componentes.dart';
import 'package:trato/dados/cliente_api.dart';
import 'package:trato/dados/repositorios_api.dart';
import 'package:trato/dados/sessao.dart';
import 'package:trato/telas/pedidos/modelos.dart';
import 'package:trato/telas/pedidos/pedido_execucao_tela.dart';
import 'package:trato/tema/tema.dart';

import 'apoio/fontes.dart';

http.Response _json(Object corpo, [int status = 200]) => http.Response.bytes(
      utf8.encode(jsonEncode(corpo)),
      status,
      headers: const {'content-type': 'application/json; charset=utf-8'},
    );

RepositorioPedidosApi _repoComAditivo({
  required String estadoAditivo,
  required int valorAditivoCentavos,
  required int clientePagouCentavos,
}) {
  final api = ClienteApi(
    urlBase: 'https://api.teste',
    sessao: SessaoTrato()..entrar('token'),
    cliente: MockClient((req) async {
      if (req.url.path == '/v1/pedidos/p1') {
        return _json({
          'id': 'p1',
          'estado': 'em_andamento',
          'estado_nome': 'Em andamento',
          'cliente_id': 'c1',
          'aberto_em': '2026-12-05T10:00:00Z',
          'acoes_permitidas': <String>[],
          'descricao': 'Serviço elétrico',
        });
      }
      if (req.url.path == '/v1/pedidos/p1/saldo') {
        return _json({
          'cliente_pagou_centavos': clientePagouCentavos,
          'valor_contratado_centavos': 25000,
          'retido_centavos': clientePagouCentavos,
          'a_liberar_centavos': 0,
          'liberado_centavos': 0,
        });
      }
      if (req.url.path == '/v1/contratos/p1/aditivos') {
        return _json([
          {
            'id': 'ad1',
            'descricao': 'Troca de cabo extra',
            'valor_centavos': valorAditivoCentavos,
            'estado': estadoAditivo,
          },
        ]);
      }
      return _json([]);
    }),
  );
  return RepositorioPedidosApi(api);
}

void main() {
  setUpAll(carregarFontesTrato);

  group('RepositorioPedidosApi — total atualizado com aditivos', () {
    test('aditivo aprovado (não pago) exibe Aguardando pagamento e não entra no total atualizado',
        () async {
      final repo = _repoComAditivo(
        estadoAditivo: 'aprovado',
        valorAditivoCentavos: 3000,
        clientePagouCentavos: 25000,
      );
      final pedido = await repo.acompanhar('p1');

      expect(pedido.aditivos, hasLength(1));
      expect(pedido.aditivos.single.estado, 'aprovado');
      expect(pedido.aditivos.single.estadoTexto, 'Aguardando pagamento');
      expect(pedido.orcamentoCentavos, 25000);
      expect(pedido.totalAtualizadoCentavos, 25000);
    });

    test('aditivo pago exibe Pago e soma normalmente no total atualizado', () async {
      final repo = _repoComAditivo(
        estadoAditivo: 'pago',
        valorAditivoCentavos: 3000,
        clientePagouCentavos: 28000,
      );
      final pedido = await repo.acompanhar('p1');

      expect(pedido.aditivos, hasLength(1));
      expect(pedido.aditivos.single.estado, 'pago');
      expect(pedido.aditivos.single.estadoTexto, 'Pago');
      expect(pedido.orcamentoCentavos, 25000);
      expect(pedido.totalAtualizadoCentavos, 28000);
    });
  });

  group('PedidoExecucaoTela — cartão de valores e chips de aditivo', () {
    testWidgets('aditivo aprovado aparece separado como Aguardando pagamento com TipoStatus.alerta',
        (tester) async {
      const pedido = PedidoEmExecucao(
        numero: '#93E8',
        titulo: 'Serviço elétrico',
        etapas: [],
        fotos: [],
        estadoApi: 'em_andamento',
        orcamentoCentavos: 25000,
        totalAtualizadoCentavos: 25000,
        aditivos: [
          ItemResumoAditivo(
            id: 'ad1',
            descricao: 'Troca de cabo extra',
            valorCentavos: 3000,
            estado: 'aprovado',
            estadoTexto: 'Aguardando pagamento',
          ),
        ],
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: TemaTrato.claro,
          home: const PedidoExecucaoTela(pedido: pedido),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Total atualizado do pedido'), findsOneWidget);
      expect(find.text('R\$ 280,00'), findsNothing);
      expect(find.text('Aditivos pagos'), findsNothing);
      expect(find.text('Aguardando pagamento'), findsNWidgets(2));

      final chip = tester.widget<ChipStatus>(
        find.ancestor(
          of: find.text('Aguardando pagamento').last,
          matching: find.byType(ChipStatus),
        ),
      );
      expect(chip.tipo, TipoStatus.alerta);
    });

    testWidgets('aditivo pago entra em Aditivos pagos, soma no total e usa TipoStatus.sucesso',
        (tester) async {
      const pedido = PedidoEmExecucao(
        numero: '#93E8',
        titulo: 'Serviço elétrico',
        etapas: [],
        fotos: [],
        estadoApi: 'em_andamento',
        orcamentoCentavos: 25000,
        totalAtualizadoCentavos: 28000,
        aditivos: [
          ItemResumoAditivo(
            id: 'ad1',
            descricao: 'Troca de cabo extra',
            valorCentavos: 3000,
            estado: 'pago',
            estadoTexto: 'Pago',
          ),
        ],
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: TemaTrato.claro,
          home: const PedidoExecucaoTela(pedido: pedido),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Aditivos pagos'), findsOneWidget);
      expect(find.text('+ R\$ 30,00'), findsOneWidget);
      expect(find.text('Total atualizado do pedido'), findsOneWidget);
      expect(find.text('R\$ 280,00'), findsOneWidget);
      expect(find.text('Aguardando pagamento'), findsNothing);

      final chip = tester.widget<ChipStatus>(
        find.ancestor(
          of: find.text('Pago'),
          matching: find.byType(ChipStatus),
        ),
      );
      expect(chip.tipo, TipoStatus.sucesso);
    });
  });
}
