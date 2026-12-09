import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:trato/telas/fluxo/com_estado_do_bloqueio.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:trato/dados/cliente_api.dart';
import 'package:trato/dados/erros.dart';
import 'package:trato/dados/servico_bloqueio_api.dart';
import 'package:trato/dados/sessao.dart';
import 'package:trato/telas/cliente/modelos.dart';
import 'package:trato/telas/cliente/perfil_profissional_tela.dart';
import 'package:trato/telas/fluxo/rotas.dart';
import 'package:trato/telas/lgpd/bloqueios.dart';
import 'package:trato/telas/lgpd/central_privacidade_tela.dart';
import 'package:trato/telas/lgpd/modelos.dart';
import 'package:trato/telas/pedidos/chat_pedido_tela.dart';
import 'package:trato/telas/pedidos/modelos.dart';
import 'package:trato/tema/tema.dart';

Widget _envolver(Widget tela) => MaterialApp(theme: TemaTrato.claro, home: tela);

class _ServicoPrivacidadeFake implements ServicoPrivacidade {
  @override
  Future<List<Consentimento>> consentimentos() async => const [];

  @override
  Future<void> alterarConsentimento(String id, {required bool ativo}) async {}

  @override
  Future<String?> solicitarExportacao() async => null;

  @override
  Future<void> solicitarExclusao() async {}
}

class _ServicoBloqueioErro implements ServicoBloqueio {
  _ServicoBloqueioErro(this.erroListar);

  final Object erroListar;

  @override
  Future<List<PessoaBloqueada>> listar() async => throw erroListar;

  @override
  Future<PessoaBloqueada> bloquear(String usuarioId, {String? motivo}) async => throw erroListar;

  @override
  Future<void> desbloquear(String usuarioId) async {}
}

class _ServicoBloqueioFalhaDesbloquear implements ServicoBloqueio {
  @override
  Future<List<PessoaBloqueada>> listar() async => [
        PessoaBloqueada(
          usuarioId: 'u-1',
          nome: 'Carlos',
          criadoEm: DateTime.utc(2026, 4, 1),
        ),
      ];

  @override
  Future<PessoaBloqueada> bloquear(String usuarioId, {String? motivo}) async =>
      throw UnimplementedError();

  @override
  Future<void> desbloquear(String usuarioId) async =>
      throw const ErroTrato(TipoErro.servidor, 'Falha no servidor', codigoHttp: 500);
}

