import '../comuns/contagem_avaliacoes.dart';
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';

import '../../componentes/componentes.dart';
import '../../tema/tema.dart';
import '../comuns/denuncia_folha.dart' show MenuDenunciar;
import '../pedido_novo/pecas_pedido.dart' show AvisoInfo;
import 'avatar_de_usuario.dart';
import 'chips_categorias.dart';
import 'avatar_iniciais.dart' show SeloVerificacao;
import 'cartao_avaliacao.dart';
import 'etiquetas_elogio.dart';
import 'modelos.dart';

/// Tela 10 do protótipo: perfil público do profissional. Só abre para quem tem
/// [Profissional.detalhe]. Abre da busca, da categoria e do orçamento.
///
/// O selo de verificação mostra só o que foi conferido no cadastro; a tela não promete
/// segurança. [aoPedirOrcamento] abre o Novo pedido; [aoVerAvaliacoes] abre a lista completa.
class PerfilProfissionalTela extends StatelessWidget {
  PerfilProfissionalTela({
    super.key,
    required this.profissional,
    this.aoPedirOrcamento,
    this.aoVerAvaliacoes,
    this.favoritoAtual,
    this.aoMudarFavorito,
    this.aoDenunciar,
    this.aoBloquear,
    this.bloqueado,
    this.aoDesbloquear,
  }) : assert(profissional.detalhe != null);

  /// Denunciar o perfil. Fica de fora quando é o próprio perfil de quem está vendo.
  final VoidCallback? aoDenunciar;

  /// Bloquear a pessoa (aparece junto de "Denunciar" no menu).
  final VoidCallback? aoBloquear;

  /// Verdadeiro quando quem vê já bloqueou esta pessoa (vem de GET /v1/bloqueios).
  final ValueListenable<bool>? bloqueado;
  final VoidCallback? aoDesbloquear;

  final Profissional profissional;
  final ValueChanged<Profissional>? aoPedirOrcamento;
  final ValueChanged<Profissional>? aoVerAvaliacoes;

  /// Coração de favorito: só aparece com os dois ligados (precisa de rota no backend).
  final Future<bool> Function()? favoritoAtual;
  final Future<void> Function(bool favorito)? aoMudarFavorito;

  static final ValueListenable<bool> _naoBloqueado = ValueNotifier<bool>(false);

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<bool>(
        valueListenable: bloqueado ?? _naoBloqueado,
        builder: (context, bloqueou, _) => _tela(context, bloqueou),
      );

