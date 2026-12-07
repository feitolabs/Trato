import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../componentes/componentes.dart';
import '../../dados/carregador.dart';
import '../../dados/erros.dart';
import '../../dispositivo/abrir_link.dart';
import '../../tema/tema.dart';
import '../comuns/formato_aparelho.dart';
import '../comuns/prazo_avaliacao.dart';
import 'atendimento.dart';
import 'modelos.dart';
import 'pecas.dart';
import 'recursos_mvp.dart';

/// Tela 16 — Serviço em execução. Centraliza acompanhamento, código, chat, contrato e aditivos.
class PedidoExecucaoTela extends StatefulWidget {
  const PedidoExecucaoTela({
    super.key,
    required this.pedido,
    this.aoAprovarAditivo,
    this.aoRecusarAditivo,
    this.aoTocarSos,
    this.aoConversar,
    this.aoVerConclusao,
    this.aoVerNota,
    this.aoVerAditivo,
    this.aoVerContrato,
    this.aoAbrirProblema,
    this.textoAbrirProblema = 'Relatar problema',
    this.aoCancelarPedido,
    this.aoDesistir,
    this.secaoAusencia,
    this.secaoContestacao,
    this.secaoEstorno,
    this.secaoForcaMaior,
    this.secaoGarantiaRelato,
    this.secaoAcordo,
    this.secaoPedidosInfo,
    this.secaoDocumentos,
    this.textoDesistir = 'Desistir do pedido',
    this.aoRemarcarVisita,
    this.aoPagar,
    this.aoAvaliar,
    this.textoAvaliar = 'Avaliar',
    this.comoProfissional = false,
    this.aoVerGarantia,
    this.aoBaixarComprovante,
    this.aoRepetirServico,
    this.aoBuscarOutroProfissional,
    this.secaoReagendamento,
    this.aoCompartilharAtendimento,
    this.aoSosEmergencia,
    this.aoAjuda,
    this.atualizarAditivoLocalmente = true,
  });

  /// Botão "Ajuda" do atendimento: central de ajuda com o relato deste pedido.
  final VoidCallback? aoAjuda;

  /// Termos 7.7: cria pedido de substituição quando cancelado pelo profissional/ausência.
  final Future<void> Function()? aoBuscarOutroProfissional;

  /// Ação principal por estado: `Pagar` (orçamento aceito), `Avaliar` e `Ver garantia`
  /// (finalizado). `Confirmar serviço` usa [aoVerConclusao]. Sem o callback, a ação não aparece.
  final VoidCallback? aoPagar;
  final VoidCallback? aoAvaliar;

  /// A tela é do PROFISSIONAL: os textos falam do cliente ("Aguardando a confirmação do cliente"),
  /// não de "você".
  final bool comoProfissional;

  /// Textos que a API monta do ponto de vista do cliente, trocados para o profissional.
  String _doPonto(String texto) {
    if (!comoProfissional) return texto;
    return switch (texto) {
      'Aguardando o pagamento' => 'Aguardando o pagamento do cliente',
      'Confirme o serviço' => 'Aguardando o cliente confirmar o serviço',
      'Aguardando sua confirmação' => 'Aguardando a confirmação do cliente',
      _ => texto,
    };
  }

  /// O rótulo do botão de avaliar: "Avaliar" (cliente avalia o profissional) ou "Avaliar cliente".
  final String textoAvaliar;
  final VoidCallback? aoVerGarantia;

  /// Baixa o comprovante (PDF) do pedido concluído. Só aparece com o pedido `concluido`.
  final VoidCallback? aoBaixarComprovante;

  /// "Repetir este serviço" (serviço recorrente): só no pedido `concluido`.
  final VoidCallback? aoRepetirServico;

  /// Reagendamento dentro do pedido (botão "Reagendar" ou proposta pendente). Quem monta a tela
  /// só passa nos estados pago/agendado.
  final Widget? secaoReagendamento;
  final VoidCallback? aoCompartilharAtendimento;
  final VoidCallback? aoSosEmergencia;

  final PedidoEmExecucao pedido;
  final VoidCallback? aoAprovarAditivo;
  final VoidCallback? aoRecusarAditivo;
  final VoidCallback? aoTocarSos;
  final VoidCallback? aoConversar;
  final VoidCallback? aoVerConclusao;

  /// Abrem a nota de materiais e o aditivo do pedido (quem liga as telas é o `rotas.dart`).
  final VoidCallback? aoVerNota;
  final VoidCallback? aoVerAditivo;
  final VoidCallback? aoVerContrato;
  final VoidCallback? aoAbrirProblema;
  final String textoAbrirProblema;
  final VoidCallback? aoCancelarPedido;

