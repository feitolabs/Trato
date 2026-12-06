import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:trato/telas/pedidos/chat_pedido_tela.dart';
import 'package:trato/telas/pedidos/modelos.dart';
import 'package:trato/telas/pedidos/pecas.dart';
import 'package:trato/telas/pedidos/pedido_execucao_tela.dart';
import 'package:trato/telas/pedidos/recursos_mvp.dart';
import 'package:trato/telas/pedidos/seus_pedidos_tela.dart';
import 'package:trato/tema/tema.dart';
import 'apoio/exemplos/telas/pedidos/dados_exemplo.dart' as exped;

const _telas = {
  'pequeno 320x568': Size(320, 568),
  'protótipo 390x844': Size(390, 844),
  'tablet 768x1024': Size(768, 1024),
};

Future<void> _abrir(
  WidgetTester tester,
  Widget tela, {
  Size tamanho = const Size(390, 844),
  double fonte = 1,
}) async {
  tester.view.physicalSize = tamanho;
  tester.view.devicePixelRatio = 1;
  tester.platformDispatcher.textScaleFactorTestValue = fonte;
  addTearDown(tester.view.reset);
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  await tester.pumpWidget(
    MaterialApp(
      theme: TemaTrato.claro,
      builder: (context, filho) => EscalaFonteLimitada(child: filho!),
      home: tela,
    ),
  );
}

