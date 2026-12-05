import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

/// Canal do Android que abre um PDF guardado pelo app (ver MainActivity.kt).
const canalArquivos = MethodChannel('trato/arquivos');

/// Abre o PDF no leitor do aparelho. Sem leitor (ou fora do Android, onde `file://` também não
/// abre), oferece a folha de compartilhar. Nunca lança: o arquivo já está salvo.
Future<void> abrirPdfSalvo(
  String caminho, {
  required Future<void> Function(String caminho) compartilhar,
}) async {
  try {
    if (defaultTargetPlatform == TargetPlatform.android &&
        await canalArquivos
                .invokeMethod<bool>('abrirPdf', {'caminho': caminho}) ==
            true) {
      return;
    }
  } on Object {
    // Sem o canal: cai no compartilhar.
  }
  try {
    await compartilhar(caminho);
  } on Object {
    // Fica o aviso "salvo" com o botão Compartilhar.
  }
}

/// Ao sair da conta: apaga os PDFs com dados pessoais (os salvos pelo app e as cópias em cache
/// feitas para abrir ou compartilhar) e a exportação LGPD. Nunca lança.
Future<void> apagarPdfsDoAparelho() async {
  Future<void> tentar(Future<void> Function() acao) async {
    try {
      await acao();
    } on Object {
      // Sem a pasta ou arquivo em uso: segue com o resto.
    }
  }

  await tentar(() async {
    final cache = await getTemporaryDirectory();
    for (final nome in const ['pdf', 'share_plus']) {
      final pasta = Directory('${cache.path}/$nome');
      if (pasta.existsSync()) await tentar(() => pasta.delete(recursive: true));
    }
    // Exportação LGPD ("meus dados").
    await tentar(() => File('${cache.path}/trato_meus_dados.json').delete());
  });
  await tentar(() async {
    final documentos = await getApplicationDocumentsDirectory();
    await for (final item in documentos.list()) {
      final nome = item.uri.pathSegments.last;
      if (item is File && nome.startsWith('trato_') && nome.endsWith('.pdf')) {
        await tentar(item.delete);
      }
    }
  });
}
