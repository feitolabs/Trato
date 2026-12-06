// APP-RETIDO-TEXTO (SEG-LOTE-32): com repasse retido, a regra do prazo não aparece junto.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:trato/telas/carteira/carteira_tela.dart';
import 'package:trato/telas/carteira/detalhe_valores_tela.dart';
import 'package:trato/telas/carteira/modelos.dart';
import 'package:trato/tema/tema.dart';

import 'apoio/fontes.dart';

Future<void> _abrir(WidgetTester t, Widget tela) async {
  t.view.physicalSize = const Size(390, 1600);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  await t.pumpWidget(
      MaterialApp(theme: TemaTrato.claro, home: Scaffold(body: tela)));
  await t.pumpAndSettle();
}

const _confirmado =
    'Serviço confirmado. A data do repasse ainda não foi informada';

void main() {
  setUpAll(carregarFontesTrato);

  for (final retido in [0, 5000, 15000]) {
    testWidgets('carteira com $retido retido', (t) async {
      await _abrir(
        t,
        CarteiraTela(
          soExtrato: false,
          dados: DadosCarteira(
            resumo: resumoCarteiraDoSaldo(
              liberadoCentavos: 0,
              retidoCentavos: 0,
              aLiberarCentavos: 15000,
              aLiberarRetidoCentavos: retido,
              retidoPorGarantia: true,
            ),
          ),
        ),
      );
      expect(
          find.text(_confirmado), retido == 0 ? findsOneWidget : findsNothing);
      expect(find.textContaining('retido'),
          retido == 0 ? findsNothing : findsWidgets);
    });
  }

  for (final retido in [false, true]) {
    testWidgets('detalhe do pedido, retido=$retido', (t) async {
      await _abrir(
        t,
        DetalheValoresTela(
          carregar: () async => DetalheValoresPedido(
            pedidoNumero: '#1',
            pagoPeloClienteCentavos: 15000,
            voceRecebeCentavos: 15000,
            situacao: retido
                ? 'Repasse retido: em análise pela equipe.'
                : 'A liberar.',
            repasseRetido: retido,
            retidoCentavos: 0,
            aLiberarCentavos: 15000,
          ),
        ),
      );
      expect(find.text(_confirmado), retido ? findsNothing : findsOneWidget);
    });
  }
}
