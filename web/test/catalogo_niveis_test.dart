import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:trato_web/dados/catalogo.dart';
import 'package:trato_web/dados/cliente_api.dart';
import 'package:trato_web/dados/pedidos.dart';
import 'package:trato_web/dados/sessao.dart';
import 'package:trato_web/telas/pedido/categorias_profissional.dart';
import 'package:trato_web/telas/pedido/detalhe_pedido.dart';
import 'package:trato_web/telas/pedido/tela_novo_pedido.dart';

const _catalogo = {
  'categorias': [
    {
      'id': 'g1',
      'nome': 'Casa',
      'ordem': 1,
      'servicos': [
        {
          'id': 's1',
          'nome': 'Eletricista',
          'presencial': true,
          'itens': [
            {'id': 'i1', 'nome': 'tomadas'},
            {'id': 'i2', 'nome': 'disjuntores', 'exige_registro': true},
          ],
        },
      ],
    },
  ],
};

/// API falsa em memória: nada sai para a rede.
RepositorioCatalogo _repo(
  List<http.Request> enviados, {
  bool semCatalogo = false,
  bool travado = false,
}) {
  final cliente = MockClient((r) async {
    enviados.add(r);
    final Object corpo = switch (r.url.path) {
      '/v1/catalogo' => _catalogo,
      '/v1/catalogo/cidades' => [
          {'id': 'c1', 'nome': 'Cidade', 'uf': 'MG'},
        ],
      '/v1/profissional/perfil' => {'grupo_ids': <String>[], 'categorias': <String>[]},
      '/v1/pedidos' => <String, Object>{},
      _ => <Object>[],
    };
    var status = semCatalogo && r.url.path == '/v1/catalogo' ? 404 : 200;
    if (travado && r.method == 'PATCH') status = 409;
    return http.Response(jsonEncode(corpo), status,
        headers: {'content-type': 'application/json; charset=utf-8'});
  });
  return RepositorioCatalogo(
    ClienteApi(urlBase: 'https://api.exemplo.invalid', sessao: SessaoTrato(), cliente: cliente),
  );
}

void _telaAlta(WidgetTester tester) {
  tester.view.physicalSize = const Size(900, 2400);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
}

void main() {
  test('Sem /v1/catalogo ou formato estranho, lista vazia', () async {
    expect(await _repo([], semCatalogo: true).grupos(), isEmpty);
    expect(lerCatalogo(const {'categorias': <Object>[]}), isEmpty);
    expect(lerCatalogo('x'), isEmpty);
  });

  testWidgets('Pedido exige subcategoria, avisa o registro e envia item_ids', (tester) async {
    _telaAlta(tester);
    final enviados = <http.Request>[];
    final repo = _repo(enviados);
    final grupos = lerCatalogo(_catalogo);
    await tester.pumpWidget(MaterialApp(home: TelaNovoPedido(catalogo: repo, grupos: grupos)));

    await tester.tap(find.text('Casa'));
    await tester.pump();
    await tester.tap(find.text('Eletricista'));
    await tester.pumpAndSettle();

    Future<void> preencher(String rotulo, String valor) =>
        tester.enterText(find.widgetWithText(TextFormField, rotulo), valor);
    await preencher('Descreva o serviço', 'Trocar peça');
    await preencher('Rua', 'Rua A');
    await preencher('Número', '1');
    await preencher('Bairro', 'Centro');
    await preencher('CEP', '35500-000');
    await tester.tap(find.byType(DropdownButtonFormField<String>));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Cidade · MG').last);
    await tester.pumpAndSettle();

    await tester.tap(find.text('Enviar pedido'));
    await tester.pumpAndSettle();
    expect(find.text('Escolha ao menos uma subcategoria.'), findsOneWidget);
    expect(enviados.where((r) => r.method == 'POST'), isEmpty);
    expect(find.text(avisoExigeRegistro), findsNothing);

    await tester.tap(find.text('disjuntores'));
    await tester.pump();
    expect(find.text(avisoExigeRegistro), findsOneWidget);
    await tester.tap(find.text('Enviar pedido'));
    await tester.pumpAndSettle();

    final post = enviados.singleWhere((r) => r.method == 'POST');
    final corpo = jsonDecode(post.body) as Map<String, dynamic>;
    expect(corpo['categoria_id'], 's1');
    expect(corpo['item_ids'], ['i2']);
    expect(post.headers['Idempotency-Key'], startsWith('pedido-web-'));
  });

  testWidgets('Profissional marca a categoria inteira e envia grupo_ids', (tester) async {
    _telaAlta(tester);
    final enviados = <http.Request>[];
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: CategoriasProfissional(repositorio: _repo(enviados))),
    ));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Casa'));
    await tester.pump();
    expect(find.text(avisoExigeRegistro), findsOneWidget);
    await tester.tap(find.text('Salvar categorias'));
    await tester.pumpAndSettle();

    final patch = enviados.singleWhere((r) => r.method == 'PATCH');
    expect(jsonDecode(patch.body), {'grupo_ids': ['g1']});
    expect(find.text('Categorias salvas.'), findsOneWidget);
  });

  testWidgets('409 na troca de categoria vira explicação e trava a escolha', (tester) async {
    _telaAlta(tester);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: CategoriasProfissional(repositorio: _repo([], travado: true))),
    ));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Casa'));
    await tester.pump();
    await tester.tap(find.text('Salvar categorias'));
    await tester.pumpAndSettle();

    expect(find.text(avisoCategoriasTravadas), findsOneWidget);
    expect(find.text('Salvar categorias'), findsNothing);
    expect(tester.widget<FilterChip>(find.byType(FilterChip)).selected, isFalse);
  });

  testWidgets('Detalhe mostra os itens e o aviso', (tester) async {
    await tester.pumpWidget(MaterialApp(
      home: DetalhePedido(
        carregar: () async => DadosPedido.deJson(const {
          'titulo': 'Eletricista',
          'descricao': 'Trocar peça',
          'itens': [
            {'id': 'i2', 'nome': 'disjuntores'},
          ],
          'exige_registro': true,
        }),
      ),
    ));
    await tester.pumpAndSettle();

    expect(find.text('Subcategorias'), findsOneWidget);
    expect(find.text('disjuntores'), findsOneWidget);
    expect(find.text(avisoExigeRegistro), findsOneWidget);
  });
}