  Widget _tela(BuildContext context, bool bloqueou) {
    final p = profissional;
    final d = p.detalhe!;
    return Scaffold(
      appBar: AppBar(
        actions: [
          if (favoritoAtual != null && aoMudarFavorito != null)
            _BotaoFavorito(atual: favoritoAtual!, aoMudar: aoMudarFavorito!),
          if (aoDenunciar != null)
            MenuDenunciar(
              aoDenunciar: aoDenunciar!,
              aoBloquear: aoBloquear,
              bloqueado: bloqueou,
              aoDesbloquear: aoDesbloquear,
            ),
        ],
      ),
      body: SafeArea(
        child: ConteudoResponsivo(
          child: SingleChildScrollView(
            padding: const EdgeInsets.only(bottom: EspacosTrato.x4),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (bloqueou) ...[
                  const AvisoInfo(
                    key: Key('aviso-bloqueado'),
                    texto: TextSpan(
                      text: 'Você bloqueou esta pessoa. Para pedir orçamento ou trocar mensagens, '
                          'desbloqueie no menu (três pontos).',
                    ),
                  ),
                  const SizedBox(height: EspacosTrato.x4),
                ],
                Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    AvatarDeUsuario(iniciais: p.iniciais, usuarioId: p.id, tamanho: 80),
                    const SizedBox(width: EspacosTrato.x4),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(p.nome, style: TipografiaTrato.tituloGrande),
                          const SizedBox(height: EspacosTrato.x1),
                          if (p.fundador)
                            Wrap(
                              spacing: EspacosTrato.x2,
                              runSpacing: EspacosTrato.x1,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: [
                                if (p.verificacao.isNotEmpty)
                                  SeloVerificacao(p.verificacao, conferidoEm: p.seloConferidoEm),
                                const SeloFundador(),
                              ],
                            )
                          else if (p.verificacao.isNotEmpty)
                            SeloVerificacao(p.verificacao, conferidoEm: p.seloConferidoEm),
                          const SizedBox(height: EspacosTrato.x1),
                          ChipsCategorias(categorias: p.especialidade),
                          const SizedBox(height: EspacosTrato.x1),
                          Text(
                            'no Trato desde ${d.noTratoDesde}',
                            style: TipografiaTrato.corpoPequeno
                                .copyWith(color: context.cores.textoSecundario),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: EspacosTrato.x5),
                // 12.3: com a contagem do servidor, vale o mínimo; sem ela, como antes.
                if (p.contagem?.novoNoTrato ??
                    (d.totalAvaliacoes == 0 || p.servicosConcluidos == 0)) ...[
                  Text(
                    p.verificacao.isNotEmpty
                        ? 'Novo no Trato · Identidade verificada'
                        : 'Novo no Trato',
                    key: const ValueKey('novo-no-trato'),
                    style: TipografiaTrato.corpoForte,
                  ),
                  if (p.contagem case final c?)
                    Text(
                      '${textoServicosConcluidos(p.servicosConcluidos)} · ${c.textoAvaliacoes}',
                      key: const ValueKey('contagem-novo'),
                      style: TipografiaTrato.corpoPequeno,
                    ),
                ] else
                  Row(
                    children: [
                      Expanded(
                        child: _Indicador(
                          rotulo: 'Nota',
                          valor: p.contagem != null && p.nota == 0 ? '—' : formatarNota(p.nota),
                          extra: '(${d.totalAvaliacoes})',
                        ),
                      ),
                      const SizedBox(width: EspacosTrato.x3),
                      Expanded(
                        child: _Indicador(
                          rotulo: 'Serviços concluídos',
                          valor: '${p.servicosConcluidos}',
                        ),
                      ),
                    ],
                  ),
                SeloRespostaReal(faixa: d.respondeEmFaixa),
                EtiquetasMaisElogiadas(etiquetas: d.etiquetasTop),
                if (p.servicosConcluidos >= 5 && d.temHistorico) ...[
                  const SizedBox(height: EspacosTrato.x3),
                  Row(
                    children: [
                      Expanded(
                        child: _Indicador(
                          rotulo: 'Taxa de conclusão',
                          valor: '${d.taxaConclusao}%',
                        ),
                      ),
                    ],
                  ),
                ],
                if (d.bio != null && d.bio!.isNotEmpty) ...[
                  const SizedBox(height: EspacosTrato.x6),
                  Text('Sobre', style: TipografiaTrato.titulo),
                  const SizedBox(height: EspacosTrato.x2),
                  Text(d.bio!, style: TipografiaTrato.corpo),
                ],
                if (d.servicos.isNotEmpty) ...[
                  const SizedBox(height: EspacosTrato.x6),
                  Text('Serviços', style: TipografiaTrato.titulo),
                  const SizedBox(height: EspacosTrato.x3),
                  Wrap(
                    spacing: EspacosTrato.x2,
                    runSpacing: EspacosTrato.x2,
                    children: [
                      for (final servico in d.servicos)
                        Chip(
                          label: Text(servico, style: TipografiaTrato.corpoPequeno),
                          backgroundColor: context.cores.superficie,
                          side: BorderSide(color: context.cores.borda),
                        ),
                    ],
                  ),
                ],
                const SizedBox(height: EspacosTrato.x6),
                Text('Verificações', style: TipografiaTrato.titulo),
                const SizedBox(height: EspacosTrato.x3),
                for (final v in d.verificacoes)
                  Padding(
                    padding: const EdgeInsets.only(bottom: EspacosTrato.x3),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Icon(Icons.check, size: 22, color: context.cores.verdeTexto),
                        const SizedBox(width: EspacosTrato.x3),
                        Expanded(child: Text(v, style: TipografiaTrato.corpo)),
                      ],
                    ),
                  ),
                Text(
                  'O selo mostra o que foi conferido no cadastro. Compare os orçamentos e '
                  'converse antes de decidir.',
                  style:
                      TipografiaTrato.corpoPequeno.copyWith(color: context.cores.textoSecundario),
                ),
                const SizedBox(height: EspacosTrato.x6),
                Text('Trabalhos', style: TipografiaTrato.titulo),
                const SizedBox(height: EspacosTrato.x3),
                if (d.fotosTrabalhos == 0 && d.trabalhos.isEmpty)
                  Text(
                    'Sem fotos de trabalhos ainda.',
                    style: TipografiaTrato.corpo.copyWith(color: context.cores.textoSecundario),
                  )
                else
                  Row(
                    children: [
                      for (var i = 0; i < d.fotosTrabalhos; i++) ...[
                        if (i > 0) const SizedBox(width: EspacosTrato.x3),
                        Expanded(
                          child: _FotoReservada(
                            legenda: i < d.trabalhos.length ? d.trabalhos[i] : 'Trabalho ${i + 1}',
                            url: i < d.fotosUrls.length ? d.fotosUrls[i] : null,
                          ),
                        ),
                      ],
                    ],
                  ),
                const SizedBox(height: EspacosTrato.x6),
                Row(
                  children: [
                    Expanded(child: Text('Avaliações', style: TipografiaTrato.titulo)),
                    if (aoVerAvaliacoes != null &&
                        (d.totalAvaliacoes > 3 || d.avaliacoes.length > 3))
                      BotaoLink(
                        texto:
                            'Ver todas (${d.totalAvaliacoes > d.avaliacoes.length ? d.totalAvaliacoes : d.avaliacoes.length})',
                        aoTocar: () => aoVerAvaliacoes!(p),
                      ),
                  ],
                ),
                const SizedBox(height: EspacosTrato.x2),
                for (final a in d.avaliacoes.take(3)) ...[
                  CartaoAvaliacao(avaliacao: a),
                  const SizedBox(height: EspacosTrato.x3),
                ],
              ],
            ),
          ),
        ),
      ),
      bottomNavigationBar: DecoratedBox(
        decoration: BoxDecoration(
          color: context.cores.sobrePetroleo,
          border: Border(top: BorderSide(color: context.cores.borda)),
        ),
        child: SafeArea(
          top: false,
          child: Padding(
            padding: EdgeInsets.fromLTRB(
              Responsivo.margemLateral(TamanhoTela.de(context)),
              EspacosTrato.x4,
              Responsivo.margemLateral(TamanhoTela.de(context)),
              EspacosTrato.x4,
            ),
            // heightFactor: a barra tem a altura do botão (ConteudoResponsivo ocuparia a tela toda).
            child: Center(
              heightFactor: 1,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: Responsivo.larguraMaximaConteudo),
                child: BotaoPrimario(
                  texto: 'Pedir orçamento ao ${p.primeiroNome}',
                  aoTocar: aoPedirOrcamento == null || bloqueou ? null : () => aoPedirOrcamento!(p),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _BotaoFavorito extends StatefulWidget {
  const _BotaoFavorito({required this.atual, required this.aoMudar});

  final Future<bool> Function() atual;
  final Future<void> Function(bool favorito) aoMudar;

  @override
  State<_BotaoFavorito> createState() => _BotaoFavoritoState();
}

class _BotaoFavoritoState extends State<_BotaoFavorito> {
  bool? _favorito;
  var _salvando = false;

  @override
  void initState() {
    super.initState();
    widget.atual().then((v) {
      if (mounted) setState(() => _favorito = v);
    }).catchError((Object _) {}); // sem rede: o coração só não aparece
  }

  Future<void> _alternar() async {
    final novo = !(_favorito ?? false);
    if (_salvando) return;
    setState(() => _salvando = true);
    try {
      await widget.aoMudar(novo);
      if (mounted) setState(() => _favorito = novo);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(const SnackBar(content: Text('Não foi possível salvar. Tente de novo.')));
      }
    } finally {
      if (mounted) setState(() => _salvando = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_favorito == null) return const SizedBox.shrink();
    return IconButton(
      tooltip: _favorito!
          ? 'Remover dos profissionais de confiança'
          : 'Salvar como profissional de confiança',
      onPressed: _alternar,
      icon: Icon(
        _favorito! ? Icons.favorite : Icons.favorite_border,
        color: context.cores.petroleo,
      ),
    );
  }
}

class _Indicador extends StatelessWidget {
  const _Indicador({required this.rotulo, required this.valor, this.extra});

  final String rotulo;
  final String valor;
  final String? extra;

  @override
  Widget build(BuildContext context) {
    return CartaoTrato(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Text(
              rotulo,
              maxLines: 1,
              style: TipografiaTrato.corpoPequeno.copyWith(color: context.cores.textoSecundario),
            ),
          ),
          const SizedBox(height: EspacosTrato.x1),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Text.rich(
              maxLines: 1,
              TextSpan(
                text: valor,
                style: TipografiaTrato.titulo,
                children: [
                  if (extra != null)
                    TextSpan(
                      text: ' $extra',
                      style: TipografiaTrato.corpoPequeno
                          .copyWith(color: context.cores.textoSecundario),
                    ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Espaço da foto de um trabalho do portfólio: quadrado azul-claro com a legenda. A foto em si
/// chega por URL assinada quando o portfólio tiver imagens.
class _FotoReservada extends StatelessWidget {
  const _FotoReservada({required this.legenda, this.url});

  final String legenda;
  final String? url;

  @override
  Widget build(BuildContext context) {
    final imagem = construirImagemReal(url);
    return ToquePreviewImagem(
      referencia: url ?? legenda,
      legenda: legenda,
      child: AspectRatio(
        aspectRatio: 1,
        child: Container(
          alignment: Alignment.bottomLeft,
          clipBehavior: imagem != null ? Clip.antiAlias : Clip.none,
          padding: imagem != null ? EdgeInsets.zero : const EdgeInsets.all(EspacosTrato.x2),
          decoration: BoxDecoration(
            color: context.cores.azulSuave,
            borderRadius: BorderRadius.circular(EspacosTrato.raio),
          ),
          child: imagem ??
              Semantics(
                label: 'Trabalho: $legenda',
                child: Text(
                  legenda,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TipografiaTrato.corpoPequeno.copyWith(
                    color: context.cores.petroleo,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
        ),
      ),
    );
  }
}

class CartaoAvaliacao extends StatelessWidget {
  const CartaoAvaliacao({super.key, required this.avaliacao});

  final Avaliacao avaliacao;

  @override
  Widget build(BuildContext context) => CartaoAvaliacaoVisual(
        avaliacao: avaliacao,
        rotuloResposta: 'Resposta do profissional',
      );
}
