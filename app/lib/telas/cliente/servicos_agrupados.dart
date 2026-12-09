import 'package:flutter/material.dart';

import '../../dados/catalogo_grupos.dart';
import '../../tema/tema.dart';
import '../comuns/foco_rolagem.dart';

/// Serviços do profissional agrupados pela categoria do catálogo (título + chips), com as
/// primeiras [maxCategorias] à vista e "Ver mais" para o resto. Se o catálogo não carregar ou
/// nenhum nome bater, mostra a lista simples de sempre: a tela nunca quebra por causa disso.
class ServicosAgrupados extends StatefulWidget {
  const ServicosAgrupados({
    super.key,
    required this.servicos,
    this.carregarGrupos,
    this.maxCategorias = 2,
  });

  final List<String> servicos;
  final Future<List<GrupoCatalogo>> Function()? carregarGrupos;
  final int maxCategorias;

  @override
  State<ServicosAgrupados> createState() => _ServicosAgrupadosState();
}

class _ServicosAgrupadosState extends State<ServicosAgrupados> {
  late final Future<List<GrupoCatalogo>> _grupos = _carregar();
  var _expandido = false;

  Future<List<GrupoCatalogo>> _carregar() async {
    try {
      return await widget.carregarGrupos?.call() ?? const [];
    } on Object {
      return const [];
    }
  }

  /// Categoria -> serviços dela que o profissional atende, na ordem do catálogo. O que não
  /// estiver no catálogo vai para "Outros serviços".
  List<(String, List<String>)> _agrupar(List<GrupoCatalogo> grupos) {
    final porNome = {
      for (final s in widget.servicos) normalizarTextoBusca(s): s
    };
    final usados = <String>{};
    final saida = <(String, List<String>)>[];
    for (final g in grupos) {
      final nomes = [
        for (final s in g.servicos)
          if (porNome.containsKey(normalizarTextoBusca(s.nome)) &&
              usados.add(normalizarTextoBusca(s.nome)))
            porNome[normalizarTextoBusca(s.nome)]!,
      ];
      if (nomes.isNotEmpty) saida.add((g.nome, nomes));
    }
    final resto = [
      for (final e in porNome.entries)
        if (!usados.contains(e.key)) e.value,
    ];
    if (saida.isNotEmpty && resto.isNotEmpty) {
      saida.add(('Outros serviços', resto));
    }
    return saida;
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<List<GrupoCatalogo>>(
      future: _grupos,
      builder: (context, snap) {
        final grupos = snap.data == null
            ? const <(String, List<String>)>[]
            : _agrupar(snap.data!);
        if (grupos.isEmpty) return _Chips(nomes: widget.servicos);
        final visiveis =
            _expandido ? grupos : grupos.take(widget.maxCategorias).toList();
        final resto = grupos.length - widget.maxCategorias;
        return Column(
          key: const Key('servicos-agrupados'),
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (final (titulo, nomes) in visiveis) ...[
              Text(titulo, style: TipografiaTrato.corpoForte),
              const SizedBox(height: EspacosTrato.x2),
              _Chips(nomes: nomes),
              const SizedBox(height: EspacosTrato.x3),
            ],
            if (resto > 0)
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton(
                  key: const Key('ver-mais-servicos'),
                  onPressed: () => setState(() => _expandido = !_expandido),
                  child: Text(
                    _expandido
                        ? 'Ver menos'
                        : 'Ver mais ($resto ${resto == 1 ? 'categoria' : 'categorias'})',
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}

class _Chips extends StatelessWidget {
  const _Chips({required this.nomes});

  final List<String> nomes;

  @override
  Widget build(BuildContext context) {
    return Wrap(
      spacing: EspacosTrato.x2,
      runSpacing: EspacosTrato.x2,
      children: [
        for (final nome in nomes)
          Chip(
            label: Text(nome, style: TipografiaTrato.corpoPequeno),
            backgroundColor: context.cores.superficie,
            side: BorderSide(color: context.cores.borda),
          ),
      ],
    );
  }
}
