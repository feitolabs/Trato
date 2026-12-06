import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:trato_admin/componentes/base.dart';
import 'package:trato_admin/dados/api_http.dart';
import 'package:trato_admin/dados/modelos.dart';
import 'package:trato_admin/nucleo/formato.dart';
import 'package:trato_admin/telas/verificacao_tela.dart';

import 'ajuda.dart';
import 'apoio/api_fake.dart';

/// MEI/CNPJ obrigatório antes de aprovar o cadastro do profissional.
Verificacao _cadastro({String mei = 'nao_informado', String? cnpj, StatusVerificacao status = StatusVerificacao.enviada}) =>
    Verificacao(
      id: 'v-mei',
      profissionalId: 'pro-9',
      profissional: 'Paula Mei',
      idPublico: 'PRO-9000',
      cidade: 'Belo Horizonte',
      enviadaEm: DateTime(2026, 12, 1),
      cpfMascarado: '***.***.***-45',
      documentos: const ['Selfie'],
      status: status,
      meiStatus: mei,
      cnpjMascarado: cnpj,
    );

Future<ApiFake> _abrir(WidgetTester tester, Verificacao v, {double largura = 1400, ApiFake? api}) async {
  final fake = api ?? ApiFake();
  fake.verificacoes = [v];
  await abrirPainel(tester, papel: 'cadastro', api: fake, largura: largura, secao: largura < 600 ? null : 'verificacao');
  if (largura < 600) {
    // No celular a fila já abre sozinha para este papel; só falta abrir o cadastro.
    await tester.tap(find.text('Paula Mei').first);
    await tester.pumpAndSettle();
  }
  return fake;
}

Finder _aprovar() => find.widgetWithText(FilledButton, 'Aprovar profissional');
Finder _recusar() => find.widgetWithText(OutlinedButton, 'Recusar cadastro');

