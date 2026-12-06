// APP-GARANTIA-RELATO (Termos 8.3 e 8.4).
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:trato/dados/cliente_api.dart';
import 'package:trato/dados/sessao.dart';
import 'package:trato/telas/fluxo/deep_link_modelo.dart';
import 'package:trato/telas/fluxo/rotas.dart';
import 'package:trato/telas/notificacoes/modelos.dart';
import 'package:trato/telas/notificacoes/servico_repositorio.dart';
import 'package:trato/telas/pedidos/garantia_relato.dart';
import 'package:trato/telas/pedidos/modelos.dart';
import 'package:trato/tema/tema.dart';

import 'apoio/exemplos/dados/repositorios_fake.dart';
import 'apoio/exemplos/demo.dart';
import 'apoio/fontes.dart';

class _Servidor {
  _Servidor(this.situacao, {this.erroDoEnvio});
  Map<String, Object?> situacao;
  (int, String)? erroDoEnvio;
  final corpos = <Map<String, dynamic>>[];
  Map<String, Object?>? respostaDoEnvio;
  List<Map<String, Object?>> lista = [];
  String rota = '/v1/pedidos/p1/garantia/relato';

  late final servico = ServicoGarantiaRelatoApi(ClienteApi(
    urlBase: 'https://api.teste',
    sessao: SessaoTrato()..entrar('t'),
    cliente: MockClient((r) async {
      if (r.method == 'GET' && r.url.path.endsWith('/relato/contestacao')) {
        return http.Response.bytes(utf8.encode(jsonEncode(lista)), 200,
            headers: const {'content-type': 'application/json'});
      }
      if (r.method == 'POST' || !r.url.path.endsWith('/relato')) {
        expect(r.url.path, rota);
      }
      var status = 200;
      Object corpo = situacao;
      if (r.method == 'POST') {
        corpos.add(jsonDecode(r.body) as Map<String, dynamic>);
        if (erroDoEnvio != null) {
          status = erroDoEnvio!.$1;
          corpo = {'detail': erroDoEnvio!.$2};
        } else {
          status = 201;
          corpo = respostaDoEnvio ??
              (situacao = {
                'pode_abrir': false,
                'protocolo': 'SAC-77',
                'status': 'aberto',
                'responder_ate': '2026-12-14T15:00:00Z',
              });
        }
      }
      return http.Response.bytes(utf8.encode(jsonEncode(corpo)), status,
          headers: const {'content-type': 'application/json'});
    }),
  ));
}

class _Pedidos extends RepositorioPedidosFake {
  @override
  Future<PedidoEmExecucao> acompanhar(String pedidoId) async =>
      const PedidoEmExecucao(
        numero: '#1',
        titulo: 'Serviço finalizado',
        etapas: [],
        fotos: [],
        estadoApi: 'concluido',
      );
}

final _relatar = find.byKey(const ValueKey('relatar-na-garantia'));
final _oculto = find.byKey(const ValueKey('relatar-vicio-oculto'));

Future<void> _abrir(WidgetTester t, _Servidor s) async {
  t.view.physicalSize = const Size(390, 3200);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  ligarDemoNosTestes();
  RotasTrato.repos =
      repositoriosDemo(pedidos: _Pedidos(), garantiaRelato: s.servico);
  await t.pumpWidget(
    MaterialApp(
        theme: TemaTrato.claro,
        home: RotasTrato.pedidoDoClienteParaTeste('p1')),
  );
  await t.pumpAndSettle();
}

Future<void> _preencher(WidgetTester t) async {
  await t.enterText(
      find.byType(TextField).first, 'A pintura descascou na sala.');
  await t.tap(find.byKey(const ValueKey('garantia-resultado')));
  await t.pumpAndSettle();
  await t.tap(find.text('Reembolso parcial').last);
  await t.pumpAndSettle();
  await t.tap(find.byKey(const ValueKey('enviar-relato-garantia')));
  await t.pumpAndSettle();
}

const _caso = <String, Object?>{
  'protocolo': 'SAC-77',
  'relato': 'O cliente espera: correção. A pintura descascou.',
  'pode_manifestar': true,
  'decisao': null,
  'contestar_ate': null,
};

Future<void> _abrirPro(WidgetTester t, _Servidor s) async {
  t.view.physicalSize = const Size(390, 3200);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  ligarDemoNosTestes();
  RotasTrato.repos =
      repositoriosDemo(pedidos: _Pedidos(), garantiaRelato: s.servico);
  await t.pumpWidget(
    MaterialApp(
        theme: TemaTrato.claro,
        home: RotasTrato.pedidoDoProfissionalParaTeste('p1')),
  );
  await t.pumpAndSettle();
}

