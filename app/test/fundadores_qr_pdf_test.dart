import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:trato/componentes/componentes.dart';
import 'package:trato/dados/cliente_api.dart';
import 'package:trato/dados/repositorios_catalogo.dart';
import 'package:trato/dados/repositorios_catalogo_api.dart';
import 'package:trato/dados/sessao.dart';
import 'package:trato/telas/busca/busca_profissionais_tela.dart';
import 'package:trato/telas/busca/modelos.dart';
import 'package:trato/telas/cliente/modelos.dart';
import 'package:trato/telas/cliente/perfil_profissional_tela.dart';
import 'package:trato/telas/indicacoes/indique_e_ganhe_tela.dart';
import 'package:trato/telas/indicacoes/servico_fake.dart';
import 'package:trato/telas/perfil_publico/meu_link_qr_tela.dart';
import 'package:trato/telas/perfil_publico/perfil_publico.dart';
import 'package:trato/telas/perfil_publico/perfil_publico_tela.dart';
import 'package:trato/telas/profissional/detalhe_orcamento_enviado_tela.dart';
import 'package:trato/telas/profissional/orcamento_pdf.dart';
import 'package:trato/telas/profissional_inicio/modelos.dart';
import 'package:trato/tema/tema.dart';

Widget _envolver(Widget tela) => MaterialApp(theme: TemaTrato.claro, home: tela);

http.Response _json(Object corpo) => http.Response(
      jsonEncode(corpo),
      200,
      headers: {'content-type': 'application/json; charset=utf-8'},
    );

class _ServicoPerfilPublicoFake implements ServicoPerfilPublico {
  _ServicoPerfilPublicoFake(this._perfil);

  final PerfilPublico _perfil;

  @override
  Future<PerfilPublico> carregarPerfil() async => _perfil;

  @override
  Future<List<Avaliacao>> carregarAvaliacoes() async => _perfil.ultimasAvaliacoes;

  @override
  Future<bool> temPerfilProfissional() async => true;
}

class _ServicoBuscaFake implements ServicoBusca {
  _ServicoBuscaFake(this._resultados);

  final List<Profissional> _resultados;

  @override
  Future<List<Profissional>> buscar(String termo, {bool disponivelAgora = false}) async =>
      _resultados;
}

