// APP-ABRIR-PROBLEMA: o aviso `pedido.checkin_reconhecido` leva ao pedido, e no pedido agendado
// (visita já passada) o cliente abre o relato "O profissional não compareceu".
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:trato/dados/repositorios_api.dart';
import 'package:trato/telas/fluxo/deep_link_modelo.dart';
import 'package:trato/telas/fluxo/rotas.dart';
import 'package:trato/telas/notificacoes/modelos.dart';
import 'package:trato/telas/notificacoes/servico_repositorio.dart';
import 'package:trato/telas/pedidos/modelos.dart';
import 'package:trato/tema/tema.dart';

import 'apoio/exemplos/dados/repositorios_fake.dart';
import 'apoio/exemplos/demo.dart';
import 'apoio/fontes.dart';

class _Pedidos extends RepositorioPedidosFake {
  @override
  Future<PedidoEmExecucao> acompanhar(String pedidoId) async =>
      const PedidoEmExecucao(
        numero: '#1',
        titulo: 'Visita marcada',
        etapas: [],
        fotos: [],
        estadoApi: 'agendado',
        visita: '01/12, 09:00 às 11:00',
      );
}

void main() {
  setUpAll(carregarFontesTrato);

  test('o toque no aviso leva o cliente ao pedido', () {
    const evento = 'pedido.checkin_reconhecido';
    final push = resultadoDoPush(
        {'tela': 'pedido', 'pedido_id': 'abc123', 'evento': evento});
    expect((push.destino, push.id), (DestinoApp.pedido, 'abc123'));
    // Caixa de notificações sem `tela`: deduz pelo tipo.
    final caixa = RotasTrato.destinoDaCaixa(
      Notificacao(
        id: 'n1',
        tipo: tipoDaNotificacao(evento),
        titulo: 't',
        texto: 'x',
        quando: 'agora',
        destinoId: 'abc123',
      ),
      modoAtualProfissional: false,
    );
    expect((caixa?.destino, caixa?.id), (DestinoApp.pedido, 'abc123'));
  });

  testWidgets(
      'pedido agendado com a visita passada: relatar que não compareceu',
      (t) async {
    t.view.physicalSize = const Size(390, 3200);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    ligarDemoNosTestes();
    RotasTrato.repos = repositoriosDemo(pedidos: _Pedidos());
    await t.pumpWidget(
      MaterialApp(
          theme: TemaTrato.claro,
          home: RotasTrato.pedidoDoClienteParaTeste('p1')),
    );
    await t.pump();
    await t.pump(const Duration(seconds: 1));
    await t.tap(find.text('Relatar problema'));
    await t.pumpAndSettle();
    expect(find.text('Enviar relato'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });

  test('o motivo da tela é o que o servidor chama de nao_compareceu', () {
    expect(const TextosPadraoTelas().motivos.last,
        'O profissional não compareceu');
  });
}
