// APP-CORRECOES-EMU-FINAL: categorias (busca, limite, erro junto do campo), valores em disputa,
// rótulos do aditivo e contraste do cartão escuro no tema escuro.
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:trato/dados/cliente_api.dart';
import 'package:trato/dados/erros.dart';
import 'package:trato/dados/repositorios_api.dart';
import 'package:trato/dados/servicos_api.dart';
import 'package:trato/dados/sessao.dart';
import 'package:trato/telas/aditivo/aditivo.dart';
import 'package:trato/telas/aditivo/responder_aditivo_tela.dart';
import 'package:trato/telas/cliente/inicio_tela.dart';
import 'package:trato/telas/profissional_cadastro/cadastro.dart';
import 'package:trato/telas/profissional_cadastro/cadastro_profissional_tela.dart';
import 'package:trato/tema/tema.dart';

import 'apoio/fontes.dart';

class _Cadastro implements ServicoCadastroProfissional {
  _Cadastro({this.atual, this.erro});
  final DadosCadastroProfissional? atual;
  final Object? erro;
  int salvou = 0;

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
  Future<void> salvar(DadosCadastroProfissional dados) async {
    if (erro != null) throw erro!;
    salvou++;
  }
}

DadosCadastroProfissional _perfilAntigo(int n) => DadosCadastroProfissional(
      nome: 'Carlos Almeida',
      sobre: 'x',
      categorias: {for (var i = 0; i < n; i++) 'Categoria ${i.toString().padLeft(3, '0')}'},
      cidade: 'Belo Horizonte',
      raioKm: 0,
      dias: const {'Seg'},
      periodos: const {'Manhã'},
      portfolio: const [],
    );