  /// Termos 7.2: "Desistir do pedido" (ou ver o comprovante), quando o servidor tem a rota.
  final VoidCallback? aoDesistir;

  /// Termos 7.6: o registro de cliente ausente deste pedido.
  final Widget? secaoAusencia;

  /// Decisão da disputa e contestação (a seção some sozinha quando não há decisão).
  final Widget? secaoContestacao;

  /// Termos 6.10: status e prazo do estorno (só o cliente).
  final Widget? secaoEstorno;
  final Widget? secaoForcaMaior;

  /// Termos 8.3 e 8.5: relato na garantia (cliente) ou a resposta do profissional.
  final Widget? secaoGarantiaRelato;

  /// Proposta de devolução ou acordo da disputa (Termos 8.2).
  final Widget? secaoAcordo;
  final Widget? secaoPedidosInfo;

  /// Comprovante e cópia dos Termos (5.3), só para o cliente com pagamento confirmado.
  final Widget? secaoDocumentos;
  final String textoDesistir;
  final VoidCallback? aoRemarcarVisita;
  final bool atualizarAditivoLocalmente;

  @override
  State<PedidoExecucaoTela> createState() => _PedidoExecucaoTelaState();
}

class _PedidoExecucaoTelaState extends State<PedidoExecucaoTela> {
  late Aditivo? _aditivo = widget.pedido.aditivo;

