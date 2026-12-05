// APP-EMU-1: PDF abre (ou cai no compartilhar) e o calendário de visita já vem com um dia.
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:trato/dispositivo/abrir_pdf.dart';
import 'package:trato/telas/fluxo/rotas.dart';
import 'package:trato/telas/pedidos/modelos.dart';
import 'package:trato/tema/tema.dart';

import 'apoio/exemplos/dados/repositorios_fake.dart';
import 'apoio/exemplos/demo.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();

  for (final (nome, plataforma, abriu, compartilha) in [
    ('Android com leitor', TargetPlatform.android, true, false),
    ('Android sem leitor', TargetPlatform.android, false, true),
    ('iPhone', TargetPlatform.iOS, true, true),
  ]) {
    test('PDF: $nome', () async {
      debugDefaultTargetPlatformOverride = plataforma;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final chamadas = <MethodCall>[];
      binding.defaultBinaryMessenger.setMockMethodCallHandler(canalArquivos,
          (c) async {
        chamadas.add(c);
        return abriu;
      });
      final compartilhados = <String>[];
      await abrirPdfSalvo('/x/recibo.pdf',
          compartilhar: (p) async => compartilhados.add(p));
      expect(chamadas.length, plataforma == TargetPlatform.android ? 1 : 0);
      expect(compartilhados, compartilha ? ['/x/recibo.pdf'] : isEmpty);
    });
  }

  _telas();
}

class _Pedidos extends RepositorioPedidosFake {
  _Pedidos(this.estado);
  final String estado;

  @override
  Future<PedidoEmExecucao> acompanhar(String pedidoId) async =>
      PedidoEmExecucao(
        numero: '#1',
        titulo: 'Limpeza',
        etapas: const [],
        fotos: const [],
        estadoApi: estado,
      );
}

void _telas() {
  for (final estado in ['concluido', 'em_andamento']) {
    testWidgets('pedido $estado: relato só onde o servidor aceita', (t) async {
      t.view.physicalSize = const Size(390, 3200);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      ligarDemoNosTestes();
      RotasTrato.repos = repositoriosDemo(pedidos: _Pedidos(estado));
      await t.pumpWidget(MaterialApp(
        theme: TemaTrato.claro,
        home: RotasTrato.pedidoDoClienteParaTeste('p1'),
      ));
      await t.pump();
      await t.pump(const Duration(seconds: 1));
      final concluido = estado == 'concluido';
      expect(find.text('Relatar problema'),
          concluido ? findsNothing : findsOneWidget);
      expect(find.text('Falar com o Trato sobre um problema'),
          concluido ? findsOneWidget : findsNothing);
      if (concluido) {
        expect(find.text('Ver garantia ou pedir retrabalho'), findsOneWidget);
        await t.tap(find.text('Falar com o Trato sobre um problema'));
        await t.pumpAndSettle();
        expect(find.text('Relatar um problema'), findsNothing);
      }
      await t.pumpWidget(const SizedBox());
    });
  }

  testWidgets('calendário da visita: OK direto segue para a hora', (t) async {
    ligarDemoNosTestes();
    late BuildContext ctx;
    await t.pumpWidget(MaterialApp(
      theme: TemaTrato.claro,
      home: Scaffold(body: Builder(builder: (c) {
        ctx = c;
        return const SizedBox();
      })),
    ));
    unawaited(RotasTrato.marcarVisitaParaTeste(ctx, 'p1'));
    await t.pumpAndSettle();
    await t.tap(find.text('OK'));
    await t.pumpAndSettle();
    expect(find.byType(TimePickerDialog), findsOneWidget);
  });
}
