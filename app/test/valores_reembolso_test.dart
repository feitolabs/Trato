// APP-FINAL-VALORES: contratado não muda com reembolso; retido não promete prazo automático.
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:trato/dados/cliente_api.dart';
import 'package:trato/dados/repositorios_api.dart';
import 'package:trato/dados/sessao.dart';
import 'package:trato/telas/carteira/modelos.dart';

ClienteApi _api(Object Function(String caminho) responder) => ClienteApi(
      urlBase: 'https://api.teste',
      sessao: SessaoTrato()..entrar('t'),
      cliente: MockClient((r) async => http.Response.bytes(
          utf8.encode(jsonEncode(responder(r.url.path))), 200,
          headers: const {'content-type': 'application/json'})),
    );

void main() {
  test('extrato: reembolso ao cliente sai negativo e não como liberado',
      () async {
    final itens = await RepositorioProfissionalApi(_api((_) => {
          'itens': [
            {
              'id': 'l1',
              'pedido_id': 'abcd1234',
              'tipo': 'reembolso',
              'valor_centavos': 5000,
              'data': '2026-12-05T12:00:00Z',
              'estorno_de': null,
            }
          ],
          'total': 1,
        })).extrato();
    expect(itens.single.titulo, endsWith('reembolso ao cliente'));
    expect(itens.single.liquidoCentavos, -5000);
    expect(itens.single.status, StatusExtrato.registrado);
  });

  test(
      'conclusão: orçamento é o contratado; reembolso à parte; total é o do servidor',
      () async {
    final resumo = await RepositorioPedidosApi(_api((c) {
      if (c.endsWith('/saldo')) {
        return {
          'cliente_pagou_centavos': 10000,
          'retido_centavos': 0,
          'a_liberar_centavos': 0,
          'liberado_centavos': 10000,
          'valor_contratado_centavos': 15000,
          'reembolsado_centavos': 5000,
        };
      }
      if (c == '/v1/pedidos/p1') {
        return {
          'id': 'p1',
          'estado': 'concluido',
          'estado_nome': 'Concluído',
          'cliente_id': 'c1',
          'profissional_id': null,
          'aberto_em': '2026-12-01T12:00:00Z',
          'acoes_permitidas': <String>[],
        };
      }
      return <Object>[];
    })).conclusao('p1');
    expect(resumo.orcamentoCentavos, 15000);
    expect(resumo.reembolsadoCentavos, 5000);
    expect(resumo.totalPagoCentavos, 10000);
  });

  test('carteira: parte retida não diz "Automático em até"', () {
    ResumoCarteira r(int retido, bool garantia) => resumoCarteiraDoSaldo(
          liberadoCentavos: 0,
          retidoCentavos: 0,
          aLiberarCentavos: 15000,
          aLiberarRetidoCentavos: retido,
          retidoPorGarantia: garantia,
        );
    expect(textoDoRepasse(r(0, false)), contains('Automático em até'));
    expect(textoDoRepasse(r(15000, true)),
        'Repasse retido: relato de garantia em análise');
    expect(textoDoRepasse(r(15000, false)),
        'Repasse retido: em análise pela equipe');
    expect(
        textoDoRepasse(r(5000, true)), contains('retidos: relato de garantia'));
    expect(textoDoRepasse(r(5000, true)), contains('O restante: Automático'));
  });
}
