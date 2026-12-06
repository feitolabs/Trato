// APP-219-TRAVA: com texto de portfólio removido em vigor, o servidor recusa texto novo (409
// `texto_portfolio_travado`) ou não consegue conferir (503 `indisponivel`). Nada é salvo.
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:trato/dados/cliente_api.dart';
import 'package:trato/dados/erros.dart';
import 'package:trato/dados/servicos_api.dart';
import 'package:trato/dados/sessao.dart';
import 'package:trato/tema/tema.dart';
import 'package:trato/telas/profissional_cadastro/cadastro.dart';
import 'package:trato/telas/profissional_cadastro/cadastro_profissional_tela.dart';

import 'apoio/fontes.dart';

const _travado = 'Um texto do seu portfólio foi removido pela equipe. Enquanto a remoção valer, '
    'você pode apagar, reordenar e adicionar fotos, mas não criar nem alterar textos. Veja o '
    'aviso nas suas medidas, onde também dá para contestar. Nada foi salvo.';
const _semConferir = 'Não foi possível conferir o portfólio agora. Nada foi salvo; tente de novo.';

const (int, Object) _ok = (200, <String, Object?>{});
const (int, Object) _recusaTrava = (409, {'codigo': 'texto_portfolio_travado', 'detail': _travado});
const (int, Object) _recusaConferir = (503, {'codigo': 'indisponivel', 'detail': _semConferir});
const (int, Object) _jaTem = (409, {'detail': 'Você já tem cadastro de profissional.'});

class _Servidor {
  (int, Object) cadastro = _ok;
  (int, Object) perfil = _ok;

  /// Só os envios, na ordem: "MÉTODO caminho".
  final envios = <String>[];
  final corpos = <Map<String, dynamic>>[];

  late final api = ClienteApi(
    urlBase: 'https://api.teste',
    sessao: SessaoTrato()..entrar('t'),
    cliente: MockClient((r) async {
      final caminho = r.url.path;
      if (r.method != 'GET') {
        envios.add('${r.method} $caminho');
        corpos.add(jsonDecode(r.body) as Map<String, dynamic>);
      }
      final (int, Object) resposta = switch ((r.method, caminho)) {
        ('GET', '/v1/catalogo/categorias') => (
            200,
            [
              {'id': 'c1', 'nome': 'Eletricista'}
            ]
          ),
        ('GET', '/v1/catalogo/cidades') => (
            200,
            [
              {'id': 'x1', 'nome': 'Belo Horizonte'}
            ]
          ),
        ('GET', '/v1/profissional/perfil') => (
            200,
            {
              'usuario_id': 'u1',
              'bio': 'Texto antigo',
              'categorias': ['c1'],
              'regioes': [
                {'cidade_id': 'x1'}
              ],
              'disponibilidade': [
                {'dia_semana': 0, 'inicio': '08:00', 'fim': '12:00'}
              ],
              'portfolio': <Object>[],
            }
          ),
        ('POST', '/v1/profissional/cadastro') => cadastro,
        ('PATCH', '/v1/profissional/perfil') => perfil,
        ('PATCH', '/v1/me') => _ok,
        _ => (404, {'detail': 'não'}),
      };
      return http.Response.bytes(utf8.encode(jsonEncode(resposta.$2)), resposta.$1,
          headers: const {'content-type': 'application/json'});
    }),
  );
}

const _post = 'POST /v1/profissional/cadastro';
const _patch = 'PATCH /v1/profissional/perfil';
const _me = 'PATCH /v1/me';

Future<ServicoCadastroProfissionalApi> _servico(_Servidor s) async {
  final servico = ServicoCadastroProfissionalApi(s.api);
  await servico.carregarOpcoes();
  return servico;
}

const _dados = DadosCadastroProfissional(
  nome: 'Mariana Alves',
  cnpj: '11222333000181',
  sobre: 'Texto novo',
  categorias: {'Eletricista'},
  cidade: 'Belo Horizonte',
  raioKm: 0,
  dias: {'Seg'},
  periodos: {'Manhã'},
  portfolio: ['[Foto:bbb]', '[Foto:aaa]'],
);

Matcher _erro(String mensagem, int http, String codigo) => throwsA(isA<ErroTrato>()
    .having((e) => e.mensagem, 'mensagem', mensagem)
    .having((e) => e.codigoHttp, 'codigoHttp', http)
    .having((e) => e.codigo, 'codigo', codigo));

