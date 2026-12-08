import 'package:flutter/material.dart';

import '../tema/tema.dart';

/// Badge discreto "Fundador" (âmbar/dourado) exibido na busca e no perfil público quando o
/// backend marca `fundador == true`. Usa exclusivamente tokens de `tema/`.
class SeloFundador extends StatelessWidget {
  const SeloFundador({super.key});

  @override
  Widget build(BuildContext context) {
    final c = context.cores;
    return Container(
      key: const ValueKey('selo-fundador'),
      padding: const EdgeInsets.symmetric(
        horizontal: EspacosTrato.x2,
        vertical: 2,
      ),
      decoration: BoxDecoration(
        color: c.ambarSuave,
        borderRadius: BorderRadius.circular(EspacosTrato.raio),
        border: Border.all(color: c.ambarTexto.withValues(alpha: 0.28)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.workspace_premium_outlined, size: 14, color: c.ambarTexto),
          const SizedBox(width: 4),
          Text(
            'Fundador',
            style: TipografiaTrato.legenda.copyWith(
              color: c.ambarTexto,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }
}
