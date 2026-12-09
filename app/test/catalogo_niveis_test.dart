import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:trato/dados/catalogo_grupos.dart';
import 'package:trato/dados/cliente_api.dart';
import 'package:trato/dados/erros.dart';
import 'package:trato/dados/repositorios_api.dart';
import 'package:trato/dados/repositorios_catalogo_api.dart';
import 'package:trato/dados/servicos_api.dart';
import 'package:trato/dados/sessao.dart';
import 'package:trato/telas/profissional_cadastro/cadastro.dart';
import 'package:trato/telas/profissional_cadastro/cadastro_profissional_tela.dart';
import 'package:trato/tema/tema.dart';
import 'package:trato/telas/catalogo/todas_categorias_tela.dart';
import 'package:trato/telas/cliente/modelos.dart';
import 'package:trato/telas/pedido_novo/modelos.dart';
import 'package:trato/telas/pedido_novo/novo_pedido_tela.dart';
import 'package:trato/telas/pedidos/pedido_aberto_tela.dart';

// Dados FALSOS no formato do contrato `GET /v1/catalogo`.
const _json = {
  'categorias': [
    {
      'id': 'g1',
      'nome': 'Casa e reparos',
      'slug': 'casa',
      'ordem': 1,
      'servicos': [
        {
          'id': 's1',
          'nome': 'Eletricista',
          'slug': 'eletricista',
          'remoto': false,
          'presencial': true,
          'itens': [
            {'id': 'i1', 'nome': 'Tomadas'},
            {'id': 'i2', 'nome': 'Chuveiro'},
          ],
        },
      ],
    },
  ],
};

const _formulario = FormularioPedido(
  categoria: 'Eletricista',
  categoriaId: 's1',
  servicos: ['Orçamento geral'],
  servicosIniciais: {'Orçamento geral'},
  perguntaQuantidade: 'Quantos?',
  dicaQuantidade: 'Estimativa',
  quantidadeInicial: 1,
  perguntaVoltagem: 'Voltagem',
  voltagens: [],
  voltagemInicial: '',
  descricaoInicial: 'Trocar tomada',
  fotos: [],
  prazos: ['Sem pressa'],
  faixas: [FaixaPreco(minimoCentavos: 10000, maximoCentavos: 30000)],
  endereco: 'Endereço',
  avisoEndereco: 'Aviso',
  avisoPrazo: 'Prazo',
);

http.Response _resposta(Object corpo, [int status = 200]) => http.Response(
      jsonEncode(corpo),
      status,
      headers: {'content-type': 'application/json; charset=utf-8'},
    );

/// API falsa: [catalogo] nulo = servidor sem `/v1/catalogo`. Guarda o corpo do cadastro.
(ClienteApi, List<Map<String, dynamic>>) _api(Object? catalogo) {
  final corpos = <Map<String, dynamic>>[];
  final api = ClienteApi(
    urlBase: 'https://api.teste/',
    sessao: SessaoTrato()..entrar('valor-de-teste'),
    cliente: MockClient((r) async {
      if (r.url.path == '/v1/catalogo') {
        return catalogo == null
            ? _resposta({'detail': 'x'}, 404)
            : _resposta(catalogo);
      }
      if (r.url.path == '/v1/catalogo/categorias') {
        return _resposta([
          {'id': 's1', 'nome': 'Eletricista'},
        ]);
      }
      if (r.url.path == '/v1/catalogo/cidades') {
        return _resposta([
          {'id': 'cid-1', 'nome': 'Divinopolis', 'uf': 'MG'},
        ]);
      }
      if (r.url.path == '/v1/profissional/cadastro') {
        corpos.add(jsonDecode(r.body) as Map<String, dynamic>);
      }
      return _resposta({'id': 'u'}, 201);
    }),
  );
  return (api, corpos);
}

DadosCadastroProfissional _dados(String categoria) => DadosCadastroProfissional(
      nome: 'Ana',
      cnpj: '11222333000181',
      sobre: '',
      categorias: {categoria},
      cidade: 'Divinopolis',
      raioKm: 0,
      dias: const {'Seg'},
      periodos: const {'Manhã'},
      portfolio: const [],
    );

const _recusa =
    'Suas categorias estão vinculadas à sua verificação e não podem ser alteradas.';

/// Recusa a troca de categorias com 409, como o servidor faz com perfil em verificação.
class _CadastroRecusa implements ServicoCadastroProfissional {
  final salvos = <DadosCadastroProfissional>[];

  @override
  Future<OpcoesCadastro> carregarOpcoes() async => const OpcoesCadastro(
        categorias: ['Casa', 'Auto'],
        porGrupo: true,
        raiosKm: [],
        dias: ['Seg'],
        periodos: ['Manhã'],
        cidades: ['Divinopolis'],
      );

  @override
  Future<DadosCadastroProfissional?> carregarAtual() async => _dados('Casa');