void main() {
  for (final largura in [1400.0, 360.0]) {
    testWidgets('MEI válido: mostra o CNPJ mascarado e libera Aprovar em ${largura.toInt()} px', (tester) async {
      await _abrir(tester, _cadastro(mei: 'valido', cnpj: '**.***.***/****-90'), largura: largura);
      await rolarListaAte(tester, _aprovar());
      expect(find.text('CNPJ do MEI'), findsOneWidget);
      expect(find.text('**.***.***/****-90'), findsOneWidget);
      expect(find.text('MEI válido'), findsOneWidget);
      expect(tester.widget<FilledButton>(_aprovar()).onPressed, isNotNull);
      expect(find.text(kMotivoAprovarBloqueado), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }

  for (final mei in ['nao_informado', 'pendente', 'invalido']) {
    testWidgets('MEI $mei: Aprovar desabilitado com explicação; Recusar liberado', (tester) async {
      await _abrir(tester, _cadastro(mei: mei, cnpj: mei == 'nao_informado' ? null : '**.***.***/****-90'));
      await rolarListaAte(tester, _aprovar());
      expect(find.text(chipMei(mei).$1), findsOneWidget);
      expect(tester.widget<FilledButton>(_aprovar()).onPressed, isNull);
      expect(find.text(kMotivoAprovarBloqueado), findsOneWidget);
      expect(tester.widget<OutlinedButton>(_recusar()).onPressed, isNotNull);
      if (mei == 'nao_informado') expect(find.text('Não informado'), findsWidgets);
    });
  }

  test('chip do MEI: válido é sucesso, pendente e não informado são alerta, inválido é erro', () {
    expect(chipMei('valido').$2, Tom.ok);
    expect(chipMei('pendente').$2, Tom.alerta);
    expect(chipMei('nao_informado').$2, Tom.alerta);
    expect(chipMei('invalido').$2, Tom.erro);
    expect(chipMei('qualquer-coisa-nova').$2, Tom.alerta);
  });

  testWidgets('recusar continua funcionando sem MEI válido', (tester) async {
    await _abrir(tester, _cadastro());
    await rolarListaAte(tester, _recusar());
    await tester.tap(_recusar());
    await tester.pumpAndSettle();
    await tester.tap(find.text('Motivo da lista'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Selfie não confere com o documento').last);
    await tester.pumpAndSettle();
    await tester.tap(find.descendant(of: find.byType(OutlinedButton), matching: find.text('Recusar cadastro')).last);
    await tester.pumpAndSettle();
    expect(find.text('Recusada 1'), findsOneWidget);
  });

  testWidgets('409 mei_obrigatorio: mostra a mensagem e a tela segue de pé', (tester) async {
    final api = ApiFake()
      ..falhaDecisaoVerificacao = const ErroApi(
          'O MEI do profissional ainda não foi validado. Confira o CNPJ antes de aprovar.',
          status: 409,
          codigo: 'mei_obrigatorio');
    await _abrir(tester, _cadastro(mei: 'valido', cnpj: '**.***.***/****-90'), api: api);
    await rolarListaAte(tester, _aprovar());
    await tester.tap(_aprovar());
    await tester.pumpAndSettle();
    await confirmarMotivo(tester, 'Aprovar profissional');
    expect(find.textContaining('MEI obrigatório.', findRichText: true), findsOneWidget);
    expect(find.textContaining('ainda não foi validado', findRichText: true), findsWidgets);
    expect(find.text('Paula Mei'), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  testWidgets('aprovar com MEI válido segue o fluxo normal', (tester) async {
    await _abrir(tester, _cadastro(mei: 'valido', cnpj: '**.***.***/****-90'));
    await rolarListaAte(tester, _aprovar());
    await tester.tap(_aprovar());
    await tester.pumpAndSettle();
    await confirmarMotivo(tester, 'Aprovar profissional');
    expect(find.text('Aprovada 1'), findsOneWidget);
  });

  test('mascararCnpj deixa só os 4 últimos dígitos e não mexe no que já está mascarado', () {
    expect(mascararCnpj('12.345.678/0001-95'), '**********0195');
    expect(mascararCnpj('12345678000195'), '**********0195');
    expect(mascararCnpj('**.***.***/****-90'), '**.***.***/****-90');
    expect(mascararCnpj('**********0195'), '**********0195');
    expect(mascararCnpj('12.345.678/0001-95').contains('12345678'), isFalse);
  });

  test('API: lê mei_status e cnpj_mascarado; campo ausente vale nao_informado; CNPJ inteiro é escondido', () async {
    Map<String, Object?> item(String id, Map<String, Object?> extra) => {
          'id': id,
          'profissional_nome': 'Fulano $id',
          'status': 'enviada',
          'enviada_em': '2026-12-01T12:00:00Z',
          'documentos': <Object?>[],
          ...extra,
        };
    final api = ApiAdminHttp(
      urlApi: 'https://api.teste/',
      urlSupabase: 'https://sb.teste',
      chaveAnonSupabase: 'chave-publica-de-teste',
      cliente: MockClient((r) async {
        final corpo = switch ('${r.method} ${r.url.path}') {
          'POST /auth/v1/token' => {'access_token': 'token-so-de-teste'},
          'GET /v1/admin/eu' => {
              'id': 'u-1', 'nome': 'Maria', 'email': 'maria@teste.local', 'papel': 'cadastro', 'alcada_centavos': 0,
            },
          _ => {
              'itens': [
                item('a', {'mei_status': 'valido', 'cnpj_mascarado': '**.***.***/****-90'}),
                item('b', {}),
                item('c', {'mei_status': 'valor-novo', 'cnpj_mascarado': '12.345.678/0001-95'}),
              ],
              'total': 3,
            },
        };
        return http.Response.bytes(utf8.encode(jsonEncode(corpo)), 200, headers: {'content-type': 'application/json'});
      }),
    );
    await api.entrar('maria@teste.local', 'senha-de-teste');
    final lista = (await api.listarVerificacoes()).itens;
    expect((lista[0].meiStatus, lista[0].cnpjMascarado), ('valido', '**.***.***/****-90'));
    expect((lista[1].meiStatus, lista[1].cnpjMascarado), ('nao_informado', null));
    expect(lista[2].meiStatus, 'nao_informado');
    expect(lista[2].cnpjMascarado, '**********0195');
  });
}
