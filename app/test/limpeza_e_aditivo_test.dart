// APP-LIMPEZA-E-ADITIVO:
// (1) Edição de perfil: omitir campos só se já eram vazios ou categorias não mudaram;
//     desmarcar horários manda `disponibilidade: []`; desmarcar categorias mostra erro;
//     dia sem período (ou período sem dia) mostra aviso e não salva calado.
// (2) Pedido em andamento: card do topo do aditivo aprovado e não pago mostra
//     "Aguardando pagamento", sem "Aditivo aguardando sua resposta" nem "Aprovar aditivo".
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:trato/dados/cliente_api.dart';
import 'package:trato/dados/repositorios_api.dart';
import 'package:trato/dados/servicos_api.dart';
import 'package:trato/dados/sessao.dart';
import 'package:trato/telas/pedidos/modelos.dart';
import 'package:trato/telas/pedidos/pecas.dart';
import 'package:trato/telas/pedidos/pedido_execucao_tela.dart';
import 'package:trato/telas/profissional_cadastro/cadastro.dart';
import 'package:trato/telas/profissional_cadastro/cadastro_profissional_tela.dart';
import 'package:trato/tema/tema.dart';

import 'apoio/fontes.dart';

http.Response _json(Object corpo, [int status = 200]) => http.Response.bytes(
      utf8.encode(jsonEncode(corpo)),
      status,
      headers: const {'content-type': 'application/json'},
    );