void _profissional() {
  final enviar = find.byKey(const ValueKey('enviar-manifestacao'));

  testWidgets('profissional: vê o relato e responde; erro mantém o texto',
      (t) async {
    final s =
        _Servidor({..._caso}, erroDoEnvio: (409, 'Este caso já foi decidido.'))
          ..rota = '/v1/pedidos/p1/garantia/relato/manifestacao';
    await _abrirPro(t, s);
    expect(find.text('Protocolo: SAC-77'), findsOneWidget);
    expect(find.textContaining('A pintura descascou'), findsOneWidget);
    const versao = 'Fiz duas demãos como combinado.';
    await t.enterText(find.byType(TextField).first, versao);
    await t.tap(enviar);
    await t.pumpAndSettle();
    expect(s.corpos.single, {'texto': versao});
    expect(find.text('Este caso já foi decidido.'), findsOneWidget);
    expect(find.text(versao), findsOneWidget);
  });

  testWidgets('profissional: decidido mostra a data para contestar, sem campo',
      (t) async {
    final s = _Servidor({
      ..._caso,
      'pode_manifestar': false,
      'decisao': 'Retrabalho pelo profissional.',
      'contestar_ate': '2099-12-14T15:00:00Z',
    })
      ..rota = '/v1/pedidos/p1/garantia/relato/manifestacao';
    await _abrirPro(t, s);
    expect(find.text('Retrabalho pelo profissional.'), findsOneWidget);
    expect(find.text('Você pode contestar até 14/12.'), findsOneWidget);
    expect(find.byKey(const ValueKey('contestar-decisao')), findsOneWidget);
    expect(enviar, findsNothing);
  });

  test('o aviso de garantia leva o profissional ao pedido', () {
    const evento = 'pedido.garantia_relato';
    final push = resultadoDoPush({
      'tela': 'pedido',
      'pedido_id': 'abc123',
      'evento': evento,
      'papel': 'profissional'
    });
    expect((push.destino, push.id, push.papel),
        (DestinoApp.pedido, 'abc123', 'profissional'));
    expect(tipoDaNotificacao(evento), TipoNotificacao.pedido);
  });
}

void _contestacao() {
  final botao = find.byKey(const ValueKey('contestar-decisao'));
  const texto = 'A análise não olhou as fotos de antes.';

  Future<void> enviar(WidgetTester t) async {
    await t.tap(botao);
    await t.pumpAndSettle();
    await t.enterText(find.byType(TextField).first, texto);
    await t.tap(find.byKey(const ValueKey('enviar-contestacao')));
    await t.pumpAndSettle();
  }

  const encerrado = <String, Object?>{
    'pode_abrir': false,
    'protocolo': 'SAC-77',
    'status': 'encerrado',
    'decisao': 'improcedente',
    'contestar_ate': '2099-01-10T15:00:00Z',
  };

  testWidgets('cliente: contesta e vê protocolo e prazo', (t) async {
    final s = _Servidor({...encerrado});
    await _abrir(t, s);
    s
      ..rota = '/v1/pedidos/p1/garantia/relato/contestacao'
      ..respostaDoEnvio = {
        'protocolo': 'SAC-90',
        'status': 'aberto',
        'responder_ate': '2026-12-21T15:00:00Z',
      };
    // O que o servidor passa a devolver depois do envio.
    s.situacao = {
      ...encerrado,
      'contestacoes': [
        {
          'protocolo': 'SAC-90',
          'de': 'cliente',
          'texto': texto,
          'status': 'aberto',
          'responder_ate': '2026-12-21T15:00:00Z',
          'minha': true,
          'pode_manifestar': false,
        }
      ],
    };
    await enviar(t);
    expect(s.corpos.single, {'texto': texto});
    expect(find.text('Protocolo: SAC-90'), findsOneWidget);
    expect(find.textContaining('Prazo de resposta: 21/12'), findsOneWidget);
    expect(botao, findsNothing);
  });

  testWidgets('antes de enviar, avisa que a outra parte vai ler', (t) async {
    await _abrir(t, _Servidor({...encerrado}));
    await t.tap(botao);
    await t.pumpAndSettle();
    expect(find.text(avisoTextoDaContestacao), findsOneWidget);
  });

  for (final vazio in [
    <String, Object?>{'texto': ''},
    <String, Object?>{'texto': null},
    <String, Object?>{}
  ]) {
    testWidgets(
        'contestação da outra parte sem texto ($vazio) aparece sem erro',
        (t) async {
      await _abrir(
        t,
        _Servidor({
          ...encerrado,
          'contestacoes': [
            {
              'protocolo': 'SAC-91',
              'de': 'profissional',
              'status': 'aberto',
              ...vazio
            }
          ],
        }),
      );
      expect(find.text('Contestação do profissional'), findsOneWidget);
      expect(find.text('Protocolo: SAC-91'), findsOneWidget);
      expect(find.text('null'), findsNothing);
      expect(t.takeException(), isNull);
    });
  }

  testWidgets('cliente: 409 mostra o detail e mantém o texto', (t) async {
    final s = _Servidor({...encerrado},
        erroDoEnvio: (409, 'O prazo para contestar terminou.'));
    await _abrir(t, s);
    s.rota = '/v1/pedidos/p1/garantia/relato/contestacao';
    await enviar(t);
    expect(find.text('O prazo para contestar terminou.'), findsOneWidget);
    expect(find.text(texto), findsOneWidget);
  });

  Map<String, Object?> item({bool minha = false, String? resultado}) => {
        'protocolo': 'SAC-90',
        'de': 'cliente',
        'texto': 'Texto da contestação.',
        'status': resultado == null ? 'aberto' : 'encerrado',
        'resultado': resultado,
        'responder_ate': '2099-01-20T15:00:00Z',
        'minha': minha,
        'pode_manifestar': !minha && resultado == null,
      };

  testWidgets('cliente que já contestou: sem botão, com o resultado',
      (t) async {
    await _abrir(
      t,
      _Servidor({
        ...encerrado,
        'contestacoes': [item(minha: true, resultado: 'mantida')],
      }),
    );
    expect(botao, findsNothing);
    expect(find.text('Resultado: decisão mantida.'), findsOneWidget);
    expect(find.text('Responder à contestação'), findsNothing);
  });

  for (final erro in <(int, String)?>[
    null,
    (409, 'Não há contestação aberta da outra parte.')
  ]) {
    testWidgets(
        'profissional responde à contestação do cliente (${erro?.$1 ?? 201})',
        (t) async {
      final s = _Servidor(
        {..._caso, 'pode_manifestar': false, 'decisao': 'procedente'},
        erroDoEnvio: erro,
      )
        ..rota = '/v1/pedidos/p1/garantia/relato/manifestacao'
        ..lista = [item()];
      await _abrirPro(t, s);
      s.rota = '/v1/pedidos/p1/garantia/relato/contestacao/manifestacao';
      s.respostaDoEnvio = {
        ..._caso,
        'pode_manifestar': false,
        'decisao': 'procedente'
      };
      await t.tap(find.text('Responder à contestação'));
      await t.pumpAndSettle();
      await t.enterText(find.byType(TextField).first, texto);
      await t.tap(find.text('Enviar resposta'));
      await t.pumpAndSettle();
      expect(s.corpos.single, {'texto': texto});
      expect(
          find.text(erro?.$2 ?? 'Sua resposta foi enviada.'), findsOneWidget);
    });
  }

  testWidgets('profissional: prazo vencido não oferece contestar', (t) async {
    final s = _Servidor({
      ..._caso,
      'pode_manifestar': false,
      'decisao': 'procedente',
      'contestar_ate': '2020-01-10T15:00:00Z',
    })
      ..rota = '/v1/pedidos/p1/garantia/relato/manifestacao';
    await _abrirPro(t, s);
    expect(botao, findsNothing);
    expect(
        find.textContaining('O prazo para contestar terminou'), findsOneWidget);
  });
}

