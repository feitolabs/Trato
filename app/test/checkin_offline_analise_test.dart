// APP-CHECKIN-OFF: recusa do reenvio é mostrada antes de sair da fila; 503 fica na fila.
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:trato/dados/cliente_api.dart';
import 'package:trato/dados/erros.dart';
import 'package:trato/dados/fila_offline.dart';
import 'package:trato/dados/repositorios_api.dart';
import 'package:trato/dados/sessao.dart';
import 'package:trato/telas/profissional/aviso_recusa_reenvio.dart';
import 'package:trato/telas/profissional/servico_check_in.dart';
import 'package:trato/tema/tema.dart';

const _detalhe =
    'O check-in enviado depois não pôde ser aceito. Abrimos o chamado SAC-12.';

ClienteApi _api(int status, Map<String, Object?> corpo) => ClienteApi(
      urlBase: 'https://api.teste',
      sessao: SessaoTrato()..entrar('t'),
      cliente: MockClient((r) async => http.Response.bytes(
          utf8.encode(jsonEncode(corpo)), status,
          headers: const {'content-type': 'application/json'})),
    );

AcaoOffline _acao() => AcaoOffline(
      pedidoId: 'p1',
      tipo: TipoAcaoOffline.checkOut,
      codigo: '1234',
      foto: FotoCapturada(arquivoId: 'a1', tiradaEm: DateTime.utc(2026, 12, 5)),
    );

const _analise = <String, Object?>{
  'codigo': 'checkin_offline_em_analise',
  'protocolo': 'SAC-12',
  'detail': _detalhe,
};

void main() {
  tearDown(() => RecusaDeReenvio.mostrar = null);

  Future<FilaOffline> reenviar(int status, Map<String, Object?> corpo) async {
    final fila = FilaOfflineMemoria()..guardar(_acao());
    final repo = RepositorioProfissionalApi(_api(status, corpo), fila: fila);
    try {
      await (repo.servicoCheckIn('p1') as ReenvioOffline).reenviarPendentes();
    } on ErroTrato catch (e) {
      expect(e.tipo, TipoErro.servidor);
    }
    await Future<void>.delayed(Duration.zero);
    return fila;
  }

  for (final (nome, viu, ficam) in [('viu', true, 0), ('não viu', false, 1)]) {
    test('409 em análise, $nome: mostra detail e protocolo', () async {
      ErroTrato? mostrado;
      RecusaDeReenvio.mostrar = (e) async {
        mostrado = e;
        return viu;
      };
      final fila = await reenviar(409, _analise);
      expect(mostrado?.mensagem, _detalhe);
      expect(mostrado?.protocolo, 'SAC-12');
      expect(fila.pendentes, hasLength(ficam));
    });
  }

  test('409 sem tela para mostrar: fica na fila', () async {
    expect((await reenviar(409, _analise)).pendentes, hasLength(1));
  });

  test('503 indisponivel: fica na fila, sem aviso', () async {
    RecusaDeReenvio.mostrar = (_) async => fail('não é recusa');
    final fila = await reenviar(
        503, {'codigo': 'indisponivel', 'detail': 'Tente de novo.'});
    expect(fila.pendentes, hasLength(1));
  });

  test('envio imediato: só código errado vira "código incorreto"', () async {
    Future<ResultadoInicio> iniciar(String detalhe, int status) =>
        (RepositorioProfissionalApi(_api(status, {'detail': detalhe}))
                .servicoCheckIn('p1', remoto: true))
            .iniciarServico('0000');
    expect(await iniciar('O código de início não confere.', 422),
        ResultadoInicio.codigoIncorreto);
    await expectLater(
      iniciar('O check-in só vale no dia da visita.', 409),
      throwsA(isA<ErroTrato>().having((e) => e.mensagem, 'mensagem',
          'O check-in só vale no dia da visita.')),
    );
  });

  testWidgets('aviso mostra o texto e o protocolo; só "Entendi" confirma',
      (t) async {
    late BuildContext ctx;
    await t.pumpWidget(MaterialApp(
      theme: TemaTrato.claro,
      home: Builder(builder: (c) {
        ctx = c;
        return const Scaffold();
      }),
    ));
    final visto = mostrarRecusaDeReenvio(
      ctx,
      const ErroTrato(TipoErro.recusado, _detalhe,
          codigo: 'checkin_offline_em_analise', protocolo: 'SAC-12'),
    );
    await t.pumpAndSettle();
    expect(find.text(_detalhe), findsOneWidget);
    expect(find.text('Protocolo: SAC-12'), findsOneWidget);
    await t.tapAt(const Offset(5, 5));
    await t.pumpAndSettle();
    expect(find.byKey(const Key('recusa-reenvio')), findsOneWidget);
    await t.tap(find.text('Entendi'));
    await t.pumpAndSettle();
    expect(await visto, isTrue);
  });
}
