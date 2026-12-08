import 'package:flutter/material.dart';

import '../../componentes/componentes.dart';
import '../../dados/carregador.dart';
import '../../tema/tema.dart';
import '../comuns/estados.dart';
import '../profissional/dinheiro.dart';
import 'inicio_profissional_tela.dart' show CartaoPedidoAberto;
import 'modelos.dart';

/// Aba Pedidos do profissional: pedidos abertos (com filtros) e, ao lado, as conversas.
/// A lista e os filtros são os mesmos do Início; quem filtra é o backend.
class PedidosProfissionalTela extends StatefulWidget {
  const PedidosProfissionalTela({
    super.key,
    required this.pedidos,
    required this.conversas,
    this.carregando = false,
    this.filtrosAtivos = 0,
    this.aoAbrirFiltros,
    this.aoAbrirPedido,
    this.contratados = const [],
    this.aoAbrirContratado,
    this.finalizados = const [],
    this.aoAbrirFinalizado,
    this.orcamentosEnviados = const [],
    this.aoAbrirOrcamentoEnviado,
    this.aoAbrirMapa,
  });

  /// Abre o endereço no mapa do aparelho (recebe o texto do endereço).
  final ValueChanged<String>? aoAbrirMapa;

  /// Os orçamentos que o profissional enviou e a resposta do cliente (aguardando, aceito...).
  final List<OrcamentoEnviado> orcamentosEnviados;
  final ValueChanged<OrcamentoEnviado>? aoAbrirOrcamentoEnviado;

  final List<PedidoAberto> pedidos;

  /// Pedidos concluídos e cancelados: aba "Finalizados". Tocar abre o pedido (e, no concluído,
  /// "Avaliar cliente").
  final List<PedidoContratado> finalizados;
  final ValueChanged<PedidoContratado>? aoAbrirFinalizado;

  /// Pedidos que o cliente já aceitou (do aceite ao fim): não somem quando deixam de ser "abertos".
  final List<PedidoContratado> contratados;
  final ValueChanged<PedidoContratado>? aoAbrirContratado;

  /// Lista de conversas (aba "Conversas").
  final Widget conversas;
  final bool carregando;

  /// Quantos filtros estão ligados (para o contador do botão).
  final int filtrosAtivos;
  final VoidCallback? aoAbrirFiltros;
  final ValueChanged<PedidoAberto>? aoAbrirPedido;

  @override
  State<PedidosProfissionalTela> createState() => _PedidosProfissionalTelaState();
}

enum _Aba { abertos, orcamentos, andamento, finalizados, conversas }

