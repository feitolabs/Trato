import 'package:flutter/material.dart';

import '../../dados/carregador.dart';
import '../../dados/catalogo_grupos.dart';
import '../../tema/tema.dart';
import '../cliente/modelos.dart';
import '../comuns/estados.dart';
import '../comuns/foco_rolagem.dart';

/// Todas as categorias ativas do catálogo, com busca por nome. Serve para explorar e também
/// para escolher a categoria do pedido ([titulo] muda). Só mostra o que o catálogo devolveu.
class TodasCategoriasTela extends StatelessWidget {
  const TodasCategoriasTela({
    super.key,
    required this.carregar,
    required this.aoEscolher,
    this.titulo = 'Todas as categorias',
    this.carregarGrupos,
  });

  /// Catálogo em níveis (categoria -> serviço). Nulo, vazio ou com falha = lista simples.
  final Future<List<GrupoCatalogo>> Function()? carregarGrupos;

  final Future<List<CategoriaServico>> Function() carregar;
  final ValueChanged<CategoriaServico> aoEscolher;
  final String titulo;

  @override
  Widget build(BuildContext context) {
    return MolduraTelaComum(
      titulo: titulo,
      child: CarregadorTela<(List<CategoriaServico>, List<GrupoCatalogo>)>(
        carregar: _carregarTudo,
        construir: (context, dados, _) {
          final (itens, grupos) = dados;
          final ordenadas = [...itens]
            ..sort((a, b) => compararAlfabeticoPtBr(a.nome, b.nome));
          if (ordenadas.isEmpty) {
            final recarregar = AtualizadorTela.de(context);
            const vazio = EstadoVazio(
              icone: Icons.grid_view,
              titulo: 'Nenhuma categoria por enquanto',
              texto: 'Quando houver serviços disponíveis, eles aparecem aqui.',
            );
            return recarregar == null
                ? vazio
                : RefreshIndicator(onRefresh: recarregar, child: vazio);
          }
          // Só entram os serviços que a lista do app permite (ex.: os do profissional convidado).
          final porId = {for (final c in ordenadas) c.id: c};
          final niveis = [
            for (final g in grupos)
              (
                grupo: g,
                servicos: [
                  for (final s in g.servicos)
                    if (porId[s.id] case final c?) (servico: s, categoria: c),
                ],
              ),
          ].where((n) => n.servicos.isNotEmpty).toList();
          return niveis.isEmpty
              ? _Grade(itens: ordenadas, aoEscolher: aoEscolher)
              : _Niveis(niveis: niveis, aoEscolher: aoEscolher);
        },
      ),
    );
  }

  Future<(List<CategoriaServico>, List<GrupoCatalogo>)> _carregarTudo() async {
    final grupos = _gruposOuNada();
    return (await carregar(), await grupos);
  }

  Future<List<GrupoCatalogo>> _gruposOuNada() async {
    try {
      return await carregarGrupos?.call() ?? const [];
    } on Object {
      return const [];
    }
  }
}

typedef _Servico = ({ServicoCatalogo servico, CategoriaServico categoria});
typedef _Nivel = ({GrupoCatalogo grupo, List<_Servico> servicos});

/// Passo 1: as categorias. A busca acha direto o serviço (por categoria, serviço ou item).
class _Niveis extends StatefulWidget {
  const _Niveis({required this.niveis, required this.aoEscolher});

  final List<_Nivel> niveis;
  final ValueChanged<CategoriaServico> aoEscolher;

  @override
  State<_Niveis> createState() => _NiveisState();
}

class _NiveisState extends State<_Niveis> {
  final _campo = TextEditingController();

  @override
  void dispose() {
    _campo.dispose();
    super.dispose();
  }

  void _abrir(_Nivel nivel) => Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => MolduraTelaComum(
            titulo: nivel.grupo.nome,
            child: ListView(
              children: [
                for (final s in nivel.servicos)
                  _LinhaServico(item: s, aoTocar: () => widget.aoEscolher(s.categoria)),
              ],
            ),
          ),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final termo = normalizarTextoBusca(_campo.text);
    bool combina(String texto) => normalizarTextoBusca(texto).contains(termo);
    final escala = MediaQuery.textScalerOf(context).scale(1).clamp(1.0, 1.3);
    final Widget resultado;
    if (termo.isEmpty) {
      resultado = GridView.builder(
        padding: const EdgeInsets.only(bottom: EspacosTrato.x6),
        gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
          maxCrossAxisExtent: 200,
          mainAxisExtent: 116 * escala,
          mainAxisSpacing: EspacosTrato.x3,
          crossAxisSpacing: EspacosTrato.x3,
        ),
        itemCount: widget.niveis.length,
        itemBuilder: (_, i) {
          final n = widget.niveis[i];
          return _Bloco(
            categoria: CategoriaServico(n.grupo.nome, n.servicos.first.categoria.icone),
            aoTocar: () => _abrir(n),
          );
        },
      );
    } else {
      final achados = [
        for (final n in widget.niveis)
          for (final s in n.servicos)
            if (combina(n.grupo.nome) ||
                combina(s.categoria.nome) ||
                s.servico.itens.any((i) => combina(i.nome)))
              s,
      ];
      resultado = achados.isEmpty
          ? EstadoVazio(
              icone: Icons.search_off,
              titulo: 'Nenhum serviço encontrado',
              texto: 'Não achamos "${_campo.text.trim()}". Tente outro nome.',
            )
          : ListView(
              children: [
                for (final s in achados)
                  _LinhaServico(item: s, aoTocar: () => widget.aoEscolher(s.categoria)),
              ],
            );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        TextField(
          controller: _campo,
          style: TipografiaTrato.corpo,
          textInputAction: TextInputAction.search,
          onChanged: (_) => setState(() {}),
          decoration: const InputDecoration(
            hintText: 'Buscar serviço',
            prefixIcon: Icon(Icons.search),
          ),
        ),
        const SizedBox(height: EspacosTrato.x4),
        Expanded(child: resultado),
      ],
    );
  }
}

