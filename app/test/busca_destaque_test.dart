import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:trato/dados/cliente_api.dart';
import 'package:trato/dados/repositorios_catalogo_api.dart';
import 'package:trato/dados/sessao.dart';
import 'package:trato/telas/catalogo/pecas_catalogo.dart';
import 'package:trato/tema/tema.dart';

void main() {
  testWidgets('destaque_indicacao vira etiqueta; ausente = sem etiqueta', (t) async {
    final api = ClienteApi(
      urlBase: 'https://api.teste/',
      sessao: SessaoTrato()..entrar('valor-de-teste'),
      cliente: MockClient((r) async => http.Response(
            jsonEncode(r.url.path == '/v1/profissionais'
                ? {
                    'itens': [
                      {'id': 'p1', 'nome': 'Ana Souza', 'destaque_indicacao': true},
                      {'id': 'p2', 'nome': 'Bia Lima'},
                    ],
                  }
                : <Object>[]),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          )),
    );
    final lista = (await t.runAsync(() => RepositorioCatalogoApi(api).buscar('eletricista')))!;
    expect([for (final p in lista) p.destaqueIndicacao], [true, false]);

    await t.pumpWidget(MaterialApp(
      theme: TemaTrato.claro,
      home: Scaffold(
        body: ListView(
          children: [for (final p in lista) CartaoProfissional(profissional: p, aoAbrir: () {})],
        ),
      ),
    ));
    await t.pump();
    expect(find.text('Destaque por indicação'), findsOneWidget);
  });
}
