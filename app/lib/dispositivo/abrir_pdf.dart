import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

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
