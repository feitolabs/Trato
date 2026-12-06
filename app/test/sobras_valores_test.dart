// APP-SOBRAS: contratado e reembolso no detalhe, "Total pago" e fases da contestação.
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:trato/dados/cliente_api.dart';
import 'package:trato/dados/repositorios_api.dart';
import 'package:trato/dados/sessao.dart';
import 'package:trato/telas/carteira/detalhe_valores_tela.dart';
import 'package:trato/telas/carteira/modelos.dart';
import 'package:trato/tema/tema.dart';

const _pedido = <String, Object?>{
  'id': 'p1',
  'estado': 'concluido',
  'estado_nome': 'Concluído',
  'cliente_id': 'c1',
  'profissional_id': null,
  'aberto_em': '2026-12-01T12:00:00Z',
  'acoes_permitidas': <String>[],
};

ClienteApi _api(Map<String, Object?> saldo) => ClienteApi(
      urlBase: 'https://api.teste',
      sessao: SessaoTrato()..entrar('t'),
      cliente: MockClient((r) async {
        final Object corpo = r.url.path.endsWith('/saldo')
            ? {
                'cliente_pagou_centavos': 10000,
                'retido_centavos': 0,
                'a_liberar_centavos': 10000,
                'liberado_centavos': 0,
                ...saldo,
              }
            : r.url.path == '/v1/pedidos/p1'
                ? _pedido
                : <Object>[];
        return http.Response.bytes(utf8.encode(jsonEncode(corpo)), 200,
            headers: const {'content-type': 'application/json'});
      }),
    );

const _valores = <String, Object?>{
  'valor_contratado_centavos': 15000,
  'reembolsado_centavos': 5000,
  'pago_centavos': 15000,
};

void main() {
  test('conclusão: "Total pago" é o pago_centavos', () async {
    expect(
        (await RepositorioPedidosApi(_api(_valores)).conclusao('p1'))
            .totalPagoCentavos,
        15000);
  });

  testWidgets('detalhe: contratado, reembolso e prazo para contestar',
      (t) async {
    final repo = RepositorioProfissionalApi(_api({
      ..._valores,
      'garantia_fase': 'prazo_de_contestacao',
      'garantia_contestar_ate': '2026-12-14T15:00:00Z',
    }));
    await t.pumpWidget(MaterialApp(
      theme: TemaTrato.claro,
      home: DetalheValoresTela(carregar: () => repo.valoresDoPedido('p1')),
    ));
    await t.pumpAndSettle();
    expect(find.text('Valor contratado'), findsOneWidget);
    expect(find.text('Reembolsado ao cliente'), findsOneWidget);
    expect(find.text('Aguardando o prazo para contestar a decisão, até 14/12.'),
        findsOneWidget);
    expect(find.byKey(const ValueKey('regra-liberacao')), findsNothing);
  });

  test('carteira: texto de cada fase; sem fase, como antes', () {
    String texto(String? fase) => textoDoRepasse(resumoCarteiraDoSaldo(
          liberadoCentavos: 0,
          retidoCentavos: 0,
          aLiberarCentavos: 100,
          aLiberarRetidoCentavos: 100,
          retidoPorGarantia: true,
          faseDaRetencao: textoDaFaseDaGarantia(fase, null),
        ));
    expect(texto('contestacao_em_analise'), 'Contestação em análise');
    expect(texto('prazo_de_contestacao'),
        'Aguardando o prazo para contestar a decisão');
    for (final fase in ['em_analise', null]) {
      expect(texto(fase), 'Repasse retido: relato de garantia em análise');
    }
  });
}