class _PedidosProfissionalTelaState extends State<PedidosProfissionalTela> {
  var _aba = _Aba.abertos;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        bottom: false,
        child: ConteudoResponsivo(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const SizedBox(height: EspacosTrato.x4),
              Text('Pedidos', style: TipografiaTrato.tituloGrande),
              const SizedBox(height: EspacosTrato.x4),
              // Rola na horizontal: em tela estreita as abas não empilham nem quebram o nome.
              SingleChildScrollView(
                key: const Key('abas-pedidos'),
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    _Segmento(
                      texto: 'Abertos',
                      ativo: _aba == _Aba.abertos,
                      aoTocar: () => setState(() => _aba = _Aba.abertos),
                    ),
                    _Segmento(
                      texto: widget.orcamentosEnviados.isEmpty
                          ? 'Orçamentos'
                          : 'Orçamentos (${widget.orcamentosEnviados.length})',
                      ativo: _aba == _Aba.orcamentos,
                      aoTocar: () => setState(() => _aba = _Aba.orcamentos),
                    ),
                    _Segmento(
                      texto: widget.contratados.isEmpty
                          ? 'Em andamento'
                          : 'Em andamento (${widget.contratados.length})',
                      ativo: _aba == _Aba.andamento,
                      aoTocar: () => setState(() => _aba = _Aba.andamento),
                    ),
                    _Segmento(
                      key: const Key('aba-finalizados'),
                      texto: widget.finalizados.isEmpty
                          ? 'Finalizados'
                          : 'Finalizados (${widget.finalizados.length})',
                      ativo: _aba == _Aba.finalizados,
                      aoTocar: () => setState(() => _aba = _Aba.finalizados),
                    ),
                    _Segmento(
                      texto: 'Conversas',
                      ativo: _aba == _Aba.conversas,
                      aoTocar: () => setState(() => _aba = _Aba.conversas),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: EspacosTrato.x3),
              Expanded(
                child: switch (_aba) {
                  _Aba.conversas => widget.conversas,
                  _Aba.orcamentos => _orcamentos(),
                  _Aba.andamento => _andamento(),
                  _Aba.finalizados => _finalizados(),
                  _Aba.abertos => _abertos(),
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _orcamentos() {
    final recarregar = AtualizadorTela.de(context);
    Widget lista;
    if (widget.orcamentosEnviados.isEmpty) {
      lista = const EstadoVazio(
        icone: Icons.request_quote_outlined,
        titulo: 'Nenhum orçamento enviado',
        texto: 'Os orçamentos que você enviar aparecem aqui, com a resposta do cliente.',
      );
    } else {
      lista = ListView.separated(
        physics: recarregar != null ? const AlwaysScrollableScrollPhysics() : null,
        padding:
            EdgeInsets.only(bottom: BarraAbasFlutuante.folgaInferior(context) + EspacosTrato.x4),
        itemCount: widget.orcamentosEnviados.length,
        separatorBuilder: (_, __) => const SizedBox(height: EspacosTrato.x3),
        itemBuilder: (_, i) {
          final o = widget.orcamentosEnviados[i];
          final (rotulo, tipo) = switch (o.situacao) {
            'aceito' => ('Aceito pelo cliente', TipoStatus.sucesso),
            'aguardando' => ('Aguardando o cliente', TipoStatus.info),
            _ => ('Encerrado', TipoStatus.alerta),
          };
          final dias = o.prazoExecucaoDias;
          final prazoStr = dias == null ? '' : ' · $dias ${dias == 1 ? 'dia' : 'dias'}';
          return CartaoTrato(
            aoTocar: widget.aoAbrirOrcamentoEnviado == null
                ? null
                : () => widget.aoAbrirOrcamentoEnviado!(o),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(o.titulo, style: TipografiaTrato.tituloCartao),
                const SizedBox(height: EspacosTrato.x1),
                Text(
                  '${Dinheiro.formatar(o.valorCentavos)}$prazoStr${o.versao > 1 ? ' · versão ${o.versao}' : ''}',
                  style: TipografiaTrato.corpoForte,
                ),
                const SizedBox(height: EspacosTrato.x2),
                ChipStatus(texto: rotulo, tipo: tipo),
              ],
            ),
          );
        },
      );
    }
    return recarregar == null ? lista : RefreshIndicator(onRefresh: recarregar, child: lista);
  }

  Widget _andamento() {
    final recarregar = AtualizadorTela.de(context);
    Widget lista;
    if (widget.contratados.isEmpty) {
      lista = const EstadoVazio(
        icone: Icons.handyman_outlined,
        titulo: 'Nenhum pedido em andamento',
        texto:
            'Quando um cliente aceitar o seu orçamento, o pedido aparece aqui, do aceite até o fim.',
      );
    } else {
      lista = ListView.separated(
        physics: recarregar != null ? const AlwaysScrollableScrollPhysics() : null,
        padding:
            EdgeInsets.only(bottom: BarraAbasFlutuante.folgaInferior(context) + EspacosTrato.x4),
        itemCount: widget.contratados.length,
        separatorBuilder: (_, __) => const SizedBox(height: EspacosTrato.x3),
        itemBuilder: (_, i) {
          final c = widget.contratados[i];
          return CartaoTrato(
            aoTocar: widget.aoAbrirContratado == null ? null : () => widget.aoAbrirContratado!(c),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(c.titulo, style: TipografiaTrato.tituloCartao),
                if (c.cliente != null)
                  Text(
                    'Cliente: ${c.cliente}',
                    key: const ValueKey('cliente-do-pedido'),
                    style:
                        TipografiaTrato.corpoPequeno.copyWith(color: context.cores.textoSecundario),
                  ),
                const SizedBox(height: EspacosTrato.x1),
                Text(
                  c.situacao,
                  style: TipografiaTrato.corpoPequeno.copyWith(
                    color: c.aguardandoPagamento
                        ? context.cores.laranja
                        : context.cores.textoSecundario,
                  ),
                ),
                if (oQueFazerAgora(
                  c.estadoApi,
                  remoto: c.remoto,
                  jaAvaliou: c.jaAvaliou,
                  disputaRespondida: c.disputaRespondida,
                )
                    case final agora?) ...[
                  const SizedBox(height: EspacosTrato.x1),
                  Text(
                    'O que fazer agora: $agora',
                    key: const ValueKey('o-que-fazer-agora'),
                    style: TipografiaTrato.corpoPequeno.copyWith(
                      color: context.cores.petroleo,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ],
                if (c.quando != null) ...[
                  const SizedBox(height: EspacosTrato.x1),
                  Text(
                    c.quando!,
                    style: TipografiaTrato.legenda.copyWith(color: context.cores.textoSecundario),
                  ),
                ],
                const SizedBox(height: EspacosTrato.x2),
                if (c.remoto)
                  Row(
                    key: const ValueKey('modalidade-remoto'),
                    children: [
                      Icon(Icons.videocam_outlined, size: 18, color: context.cores.petroleo),
                      const SizedBox(width: EspacosTrato.x2),
                      Text('Atendimento remoto', style: TipografiaTrato.corpoPequeno),
                    ],
                  )
                else if (c.endereco != null) ...[
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(Icons.location_on_outlined, size: 18, color: context.cores.petroleo),
                      const SizedBox(width: EspacosTrato.x2),
                      Expanded(
                        child: Text(
                          c.endereco!,
                          key: const ValueKey('endereco-do-pedido'),
                          style: TipografiaTrato.corpoPequeno,
                        ),
                      ),
                    ],
                  ),
                  if (c.consultaMapa != null && widget.aoAbrirMapa != null)
                    Align(
                      alignment: Alignment.centerLeft,
                      child: BotaoLink(
                        texto: 'Abrir no mapa',
                        aoTocar: () => widget.aoAbrirMapa!(c.consultaMapa!),
                      ),
                    ),
                ] else
                  Text(
                    'O cliente ainda não informou o endereço: combine pelo chat.',
                    style: TipografiaTrato.legenda.copyWith(color: context.cores.textoSecundario),
                  ),
              ],
            ),
          );
        },
      );
    }
    return recarregar == null ? lista : RefreshIndicator(onRefresh: recarregar, child: lista);
  }

