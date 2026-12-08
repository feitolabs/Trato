import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:trato/dados/cliente_api.dart';
import 'package:trato/dados/repositorios_catalogo_api.dart';
import 'package:trato/dados/sessao.dart';
import 'package:trato/telas/cliente/modelos.dart';
import 'package:trato/telas/cliente/perfil_profissional_tela.dart';
import 'package:trato/telas/perfil_publico/perfil_publico.dart';
import 'package:trato/telas/perfil_publico/perfil_publico_tela.dart';
import 'package:trato/tema/tema.dart';

Widget _envolver(Widget tela) => MaterialApp(theme: TemaTrato.claro, home: tela);

http.Response _json(Object corpo) => http.Response(
      jsonEncode(corpo),
      200,
      headers: {'content-type': 'application/json; charset=utf-8'},
    );

class _ServicoPerfilPublicoFake implements ServicoPerfilPublico {
  _ServicoPerfilPublicoFake(this._perfil);

  final PerfilPublico _perfil;

  @override
  Future<PerfilPublico> carregarPerfil() async => _perfil;

  @override
  Future<List<Avaliacao>> carregarAvaliacoes() async => _perfil.ultimasAvaliacoes;

  @override
  Future<bool> temPerfilProfissional() async => true;
}

void main() {
  group('RepositorioCatalogoApi.perfil — Serviços vs Trabalhos', () {
    test('preenche detalhe.servicos com nomes das categorias e mantém portfolio em trabalhos',
        () async {
      final cliente = MockClient((req) async {
        if (req.url.path == '/v1/catalogo/categorias') {
          return _json([
            {'id': 'cat-el', 'nome': 'Eletricista', 'slug': 'eletricista'},
            {'id': 'cat-en', 'nome': 'Encanador', 'slug': 'encanador'},
          ]);
        }
        if (req.url.path == '/v1/profissionais/pro-1') {
          return _json({
            'id': 'pro-1',
            'nome': 'Carlos Silva',
            'nivel_verificacao': 'verificado',
            'categorias': ['cat-el', 'cat-en'],
            'portfolio': [
              {'titulo': 'Trabalho 1', 'descricao': ''},
              {'titulo': 'Trabalho 2', 'descricao': ''},
            ],
            'avaliacoes': [],
          });
        }
        return http.Response('not found', 404);
      });

      final api = ClienteApi(
        urlBase: 'https://api.trato.test',
        sessao: SessaoTrato()..entrar('tok'),
        cliente: cliente,
      );
      final repo = RepositorioCatalogoApi(api);

      final prof = await repo.perfil('pro-1');
      expect(prof.detalhe!.servicos, ['Eletricista', 'Encanador']);
      expect(prof.detalhe!.trabalhos, ['Trabalho 1', 'Trabalho 2']);
      expect(prof.detalhe!.fotosTrabalhos, 2);
    });

    test('deixa detalhe.servicos vazio quando não há categorias cadastradas', () async {
      final cliente = MockClient((req) async {
        if (req.url.path == '/v1/catalogo/categorias') {
          return _json([
            {'id': 'cat-el', 'nome': 'Eletricista', 'slug': 'eletricista'},
          ]);
        }
        if (req.url.path == '/v1/profissionais/pro-2') {
          return _json({
            'id': 'pro-2',
            'nome': 'Ana Lima',
            'nivel_verificacao': 'basico',
            'categorias': [],
            'portfolio': [
              {'titulo': 'Trabalho 1', 'descricao': ''},
            ],
            'avaliacoes': [],
          });
        }
        return http.Response('not found', 404);
      });

      final api = ClienteApi(
        urlBase: 'https://api.trato.test',
        sessao: SessaoTrato()..entrar('tok'),
        cliente: cliente,
      );
      final repo = RepositorioCatalogoApi(api);

      final prof = await repo.perfil('pro-2');
      expect(prof.detalhe!.servicos, isEmpty);
      expect(prof.detalhe!.trabalhos, ['Trabalho 1']);
      expect(prof.detalhe!.fotosTrabalhos, 1);
    });
  });

  group('PerfilProfissionalTela — seção Serviços', () {
    Profissional montarPerfil({required List<String> servicos, required List<String> trabalhos}) =>
        Profissional(
          id: 'pro-1',
          nome: 'Carlos Silva',
          iniciais: 'CS',
          verificacao: 'Identidade conferida',
          especialidade: servicos.join(', '),
          servicosConcluidos: 8,
          nota: 4.9,
          distanciaKm: 0,
          detalhe: DetalhePerfil(
            noTratoDesde: 2025,
            totalAvaliacoes: 8,
            taxaConclusao: 100,
            verificacoes: const ['Identidade conferida'],
            avaliacoes: const [],
            servicos: servicos,
            trabalhos: trabalhos,
            fotosTrabalhos: trabalhos.length,
          ),
        );

    testWidgets('exibe nomes das categorias em Serviços e mantém Trabalho N em Trabalhos',
        (tester) async {
      await tester.pumpWidget(
        _envolver(
          PerfilProfissionalTela(
            profissional: montarPerfil(
              servicos: const ['Eletricista', 'Encanador'],
              trabalhos: const ['Trabalho 1', 'Trabalho 2'],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Serviços'), findsOneWidget);
      expect(find.widgetWithText(Chip, 'Eletricista'), findsOneWidget);
      expect(find.widgetWithText(Chip, 'Encanador'), findsOneWidget);
      expect(find.widgetWithText(Chip, 'Trabalho 1'), findsNothing);
      expect(find.text('Trabalhos'), findsOneWidget);
      expect(find.text('Trabalho 1'), findsOneWidget);
      expect(find.text('Trabalho 2'), findsOneWidget);
    });

    testWidgets('esconde a seção Serviços quando não há categorias e mantém Trabalhos',
        (tester) async {
      await tester.pumpWidget(
        _envolver(
          PerfilProfissionalTela(
            profissional: montarPerfil(
              servicos: const [],
              trabalhos: const ['Trabalho 1'],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Serviços'), findsNothing);
      expect(find.text('Trabalhos'), findsOneWidget);
      expect(find.text('Trabalho 1'), findsOneWidget);
    });
  });

  group('PerfilPublicoTela — visão do próprio profissional', () {
    testWidgets('mostra categorias no cabeçalho e Trabalho N apenas em Trabalhos', (tester) async {
      final servico = _ServicoPerfilPublicoFake(
        const PerfilPublico(
          nome: 'Carlos Silva',
          iniciais: 'CS',
          categoria: 'Eletricista · Encanador',
          verificacao: 'Identidade conferida',
          noTratoDesde: 2025,
          nota: 4.9,
          totalAvaliacoes: 8,
          servicosConcluidos: 8,
          sobre: 'Atendimento residencial.',
          cidade: 'Divinópolis/MG',
          fotosPortfolio: 2,
          ultimasAvaliacoes: [],
        ),
      );

      await tester.pumpWidget(_envolver(PerfilPublicoTela(servico: servico)));
      await tester.pumpAndSettle();

      expect(find.text('Eletricista'), findsOneWidget);
      expect(find.text('Encanador'), findsOneWidget);
      expect(find.text('Serviços'), findsNothing);
      expect(find.text('Trabalhos'), findsOneWidget);
      expect(find.text('Trabalho 1'), findsOneWidget);
      expect(find.text('Trabalho 2'), findsOneWidget);
    });
  });
}