Future<void> _abrir(WidgetTester t, Widget tela) async {
  t.view.physicalSize = const Size(390, 1600);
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

class _CadastroFake implements ServicoCadastroProfissional {
  _CadastroFake(this.atual);
  final DadosCadastroProfissional atual;
  DadosCadastroProfissional? salvo;

  @override
  Future<OpcoesCadastro> carregarOpcoes() async => opcoesCadastroPadrao;

  @override
  Future<DadosCadastroProfissional?> carregarAtual() async => atual;

  @override
  Future<void> salvar(DadosCadastroProfissional dados) async => salvo = dados;
}

void main() {
  setUpAll(carregarFontesTrato);

  group('1. Edição de perfil — PATCH e validações', () {
    testWidgets(
        'perfil com horários: desmarcar tudo manda disponibilidade: [] e omite categorias não mexidas',
        (t) async {
      Map<String, Object?>? patchPerfil;
      final api = ClienteApi(
        urlBase: 'https://api.teste',
        sessao: SessaoTrato()..entrar('token'),
        cliente: MockClient((r) async {
          if (r.url.path == '/v1/catalogo/categorias') {
            return _json([
              {'id': 'cat-1', 'nome': 'Eletricista'},
              {'id': 'cat-2', 'nome': 'Encanador'},
            ]);
          }
          if (r.url.path == '/v1/catalogo/cidades') {
            return _json([
              {'id': 'cid-1', 'nome': 'Belo Horizonte'},
            ]);
          }
          if (r.method == 'GET' && r.url.path == '/v1/profissional/perfil') {
            return _json({
              'usuario_id': 'u1',
              'bio': 'Bio antiga',
              'categorias': ['cat-1'],
              'regioes': [
                {'cidade_id': 'cid-1'},
              ],
              'disponibilidade': [
                {'dia_semana': 0, 'inicio': '08:00', 'fim': '12:00'},
              ],
              'portfolio': const [],
            });
          }
          if (r.method == 'PATCH' && r.url.path == '/v1/profissional/perfil') {
            patchPerfil = jsonDecode(r.body) as Map<String, Object?>;
            return _json({});
          }
          if (r.method == 'PATCH' && r.url.path == '/v1/me') {
            return _json({});
          }
          return http.Response('unexpected ${r.method} ${r.url.path}', 500);
        }),
      );

      final servico = ServicoCadastroProfissionalApi(api);
      await _abrir(
        t,
        CadastroProfissionalTela(
          servico: servico,
          edicao: true,
          nomeInicial: 'Carlos Almeida',
          aoConcluir: () {},
        ),
      );

      await _tocar(t, find.text('Área e horários'));
      // Desmarca o dia e o período carregados do perfil.
      await _tocar(t, find.text('Seg'));
      await _tocar(t, find.text('Manhã'));
      await _tocar(t, find.text('Salvar alterações'));
      expect(find.text('Você ficará sem horários disponíveis. Salvar assim?'), findsOneWidget);
      await _tocar(t, find.text('Salvar assim'));

      expect(patchPerfil, isNotNull);
      expect(patchPerfil!.containsKey('disponibilidade'), isTrue);
      expect(patchPerfil!['disponibilidade'], isEmpty);
      expect(patchPerfil!.containsKey('categorias'), isFalse);
    });

    testWidgets('dia sem período e período sem dia mostram aviso e não salvam calado', (t) async {
      final servico = _CadastroFake(const DadosCadastroProfissional(
        nome: 'Carlos Almeida',
        sobre: 'Bio',
        categorias: {'Eletricista'},
        cidade: 'Belo Horizonte',
        raioKm: 0,
        dias: {'Seg'},
        periodos: {'Manhã'},
        portfolio: [],
      ));

      await _abrir(t, CadastroProfissionalTela(servico: servico, edicao: true, aoConcluir: () {}));
      await _tocar(t, find.text('Área e horários'));
      // Deixa Seg marcado e desmarca Manhã -> precisa avisar.
      await _tocar(t, find.text('Manhã'));
      await _tocar(t, find.text('Salvar alterações'));
      expect(servico.salvo, isNull);
      expect(find.text('Escolha pelo menos um período.'), findsOneWidget);

      // Agora desmarca Seg e marca Manhã -> período sem dia também precisa avisar.
      await _tocar(t, find.text('Seg'));
      await _tocar(t, find.text('Manhã'));
      await _tocar(t, find.text('Salvar alterações'));
      expect(servico.salvo, isNull);
      expect(find.text('Escolha pelo menos um dia.'), findsOneWidget);
    });

    testWidgets('desmarcar todas as categorias na edição bloqueia com mensagem clara', (t) async {
      final servico = _CadastroFake(const DadosCadastroProfissional(
        nome: 'Carlos Almeida',
        sobre: 'Bio',
        categorias: {'Eletricista'},
        cidade: 'Belo Horizonte',
        raioKm: 0,
        dias: {'Seg'},
        periodos: {'Manhã'},
        portfolio: [],
      ));

      await _abrir(t, CadastroProfissionalTela(servico: servico, edicao: true, aoConcluir: () {}));
      await _tocar(t, find.text('Categorias'));
      await _tocar(t, find.text('Eletricista'));
      await _tocar(t, find.text('Salvar alterações'));
      expect(servico.salvo, isNull);
      expect(find.text('Escolha pelo menos uma categoria.'), findsOneWidget);
    });
  });

  group('2. Pedido em andamento — card do topo do aditivo aprovado sem pagamento', () {
    ClienteApi apiComAditivo(String estadoAditivo) => ClienteApi(
          urlBase: 'https://api.teste',
          sessao: SessaoTrato()..entrar('token'),
          cliente: MockClient((r) async {
            if (r.url.path == '/v1/pedidos/p1') {
              return _json({
                'id': 'p1',
                'estado': 'em_andamento',
                'estado_nome': 'Em andamento',
                'cliente_id': 'c1',
                'aberto_em': '2026-12-06T10:00:00Z',
                'titulo': 'Conserto de tomada',
                'valor_centavos': 15000,
                'acoes_permitidas': const <String>[],
              });
            }
            if (r.url.path == '/v1/contratos/p1/aditivos') {
              return _json([
                {
                  'id': 'a1',
                  'descricao': 'Cabo extra 10m',
                  'valor_centavos': 5000,
                  'estado': estadoAditivo,
                },
              ]);
            }
            if (r.url.path == '/v1/pedidos/p1/notas') return _json(const []);
            if (r.url.path == '/v1/pedidos/p1/saldo') {
              return _json({
                'cliente_pagou_centavos': 15000,
                'retido_centavos': 15000,
                'a_liberar_centavos': 0,
                'liberado_centavos': 0,
              });
            }
            return _json({});
          }),
        );

    testWidgets('aprovado e não pago mostra "Aguardando pagamento" no card do topo, sem Aprovar',
        (t) async {
      final pedido = await RepositorioPedidosApi(apiComAditivo('aprovado')).acompanhar('p1');
      expect(pedido.aditivo, isNotNull);
      expect(pedido.aditivo!.estado, EstadoAditivo.aprovado);

      await _abrir(
        t,
        PedidoExecucaoTela(
          pedido: pedido,
          atualizarAditivoLocalmente: false,
          aoAprovarAditivo: () {},
          aoRecusarAditivo: () {},
        ),
      );

      final cartao = find.byType(CartaoAditivo);
      expect(cartao, findsOneWidget);
      expect(
        find.descendant(of: cartao, matching: find.text('Aguardando pagamento')),
        findsOneWidget,
      );
      expect(find.text('Aditivo aguardando sua resposta'), findsNothing);
      expect(find.text('Aprovar aditivo'), findsNothing);
      expect(find.text('Recusar'), findsNothing);
    });

    test('pago não exibe card pendente no topo', () async {
      final pedido = await RepositorioPedidosApi(apiComAditivo('pago')).acompanhar('p1');
      expect(pedido.aditivo, isNull);
    });
  });
}
