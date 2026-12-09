import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:trato/dados/catalogo_grupos.dart';
import 'package:trato/dados/repositorios_catalogo_api.dart'
    show iconeDaCategoria;
import 'package:trato/telas/catalogo/grade_catalogo.dart';
import 'package:trato/telas/catalogo/todas_categorias_tela.dart';
import 'package:trato/telas/cliente/modelos.dart';
import 'package:trato/telas/pedido_novo/modelos.dart';
import 'package:trato/telas/pedido_novo/novo_pedido_tela.dart';
import 'package:trato/tema/tema.dart';

import '../apoio/fontes.dart';

/// As 3 telas do catálogo (categorias, serviços, subcategorias). Dados de EXEMPLO, só para a
/// imagem. Atualizar: flutter test --update-goldens test/golden/catalogo_golden_test.dart
const _servicos = [
  ('vidraceiro', 'Vidraceiro', ['Box de banheiro', 'Espelhos', 'Janelas']),
  (
    'serralheria',
    'Serralheiro',
    ['Portões', 'Grades', 'Corrimãos e estruturas metálicas']
  ),
  (
    'cameras-seguranca',
    'Câmeras e segurança',
    ['Instalação de câmeras', 'Alarme']
  ),
  ('jardinagem', 'Jardineiro', ['Poda', 'Corte de grama']),
  ('mudanca-frete', 'Mudança e frete', ['Carreto pequeno', 'Mudança completa']),
  ('personal-organizer', 'Personal organizer', ['Armários', 'Closet']),
  ('costureira', 'Costureira', ['Barras e ajustes', 'Cortinas']),
  ('sapateiro', 'Sapateiro', ['Solado', 'Salto']),
];

final _json = {
  'categorias': [
    {
      'id': 'g1',
      'nome': 'Casa e reparos',
      'slug': 'casa',
      'ordem': 1,
      'servicos': [
        for (final (slug, nome, itens) in _servicos)
          {
            'id': slug,
            'nome': nome,
            'slug': slug,
            'remoto': false,
            'presencial': true,
            'itens': [
              for (var i = 0; i < itens.length; i++)
                {'id': '$slug-$i', 'nome': itens[i]},
            ],
          },
      ],
    },
    {
      'id': 'g2',
      'nome': 'Limpeza',
      'slug': 'limpeza',
      'ordem': 2,
      'servicos': [
        {
          'id': 'diarista',
          'nome': 'Diarista',
          'slug': 'diarista',
          'remoto': false,
          'presencial': true,
          'itens': [
            {'id': 'd1', 'nome': 'Limpeza completa'},
          ],
        },
      ],
    },
  ],
};

final _categorias = [
  for (final (slug, nome, _) in _servicos)
    CategoriaServico(nome, iconeDaCategoria(slug), id: slug),
  CategoriaServico('Diarista', iconeDaCategoria('diarista'), id: 'diarista'),
];

Widget _app(Widget tela) => MaterialApp(
      theme: TemaTrato.claro,
      debugShowCheckedModeBanner: false,
      builder: (context, filho) => EscalaFonteLimitada(child: filho!),
      home: tela,
    );

TodasCategoriasTela _tela() => TodasCategoriasTela(
      carregar: () async => _categorias,
      carregarGrupos: () async => lerCatalogo(_json),
      aoEscolher: (_) {},
    );

