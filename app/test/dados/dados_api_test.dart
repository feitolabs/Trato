import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:trato/dados/cliente_api.dart';
import 'package:trato/dados/config.dart';
import 'package:trato/dados/erros.dart';
import 'package:trato/dados/paralelo.dart';
import 'package:trato/dados/repositorios_api.dart';
import 'package:trato/dados/repositorios_catalogo.dart';
import 'package:trato/dados/repositorios_catalogo_api.dart';
import 'package:trato/dados/servicos_api.dart';
import 'package:trato/dados/sessao.dart';
import 'package:trato/telas/carteira/modelos.dart';
import 'package:trato/telas/disputa_profissional/disputa.dart';
import 'package:trato/telas/pedido_novo/modelos.dart';
import 'package:trato/telas/profissional_cadastro/cadastro.dart';
import 'package:trato/telas/profissional/servico_check_in.dart';
import 'package:trato/telas/profissional/servico_orcamento.dart';
import 'package:trato/telas/conclusao/modelos.dart';

const _pedidoJson = {
  'id': 'abcd1234',
  'estado': 'em_andamento',
  'estado_nome': 'Em andamento',
  'cliente_id': 'c1',
  'profissional_id': 'p1',
  'aberto_em': '2026-10-27T12:00:00Z',
  'janela': null,
  'concluido_em': null,
  'acoes_permitidas': <String>[],
  'codigo_inicio': '4821',
  'codigo_conclusao': '7310',
};

http.Response _json(Object corpo, [int status = 200]) => http.Response(
      jsonEncode(corpo),
      status,
      headers: {'content-type': 'application/json; charset=utf-8'},
    );

class _Chamada {
  _Chamada(this.metodo, this.caminho, this.corpo, this.autorizacao);

  final String metodo;
  final String caminho;
  final Map<String, dynamic>? corpo;
  final String? autorizacao;
}

/// Cliente com resposta simulada; guarda o que o app mandou.
(ClienteApi, List<_Chamada>) _cliente(
  http.Response Function(http.Request) responder, {
  bool comSessao = true,
  Duration tempoLimite = const Duration(seconds: 5),
}) {
  final chamadas = <_Chamada>[];
  final sessao = SessaoTrato();
  if (comSessao) sessao.entrar('valor-de-teste');
  final api = ClienteApi(
    urlBase: 'https://api.teste/',
    sessao: sessao,
    tempoLimite: tempoLimite,
    cliente: MockClient((req) async {
      chamadas.add(
        _Chamada(
          req.method,
          req.url.path + (req.url.hasQuery ? '?${req.url.query}' : ''),
          req.body.isEmpty ? null : jsonDecode(req.body) as Map<String, dynamic>,
          req.headers['Authorization'],
        ),
      );
      return responder(req);
    }),
  );
  return (api, chamadas);
}

