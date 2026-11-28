import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:trato_admin/dados/modelos.dart';

import 'ajuda.dart';
import 'apoio/api_fake.dart';

/// Termos 5.10 e 7.4: com o profissional atrasado, o servidor recusa (409) toda saída que retém.
/// O painel mostra o texto do servidor e deixa seguir sem retenção.
const _base = 'O profissional registrou a chegada depois da tolerância de atraso contada do início do horário '
    'agendado: não há retenção contra o cliente (Termos 5.10 e 7.4). ';
const recusaDecisao = '${_base}Decida sem retenção: o valor pago volta por inteiro.';
const recusaConfirmacao =
    '${_base}Confirme retirando a retenção (retirar_retencao): o valor pago volta por inteiro.';
const recusaContestacao =
    '${_base}Responda a contestação como revertida e confirme: o valor pago volta por inteiro.';

const _id = 'aus-atraso';

CasoAusencia _proposta({int retido = 4500, String? contestacao}) => CasoAusencia(
      pedidoId: _id,
      status: CasoAusencia.recusada,
      chegadaEm: DateTime(2026, 11, 27, 10),
      justificativaAte: DateTime(2026, 11, 28, 10),
      retencaoCentavos: retido,
      retencaoJustificativa: 'Deslocamento já realizado (exemplo).',
      retencaoComprovantes: const ['comprovante-exemplo'],
      cancelamentoStatus: CasoAusencia.propostaRetencao,
      contestacao: contestacao == null
          ? null
          : ContestacaoAusencia(
              status: contestacao,
              texto: 'O profissional chegou atrasado (exemplo).',
              abertaEm: DateTime(2026, 11, 27, 18),
              responderAte: DateTime(2099, 1, 1),
            ),
    );

/// Faz como o servidor: só o que retém é recusado.
class _ApiAtraso extends ApiFake {
  final revisoes = <(String, int?)>[];
  final confirmacoes = <bool>[];

  @override
  Future<CasoAusencia> decidirContestacaoAusencia(String pedidoId,
      {required String resultado, required String resposta, int? retencaoCentavos}) async {
    revisoes.add((resultado, retencaoCentavos));
    if (resultado != 'revertida') throw const ErroApi(recusaContestacao, status: 409);
    final novo = _proposta(retido: 0, contestacao: 'revertida');
    ausencias = [novo];
    return novo;
  }

  @override
  Future<CasoAusencia> confirmarAusencia(String pedidoId,
      {required bool retirarRetencao, required String motivo}) async {
    confirmacoes.add(retirarRetencao);
    final retido = ausencias.single.retencaoCentavos ?? 0;
    if (!retirarRetencao && retido > 0) throw const ErroApi(recusaConfirmacao, status: 409);
    return super.confirmarAusencia(pedidoId, retirarRetencao: retirarRetencao, motivo: motivo);
  }
}

Finder _contem(String texto) => find.textContaining(texto, findRichText: true);
Finder _noModal(String texto) => find.descendant(of: find.byType(Dialog), matching: find.text(texto));

Future<void> _tocar(WidgetTester tester, Finder alvo) async {
  await rolarListaAte(tester, alvo);
  await tester.tap(alvo);
  await tester.pumpAndSettle();
}

Future<void> _preencher(WidgetTester tester, String rotulo, String texto) async {
  final campo = find.widgetWithText(TextField, rotulo);
  await rolarListaAte(tester, campo);
  await tester.enterText(campo, texto);
  await tester.pumpAndSettle();
}

/// O aviso flutuante cobre o rodapé por 8 segundos; a recusa continua fixa junto dos botões.
Future<void> _esperarAvisoSair(WidgetTester tester) async {
  await tester.pump(const Duration(seconds: 9));
  await tester.pumpAndSettle();
  expect(find.byType(SnackBar), findsNothing);
}

Future<void> _abrir(WidgetTester tester, ApiFake api) =>
    abrirPainel(tester, papel: 'mediador', api: api, secao: 'ausencias', largura: 1400);

