import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart' as sb;

import 'package:trato_web/dados/config_web.dart';
import 'package:trato_web/dados/perfil_publico.dart';
import 'package:trato_web/main.dart';

const _config = ConfigWeb(
  urlApi: 'https://api.exemplo.invalid',
  urlSupabase: 'https://supabase.exemplo.invalid',
  chaveAnon: 'chave-publica-falsa',
);

void main() {
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await sb.Supabase.initialize(url: _config.urlSupabase, publishableKey: _config.chaveAnon);
  });

  group('extrairProfissionalIdPublico', () {
    test('aceita /p/<id> com ou sem barra final e query', () {
      expect(extrairProfissionalIdPublico('/p/prof-123'), 'prof-123');
      expect(extrairProfissionalIdPublico('/p/prof-123/'), 'prof-123');
      expect(extrairProfissionalIdPublico('/p/abc_456?utm=qr'), 'abc_456');
    });

    test('rejeita outras rotas ou id ausente', () {
      expect(extrairProfissionalIdPublico(null), isNull);
      expect(extrairProfissionalIdPublico('/'), isNull);
      expect(extrairProfissionalIdPublico('/p'), isNull);
      expect(extrairProfissionalIdPublico('/p/'), isNull);
      expect(extrairProfissionalIdPublico('/p/prof-123/extra'), isNull);
      expect(extrairProfissionalIdPublico('/perfil/prof-123'), isNull);
    });
  });

  group('PerfilPublicoWebTela via rota /p/<id>', () {
    testWidgets('abre sem login, mostra dados completos e Fundador, e CTA leva ao login', (
      WidgetTester tester,
    ) async {
      http.Request? requisicao;
      final cliente = MockClient((req) async {
        requisicao = req;
        return http.Response(
          jsonEncode({
            'id': 'prof-123',
            'nome': 'Carlos M.',
            'foto_url': null,
            'bio': 'Eletricista residencial com 10 anos de experiência em BH.',
            'categorias': ['Elétrica', 'Automação residencial'],
            'cidade': 'Belo Horizonte/MG',
            'bairros': ['Savassi', 'Funcionários'],
            'nota_media': 4.9,
            'total_avaliacoes': 27,
            'servicos_concluidos': 34,
            'nivel_verificacao': 'completo',
            'fundador': true,
            'destaque_ativo': true,
            'portfolio': ['https://fotos.exemplo.invalid/1.jpg'],
          }),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
      });
      final repo = RepositorioPerfilPublico(urlBase: _config.urlApi, cliente: cliente);

      await tester.pumpWidget(
        TratoWebApp(
          config: _config,
          rotaInicial: '/p/prof-123',
          repositorioPerfilPublico: repo,
        ),
      );
      await tester.pumpAndSettle();

      expect(requisicao, isNotNull);
      expect(
        requisicao!.url.toString(),
        'https://api.exemplo.invalid/v1/publico/profissionais/prof-123',
      );
      expect(requisicao!.headers.containsKey('Authorization'), isFalse);

      expect(find.text('Entrar na sua conta'), findsNothing);
      expect(find.text('Carlos M.'), findsOneWidget);
      expect(find.text('Fundador'), findsOneWidget);
      expect(find.text('Identidade verificada'), findsOneWidget);
      expect(find.text('Elétrica'), findsOneWidget);
      expect(find.text('Automação residencial'), findsOneWidget);
      expect(find.textContaining('Belo Horizonte/MG'), findsOneWidget);
      expect(find.textContaining('Savassi, Funcionários'), findsOneWidget);
      expect(find.text('4,9 (27 avaliações)'), findsOneWidget);
      expect(find.text('34 serviços concluídos'), findsOneWidget);
      expect(
        find.text('Eletricista residencial com 10 anos de experiência em BH.'),
        findsOneWidget,
      );
      expect(find.text('Portfólio'), findsOneWidget);
      expect(find.text('Solicitar orçamento no Trato'), findsWidgets);

      await tester.tap(find.text('Solicitar orçamento no Trato').first);
      await tester.pumpAndSettle();

      expect(find.text('Entrar na sua conta'), findsOneWidget);
    });

    testWidgets('não mostra badge Fundador quando fundador é false', (WidgetTester tester) async {
      final cliente = MockClient((_) async {
        return http.Response(
          jsonEncode({
            'id': 'prof-456',
            'nome': 'Ana S.',
            'categorias': ['Pintura'],
            'cidades': ['Contagem/MG'],
            'nota_media': 4.8,
            'avaliacoes_total': 5,
            'identidade_verificada': true,
            'fundador': false,
            'sobre': 'Pintura residencial.',
            'portfolio': [],
          }),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
      });
      final repo = RepositorioPerfilPublico(urlBase: _config.urlApi, cliente: cliente);

      await tester.pumpWidget(
        TratoWebApp(
          config: _config,
          rotaInicial: '/p/prof-456',
          repositorioPerfilPublico: repo,
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Ana S.'), findsOneWidget);
      expect(find.text('Fundador'), findsNothing);
      expect(find.text('Identidade verificada'), findsOneWidget);
      expect(find.text('Pintura'), findsOneWidget);
      expect(find.text('Contagem/MG'), findsOneWidget);
      expect(find.text('4,8 (5 avaliações)'), findsOneWidget);
    });

    testWidgets('trata 404 com mensagem amigável Perfil não encontrado', (
      WidgetTester tester,
    ) async {
      final cliente = MockClient((_) async {
        return http.Response(
          jsonEncode({'detail': 'Profissional não encontrado.'}),
          404,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
      });
      final repo = RepositorioPerfilPublico(urlBase: _config.urlApi, cliente: cliente);

      await tester.pumpWidget(
        TratoWebApp(
          config: _config,
          rotaInicial: '/p/inexistente',
          repositorioPerfilPublico: repo,
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Perfil não encontrado'), findsOneWidget);
      expect(find.widgetWithText(FilledButton, 'Ir para o Trato'), findsOneWidget);
    });
  });
}
