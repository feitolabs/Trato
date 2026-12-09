import 'package:flutter/material.dart';

/// Cria o estado "eu bloqueei esta pessoa" uma vez por abertura da tela (perfil ou chat) e o
/// reaproveita nas reconstruções, para não repetir `GET /v1/bloqueios`. Sem [usuarioId], o
/// [construir] recebe nulo.
class ComEstadoDoBloqueio extends StatefulWidget {
  const ComEstadoDoBloqueio({
    super.key,
    required this.usuarioId,
    required this.criar,
    required this.construir,
  });

  final String? usuarioId;
  final ValueNotifier<bool> Function(String usuarioId) criar;
  final Widget Function(BuildContext context, ValueNotifier<bool>? estado) construir;

  @override
  State<ComEstadoDoBloqueio> createState() => _ComEstadoDoBloqueioState();
}

class _ComEstadoDoBloqueioState extends State<ComEstadoDoBloqueio> {
  ValueNotifier<bool>? _estado;

  @override
  void initState() {
    super.initState();
    _criar();
  }

  @override
  void didUpdateWidget(ComEstadoDoBloqueio antigo) {
    super.didUpdateWidget(antigo);
    if (antigo.usuarioId != widget.usuarioId) _criar();
  }

  void _criar() {
    final id = widget.usuarioId;
    _estado = id == null || id.isEmpty ? null : widget.criar(id);
  }

  @override
  Widget build(BuildContext context) => widget.construir(context, _estado);
}