void main() {
  setUpAll(carregarFontesTrato);

  group('envio', () {
    const bio = 'Sua biografia foi removida por violação de direito. Nada foi salvo.';
    for (final noCadastro in [true, false]) {
      test('bio_travada ${noCadastro ? 'no cadastro' : 'ao editar'}: mostra o detail', () async {
        const recusa = (409, {'codigo': 'bio_travada', 'detail': bio});
        final s = _Servidor()
          ..cadastro = noCadastro ? recusa : _jaTem
          ..perfil = recusa;
        await expectLater((await _servico(s)).salvar(_dados), _erro(bio, 409, 'bio_travada'));
        expect(s.envios, noCadastro ? [_post] : [_post, _patch]);
      });
    }

    test('cadastro: 409 da trava não vira PATCH e o nome não é salvo', () async {
      final s = _Servidor()..cadastro = _recusaTrava;
      await expectLater(
        (await _servico(s)).salvar(_dados),
        _erro(_travado, 409, 'texto_portfolio_travado'),
      );
      expect(s.envios, [_post]);
    });

    test('quem já tem cadastro: 409 sem codigo segue para o PATCH; trava no PATCH', () async {
      final s = _Servidor()
        ..cadastro = _jaTem
        ..perfil = _recusaTrava;
      await expectLater(
        (await _servico(s)).salvar(_dados),
        _erro(_travado, 409, 'texto_portfolio_travado'),
      );
      expect(s.envios, [_post, _patch]);
    });

    test('503 no cadastro e no PATCH: "tente de novo", sem salvar o nome', () async {
      final noCadastro = _Servidor()..cadastro = _recusaConferir;
      await expectLater(
        (await _servico(noCadastro)).salvar(_dados),
        _erro(_semConferir, 503, 'indisponivel'),
      );
      expect(noCadastro.envios, [_post]);

      final noPatch = _Servidor()
        ..cadastro = _jaTem
        ..perfil = _recusaConferir;
      await expectLater(
        (await _servico(noPatch)).salvar(_dados),
        _erro(_semConferir, 503, 'indisponivel'),
      );
      expect(noPatch.envios, [_post, _patch]);
    });

    test('aceito: fotos na ordem escolhida, "Trabalho N" e [Foto:id]; nome por último', () async {
      final s = _Servidor()..cadastro = _jaTem;
      await (await _servico(s)).salvar(_dados);
      expect(s.envios, [_post, _patch, _me]);
      expect(s.corpos[1]['portfolio'], [
        {'titulo': 'Trabalho 1', 'descricao': '[Foto:bbb]'},
        {'titulo': 'Trabalho 2', 'descricao': '[Foto:aaa]'},
      ]);
    });
  });

  for (final (nome, recusa, mensagem) in [
    ('409 da trava', _recusaTrava, _travado),
    ('503 sem conferir', _recusaConferir, _semConferir),
  ]) {
    testWidgets('tela: $nome mostra o detail, guarda o digitado e deixa tentar de novo', (t) async {
      t.view.physicalSize = const Size(320, 568);
      t.view.devicePixelRatio = 1;
      t.platformDispatcher.textScaleFactorTestValue = 1.3;
      addTearDown(t.view.reset);
      addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
      final s = _Servidor()
        ..cadastro = _jaTem
        ..perfil = recusa;
      var concluiu = 0;
      await t.pumpWidget(MaterialApp(
        theme: TemaTrato.claro,
        home: CadastroProfissionalTela(
          edicao: true,
          nomeInicial: 'Mariana Alves',
          servico: ServicoCadastroProfissionalApi(s.api),
          aoConcluir: () => concluiu++,
        ),
      ));
      await t.pumpAndSettle();

      Future<void> tocar(Finder alvo) async {
        await t.ensureVisible(alvo);
        await t.pumpAndSettle();
        await t.tap(alvo);
        await t.pumpAndSettle();
      }

      await tocar(find.text('Dados básicos'));
      const digitado = 'Faço instalações há dez anos';
      final sobre = find.widgetWithText(TextField, 'Texto antigo');
      await t.ensureVisible(sobre);
      await t.enterText(sobre, digitado);
      await t.pumpAndSettle();
      await tocar(find.text('Salvar alterações'));

      expect(
        find.descendant(
            of: find.byKey(const Key('erro-envio-cadastro')), matching: find.text(mensagem)),
        findsOneWidget,
      );
      expect(find.text(digitado), findsOneWidget);
      expect(concluiu, 0);
      // Edição pela tela: vai direto para o PATCH, sem POST /cadastro (que exige CNPJ).
      expect(s.envios, [_patch]);
      expect(t.takeException(), isNull);

      // A remoção deixou de valer (ou o servidor voltou): o mesmo texto é enviado.
      s.perfil = _ok;
      await tocar(find.text('Salvar alterações'));
      expect(concluiu, 1);
      expect(s.corpos[s.corpos.length - 2]['bio'], digitado);
      expect(find.byKey(const Key('erro-envio-cadastro')), findsNothing);
      expect(t.takeException(), isNull);
    });
  }
}