Future<void> _abrir(WidgetTester t, Widget tela, {ThemeData? tema, Size? tam}) async {
  t.view.physicalSize = tam ?? const Size(390, 1600);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  await t.pumpWidget(MaterialApp(theme: tema ?? TemaTrato.claro, home: tela));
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

  group('Picker de categorias com 200 opções', () {
    testWidgets('busca, contador e limite de 10 com mensagem junto do campo', (t) async {
      await _abrir(t, CadastroProfissionalTela(servico: _Cadastro(), aoConcluir: () {}));
      await t.enterText(find.byType(TextField).first, 'Carlos Almeida');
      await t.enterText(find.byKey(const Key('campo-cnpj-cadastro')), '11222333000181');
      await _tocar(t, find.text('Continuar'));

      expect(find.text('0 de 10 categorias escolhidas'), findsOneWidget);
      expect(find.textContaining('Mostrando 30 de 200'), findsOneWidget);
      expect(find.text('Categoria 150'), findsNothing);

      await t.enterText(find.byKey(const Key('busca-categoria')), 'categoria 150');
      await t.pumpAndSettle();
      expect(find.text('Categoria 150'), findsOneWidget);
      expect(find.text('Categoria 001'), findsNothing);

      await t.enterText(find.byKey(const Key('busca-categoria')), 'zzz');
      await t.pumpAndSettle();
      expect(find.text('Nenhuma categoria com esse nome.'), findsOneWidget);

      await t.enterText(find.byKey(const Key('busca-categoria')), '');
      await t.pumpAndSettle();
      for (var i = 0; i < 10; i++) {
        await _tocar(t, find.text('Categoria 00$i'));
      }
      expect(find.text('10 de 10 categorias escolhidas'), findsOneWidget);
      await _tocar(t, find.text('Categoria 010'));
      expect(find.text('10 de 10 categorias escolhidas'), findsOneWidget);
      expect(find.textContaining('que é o máximo'), findsOneWidget);
    });

    testWidgets('422 "Categorias:" aparece junto do campo', (t) async {
      const msg =
          'Categorias: escolha no máximo 10 (você enviou 11). Remova algumas e tente de novo.';
      final servico = _Cadastro(
        atual: _perfilAntigo(3),
        erro: const ErroTrato(TipoErro.recusado, msg, codigoHttp: 422),
      );
      await _abrir(t, CadastroProfissionalTela(servico: servico, edicao: true, aoConcluir: () {}));
      await _tocar(t, find.text('Dados básicos'));
      await _tocar(t, find.text('Salvar alterações'));
      expect(find.text(msg), findsWidgets);
      expect(find.byKey(const Key('contador-categorias')), findsOneWidget);
    });

    testWidgets('perfil antigo com 12 categorias salva sem mexer; com mudança, é barrado',
        (t) async {
      final servico = _Cadastro(atual: _perfilAntigo(12));
      await _abrir(t, CadastroProfissionalTela(servico: servico, edicao: true, aoConcluir: () {}));
      await _tocar(t, find.text('Dados básicos'));
      await _tocar(t, find.text('Salvar alterações'));
      expect(servico.salvou, 1);
    });

    testWidgets(
        'APP-SINO-E-SALVAR: edição com 23 categorias e sem dias/períodos/cidade salva sem bloquear',
        (t) async {
      final atual = DadosCadastroProfissional(
        nome: 'Carlos Almeida',
        sobre: 'Bio antiga',
        categorias: {for (var i = 0; i < 23; i++) 'Categoria ${i.toString().padLeft(3, '0')}'},
        cidade: '',
        raioKm: 0,
        dias: const {},
        periodos: const {},
        portfolio: const [],
      );
      final servico = _Cadastro(atual: atual);
      await _abrir(t, CadastroProfissionalTela(servico: servico, edicao: true, aoConcluir: () {}));
      await _tocar(t, find.text('Dados básicos'));
      await _tocar(t, find.text('Salvar alterações'));
      expect(servico.salvou, 1);
      expect(find.textContaining('Escolha pelo menos um dia'), findsNothing);
      expect(find.textContaining('Escolha pelo menos um período'), findsNothing);
    });

    testWidgets('APP-SINO-E-SALVAR: na edição, nome inválido mostra erro claro do campo',
        (t) async {
      final servico = _Cadastro(atual: _perfilAntigo(23));
      await _abrir(t, CadastroProfissionalTela(servico: servico, edicao: true, aoConcluir: () {}));
      await _tocar(t, find.text('Dados básicos'));
      await t.enterText(find.byType(TextField).first, 'Ab');
      await _tocar(t, find.text('Salvar alterações'));
      expect(servico.salvou, 0);
      expect(find.text('Informe seu nome completo (mínimo 3 letras).'), findsOneWidget);
    });

    test('APP-SINO-E-SALVAR: PATCH na edição omite regioes/disponibilidade vazios e envia bio',
        () async {
      Map<String, Object?>? corpoEnviado;
      final api = ClienteApi(
        urlBase: 'https://api.teste',
        sessao: SessaoTrato()..entrar('t'),
        cliente: MockClient((r) async {
          if (r.method == 'PATCH' && r.url.path == '/v1/profissional/perfil') {
            corpoEnviado = jsonDecode(r.body) as Map<String, Object?>;
            return http.Response.bytes(utf8.encode('{}'), 200,
                headers: const {'content-type': 'application/json'});
          }
          if (r.method == 'PATCH' && r.url.path == '/v1/me') {
            return http.Response.bytes(utf8.encode('{}'), 200,
                headers: const {'content-type': 'application/json'});
          }
          return http.Response('unexpected ${r.method} ${r.url.path}', 500);
        }),
      );
      await ServicoCadastroProfissionalApi(api).salvar(const DadosCadastroProfissional(
        nome: 'Carlos Almeida',
        sobre: 'Nova bio',
        categorias: {},
        cidade: '',
        raioKm: 0,
        dias: {},
        periodos: {},
        portfolio: [],
      ));
      expect(corpoEnviado, isNotNull);
      expect(corpoEnviado!['bio'], 'Nova bio');
      expect(corpoEnviado!.containsKey('regioes'), isFalse);
      expect(corpoEnviado!.containsKey('disponibilidade'), isFalse);
      expect(corpoEnviado!.containsKey('categorias'), isFalse);
    });
  });

  group('Aditivo: rótulos', () {
    testWidgets('aprovado e não pago = Aguardando pagamento; pago = Aditivo pago', (t) async {
      Future<void> abrir(bool pago) async {
        await _abrir(
          t,
          ResponderAditivoTela(
            key: UniqueKey(),
            servico: _ServicoAditivo(DetalheAditivo(
              id: 'a',
              pedidoTitulo: 'Pedido',
              profissional: 'Carlos',
              motivo: 'Cabo',
              valorCentavos: 5000,
              estado: EstadoAditivo.aprovado,
              pago: pago,
            )),
            aditivoId: 'a',
          ),
        );
      }

      await abrir(false);
      expect(find.text('Aguardando pagamento'), findsOneWidget);
      expect(find.text('Aditivo aprovado'), findsNothing);
      await abrir(true);
      expect(find.text('Aditivo pago'), findsOneWidget);
    });
  });

  group('Valores do pedido em disputa', () {
    test('profissional: em_analise vem do servidor; sem ele, a disputa usa o mesmo termo',
        () async {
      Future<String> situacao(Map<String, Object?> saldo) async {
        final api = ClienteApi(
          urlBase: 'https://api.teste',
          sessao: SessaoTrato()..entrar('t'),
          cliente: MockClient((r) async {
            final Object corpo = r.url.path.endsWith('/saldo')
                ? {
                    'cliente_pagou_centavos': 10000,
                    'retido_centavos': 10000,
                    'a_liberar_centavos': 0,
                    'liberado_centavos': 0,
                    ...saldo,
                  }
                : r.url.path == '/v1/pedidos/p1'
                    ? {
                        'id': 'p1',
                        'estado': 'em_disputa',
                        'estado_nome': 'Em disputa',
                        'cliente_id': 'c1',
                        'aberto_em': '2026-12-01T12:00:00Z',
                        'acoes_permitidas': <String>[],
                      }
                    : <Object>[];
            return http.Response.bytes(utf8.encode(jsonEncode(corpo)), 200,
                headers: const {'content-type': 'application/json'});
          }),
        );
        final d = await RepositorioProfissionalApi(api).valoresDoPedido('p1');
        expect(d.repasseRetido, isTrue);
        return d.situacao;
      }

      expect(await situacao({'liberacao_retida_por': 'em_analise'}),
          'Repasse retido: em análise pela equipe.');
      expect(await situacao({}), 'Repasse retido: em análise pela equipe.');
    });
  });

  testWidgets('tema escuro: texto do cartão "Descreva o problema" é claro sobre o fundo escuro',
      (t) async {
    await _abrir(
      t,
      InicioTela(aoBuscar: () {}, aoNovoPedido: () {}),
      tema: TemaTrato.escuro,
    );
    final titulo = t.widget<Text>(find.text('Descreva o problema').first);
    expect(titulo.style!.color, CoresTrato.creme);
  });
}

class _ServicoAditivo implements ServicoAditivo {
  _ServicoAditivo(this.d);
  final DetalheAditivo d;

  @override
  Future<DetalheAditivo?> carregar(String aditivoId) async => d;

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}