void main() {
  setUpAll(carregarFontesTrato);

  const tamanhos = {
    'celular_pequeno': Size(320, 640),
    'celular': Size(390, 844),
    'tablet': Size(900, 1000),
  };

  void tamanho(WidgetTester t, Size s) {
    t.view.physicalSize = s;
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
  }

  for (final MapEntry(key: nome, value: s) in tamanhos.entries) {
    testWidgets('catálogo nível 1 — $nome', (t) async {
      tamanho(t, s);
      await t.pumpWidget(_app(_tela()));
      await t.pumpAndSettle();
      await expectLater(find.byType(MaterialApp),
          matchesGoldenFile('catalogo_categorias_$nome.png'));
    });

    testWidgets('catálogo nível 2 — $nome', (t) async {
      tamanho(t, s);
      await t.pumpWidget(_app(_tela()));
      await t.pumpAndSettle();
      await t.tap(find.text('Casa e reparos'));
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
      await expectLater(find.byType(MaterialApp),
          matchesGoldenFile('catalogo_servicos_$nome.png'));
    });

    testWidgets('catálogo nível 3 — $nome', (t) async {
      tamanho(t, Size(s.width, 1500));
      final servico = lerCatalogo(_json).first.servicos.first;
      await t.pumpWidget(_app(NovoPedidoTela(
        formulario: FormularioPedido(
          categoria: servico.nome,
          categoriaId: servico.id,
          servicos: const ['Orçamento geral'],
          servicosIniciais: const {'Orçamento geral'},
          perguntaQuantidade: 'Quantos?',
          dicaQuantidade: 'Estimativa',
          quantidadeInicial: 1,
          perguntaVoltagem: 'Voltagem',
          voltagens: const [],
          voltagemInicial: '',
          descricaoInicial: '',
          fotos: const [],
          prazos: const ['Sem pressa'],
          faixas: const [
            FaixaPreco(minimoCentavos: 10000, maximoCentavos: 30000)
          ],
          endereco: 'Endereço',
          avisoEndereco: 'Aviso',
          avisoPrazo: 'Prazo',
        ).comServico(servico),
        aoEnviar: (_) {},
      )));
      await t.pumpAndSettle();
      await t.tap(find.byKey(ValueKey('item-${servico.itens.first.id}')));
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
      await expectLater(find.byType(MaterialApp),
          matchesGoldenFile('catalogo_itens_$nome.png'));
    });
  }

  testWidgets('colunas: 2 no celular, 3 no médio, 4 no largo', (t) async {
    expect([
      colunasDoCatalogo(320),
      colunasDoCatalogo(599),
      colunasDoCatalogo(600),
      colunasDoCatalogo(899),
      colunasDoCatalogo(900)
    ], [
      2,
      2,
      3,
      3,
      4
    ]);
  });

  testWidgets('carregando mostra o esqueleto', (t) async {
    tamanho(t, tamanhos['celular']!);
    await t.pumpWidget(_app(TodasCategoriasTela(
      carregar: () => Future<List<CategoriaServico>>.delayed(
          const Duration(seconds: 5), () => []),
      aoEscolher: (_) {},
    )));
    await t.pump();
    expect(find.byType(EsqueletoGradeCatalogo), findsOneWidget);
    await t.pump(const Duration(seconds: 6));
  });

  testWidgets('erro mostra mensagem e "Tentar de novo" que recarrega',
      (t) async {
    tamanho(t, tamanhos['celular']!);
    var chamadas = 0;
    await t.pumpWidget(_app(TodasCategoriasTela(
      carregar: () async {
        chamadas++;
        if (chamadas == 1) throw Exception('falhou');
        return _categorias;
      },
      aoEscolher: (_) {},
    )));
    await t.pumpAndSettle();
    expect(find.text('Tentar de novo'), findsOneWidget);
    await t.tap(find.text('Tentar de novo'));
    await t.pumpAndSettle();
    expect(find.text('Vidraceiro'), findsOneWidget);
  });

  testWidgets(
      'busca sem resultado mostra o vazio e "Limpar busca" volta a lista',
      (t) async {
    tamanho(t, tamanhos['celular']!);
    await t.pumpWidget(_app(_tela()));
    await t.pumpAndSettle();
    await t.enterText(find.byType(TextField), 'zzzz');
    await t.pumpAndSettle();
    expect(find.text('Nenhum serviço encontrado'), findsOneWidget);
    await t.tap(find.text('Limpar busca'));
    await t.pumpAndSettle();
    expect(find.text('Casa e reparos'), findsOneWidget);
    expect(find.text('Nenhum serviço encontrado'), findsNothing);
  });

  testWidgets('cartões têm a mesma altura e passam de 48dp, até com fonte 1,3x',
      (t) async {
    tamanho(t, tamanhos['celular_pequeno']!);
    t.platformDispatcher.textScaleFactorTestValue = 1.3;
    addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
    await t.pumpWidget(_app(_tela()));
    await t.pumpAndSettle();
    await t.tap(find.text('Casa e reparos'));
    await t.pumpAndSettle();
    final alturas = {
      for (final (slug, _, _) in _servicos.take(4))
        t.getSize(find.byKey(ValueKey('servico-$slug'))).height,
    };
    expect(alturas.length, 1);
    expect(alturas.single, greaterThanOrEqualTo(48));
    expect(t.takeException(), isNull);
  });
}