void main() {
  group('Selo Fundador', () {
    test('RepositorioCatalogoApi lê fundador=true e usa false quando ausente', () async {
      final cliente = MockClient((req) async {
        if (req.url.path == '/v1/catalogo/categorias') {
          return _json([
            {'id': 'cat-1', 'nome': 'Eletricista', 'slug': 'eletricista'},
          ]);
        }
        if (req.url.path == '/v1/profissionais') {
          return _json({
            'itens': [
              {
                'id': 'p-1',
                'nome': 'João Fundador',
                'nivel_verificacao': 'verificado',
                'categorias': ['cat-1'],
                'fundador': true,
              },
              {
                'id': 'p-2',
                'nome': 'Maria Comum',
                'nivel_verificacao': 'verificado',
                'categorias': ['cat-1'],
              },
            ],
          });
        }
        if (req.url.path == '/v1/profissionais/p-1') {
          return _json({
            'id': 'p-1',
            'nome': 'João Fundador',
            'nivel_verificacao': 'verificado',
            'categorias': ['cat-1'],
            'fundador': true,
            'avaliacoes': [],
          });
        }
        return http.Response('not found', 404);
      });

      final api = ClienteApi(
        urlBase: 'https://api.trato.test',
        sessao: SessaoTrato()..entrar('tok'),
        cliente: cliente,
      );
      final repo = RepositorioCatalogoApi(api);

      final lista = await repo.profissionais('cat-1', const FiltroProfissionais());
      expect(lista, hasLength(2));
      expect(lista[0].fundador, isTrue);
      expect(lista[1].fundador, isFalse);

      final detalhe = await repo.perfil('p-1');
      expect(detalhe.fundador, isTrue);
    });

    testWidgets('BuscaProfissionaisTela exibe badge Fundador no card do resultado', (tester) async {
      await tester.pumpWidget(
        _envolver(
          BuscaProfissionaisTela(
            sugestoes: const [CategoriaServico('Eletricista', Icons.bolt, id: 'cat-1')],
            servico: _ServicoBuscaFake(const [
              Profissional(
                id: 'p-1',
                nome: 'João Fundador',
                iniciais: 'JF',
                verificacao: 'Identidade conferida',
                especialidade: 'Eletricista',
                servicosConcluidos: 10,
                nota: 4.9,
                distanciaKm: 1.5,
                fundador: true,
              ),
              Profissional(
                id: 'p-2',
                nome: 'Maria Comum',
                iniciais: 'MC',
                verificacao: 'Identidade conferida',
                especialidade: 'Eletricista',
                servicosConcluidos: 5,
                nota: 4.8,
                distanciaKm: 2.0,
              ),
            ]),
            termoInicial: 'eletricista',
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(SeloFundador), findsOneWidget);
      expect(find.text('Fundador'), findsOneWidget);
    });

    testWidgets('PerfilProfissionalTela exibe badge Fundador apenas quando fundador=true',
        (tester) async {
      Profissional montar(bool fundador) => Profissional(
            id: 'p-1',
            nome: 'João Fundador',
            iniciais: 'JF',
            verificacao: 'Identidade conferida',
            especialidade: 'Eletricista',
            servicosConcluidos: 10,
            nota: 4.9,
            distanciaKm: 0,
            fundador: fundador,
            detalhe: const DetalhePerfil(
              noTratoDesde: 2025,
              totalAvaliacoes: 10,
              taxaConclusao: 100,
              verificacoes: ['Identidade conferida'],
              avaliacoes: [],
            ),
          );

      await tester.pumpWidget(_envolver(PerfilProfissionalTela(profissional: montar(true))));
      await tester.pumpAndSettle();
      expect(find.byType(SeloFundador), findsOneWidget);

      await tester.pumpWidget(_envolver(PerfilProfissionalTela(profissional: montar(false))));
      await tester.pumpAndSettle();
      expect(find.byType(SeloFundador), findsNothing);
    });

    testWidgets('PerfilPublicoTela exibe badge Fundador e card Meu link e QR Code', (tester) async {
      PerfilPublico? aberto;
      final servico = _ServicoPerfilPublicoFake(
        const PerfilPublico(
          id: 'pro-42',
          fundador: true,
          nome: 'João Fundador',
          iniciais: 'JF',
          categoria: 'Eletricista',
          verificacao: 'Identidade conferida',
          noTratoDesde: 2025,
          nota: 4.9,
          totalAvaliacoes: 10,
          servicosConcluidos: 10,
          sobre: 'Atendimento rápido.',
          cidade: 'Divinópolis/MG',
          fotosPortfolio: 0,
          ultimasAvaliacoes: [],
        ),
      );

      await tester.pumpWidget(
        _envolver(
          PerfilPublicoTela(
            servico: servico,
            aoAbrirMeuLinkQr: (p) => aberto = p,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(SeloFundador), findsOneWidget);
      final cardQr = find.byKey(const Key('abrir-meu-link-qr'));
      expect(cardQr, findsOneWidget);
      await tester.ensureVisible(cardQr);
      await tester.tap(cardQr);
      await tester.pumpAndSettle();
      expect(aberto?.id, 'pro-42');
    });
  });

  group('Meu link e QR Code', () {
    testWidgets('exibe URL pública, QR Code, Copiar link e Compartilhar', (tester) async {
      tester.view.physicalSize = const Size(800, 1200);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      String? copiado;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') {
          copiado = (call.arguments as Map)['text'] as String?;
        }
        return null;
      });
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(SystemChannels.platform, null),
      );

      String? compartilhado;
      await tester.pumpWidget(
        _envolver(
          MeuLinkQrTela(
            profissionalId: 'pro-123',
            nome: 'Carlos Eletricista',
            categoria: 'Eletricista',
            fundador: true,
            compartilhar: (texto) async => compartilhado = texto,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Meu link e QR Code'), findsOneWidget);
      expect(find.text('https://trato.app.br/p/pro-123'), findsOneWidget);
      expect(find.byKey(const ValueKey('qr-code-perfil')), findsOneWidget);
      expect(find.byType(SeloFundador), findsOneWidget);

      await tester.tap(find.text('Compartilhar'));
      await tester.pumpAndSettle();
      expect(compartilhado, contains('https://trato.app.br/p/pro-123'));

      await tester.tap(find.text('Copiar link'));
      await tester.pumpAndSettle();
      expect(copiado, 'https://trato.app.br/p/pro-123');
      expect(find.text('Link copiado!'), findsOneWidget);
    });
  });

  group('Orçamento em PDF', () {
    final detalhe = DetalheOrcamentoEnviado(
      orcamentoId: 'orc-99',
      pedidoId: 'ped-1',
      tituloPedido: 'Instalação de chuveiro 220V',
      versao: 1,
      situacao: 'enviado',
      valorCentavos: 25000,
      prazoExecucaoDias: 1,
      garantiaDias: 90,
      horasDeslocamento: '0,5',
      horasTrabalhadas: '2,0',
      validoAte: DateTime.utc(2026, 12, 20),
      foraDoEscopo: 'Fiação até o quadro geral.',
      observacoes: 'Material incluso.',
      itens: const [
        ItemOrcamentoEnviado(
          tipo: 'servico',
          descricao: 'Mão de obra',
          quantidade: '2 h',
          valorUnitarioCentavos: 10000,
          totalCentavos: 20000,
        ),
        ItemOrcamentoEnviado(
          tipo: 'material',
          descricao: 'Conector porcelana',
          quantidade: '2 un',
          valorUnitarioCentavos: 2500,
          totalCentavos: 5000,
        ),
      ],
    );

    test('gerarPdfOrcamento produz bytes PDF válidos com Fundador e QR Code', () async {
      final bytes = await gerarPdfOrcamento(
        detalhe: detalhe,
        nomeProfissional: 'Carlos Silva',
        profissionalId: 'pro-123',
        fundador: true,
      );

      expect(bytes, isNotEmpty);
      expect(ascii.decode(bytes.sublist(0, 5)), '%PDF-');
    });

    test('gerarPdfOrcamento funciona sem profissionalId e sem selo Fundador', () async {
      final bytes = await gerarPdfOrcamento(
        detalhe: detalhe,
        nomeProfissional: '',
      );

      expect(bytes, isNotEmpty);
      expect(ascii.decode(bytes.sublist(0, 5)), '%PDF-');
    });

    testWidgets('DetalheOrcamentoEnviadoTela exibe botão Exportar PDF e dispara callback',
        (tester) async {
      var exportou = false;
      await tester.pumpWidget(
        _envolver(
          DetalheOrcamentoEnviadoTela(
            detalhe: detalhe,
            aoExportarPdf: () async => exportou = true,
          ),
        ),
      );
      await tester.pumpAndSettle();

      final btn = find.byKey(const ValueKey('botao-exportar-pdf'));
      expect(btn, findsOneWidget);
      await tester.ensureVisible(btn);
      await tester.tap(btn);
      await tester.pumpAndSettle();
      expect(exportou, isTrue);
    });
  });

  group('Indique e ganhe — copy de 7 dias de destaque', () {
    testWidgets('exibe 7 dias de destaque na busca quando ehProfissional=true', (tester) async {
      await tester.pumpWidget(
        _envolver(
          IndiqueEGanheTela(
            servico: ServicoIndicacoesFake(),
            ehProfissional: true,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.textContaining('7 dias de destaque na busca'), findsOneWidget);
    });

    testWidgets('mantém copy do cliente quando ehProfissional=false', (tester) async {
      await tester.pumpWidget(
        _envolver(
          IndiqueEGanheTela(
            servico: ServicoIndicacoesFake(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.textContaining('7 dias de destaque na busca'), findsNothing);
      expect(find.textContaining('Convide amigos para o Trato'), findsOneWidget);
    });
  });
}