void main() {
  test('formatarReais', () {
    expect(formatarReais(4500), 'R\$ 45,00');
    expect(formatarReais(5), 'R\$ 0,05');
    expect(formatarReais(123456789), 'R\$ 1.234.567,89');
  });

  group('Seus pedidos', () {
    testWidgets('mostra os pedidos em andamento e troca de aba', (tester) async {
      await _abrir(
          tester,
          const SeusPedidosTela(
            emAndamento: exped.DadosExemplo.pedidosEmAndamento,
            finalizados: exped.DadosExemplo.pedidosFinalizados,
          ));
      expect(find.text('Troca de tomadas e chuveiro'), findsOneWidget);
      expect(find.text('Disputa aberta · em análise'), findsOneWidget);
      expect(find.text('Finalizado'), findsNothing);

      await tester.tap(find.text('Finalizados'));
      await tester.pumpAndSettle();
      expect(find.text('Troca de tomadas e chuveiro'), findsNothing);
      expect(find.text('Finalizado'), findsOneWidget);

      await tester.tap(find.text('Em andamento'));
      await tester.pumpAndSettle();
      expect(find.text('Instalar ventilador de teto'), findsOneWidget);
    });

    testWidgets('tocar no cartão abre o pedido', (tester) async {
      PedidoResumo? aberto;
      await _abrir(
          tester,
          SeusPedidosTela(
              emAndamento: exped.DadosExemplo.pedidosEmAndamento,
              finalizados: exped.DadosExemplo.pedidosFinalizados,
              aoAbrirPedido: (p) => aberto = p));
      await tester.tap(find.text('Vazamento na pia'));
      expect(aberto?.titulo, 'Vazamento na pia');
    });
  });

  group('Pedido em execução', () {
    testWidgets('aprovar o aditivo troca os botões pelo resultado', (tester) async {
      var aprovou = false;
      await _abrir(
          tester,
          PedidoExecucaoTela(
              pedido: exped.DadosExemplo.pedidoEmExecucao, aoAprovarAditivo: () => aprovou = true),
          tamanho: const Size(390, 2200));
      expect(find.text('Aditivo aguardando sua resposta'), findsOneWidget);
      expect(find.textContaining('R\$ 45,00'), findsOneWidget);
      expect(find.text('Pagamento protegido: fica guardado até o serviço ser confirmado.'),
          findsOneWidget);

      await tester.tap(find.text('Aprovar aditivo'));
      await tester.pumpAndSettle();
      expect(aprovou, isTrue);
      expect(find.text('Aguardando pagamento'), findsOneWidget);
      expect(find.text('Recusar'), findsNothing);
    });

    testWidgets('recusar o aditivo', (tester) async {
      var recusou = false;
      await _abrir(
          tester,
          PedidoExecucaoTela(
              pedido: exped.DadosExemplo.pedidoEmExecucao, aoRecusarAditivo: () => recusou = true),
          tamanho: const Size(390, 2200));
      await tester.tap(find.text('Recusar'));
      await tester.pumpAndSettle();
      expect(recusou, isTrue);
      expect(find.text('Aditivo recusado'), findsOneWidget);
      expect(find.text('Aprovar aditivo'), findsNothing);
    });

    test('SOS fica fora do MVP (D13)', () {
      expect(kSosHabilitado, isFalse);
    });

    testWidgets('botão SOS não aparece na execução com kSosHabilitado = false', (tester) async {
      await _abrir(tester,
          PedidoExecucaoTela(pedido: exped.DadosExemplo.pedidoEmExecucao, aoTocarSos: () {}));
      expect(find.text('SOS'), findsNothing);
      expect(find.byType(BotaoSos), findsNothing);
    });

    testWidgets('Conversar e Ver conclusão chamam as ações', (tester) async {
      final toques = <String>[];
      await _abrir(
        tester,
        PedidoExecucaoTela(
          pedido: exped.DadosExemplo.pedidoEmExecucao,
          aoTocarSos: () => toques.add('sos'),
          aoConversar: () => toques.add('conversar'),
          aoVerConclusao: () => toques.add('conclusao'),
        ),
      );
      await tester.tap(find.text('Conversar'));
      await tester.tap(find.text('Ver conclusão'));
      expect(toques, ['conversar', 'conclusao']);
      expect(find.text('Linha do tempo'), findsOneWidget);
    });
  });

  group('Chat do pedido', () {
    testWidgets('pinzinho: enviada, recebida e visualizada', (tester) async {
      await _abrir(
        tester,
        const ChatPedidoTela(
          conversa: ConversaPedido(
            nome: 'Ana S.',
            iniciais: 'AS',
            numeroPedido: '#AAAA',
            situacao: 'Pedido aberto',
            respostasRapidas: [],
            mensagens: [
              MensagemChat(tipo: TipoMensagem.texto, texto: 'um', hora: '10:00', minha: true),
              MensagemChat(
                tipo: TipoMensagem.texto,
                texto: 'dois',
                hora: '10:01',
                minha: true,
                recebida: true,
              ),
              MensagemChat(
                tipo: TipoMensagem.texto,
                texto: 'tres',
                hora: '10:02',
                minha: true,
                recebida: true,
                lida: true,
              ),
              MensagemChat(tipo: TipoMensagem.texto, texto: 'dela', hora: '10:03'),
            ],
          ),
        ),
      );
      expect(find.byKey(const ValueKey('pino-enviada')), findsOneWidget);
      expect(find.byKey(const ValueKey('pino-recebida')), findsOneWidget);
      expect(find.byKey(const ValueKey('pino-visualizada')), findsOneWidget);
      // O pinzinho é só de quem mandou: a mensagem da outra pessoa não tem.
      expect(find.byIcon(Icons.done), findsOneWidget);
      expect(find.byIcon(Icons.done_all), findsNWidgets(2));
    });

    testWidgets('mostra o aviso, a mensagem de sistema e as bolhas', (tester) async {
      await _abrir(
          tester,
          const ChatPedidoTela(
            conversa: exped.DadosExemplo.conversa,
          ));
      expect(find.textContaining('telefones e e-mails ficam ocultos'), findsOneWidget);
      expect(find.text('Vi aqui, vou olhar agora.'), findsOneWidget);
      expect(find.text('15h04'), findsWidgets);
      expect(find.byKey(const ValueKey('pino-visualizada')), findsOneWidget);
      // Com o aviso fixo de contato no topo, a 1ª mensagem fica logo acima da dobra inicial.
      await tester.drag(find.byType(ListView).first, const Offset(0, 150));
      await tester.pumpAndSettle();
      expect(find.text('Serviço iniciado com o seu código às 14h10.', skipOffstage: false),
          findsOneWidget);
    });

    testWidgets('envia mensagem digitada e resposta rápida', (tester) async {
      final enviadas = <String>[];
      await _abrir(
          tester,
          ChatPedidoTela(
              conversa: exped.DadosExemplo.conversa,
              aoEnviar: enviadas.add,
              horaAgora: () => '16h00'));
      await tester.enterText(find.byType(TextField), 'Obrigada!');
      await tester.tap(find.byTooltip('Enviar'));
      await tester.pumpAndSettle();
      expect(find.text('Obrigada!'), findsOneWidget);
      expect(find.text('16h00'), findsOneWidget);

      await tester.tap(find.text('Tudo certo'));
      await tester.pumpAndSettle();
      expect(enviadas, ['Obrigada!', 'Tudo certo']);
    });

    testWidgets('mensagem vazia não é enviada', (tester) async {
      final enviadas = <String>[];
      await _abrir(
          tester, ChatPedidoTela(conversa: exped.DadosExemplo.conversa, aoEnviar: enviadas.add));
      await tester.enterText(find.byType(TextField), '   ');
      await tester.tap(find.byTooltip('Enviar'));
      expect(enviadas, isEmpty);
    });
  });

  group('sem estouro de layout', () {
    final telas = <String, Widget>{
      'seus pedidos': const SeusPedidosTela(
        emAndamento: exped.DadosExemplo.pedidosEmAndamento,
        finalizados: exped.DadosExemplo.pedidosFinalizados,
      ),
      'pedido em execução': const PedidoExecucaoTela(
        pedido: exped.DadosExemplo.pedidoEmExecucao,
      ),
      'chat': const ChatPedidoTela(
        conversa: exped.DadosExemplo.conversa,
      ),
    };
    for (final MapEntry(key: nome, value: tela) in telas.entries) {
      for (final MapEntry(key: nomeTela, value: tamanho) in _telas.entries) {
        for (final fonte in [1.0, 1.3]) {
          testWidgets('$nome — $nomeTela, fonte x$fonte', (tester) async {
            await _abrir(tester, tela, tamanho: tamanho, fonte: fonte);
            await tester.pumpAndSettle();
            expect(tester.takeException(), isNull);
          });
        }
      }
    }
  });
}
