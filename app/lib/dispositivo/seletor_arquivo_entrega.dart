/// Escolha de arquivo (PDF, JPG ou PNG, até 10 MB) para entrega de serviço remoto.
library;

import 'package:file_selector/file_selector.dart';

import '../dados/erros.dart';
import 'preparador_imagem.dart';
import 'servico_camera.dart';

/// Limite de cada anexo da entrega remota (10 MB).
const int tamanhoMaximoAnexoEntrega = 10 * 1024 * 1024;

const _tiposEntrega = XTypeGroup(
  label: 'PDF ou imagem',
  extensions: ['pdf', 'jpg', 'jpeg', 'png'],
  mimeTypes: ['application/pdf', 'image/jpeg', 'image/png'],
  uniformTypeIdentifiers: ['com.adobe.pdf', 'public.jpeg', 'public.png'],
);

String? _mimeDoArquivo(String nome, String? mimeInformado) {
  final m = (mimeInformado ?? '').trim().toLowerCase();
  if (m == 'application/pdf' || m == 'image/jpeg' || m == 'image/png') return m;
  final n = nome.trim().toLowerCase();
  if (n.endsWith('.pdf')) return 'application/pdf';
  if (n.endsWith('.jpg') || n.endsWith('.jpeg')) return 'image/jpeg';
  if (n.endsWith('.png')) return 'image/png';
  return null;
}

/// Nulo: a pessoa fechou o seletor sem escolher.
Future<({String nome, ArquivoCapturado arquivo})?> escolherArquivoEntregaDoAparelho() async {
  final escolhido = await openFile(acceptedTypeGroups: const [_tiposEntrega]);
  if (escolhido == null) return null;
  final mime = _mimeDoArquivo(escolhido.name, escolhido.mimeType);
  if (mime == null) {
    throw const ErroTrato(
      TipoErro.recusado,
      'Formato não aceito. Envie PDF, JPG ou PNG.',
    );
  }
  final tamanho = await escolhido.length();
  if (tamanho > tamanhoMaximoAnexoEntrega) {
    throw const ErroTrato(
      TipoErro.recusado,
      'Este arquivo passa de 10 MB. Escolha um menor.',
    );
  }
  final bytes = await escolhido.readAsBytes();
  final agora = DateTime.now().toUtc();
  if (mime == 'application/pdf') {
    return (
      nome: escolhido.name,
      arquivo: ArquivoCapturado(
        bytes: bytes,
        sha256: sha256Hex(bytes),
        capturadaEm: agora,
        mime: 'application/pdf',
      ),
    );
  }
  // Imagens passam pelo preparador para remover EXIF/GPS antes de sair do aparelho.
  try {
    final preparada = const PreparadorImagem().preparar(bytes, capturadaEm: agora);
    return (nome: escolhido.name, arquivo: preparada);
  } on FormatException {
    throw const ErroTrato(TipoErro.recusado, 'Esta imagem não pôde ser lida. Escolha outra.');
  }
}
