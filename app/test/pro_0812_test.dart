// APP-PRO-0812: testes focados para P17, P19, P16 e P18.
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:trato/dados/cliente_api.dart';
import 'package:trato/dados/repositorios_api.dart';
import 'package:trato/dados/sessao.dart';
import 'package:trato/telas/fluxo/rotas.dart';
import 'package:trato/telas/profissional_cadastro/cadastro.dart';
import 'package:trato/telas/profissional_cadastro/cadastro_profissional_tela.dart';
import 'package:trato/telas/profissional_inicio/modelos.dart';
import 'package:trato/telas/profissional_inicio/pedidos_profissional_tela.dart';
import 'package:trato/tema/tema.dart';

import 'apoio/fontes.dart';

http.Response _json(Object corpo, [int status = 200]) => http.Response.bytes(
      utf8.encode(jsonEncode(corpo)),
      status,
      headers: const {'content-type': 'application/json'},
    );

class _Cadastro200 implements ServicoCadastroProfissional {
  _Cadastro200({this.atual});
  final DadosCadastroProfissional? atual;
  int salvos = 0;

  @override
  Future<OpcoesCadastro> carregarOpcoes() async => OpcoesCadastro(
        categorias: [for (var i = 0; i < 200; i++) 'Categoria ${i.toString().padLeft(3, '0')}'],
        raiosKm: const [],
        dias: opcoesCadastroPadrao.dias,
        periodos: opcoesCadastroPadrao.periodos,
        cidades: opcoesCadastroPadrao.cidades,
      );

  @override
  Future<DadosCadastroProfissional?> carregarAtual() async => atual;

  @override
  Future<void> salvar(DadosCadastroProfissional dados) async => salvos++;
}

Future<void> _abrir(WidgetTester t, Widget tela, {Size? tamanho}) async {
  t.view.physicalSize = tamanho ?? const Size(390, 844);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  await t.pumpWidget(MaterialApp(theme: TemaTrato.claro, home: tela));
  await t.pumpAndSettle();
}

Future<void> _tocar(WidgetTester t, Finder f) async {
  await t.ensureVisible(f);
  await t.pumpAndSettle();
  await t.tap(f);
  await t.pumpAndSettle();
}

