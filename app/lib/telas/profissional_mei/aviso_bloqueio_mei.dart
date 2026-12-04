import 'package:flutter/material.dart';

import '../../componentes/componentes.dart';
import '../../tema/tema.dart';
import 'mei.dart';

/// Aviso no início do profissional: a partir de quando o MEI será exigido. A data e a situação vêm
/// do servidor. É um extra: carregando ou com erro, não ocupa espaço nem atrapalha a tela.
class AvisoBloqueioMei extends StatefulWidget {
  const AvisoBloqueioMei(
      {super.key, required this.servico, this.revisao, this.aoAbrirMei});

  final ServicoMei servico;

  /// Mudou (a tela de início recarregou): consulta o MEI de novo.
  final Object? revisao;
  final Future<void> Function()? aoAbrirMei;

  @override
  State<AvisoBloqueioMei> createState() => _AvisoBloqueioMeiState();
}

class _AvisoBloqueioMeiState extends State<AvisoBloqueioMei> {
  DadosMei? _dados;

  @override
  void initState() {
    super.initState();
    _carregar();
  }

  @override
  void didUpdateWidget(covariant AvisoBloqueioMei antigo) {
    super.didUpdateWidget(antigo);
    if (!identical(antigo.revisao, widget.revisao)) _carregar();
  }

  Future<void> _carregar() async {
    try {
      final dados = await widget.servico.carregar();
      if (mounted) setState(() => _dados = dados);
    } on Object {
      // Fica como estava; a próxima atualização tenta de novo.
    }
  }

  Future<void> _abrir() async {
    await widget.aoAbrirMei!();
    if (mounted) await _carregar();
  }

  @override
  Widget build(BuildContext context) {
    final dados = _dados;
    if (dados == null || !dados.avisarBloqueio) return const SizedBox.shrink();
    final d = dados.bloqueioAPartirDe!;
    String dois(int n) => n.toString().padLeft(2, '0');
    return Padding(
      padding: const EdgeInsets.only(top: EspacosTrato.x4),
      child: CartaoTrato(
        key: const Key('aviso-bloqueio-mei'),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const ChipStatus(
                texto: 'Atenção ao seu MEI', tipo: TipoStatus.alerta),
            const SizedBox(height: EspacosTrato.x3),
            Text(
              'A partir de ${dois(d.day)}/${dois(d.month)}/${d.year}, você precisará de um MEI '
              'válido para enviar orçamentos e receber.',
              style: TipografiaTrato.corpo,
            ),
            if (widget.aoAbrirMei != null) ...[
              const SizedBox(height: EspacosTrato.x2),
              BotaoLink(texto: 'Abrir Meu MEI', aoTocar: _abrir),
            ],
          ],
        ),
      ),
    );
  }
}
