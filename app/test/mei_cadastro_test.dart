import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:trato/dados/cliente_api.dart';
import 'package:trato/dados/erros.dart';
import 'package:trato/dados/servicos_api.dart';
import 'package:trato/dados/sessao.dart';
import 'package:trato/telas/profissional_cadastro/cadastro.dart';
import 'package:trato/telas/profissional_cadastro/cadastro_profissional_tela.dart';
import 'package:trato/telas/profissional_mei/mei.dart';
import 'package:trato/telas/verificacao/verificacao.dart';
import 'package:trato/telas/verificacao/verificacao_tela.dart';
import 'package:trato/tema/tema.dart';

import 'apoio/exemplos/telas/verificacao/verificacao_fake.dart';
import 'apoio/fontes.dart';

const _cnpjValido = '11222333000181';
const _campo = Key('campo-cnpj-cadastro');

class _Cadastro implements ServicoCadastroProfissional {
  _Cadastro({this.erro});
  final Object? erro;
  final salvos = <DadosCadastroProfissional>[];

  @override
  Future<OpcoesCadastro> carregarOpcoes() async => opcoesCadastroPadrao;

  @override
  Future<DadosCadastroProfissional?> carregarAtual() async => null;

  @override
  Future<void> salvar(DadosCadastroProfissional dados) async {
    if (erro != null) throw erro!;
    salvos.add(dados);
  }
}

class _Mei implements ServicoMei {
  _Mei(this.status);
  final StatusMei status;

  @override
  Future<DadosMei> carregar() async => DadosMei(status: status);

  @override
  Future<DadosMei> validar(String cnpjSoDigitos) => throw UnimplementedError();
}

