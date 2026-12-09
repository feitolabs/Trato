import 'package:flutter/material.dart';

import '../../dados/carregador.dart';
import '../../dados/catalogo_grupos.dart';
import '../../dados/repositorios_catalogo_api.dart' show iconeDoGrupo;
import '../cliente/modelos.dart';
import '../comuns/estados.dart';
import '../comuns/foco_rolagem.dart';
import 'grade_catalogo.dart';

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
        esqueleto: (_) => const EsqueletoGradeCatalogo(),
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
  void _abrir(_Nivel nivel) => Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => MolduraTelaComum(
            titulo: nivel.grupo.nome,
            child: PainelCatalogo(
              descricao: 'Escolha o serviço que você precisa.',
              dica: 'Buscar serviço',
              cartoes: (termo) => _cartoesDeServicos([
                for (final s in nivel.servicos)
                  if (termo.isEmpty || _servicoCombina(s, termo)) s,
              ], widget.aoEscolher),
            ),
          ),
        ),
      );

  @override
  Widget build(BuildContext context) {
    return PainelCatalogo(
      descricao: 'Escolha uma categoria para ver os serviços.',
      dica: 'Buscar serviço',
      tituloSemResultado: 'Nenhum serviço encontrado',
      cartoes: (termo) {
        if (termo.isEmpty) {
          return [
            for (final n in widget.niveis)
              CartaoCatalogo(
                key: ValueKey('categoria-${n.grupo.id}'),
                icone: iconeDoGrupo(n.grupo.slug) ?? n.servicos.first.categoria.icone,
                titulo: n.grupo.nome,
                descricao: n.servicos.map((s) => s.categoria.nome).join(', '),
                rotuloAcessivel: 'Categoria ${n.grupo.nome}',
                aoTocar: () => _abrir(n),
              ),
          ];
        }
        return _cartoesDeServicos([
          for (final n in widget.niveis)
            for (final s in n.servicos)
              if (normalizarTextoBusca(n.grupo.nome).contains(termo) ||
                  _servicoCombina(s, termo))
                s,
        ], widget.aoEscolher);
      },
    );
  }
}

bool _servicoCombina(_Servico s, String termo) =>
    normalizarTextoBusca(s.categoria.nome).contains(termo) ||
    s.servico.itens.any((i) => normalizarTextoBusca(i.nome).contains(termo));

List<Widget> _cartoesDeServicos(List<_Servico> servicos, ValueChanged<CategoriaServico> aoEscolher) => [
      for (final s in servicos)
        CartaoCatalogo(
          key: ValueKey('servico-${s.servico.id}'),
          icone: s.categoria.icone,
          titulo: s.categoria.nome,
          descricao: s.servico.itens.map((i) => i.nome).join(', '),
          rotuloAcessivel: 'Serviço ${s.categoria.nome}',
          aoTocar: () => aoEscolher(s.categoria),
        ),
    ];

/// Servidor sem o catálogo em níveis: a lista simples de categorias, na mesma grade.
class _Grade extends StatelessWidget {
  const _Grade({required this.itens, required this.aoEscolher});

  final List<CategoriaServico> itens;
  final ValueChanged<CategoriaServico> aoEscolher;

  @override
  Widget build(BuildContext context) {
    return PainelCatalogo(
      descricao: 'Escolha uma categoria.',
      dica: 'Buscar categoria',
      tituloSemResultado: 'Nenhuma categoria encontrada',
      altura: 124,
      cartoes: (termo) => [
        for (final c in itens)
          if (termo.isEmpty ||
              normalizarTextoBusca(c.nome).contains(termo) ||
              normalizarTextoBusca(c.descricao).contains(termo))
            CartaoCatalogo(
              icone: c.icone,
              titulo: c.nome,
              rotuloAcessivel: 'Categoria ${c.nome}',
              aoTocar: () => aoEscolher(c),
            ),
      ],
    );
  }
}