  @override
  void didUpdateWidget(covariant PedidoExecucaoTela oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.pedido.aditivo != oldWidget.pedido.aditivo) {
      _aditivo = widget.pedido.aditivo;
    }
  }

  String _textoResumoAtendimento(PedidoEmExecucao pedido) {
    final partes = <String>[
      'Atendimento Trato (${pedido.numero})',
      if ((pedido.profissionalNome ?? '').isNotEmpty) 'Profissional: ${pedido.profissionalNome}',
      if ((pedido.visita ?? '').isNotEmpty) 'Horário: ${pedido.visita}',
      if ((pedido.enderecoResumo ?? '').isNotEmpty) 'Endereço: ${pedido.enderecoResumo}',
    ];
    return partes.join('\n');
  }

  Future<void> _abrirResumoCompartilhamento(PedidoEmExecucao pedido) async {
    final resumo = _textoResumoAtendimento(pedido);
    await showModalBottomSheet<void>(
      context: context,
      builder: (folha) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(EspacosTrato.x5),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Compartilhar atendimento', style: TipografiaTrato.titulo),
              const SizedBox(height: EspacosTrato.x3),
              Text(resumo, style: TipografiaTrato.corpo),
              const SizedBox(height: EspacosTrato.x4),
              BotaoPrimario(
                texto: 'Copiar resumo',
                aoTocar: () async {
                  await Clipboard.setData(ClipboardData(text: resumo));
                  if (folha.mounted) Navigator.of(folha).pop();
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _abrirConfirmacaoSos(PedidoEmExecucao pedido) =>
      mostrarEmergencia(context, _textoResumoAtendimento(pedido));

  void _decidir(EstadoAditivo estado, VoidCallback? aviso) {
    if (widget.atualizarAditivoLocalmente) {
      setState(() => _aditivo = _aditivo?.comEstado(estado));
    }
    aviso?.call();
  }

  /// "Ver garantia ou pedir retrabalho" como link só quando a ação principal NÃO é "Ver garantia"
  /// (o que acontece depois de avaliar): assim existe um único acesso à garantia.
  bool _substituindo = false;
  String? _erroSubstituir;

  Future<void> _substituir() async {
    final acao = widget.aoBuscarOutroProfissional;
    if (acao == null || _substituindo) return;
    setState(() {
      _substituindo = true;
      _erroSubstituir = null;
    });
    try {
      await acao();
    } on Object catch (e) {
      if (!mounted) return;
      setState(() => _erroSubstituir = mensagemErroTrato(e));
    } finally {
      if (mounted) setState(() => _substituindo = false);
    }
  }

  bool _linkGarantia(PedidoEmExecucao pedido) =>
      widget.aoVerGarantia != null &&
      pedido.estadoApi == 'concluido' &&
      !pedido.jaAvaliou &&
      !pedido.prazoAvaliacao.encerrado &&
      widget.aoAvaliar != null;

  /// UMA ação principal por estado (o que o cliente faz agora). Sem callback, sem botão.
  Widget? _acaoPrincipal(PedidoEmExecucao pedido) {
    switch (pedido.estadoApi) {
      case 'orcamento_aceito':
        final pagar = widget.aoPagar;
        return pagar == null
            ? null
            : BotaoPrimario(key: const ValueKey('acao-principal'), texto: 'Pagar', aoTocar: pagar);
      case 'em_confirmacao':
        final ver = widget.aoVerConclusao;
        return ver == null
            ? null
            : BotaoPrimario(
                key: const ValueKey('acao-principal'),
                texto: 'Confirmar serviço',
                aoTocar: ver,
              );
      case 'concluido':
        final avaliar = widget.aoAvaliar;
        if (!pedido.jaAvaliou && !pedido.prazoAvaliacao.encerrado && avaliar != null) {
          return BotaoPrimario(
            key: const ValueKey('acao-principal'),
            texto: widget.textoAvaliar,
            aoTocar: avaliar,
          );
        }
        final garantia = widget.aoVerGarantia;
        return garantia == null
            ? null
            : BotaoPrimario(
                key: const ValueKey('acao-principal'),
                texto: 'Ver garantia',
                aoTocar: garantia,
              );
      case 'cancelado':
        if (widget.comoProfissional ||
            !pedido.canceladoPorProfissional ||
            widget.aoBuscarOutroProfissional == null) {
          return null;
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            BotaoPrimario(
              key: const ValueKey('buscar-outro-profissional'),
              texto: 'Buscar outro profissional',
              carregando: _substituindo,
              aoTocar: _substituir,
            ),
            if (_erroSubstituir != null) ...[
              const SizedBox(height: EspacosTrato.x2),
              Text(
                _erroSubstituir!,
                key: const ValueKey('erro-substituir-pedido'),
                style: TipografiaTrato.corpoPequeno.copyWith(
                  color: context.cores.vermelhoTexto,
                ),
              ),
            ],
          ],
        );
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final pedido = widget.pedido;
    final recarregar = AtualizadorTela.de(context);
    final emAtendimento = estadosDeAtendimento.contains(pedido.estadoApi);
    final lista = ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.only(bottom: EspacosTrato.x4),
      children: [
        _Topo(numero: pedido.numero, aoTocarSos: widget.aoTocarSos),
        const SizedBox(height: EspacosTrato.x3),
        if (emAtendimento) ...[
          CabecalhoAtendimento(
            status: statusDeAtendimento(pedido.estadoApi),
            horario: pedido.visita,
            papel: widget.comoProfissional ? 'Cliente' : 'Profissional',
            nome: widget.comoProfissional ? null : pedido.profissionalNome,
            usuarioId: widget.comoProfissional ? null : pedido.profissionalId,
          ),
          const SizedBox(height: EspacosTrato.x4),
        ],
        Text(
          (pedido.categoriaNome ?? '').isNotEmpty
              ? pedido.categoriaNome!
              : widget._doPonto(pedido.titulo),
          key: const ValueKey('titulo-pedido'),
          style: TipografiaTrato.tituloGrande,
        ),
        if ((pedido.categoriaNome ?? '').isNotEmpty) ...[
          if ((pedido.descricao ?? '').isNotEmpty) ...[
            const SizedBox(height: EspacosTrato.x1),
            Text(
              pedido.descricao!,
              key: const ValueKey('descricao-pedido'),
              style: TipografiaTrato.corpo.copyWith(color: context.cores.textoSecundario),
            ),
          ],
          const SizedBox(height: EspacosTrato.x2),
          Text(widget._doPonto(pedido.titulo),
              key: const ValueKey('situacao-pedido'), style: TipografiaTrato.corpoForte),
        ],
        const SizedBox(height: EspacosTrato.x3),
        Wrap(
          spacing: EspacosTrato.x2,
          runSpacing: EspacosTrato.x2,
          children: [
            if (pedido.estadoApi != 'concluido' && pedido.estadoApi != 'cancelado')
              if (pedido.pagamentoConfirmado)
                const ChipStatus(
                  texto: 'Pagamento protegido: fica guardado até o serviço ser confirmado.',
                  tipo: TipoStatus.info,
                  icone: Icons.lock_outline,
                )
              else
                ChipStatus(
                  texto: widget._doPonto('Aguardando o pagamento'),
                  tipo: TipoStatus.alerta,
                  icone: Icons.schedule,
                ),
            if (pedido.remoto)
              const ChipStatus(
                key: ValueKey('selo-remoto'),
                texto: 'Remoto',
                tipo: TipoStatus.info,
                icone: Icons.videocam_outlined,
              ),
            if (pedido.urgente)
              const ChipStatus(
                key: ValueKey('selo-urgente'),
                texto: 'Urgente',
                tipo: TipoStatus.destaque,
              ),
          ],
        ),
        if (pedido.etapas.isNotEmpty &&
            !const {'aberto', 'reservado'}.contains(pedido.estadoApi)) ...[
          const SizedBox(height: EspacosTrato.x5),
          Text('Linha do tempo', style: TipografiaTrato.titulo),
          const SizedBox(height: EspacosTrato.x4),
          LinhaDoTempo(
            etapas: [
              for (final e in pedido.etapas)
                EtapaLinhaDoTempo(
                  titulo: widget._doPonto(e.titulo),
                  detalhe: e.detalhe,
                  estado: e.estado,
                ),
            ],
          ),
        ],
        if (pedido.visita != null || pedido.prazoConfirmacao != null) ...[
          const SizedBox(height: EspacosTrato.x3),
          if (pedido.visita != null)
            Text(
              pedido.remoto ? 'Início combinado: ${pedido.visita}' : 'Visita: ${pedido.visita}',
              key: const ValueKey('visita-marcada'),
              style: TipografiaTrato.corpoForte,
            ),
          if (pedido.prazoConfirmacao != null)
            Text(
              pedido.prazoConfirmacao!,
              key: const ValueKey('prazo-confirmacao'),
              style: TipografiaTrato.corpoPequeno.copyWith(color: context.cores.textoSecundario),
            ),
        ],
        if (widget.secaoAusencia != null) widget.secaoAusencia!,
        if (widget.secaoAcordo != null) widget.secaoAcordo!,
        if (widget.secaoPedidosInfo != null) widget.secaoPedidosInfo!,
        if (widget.secaoContestacao != null) widget.secaoContestacao!,
        if (widget.secaoEstorno != null) widget.secaoEstorno!,
        if (widget.secaoForcaMaior != null) widget.secaoForcaMaior!,
        if (widget.secaoGarantiaRelato != null) widget.secaoGarantiaRelato!,
        if (pedido.codigoInicio != null && pedido.estadoApi != 'em_disputa') ...[
          const SizedBox(height: EspacosTrato.x4),
          CartaoTrato(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Código de início', style: TipografiaTrato.tituloCartao),
                const SizedBox(height: EspacosTrato.x2),
                Semantics(
                  label: 'Código de início ${pedido.codigoInicio!.split('').join(' ')}',
                  child: ExcludeSemantics(
                    child: Text(pedido.codigoInicio!, style: TipografiaTrato.tituloGrande),
                  ),
                ),
                const SizedBox(height: EspacosTrato.x1),
                Text(
                  pedido.remoto
                      ? 'Passe este código ao profissional quando o atendimento começar. '
                          'Não envie o código por mensagem.'
                      : 'Passe este código ao profissional quando ele chegar. '
                          'Não envie o código por mensagem.',
                  style: TipografiaTrato.corpoPequeno.copyWith(
                    color: context.cores.textoSecundario,
                  ),
                ),
              ],
            ),
          ),
        ],
        if (pedido.codigoConclusao != null) ...[
          const SizedBox(height: EspacosTrato.x4),
          CartaoTrato(
            key: const ValueKey('codigo-de-conclusao'),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Código de conclusão', style: TipografiaTrato.tituloCartao),
                const SizedBox(height: EspacosTrato.x2),
                Semantics(
                  label: 'Código de conclusão ${pedido.codigoConclusao!.split('').join(' ')}',
                  child: ExcludeSemantics(
                    child: Text(pedido.codigoConclusao!, style: TipografiaTrato.tituloGrande),
                  ),
                ),
                const SizedBox(height: EspacosTrato.x1),
                Text(
                  'Quando o serviço estiver pronto, passe este código ao profissional '
                  'para ele concluir. Não envie o código por mensagem.',
                  style: TipografiaTrato.corpoPequeno.copyWith(
                    color: context.cores.textoSecundario,
                  ),
                ),
              ],
            ),
          ),
        ],
        if (pedido.entregaRemota case final entrega? when entrega.temConteudo) ...[
          const SizedBox(height: EspacosTrato.x4),
          _CartaoEntregaRemota(entrega: entrega),
        ],
        if (_acaoPrincipal(pedido) case final principal?) ...[
          const SizedBox(height: EspacosTrato.x4),
          principal,
        ],
        // Termos 12.1: até quando dá para avaliar (ou que o prazo terminou).
        if (pedido.estadoApi == 'concluido' &&
            !pedido.jaAvaliou &&
            widget.aoAvaliar != null &&
            (pedido.prazoAvaliacao.encerrado || pedido.prazoAvaliacao.ate != null)) ...[
          const SizedBox(height: EspacosTrato.x2),
          Text(
            pedido.prazoAvaliacao.encerrado
                ? textoPrazoEncerrado
                : textoAvaliarAte(pedido.prazoAvaliacao.ate!),
            key: const ValueKey('prazo-avaliacao'),
            textAlign: TextAlign.center,
            style: TipografiaTrato.corpoPequeno.copyWith(color: context.cores.textoSecundario),
          ),
        ],
        if (!pedido.remoto && pedido.estadoApi == 'em_andamento') ...[
          const SizedBox(height: EspacosTrato.x4),
          Wrap(
            spacing: EspacosTrato.x3,
            runSpacing: EspacosTrato.x2,
            children: [
              OutlinedButton.icon(
                key: const ValueKey('botao-compartilhar-atendimento'),
                onPressed:
                    widget.aoCompartilharAtendimento ?? () => _abrirResumoCompartilhamento(pedido),
                icon: const Icon(Icons.share_outlined, size: 18),
                label: const Text('Compartilhar atendimento'),
              ),
            ],
          ),
        ],
        if (_aditivo != null) ...[
          const SizedBox(height: EspacosTrato.x4),
          CartaoAditivo(
            aditivo: _aditivo!,
            aoRecusar: () => _decidir(EstadoAditivo.recusado, widget.aoRecusarAditivo),
            aoAprovar: () => _decidir(EstadoAditivo.aprovado, widget.aoAprovarAditivo),
          ),
        ],
        if (widget.secaoReagendamento != null) ...[
          const SizedBox(height: EspacosTrato.x3),
          widget.secaoReagendamento!,
        ],
        if ((widget.aoRemarcarVisita != null &&
                widget.secaoReagendamento == null &&
                !(pedido.remoto && pedido.estadoApi == 'agendado')) ||
            _linkGarantia(pedido) ||
            (widget.aoBaixarComprovante != null && pedido.estadoApi == 'concluido') ||
            (widget.aoRepetirServico != null && pedido.estadoApi == 'concluido') ||
            widget.aoVerContrato != null ||
            widget.aoVerNota != null ||
            widget.aoVerAditivo != null) ...[
          const SizedBox(height: EspacosTrato.x3),
          Wrap(
            spacing: EspacosTrato.x3,
            runSpacing: EspacosTrato.x1,
            children: [
              if (widget.aoRemarcarVisita != null &&
                  widget.secaoReagendamento == null &&
                  !(pedido.remoto && pedido.estadoApi == 'agendado'))
                BotaoLink(
                  texto: pedido.remoto
                      ? 'Combinar início'
                      : (pedido.estadoApi == 'agendado'
                          ? 'Remarcar visita'
                          : 'Sugerir horário da visita'),
                  aoTocar: widget.aoRemarcarVisita!,
                ),
              if (_linkGarantia(pedido))
                BotaoLink(
                  key: const ValueKey('ver-garantia'),
                  texto: 'Ver garantia ou pedir retrabalho',
                  aoTocar: widget.aoVerGarantia!,
                ),
              if (widget.aoRepetirServico != null && pedido.estadoApi == 'concluido')
                BotaoLink(
                  key: const ValueKey('repetir-servico'),
                  texto: 'Repetir este serviço',
                  aoTocar: widget.aoRepetirServico!,
                ),
              if (widget.aoBaixarComprovante != null && pedido.estadoApi == 'concluido')
                BotaoLink(
                  key: const ValueKey('baixar-comprovante'),
                  texto: 'Baixar recibo (PDF)',
                  aoTocar: widget.aoBaixarComprovante!,
                ),
              if (widget.aoVerContrato != null)
                BotaoLink(
                  texto: 'Ver contrato do serviço',
                  aoTocar: widget.aoVerContrato!,
                ),
              if (widget.aoVerNota != null && !pedido.remoto)
                BotaoLink(
                  texto: 'Ver nota de materiais',
                  aoTocar: widget.aoVerNota!,
                ),
              if (widget.aoVerAditivo != null)
                BotaoLink(
                  texto: 'Ver aditivo do serviço',
                  aoTocar: widget.aoVerAditivo!,
                ),
            ],
          ),
        ],
        if (widget.secaoDocumentos != null) widget.secaoDocumentos!,
        if (pedido.aditivos.isNotEmpty ||
            pedido.notas.isNotEmpty ||
            pedido.orcamentoCentavos != null) ...[
          const SizedBox(height: EspacosTrato.x5),
          _CartaoValoresAditivosNotas(
            pedido: pedido,
            aoAbrirNotas: widget.aoVerNota,
          ),
        ],
        if (pedido.fotos.isNotEmpty) ...[
          const SizedBox(height: EspacosTrato.x6),
          Row(
            children: [
              for (var i = 0; i < pedido.fotos.length; i++) ...[
                if (i > 0) const SizedBox(width: EspacosTrato.x3),
                Expanded(child: EspacoFoto(rotulo: pedido.fotos[i], altura: 100)),
              ],
            ],
          ),
        ],
        if ((widget.aoAbrirProblema != null && pedido.estadoApi != 'em_disputa') ||
            widget.aoCancelarPedido != null ||
            widget.aoDesistir != null) ...[
          const SizedBox(height: EspacosTrato.x5),
          const Divider(),
          Wrap(
            spacing: EspacosTrato.x4,
            runSpacing: EspacosTrato.x1,
            children: [
              if (widget.aoAbrirProblema != null && pedido.estadoApi != 'em_disputa')
                BotaoLink(
                  texto: widget.textoAbrirProblema,
                  destrutivo: true,
                  aoTocar: widget.aoAbrirProblema!,
                ),
              if (widget.aoCancelarPedido != null)
                BotaoLink(
                  texto: 'Cancelar pedido',
                  destrutivo: true,
                  aoTocar: widget.aoCancelarPedido!,
                ),
              if (widget.aoDesistir != null)
                BotaoLink(
                  key: const ValueKey('desistir-do-pedido'),
                  texto: widget.textoDesistir,
                  destrutivo: true,
                  aoTocar: widget.aoDesistir!,
                ),
            ],
          ),
        ],
      ],
    );
    return Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            Expanded(
              child: ConteudoResponsivo(
                child: recarregar == null
                    ? lista
                    : RefreshIndicator(onRefresh: recarregar, child: lista),
              ),
            ),
            if (emAtendimento)
              BarraAtendimento(
                aoChat: widget.aoConversar ?? () {},
                aoAjuda: widget.aoAjuda ?? widget.aoAbrirProblema ?? () {},
                aoSos: widget.aoSosEmergencia ?? () => _abrirConfirmacaoSos(pedido),
              )
            else
              _Rodape(
                aoConversar: widget.aoConversar,
                aoVerConclusao: widget.pedido.podeVerConclusao ? widget.aoVerConclusao : null,
                mostrarConclusao:
                    widget.pedido.podeVerConclusao && widget.pedido.estadoApi != 'em_confirmacao',
              ),
          ],
        ),
      ),
    );
  }
}