void main() {
  group('ConfigTrato', () {
    test('sem TRATO_API_URL não usa a API', () {
      expect(ConfigTrato.doAmbiente().usaApi, isFalse);
    });

    test('com a URL usa a API', () {
      expect(const ConfigTrato(apiUrl: 'https://x').usaApi, isTrue);
    });
  });

  group('ClienteApi', () {
    test('monta a URL, manda o token e lê o JSON', () async {
      final (api, chamadas) = _cliente((_) => _json({'ok': true}));

      final resposta = await api.get('/v1/pedidos', consulta: {'limite': '5'});

      expect(resposta, {'ok': true});
      expect(chamadas.single.caminho, '/v1/pedidos?limite=5');
      expect(chamadas.single.autorizacao, 'Bearer valor-de-teste');
    });

    test('sem sessão não manda Authorization', () async {
      final (api, chamadas) = _cliente((_) => _json([]), comSessao: false);
      await api.get('/v1/pedidos');
      expect(chamadas.single.autorizacao, isNull);
    });

    test('401 vira "sessão expirada"', () async {
      final (api, _) = _cliente((_) => _json({'detail': 'x'}, 401));
      await expectLater(
        api.get('/v1/pedidos'),
        throwsA(isA<ErroTrato>().having((e) => e.tipo, 'tipo', TipoErro.sessaoExpirada)),
      );
    });

    test('500 vira erro do servidor, sem vazar o corpo', () async {
      final (api, _) = _cliente((_) => http.Response('Traceback secreto', 500));
      await expectLater(
        api.get('/v1/pedidos'),
        throwsA(
          isA<ErroTrato>()
              .having((e) => e.tipo, 'tipo', TipoErro.servidor)
              .having((e) => e.mensagem, 'mensagem', isNot(contains('Traceback'))),
        ),
      );
    });

    test('409 mostra o motivo que o backend explicou', () async {
      final (api, _) = _cliente((_) => _json({'detail': 'Esse orçamento não existe.'}, 409));
      await expectLater(
        api.post('/v1/x', corpo: {}),
        throwsA(
            isA<ErroTrato>().having((e) => e.mensagem, 'mensagem', 'Esse orçamento não existe.')),
      );
    });

    test('falha de conexão e tempo esgotado viram "sem internet"', () async {
      final (semRede, _) = _cliente((_) => throw http.ClientException('sem rede'));
      await expectLater(
        semRede.get('/v1/pedidos'),
        throwsA(isA<ErroTrato>().having((e) => e.tipo, 'tipo', TipoErro.semInternet)),
      );

      final sessao = SessaoTrato();
      final lento = ClienteApi(
        urlBase: 'https://api.teste',
        sessao: sessao,
        tempoLimite: const Duration(milliseconds: 10),
        cliente: MockClient((_) => Completer<http.Response>().future),
      );
      await expectLater(
        lento.get('/v1/pedidos'),
        throwsA(isA<ErroTrato>().having((e) => e.tipo, 'tipo', TipoErro.semInternet)),
      );
    });
  });

  group('contrato Cliente x Profissional', () {
    test('confirmar agenda manda a janela no formato do backend', () async {
      final (api, chamadas) = _cliente((_) => _json(_pedidoJson));

      await RepositorioProfissionalApi(api).confirmarAgenda(
        'ped-1',
        DateTime.utc(2030, 1, 2, 9),
        DateTime.utc(2030, 1, 2, 11),
      );

      expect(chamadas.single.caminho, '/v1/pedidos/ped-1/acoes/confirmar_agenda');
      expect(chamadas.single.corpo, {
        'prova': {
          'janela': {'inicio': '2030-01-02T09:00:00.000Z', 'fim': '2030-01-02T11:00:00.000Z'},
        },
      });
    });

    test('profissional ainda não contratado abre o chat mesmo com 404 no pedido', () async {
      final (api, _) = _cliente(
        (r) => r.url.path.endsWith('/mensagens')
            ? _json(<Object>[])
            : _json({'detail': 'Pedido não encontrado.'}, 404),
      );

      final conversa = await RepositorioChatApi(api).conversa('abcd1234');

      expect(conversa.numeroPedido, '#ABCD');
      expect(conversa.mensagens, isEmpty);
    });

    test('quantidade da nota vem como texto decimal', () async {
      final (api, _) = _cliente(
        (_) => _json([
          {
            'id': 'n1',
            'contrato_id': 'ped-1',
            'total_centavos': 3000,
            'enviada_em': '2026-10-27T12:00:00Z',
            'itens': [
              {
                'descricao': 'Tomada',
                'quantidade': '3.00',
                'valor_unitario_centavos': 1000,
                'total_centavos': 3000,
              },
            ],
          },
        ]),
      );

      final nota = await ServicoNotaMaterialApi(api).carregar('ped-1');

      expect(nota!.itens.single.quantidade, 3);
    });

    http.Response catalogo(http.Request r) => switch (r.url.path) {
          '/v1/catalogo/categorias' => _json([
              {'id': 'cat-1', 'nome': 'Eletricista', 'slug': 'eletricista'},
            ]),
          '/v1/catalogo/cidades' => _json([
              {'id': 'cid-bh', 'nome': 'Belo Horizonte', 'uf': 'MG'},
              {'id': 'cid-div', 'nome': 'Divinopolis', 'uf': 'MG'},
            ]),
          _ => _json(<String, Object>{}, 201),
        };

    DadosCadastroProfissional dadosCadastro(String cidade) => DadosCadastroProfissional(
          nome: 'Ana Souza',
          cnpj: '11222333000181',
          categorias: const {'Eletricista'},
          cidade: cidade,
          raioKm: 10,
          dias: const {'Seg'},
          periodos: const {'Manhã'},
          sobre: 'Elétrica residencial',
          portfolio: const [],
        );

    test('o formulário oferece as cidades do banco, com a grafia do catálogo', () async {
      final (api, _) = _cliente(catalogo);
      final opcoes = await ServicoCadastroProfissionalApi(api).carregarOpcoes();
      expect(opcoes.cidades, ['Belo Horizonte', 'Divinopolis']);
      expect(opcoes.categorias, ['Eletricista']);
      expect(opcoes.vazio, isFalse);
    });

    test('cidade escolhida na lista vira o cidade_id exato', () async {
      final (api, chamadas) = _cliente(catalogo);
      final servico = ServicoCadastroProfissionalApi(api);
      final opcoes = await servico.carregarOpcoes();
      await servico.salvar(dadosCadastro(opcoes.cidades.first));
      final corpo = chamadas.singleWhere((c) => c.caminho == '/v1/profissional/cadastro').corpo!;
      expect(corpo['regioes'], [
        {'cidade_id': 'cid-bh'},
      ]);
    });

    test('catálogo fora do ar: o erro sobe para a tela, sem lista de exemplo', () async {
      final (api, _) = _cliente((r) => _json({'detail': 'fora do ar'}, 503));
      await expectLater(
        ServicoCadastroProfissionalApi(api).carregarOpcoes(),
        throwsA(isA<ErroTrato>()),
      );
    });

    test('cadastro acha a cidade sem acento e não usa a cidade como bairro', () async {
      final (api, chamadas) = _cliente(catalogo);
      final servico = ServicoCadastroProfissionalApi(api);
      await servico.carregarOpcoes();

      await servico.salvar(dadosCadastro('Divinópolis'));

      final corpo = chamadas.singleWhere((c) => c.caminho == '/v1/profissional/cadastro').corpo!;
      expect(corpo['regioes'], [
        {'cidade_id': 'cid-div'},
      ]);
    });

    test('cadastro recusa cidade não atendida em vez de gravar outra', () async {
      final (api, chamadas) = _cliente(catalogo);
      final servico = ServicoCadastroProfissionalApi(api);
      await servico.carregarOpcoes();

      await expectLater(servico.salvar(dadosCadastro('Recife')), throwsA(isA<ErroTrato>()));
      expect(chamadas.where((c) => c.caminho == '/v1/profissional/cadastro'), isEmpty);
    });

    test('cadastro salvo volta em linguagem da tela, sem buscar o catálogo duas vezes', () async {
      final (api, chamadas) = _cliente(
        (r) => r.url.path == '/v1/profissional/perfil'
            ? _json({
                'bio': 'Elétrica residencial',
                'categorias': ['cat-1', 'cat-desativada'],
                'regioes': [
                  {'cidade_id': 'cid-div', 'bairro': null},
                ],
                'disponibilidade': [
                  {'dia_semana': 0, 'inicio': '08:00', 'fim': '12:00'},
                  {'dia_semana': 5, 'inicio': '19:00', 'fim': '21:00'}, // gravado de outro jeito
                ],
                'portfolio': [
                  {'titulo': 'Trabalho 1', 'descricao': 'foto-ref-1'},
                  {'titulo': 'Sem foto', 'descricao': null},
                ],
              })
            : catalogo(r),
      );
      final servico = ServicoCadastroProfissionalApi(api);

      final (opcoes, atual) = await emParalelo2(servico.carregarOpcoes(), servico.carregarAtual());

      expect(opcoes.categorias, ['Eletricista']);
      expect(atual!.categorias, {'Eletricista'});
      expect(atual.cidade, 'Divinopolis');
      expect(atual.dias, {'Seg', 'Sáb'});
      expect(atual.periodos, {'Manhã', 'Noite'});
      expect(atual.sobre, 'Elétrica residencial');
      expect(atual.portfolio, ['foto-ref-1']);
      expect(atual.raioKm, 0);
      expect(chamadas.where((c) => c.caminho == '/v1/catalogo/categorias'), hasLength(1));
    });

    test('sem cadastro ainda (404): nada a preencher', () async {
      final (api, _) = _cliente(
        (r) => r.url.path == '/v1/profissional/perfil'
            ? _json({'detail': 'Você ainda não tem cadastro de profissional.'}, 404)
            : catalogo(r),
      );
      final servico = ServicoCadastroProfissionalApi(api);
      final (_, atual) = await emParalelo2(servico.carregarOpcoes(), servico.carregarAtual());
      expect(atual, isNull);
    });
  });

  group('RepositorioPedidosApi', () {
    test('lista separa em andamento de finalizados e guarda o id', () async {
      final (api, chamadas) = _cliente(
        (_) => _json([
          _pedidoJson,
          {..._pedidoJson, 'id': 'zzzz9999', 'estado': 'concluido', 'estado_nome': 'Concluído'},
        ]),
      );

      final lista = await RepositorioPedidosApi(api).listar();

      expect(chamadas.single.caminho, '/v1/pedidos?como=cliente');
      expect(lista.emAndamento.single.id, 'abcd1234');
      expect(lista.emAndamento.single.estadoApi, 'em_andamento');
      expect(lista.emAndamento.single.statusTexto, startsWith('Em execução'));
      expect(lista.finalizados.single.statusTexto, 'Finalizado');
    });

    test('criar abre o pedido e devolve o id', () async {
      final (api, chamadas) = _cliente((_) => _json(_pedidoJson, 201));

      final id = await RepositorioPedidosApi(api).criar(
        const RascunhoPedido(
          categoriaId: 'cat-1',
          cidadeId: 'cid-1',
          servicos: ['Tomadas'],
          quantidade: 2,
          voltagem: '127 V',
          descricao: 'Trocar',
          prazo: 'Esta semana',
          faixa: FaixaPreco(minimoCentavos: 0, maximoCentavos: 30000),
        ),
      );

      expect(id, 'abcd1234');
      expect(chamadas.single.metodo, 'POST');
      expect(chamadas.single.caminho, '/v1/pedidos');
    });

    test('acompanhar monta a linha do tempo e traz o código de início', () async {
      final (api, _) = _cliente((req) {
        if (req.url.path.endsWith('/eventos')) {
          return _json([
            {
              'acao': 'aceitar_orcamento',
              'de': 'aberto',
              'para': 'orcamento_aceito',
              'ator_papel': 'cliente',
              'ator_id': 'c1',
              'em': '2026-10-27T15:00:00Z',
            },
          ]);
        }
        return _json(_pedidoJson);
      });

      final p = await RepositorioPedidosApi(api).acompanhar('abcd1234');

      // Em andamento = o profissional já chegou: o código de início não serve mais.
      expect(p.codigoInicio, isNull);
      expect(p.etapas.map((e) => e.titulo), [
        'Contratado',
        'Visita marcada',
        'Chegou',
        'Em execução',
        'Aguardando sua confirmação',
        'Finalizado',
      ]);
      expect(p.etapas[0].detalhe, isNotEmpty);
    });

    test('confirmar conclusão e retrabalho usam as rotas certas', () async {
      final (api, chamadas) = _cliente(
        (req) => _json(req.url.path.endsWith('retrabalho') ? {'x': 1} : _pedidoJson, 201),
      );
      final repo = RepositorioPedidosApi(api);

      await repo.confirmarConclusao('abcd1234');
      await repo.pedirRetrabalho('abcd1234', 'Tomada solta');

      expect(chamadas[0].caminho, '/v1/pedidos/abcd1234/acoes/confirmar_conclusao');
      expect(chamadas[1].caminho, '/v1/pedidos/abcd1234/retrabalho');
      expect(chamadas[1].corpo, {'descricao': 'Tomada solta', 'fotos': <Object?>[]});
    });

    test('relatar problema abre a disputa; o valor congelado é do backend', () async {
      final (api, chamadas) = _cliente((_) => _json({}, 201));
      final repo = RepositorioPedidosApi(api);

      await repo.relatarProblema(
        'abcd1234',
        const EnvioRelato(
          motivo: 'Dano no local',
          descricao: 'Quebrou o azulejo',
          solucao: 'Reembolso parcial',
        ),
      );

      expect(chamadas.single.caminho, '/v1/pedidos/abcd1234/disputa');
      expect(chamadas.single.corpo!['motivo'], 'dano');
      expect(chamadas.single.corpo!.containsKey('valor'), isFalse);
    });

    test('dados do relato trazem o valor congelado calculado pelo backend', () async {
      final (api, _) = _cliente(
        (req) => req.url.path.endsWith('/saldo')
            ? _json({
                'pedido_id': 'abcd1234',
                'cliente_pagou_centavos': 20000,
                'retido_centavos': 12000,
                'a_liberar_centavos': 8000,
                'liberado_centavos': 0,
              })
            : _json(_pedidoJson),
      );

      final dados = await RepositorioPedidosApi(api).dadosRelato('abcd1234');

      expect(dados.valorCongeladoCentavos, 20000);
    });
  });

  group('Orçamentos e pagamento', () {
    test('aceitar só manda o id do orçamento; taxa e líquido não saem do app', () async {
      final (api, chamadas) = _cliente((_) => _json(_pedidoJson));

      await RepositorioOrcamentosApi(api).aceitar('abcd1234', 'orc-1');

      expect(chamadas.single.caminho, '/v1/pedidos/abcd1234/acoes/aceitar_orcamento');
      expect(chamadas.single.corpo, {
        'prova': {'orcamento_id': 'orc-1'},
      });
    });
  });

  group('Profissional', () {
    test('extrato (D15) vira linhas do ledger, sem saldo próprio', () async {
      final (api, chamadas) = _cliente(
        (_) => _json({
          'itens': [
            {
              'id': 'l1',
              'pedido_id': 'abcd1234',
              'tipo': 'repasse',
              'valor_centavos': 46250,
              'data': '2026-10-26T10:00:00Z',
              'debito': {'tipo': 'a', 'titular': null},
              'credito': {'tipo': 'b', 'titular': 'p1'},
              'estorno_de': null,
            },
          ],
          'total': 1,
          'limite': 50,
          'deslocamento': 0,
        }),
      );

      final itens = await RepositorioProfissionalApi(api).extrato();

      expect(chamadas.single.caminho, startsWith('/v1/extrato'));
      expect(itens.single.brutoCentavos, 46250);
      expect(itens.single.titulo, contains('#ABCD'));
      expect(itens.single.status, StatusExtrato.liberado);
    });

    test('extrato envia paginação e propaga falha da API em vez de mascarar como vazio', () async {
      final (apiPag, chamadas) = _cliente(
        (_) => _json({'itens': const [], 'total': 0, 'limite': 20, 'deslocamento': 40}),
      );
      final itens = await RepositorioProfissionalApi(apiPag).extrato(
        limite: 20,
        deslocamento: 40,
      );
      expect(itens, isEmpty);
      // F63: o extrato do profissional pede explicitamente a visão `como=profissional`.
      expect(chamadas.single.caminho, '/v1/extrato?como=profissional&limite=20&deslocamento=40');

      final (apiErro, _) = _cliente(
        (_) => _json({'detail': 'Serviço indisponível'}, 500),
      );
      expect(
        () => RepositorioProfissionalApi(apiErro).extrato(),
        throwsA(isA<ErroTrato>()),
      );
    });
  });

  group('ServicoCheckInApi', () {
    ServicoCheckInApi servico(ClienteApi api, {bool captura = true}) => ServicoCheckInApi(
          api,
          pedidoId: 'abcd1234',
          captura: captura ? _CapturaFalsa() : const CapturaIndisponivel(),
        );

    test('manda foto, localização e código; quem confere é o backend', () async {
      final (api, chamadas) = _cliente((_) => _json(_pedidoJson));
      final s = servico(api);
      await s.tirarFoto();
      await s.localizar();

      final r = await s.iniciarServico('4821');

      expect(r, ResultadoInicio.iniciado);
      final prova = chamadas.single.corpo!['prova'] as Map<String, dynamic>;
      expect(prova['codigo_inicio'], '4821');
      expect((prova['foto'] as Map)['arquivo_id'], 'arq-1');
      expect(prova['localizacao'], {'latitude': -23.5, 'longitude': -46.6});
    });

    test('código recusado pelo backend vira "código incorreto"', () async {
      final (api, _) = _cliente((_) => _json({'detail': 'Código errado.'}, 409));
      final s = servico(api);
      await s.tirarFoto();
      await s.localizar();

      expect(await s.iniciarServico('0000'), ResultadoInicio.codigoIncorreto);
    });

    test('sem foto e localização não chama o backend', () async {
      final (api, chamadas) = _cliente((_) => _json(_pedidoJson));
      final s = servico(api, captura: false);
      await s.tirarFoto();
      await s.localizar();

      await expectLater(s.iniciarServico('4821'), throwsA(isA<ErroTrato>()));
      expect(chamadas, isEmpty);
    });

    test('check-out manda a foto final e o código de conclusão', () async {
      final (api, chamadas) = _cliente((_) => _json(_pedidoJson));

      await servico(api).fazerCheckOut(
        fotoFinal: FotoCapturada(arquivoId: 'arq-2', tiradaEm: DateTime.utc(2026, 10, 29, 18)),
        codigo: '7310',
      );

      expect(chamadas.single.caminho, '/v1/pedidos/abcd1234/acoes/fazer_check_out');
      expect(
        (chamadas.single.corpo!['prova'] as Map)['codigo_conclusao'],
        '7310',
      );
    });
  });

  group('ServicoOrcamentoApi', () {
    test('resumir pede o total ao backend', () async {
      final (api, chamadas) = _cliente(
        (_) => _json({
          'valor_centavos': 30000,
        }),
      );

      final servico = ServicoOrcamentoApi(api, pedidoId: 'ped-1');
      final resumo = await servico.resumir(30000);

      expect(chamadas.single.caminho, '/v1/orcamentos/resumo');
      expect(chamadas.single.corpo, {'valor_centavos': 30000});
      expect(resumo.totalCentavos, 30000);
    });

    test('enviar serializa itens e chama POST /v1/pedidos/{id}/orcamentos', () async {
      final (api, chamadas) = _cliente((_) => _json({'id': 'orc-1', 'versao': 1}));

      final servico = ServicoOrcamentoApi(api, pedidoId: 'ped-123');
      await servico.enviar(
        const OrcamentoPronto(
          decimosDeslocamento: 10,
          decimosDeHora: 25,
          valorHoraCentavos: 8000,
          garantiaDias: 90,
          prazoExecucaoDias: 3,
          validadeDias: 3,
          itens: [
            ItemMaterial(nome: 'Tomadas', centavos: 4500),
          ],
          materialPorMim: true,
          pedirSinalMaterial: true,
          totalCentavos: 27500,
        ),
      );

      expect(chamadas.single.caminho, '/v1/pedidos/ped-123/orcamentos');
      final corpo = chamadas.single.corpo!;
      expect(corpo['garantia_dias'], 90);
      expect(corpo['prazo_execucao_dias'], 3);
      expect(
          DateTime.parse(corpo['validade_ate'] as String).isAfter(DateTime.now().toUtc()), isTrue);
      expect(corpo['sinal_material_centavos'], 4500);
      final itens = corpo['itens'] as List;
      expect(itens.length, 3);
      // Contrato do backend (CriarOrcamentoIn/ItemOrcamentoIn): tipo e valor_unitario_centavos.
      for (final i in itens) {
        expect((i as Map).keys.toSet(),
            {'tipo', 'descricao', 'quantidade', 'valor_unitario_centavos'});
      }
      expect(
          itens.every(
              (i) => const {'horas', 'deslocamento', 'material', 'outro'}.contains(i['tipo'])),
          isTrue);
      // Por hora: quantidade = horas, valor unitário = valor da hora (o backend soma).
      expect(itens[0]['tipo'], 'deslocamento');
      expect(itens[0]['descricao'], 'Horas de deslocamento');
      expect(itens[0]['quantidade'], 1.0);
      expect(itens[0]['valor_unitario_centavos'], 8000);
      expect(itens[1]['tipo'], 'horas');
      expect(itens[1]['descricao'], 'Horas trabalhadas');
      expect(itens[1]['quantidade'], 2.5);
      expect(itens[1]['valor_unitario_centavos'], 8000);
      expect(itens[2]['descricao'], 'Tomadas');
      expect(itens[2]['valor_unitario_centavos'], 4500);
    });

    test('enviar sem pedidoId lança ErroTrato', () async {
      final (api, _) = _cliente((_) => _json({}));
      final servico = ServicoOrcamentoApi(api);

      expect(
        () => servico.enviar(
          const OrcamentoPronto(
            decimosDeslocamento: 0,
            decimosDeHora: 10,
            valorHoraCentavos: 5000,
            garantiaDias: 30,
            prazoExecucaoDias: 3,
            validadeDias: 3,
            itens: [],
            materialPorMim: false,
            pedirSinalMaterial: false,
            totalCentavos: 5000,
          ),
        ),
        throwsA(isA<ErroTrato>()),
      );
    });
  });

  group('RepositorioPedidosApi.criar com dados completos', () {
    test('envia categoria, cidade, titulo, descricao, faixa e respostas', () async {
      final (api, chamadas) = _cliente((_) => _json(_pedidoJson));
      final repo = RepositorioPedidosApi(api);

      final id = await repo.criar(
        const RascunhoPedido(
          categoriaId: 'hidraulica',
          cidadeId: 'cid-1',
          servicos: ['Torneira', 'Válvula'],
          quantidade: 2,
          voltagem: '',
          descricao: 'Troca de torneira com vazamento',
          prazo: 'Até amanhã',
          faixa: FaixaPreco(minimoCentavos: 10000, maximoCentavos: 25000),
        ),
      );

      expect(id, 'abcd1234');
      expect(chamadas.single.caminho, '/v1/pedidos');
      final corpo = chamadas.single.corpo!;
      expect(corpo['categoria_id'], 'hidraulica');
      expect(corpo['cidade_id'], 'cid-1');
      expect(corpo['titulo'], 'Torneira, Válvula');
      expect(corpo['descricao'], 'Troca de torneira com vazamento');
      expect(corpo['faixa_preco_min_centavos'], 10000);
      expect(corpo['faixa_preco_max_centavos'], 25000);
      final respostas = corpo['respostas'] as List;
      expect(respostas.length, 3);
    });
  });

  group('ServicoDisputaProfissionalApi', () {
    test('carregarDisputa lê dados de /v1/pedidos/{id}/disputa', () async {
      final (api, chamadas) = _cliente(
        (_) => _json({
          'pedido_id': 'ped-1',
          'motivo': 'diferente_do_combinado',
          'descricao': 'Serviço incompleto',
          'valor_congelado_centavos': 15000,
        }),
      );

      final servico = ServicoDisputaProfissionalApi(api);
      final detalhe = await servico.carregarDisputa('ped-1');

      // a disputa e depois o nome do cliente
      expect(chamadas.first.caminho, '/v1/pedidos/ped-1/disputa');
      expect(chamadas.last.caminho, '/v1/pedidos/ped-1/interlocutor');
      expect(detalhe, isNotNull);
      expect(detalhe!.id, 'ped-1');
      expect(detalhe.valorCongeladoCentavos, 15000);
      expect(detalhe.descricao, 'Serviço incompleto');
      expect(detalhe.motivo, 'Qualidade abaixo do combinado'); // o texto que o cliente escolheu
      expect(detalhe.solucaoPedida, 'Não informada');
    });

    test('carregarDisputa separa a solução do relato, usa o prazo real e o nome do cliente',
        () async {
      final (api, _) = _cliente((r) {
        if (r.url.path.endsWith('/interlocutor')) {
          return _json({'id': 'c1', 'nome': 'Mariana S.'});
        }
        return _json({
          'pedido_id': 'ped-1',
          'motivo': 'mal_feito',
          'descricao': 'Vazou de novo.\n\nSolução que o cliente prefere: Reembolso parcial',
          'valor_congelado_centavos': 15000,
          'aberta_em': '2026-11-14T10:00:00Z',
          'resposta_ate': '2026-11-16T10:00:00Z',
        });
      });
      final d = (await ServicoDisputaProfissionalApi(api).carregarDisputa('ped-1'))!;
      expect(d.cliente, 'Mariana S.');
      expect(d.descricao, 'Vazou de novo.');
      expect(d.solucaoPedida, 'Reembolso parcial');
      expect(d.prazoRespostaHoras, 48);
      expect(d.motivo, 'O problema voltou ou não foi resolvido');
    });

    test('responder chama POST /v1/pedidos/{id}/disputa/resposta', () async {
      final (api, chamadas) = _cliente((_) => _json({'ok': true}));
      final servico = ServicoDisputaProfissionalApi(api);

      await servico.responder(
        const RespostaDisputa(
          disputaId: 'ped-1',
          tipo: TipoRespostaDisputa.discordar,
          mensagem: 'Serviço realizado conforme contratado.',
        ),
      );

      expect(chamadas.single.caminho, '/v1/pedidos/ped-1/disputa/resposta');
    });

    test('agendarRetrabalho chama POST /v1/pedidos/{id}/retrabalho/atender com aceitar', () async {
      final (api, chamadas) = _cliente((_) => _json({'ok': true}));
      final servico = ServicoDisputaProfissionalApi(api);

      await servico.agendarRetrabalho(
        const AgendamentoRetrabalho(
          disputaId: 'ped-2',
          horario: 'Manhã',
          mensagem: 'Vou retornar no sábado pela manhã',
        ),
      );

      expect(chamadas.first.caminho, '/v1/pedidos/ped-2/retrabalho/atender');
      expect(chamadas.first.corpo, {'etapa': 'aceitar'});
      // O horário e o recado vão ao cliente pelo chat.
      expect(chamadas.last.caminho, '/v1/pedidos/ped-2/mensagens');
    });
  });

  group('RepositorioCatalogoApi com busca e filtro reais', () {
    test('buscar envia disponivel_agora=true só quando o filtro está ligado', () async {
      final (api, chamadas) = _cliente((_) => _json({'itens': <Object>[]}));
      final repo = RepositorioCatalogoApi(api);

      await repo.buscar('eletricista');
      await repo.buscar('eletricista', disponivelAgora: true);

      final buscas =
          chamadas.map((c) => c.caminho).where((c) => c.startsWith('/v1/profissionais')).toList();
      expect(buscas.first, '/v1/profissionais?q=eletricista');
      expect(buscas.last, contains('disponivel_agora=true'));
      expect(buscas.last, contains('q=eletricista'));
    });

    test('buscar consulta /v1/profissionais com termo servico', () async {
      final (api, chamadas) = _cliente(
        (_) => _json({
          'itens': [
            {
              'id': 'prof-123',
              'nome': 'Carlos Silva',
              'bio': 'Eletricista predial',
              'nivel_verificacao': 'verificado_plus',
              'nota_publica': 4.9,
              'servicos_concluidos': 42,
              'categorias': ['eletrica'],
            },
          ],
          'pagina': 1,
          'limite': 20,
          'total': 1,
          'tem_mais': false,
        }),
      );

      final repo = RepositorioCatalogoApi(api);
      final resultados = await repo.buscar('eletricista');

      expect(chamadas.first.caminho, '/v1/profissionais?q=eletricista');
      expect(resultados.length, 1);
      expect(resultados.single.id, 'prof-123');
      expect(resultados.single.nome, 'Carlos Silva');
      expect(resultados.single.nota, 4.9);
      expect(resultados.single.servicosConcluidos, 42);
    });

    test('profissionais filtra por categoria e bairro', () async {
      final (api, chamadas) = _cliente(
        (_) => _json({
          'itens': [
            {
              'id': 'prof-456',
              'nome': 'Ana Souza',
              'nivel_verificacao': 'verificado',
              'nota_publica': 5.0,
              'servicos_concluidos': 15,
              'categorias': ['pintura'],
            },
          ],
          'total': 1,
        }),
      );

      final repo = RepositorioCatalogoApi(api);
      final lista = await repo.profissionais(
        'pintura',
        const FiltroProfissionais(bairro: 'Centro'),
      );

      expect(chamadas.first.caminho, '/v1/profissionais?categoria_id=pintura&bairro=Centro');
      expect(lista.single.id, 'prof-456');
      expect(lista.single.nome, 'Ana Souza');
    });
  });
}

class _CapturaFalsa implements CapturaCheckIn {
  @override
  Future<FotoCapturada?> foto() async =>
      FotoCapturada(arquivoId: 'arq-1', tiradaEm: DateTime.utc(2026, 10, 29, 17, 6));

  @override
  Future<PosicaoCapturada?> posicao() async => const PosicaoCapturada(-23.5, -46.6);
}