Future<void> _responder(WidgetTester tester, String opcao) async {
  await _tocar(tester, find.text(opcao));
  await _tocar(tester, find.text('Revisar resposta'));
  await tester.tap(_noModal('Enviar resposta'));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('confirmar com retenção: mostra o detail e sai por "Cancelar sem retenção"', (tester) async {
    final api = _ApiAtraso()..ausencias = [_proposta()];
    await _abrir(tester, api);
    await _tocar(tester, find.text('Confirmar com retenção'));
    await confirmarMotivo(tester, 'Confirmar com retenção');
    await _esperarAvisoSair(tester);
    expect(_contem(recusaConfirmacao), findsWidgets);
    expect(_contem('Para seguir sem retenção'), findsOneWidget);
    await _tocar(tester, find.text('Cancelar sem retenção'));
    await confirmarMotivo(tester, 'Cancelar sem retenção', motivo: 'Profissional chegou atrasado');
    expect(api.confirmacoes, [false, true]);
    expect(api.ultimaRetirada, isTrue);
    expect(tester.takeException(), isNull);
  });

  for (final (opcao, resultado) in [('Manter retenção', 'mantida'), ('Reduzir retenção', 'alterada')]) {
    testWidgets('contestação $resultado: mostra o detail; reverter e confirmar funciona', (tester) async {
      final api = _ApiAtraso()..ausencias = [_proposta(contestacao: ContestacaoAusencia.aberta)];
      await _abrir(tester, api);
      const resposta = 'Chegada registrada fora da tolerância.';
      await _preencher(tester, 'Resposta fundamentada (o cliente recebe)', resposta);
      await _tocar(tester, find.text(opcao));
      if (resultado == 'alterada') await _preencher(tester, 'Nova retenção', '20,00');
      await _responder(tester, opcao);
      expect(api.revisoes, [(resultado, resultado == 'alterada' ? 2000 : null)]);
      await _esperarAvisoSair(tester);
      await rolarListaAte(tester, _contem(recusaContestacao).first);
      expect(_contem(recusaContestacao), findsWidgets);

      // A resposta digitada continua lá; basta trocar a opção.
      final campo = find.widgetWithText(TextField, 'Resposta fundamentada (o cliente recebe)');
      await rolarListaAte(tester, campo);
      expect(tester.widget<TextField>(campo).controller!.text, resposta);
      await _responder(tester, 'Reverter retenção');
      expect(api.revisoes.last, ('revertida', null));
      await _esperarAvisoSair(tester);

      // Revertida: não sobra valor retido, só o cancelamento sem retenção.
      await rolarListaAte(tester, find.text('Cancelar sem retenção'));
      expect(_contem('Não há mais valor retido'), findsOneWidget);
      expect(find.text('Confirmar com retenção'), findsNothing);
      expect(_contem(recusaContestacao), findsNothing);
      await _tocar(tester, find.text('Cancelar sem retenção'));
      await confirmarMotivo(tester, 'Cancelar sem retenção', motivo: 'Contestação revertida pelo atraso');
      expect(api.confirmacoes, [true]);
      expect(api.ultimaRetirada, isTrue);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('decidir com retenção: mostra o detail e oferece "Decidir sem retenção"', (tester) async {
    final api = ApiFake();
    await _abrir(tester, api);
    await tester.tap(find.text('PED-AUSANALI').first);
    await tester.pumpAndSettle();
    await _tocar(tester, find.text('Recusar'));
    await _preencher(tester, 'Motivo', 'Justificativa sem comprovação');
    await _preencher(tester, 'Retenção por custos comprovados (opcional)', '45,00');
    await _preencher(tester, 'Justificativa da retenção (o cliente vê)', 'Deslocamento já realizado');
    await _tocar(tester, find.text('Escolher comprovantes'));
    await tester.enterText(find.descendant(of: find.byType(Dialog), matching: find.byType(TextField)),
        'Conferir os custos informados');
    await tester.pump();
    for (final alvo in [_noModal('Listar arquivos do pedido'), find.byType(Checkbox), _noModal('Usar escolhidos')]) {
      await tester.ensureVisible(alvo);
      await tester.pump();
      await tester.tap(alvo);
      await tester.pumpAndSettle();
    }
    api.falhaAusencia = const ErroApi(recusaDecisao, status: 409);
    await _tocar(tester, find.text('Revisar decisão'));
    await tester.tap(_noModal('Mostrar retenção ao cliente'));
    await tester.pumpAndSettle();
    await _esperarAvisoSair(tester);
    await rolarListaAte(tester, find.text('Decidir sem retenção'));
    expect(_contem(recusaDecisao), findsWidgets);
    api.falhaAusencia = null;
    await _tocar(tester, find.text('Decidir sem retenção'));
    await tester.tap(_noModal('Cancelar e reembolsar'));
    await tester.pumpAndSettle();
    expect(api.ultimaDecisaoAusencia!['retencao'], 0);
    expect(tester.takeException(), isNull);
  });
}