Future<void> _abrir(WidgetTester t, Widget tela) async {
  t.view.physicalSize = const Size(390, 844);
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

/// Passos 2 a 4 até "Salvar cadastro" (o passo 1 já foi preenchido).
Future<void> _ate4(WidgetTester t) async {
  await _tocar(t, find.text('Continuar'));
  await _tocar(t, find.text('Eletricista'));
  await _tocar(t, find.text('Continuar'));
  await _tocar(t, find.text('Belo Horizonte'));
  await _tocar(t, find.text('Seg'));
  await _tocar(t, find.text('Manhã'));
  await _tocar(t, find.text('Continuar'));
}

void main() {
  setUpAll(carregarFontesTrato);

  group('Cadastro: CNPJ (MEI) obrigatório', () {
    testWidgets('sem CNPJ não avança e mostra o motivo; o texto explica o MEI ativo', (t) async {
      await _abrir(t, CadastroProfissionalTela(servico: _Cadastro()));
      expect(find.text('CNPJ (MEI)'), findsOneWidget);
      expect(find.textContaining('só é aprovado com MEI ativo'), findsOneWidget);

      await t.enterText(find.byType(TextField).first, 'Carlos Almeida');
      await _tocar(t, find.text('Continuar'));
      expect(find.text('Informe o CNPJ do seu MEI.'), findsOneWidget);
      expect(find.text('1 de 4'), findsOneWidget);
    });

    testWidgets('máscara enquanto digita e aviso de CNPJ que não parece certo', (t) async {
      await _abrir(t, CadastroProfissionalTela(servico: _Cadastro()));
      await t.enterText(find.byType(TextField).first, 'Carlos Almeida');
      await t.enterText(find.byKey(_campo), '11222333000182');
      expect(find.text('11.222.333/0001-82'), findsOneWidget);
      await _tocar(t, find.text('Continuar'));
      expect(find.textContaining('não parece certo'), findsOneWidget);
      expect(find.text('1 de 4'), findsOneWidget);
    });

    testWidgets('CNPJ certo segue e vai só com dígitos para o serviço', (t) async {
      final servico = _Cadastro();
      await _abrir(t, CadastroProfissionalTela(servico: servico, aoConcluir: () {}));
      await t.enterText(find.byType(TextField).first, 'Carlos Almeida');
      await t.enterText(find.byKey(_campo), _cnpjValido);
      expect(find.text('11.222.333/0001-81'), findsOneWidget);
      await _ate4(t);
      await _tocar(t, find.text('Pular por enquanto'));
      expect(servico.salvos.single.cnpj, _cnpjValido);
    });

    testWidgets('422 do servidor sobre o CNPJ aparece junto do campo, no primeiro passo',
        (t) async {
      const msg = 'CNPJ inválido ou sem MEI ativo.';
      final servico = _Cadastro(erro: const ErroTrato(TipoErro.recusado, msg, codigoHttp: 422));
      await _abrir(t, CadastroProfissionalTela(servico: servico, aoConcluir: () {}));
      await t.enterText(find.byType(TextField).first, 'Carlos Almeida');
      await t.enterText(find.byKey(_campo), _cnpjValido);
      await _ate4(t);
      await _tocar(t, find.text('Pular por enquanto'));
      expect(find.text('1 de 4'), findsOneWidget);
      expect(find.text(msg), findsOneWidget);
      // Corrigir o campo apaga o erro antigo.
      await t.enterText(find.byKey(_campo), '11222333000191');
      await t.pump();
      expect(find.text(msg), findsNothing);
    });
  });

  group('Cadastro na API: CNPJ no corpo e rota da edição', () {
    // Devolve o servico e o registro de chamadas "METODO caminho" com o corpo enviado.
    (ServicoCadastroProfissionalApi, List<(String, Map<String, dynamic>?)>) montar() {
      final chamadas = <(String, Map<String, dynamic>?)>[];
      final api = ClienteApi(
        urlBase: 'https://api.teste',
        sessao: SessaoTrato()..entrar('valor-de-teste'),
        cliente: MockClient((req) async {
          chamadas.add((
            '${req.method} ${req.url.path}',
            req.body.isEmpty ? null : jsonDecode(req.body) as Map<String, dynamic>,
          ));
          final corpo = switch (req.url.path) {
            '/v1/catalogo/categorias' => [
                {'id': 'c1', 'nome': 'Eletricista'},
              ],
            '/v1/catalogo/cidades' => [
                {'id': 'bh', 'nome': 'Belo Horizonte'},
              ],
            _ => <String, Object>{},
          };
          return http.Response.bytes(
            utf8.encode(jsonEncode(corpo)),
            200,
            headers: const {'content-type': 'application/json; charset=utf-8'},
          );
        }),
      );
      return (ServicoCadastroProfissionalApi(api), chamadas);
    }

    DadosCadastroProfissional dados({String cnpj = '', String nome = ''}) =>
        DadosCadastroProfissional(
          nome: nome,
          cnpj: cnpj,
          sobre: 'Elétrica',
          categorias: const {'Eletricista'},
          cidade: 'Belo Horizonte',
          raioKm: 0,
          dias: const {'Seg'},
          periodos: const {'Manhã'},
          portfolio: const [],
        );

    test('cadastro novo: POST com só os dígitos do CNPJ', () async {
      final (servico, chamadas) = montar();
      await servico.carregarOpcoes();
      await servico.salvar(dados(cnpj: '11.222.333/0001-81'));
      final posts = chamadas.where((c) => c.$1 == 'POST /v1/profissional/cadastro').toList();
      expect(posts, hasLength(1));
      expect(posts.single.$2!['cnpj'], _cnpjValido);
      expect(chamadas.any((c) => c.$1 == 'PATCH /v1/profissional/perfil'), isFalse);
    });

    test('edição (sem CNPJ): PATCH /perfil direto, nunca POST /cadastro', () async {
      final (servico, chamadas) = montar();
      await servico.carregarOpcoes();
      await servico.salvar(dados(nome: 'Ana Souza'));
      expect(chamadas.any((c) => c.$1 == 'POST /v1/profissional/cadastro'), isFalse);
      final patch = chamadas.singleWhere((c) => c.$1 == 'PATCH /v1/profissional/perfil');
      expect(patch.$2!.containsKey('cnpj'), isFalse);
      expect(patch.$2!['bio'], 'Elétrica');
      expect(chamadas.any((c) => c.$1 == 'PATCH /v1/me'), isTrue);
    });
  });

  group('Verificação em análise: aviso de MEI', () {
    const emAnalise = SituacaoVerificacao(status: StatusVerificacao.emAnalise);

    for (final status in [StatusMei.pendente, StatusMei.invalido]) {
      testWidgets('MEI $status mostra o aviso e abre a tela do CNPJ', (t) async {
        var abriu = false;
        await _abrir(
          t,
          VerificacaoTela(
            servico: ServicoVerificacaoFake(situacao: emAnalise),
            servicoMei: _Mei(status),
            aoAbrirMei: () => abriu = true,
          ),
        );
        expect(find.byKey(const Key('aviso-mei-verificacao')), findsOneWidget);
        expect(find.textContaining('só é aprovado com MEI ativo'), findsOneWidget);
        await _tocar(t, find.text('Conferir meu CNPJ'));
        expect(abriu, isTrue);
      });
    }

    testWidgets('MEI válido ou sem serviço: sem aviso', (t) async {
      await _abrir(
        t,
        VerificacaoTela(
          servico: ServicoVerificacaoFake(situacao: emAnalise),
          servicoMei: _Mei(StatusMei.valido),
          aoAbrirMei: () {},
        ),
      );
      expect(find.byKey(const Key('aviso-mei-verificacao')), findsNothing);
    });
  });
}
