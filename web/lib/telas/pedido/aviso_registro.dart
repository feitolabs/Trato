import 'package:flutter/material.dart';

import '../../dados/catalogo.dart';
import '../../tema/tema.dart';

/// Aviso dos serviços regulados.
class AvisoRegistro extends StatelessWidget {
  const AvisoRegistro({super.key});

  @override
  Widget build(BuildContext context) => Container(
        width: double.infinity,
        margin: const EdgeInsets.symmetric(vertical: EspacosTrato.x2),
        padding: const EdgeInsets.all(EspacosTrato.x3),
        color: CoresTrato.ambarSuave,
        child: Text(
          avisoExigeRegistro,
          style: TipografiaTrato.corpoPequeno.copyWith(color: CoresTrato.ambarTexto),
        ),
      );
}
