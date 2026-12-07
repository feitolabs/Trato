import 'package:flutter/material.dart';

import '../tema/tema.dart';

/// Botão redondo do sino com selo de notificações não lidas.
///
/// O selo fica DENTRO da caixa do widget (canto de cima, à direita), com folga reservada em
/// cima e à direita do botão. Assim ele nunca sai dos limites do widget e nenhum pai recorta
/// o número, qualquer que seja o tamanho da fonte ou a quantidade de dígitos ("19", "99+").
class SinoNotificacoes extends StatelessWidget {
  const SinoNotificacoes({super.key, required this.aoTocar, this.naoLidas = 0});

  final VoidCallback? aoTocar;
  final int naoLidas;

  static const double _botao = 48;
  static const double _folga = 10;

  @override
  Widget build(BuildContext context) {
    final c = context.cores;
    final botao = Material(
      color: c.superficie,
      shape: CircleBorder(side: BorderSide(color: c.borda)),
      child: InkWell(
        customBorder: const CircleBorder(),
        onTap: aoTocar,
        child: SizedBox.square(
          dimension: _botao,
          child: Center(child: Icon(Icons.notifications_none, color: c.texto)),
        ),
      ),
    );
    final texto = naoLidas > 99 ? '99+' : '$naoLidas';
    return Semantics(
      button: true,
      label: 'Notificações',
      value: naoLidas > 0 ? '$naoLidas não lidas' : null,
      excludeSemantics: true,
      child: Padding(
        padding: const EdgeInsets.only(top: _folga, right: _folga),
        child: Stack(
          clipBehavior: Clip.none,
          children: [
            botao,
            if (naoLidas > 0)
              // Âncora no canto de cima à direita do botão; o selo cresce para a esquerda e para
              // baixo, e a folga do Padding cobre o que passa da borda do botão.
              Positioned(
                top: -_folga,
                right: -_folga,
                child: Container(
                  constraints: const BoxConstraints(minWidth: 20, minHeight: 20),
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: c.laranja,
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text(
                    texto,
                    maxLines: 1,
                    softWrap: false,
                    style: TipografiaTrato.sobretitulo.copyWith(
                      fontSize: 11,
                      letterSpacing: 0,
                      color: CoresTrato.petroleo,
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
