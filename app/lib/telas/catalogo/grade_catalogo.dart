import 'package:flutter/material.dart';

import '../../componentes/componentes.dart';
import '../../dados/carregador.dart';
import '../../tema/tema.dart';
import '../comuns/estados.dart';
import '../comuns/foco_rolagem.dart';

/// Peças das 3 telas do catálogo (categorias, serviços e subcategorias): mesma grade, mesmo
/// cartão, mesma busca e mesmos estados. Só mostra; quem decide o que existe é o servidor.

/// 2 colunas no celular, 3 em tela média, 4 em tela larga.
int colunasDoCatalogo(double largura) =>
    largura >= 900 ? 4 : (largura >= 600 ? 3 : 2);

/// Cartão do catálogo: ícone, título (até 2 linhas) e descrição (até 2 linhas). Com
/// [selecionado] não nulo vira uma opção marcável (subcategorias), sem descrição.
class CartaoCatalogo extends StatelessWidget {
  const CartaoCatalogo({
    super.key,
    required this.icone,
    required this.titulo,
    required this.aoTocar,
    this.descricao,
    this.selecionado,
    this.rotuloAcessivel,
  });

  final IconData icone;
  final String titulo;
  final String? descricao;
  final VoidCallback aoTocar;

  /// Nulo = cartão de navegação; verdadeiro/falso = opção de seleção múltipla.
  final bool? selecionado;
  final String? rotuloAcessivel;

  @override
  Widget build(BuildContext context) {
    final c = context.cores;
    final raio = BorderRadius.circular(EspacosTrato.raioGrande);
    final marcado = selecionado ?? false;
    final opcao = selecionado != null;
    final descricaoTexto = descricao?.trim() ?? '';
    return Semantics(
      button: true,
      checked: opcao ? marcado : null,
      label: rotuloAcessivel ?? titulo,
      excludeSemantics: true,
      child: Material(
        color: marcado ? c.petroleo.withValues(alpha: 0.08) : c.superficie,
        shape: RoundedRectangleBorder(
          borderRadius: raio,
          side: BorderSide(
              color: marcado ? c.petroleo : c.borda, width: marcado ? 1.5 : 1),
        ),
        child: InkWell(
          borderRadius: raio,
          onTap: aoTocar,
          child: Padding(
            padding: const EdgeInsets.all(EspacosTrato.x3),
            child: opcao
                ? Row(
                    children: [
                      Icon(
                        marcado
                            ? Icons.check_circle
                            : Icons.radio_button_unchecked,
                        size: 24,
                        color: marcado ? c.petroleo : c.textoSecundario,
                      ),
                      const SizedBox(width: EspacosTrato.x2),
                      Expanded(
                        child: Text(
                          titulo,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TipografiaTrato.corpoForte,
                        ),
                      ),
                    ],
                  )
                : Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(icone, size: 28, color: c.petroleo),
                      const SizedBox(height: EspacosTrato.x2),
                      Text(
                        titulo,
                        textAlign: TextAlign.center,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TipografiaTrato.corpoForte,
                      ),
                      if (descricaoTexto.isNotEmpty) ...[
                        const SizedBox(height: EspacosTrato.x1),
                        Text(
                          descricaoTexto,
                          textAlign: TextAlign.center,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TipografiaTrato.corpoPequeno
                              .copyWith(color: c.textoSecundario),
                        ),
                      ],
                    ],
                  ),
          ),
        ),
      ),
    );
  }
}

/// Grade de cartões de mesma altura. [encolher] = dentro de outra rolagem (formulário).
class GradeCatalogo extends StatelessWidget {
  const GradeCatalogo({
    super.key,
    required this.cartoes,
    this.altura = 148,
    this.encolher = false,
  });

  final List<Widget> cartoes;
  final double altura;
  final bool encolher;