  Widget _finalizados() {
    final recarregar = AtualizadorTela.de(context);
    Widget lista;
    if (widget.finalizados.isEmpty) {
      lista = const EstadoVazio(
        icone: Icons.task_alt,
        titulo: 'Nenhum pedido finalizado',
        texto:
            'Os serviços concluídos ou cancelados aparecem aqui. Nos concluídos você avalia o cliente.',
      );
    } else {
      lista = ListView.separated(
        physics: recarregar != null ? const AlwaysScrollableScrollPhysics() : null,
        padding:
            EdgeInsets.only(bottom: BarraAbasFlutuante.folgaInferior(context) + EspacosTrato.x4),
        itemCount: widget.finalizados.length,
        separatorBuilder: (_, __) => const SizedBox(height: EspacosTrato.x3),
        itemBuilder: (_, i) {
          final c = widget.finalizados[i];
          final concluido = c.estadoApi == 'concluido';
          final prazo = c.prazoAvaliacao;
          final avaliar = concluido && !c.jaAvaliou && !prazo.encerrado;
          final ate = prazo.ate;
          return CartaoTrato(
            key: ValueKey('finalizado-${c.pedidoId}'),
            aoTocar: widget.aoAbrirFinalizado == null ? null : () => widget.aoAbrirFinalizado!(c),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(child: Text(c.titulo, style: TipografiaTrato.tituloCartao)),
                    const SizedBox(width: EspacosTrato.x2),
                    ChipStatus(
                      texto: concluido ? 'Concluído' : 'Cancelado',
                      tipo: concluido ? TipoStatus.sucesso : TipoStatus.alerta,
                    ),
                  ],
                ),
                if (c.cliente != null)
                  Text(
                    'Cliente: ${c.cliente}',
                    style:
                        TipografiaTrato.corpoPequeno.copyWith(color: context.cores.textoSecundario),
                  ),
                if (avaliar) ...[
                  const SizedBox(height: EspacosTrato.x2),
                  Text(
                    ate == null
                        ? 'Avalie o cliente: ganhe Tratinhos'
                        : 'Avalie o cliente até ${ate.day.toString().padLeft(2, '0')}/'
                            '${ate.month.toString().padLeft(2, '0')}: ganhe Tratinhos',
                    key: const ValueKey('avaliar-cliente-na-lista'),
                    style: TipografiaTrato.corpoPequeno.copyWith(
                      color: context.cores.petroleo,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ] else if (concluido) ...[
                  const SizedBox(height: EspacosTrato.x2),
                  Text(
                    c.jaAvaliou ? 'Cliente avaliado' : 'Prazo para avaliar encerrado',
                    style:
                        TipografiaTrato.corpoPequeno.copyWith(color: context.cores.textoSecundario),
                  ),
                ],
              ],
            ),
          );
        },
      );
    }
    return recarregar == null ? lista : RefreshIndicator(onRefresh: recarregar, child: lista);
  }

  Widget _abertos() {
    if (widget.carregando) return const EstadoCarregando();
    final recarregar = AtualizadorTela.de(context);
    final Widget conteudo = widget.pedidos.isEmpty
        ? EstadoVazio(
            icone: Icons.inbox_outlined,
            titulo: 'Nenhum pedido aberto',
            texto: widget.filtrosAtivos == 0
                ? 'Quando chegar um pedido da sua região e categoria, ele aparece aqui.'
                : 'Nenhum pedido combina com os filtros. Tente mudar ou limpar.',
          )
        : ListView.separated(
            physics: recarregar != null ? const AlwaysScrollableScrollPhysics() : null,
            padding: EdgeInsets.only(
                bottom: BarraAbasFlutuante.folgaInferior(context) + EspacosTrato.x4),
            itemCount: widget.pedidos.length,
            separatorBuilder: (_, __) => const SizedBox(height: EspacosTrato.x3),
            itemBuilder: (_, i) => CartaoPedidoAberto(
              pedido: widget.pedidos[i],
              aoTocar: widget.aoAbrirPedido == null
                  ? null
                  : () => widget.aoAbrirPedido!(widget.pedidos[i]),
            ),
          );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Align(
          alignment: Alignment.centerLeft,
          child: BotaoSecundario(
            texto: widget.filtrosAtivos == 0 ? 'Filtros' : 'Filtros (${widget.filtrosAtivos})',
            icone: Icons.tune,
            aoTocar: widget.aoAbrirFiltros,
          ),
        ),
        const SizedBox(height: EspacosTrato.x3),
        Expanded(
          child: recarregar == null
              ? conteudo
              : RefreshIndicator(onRefresh: recarregar, child: conteudo),
        ),
      ],
    );
  }
}

class _Segmento extends StatelessWidget {
  const _Segmento({super.key, required this.texto, required this.ativo, required this.aoTocar});

  final String texto;
  final bool ativo;
  final VoidCallback aoTocar;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(right: EspacosTrato.x2),
      child: Semantics(
        button: true,
        selected: ativo,
        child: Material(
          color: ativo ? context.cores.petroleo : context.cores.superficie,
          shape: StadiumBorder(
            side: BorderSide(color: ativo ? context.cores.petroleo : context.cores.borda),
          ),
          child: InkWell(
            customBorder: const StadiumBorder(),
            onTap: aoTocar,
            child: Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: EspacosTrato.x5,
                vertical: EspacosTrato.x3,
              ),
              child: Text(
                texto,
                maxLines: 1,
                softWrap: false,
                overflow: TextOverflow.ellipsis,
                style: TipografiaTrato.corpoForte.copyWith(
                  color: ativo ? context.cores.sobrePetroleo : context.cores.petroleo,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