/// Passo 2: um serviço, com uma amostra das subcategorias.
class _LinhaServico extends StatelessWidget {
  const _LinhaServico({required this.item, required this.aoTocar});

  final _Servico item;
  final VoidCallback aoTocar;

  @override
  Widget build(BuildContext context) {
    final itens = item.servico.itens;
    return Material(
      type: MaterialType.transparency,
      child: ListTile(
        key: ValueKey('servico-${item.servico.id}'),
        contentPadding: EdgeInsets.zero,
        leading: Icon(item.categoria.icone, color: context.cores.petroleo),
        title: Text(item.categoria.nome, style: TipografiaTrato.corpoForte),
        subtitle: itens.isEmpty
            ? null
            : Text(
                itens.map((i) => i.nome).join(', '),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TipografiaTrato.corpoPequeno
                    .copyWith(color: context.cores.textoSecundario),
              ),
        trailing: Icon(Icons.chevron_right, color: context.cores.petroleo),
        onTap: aoTocar,
      ),
    );
  }
}

class _Grade extends StatefulWidget {
  const _Grade({required this.itens, required this.aoEscolher});

  final List<CategoriaServico> itens;
  final ValueChanged<CategoriaServico> aoEscolher;

  @override
  State<_Grade> createState() => _GradeState();
}

class _GradeState extends State<_Grade> {
  final _campo = TextEditingController();

  @override
  void dispose() {
    _campo.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final termo = normalizarTextoBusca(_campo.text);
    final lista = [
      for (final c in widget.itens)
        if (termo.isEmpty ||
            normalizarTextoBusca(c.nome).contains(termo) ||
            normalizarTextoBusca(c.descricao).contains(termo))
          c,
    ];
    final escala = MediaQuery.textScalerOf(context).scale(1).clamp(1.0, 1.3);
    final recarregar = AtualizadorTela.de(context);
    final Widget resultado = lista.isEmpty
        ? EstadoVazio(
            icone: Icons.search_off,
            titulo: 'Nenhuma categoria encontrada',
            texto: 'Não achamos "${_campo.text.trim()}". Tente outro nome.',
          )
        : GridView.builder(
            physics: const AlwaysScrollableScrollPhysics(),
            padding: const EdgeInsets.only(bottom: EspacosTrato.x6),
            gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
              maxCrossAxisExtent: 200,
              mainAxisExtent: 116 * escala,
              mainAxisSpacing: EspacosTrato.x3,
              crossAxisSpacing: EspacosTrato.x3,
            ),
            itemCount: lista.length,
            itemBuilder: (_, i) => _Bloco(
              categoria: lista[i],
              aoTocar: () => widget.aoEscolher(lista[i]),
            ),
          );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        TextField(
          controller: _campo,
          style: TipografiaTrato.corpo,
          textInputAction: TextInputAction.search,
          onChanged: (_) => setState(() {}),
          decoration: InputDecoration(
            hintText: 'Buscar categoria',
            prefixIcon: const Icon(Icons.search),
            suffixIcon: _campo.text.isEmpty
                ? null
                : IconButton(
                    tooltip: 'Limpar',
                    icon: const Icon(Icons.close, size: 20),
                    onPressed: () {
                      _campo.clear();
                      setState(() {});
                    },
                  ),
          ),
        ),
        const SizedBox(height: EspacosTrato.x4),
        Expanded(
          child: recarregar == null
              ? resultado
              : RefreshIndicator(onRefresh: recarregar, child: resultado),
        ),
      ],
    );
  }
}

class _Bloco extends StatelessWidget {
  const _Bloco({required this.categoria, required this.aoTocar});

  final CategoriaServico categoria;
  final VoidCallback aoTocar;

  @override
  Widget build(BuildContext context) {
    final raio = BorderRadius.circular(EspacosTrato.raioGrande);
    return Semantics(
      button: true,
      label: 'Categoria ${categoria.nome}',
      excludeSemantics: true,
      child: Material(
        color: context.cores.superficie,
        shape: RoundedRectangleBorder(
          borderRadius: raio,
          side: BorderSide(color: context.cores.borda),
        ),
        child: InkWell(
          borderRadius: raio,
          onTap: aoTocar,
          child: Padding(
            padding: const EdgeInsets.all(EspacosTrato.x3),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(categoria.icone, size: 28, color: context.cores.petroleo),
                const SizedBox(height: EspacosTrato.x2),
                Flexible(
                  child: Text(
                    categoria.nome,
                    textAlign: TextAlign.center,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TipografiaTrato.corpoForte,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
