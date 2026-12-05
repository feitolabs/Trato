// APP-EMU-3 (LOTE-22): 429 fica para depois; sair da conta apaga os PDFs.
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:trato/dados/cliente_api.dart';
import 'package:trato/dados/erros.dart';
import 'package:trato/dados/fila_offline.dart';
import 'package:trato/dados/repositorios_api.dart';
import 'package:trato/dados/sessao.dart';
import 'package:trato/dispositivo/abrir_pdf.dart';
import 'package:trato/telas/profissional/servico_check_in.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();

  test('429 no reenvio: fica na fila e não mostra recusa', () async {
    RecusaDeReenvio.mostrar = (_) async => fail('429 não é recusa');
    addTearDown(() => RecusaDeReenvio.mostrar = null);
    final api = ClienteApi(
      urlBase: 'https://api.teste',
      sessao: SessaoTrato()..entrar('t'),
      cliente: MockClient((r) async => http.Response(
          '{"detail":"Muitas tentativas."}', 429,
          headers: const {'content-type': 'application/json; charset=utf-8'})),
    );
    final fila = FilaOfflineMemoria()
      ..guardar(AcaoOffline(
        pedidoId: 'p1',
        tipo: TipoAcaoOffline.checkOut,
        codigo: '1234',
        foto:
            FotoCapturada(arquivoId: 'a1', tiradaEm: DateTime.utc(2026, 12, 5)),
      ));
    final servico =
        RepositorioProfissionalApi(api, fila: fila).servicoCheckIn('p1');
    await expectLater(
      (servico as ReenvioOffline).reenviarPendentes(),
      throwsA(isA<ErroTrato>()
          .having((e) => e.tipo, 'tipo', TipoErro.servidor)
          .having((e) => e.codigoHttp, 'http', 429)
          .having((e) => e.mensagem, 'mensagem', 'Muitas tentativas.')),
    );
    expect(fila.pendentes, hasLength(1));
  });

  test('apaga os PDFs, as cópias em cache e a exportação LGPD, e mais nada', () async {
    final raiz = Directory.systemTemp.createTempSync('trato_pdf');
    addTearDown(() => raiz.deleteSync(recursive: true));
    final docs = Directory('${raiz.path}/docs')..createSync();
    final cache = Directory('${raiz.path}/cache')..createSync();
    const canal = MethodChannel('plugins.flutter.io/path_provider');
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
        canal,
        (c) async =>
            c.method == 'getTemporaryDirectory' ? cache.path : docs.path);
    addTearDown(() =>
        binding.defaultBinaryMessenger.setMockMethodCallHandler(canal, null));
    File criar(String caminho) => File(caminho)..createSync(recursive: true);
    final apagar = [
      criar('${docs.path}/trato_recibo_p1.pdf'),
      criar('${cache.path}/pdf/trato_recibo_p1.pdf'),
      criar('${cache.path}/share_plus/trato_recibo_p1.pdf'),
      criar('${cache.path}/trato_meus_dados.json'),
    ];
    final ficar = [
      criar('${docs.path}/fila_offline/fila.json'),
      criar('${cache.path}/outro.txt')
    ];
    await apagarPdfsDoAparelho();
    expect(apagar.where((f) => f.existsSync()), isEmpty);
    expect(ficar.every((f) => f.existsSync()), isTrue);
  });
}