void main() {
  group('ServicoBloqueioApi', () {
    test('lista, bloqueia e desbloqueia via /v1/bloqueios', () async {
      final chamadas = <String>[];
      final cliente = MockClient((req) async {
        chamadas.add('${req.method} ${req.url.path}');
        if (req.method == 'GET' && req.url.path == '/v1/bloqueios') {
          return http.Response(
            jsonEncode([
              {
                'usuario_id': 'u-10',
                'nome': 'João Silva',
                'criado_em': '2026-04-10T12:00:00Z',
              },
              {
                'usuario_id': 'u-11',
                'nome': null,
                'criado_em': null,
              },
            ]),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }
        if (req.method == 'POST' && req.url.path == '/v1/bloqueios') {
          final corpo = jsonDecode(req.body) as Map<String, dynamic>;
          expect(corpo['usuario_id'], 'u-20');
          expect(corpo['motivo'], 'Incômodo');
          return http.Response(
            jsonEncode({
              'usuario_id': 'u-20',
              'nome': 'Maria Souza',
              'criado_em': '2026-04-12T15:30:00Z',
            }),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }
        if (req.method == 'DELETE' && req.url.path == '/v1/bloqueios/u-20') {
          return http.Response('', 204);
        }
        return http.Response('not found', 404);
      });

      final api = ClienteApi(
        urlBase: 'https://api.trato.test',
        sessao: SessaoTrato()..entrar('tok'),
        cliente: cliente,
      );
      final servico = ServicoBloqueioApi(api);

      final lista = await servico.listar();
      expect(lista, hasLength(2));
      expect(lista[0].usuarioId, 'u-10');
      expect(lista[0].nome, 'João Silva');
      expect(lista[1].nome, 'Usuário');

      final bloqueada = await servico.bloquear('u-20', motivo: 'Incômodo');
      expect(bloqueada.usuarioId, 'u-20');
      expect(bloqueada.nome, 'Maria Souza');

      await servico.desbloquear('u-20');

      expect(chamadas, [
        'GET /v1/bloqueios',
        'POST /v1/bloqueios',
        'DELETE /v1/bloqueios/u-20',
      ]);
    });

    test('propaga 503 com codigoHttp 503', () async {
      final cliente = MockClient((req) async => http.Response(
            jsonEncode({'detail': textoBloqueioIndisponivel}),
            503,
            headers: {'content-type': 'application/json; charset=utf-8'},
          ));
      final api = ClienteApi(
        urlBase: 'https://api.trato.test',
        sessao: SessaoTrato()..entrar('tok'),
        cliente: cliente,
      );
      final servico = ServicoBloqueioApi(api);

      await expectLater(
        servico.listar(),
        throwsA(isA<ErroTrato>().having((e) => e.codigoHttp, 'codigoHttp', 503)),
      );
    });
  });

  group('Menu Bloquear no chat e perfil', () {
    testWidgets('ChatPedidoTela mostra Bloquear junto de Denunciar no menu', (tester) async {
      var bloqueou = false;
      await tester.pumpWidget(
        _envolver(
          ChatPedidoTela(
            conversa: const ConversaPedido(
              nome: 'Carlos',
              iniciais: 'CA',
              numeroPedido: '#1001',
              situacao: 'Aberto',
              usuarioId: 'u-carlos',
              mensagens: [],
              respostasRapidas: [],
            ),
            aoDenunciar: () {},
            aoBloquear: () => bloqueou = true,
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byTooltip('Mais opções'));
      await tester.pumpAndSettle();

      expect(find.text('Denunciar'), findsOneWidget);
      expect(find.text('Bloquear'), findsOneWidget);

      await tester.tap(find.text('Bloquear'));
      await tester.pumpAndSettle();
      expect(bloqueou, isTrue);
    });

    testWidgets('PerfilProfissionalTela mostra Bloquear junto de Denunciar no menu',
        (tester) async {
      var bloqueou = false;
      const perfil = Profissional(
        id: 'u-pro',
        nome: 'Marcos Lima',
        iniciais: 'ML',
        verificacao: 'Verificado',
        especialidade: 'Eletricista',
        servicosConcluidos: 12,
        nota: 4.9,
        distanciaKm: 2.0,
        detalhe: DetalhePerfil(
          noTratoDesde: 2025,
          totalAvaliacoes: 10,
          taxaConclusao: 98,
          verificacoes: ['Identidade verificada'],
          avaliacoes: [],
          bio: 'Eletricista residencial.',
        ),
      );
      await tester.pumpWidget(
        _envolver(
          PerfilProfissionalTela(
            profissional: perfil,
            aoDenunciar: () {},
            aoBloquear: () => bloqueou = true,
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byTooltip('Mais opções'));
      await tester.pumpAndSettle();

      expect(find.text('Denunciar'), findsOneWidget);
      expect(find.text('Bloquear'), findsOneWidget);

      await tester.tap(find.text('Bloquear'));
      await tester.pumpAndSettle();
      expect(bloqueou, isTrue);
    });
  });

  group('Pessoa já bloqueada', () {
    const conversa = ConversaPedido(
      nome: 'Carlos',
      iniciais: 'CA',
      numeroPedido: '#1001',
      situacao: 'Aberto',
      usuarioId: 'u-carlos',
      mensagens: [],
      respostasRapidas: [],
    );

    testWidgets('chat: avisa, desativa o envio e o menu vira Desbloquear', (tester) async {
      final estado = ValueNotifier<bool>(true);
      var desbloqueou = false;
      await tester.pumpWidget(_envolver(ChatPedidoTela(
        conversa: conversa,
        aoDenunciar: () {},
        aoBloquear: () {},
        bloqueado: estado,
        aoDesbloquear: () {
          desbloqueou = true;
          estado.value = false;
        },
      )));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('aviso-bloqueado')), findsOneWidget);
      expect(find.text('Escreva uma mensagem'), findsNothing);
      await tester.tap(find.byTooltip('Mais opções'));
      await tester.pumpAndSettle();
      expect(find.text('Bloquear'), findsNothing);
      await tester.tap(find.text('Desbloquear').last);
      await tester.pumpAndSettle();
      expect(desbloqueou, isTrue);
      expect(find.byKey(const Key('aviso-bloqueado')), findsNothing);
      expect(find.text('Escreva uma mensagem'), findsOneWidget);
    });

    testWidgets('perfil: avisa, desativa o pedido e o menu vira Desbloquear', (tester) async {
      final estado = ValueNotifier<bool>(true);
      var desbloqueou = false;
      const perfil = Profissional(
        id: 'u-pro',
        nome: 'Marcos Lima',
        iniciais: 'ML',
        verificacao: 'Verificado',
        especialidade: 'Eletricista',
        servicosConcluidos: 12,
        nota: 4.9,
        distanciaKm: 2.0,
        detalhe: DetalhePerfil(
          noTratoDesde: 2025,
          totalAvaliacoes: 10,
          taxaConclusao: 98,
          verificacoes: ['Identidade verificada'],
          avaliacoes: [],
          bio: 'Eletricista residencial.',
        ),
      );
      var pediu = false;
      await tester.pumpWidget(_envolver(PerfilProfissionalTela(
        profissional: perfil,
        aoPedirOrcamento: (_) => pediu = true,
        aoDenunciar: () {},
        aoBloquear: () {},
        bloqueado: estado,
        aoDesbloquear: () {
          desbloqueou = true;
          estado.value = false;
        },
      )));
      await tester.pumpAndSettle();
      expect(find.text('Você bloqueou esta pessoa. Para pedir orçamento ou trocar mensagens, '
          'desbloqueie no menu (três pontos).'), findsOneWidget);
      await tester.tap(find.textContaining('Pedir orçamento ao'), warnIfMissed: false);
      expect(pediu, isFalse);
      await tester.tap(find.byTooltip('Mais opções'));
      await tester.pumpAndSettle();
      expect(find.text('Bloquear'), findsNothing);
      await tester.tap(find.text('Desbloquear'));
      await tester.pumpAndSettle();
      expect(desbloqueou, isTrue);
      expect(find.byKey(const Key('aviso-bloqueado')), findsNothing);
    });
  });

  testWidgets('o estado do bloqueio é consultado uma vez por abertura, não a cada rebuild',
      (tester) async {
    var consultas = 0;
    ValueNotifier<bool>? visto;
    Widget tela(String? id) => _envolver(ComEstadoDoBloqueio(
          usuarioId: id,
          criar: (_) {
            consultas++;
            return ValueNotifier<bool>(false);
          },
          construir: (_, estado) {
            visto = estado;
            return const SizedBox();
          },
        ));
    await tester.pumpWidget(tela('u-1'));
    final primeiro = visto;
    await tester.pumpWidget(tela('u-1'));
    await tester.pumpWidget(tela('u-1'));
    expect(consultas, 1);
    expect(visto, same(primeiro));
    await tester.pumpWidget(tela('u-2'));
    expect(consultas, 2);
    await tester.pumpWidget(tela(null));
    expect(consultas, 2);
    expect(visto, isNull);
  });

  group('confirmarBloqueio', () {
    testWidgets('explica que serviços contratados não são cancelados e confirma/cancela',
        (tester) async {
      bool? resultado;
      await tester.pumpWidget(
        _envolver(
          Builder(
            builder: (context) => Scaffold(
              body: ElevatedButton(
                onPressed: () async {
                  resultado = await confirmarBloqueio(context, nome: 'Ana');
                },
                child: const Text('Abrir'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Abrir'));
      await tester.pumpAndSettle();

      expect(find.text('Bloquear Ana?'), findsOneWidget);
      expect(
        find.textContaining('Serviços já contratados não são cancelados'),
        findsOneWidget,
      );

      await tester.tap(find.text('Cancelar'));
      await tester.pumpAndSettle();
      expect(resultado, isFalse);

      await tester.tap(find.text('Abrir'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Bloquear'));
      await tester.pumpAndSettle();
      expect(resultado, isTrue);
    });
  });

  group('PessoasBloqueadasTela e CentralPrivacidadeTela', () {
    testWidgets('lista pessoas, desbloqueia e exibe estado vazio', (tester) async {
      final servico = ServicoBloqueioMemoria();
      await servico.bloquear('u-1');

      await tester.pumpWidget(_envolver(PessoasBloqueadasTela(servico: servico)));
      await tester.pumpAndSettle();

      expect(find.text('Usuário'), findsOneWidget);
      expect(find.byKey(const ValueKey('desbloquear-u-1')), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('desbloquear-u-1')));
      await tester.pumpAndSettle();

      expect(find.text('Usuário'), findsNothing);
      expect(find.byKey(const ValueKey('bloqueio-vazio')), findsOneWidget);
      expect(find.text('Você não bloqueou ninguém.'), findsOneWidget);
    });

    testWidgets('trata 503 mostrando mensagem de indisponibilidade', (tester) async {
      final servico = _ServicoBloqueioErro(
        const ErroTrato(TipoErro.servidor, 'Indisponível', codigoHttp: 503),
      );

      await tester.pumpWidget(_envolver(PessoasBloqueadasTela(servico: servico)));
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('bloqueio-indisponivel')), findsOneWidget);
      expect(find.text(textoBloqueioIndisponivel), findsOneWidget);
    });

    testWidgets('mostra erro ao lado do item quando desbloquear falha', (tester) async {
      await tester.pumpWidget(
        _envolver(PessoasBloqueadasTela(servico: _ServicoBloqueioFalhaDesbloquear())),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('desbloquear-u-1')));
      await tester.pumpAndSettle();

      expect(find.text('Carlos'), findsOneWidget);
      expect(find.text('Falha no servidor'), findsOneWidget);
    });

    testWidgets('CentralPrivacidadeTela exibe botão Pessoas bloqueadas', (tester) async {
      var abriu = false;
      await tester.pumpWidget(
        _envolver(
          CentralPrivacidadeTela(
            servico: _ServicoPrivacidadeFake(),
            aoAbrirBloqueados: () => abriu = true,
          ),
        ),
      );
      await tester.pumpAndSettle();

      final botao = find.byKey(const ValueKey('botao-pessoas-bloqueadas'));
      expect(botao, findsOneWidget);
      await tester.ensureVisible(botao);
      await tester.tap(botao);
      await tester.pumpAndSettle();
      expect(abriu, isTrue);
    });
  });

  group('Erro 403 neutro em envio', () {
    testWidgets('RotasTrato.tentarOrcamento exibe mensagem neutra no 403', (tester) async {
      await tester.pumpWidget(
        _envolver(
          Builder(
            builder: (context) => Scaffold(
              body: ElevatedButton(
                onPressed: () => RotasTrato.tentarOrcamento(
                  context,
                  () async => throw const ErroTrato(
                    TipoErro.recusado,
                    'Forbidden',
                    codigoHttp: 403,
                  ),
                ),
                child: const Text('Enviar'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Enviar'));
      await tester.pumpAndSettle();

      expect(find.text(textoErroBloqueio403), findsOneWidget);
    });
  });
}
