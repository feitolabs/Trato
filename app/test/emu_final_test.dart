// APP-FINAL: modo profissional persiste e o seletor de hora aceita 13 a 23.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:trato/auth/servico_auth.dart';
import 'package:trato/dados/modo_salvo.dart';
import 'package:trato/telas/cliente/casca_cliente_tela.dart';
import 'package:trato/telas/comuns/hora_24h.dart';
import 'package:trato/telas/fluxo/rotas.dart';
import 'package:trato/telas/profissional_inicio/casca_profissional_tela.dart';
import 'package:trato/tema/tema.dart';

import 'apoio/exemplos/demo.dart';
import 'apoio/fontes.dart';

const _quem = SessaoAuth(id: 'u1', email: 'a@b.c');

Future<void> _entrar(WidgetTester t) async {
  t.view.physicalSize = const Size(390, 844);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  late BuildContext ctx;
  await t.pumpWidget(const SizedBox());
  await t.pumpWidget(MaterialApp(
    theme: TemaTrato.claro,
    home: Builder(builder: (c) {
      ctx = c;
      return const Scaffold();
    }),
  ));
  RotasTrato.irParaInicio(ctx, _quem);
  await t.pumpAndSettle();
}

void main() {
  setUpAll(carregarFontesTrato);

  testWidgets('modo profissional salvo reabre no profissional; outra conta não',
      (t) async {
    for (final (guardado, pro) in [('u1', true), ('outra', false)]) {
      SharedPreferences.setMockInitialValues(
          {'modo_profissional_de': guardado});
      ligarDemoNosTestes();
      await ModoSalvo.carregar();
      await _entrar(t);
      expect(find.byType(CascaProfissionalTela),
          pro ? findsOneWidget : findsNothing);
      expect(
          find.byType(CascaClienteTela), pro ? findsNothing : findsOneWidget);
      await t.pumpWidget(const SizedBox());
    }
    // Ir para o modo cliente esquece o profissional.
    expect(ModoSalvo.profissionalDe('outra'), isFalse);
  });

  testWidgets('hora digitada 18:00 vale com o aparelho em 12h', (t) async {
    TimeOfDay? hora;
    await t.pumpWidget(MaterialApp(
      home: MediaQuery(
        data: const MediaQueryData(alwaysUse24HourFormat: false),
        child: Builder(
          builder: (c) => TextButton(
            onPressed: () async => hora = await showTimePicker(
              context: c,
              initialTime: const TimeOfDay(hour: 9, minute: 0),
              initialEntryMode: TimePickerEntryMode.input,
              builder: seletor24h,
            ),
            child: const Text('abrir'),
          ),
        ),
      ),
    ));
    await t.tap(find.text('abrir'));
    await t.pumpAndSettle();
    await t.enterText(find.byType(TextField).first, '18');
    await t.tap(find.text('OK'));
    await t.pumpAndSettle();
    expect(hora, const TimeOfDay(hour: 18, minute: 0));
  });
}
