import 'package:flutter/material.dart';

import '../tema/tema.dart';

/// Etiqueta dos resultados que ganharam prioridade por indicação (`destaque_indicacao`).
/// O app só mostra: quem decide e ordena é o backend.
class SeloDestaqueIndicacao extends StatelessWidget {
  const SeloDestaqueIndicacao({super.key});

  static const texto = 'Destaque por indicação';

  @override
  Widget build(BuildContext context) {
    final c = context.cores;
    return Container(
      key: const ValueKey('selo-destaque-indicacao'),
      padding: const EdgeInsets.symmetric(horizontal: EspacosTrato.x2, vertical: 2),
      decoration: BoxDecoration(
        color: c.azulSuave,
        borderRadius: BorderRadius.circular(EspacosTrato.raio),
      ),
      child: Text(
        texto,
        style: TipografiaTrato.legenda.copyWith(color: c.azulTexto, fontWeight: FontWeight.w600),
      ),
    );
  }
}