class _Topo extends StatelessWidget {
  const _Topo({required this.numero, required this.aoTocarSos});

  final String numero;
  final VoidCallback? aoTocarSos;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: EspacosTrato.x2),
      child: Row(
        children: [
          IconButton(
            tooltip: 'Voltar',
            onPressed: () => Navigator.maybePop(context),
            icon: const Icon(Icons.arrow_back_ios_new, size: 18),
          ),
          Expanded(
            child: Text(
              'Pedido $numero',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TipografiaTrato.corpo.copyWith(color: context.cores.textoSecundario),
            ),
          ),
          if (kSosHabilitado) BotaoSos(aoTocar: aoTocarSos),
        ],
      ),
    );
  }
}

class _Rodape extends StatelessWidget {
  const _Rodape({
    required this.aoConversar,
    required this.aoVerConclusao,
    required this.mostrarConclusao,
  });

  final VoidCallback? aoConversar;
  final VoidCallback? aoVerConclusao;

  /// Sem serviço terminado, só "Conversar" (em largura cheia).
  final bool mostrarConclusao;

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: BoxDecoration(
        color: context.cores.superficie,
        border: Border(top: BorderSide(color: context.cores.borda)),
      ),
      child: ConteudoResponsivo(
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: EspacosTrato.x4),
          child: Row(
            children: [
              Expanded(
                child: BotaoSecundario(
                  texto: 'Conversar',
                  icone: Icons.chat_bubble_outline,
                  aoTocar: aoConversar ?? () {},
                ),
              ),
              if (mostrarConclusao) ...[
                const SizedBox(width: EspacosTrato.x3),
                Expanded(
                  child: BotaoSecundario(texto: 'Ver conclusão', aoTocar: aoVerConclusao ?? () {}),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _CartaoEntregaRemota extends StatelessWidget {
  const _CartaoEntregaRemota({required this.entrega});

  final EntregaRemota entrega;

  @override
  Widget build(BuildContext context) {
    final c = context.cores;
    final texto = entrega.registroEntrega?.trim() ?? '';
    final quando = entrega.entregueEm;
    return CartaoTrato(
      key: const ValueKey('cartao-entrega-remota'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.task_alt_outlined, size: 20, color: c.petroleo),
              const SizedBox(width: EspacosTrato.x2),
              Expanded(child: Text('Entrega do serviço', style: TipografiaTrato.tituloCartao)),
            ],
          ),
          if (quando != null) ...[
            const SizedBox(height: EspacosTrato.x1),
            Text(
              'Entregue em ${diaMesDoAparelho(quando)} às ${horaDoAparelho(quando)}',
              style: TipografiaTrato.legenda.copyWith(color: c.textoSecundario),
            ),
          ],
          if (texto.isNotEmpty) ...[
            const SizedBox(height: EspacosTrato.x3),
            Text(texto, style: TipografiaTrato.corpo),
          ],
          if (entrega.anexos.isNotEmpty) ...[
            const SizedBox(height: EspacosTrato.x3),
            Text(
              'Anexos (${entrega.anexos.length})',
              style: TipografiaTrato.corpoPequeno.copyWith(
                color: c.textoSecundario,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: EspacosTrato.x2),
            Wrap(
              spacing: EspacosTrato.x2,
              runSpacing: EspacosTrato.x2,
              children: [
                for (var i = 0; i < entrega.anexos.length; i++)
                  if (entrega.anexos[i].ehPdf)
                    ActionChip(
                      key: ValueKey('anexo-pdf-${entrega.anexos[i].id}'),
                      avatar: Icon(Icons.picture_as_pdf_outlined, size: 18, color: c.petroleo),
                      label: Text(
                        (entrega.anexos[i].nomeArquivo ?? '').trim().isNotEmpty
                            ? entrega.anexos[i].nomeArquivo!.trim()
                            : 'Abrir PDF ${i + 1}',
                      ),
                      backgroundColor: c.superficie,
                      side: BorderSide(color: c.borda),
                      onPressed: () async {
                        final anexo = entrega.anexos[i];
                        final recarregar = AtualizadorTela.de(context);
                        final uri = Uri.tryParse(anexo.url);
                        if (uri == null || uri.scheme.toLowerCase() != 'https') {
                          if (context.mounted) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(
                                content: Text('Link inválido para abrir o PDF.'),
                              ),
                            );
                          }
                          return;
                        }
                        if (anexo.expiradoEm(DateTime.now())) {
                          await recarregar?.call();
                          if (context.mounted) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(
                                content: Text(
                                  'O link do PDF venceu. Atualizamos o pedido; toque de novo para abrir.',
                                ),
                              ),
                            );
                          }
                          return;
                        }
                        final abriu = await abrirLink(uri);
                        if (!abriu) {
                          await recarregar?.call();
                          if (context.mounted) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(
                                content: Text(
                                  'Não foi possível abrir o PDF agora. Atualizamos o pedido para renovar o link.',
                                ),
                              ),
                            );
                          }
                        }
                      },
                    )
                  else
                    SizedBox.square(
                      dimension: 72,
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(EspacosTrato.raio),
                        child: ToquePreviewImagem(
                          referencia: entrega.anexos[i].url,
                          legenda: 'Anexo ${i + 1}',
                          child: construirImagemReal(entrega.anexos[i].url) ??
                              ColoredBox(
                                color: c.azulSuave,
                                child: Center(
                                  child: Icon(
                                    Icons.attach_file,
                                    color: c.petroleo,
                                  ),
                                ),
                              ),
                        ),
                      ),
                    ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

class _CartaoValoresAditivosNotas extends StatelessWidget {
  const _CartaoValoresAditivosNotas({
    required this.pedido,
    this.aoAbrirNotas,
  });

  final PedidoEmExecucao pedido;
  final VoidCallback? aoAbrirNotas;

  @override
  Widget build(BuildContext context) {
    final secundario = TipografiaTrato.corpoPequeno.copyWith(color: context.cores.textoSecundario);
    final aditivosPagos = pedido.aditivos
        .where((a) => a.estado == 'pago')
        .fold<int>(0, (soma, a) => soma + a.valorCentavos);
    final aditivosAguardandoPagamento = pedido.aditivos
        .where((a) => a.estado == 'aprovado')
        .fold<int>(0, (soma, a) => soma + a.valorCentavos);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('Valores, aditivos e notas', style: TipografiaTrato.titulo),
        const SizedBox(height: EspacosTrato.x3),
        CartaoTrato(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (pedido.orcamentoCentavos != null) ...[
                _LinhaValorResumo(
                  rotulo: 'Orçamento contratado',
                  valor: formatarReais(pedido.orcamentoCentavos!),
                ),
                if (aditivosPagos > 0) ...[
                  const SizedBox(height: EspacosTrato.x1),
                  _LinhaValorResumo(
                    rotulo: 'Aditivos pagos',
                    valor: '+ ${formatarReais(aditivosPagos)}',
                  ),
                ],
                if (pedido.totalAtualizadoCentavos != null) ...[
                  const SizedBox(height: EspacosTrato.x2),
                  _LinhaValorResumo(
                    rotulo: 'Total atualizado do pedido',
                    valor: formatarReais(pedido.totalAtualizadoCentavos!),
                    destaque: true,
                  ),
                ],
                if (aditivosAguardandoPagamento > 0) ...[
                  const SizedBox(height: EspacosTrato.x1),
                  _LinhaValorResumo(
                    rotulo: 'Aguardando pagamento',
                    valor: formatarReais(aditivosAguardandoPagamento),
                  ),
                ],
              ],
              if (pedido.reembolsadoCentavos > 0) ...[
                const SizedBox(height: EspacosTrato.x2),
                _LinhaValorResumo(
                  rotulo: 'Reembolsado ao cliente',
                  valor: formatarReais(pedido.reembolsadoCentavos),
                ),
              ],
              if (pedido.aditivos.isNotEmpty) ...[
                if (pedido.orcamentoCentavos != null) const Divider(height: EspacosTrato.x5),
                Text('Aditivos vinculados', style: TipografiaTrato.corpoForte),
                const SizedBox(height: EspacosTrato.x2),
                for (final a in pedido.aditivos) ...[
                  Padding(
                    padding: const EdgeInsets.only(bottom: EspacosTrato.x2),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(a.descricao, style: TipografiaTrato.corpo),
                              const SizedBox(height: EspacosTrato.x1),
                              ChipStatus(
                                texto: a.estadoTexto,
                                tipo: switch (a.estado) {
                                  'pago' => TipoStatus.sucesso,
                                  'recusado' => TipoStatus.perigo,
                                  _ => TipoStatus.alerta,
                                },
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: EspacosTrato.x3),
                        Text(formatarReais(a.valorCentavos), style: TipografiaTrato.corpoForte),
                      ],
                    ),
                  ),
                ],
              ],
              if (pedido.notas.isNotEmpty) ...[
                if (pedido.orcamentoCentavos != null || pedido.aditivos.isNotEmpty)
                  const Divider(height: EspacosTrato.x5),
                Text('Notas de materiais', style: TipografiaTrato.corpoForte),
                const SizedBox(height: EspacosTrato.x2),
                for (final n in pedido.notas) ...[
                  InkWell(
                    onTap: aoAbrirNotas,
                    child: Padding(
                      padding: const EdgeInsets.only(bottom: EspacosTrato.x2),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text('Nota ${n.numero}', style: TipografiaTrato.corpoForte),
                                if (n.itensResumo.isNotEmpty)
                                  Text(n.itensResumo, style: secundario),
                              ],
                            ),
                          ),
                          const SizedBox(width: EspacosTrato.x3),
                          Text(formatarReais(n.totalCentavos), style: TipografiaTrato.corpoForte),
                        ],
                      ),
                    ),
                  ),
                ],
                if (pedido.totalNotasCentavos != null) ...[
                  const SizedBox(height: EspacosTrato.x1),
                  _LinhaValorResumo(
                    rotulo: 'Total em materiais',
                    valor: formatarReais(pedido.totalNotasCentavos!),
                    destaque: true,
                  ),
                ],
              ],
            ],
          ),
        ),
      ],
    );
  }
}

class _LinhaValorResumo extends StatelessWidget {
  const _LinhaValorResumo({
    required this.rotulo,
    required this.valor,
    this.destaque = false,
  });

  final String rotulo;
  final String valor;
  final bool destaque;

  @override
  Widget build(BuildContext context) {
    final estilo = destaque ? TipografiaTrato.corpoForte : TipografiaTrato.corpo;
    return Row(
      children: [
        Expanded(child: Text(rotulo, style: estilo)),
        Text(valor, style: estilo),
      ],
    );
  }
}