void main() {
  setUpAll(carregarFontesTrato);

  group('P17 — aviso do limite de 10 categorias visível no topo (e SnackBar)', () {
    testWidgets('aviso aparece acima da lista longa de categorias, dentro da tela', (t) async {
      await _abrir(t, CadastroProfissionalTela(servico: _Cadastro200(), aoConcluir: () {}));
      await t.enterText(find.byType(TextField).first, 'Carlos Almeida');
      await t.enterText(find.byKey(const Key('campo-cnpj-cadastro')), '11222333000181');
      await _tocar(t, find.text('Continuar'));

      for (var i = 0; i < 10; i++) {
        await _tocar(t, find.text('Categoria 00$i'));
      }
      await _tocar(t, find.text('Categoria 010'));

      final contador = testerRect(t, find.byKey(const Key('contador-categorias')));
      final primeiraCat = testerRect(t, find.text('Categoria 000'));
      final avisoNoCampo = find.textContaining('Você já escolheu 10 categorias').first;
      final rectAviso = testerRect(t, avisoNoCampo);
      // Aviso fica entre o contador e o primeiro chip (não no fim da lista de 200).
      expect(rectAviso.top, greaterThanOrEqualTo(contador.bottom - 1));
      expect(rectAviso.bottom, lessThanOrEqualTo(primeiraCat.top + 1));
      // E também dispara SnackBar visível para quem rolou a tela.
      expect(find.byType(SnackBar), findsOneWidget);
    });
  });

  group('P19 — confirmação ao apagar todos os horários', () {
    testWidgets('Voltar cancela o envio; Salvar assim envia normalmente', (t) async {
      final servico = _Cadastro200(
        atual: const DadosCadastroProfissional(
          nome: 'Carlos Almeida',
          sobre: 'Bio',
          categorias: {'Categoria 000'},
          cidade: 'Belo Horizonte',
          raioKm: 0,
          dias: {'Seg'},
          periodos: {'Manhã'},
          portfolio: [],
        ),
      );
      await _abrir(
        t,
        CadastroProfissionalTela(servico: servico, edicao: true, aoConcluir: () {}),
        tamanho: const Size(390, 1400),
      );

      await _tocar(t, find.text('Área e horários'));
      await _tocar(t, find.text('Seg'));
      await _tocar(t, find.text('Manhã'));
      await _tocar(t, find.text('Salvar alterações'));

      expect(find.text('Você ficará sem horários disponíveis. Salvar assim?'), findsOneWidget);
      await _tocar(t, find.descendant(of: find.byType(AlertDialog), matching: find.text('Voltar')));
      expect(servico.salvos, 0);

      await _tocar(t, find.text('Salvar alterações'));
      await _tocar(t, find.text('Salvar assim'));
      expect(servico.salvos, 1);
    });
  });

  group('P16 — disputa já respondida não pede resposta de novo', () {
    testWidgets('oQueFazerAgora e PedidosProfissionalTela mostram acompanhamento em análise',
        (t) async {
      expect(oQueFazerAgora('em_disputa', disputaRespondida: false), 'Responder à disputa');
      expect(
        oQueFazerAgora('em_disputa', disputaRespondida: true),
        'Acompanhar disputa em análise',
      );

      const respondida = PedidoContratado(
        pedidoId: 'p1',
        titulo: 'Eletricista',
        situacao: 'Em análise (reclamação aberta)',
        estadoApi: 'em_disputa',
        disputaRespondida: true,
      );
      await _abrir(
        t,
        PedidosProfissionalTela(
          pedidos: const [],
          conversas: const SizedBox.shrink(),
          contratados: const [respondida],
          aoAbrirContratado: (_) {},
        ),
      );
      await _tocar(t, find.textContaining('Em andamento'));
      expect(find.textContaining('Acompanhar disputa em análise'), findsOneWidget);
      expect(find.textContaining('Responder à disputa'), findsNothing);
    });

    test('RepositorioProfissionalApi marca disputaRespondida quando respondida_em vem preenchido',
        () async {
      final api = ClienteApi(
        urlBase: 'https://api.teste',
        sessao: SessaoTrato()..entrar('token'),
        cliente: MockClient((r) async {
          if (r.url.path == '/v1/me') return _json({'id': 'pro-1', 'nome': 'Carlos'});
          if (r.url.path == '/v1/profissional/pedidos-abertos') return _json(const []);
          if (r.url.path == '/v1/profissionais/me/saldo') {
            return _json({'disponivel_centavos': 0, 'retido_centavos': 0, 'a_liberar_centavos': 0});
          }
          if (r.url.path == '/v1/profissional/orcamentos') return _json(const []);
          if (r.url.path == '/v1/pedidos') {
            return _json([
              {
                'id': 'p1',
                'estado': 'em_disputa',
                'estado_nome': 'Em disputa',
                'cliente_id': 'cli-1',
                'profissional_id': 'pro-1',
                'aberto_em': '2026-12-08T10:00:00Z',
                'acoes_permitidas': const <String>[],
              },
            ]);
          }
          if (r.url.path == '/v1/pedidos/p1/disputa') {
            return _json({
              'estado': 'em_analise',
              'respondida_em': '2026-12-08T11:00:00Z',
            });
          }
          return _json({});
        }),
      );
      final inicio = await RepositorioProfissionalApi(api).inicio();
      expect(inicio.contratados, hasLength(1));
      expect(inicio.contratados.single.disputaRespondida, isTrue);
    });
  });

  group('P18 — intro do profissional pulada não volta no botão voltar', () {
    testWidgets('pular intro e tocar voltar no destino volta direto à origem (sem reexibir intro)',
        (t) async {
      SharedPreferences.setMockInitialValues({});
      await _abrir(
        t,
        Builder(
          builder: (ctx) => Scaffold(
            body: Center(
              child: ElevatedButton(
                onPressed: () => RotasTrato.abrirModoProfissionalComTour(ctx),
                child: const Text('Usar como profissional'),
              ),
            ),
          ),
        ),
      );

      await _tocar(t, find.text('Usar como profissional'));
      // Primeira vez: aparece o botão Pular da intro.
      expect(find.text('Pular'), findsOneWidget);
      await _tocar(t, find.text('Pular'));

      // Volta pela navegação (simula seta voltar da tela aberta após a intro).
      final nav = t.state<NavigatorState>(find.byType(Navigator));
      if (nav.canPop()) {
        nav.pop();
        await t.pumpAndSettle();
      }
      // A intro NÃO pode voltar a aparecer; volta direto à tela de origem.
      expect(find.text('Pular'), findsNothing);
      expect(find.text('Usar como profissional'), findsOneWidget);
    });
  });
}

Rect testerRect(WidgetTester t, Finder f) => t.getRect(f);
