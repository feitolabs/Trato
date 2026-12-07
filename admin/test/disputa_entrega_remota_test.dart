import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:trato_admin/componentes/base.dart';
import 'package:trato_admin/dados/api_http.dart';
import 'package:trato_admin/dados/modelos.dart';

import 'ajuda.dart';
import 'apoio/api_fake.dart';

/// Entrega de pedido remoto na disputa (contrato-remoto, 4.3).
ApiFake _fake() => ApiFake()
  ..comEntregaRemota(EntregaRemota(
    entregueEm: DateTime(2026, 12, 1, 14),
    registro: 'Material finalizado (exemplo).',
    anexos: const [AnexoEntrega(id: 'mid-1', finalidade: 'depois')],
  ));

Future<void> _abrir(WidgetTester tester, ApiFake api) async {
  await abrirPainel(tester, papel: 'mediador', api: api, secao: 'disputas');
}

Finder _noModal(Finder f) => find.descendant(of: find.byType(CorpoModal), matching: f);

void main() {
  testWidgets('mostra o texto e os anexos; Ver anexos pede motivo e mostra o erro do servidor', (tester) async {
    final api = _fake();
    await _abrir(tester, api);
    await rolarListaAte(tester, find.text('Entrega remota'));
    await rolarListaAte(tester, find.textContaining('Material finalizado', findRichText: true));
    await rolarListaAte(tester, find.text('Ver anexos'));
    expect(find.text('Anexo 1', skipOffstage: false), findsOneWidget);
    await tester.tap(find.text('Ver anexos'));
    await tester.pumpAndSettle();
    await tester.enterText(_noModal(find.byType(TextField)), 'curto');
    await tester.pumpAndSettle();
    await tester.tap(_noModal(find.text('Ver anexos da entrega')));
    await tester.pumpAndSettle();
    expect(api.chamadasEntregaRemota, isEmpty);
    api.falhaEntregaRemota = const ErroApi('Este pedido não tem entrega remota registrada.', status: 404);
    await tester.enterText(_noModal(find.byType(TextField)), 'Analisar a entrega da disputa');
    await tester.pumpAndSettle();
    await tester.tap(_noModal(find.text('Ver anexos da entrega')));
    await tester.pumpAndSettle();
    expect(find.textContaining('não tem entrega remota', findRichText: true), findsOneWidget);
    api.falhaEntregaRemota = null;
    await tester.tap(_noModal(find.text('Ver anexos da entrega')));
    await tester.pumpAndSettle();
    expect(api.chamadasEntregaRemota.last.$2, 'Analisar a entrega da disputa');
    expect(_noModal(find.text('Abrir')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('sem entrega remota nada muda', (tester) async {
    await _abrir(tester, ApiFake());
    await rolarListaAte(tester, find.text('Evidências'));
    expect(find.text('Entrega remota'), findsNothing);
    expect(find.text('Ver anexos'), findsNothing);
  });

  test('API: lê entrega_remota (url nula), ausente vira null, e o POST leva o motivo', () async {
    final pedidos = <http.Request>[];
    Map<String, Object?> disputa = {
      'pedido_id': 'ped-0001',
      'estado': 'em_analise',
      'motivo': 'mal_feito',
      'valor_congelado_centavos': 100,
      'decisao_ate': '2026-12-10T12:00:00Z',
      'entrega_remota': {
        'entregue_em': '2026-12-01T14:00:00Z',
        'registro_entrega': 'Pronto',
        'anexos': [
          {'id': 'm1', 'finalidade': 'depois', 'url': null, 'expira_em_segundos': 300},
        ],
      },
    };
    final api = ApiAdminHttp(
      urlApi: 'http://api.teste',
      urlSupabase: 'http://supa.teste',
      chaveAnonSupabase: 'anon',
      cliente: MockClient((r) async {
        if (r.url.path == '/auth/v1/token') return http.Response('{"access_token":"t"}', 200);
        if (r.url.path == '/v1/admin/eu') return http.Response('{"id":"u","papel":"mediador"}', 200);
        pedidos.add(r);
        final Object corpo = r.method == 'GET'
            ? disputa
            : [
                {'id': 'm1', 'url': 'https://x.supabase.co/a', 'expira_em_segundos': 300},
              ];
        return http.Response.bytes(utf8.encode(jsonEncode(corpo)), 200);
      }),
    );
    await api.entrar('a@teste.local', 'senha-de-teste');
    final d = await api.obterDisputa('ped-0001');
    expect((d.entregaRemota!.registro, d.entregaRemota!.anexos.single.url), ('Pronto', null));
    final links = await api.abrirAnexosEntregaRemota('ped-0001', motivo: 'Analisar a entrega');
    expect(links.single.url, 'https://x.supabase.co/a');
    expect(pedidos.last.url.path, '/v1/admin/disputas/ped-0001/entrega-remota/anexos');
    expect(jsonDecode(pedidos.last.body), {'motivo': 'Analisar a entrega'});
    disputa = {...disputa}..remove('entrega_remota');
    expect((await api.obterDisputa('ped-0001')).entregaRemota, isNull);
  });
}
