import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:trato_admin/componentes/base.dart';
import 'package:trato_admin/dados/modelos.dart';
import 'package:trato_admin/telas/ausencias_tela.dart';

import 'ajuda.dart';
import 'apoio/api_fake.dart';

/// A resposta de uma ação em ausências não pode ficar por cima dos botões do rodapé.
const _recusaLonga = 'O profissional registrou a chegada depois da tolerância de atraso contada do início do '
    'horário agendado: não há retenção contra o cliente (Termos 5.10 e 7.4). Confirme retirando a retenção '
    '(retirar_retencao): o valor pago volta por inteiro.';

Finder _contem(String texto) => find.textContaining(texto, findRichText: true);

Future<void> _tocar(WidgetTester tester, Finder alvo) async {
  await rolarListaAte(tester, alvo);
  await tester.tap(alvo);
  await tester.pumpAndSettle();
}

Future<void> _abrirProposta(WidgetTester tester, ApiFake api, {required double largura, required double altura}) async {
  await abrirPainel(tester, papel: 'mediador', api: api, largura: largura, altura: altura);
  if (largura < 600) {
    await tester.tap(find.byKey(const ValueKey('menu-mais')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Cliente ausente').last);
    await tester.pumpAndSettle();
  } else {
    await irPara(tester, 'ausencias');
  }
  await tester.tap(find.text('PED-AUSPROPO').first);
  await tester.pumpAndSettle();
}

void main() {
  // Um toque que não acerta o botão (algo por cima dele) derruba o teste.
  setUp(() => WidgetController.hitTestWarningShouldBeFatal = true);
  tearDown(() => WidgetController.hitTestWarningShouldBeFatal = false);

  for (final (largura, altura) in [(1400.0, 1000.0), (360.0, 740.0)]) {
    testWidgets('recusa longa em ${largura.toInt()} px: mensagem visível e botões tocáveis na hora', (tester) async {
      final api = ApiFake();
      await _abrirProposta(tester, api, largura: largura, altura: altura);
      api.falhaAusencia = const ErroApi(_recusaLonga, status: 409);
      await _tocar(tester, find.text('Confirmar com retenção'));
      await confirmarMotivo(tester, 'Confirmar com retenção');

      // Sem esperar o tempo de nenhum aviso: a mensagem está na tela e nada flutua.
      await rolarListaAte(tester, find.text(kConfiraAntesDeRepetir));
      expect(_contem(_recusaLonga), findsOneWidget);
      expect(find.byType(SnackBar), findsNothing);

      for (final botao in ['Cancelar sem retenção', 'Confirmar com retenção']) {
        final alvo = find.widgetWithText(ButtonStyleButton, botao);
        await rolarListaAte(tester, find.text(botao));
        expect(find.text(botao).hitTestable(), findsOneWidget, reason: botao);
        if (alvo.evaluate().isNotEmpty) expect(alvo.hitTestable(), findsOneWidget, reason: botao);
      }
      api.falhaAusencia = null;
      await _tocar(tester, find.text('Cancelar sem retenção'));
      expect(find.byType(CorpoModal), findsOneWidget, reason: 'o toque abriu a confirmação');
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('quando o caso sai da fila, o aviso flutuante aparece e pode ser fechado', (tester) async {
    final api = ApiFake();
    await _abrirProposta(tester, api, largura: 1400, altura: 1000);
    await _tocar(tester, find.text('Cancelar sem retenção'));
    await confirmarMotivo(tester, 'Cancelar sem retenção', motivo: 'Cliente comprovou o imprevisto');
    expect(api.ultimaRetirada, isTrue);
    expect(find.byType(SnackBar), findsOneWidget);
    expect(find.descendant(of: find.byType(SnackBar), matching: _contem('Decisão registrada.')), findsOneWidget);
    await tester.tap(find.descendant(of: find.byType(SnackBar), matching: find.byIcon(Icons.close)));
    await tester.pumpAndSettle();
    expect(find.byType(SnackBar), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
