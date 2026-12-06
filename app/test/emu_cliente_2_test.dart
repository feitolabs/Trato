// APP-EMU-2: contagem de orçamentos na lista e textos da carteira conforme o estado.
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:trato/dados/cliente_api.dart';
import 'package:trato/dados/repositorios_api.dart';
import 'package:trato/dados/sessao.dart';
import 'package:trato/telas/carteira/modelos.dart';

ClienteApi _api(Object corpo) => ClienteApi(
      urlBase: 'https://api.teste',
      sessao: SessaoTrato()..entrar('t'),
      cliente: MockClient((r) async => http.Response.bytes(
          utf8.encode(jsonEncode(corpo)), 200,
          headers: const {'content-type': 'application/json'})),
    );

void main() {
  for (final (n, texto) in <(Object?, String)>[
    (2, 'Orçamentos recebidos (2)'),
    (0, 'Aguardando orçamentos'),
    (null, 'Aguardando orçamentos'),
  ]) {
    test('lista do cliente com orcamentos_recebidos=$n', () async {
      final lista = await RepositorioPedidosApi(_api([
        {
          'id': 'abcd1234',
          'estado': 'aberto',
          'estado_nome': 'Aberto',
          'cliente_id': 'c1',
          'profissional_id': null,
          'aberto_em': '2026-12-05T12:00:00Z',
          'orcamentos_recebidos': n,
          'acoes_permitidas': <String>[],
        }
      ])).listar();
      expect(lista.emAndamento.single.statusTexto, texto);
    });
  }

  test('extrato: a entrada do pagamento não aparece como retida nem confirmada',
      () async {
    Map<String, Object?> linha(String tipo) => {
          'id': tipo,
          'pedido_id': 'abcd1234',
          'tipo': tipo,
          'valor_centavos': 100,
          'data': '2026-12-05T12:00:00Z',
          'estorno_de': null,
        };
    final itens = await RepositorioProfissionalApi(_api({
      'itens': [linha('retencao'), linha('repasse')],
      'total': 2,
    })).extrato();
    expect(itens.first.titulo, endsWith('entrada do pagamento'));
    expect(itens.first.status, StatusExtrato.registrado);
    expect(itens.last.status, StatusExtrato.liberado);
  });

  test('regra do repasse sem data segue os saldos do servidor', () {
    const espera = 'Cai na sua conta depois que o cliente confirmar o serviço';
    expect(textoRegraLiberacao(null), espera);
    expect(textoRegraLiberacao(null, retidoCentavos: 100, aLiberarCentavos: 50),
        startsWith('O que já foi confirmado'));
    expect(
        textoRegraLiberacao(null, retidoCentavos: 0, aLiberarCentavos: 33000),
        startsWith('Serviço confirmado'));
    expect(textoRegraLiberacao(null, retidoCentavos: 0, aLiberarCentavos: 0),
        espera);
    expect(
        textoRegraLiberacao(null,
            retidoCentavos: 0, aLiberarCentavos: 0, liberadoCentavos: 100),
        startsWith('Nenhum valor esperando'));
  });
}