  @override
  Widget build(BuildContext context) {
    final escala = MediaQuery.textScalerOf(context).scale(1).clamp(1.0, 1.3);
    return LayoutBuilder(
      builder: (context, limites) {
        // A tela limita a largura do conteúdo; as colunas seguem a largura do aparelho.
        final largura = MediaQuery.sizeOf(context).width;
        return GridView.builder(
          shrinkWrap: encolher,
          physics: encolher
              ? const NeverScrollableScrollPhysics()
              : const AlwaysScrollableScrollPhysics(),
          padding: EdgeInsets.only(bottom: encolher ? 0 : EspacosTrato.x6),
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: colunasDoCatalogo(largura),
            mainAxisExtent: altura * escala,
            mainAxisSpacing: EspacosTrato.x3,
            crossAxisSpacing: EspacosTrato.x3,
          ),
          itemCount: cartoes.length,
          itemBuilder: (_, i) => cartoes[i],
        );
      },
    );
  }
}

/// Esqueleto enquanto o catálogo carrega: a mesma grade, com blocos no lugar dos cartões.
class EsqueletoGradeCatalogo extends StatelessWidget {
  const EsqueletoGradeCatalogo({super.key, this.quantidade = 8});

  final int quantidade;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      label: 'Carregando',
      child: PulsoEsqueleto(
        child: GradeCatalogo(
          cartoes: [
            for (var i = 0; i < quantidade; i++)
              const Align(
                alignment: Alignment.topCenter,
                child: BlocoEsqueleto(altura: 132),
              ),
          ],
        ),
      ),
    );
  }
}

/// Descrição curta, busca que filtra na própria tela, grade e o estado "nada encontrado".
/// [cartoes] recebe o termo já normalizado (vazio = tudo) e devolve os cartões a mostrar.
class PainelCatalogo extends StatefulWidget {
  const PainelCatalogo({
    super.key,
    required this.dica,
    required this.cartoes,
    this.descricao,
    this.tituloSemResultado = 'Nenhum serviço encontrado',
    this.altura = 148,
  });

  final String? descricao;
  final String dica;
  final List<Widget> Function(String termo) cartoes;
  final String tituloSemResultado;
  final double altura;

  @override
  State<PainelCatalogo> createState() => _PainelCatalogoState();
}

class _PainelCatalogoState extends State<PainelCatalogo> {
  final _campo = TextEditingController();

  @override
  void dispose() {
    _campo.dispose();
    super.dispose();
  }

  void _limpar() {
    _campo.clear();
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final termo = normalizarTextoBusca(_campo.text);
    final lista = widget.cartoes(termo);
    final recarregar = AtualizadorTela.de(context);
    final Widget resultado = lista.isEmpty
        ? EstadoVazio(
            icone: Icons.search_off,
            titulo: widget.tituloSemResultado,
            texto: 'Não achamos "${_campo.text.trim()}". Tente outro nome.',
            textoAcao: 'Limpar busca',
            aoAcao: _limpar,
          )
        : GradeCatalogo(cartoes: lista, altura: widget.altura);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (widget.descricao != null) ...[
          Text(
            widget.descricao!,
            style: TipografiaTrato.corpo
                .copyWith(color: context.cores.textoSecundario),
          ),
          const SizedBox(height: EspacosTrato.x3),
        ],
        TextField(
          controller: _campo,
          style: TipografiaTrato.corpo,
          textInputAction: TextInputAction.search,
          onChanged: (_) => setState(() {}),
          decoration: InputDecoration(
            hintText: widget.dica,
            prefixIcon: const Icon(Icons.search),
            suffixIcon: _campo.text.isEmpty
                ? null
                : IconButton(
                    tooltip: 'Limpar',
                    icon: const Icon(Icons.close, size: 20),
                    onPressed: _limpar,
                  ),
          ),
        ),
        const SizedBox(height: EspacosTrato.x4),
        Expanded(
          child: recarregar == null || lista.isEmpty
              ? resultado
              : RefreshIndicator(onRefresh: recarregar, child: resultado),
        ),
      ],
    );
  }
}
