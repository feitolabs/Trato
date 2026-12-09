import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:trato/dados/catalogo_grupos.dart';
import 'package:trato/telas/cliente/modelos.dart';
import 'package:trato/telas/cliente/perfil_profissional_tela.dart';
import 'package:trato/tema/tema.dart';

import '../apoio/fontes.dart';

/// Perfil do profissional com os serviços agrupados por categoria. Dados de EXEMPLO.
/// Atualizar: flutter test --update-goldens test/golden/perfil_servicos_agrupados_test.dart
const _servicos = [
  'Mudança e frete',
  'Ar-condicionado',
  'Vidraceiro',
  'Eletricista',
  'Costureira',
  'Mecânico de carros',
  'Professor de música',
  'Serviço sem categoria',
];

const _grupos = [
  GrupoCatalogo(id: 'g1', nome: 'Casa e reparos', servicos: [
    ServicoCatalogo(id: 's1', nome: 'Eletricista'),
    ServicoCatalogo(id: 's2', nome: 'Ar-condicionado'),
    ServicoCatalogo(id: 's3', nome: 'Vidraceiro'),
    ServicoCatalogo(id: 's4', nome: 'Mudança e frete'),
    ServicoCatalogo(id: 's5', nome: 'Costureira'),
  ]),
  GrupoCatalogo(id: 'g2', nome: 'Automóveis', servicos: [
    ServicoCatalogo(id: 's6', nome: 'Mecânico de carros'),
  ]),
  GrupoCatalogo(id: 'g3', nome: 'Aulas', servicos: [
    ServicoCatalogo(id: 's7', nome: 'Professor de música'),
  ]),
];

const _perfil = Profissional(
  id: 'u-pro',
  nome: 'Marcos Lima',
  iniciais: 'ML',
  verificacao: 'Verificado',
  especialidade: 'Casa e reparos, Automóveis, Aulas',
  servicosConcluidos: 12,
  nota: 4.9,
  distanciaKm: 2.0,
  detalhe: DetalhePerfil(
    noTratoDesde: 2025,
    totalAvaliacoes: 10,
    taxaConclusao: 98,
    verificacoes: ['Identidade verificada'],
    avaliacoes: [],
    bio: 'Atende em toda a região.',
    servicos: _servicos,
  ),
);

Widget _app(Future<List<GrupoCatalogo>> Function()? carregar) => MaterialApp(
      theme: TemaTrato.claro,
      debugShowCheckedModeBanner: false,
      builder: (context, filho) => EscalaFonteLimitada(child: filho!),
      home: PerfilProfissionalTela(
          profissional: _perfil, carregarGrupos: carregar),
    );

void main() {
  setUpAll(carregarFontesTrato);

  void tela(WidgetTester t) {
    t.view.physicalSize = const Size(390, 1500);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
  }

  testWidgets('agrupa por categoria, mostra 2 e expande com "Ver mais"',
      (t) async {
    tela(t);
    await t.pumpWidget(_app(() async => _grupos));
    await t.pumpAndSettle();
    expect(find.byKey(const Key('servicos-agrupados')), findsOneWidget);
    expect(find.text('Casa e reparos'), findsWidgets);
    expect(find.text('Outros serviços'), findsNothing);
    expect(find.text('Professor de música'), findsNothing);
    await expectLater(find.byType(MaterialApp),
        matchesGoldenFile('perfil_servicos_agrupados.png'));
    await t.ensureVisible(find.byKey(const Key('ver-mais-servicos')));
    await t.tap(find.byKey(const Key('ver-mais-servicos')));
    await t.pumpAndSettle();
    expect(find.text('Professor de música'), findsOneWidget);
    expect(find.text('Outros serviços'), findsOneWidget);
    expect(find.text('Ver menos'), findsOneWidget);
    await expectLater(find.byType(MaterialApp),
        matchesGoldenFile('perfil_servicos_agrupados_expandido.png'));
  });

  testWidgets('catálogo que falha ou vem vazio: lista simples, sem quebrar',
      (t) async {
    tela(t);
    for (final carregar in <Future<List<GrupoCatalogo>> Function()?>[
      () async => throw Exception('404'),
      () async => const <GrupoCatalogo>[],
      null,
    ]) {
      await t.pumpWidget(_app(carregar));
      await t.pumpAndSettle();
      expect(find.byKey(const Key('servicos-agrupados')), findsNothing);
      expect(find.text('Vidraceiro'), findsOneWidget);
      expect(find.text('Serviço sem categoria'), findsOneWidget);
      expect(t.takeException(), isNull);
    }
  });
}
