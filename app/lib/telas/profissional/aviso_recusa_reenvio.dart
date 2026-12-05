import 'package:flutter/material.dart';

import '../../dados/erros.dart';
import '../../tema/tema.dart';

/// Aviso de envio guardado que o servidor recusou. Devolve `true` só quando a pessoa toca em
/// "Entendi"; sem tela para mostrar, `false` (o item continua na fila).
Future<bool> mostrarRecusaDeReenvio(
    BuildContext? context, ErroTrato erro) async {
  if (context == null || !context.mounted) return false;
  final emAnalise = erro.codigo == 'checkin_offline_em_analise';
  final visto = await showDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (dialogo) => AlertDialog(
      key: const Key('recusa-reenvio'),
      scrollable: true,
      title: Text(emAnalise ? 'Check-in em análise' : 'Envio não aceito'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(erro.mensagem),
          if (erro.protocolo != null) ...[
            const SizedBox(height: EspacosTrato.x3),
            SelectableText('Protocolo: ${erro.protocolo}',
                style: TipografiaTrato.corpoForte),
          ],
        ],
      ),
      actions: [
        FilledButton(
          onPressed: () => Navigator.of(dialogo).pop(true),
          child: const Text('Entendi'),
        ),
      ],
    ),
  );
  return visto == true;
}
