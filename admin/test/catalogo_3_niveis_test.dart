import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:trato_admin/telas/busca_tela.dart' show kMarcaRegistro;

import 'ajuda.dart';
import 'api_http_test.dart' show criar, servidorLogavel;
import 'apoio/api_fake.dart';

Future<void> abrirAba(WidgetTester tester, String aba, {ApiFake? api, double largura = 1400}) async {
  await abrirPainel(tester, api: api, largura: largura, secao: largura < 600 ? null : 'busca');
  if (largura < 600) {
    // No celular "Busca" fica na barra de baixo ou dentro de "Mais".
    final direto = find.byKey(const ValueKey('menu-busca'));
    if (direto.evaluate().isNotEmpty) {
      await tester.tap(direto.last);
      await tester.pumpAndSettle();
    } else {
      await tester.tap(find.byKey(const ValueKey('menu-mais')));
      await tester.pumpAndSettle();
      await tocarNoMais(tester, 'busca');
    }
  }
  await tester.ensureVisible(find.text(aba));
  await tester.tap(find.text(aba));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('catálogo mostra categoria, serviço, itens e a marca de registro', (tester) async {
    await abrirAba(tester, 'Catálogo');
    expect(find.text('Categoria: Casa e reparos'), findsOneWidget);
    expect(find.text('Eletricista'), findsOneWidget);
    expect(find.text('Itens: tomadas, disjuntores (pode exigir registro)'), findsOneWidget);
    expect(find.text('Consultoria jurídica'), findsOneWidget);
    expect(find.text('Sem itens ativos.'), findsOneWidget);
    expect(find.text(kMarcaRegistro), findsOneWidget);
  });

  testWidgets('catálogo vazio mostra o estado de indisponível', (tester) async {
    await abrirAba(tester, 'Catálogo', api: ApiFake()..catalogo = const []);
    expect(find.text('Catálogo em 3 níveis indisponível.'), findsOneWidget);
  });

  testWidgets('pedido mostra os itens e a marca só quando vêm', (tester) async {
    await abrirAba(tester, 'Pedidos');
    expect(find.text('Itens: disjuntores, tomadas'), findsOneWidget);
    expect(find.text(kMarcaRegistro), findsOneWidget);
    expect(find.textContaining('Itens:'), findsOneWidget);
  });

  testWidgets('catálogo em 360 px não estoura o layout', (tester) async {
    await abrirAba(tester, 'Catálogo', largura: 360);
    expect(find.text('Eletricista'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  test('API: lê os 3 níveis e os itens do pedido; campos ausentes não quebram', () async {
    final s = servidorLogavel(papel: 'administrador');
    s.respostas['GET /v1/catalogo'] = (200, {
      'categorias': [
        {
          'nome': 'Casa',
          'servicos': [
            {'nome': 'Eletricista', 'presencial': true, 'remoto': false, 'exige_registro': false, 'itens': [{'nome': 'disjuntores', 'exige_registro': true}]},
          ],
        },
      ],
    });
    s.respostas['GET /v1/admin/pedidos'] = (200, {
      'itens': [
        {'id': 'pedido-com-itens', 'titulo': 'A', 'itens': [{'id': 'i-1', 'nome': 'disjuntores'}], 'exige_registro': true},
        {'id': 'pedido-antigo-1', 'titulo': 'B'},
      ],
    });
    final api = criar(s);
    await api.entrar('maria@teste.local', 'senha-de-teste');

    final servico = (await api.verCatalogo()).single.servicos.single;
    expect(servico.itens.single.nome, 'disjuntores');
    expect(servico.itens.single.exigeRegistro, isTrue);

    final pedidos = await api.buscarPedidos('');
    expect(pedidos.first.itens, ['disjuntores']);
    expect(pedidos.first.exigeRegistro, isTrue);
    expect(pedidos.last.itens, isEmpty);
    expect(pedidos.last.exigeRegistro, isFalse);
  });

  Future<void> abrirNovoServico(WidgetTester tester, ApiFake api) async {
    await abrirAba(tester, 'Categorias', api: api);
    await tester.tap(find.text('Nova categoria'));
    await tester.pumpAndSettle();
    await tester.enterText(find.widgetWithText(TextField, 'Nome da categoria'), 'Vidraceiro');
    await tester.pump();
  }

  testWidgets('novo serviço exige a categoria do catálogo e envia o grupo', (tester) async {
    final api = ApiFake();
    await abrirNovoServico(tester, api);
    await tester.enterText(find.widgetWithText(TextField, 'Motivo'), 'Motivo de teste válido');
    await tester.pump();
    final botao = find.widgetWithText(FilledButton, 'Criar categoria');
    expect(tester.widget<FilledButton>(botao).onPressed, isNull);
    await tester.tap(find.byKey(const ValueKey('grupo-do-servico')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Casa e reparos').last);
    await tester.pumpAndSettle();
    await confirmarMotivo(tester, 'Criar categoria');
    expect(api.ultimoGrupoId, 'g-casa');
  });

  testWidgets('sem catálogo, o novo serviço é criado como antes', (tester) async {
    final api = ApiFake()..catalogo = const [];
    await abrirNovoServico(tester, api);
    expect(find.byKey(const ValueKey('grupo-do-servico')), findsNothing);
    await confirmarMotivo(tester, 'Criar categoria');
    expect(api.ultimoGrupoId, isNull);
    expect(find.text('Vidraceiro'), findsWidgets);
  });

  test('API: grupo_id vai só quando escolhido', () async {
    final s = servidorLogavel(papel: 'administrador');
    s.respostas['POST /v1/admin/categorias'] = (201, {'id': 'c-9', 'nome': 'Vidraceiro'});
    final api = criar(s);
    await api.entrar('maria@teste.local', 'senha-de-teste');
    Map<String, dynamic> corpo() => jsonDecode(s.chamada('POST', '/v1/admin/categorias').body) as Map<String, dynamic>;

    await api.criarCategoria(nome: 'Vidraceiro', grupoId: 'g-casa', motivo: 'serviço novo no catálogo');
    expect(corpo()['grupo_id'], 'g-casa');
    await api.criarCategoria(nome: 'Vidraceiro', motivo: 'serviço novo no catálogo');
    expect(corpo().containsKey('grupo_id'), isFalse);
  });
}
