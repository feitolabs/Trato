import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../../componentes/componentes.dart';
import '../../tema/tema.dart';
import '../comuns/convite.dart' show CompartilharTexto, compartilharNoAparelho;

/// URL pública do perfil do profissional (web sem login / QR Code).
String linkPublicoProfissional(String profissionalId) =>
    'https://trato.app.br/p/${Uri.encodeComponent(profissionalId.trim())}';

/// Tela "Meu link e QR Code" do profissional: exibe URL pública, QR Code,
/// botão para copiar o link e botão para compartilhar.
class MeuLinkQrTela extends StatelessWidget {
  const MeuLinkQrTela({
    super.key,
    required this.profissionalId,
    required this.nome,
    this.categoria = '',
    this.fundador = false,
    this.compartilhar = compartilharNoAparelho,
  });

  final String profissionalId;
  final String nome;
  final String categoria;
  final bool fundador;
  final CompartilharTexto compartilhar;

  String get url => linkPublicoProfissional(profissionalId);

  Future<void> _copiar(BuildContext context) async {
    final mensagens = ScaffoldMessenger.of(context);
    await Clipboard.setData(ClipboardData(text: url));
    mensagens
      ..hideCurrentSnackBar()
      ..showSnackBar(const SnackBar(content: Text('Link copiado!')));
  }

  Future<void> _compartilhar(BuildContext context) async {
    final mensagens = ScaffoldMessenger.of(context);
    final oQue = categoria.trim().isEmpty ? '' : ' (${categoria.trim()})';
    final texto = 'Confira meu perfil profissional no Trato: $nome$oQue\n$url';
    try {
      await compartilhar(texto);
      return;
    } on Object {
      // sem compartilhamento no aparelho: copia o link
    }
    await Clipboard.setData(ClipboardData(text: url));
    mensagens
      ..hideCurrentSnackBar()
      ..showSnackBar(const SnackBar(content: Text('Link copiado! Cole para compartilhar.')));
  }

  @override
  Widget build(BuildContext context) {
    final c = context.cores;
    return Scaffold(
      appBar: AppBar(title: const Text('Meu link e QR Code')),
      body: SafeArea(
        child: ConteudoResponsivo(
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(vertical: EspacosTrato.x4),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  'Compartilhe este link ou mostre o QR Code para clientes verem seu perfil e '
                  'pedirem orçamento direto pelo Trato.',
                  style: TipografiaTrato.corpo.copyWith(color: c.textoSecundario),
                ),
                const SizedBox(height: EspacosTrato.x5),
                CartaoTrato(
                  child: Column(
                    children: [
                      Text(
                        nome,
                        style: TipografiaTrato.tituloGrande,
                        textAlign: TextAlign.center,
                      ),
                      if (fundador) ...[
                        const SizedBox(height: EspacosTrato.x2),
                        const SeloFundador(),
                      ],
                      if (categoria.trim().isNotEmpty) ...[
                        const SizedBox(height: EspacosTrato.x1),
                        Text(
                          categoria.trim(),
                          style: TipografiaTrato.corpoPequeno.copyWith(color: c.textoSecundario),
                          textAlign: TextAlign.center,
                        ),
                      ],
                      const SizedBox(height: EspacosTrato.x5),
                      Container(
                        padding: const EdgeInsets.all(EspacosTrato.x4),
                        decoration: BoxDecoration(
                          color: CoresTrato.textoSobreFoto,
                          borderRadius: BorderRadius.circular(EspacosTrato.raio),
                          border: Border.all(color: c.borda),
                        ),
                        child: QrImageView(
                          key: const ValueKey('qr-code-perfil'),
                          data: url,
                          version: QrVersions.auto,
                          size: 210,
                          backgroundColor: CoresTrato.textoSobreFoto,
                        ),
                      ),
                      const SizedBox(height: EspacosTrato.x4),
                      SelectableText(
                        url,
                        key: const ValueKey('url-perfil-publico'),
                        textAlign: TextAlign.center,
                        style: TipografiaTrato.corpoPequeno.copyWith(color: c.petroleo),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: EspacosTrato.x4),
                BotaoPrimario(
                  key: const ValueKey('botao-compartilhar-link-qr'),
                  texto: 'Compartilhar',
                  aoTocar: () => _compartilhar(context),
                ),
                const SizedBox(height: EspacosTrato.x3),
                BotaoSecundario(
                  key: const ValueKey('botao-copiar-link-qr'),
                  texto: 'Copiar link',
                  icone: Icons.copy_outlined,
                  aoTocar: () => _copiar(context),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
