import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:trato_admin/dados/api_http.dart';

import 'ajuda.dart';
import 'apoio/api_fake.dart';

/// MEI na ficha do profissional (Busca). A linha só aparece quando a API manda o campo.
Future<void> _ficha(WidgetTester tester, ApiFake api, {String nome = 'Carlos Pereira', double largura = 1400}) async {
  await abrirPainel(tester, papel: 'lider_suporte', api: api, largura: largura, secao: largura < 600 ? null : 'busca');
  if (largura < 600) {
    await tester.tap(find.byKey(const ValueKey('menu-busca')));
    await tester.pumpAndSettle();
  }
  await tester.tap(find.text(nome).first);
  await tester.pumpAndSettle();
}

void main() {
  for (final largura in [1400.0, 360.0]) {
    testWidgets('API manda o MEI: CNPJ mascarado e chip em ${largura.toInt()} px', (tester) async {
      final api = ApiFake()
        ..meiDosProfissionais = 'pendente'
        ..cnpjDosProfissionais = '**********0195';
      await _ficha(tester, api, largura: largura);
      await rolarListaAte(tester, find.text('CNPJ do MEI'));
      expect(find.text('**********0195'), findsOneWidget);
      expect(find.text('MEI pendente de conferência'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  for (final (status, texto) in [
    ('valido', 'MEI válido'),
    ('invalido', 'MEI inválido'),
    ('nao_informado', 'MEI não informado'),
  ]) {
    testWidgets('chip $status', (tester) async {
      await _ficha(tester, ApiFake()..meiDosProfissionais = status);
      await rolarListaAte(tester, find.text(texto));
      expect(find.text('CNPJ do MEI'), findsNothing); // sem CNPJ, sem a linha
    });
  }

  testWidgets('API sem o campo: nada de MEI na ficha, sem erro', (tester) async {
    await _ficha(tester, ApiFake());
    await rolarListaAte(tester, find.text('Categorias cadastradas'));
    expect(find.text('CNPJ do MEI'), findsNothing);
    expect(find.textContaining('MEI'), findsNothing);
  });

  testWidgets('cliente não mostra MEI', (tester) async {
    await _ficha(tester, ApiFake()..meiDosProfissionais = 'valido', nome: 'Marina Souza');
    expect(find.textContaining('MEI'), findsNothing);
  });

  test('API: lê mei_status e cnpj_mascarado do usuário; ausente vira null; CNPJ inteiro é escondido', () async {
    final api = ApiAdminHttp(
      urlApi: 'https://api.teste/',
      urlSupabase: 'https://sb.teste',
      chaveAnonSupabase: 'chave-publica-de-teste',
      cliente: MockClient((r) async {
        Object corpo = switch ('${r.method} ${r.url.path}') {
          'POST /auth/v1/token' => {'access_token': 't'},
          'GET /v1/admin/eu' => {'id': 'u', 'nome': 'M', 'email': 'm@t.l', 'papel': 'lider_suporte', 'alcada_centavos': 0},
          _ => {
              'itens': [
                {'id': 'a', 'nome': 'A', 'tipo': 'profissional', 'status': 'ativo', 'mei_status': 'valido', 'cnpj_mascarado': '12.345.678/0001-95'},
                {'id': 'b', 'nome': 'B', 'tipo': 'profissional', 'status': 'ativo'},
                {'id': 'c', 'nome': 'C', 'tipo': 'profissional', 'status': 'ativo', 'mei_status': 'novo'},
              ],
              'total': 3,
            },
        };
        return http.Response.bytes(utf8.encode(jsonEncode(corpo)), 200, headers: {'content-type': 'application/json'});
      }),
    );
    await api.entrar('m@t.l', 'senha-de-teste');
    final l = await api.buscarUsuarios('x');
    expect((l[0].meiStatus, l[0].cnpjMascarado), ('valido', '**********0195'));
    expect((l[1].meiStatus, l[1].cnpjMascarado), (null, null));
    expect(l[2].meiStatus, null);
  });
}