  @override
  Future<void> salvar(DadosCadastroProfissional dados) async {
    salvos.add(dados);
    if (dados.enviarCategorias ?? false) {
      throw const ErroTrato(TipoErro.recusado, _recusa, codigoHttp: 409);
    }
  }
}

void main() {
  testWidgets(
      '409 na troca de categoria: explica, volta a escolha salva e trava',
      (t) async {
    t.view.physicalSize = const Size(390, 2000);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final servico = _CadastroRecusa();
    await t.pumpWidget(MaterialApp(
      theme: TemaTrato.claro,
      home: CadastroProfissionalTela(
          servico: servico, edicao: true, nomeInicial: 'Ana Souza'),
    ));
    await t.pumpAndSettle();
    await t.tap(find.text('Categorias'));
    await t.pumpAndSettle();
    await t.tap(find.text('Auto'));
    await t.pump();
    await t.tap(find.text('Salvar alterações'));
    await t.pumpAndSettle();
    expect(find.text(_recusa), findsOneWidget);
    expect(find.text('Auto'), findsNothing);
    expect(find.textContaining('nova verificação'), findsOneWidget);
    await t.tap(find.text('Salvar alterações'));
    await t.pumpAndSettle();
    expect(servico.salvos.last.enviarCategorias, isFalse);
    expect(servico.salvos.last.categorias, {'Casa'});
  });

  test('cadastro marca a categoria inteira e envia grupo_ids', () async {
    final (api, corpos) = _api(_json);
    final servico = ServicoCadastroProfissionalApi(api);
    final opcoes = await servico.carregarOpcoes();
    expect(opcoes.porGrupo, isTrue);
    expect(opcoes.categorias, ['Casa e reparos']);
    await servico.salvar(_dados('Casa e reparos'));
    expect(corpos.single['grupo_ids'], ['g1']);
    expect(corpos.single.containsKey('categorias'), isFalse);
  });

  test('sem /v1/catalogo o cadastro continua como antes', () async {
    final (api, corpos) = _api(null);
    final servico = ServicoCadastroProfissionalApi(api);
    final opcoes = await servico.carregarOpcoes();
    expect(opcoes.porGrupo, isFalse);
    await servico.salvar(_dados('Eletricista'));
    expect(corpos.single['categorias'], ['s1']);
    expect(corpos.single.containsKey('grupo_ids'), isFalse);
  });

  test('lê o catálogo e os itens do pedido; formato estranho não quebra', () {
    final g = lerCatalogo(_json).single;
    expect(g.servicos.single.itens.map((i) => i.nome), ['Tomadas', 'Chuveiro']);
    expect(lerCatalogo(const []), isEmpty);
    expect(lerCatalogo(const {'categorias': null}), isEmpty);
    expect(lerItensDoPedido(const {}), isEmpty);
    expect(
      lerItensDoPedido(const {
        'itens': [
          {'id': 'i1', 'nome': 'Tomadas'},
        ],
      }),
      ['Tomadas'],
    );
  });

  Widget app(Widget tela) => MaterialApp(theme: TemaTrato.claro, home: tela);

  testWidgets('categoria -> serviço', (t) async {
    CategoriaServico? escolhida;
    await t.pumpWidget(app(TodasCategoriasTela(
      carregar: () async =>
          const [CategoriaServico('Eletricista', Icons.bolt, id: 's1')],
      carregarGrupos: () async => lerCatalogo(_json),
      aoEscolher: (c) => escolhida = c,
    )));
    await t.pumpAndSettle();
    await t.tap(find.text('Casa e reparos'));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('servico-s1')));
    expect(escolhida?.id, 's1');
  });

  testWidgets('a busca acha o serviço pelo nome do item', (t) async {
    await t.pumpWidget(app(TodasCategoriasTela(
      carregar: () async =>
          const [CategoriaServico('Eletricista', Icons.bolt, id: 's1')],
      carregarGrupos: () async => lerCatalogo(_json),
      aoEscolher: (_) {},
    )));
    await t.pumpAndSettle();
    await t.enterText(find.byType(TextField), 'chuveiro');
    await t.pumpAndSettle();
    expect(find.byKey(const ValueKey('servico-s1')), findsOneWidget);
  });

  testWidgets('sem a rota do catálogo, mostra a lista simples', (t) async {
    await t.pumpWidget(app(TodasCategoriasTela(
      carregar: () async =>
          const [CategoriaServico('Eletricista', Icons.bolt, id: 's1')],
      carregarGrupos: () async => throw Exception('404'),
      aoEscolher: (_) {},
    )));
    await t.pumpAndSettle();
    expect(find.text('Eletricista'), findsOneWidget);
    expect(t.takeException(), isNull);
  });

  testWidgets('pedido exige subcategoria e envia os ids marcados', (t) async {
    t.view.physicalSize = const Size(390, 3000);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final enviados = <RascunhoPedido>[];
    await t.pumpWidget(app(NovoPedidoTela(
      formulario:
          _formulario.comServico(lerCatalogo(_json).single.servicos.single),
      aoEnviar: enviados.add,
    )));
    await t.pumpAndSettle();
    for (final (chave, texto) in [
      ('campo-cep', '35500000'),
      ('campo-rua', 'Rua A'),
      ('campo-numero', '10'),
      ('campo-bairro', 'Centro'),
    ]) {
      await t.enterText(
        find.descendant(
            of: find.byKey(ValueKey(chave)), matching: find.byType(TextField)),
        texto,
      );
    }
    await t.tap(find.text('Enviar pedido'));
    await t.pumpAndSettle();
    expect(find.text('Escolha pelo menos uma subcategoria.'), findsOneWidget);
    expect(enviados, isEmpty);

    for (final id in ['i1', 'i2']) {
      await t.ensureVisible(find.byKey(ValueKey('item-$id')));
      await t.tap(find.byKey(ValueKey('item-$id')));
      await t.pump();
    }
    await t.tap(find.text('Enviar pedido'));
    await t.pumpAndSettle();
    expect(enviados.single.itemIds, ['i1', 'i2']);
    expect(enviados.single.servicos, ['Eletricista']);
  });

  testWidgets('item regulado mostra o aviso de registro só quando marcado',
      (t) async {
    const servico = ServicoCatalogo(
      id: 's1',
      nome: 'Eletricista',
      itens: [
        ItemCatalogo(id: 'i1', nome: 'Tomadas'),
        ItemCatalogo(id: 'i3', nome: 'Quadro de luz', exigeRegistro: true),
      ],
    );
    await t.pumpWidget(
        app(NovoPedidoTela(formulario: _formulario.comServico(servico))));
    await t.pumpAndSettle();
    expect(find.byKey(const Key('aviso-registro')), findsNothing);
    await t.tap(find.byKey(const ValueKey('item-i3')));
    await t.pumpAndSettle();
    expect(find.byKey(const Key('aviso-registro')), findsOneWidget);
  });

  test('lê a marca de registro do catálogo e do pedido', () {
    final g = lerCatalogo(const {
      'categorias': [
        {
          'id': 'g1',
          'nome': 'Casa',
          'servicos': [
            {
              'id': 's1',
              'nome': 'Consultoria jurídica',
              'exige_registro': true
            },
          ],
        },
      ],
    }).single;
    expect(g.exigeRegistro, isTrue);
    expect(lerExigeRegistro(const {'exige_registro': true}), isTrue);
    expect(lerExigeRegistro(const {}), isFalse);
  });

  test('mostra a categoria quando marcada inteira; senão, o serviço', () {
    final grupos = lerCatalogo(_json);
    const nomes = {'s1': 'Eletricista', 's9': 'Manicure'};
    expect(categoriasDoProfissional(grupos, ['s1', 's9'], nomes),
        ['Casa e reparos', 'Manicure']);
    expect(categoriasDoProfissional(const [], ['s1'], nomes), ['Eletricista']);
    expect(categoriasDoProfissional(grupos, const [], nomes, grupoIds: {'g1'}),
        ['Casa e reparos']);
  });

  test('perfil: topo com a categoria, seção Serviços com os serviços',
      () async {
    final api = ClienteApi(
      urlBase: 'https://api.teste/',
      sessao: SessaoTrato()..entrar('valor-de-teste'),
      cliente: MockClient((r) async => switch (r.url.path) {
            '/v1/catalogo' => _resposta(_json),
            '/v1/catalogo/categorias' => _resposta([
                {'id': 's1', 'nome': 'Eletricista'},
              ]),
            _ => _resposta({
                'id': 'p1',
                'nome': 'Ana Souza',
                'categorias': ['s1'],
              }),
          }),
    );
    final p = await RepositorioCatalogoApi(api).perfil('p1');
    expect(p.especialidade, 'Casa e reparos');
    expect(p.detalhe!.servicos, ['Eletricista']);
  });

  testWidgets('pedido do cliente mostra subcategorias e o aviso de registro',
      (t) async {
    t.view.physicalSize = const Size(390, 2000);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final dados = RepositorioPedidosApi.dadosDeJson(const {
      'titulo': 'Eletricista',
      'descricao': 'Trocar tomada',
      'itens': [
        {'id': 'i1', 'nome': 'quadro de luz'},
        {'id': 'i2', 'nome': 'tomadas'},
      ],
      'exige_registro': true,
    });
    await t.pumpWidget(MaterialApp(
      theme: TemaTrato.claro,
      home: PedidoAbertoTela(
        numero: 'F212',
        dados: dados,
        aoVerOrcamentos: () {},
        aoSalvar: ({
          required descricao,
          required faixaMaxCentavos,
          required logradouro,
          required numero,
          required bairro,
          cep,
        }) async =>
            null,
      ),
    ));
    await t.pumpAndSettle();
    expect(find.text('quadro de luz, tomadas'), findsOneWidget);
    expect(find.text(avisoExigeRegistro), findsOneWidget);
  });
}
