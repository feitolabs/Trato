// APP-SINO-E-SALVAR: o selo do sino não pode ser cortado com fonte 1,3x (2 e 3 dígitos),
// de 360 a 412 dp, nos dois inícios. Golden: flutter test --update-goldens test/sino_selo_test.dart
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:trato/componentes/componentes.dart';
import 'package:trato/telas/cliente/inicio_tela.dart';
import 'package:trato/telas/cliente/modelos.dart';
import 'package:trato/telas/profissional_inicio/inicio_profissional_tela.dart';
import 'package:trato/telas/profissional_inicio/modelos.dart' as inicio;
import 'package:trato/tema/tema.dart';

import 'apoio/fontes.dart';

Widget _cliente(int n) => InicioTela(
      aoBuscar: () {},
      aoAbrirNotificacoes: () {},
      dados: DadosInicio(nome: 'Maria', categorias: const [], notificacoesNaoLidas: n),
    );

Widget _profissional(int n) => InicioProfissionalTela(
      aoAbrirNotificacoes: () {},
      dados: inicio.InicioProfissional(
        nome: 'João',
        disponivelAgora: false,
        carteira: const inicio.ResumoCarteira(retidoCentavos: 0, paraSacarCentavos: 0),
        pedidos: const [],
        notificacoesNaoLidas: n,
      ),
    );

Future<void> _abrir(WidgetTester tester, Widget tela, double largura, {double escala = 1.3}) async {
  tester.view.physicalSize = Size(largura, 360);
  tester.view.devicePixelRatio = 1;
  tester.platformDispatcher.textScaleFactorTestValue = escala;
  addTearDown(tester.view.reset);
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  await tester.pumpWidget(
    MaterialApp(
      theme: TemaTrato.claro,
      debugShowCheckedModeBanner: false,
      home: tela,
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  setUpAll(carregarFontesTrato);

  final inicios = <String, Widget Function(int)>{
    'cliente': _cliente,
    'profissional': _profissional,
  };
  const contagens = {19: '19', 123: '99+', 7: '7'};

  for (final MapEntry(key: nome, value: construir) in inicios.entries) {
    for (final largura in [360.0, 392.0, 412.0]) {
      for (final MapEntry(key: n, value: rotulo) in contagens.entries) {
        testWidgets('$nome: selo "$rotulo" inteiro a ${largura.toInt()} dp com fonte 1,3x', (
          tester,
        ) async {
          await _abrir(tester, construir(n), largura);
          expect(tester.takeException(), isNull);

          final texto = find.text(rotulo);
          expect(texto, findsOneWidget);
          final sino = tester.getRect(find.byType(SinoNotificacoes));
          final rt = tester.getRect(texto);
          // O selo inteiro fica dentro da caixa do sino (nada passa dos limites do widget).
          expect(rt.left, greaterThanOrEqualTo(sino.left));
          expect(rt.right, lessThanOrEqualTo(sino.right));
          expect(rt.top, greaterThanOrEqualTo(sino.top));
          expect(rt.bottom, lessThanOrEqualTo(sino.bottom));
          // E o sino inteiro fica dentro da área visível da tela e da rolagem.
          final tela = tester.getRect(find.byType(MaterialApp));
          expect(sino.right, lessThanOrEqualTo(tela.right));
          expect(sino.top, greaterThanOrEqualTo(tela.top));
          final area = tester.getRect(find.byType(Scrollable).first);
          expect(sino.top, greaterThanOrEqualTo(area.top));
          // O texto do selo cabe em uma linha só (sem quebrar nem encolher o número).
          expect(rt.height, lessThan(30));
        });
      }
    }
  }

  testWidgets('sem notificações não aparece selo e o botão continua tocável', (tester) async {
    var toques = 0;
    await _abrir(
      tester,
      Scaffold(
        body: Align(
          alignment: Alignment.topRight,
          child: SinoNotificacoes(aoTocar: () => toques++),
        ),
      ),
      360,
    );
    expect(find.text('0'), findsNothing);
    await tester.tap(find.byIcon(Icons.notifications_none));
    expect(toques, 1);
  });

  for (final MapEntry(key: nome, value: construir) in inicios.entries) {
    testWidgets('golden do selo "19" com fonte 1,3x — $nome', (tester) async {
      await _abrir(tester, construir(19), 360);
      await expectLater(
        find.byType(MaterialApp),
        matchesGoldenFile('golden/sino_selo_${nome}_fonte_grande.png'),
      );
    });
  }
}