void main() {
  setUpAll(carregarFontesTrato);
  _contestacao();
  _profissional();

  testWidgets('no prazo: relata e mostra protocolo e prazo de resposta',
      (t) async {
    final s =
        _Servidor({'pode_abrir': true, 'prazo_ate': '2099-01-01T00:00:00Z'});
    await _abrir(t, s);
    expect(_oculto, findsNothing);
    await t.tap(_relatar);
    await t.pumpAndSettle();
    expect(find.text(avisoTextoDoRelato), findsOneWidget);
    await _preencher(t);
    expect(s.corpos.single, {
      'descricao': 'A pintura descascou na sala.',
      'resultado_esperado': 'reembolso_parcial',
    });
    expect(find.text('Protocolo: SAC-77'), findsOneWidget);
    expect(find.textContaining('Prazo de resposta: 14/12'), findsOneWidget);
    expect(_relatar, findsNothing);
  });

  testWidgets(
      'fora do prazo: só o defeito que apareceu agora, com vicio_oculto',
      (t) async {
    final s = _Servidor(
        {'pode_abrir': false, 'prazo_ate': '2020-01-01T00:00:00Z'},
        erroDoEnvio: (409, 'Fora do prazo.'));
    await _abrir(t, s);
    expect(_relatar, findsNothing);
    await t.tap(_oculto);
    await t.pumpAndSettle();
    await _preencher(t);
    expect(s.corpos.single['vicio_oculto'], isTrue);
    expect(find.text('Fora do prazo.'), findsOneWidget);
    expect(find.text('A pintura descascou na sala.'), findsOneWidget);
  });

  testWidgets('com relato em aberto fora do prazo: sem botões', (t) async {
    await _abrir(
      t,
      _Servidor({
        'pode_abrir': false,
        'prazo_ate': '2020-01-01T00:00:00Z',
        'protocolo': 'SAC-1',
        'status': 'aberto',
      }),
    );
    expect(find.text('Protocolo: SAC-1'), findsOneWidget);
    expect(_relatar, findsNothing);
    expect(_oculto, findsNothing);
  });
}
