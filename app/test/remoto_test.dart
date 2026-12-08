// APP-REMOTO: testes com `remoto_ligado` desligado e ligado cobrindo:
// (1) Novo pedido (seletor Presencial/Remoto, sem endereço/CEP/imóvel/gás no remoto);
// (2) Profissional ("Atendo remoto" no cadastro/edição e preservação do valor do servidor);
// (3) Execução remota (Iniciar sem código, Entregar com texto e/ou anexos, cliente vê entrega_remota).
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:trato/dados/cache_leitura.dart';
import 'package:trato/dados/carregador.dart';
import 'package:trato/dados/cliente_api.dart';
import 'package:trato/dados/config_publica.dart';
import 'package:trato/dados/repositorios_api.dart';
import 'package:trato/dados/servico_upload.dart';
import 'package:trato/dados/sessao.dart';
import 'package:trato/dispositivo/abrir_link.dart';
import 'package:trato/dispositivo/servico_camera.dart';
import 'package:trato/telas/pedido_novo/modelos.dart';
import 'package:trato/telas/pedido_novo/novo_pedido_tela.dart';
import 'package:trato/telas/pedidos/modelos.dart';
import 'package:trato/telas/pedidos/pedido_execucao_tela.dart';
import 'package:trato/telas/profissional/check_in_tela.dart';
import 'package:trato/telas/profissional/check_out_tela.dart';
import 'package:trato/telas/profissional_cadastro/cadastro.dart';
import 'package:trato/telas/profissional_cadastro/cadastro_profissional_tela.dart';
import 'package:trato/tema/tema.dart';

import 'apoio/fontes.dart';

http.Response _json(Object corpo, [int status = 200]) => http.Response.bytes(
      utf8.encode(jsonEncode(corpo)),
      status,
      headers: const {'content-type': 'application/json'},
    );

Future<void> _abrir(WidgetTester t, Widget tela) async {
  t.view.physicalSize = const Size(390, 1600);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  await t.pumpWidget(MaterialApp(theme: TemaTrato.claro, home: tela));
  await t.pumpAndSettle();
}

Future<void> _tocar(WidgetTester t, Finder f) async {
  await t.ensureVisible(f);
  await t.pumpAndSettle();
  await t.tap(f);
  await t.pumpAndSettle();
}

FormularioPedido _formulario({required bool aceitaRemoto}) => FormularioPedido(
      categoria: 'Consultoria',
      categoriaId: 'cat-1',
      icone: Icons.support_agent_outlined,
      servicos: const ['Orientação geral'],
      servicosIniciais: const {'Orientação geral'},
      perguntaQuantidade: 'Quantidade',
      dicaQuantidade: 'Sessões',
      quantidadeInicial: 1,
      perguntaVoltagem: '',
      voltagens: const [],
      voltagemInicial: '',
      descricaoInicial: 'Preciso de ajuda online',
      fotos: const [],
      prazos: const [],
      faixas: const [FaixaPreco(minimoCentavos: 10000, maximoCentavos: 20000)],
      endereco: 'Belo Horizonte',
      avisoEndereco: 'Apenas cidade',
      avisoPrazo: 'Prazo',
      cidades: const [
        CidadeOpcao(id: 'cid-bh', nome: 'Belo Horizonte', uf: 'MG'),
        CidadeOpcao(id: 'cid-div', nome: 'Divinópolis', uf: 'MG'),
      ],
      aceitaRemoto: aceitaRemoto,
    );

class _CadastroFake implements ServicoCadastroProfissional {
  _CadastroFake(this.atual);
  final DadosCadastroProfissional? atual;
  DadosCadastroProfissional? salvo;

  @override
  Future<OpcoesCadastro> carregarOpcoes() async => opcoesCadastroPadrao;

  @override
  Future<DadosCadastroProfissional?> carregarAtual() async => atual;

  @override
  Future<void> salvar(DadosCadastroProfissional dados) async => salvo = dados;
}

