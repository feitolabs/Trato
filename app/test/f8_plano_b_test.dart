import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:trato/componentes/componentes.dart';
import 'package:trato/dados/modelos_api.dart';
import 'package:trato/telas/conclusao/conclusao_tela.dart';
import 'package:trato/telas/conclusao/modelos.dart';
import 'package:trato/telas/profissional/check_in_tela.dart';
import 'package:trato/telas/profissional/check_out_tela.dart';
import 'package:trato/tema/tema.dart';

import 'apoio/exemplos/telas/profissional/servico_check_in_fake.dart';
import 'apoio/exemplos/telas/profissional/servico_check_out_fake.dart';
import 'apoio/fontes.dart';

Future<void> _abrir(WidgetTester tester, Widget tela) async {
  await tester.pumpWidget(MaterialApp(theme: TemaTrato.claro, home: tela));
}

Future<void> _tocar(WidgetTester tester, Finder alvo) async {
  await tester.ensureVisible(alvo);
  await tester.pumpAndSettle();
  await tester.tap(alvo);
  await tester.pumpAndSettle();
}

void main() {
  group('F8 — Plano B Check-in, Check-out e Confirmação', () {
    testWidgets('CheckInTela 5.5: sem o Código de Início não inicia; orienta e abre a Ajuda',
        (tester) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = 1.3;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      for (final remoto in [false, true]) {
        final servico = ServicoCheckInFake();
        var iniciou = false;
        var ajuda = 0;
        await _abrir(
          tester,
          CheckInTela(
            key: ValueKey(remoto),
            servico: servico,
            tituloBarra: 'Pedido #AB12',
            remoto: remoto,
            aoIniciar: () => iniciou = true,
            aoAjuda: () => ajuda++,
          ),
        );
        final botao = remoto ? 'Iniciar atendimento' : 'Iniciar serviço';

        if (!remoto) {
          for (final acao in ['Tirar foto', 'Localizar']) {
            await tester.scrollUntilVisible(find.text(acao), 100,
                scrollable: find.byType(Scrollable).first);
            await _tocar(tester, find.text(acao));
          }
        }
        // Com foto e localização, mas sem código, o botão não faz nada.
        await tester.tap(find.widgetWithText(BotaoPrimario, botao));
        await tester.pumpAndSettle();
        expect(iniciou, isFalse);
        expect(servico.codigosEnviados, isEmpty);

        await tester.scrollUntilVisible(find.text('Abrir a Ajuda'), 100,
            scrollable: find.byType(Scrollable).first);
        expect(find.text(orientacaoSemCodigoDeInicio), findsOneWidget);
        expect(find.text('Cliente sem bateria ou sinal?'), findsNothing);
        expect(find.text('Iniciar sem código'), findsNothing);
        expect(find.text('Justificativa'), findsNothing);
        await _tocar(tester, find.text('Abrir a Ajuda'));
        expect(ajuda, 1);
        expect(tester.takeException(), isNull);
      }
    });

    for (final (tamanho, fonte) in [
      (const Size(320, 568), 1.3),
      (const Size(320, 640), 1.0),
      (const Size(390, 844), 1.0),
    ]) {
      testWidgets(
          'check-in ${tamanho.width.toInt()}x${tamanho.height.toInt()} fonte $fonte: '
          'o rodapé fixo não cobre o fim das mensagens rápidas', (tester) async {
        await carregarFontesTrato();
        tester.view.physicalSize = tamanho;
        tester.view.devicePixelRatio = 1;
        tester.platformDispatcher.textScaleFactorTestValue = fonte;
        addTearDown(tester.view.reset);
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        final servico = ServicoCheckInFake();
        await _abrir(
          tester,
          CheckInTela(servico: servico, tituloBarra: 'Pedido', aoAjuda: () {}),
        );

        const ultima = 'Preciso de 15 minutos';
        final chip = find.text(ultima);
        // Rola com o dedo até o fim da tela, como a pessoa faria.
        final rolagem = find.byType(SingleChildScrollView).first;
        await tester.drag(rolagem, const Offset(0, -2000));
        await tester.pumpAndSettle();
        // No fim da rolagem vem "Cliente não está no local", abaixo das mensagens. Se as
        // mensagens saíram por cima, volta até a última ficar inteira.
        await tester.ensureVisible(chip);
        await tester.pumpAndSettle();

        final area = tester.getRect(rolagem);
        final alvo = tester.getRect(find.ancestor(of: chip, matching: find.byType(InkWell)).first);
        final rodape = tester.getRect(find.byType(BotaoPrimario));
        expect(area.bottom, lessThanOrEqualTo(rodape.top));
        expect(alvo.top, greaterThanOrEqualTo(area.top));
        expect(alvo.bottom, lessThanOrEqualTo(area.bottom));
        // Toque na borda de baixo do chip chega nele (nada por cima).
        await tester.tapAt(Offset(alvo.center.dx, alvo.bottom - 3));
        await tester.pumpAndSettle();
        expect(servico.mensagens, [ultima]);
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('CheckOutTela sem código exige foto final, GPS, justificativa e avisa liberação',
        (tester) async {
      final servico = ServicoCheckOutFake();
      var concluiu = false;
      await _abrir(
        tester,
        CheckOutTela(
          servico: servico,
          tituloBarra: 'Pedido #AB12',
          aoConcluir: () => concluiu = true,
        ),
      );

      await _tocar(tester, find.text('Cliente sem bateria ou sinal?'));
      expect(
        find.text('O pagamento só será liberado após o cliente confirmar no app.'),
        findsOneWidget,
      );

      await _tocar(tester, find.text('Tirar foto'));
      await _tocar(tester, find.text('Localizar'));
      await tester.enterText(
        find.widgetWithText(TextField, 'Justificativa'),
        'Cliente sem sinal na saída',
      );
      await tester.pump();

      await _tocar(tester, find.text('Concluir serviço'));
      expect(concluiu, isTrue);
      expect(servico.localizou, isTrue);
      expect(servico.justificativasSemCodigo, ['Cliente sem sinal na saída']);
      expect(servico.codigosEnviados, isEmpty);
    });

    testWidgets('ConclusaoTela com checkOutSemCodigo destaca botão de liberar pagamento',
        (tester) async {
      var confirmou = false;
      var relatou = false;
      const resumo = ResumoConclusao(
        numeroPedido: '#AB12',
        nomeProfissional: 'Carlos M.',
        legendaFotoAntes: 'Antes',
        legendaFotoDepois: 'Depois',
        orcamentoCentavos: 25000,
        aditivoCentavos: 0,
        codigo: '',
        avisoLiberacao: 'Liberação automática após prazo.',
        fotosCarregadas: true,
        checkOutSemCodigo: true,
      );

      await _abrir(
        tester,
        ConclusaoTela(
          resumo: resumo,
          aoConfirmar: () => confirmou = true,
          aoRelatarProblema: () => relatou = true,
        ),
      );

      expect(
        find.text('Confirmar conclusão e liberar pagamento'),
        findsOneWidget,
      );
      expect(find.text('Relatar problema'), findsOneWidget);
      expect(find.textContaining('Encerramento sem código'), findsOneWidget);
      expect(find.text('Código de conclusão (libera o pagamento)'), findsNothing);

      await tester.tap(find.text('Confirmar conclusão e liberar pagamento'));
      await tester.pump();
      expect(confirmou, isTrue);
      expect(relatou, isFalse);
    });

    test('PedidoApi.deJson lê check_out_sem_codigo com padrão seguro false', () {
      final base = <String, dynamic>{
        'id': 'ped-1',
        'estado': 'em_confirmacao',
        'estado_nome': 'Em confirmação',
        'cliente_id': 'cli-1',
        'profissional_id': 'pro-1',
        'aberto_em': '2026-11-20T12:00:00Z',
        'concluido_em': null,
        'acoes_permitidas': ['confirmar_conclusao'],
        'codigo_inicio': '1234',
        'codigo_conclusao': '5678',
      };

      expect(PedidoApi.deJson(base).checkOutSemCodigo, isFalse);
      expect(
        PedidoApi.deJson({...base, 'check_out_sem_codigo': true}).checkOutSemCodigo,
        isTrue,
      );
    });
  });
}
