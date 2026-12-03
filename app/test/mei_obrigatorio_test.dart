// APP-MEI (Termos 4.6 e 19.1): recusas do servidor por falta de MEI, pela rota real da conversa.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:trato/dados/erros.dart';
import 'package:trato/telas/fluxo/rotas.dart';
import 'package:trato/telas/pedidos/modelos.dart';
import 'package:trato/telas/profissional_mei/mei.dart';
import 'package:trato/telas/profissional_mei/meu_cnpj_tela.dart';
import 'package:trato/tema/tema.dart';

import 'apoio/exemplos/dados/repositorios_fake.dart';
import 'apoio/exemplos/demo.dart';
import 'apoio/fontes.dart';

const _bloqueio = 'Para enviar orçamentos, valide o CNPJ do seu MEI no perfil. '
    'Seu cadastro e a navegação continuam liberados.';
const _recusaCliente =
    'Este profissional não pode receber novos serviços agora. Escolha outro orçamento.';
const _semMei = ErroTrato(TipoErro.recusado, _bloqueio, codigoHttp: 422);

class _Mei implements ServicoMei {
  @override
  Future<DadosMei> carregar() async => const DadosMei();

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class _Orcamentos extends RepositorioOrcamentosFake {
  _Orcamentos(this.erro);
  final ErroTrato erro;
  int chamadas = 0;

  Future<void> _recusar() async {
    chamadas++;
    throw erro;
  }

  @override
  Future<void> aceitar(String pedidoId, String orcamentoId) => _recusar();

  @override
  Future<void> aceitarContraproposta(String p, String o, int v,
          {int? prazoExecucaoDias}) =>
      _recusar();
}

class _Chat extends RepositorioChatFake {
  _Chat(this.souCliente);
  final bool souCliente;

  @override
  Future<ConversaPedido> conversa(String pedidoId,
          {String? profissionalId}) async =>
      ConversaPedido(
        nome: 'Carlos M.',
        iniciais: 'CM',
        numeroPedido: '#1234',
        situacao: 'Aguardando',
        souCliente: souCliente,
        orcamentosAtivos: const {'o1'},
        respostasRapidas: const [],
        mensagens: [
          MensagemChat(
            tipo: TipoMensagem.texto,
            hora: '10:00',
            texto: 'Nova condição',
            contraproposta: ContrapropostaChat(
              orcamentoId: 'o1',
              valorCentavos: 20000,
              ehPropostaDoProfissional: souCliente,
            ),
          ),
        ],
      );
}

Future<_Orcamentos> _abrir(WidgetTester t, ErroTrato erro,
    {required bool cliente}) async {
  t.view.physicalSize = const Size(390, 844);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  ligarDemoNosTestes();
  final orcamentos = _Orcamentos(erro);
  RotasTrato.repos = repositoriosDemo(
      mei: _Mei(), orcamentos: orcamentos, chat: _Chat(cliente));
  await t.pumpWidget(MaterialApp(
    theme: TemaTrato.claro,
    home: RotasTrato.chatParaTeste('p1', comoProfissional: !cliente),
  ));
  await t.pumpAndSettle();
  await t.tap(
      find.text(cliente ? 'Aceitar e pagar' : 'Aceitar e atualizar orçamento'));
  // Com o aviso aberto, o botão atrás dele segue girando: não dá para esperar assentar.
  await t.pump();
  await t.pump(const Duration(seconds: 1));
  return orcamentos;
}

void main() {
  setUpAll(carregarFontesTrato);

  testWidgets('cliente: 409 no aceite mostra o texto do servidor, sem repetir',
      (t) async {
    final o = await _abrir(
      t,
      const ErroTrato(TipoErro.recusado, _recusaCliente, codigoHttp: 409),
      cliente: true,
    );
    expect(find.text(_recusaCliente), findsOneWidget);
    expect(find.byKey(const Key('dialogo-cnpj-necessario')), findsNothing);
    expect(o.chamadas, 1);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets(
      'profissional: 422 na contraproposta mostra o texto e leva ao Meu MEI',
      (t) async {
    final o = await _abrir(t, _semMei, cliente: false);
    expect(find.text(_bloqueio), findsOneWidget);
    await t.tap(find.byKey(const Key('botao-informar-cnpj')));
    await t.pumpAndSettle();
    expect(find.byType(MeuCnpjTela), findsOneWidget);
    expect(o.chamadas, 1);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('codigo mei_obrigatorio abre o aviso com o atalho', (t) async {
    ligarDemoNosTestes();
    RotasTrato.repos = repositoriosDemo(mei: _Mei());
    late BuildContext ctx;
    await t.pumpWidget(MaterialApp(
      theme: TemaTrato.claro,
      home: Builder(builder: (c) {
        ctx = c;
        return const Scaffold();
      }),
    ));
    final ok = RotasTrato.tentarOrcamento(
      ctx,
      () async => throw const ErroTrato(TipoErro.recusado, 'Recusado.',
          codigoHttp: 422, codigo: 'mei_obrigatorio'),
    );
    await t.pumpAndSettle();
    expect(find.byKey(const Key('botao-informar-cnpj')), findsOneWidget);
    await t.tap(find.text('Fechar'));
    await t.pumpAndSettle();
    expect(await ok, isFalse);
  });
}