class _CapturaAnexoFake implements CapturaCheckIn {
  var _n = 0;

  @override
  Future<FotoCapturada?> foto() async => FotoCapturada(
        arquivoId: 'mid-${++_n}',
        tiradaEm: DateTime.utc(2026, 12, 7, 10, 0),
      );

  @override
  Future<PosicaoCapturada?> posicao() async => null;
}

void main() {
  setUpAll(carregarFontesTrato);

  tearDown(() {
    ConfigPublica.atual = const ConfigPublica();
  });

  group('0. ConfigPublica.remotoLigado', () {
    test('padrão é false quando ausente e lê true quando presente', () {
      expect(ConfigPublica.deJson(const {}).remotoLigado, isFalse);
      expect(ConfigPublica.deJson(const {'remoto_ligado': false}).remotoLigado, isFalse);
      expect(ConfigPublica.deJson(const {'remoto_ligado': true}).remotoLigado, isTrue);
    });
  });

  group('1. Novo pedido remoto', () {
    testWidgets('chave desligada: não mostra seletor nem com aceitaRemoto=true', (t) async {
      ConfigPublica.atual = const ConfigPublica(remotoLigado: false);
      await _abrir(t, NovoPedidoTela(formulario: _formulario(aceitaRemoto: true)));
      expect(find.byKey(const ValueKey('modalidade-remoto')), findsNothing);
      expect(find.byKey(const ValueKey('campo-cep')), findsOneWidget);
      expect(find.byKey(const ValueKey('servicos-nao-cobertos')), findsOneWidget);
    });

    testWidgets('chave ligada + aceitaRemoto=false: não mostra seletor', (t) async {
      ConfigPublica.atual = const ConfigPublica(remotoLigado: true);
      await _abrir(t, NovoPedidoTela(formulario: _formulario(aceitaRemoto: false)));
      expect(find.byKey(const ValueKey('modalidade-remoto')), findsNothing);
    });

    testWidgets(
        'chave ligada + aceitaRemoto=true: remoto oculta endereço/CEP/gás, mostra cidade e envia a escolhida',
        (t) async {
      ConfigPublica.atual = const ConfigPublica(remotoLigado: true);
      RascunhoPedido? enviado;
      await _abrir(
        t,
        NovoPedidoTela(
          formulario: _formulario(aceitaRemoto: true),
          aoEnviar: (r) => enviado = r,
        ),
      );

      await _tocar(t, find.byKey(const ValueKey('modalidade-remoto')));
      expect(find.byKey(const ValueKey('cartao-atendimento-remoto')), findsOneWidget);
      expect(find.byKey(const ValueKey('seletor-cidade')), findsOneWidget);
      expect(find.byKey(const ValueKey('campo-cep')), findsNothing);
      expect(find.byKey(const ValueKey('campo-rua')), findsNothing);
      expect(find.byKey(const ValueKey('servicos-nao-cobertos')), findsNothing);

      // Cliente escolhe a segunda cidade do piloto.
      await _tocar(t, find.byKey(const ValueKey('seletor-cidade')));
      await _tocar(t, find.textContaining('Divinópolis'));

      await _tocar(t, find.text('Enviar pedido'));
      expect(enviado, isNotNull);
      expect(enviado!.modalidade, Modalidade.remoto);
      expect(enviado!.endereco, isNull);
      expect(enviado!.cidadeId, 'cid-div');
    });

    testWidgets(
        'remoto esconde e não exige perguntas de tipo de imóvel e obra/gás; presencial mantém',
        (t) async {
      ConfigPublica.atual = const ConfigPublica(remotoLigado: true);
      RascunhoPedido? enviado;
      const perguntas = [
        PerguntaPedido(
          id: 'p-desc',
          texto: 'Descreva o que precisa ser feito.',
          tipo: 'texto',
          obrigatoria: true,
        ),
        PerguntaPedido(
          id: 'p-imovel',
          texto: 'Qual é o tipo de imóvel?',
          tipo: 'escolha_unica',
          opcoes: ['Apartamento', 'Casa', 'Comércio pequeno'],
          obrigatoria: true,
        ),
        PerguntaPedido(
          id: 'p-urgente',
          texto: 'O serviço é urgente (hoje ou amanhã)?',
          tipo: 'sim_nao',
          obrigatoria: false,
        ),
        PerguntaPedido(
          id: 'p-gas',
          texto: 'O serviço envolve obra estrutural ou instalação de gás?',
          tipo: 'sim_nao',
          obrigatoria: true,
        ),
      ];
      const form = FormularioPedido(
        categoria: 'Consultoria',
        categoriaId: 'cat-1',
        icone: Icons.support_agent_outlined,
        servicos: [],
        servicosIniciais: {},
        perguntaQuantidade: '',
        dicaQuantidade: '',
        quantidadeInicial: 1,
        perguntaVoltagem: '',
        voltagens: [],
        voltagemInicial: '',
        descricaoInicial: 'Ajuda com planilha',
        fotos: [],
        prazos: [],
        faixas: [FaixaPreco(minimoCentavos: 10000, maximoCentavos: 20000)],
        endereco: 'Belo Horizonte',
        avisoEndereco: 'Apenas cidade',
        avisoPrazo: 'Prazo',
        cidades: [CidadeOpcao(id: 'cid-bh', nome: 'Belo Horizonte', uf: 'MG')],
        aceitaRemoto: true,
        perguntas: perguntas,
      );

      await _abrir(
        t,
        NovoPedidoTela(formulario: form, aoEnviar: (r) => enviado = r),
      );

      // No presencial, as duas perguntas aparecem normalmente.
      expect(find.byKey(const ValueKey('pergunta-p-imovel')), findsOneWidget);
      expect(find.byKey(const ValueKey('pergunta-p-gas')), findsOneWidget);

      // Ao trocar para Remoto, as duas somem e não bloqueiam o envio.
      await _tocar(t, find.byKey(const ValueKey('modalidade-remoto')));
      expect(find.byKey(const ValueKey('pergunta-p-imovel')), findsNothing);
      expect(find.byKey(const ValueKey('pergunta-p-gas')), findsNothing);
      expect(find.byKey(const ValueKey('pergunta-p-desc')), findsOneWidget);

      await t.enterText(
        find.descendant(
          of: find.byKey(const ValueKey('pergunta-p-desc')),
          matching: find.byType(TextField),
        ),
        'Revisar relatório mensal',
      );
      await t.pumpAndSettle();

      await _tocar(t, find.text('Enviar pedido'));
      expect(enviado, isNotNull);
      expect(enviado!.modalidade, Modalidade.remoto);
      expect(enviado!.respostas.containsKey('p-desc'), isTrue);
      expect(enviado!.respostas.containsKey('p-imovel'), isFalse);
      expect(enviado!.respostas.containsKey('p-gas'), isFalse);
    });
  });

  group('2. Profissional — Atendo remoto', () {
    testWidgets(
        'chave desligada: esconde opção e preserva atendeRemoto/atendePresencial do servidor',
        (t) async {
      ConfigPublica.atual = const ConfigPublica(remotoLigado: false);
      final servico = _CadastroFake(const DadosCadastroProfissional(
        nome: 'Carlos Almeida',
        sobre: 'Bio',
        categorias: {'Eletricista'},
        cidade: 'Belo Horizonte',
        raioKm: 0,
        dias: {'Seg'},
        periodos: {'Manhã'},
        portfolio: [],
        atendePresencial: false,
        atendeRemoto: true,
      ));
      await _abrir(t, CadastroProfissionalTela(servico: servico, edicao: true, aoConcluir: () {}));
      await _tocar(t, find.text('Área e horários'));
      expect(find.byKey(const ValueKey('opcao-atende-remoto')), findsNothing);
      await _tocar(t, find.text('Salvar alterações'));
      expect(servico.salvo, isNotNull);
      expect(servico.salvo!.atendePresencial, isFalse);
      expect(servico.salvo!.atendeRemoto, isTrue);
    });

    testWidgets('chave ligada: permite ligar Atendo remoto e bloqueia se desmarcar ambos',
        (t) async {
      ConfigPublica.atual = const ConfigPublica(remotoLigado: true);
      final servico = _CadastroFake(const DadosCadastroProfissional(
        nome: 'Carlos Almeida',
        sobre: 'Bio',
        categorias: {'Eletricista'},
        cidade: 'Belo Horizonte',
        raioKm: 0,
        dias: {'Seg'},
        periodos: {'Manhã'},
        portfolio: [],
      ));
      await _abrir(t, CadastroProfissionalTela(servico: servico, edicao: true, aoConcluir: () {}));
      await _tocar(t, find.text('Área e horários'));

      // Desmarca presencial sem marcar remoto -> bloqueia.
      await _tocar(t, find.byKey(const ValueKey('opcao-atende-presencial')));
      await _tocar(t, find.text('Salvar alterações'));
      expect(servico.salvo, isNull);
      expect(find.text('Escolha pelo menos uma forma de atendimento.'), findsOneWidget);

      // Liga remoto (só remoto) -> salva com atendePresencial=false, atendeRemoto=true.
      await _tocar(t, find.byKey(const ValueKey('opcao-atende-remoto')));
      await _tocar(t, find.text('Salvar alterações'));
      expect(servico.salvo, isNotNull);
      expect(servico.salvo!.atendePresencial, isFalse);
      expect(servico.salvo!.atendeRemoto, isTrue);
    });
  });

  group('3. Execução remota (Iniciar, Entregar e visualização da entrega)', () {
    test('cache offline descarta entrega_remota (texto e URLs assinadas)', () async {
      final memoria = CacheMemoria();
      final cache = CacheLeitura(memoria, usuarioId: () => 'u1');
      await cache.guardar('/v1/pedidos/p1', null, {
        'id': 'p1',
        'estado': 'em_confirmacao',
        'entrega_remota': {
          'entregue_em': '2026-12-07T14:00:00Z',
          'registro_entrega': 'Texto privado da entrega',
          'anexos': [
            {'id': 'mid-1', 'finalidade': 'depois', 'url': 'https://privado.invalid/assinada'},
          ],
        },
      });
      final guardado = memoria.itens.values.single;
      expect(guardado.contains('entrega_remota'), isFalse);
      expect(guardado.contains('Texto privado'), isFalse);
      expect(guardado.contains('privado.invalid'), isFalse);
      final lido = await cache.buscar('/v1/pedidos/p1', null);
      expect(lido.achou, isTrue);
      expect((lido.valor as Map)['entrega_remota'], isNull);
    });

    testWidgets(
        'pedido remoto antigo (remoto_sem_codigo ausente/false) mantém código mesmo com chave ligada',
        (t) async {
      ConfigPublica.atual = const ConfigPublica(remotoLigado: true);
      final api = ClienteApi(
        urlBase: 'https://api.teste',
        sessao: SessaoTrato()..entrar('token'),
        cliente: MockClient((r) async {
          if (r.url.path == '/v1/pedidos/p-antigo') {
            return _json({
              'id': 'p-antigo',
              'estado': 'agendado',
              'estado_nome': 'Agendado',
              'cliente_id': 'c1',
              'aberto_em': '2026-12-01T10:00:00Z',
              'modalidade': 'remoto',
              'titulo': 'Consultoria antiga',
              'codigo_inicio': '1234',
              'codigo_conclusao': '5678',
              'acoes_permitidas': const ['fazer_check_in'],
            });
          }
          if (r.url.path == '/v1/contratos/p-antigo/aditivos') return _json(const []);
          if (r.url.path == '/v1/pedidos/p-antigo/notas') return _json(const []);
          if (r.url.path == '/v1/pedidos/p-antigo/saldo') {
            return _json({
              'cliente_pagou_centavos': 10000,
              'retido_centavos': 10000,
              'a_liberar_centavos': 0,
              'liberado_centavos': 0,
            });
          }
          return _json({});
        }),
      );

      final pedido = await RepositorioPedidosApi(api).acompanhar('p-antigo');
      expect(pedido.codigoInicio, '1234');

      final checkIn = ServicoCheckInApi(
        api,
        pedidoId: 'p-antigo',
        captura: _CapturaAnexoFake(),
        remoto: true,
        remotoSemCodigo: false,
      );
      await _abrir(
        t,
        CheckInTela(servico: checkIn, tituloBarra: 'Pedido', remoto: true, remotoSemCodigo: false),
      );
      expect(find.text('Código de início'), findsOneWidget);

      final checkOut = ServicoCheckOutApi(checkIn, _CapturaAnexoFake());
      await _abrir(
        t,
        CheckOutTela(
          servico: checkOut,
          tituloBarra: 'Pedido',
          remoto: true,
          remotoSemCodigo: false,
        ),
      );
      expect(find.text('Código de conclusão'), findsOneWidget);
    });

    testWidgets('remoto_sem_codigo=true: Iniciar remoto envia prova vazia sem código/GPS/foto',
        (t) async {
      ConfigPublica.atual = const ConfigPublica(remotoLigado: true);
      Map<String, Object?>? corpoEnviado;
      var iniciou = false;
      final api = ClienteApi(
        urlBase: 'https://api.teste',
        sessao: SessaoTrato()..entrar('token'),
        cliente: MockClient((r) async {
          if (r.method == 'POST' && r.url.path == '/v1/pedidos/p1/acoes/fazer_check_in') {
            corpoEnviado = jsonDecode(r.body) as Map<String, Object?>;
            return _json({'estado': 'em_andamento'});
          }
          return http.Response('unexpected ${r.url.path}', 500);
        }),
      );
      final checkIn = ServicoCheckInApi(
        api,
        pedidoId: 'p1',
        captura: _CapturaAnexoFake(),
        remoto: true,
        remotoSemCodigo: true,
      );
      await _abrir(
        t,
        CheckInTela(
          servico: checkIn,
          tituloBarra: 'Pedido',
          remoto: true,
          remotoSemCodigo: true,
          aoIniciar: () => iniciou = true,
        ),
      );
      expect(find.text('Código de início'), findsNothing);
      await _tocar(t, find.text('Iniciar'));
      expect(iniciou, isTrue);
      expect(corpoEnviado, {'prova': const <String, Object?>{}});
    });

    testWidgets(
        'remoto_sem_codigo=true: Entregar remoto avisa sobre links, anexa PDF + foto e envia sem código',
        (t) async {
      ConfigPublica.atual = const ConfigPublica(remotoLigado: true);
      Map<String, Object?>? corpoUpload;
      Map<String, Object?>? corpoEnviado;
      var entregou = false;
      final clienteHttp = MockClient((r) async {
        if (r.method == 'POST' && r.url.path == '/v1/uploads') {
          corpoUpload = jsonDecode(r.body) as Map<String, Object?>;
          return _json({
            'upload_id': 'up-pdf-1',
            'url_envio': 'https://storage.teste/up-pdf-1',
          });
        }
        if (r.method == 'PUT' && r.url.toString() == 'https://storage.teste/up-pdf-1') {
          return http.Response('', 200);
        }
        if (r.method == 'POST' && r.url.path == '/v1/uploads/up-pdf-1/concluir') {
          return _json({'midia_id': 'mid-pdf-1'});
        }
        if (r.method == 'POST' && r.url.path == '/v1/pedidos/p1/acoes/fazer_check_out') {
          corpoEnviado = jsonDecode(r.body) as Map<String, Object?>;
          return _json({'estado': 'em_confirmacao', 'check_out_sem_codigo': true});
        }
        return http.Response('unexpected ${r.method} ${r.url}', 500);
      });
      final api = ClienteApi(
        urlBase: 'https://api.teste',
        sessao: SessaoTrato()..entrar('token'),
        cliente: clienteHttp,
      );
      final upload = ServicoUploadApi(api, cliente: clienteHttp);
      final captura = _CapturaAnexoFake();
      final checkOut = ServicoCheckOutApi(
        ServicoCheckInApi(
          api,
          pedidoId: 'p1',
          captura: captura,
          upload: upload,
          remoto: true,
          remotoSemCodigo: true,
        ),
        captura,
        escolherArquivo: () async => (
          nome: 'relatorio.pdf',
          arquivo: ArquivoCapturado(
            bytes: Uint8List.fromList('%PDF-1.4\n'.codeUnits),
            sha256: 'abc123def4567890',
            capturadaEm: DateTime.utc(2026, 12, 7, 10, 0),
            mime: 'application/pdf',
          ),
        ),
      );
      await _abrir(
        t,
        CheckOutTela(
          servico: checkOut,
          tituloBarra: 'Pedido',
          remoto: true,
          remotoSemCodigo: true,
          aoConcluirSemCodigo: () => entregou = true,
        ),
      );
      expect(find.text('Código de conclusão'), findsNothing);
      expect(find.byKey(const ValueKey('aviso-links-entrega')), findsOneWidget);
      await t.enterText(
        find.byKey(const ValueKey('campo-registro-entrega')),
        'Material finalizado e enviado.',
      );
      await t.pumpAndSettle();
      await _tocar(t, find.byKey(const ValueKey('botao-anexar-arquivo')));
      expect(find.text('relatorio.pdf'), findsOneWidget);
      expect(corpoUpload?['destino'], 'depois');
      expect(corpoUpload?['content_type'], 'application/pdf');
      expect((corpoUpload?['nome_arquivo'] as String).endsWith('.pdf'), isTrue);

      await _tocar(t, find.byKey(const ValueKey('botao-anexar-entrega')));
      expect(find.text('Foto 2'), findsOneWidget);

      await _tocar(t, find.text('Entregar'));
      expect(entregou, isTrue);
      expect(corpoEnviado, {
        'prova': {
          'anexos': ['mid-pdf-1', 'mid-1'],
          'registro_entrega': 'Material finalizado e enviado.',
        },
      });
    });

    testWidgets('cliente vê entrega_remota (texto, imagem e PDF abrível) e botão Confirmar serviço',
        (t) async {
      ConfigPublica.atual = const ConfigPublica(remotoLigado: true);
      Uri? pdfAberto;
      final abrirOriginal = abrirLink;
      abrirLink = (uri) async {
        pdfAberto = uri;
        return true;
      };
      addTearDown(() => abrirLink = abrirOriginal);

      final api = ClienteApi(
        urlBase: 'https://api.teste',
        sessao: SessaoTrato()..entrar('token'),
        cliente: MockClient((r) async {
          if (r.url.path == '/v1/pedidos/p1') {
            return _json({
              'id': 'p1',
              'estado': 'em_confirmacao',
              'estado_nome': 'Aguardando confirmação',
              'cliente_id': 'c1',
              'aberto_em': '2026-12-06T10:00:00Z',
              'modalidade': 'remoto',
              'remoto_sem_codigo': true,
              'titulo': 'Consultoria',
              'codigo_inicio': '1234',
              'codigo_conclusao': '5678',
              'acoes_permitidas': const ['confirmar_conclusao'],
              'entrega_remota': {
                'entregue_em': '2026-12-07T14:00:00Z',
                'registro_entrega': 'Planilha revisada e disponibilizada.',
                'anexos': [
                  {
                    'id': 'mid-entrega-1',
                    'finalidade': 'depois',
                    'url': 'https://exemplo.invalid/arquivo.png',
                    'expira_em_segundos': 300,
                  },
                  {
                    'id': 'mid-pdf-1',
                    'finalidade': 'checkout',
                    'content_type': 'application/pdf',
                    'nome_arquivo': 'relatorio.pdf',
                    'url': 'https://exemplo.invalid/relatorio.pdf',
                    'expira_em_segundos': 300,
                  },
                ],
              },
            });
          }
          if (r.url.path == '/v1/contratos/p1/aditivos') return _json(const []);
          if (r.url.path == '/v1/pedidos/p1/notas') return _json(const []);
          if (r.url.path == '/v1/pedidos/p1/saldo') {
            return _json({
              'cliente_pagou_centavos': 10000,
              'retido_centavos': 10000,
              'a_liberar_centavos': 0,
              'liberado_centavos': 0,
            });
          }
          return _json({});
        }),
      );

      final pedido = await RepositorioPedidosApi(api).acompanhar('p1');
      expect(pedido.codigoInicio, isNull);
      expect(pedido.codigoConclusao, isNull);
      expect(pedido.entregaRemota, isNotNull);
      expect(pedido.entregaRemota!.anexos, hasLength(2));
      expect(pedido.entregaRemota!.anexos[1].ehPdf, isTrue);

      await _abrir(
        t,
        PedidoExecucaoTela(
          pedido: pedido,
          aoVerConclusao: () {},
        ),
      );
      expect(find.byKey(const ValueKey('cartao-entrega-remota')), findsOneWidget);
      expect(find.text('Entrega do serviço'), findsOneWidget);
      expect(find.text('Planilha revisada e disponibilizada.'), findsOneWidget);
      expect(find.text('Anexos (2)'), findsOneWidget);
      expect(find.text('Confirmar serviço'), findsOneWidget);

      await _tocar(t, find.byKey(const ValueKey('anexo-pdf-mid-pdf-1')));
      expect(pdfAberto, Uri.parse('https://exemplo.invalid/relatorio.pdf'));
    });

    testWidgets('PDF só abre link https e recarrega o pedido quando o link vencer', (t) async {
      Uri? aberto;
      final abrirOriginal = abrirLink;
      abrirLink = (uri) async {
        aberto = uri;
        return true;
      };
      addTearDown(() => abrirLink = abrirOriginal);

      var recarregou = 0;
      final pedido = PedidoEmExecucao(
        numero: '#P1',
        titulo: 'Consultoria',
        etapas: const [],
        fotos: const [],
        estadoApi: 'em_confirmacao',
        remoto: true,
        entregaRemota: EntregaRemota(
          registroEntrega: 'Entregue',
          anexos: [
            const AnexoEntregaRemota(
              id: 'pdf-http',
              finalidade: 'depois',
              contentType: 'application/pdf',
              nomeArquivo: 'inseguro.pdf',
              url: 'http://exemplo.invalid/inseguro.pdf',
            ),
            AnexoEntregaRemota(
              id: 'pdf-vencido',
              finalidade: 'depois',
              contentType: 'application/pdf',
              nomeArquivo: 'vencido.pdf',
              url: 'https://exemplo.invalid/vencido.pdf',
              expiraEmSegundos: 300,
              obtidoEm: DateTime.now().subtract(const Duration(minutes: 10)),
            ),
          ],
        ),
      );

      await _abrir(
        t,
        AtualizadorTela(
          recarregar: () async => recarregou++,
          child: PedidoExecucaoTela(pedido: pedido),
        ),
      );

      // Link http (não https) não abre.
      await _tocar(t, find.byKey(const ValueKey('anexo-pdf-pdf-http')));
      expect(aberto, isNull);
      expect(recarregou, 0);

      // Link https vencido não abre e recarrega o pedido.
      await _tocar(t, find.byKey(const ValueKey('anexo-pdf-pdf-vencido')));
      expect(aberto, isNull);
      expect(recarregou, 1);
    });
  });
}
