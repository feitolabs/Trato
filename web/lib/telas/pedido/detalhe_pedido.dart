import 'package:flutter/material.dart';

import '../../dados/erros.dart';
import '../../dados/pedidos.dart';
import '../../tema/tema.dart';
import 'aviso_registro.dart';

/// Detalhe do pedido: o que o cliente descreveu, com as subcategorias.
class DetalhePedido extends StatefulWidget {
  const DetalhePedido({super.key, required this.carregar});

  final Future<DadosPedido> Function() carregar;

  @override
  State<DetalhePedido> createState() => _DetalhePedidoState();
}

class _DetalhePedidoState extends State<DetalhePedido> {
  late final Future<DadosPedido> _futuro = widget.carregar();

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: const Text('Detalhe do pedido'),
        content: SizedBox(
          width: 420,
          child: FutureBuilder<DadosPedido>(
            future: _futuro,
            builder: (context, s) {
              if (s.hasError) return Text(mensagemErroTrato(s.error!));
              final dados = s.data;
              if (dados == null) {
                return const SizedBox(height: 80, child: Center(child: CircularProgressIndicator()));
              }
              return SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(dados.titulo, style: TipografiaTrato.tituloCartao),
                    const SizedBox(height: EspacosTrato.x2),
                    Text(dados.descricao, style: TipografiaTrato.corpo),
                    if (dados.itens.isNotEmpty) ...[
                      const SizedBox(height: EspacosTrato.x3),
                      Text('Subcategorias', style: TipografiaTrato.corpoForte),
                      Text(dados.itens.join(', '), style: TipografiaTrato.corpo),
                    ],
                    if (dados.exigeRegistro) const AvisoRegistro(),
                  ],
                ),
              );
            },
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('Fechar')),
        ],
      );
}
