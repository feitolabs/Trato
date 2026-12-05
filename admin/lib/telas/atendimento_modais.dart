import 'package:flutter/material.dart';

import '../componentes/base.dart';
import '../dados/modelos.dart';
import '../nucleo/escopo.dart';
import '../nucleo/formato.dart';
import '../tema/tema.dart';
import 'atendimento_tela.dart';

Future<bool> confirmarAtendimento(BuildContext context,
    {required String titulo, required String texto, required String verbo}) async {
  final r = await mostrarModal<bool>(
    context,
    construir: (ctx) => CorpoModal(
      titulo: titulo,
      consequencia: texto,
      acoes: [
        BotaoTrato.secundario('Cancelar', aoPressionar: () => Navigator.of(ctx).pop(false)),
        BotaoTrato.primario(verbo, aoPressionar: () => Navigator.of(ctx).pop(true)),
      ],
    ),
  );
  return r ?? false;
}

/// Novo prazo (25.4): o usuário lê o motivo. Devolve true se o backend aceitou.
Future<bool> abrirNovoPrazo(BuildContext context, Chamado chamado) async =>
    await mostrarModal<bool>(context, construir: (_) => _ModalPrazo(chamado)) ?? false;

Future<bool> abrirEncerramento(BuildContext context, Chamado chamado) async =>
    await mostrarModal<bool>(context, construir: (_) => _ModalEncerrar(chamado)) ?? false;

const kAvisoReembolsoTotal = 'Devolve só o que ainda não foi liberado ao profissional. Com o custo de '
    'parcelamento, o valor devolvido pode passar do teto.';

const kAvisoAlcada = 'Acima da sua alçada, a decisão fica aguardando uma segunda pessoa e nada é movido.';

const kAvisoEncerrarCheckin =
    'Encerrar sem reconhecer o check-in libera o registro da falta desta visita e o reembolso.';

const kEfeitoReconhecerCheckin = 'A falta desta visita não será registrada e o usuário é avisado. O pedido não muda '
    'e nenhum dinheiro é movido.';

/// Check-in sem internet (22.3). Devolve true se o backend aceitou.
Future<bool> abrirReconhecimentoDeCheckin(BuildContext context, Chamado chamado) async =>
    await mostrarModal<bool>(context, construir: (_) => _ModalCheckin(chamado)) ?? false;

/// Contato por telefone, e-mail ou WhatsApp. Depois de registrar mostra o protocolo.
Future<bool> abrirRegistroDeContato(BuildContext context) async =>
    await mostrarModal<bool>(context, largura: 560, construir: (_) => const _ModalContato()) ?? false;

/// Envio dos modais: trava o segundo clique e deixa o erro dentro do modal, com o texto mantido.
mixin _Envio<T extends StatefulWidget> on State<T> {
  bool enviando = false;
  String? erro;

  Future<void> enviar(Future<void> Function() chamada) async {
    if (enviando) return;
    setState(() {
      enviando = true;
      erro = null;
    });
    try {
      await chamada();
    } catch (e) {
      if (mounted) setState(() => erro = e.toString());
    } finally {
      if (mounted) setState(() => enviando = false);
    }
  }

  List<Widget> avisoDeErro() => [
        if (erro != null) ...[
          BannerInfo(erro!, titulo: 'Não foi feito.', tom: Tom.erro),
          const SizedBox(height: EspacosTrato.x3),
        ],
      ];
}

class _ModalPrazo extends StatefulWidget {
  const _ModalPrazo(this.chamado);
  final Chamado chamado;

  @override
  State<_ModalPrazo> createState() => _ModalPrazoState();
}

class _ModalPrazoState extends State<_ModalPrazo> with _Envio {
  final _motivo = TextEditingController();
  DateTime? _dia;

  @override
  void dispose() {
    _motivo.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final dia = _dia;
    final valido = dia != null && _motivo.text.trim().length >= kMotivoMinimo;
    return CorpoModal(
      titulo: 'Estender o prazo de resposta?',
      consequencia: 'Prazo atual: ${formatarData(widget.chamado.prazo)}. O usuário é avisado e lê o motivo.',
      filhos: [
        ...avisoDeErro(),
        CampoData(
          rotulo: 'Novo prazo (até o fim do dia)',
          valor: dia,
          aoMudar: (v) => setState(() => _dia = v),
        ),
        const SizedBox(height: EspacosTrato.x3),
        CampoMotivo(controle: _motivo, aoMudar: () => setState(() {}), rotulo: 'Motivo (o usuário lê)'),
        const SizedBox(height: EspacosTrato.x3),
        const AvisoAuditoria(),
      ],
      acoes: [
        BotaoTrato.secundario('Cancelar', aoPressionar: () => Navigator.of(context).pop(false)),
        BotaoTrato.primario(
          'Informar novo prazo',
          carregando: enviando,
          rotuloCarregando: 'Enviando',
          aoPressionar: !valido || enviando
              ? null
              : () => enviar(() async {
                    await context.api.estenderPrazoChamado(
                      widget.chamado.id,
                      ate: DateTime(dia.year, dia.month, dia.day, 23, 59),
                      motivo: _motivo.text.trim(),
                    );
                    if (!context.mounted) return;
                    mostrarAviso(context, 'Novo prazo informado.');
                    Navigator.of(context).pop(true);
                  }),
        ),
      ],
    );
  }
}

class _ModalEncerrar extends StatefulWidget {
  const _ModalEncerrar(this.chamado);
  final Chamado chamado;

  @override
  State<_ModalEncerrar> createState() => _ModalEncerrarState();
}

class _ModalEncerrarState extends State<_ModalEncerrar> with _Envio {
  final _mensagem = TextEditingController();
  String? _decisao;
  String? _solucao;
  final _valor = TextEditingController();
  bool _confirmando = false;

  @override
  void dispose() {
    _valor.dispose();
    _mensagem.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final garantia = decideGarantia(widget.chamado);
    final contestacao = ehContestacaoDeGarantia(widget.chamado);
    final tamanho = _mensagem.text.trim().length;
    // A escolha que pede solução: `revista` na contestação, `procedente` no relato.
    final pedeSolucao = _decisao == (contestacao ? 'revista' : 'procedente');
    final soLiberar = contestacao && widget.chamado.contestacaoDe == 'profissional';
    final solucao = pedeSolucao ? _solucao : null;
    final parcial = solucao == 'reembolso_parcial';
    final centavos = parcial ? lerReaisEmCentavos(_valor.text) : null;
    final reembolso = parcial || solucao == 'reembolso_total';
    final teto = widget.chamado.garantiaNaoLiberadoCentavos;
    final valido = tamanho >= kMotivoMinimo &&
        tamanho <= 4000 &&
        (!garantia || _decisao != null) &&
        (!pedeSolucao || solucao != null) &&
        (!parcial || (centavos != null && centavos > 0));

    final proposta = garantia ? widget.chamado.garantiaProposta : null;

    Future<void> encerrar() => enviar(() async {
          final r = await context.api.encerrarChamado(widget.chamado.id,
              mensagem: _mensagem.text.trim(),
              decisao: garantia && !contestacao ? _decisao : null,
              resultado: contestacao ? _decisao : null,
              solucao: solucao,
              valorCentavos: centavos);
          if (!context.mounted) return;
          // 200 sem encerrar: ficou como proposta.
          mostrarAviso(
              context,
              r.garantiaProposta != null && !r.encerrado
                  ? '$kAguardandoSegunda: o chamado segue aberto e nada foi movido.'
                  : 'Chamado encerrado.');
          Navigator.of(context).pop(true);
        });

    if (_confirmando) {
      return PopScope(
        canPop: !enviando,
        child: CorpoModal(
          titulo: 'Confirmar o reembolso?',
          consequencia: 'O estorno é enviado de verdade ao cliente e não dá para desfazer por aqui. O chamado é '
              'encerrado. $kAvisoAlcada',
          filhos: [
            ...avisoDeErro(),
            Linha('Solução', kSolucoesGarantia[solucao]!),
            if (centavos != null) Linha('Valor a devolver', formatarReais(centavos)),
            if (teto != null) Linha('Ainda não liberado (teto)', formatarReais(teto)),
            BannerInfo(parcial ? kPrazoDoRestante : kAvisoReembolsoTotal, tom: Tom.alerta),
            Linha('Resposta final ao usuário', _mensagem.text.trim()),
            const SizedBox(height: EspacosTrato.x3),
            const AvisoAuditoria(),
          ],
          acoes: [
            BotaoTrato.secundario('Voltar',
                aoPressionar: enviando ? null : () => setState(() => _confirmando = false)),
            BotaoTrato.destrutivo(
              'Reembolsar e encerrar',
              carregando: enviando,
              rotuloCarregando: 'Enviando',
              aoPressionar: enviando ? null : encerrar,
            ),
          ],
        ),
      );
    }

    return CorpoModal(
      titulo: 'Encerrar o chamado ${widget.chamado.protocolo}?',
      consequencia: 'A mensagem é a resposta final ao usuário. Encerrado não recebe novas mensagens.',
      filhos: [
        ...avisoDeErro(),
        if (widget.chamado.checkinOffline && !widget.chamado.checkinReconhecido) ...[
          const BannerInfo(kAvisoEncerrarCheckin, tom: Tom.alerta),
          const SizedBox(height: EspacosTrato.x3),
        ],
        if (proposta != null) ...[
          const BannerInfo('Há uma proposta. A decisão que você enviar é a que vale.', tom: Tom.alerta),
          ...linhasDaProposta(proposta, context.eu?.id, decisoesDe(widget.chamado)),
          const SizedBox(height: EspacosTrato.x3),
        ] else if (garantia) ...[
          const BannerInfo(kAvisoAlcada),
          const SizedBox(height: EspacosTrato.x3),
        ],
        if (garantia) ...[
          Text(contestacao ? 'Resultado da contestação (obrigatório)' : 'Decisão sobre a garantia (obrigatória)',
              style: TipografiaTrato.corpoForte),
          if (contestacao) Text('Quem decidiu o relato não pode julgar a contestação.', style: TipografiaTrato.legenda),
          const SizedBox(height: EspacosTrato.x2),
          Wrap(
            spacing: EspacosTrato.x2,
            runSpacing: EspacosTrato.x2,
            children: [
              for (final e in decisoesDe(widget.chamado).entries)
                ChoiceChip(
                  label: Text(e.value),
                  selected: _decisao == e.key,
                  onSelected: enviando ? null : (_) => setState(() => _decisao = e.key),
                  materialTapTargetSize: MaterialTapTargetSize.padded,
                ),
            ],
          ),
          const SizedBox(height: EspacosTrato.x2),
          // Antes da escolha, os dois efeitos; depois, só o escolhido.
          for (final e in efeitosDe(widget.chamado).entries)
            if (_decisao == null || _decisao == e.key) ...[
              BannerInfo(e.value, tom: Tom.alerta),
              const SizedBox(height: EspacosTrato.x2),
            ],
        ],
        if (garantia && pedeSolucao) ...[
          Text('Solução (obrigatória)', style: TipografiaTrato.corpoForte),
          if (teto != null) Linha('Ainda não liberado (teto)', formatarReais(teto)),
          const SizedBox(height: EspacosTrato.x2),
          Wrap(
            spacing: EspacosTrato.x2,
            runSpacing: EspacosTrato.x2,
            children: [
              for (final e in kSolucoesGarantia.entries.where((e) => !soLiberar || e.key == 'liberar_restante'))
                ChoiceChip(
                  label: Text(e.value),
                  selected: _solucao == e.key,
                  onSelected: enviando ? null : (_) => setState(() => _solucao = e.key),
                  materialTapTargetSize: MaterialTapTargetSize.padded,
                ),
            ],
          ),
          if (parcial) ...[
            const SizedBox(height: EspacosTrato.x2),
            TextField(
              controller: _valor,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              onChanged: (_) => setState(() {}),
              decoration: InputDecoration(
                labelText: 'Valor a devolver (R\$)',
                helperText: 'Menor que o ainda não liberado',
                errorText: _valor.text.trim().isNotEmpty && centavos == null ? kErroReais : null,
                errorMaxLines: 3,
              ),
            ),
          ],
          if (parcial || solucao == 'liberar_restante') ...[
            const SizedBox(height: EspacosTrato.x2),
            const BannerInfo(kPrazoDoRestante, tom: Tom.alerta),
          ],
          const SizedBox(height: EspacosTrato.x2),
        ],
        CampoMotivo(controle: _mensagem, aoMudar: () => setState(() {}), rotulo: 'Resposta final ao usuário'),
        if (widget.chamado.usuarioId == null) ...[
          const SizedBox(height: EspacosTrato.x2),
          const BannerInfo('Contato sem conta: envie a resposta também pelo canal de contato.', tom: Tom.alerta),
        ],
        const SizedBox(height: EspacosTrato.x3),
        const AvisoAuditoria(),
      ],
      acoes: [
        BotaoTrato.secundario('Cancelar', aoPressionar: () => Navigator.of(context).pop(false)),
        BotaoTrato.destrutivo(
          reembolso ? 'Revisar reembolso' : 'Encerrar chamado',
          carregando: enviando,
          rotuloCarregando: 'Encerrando',
          aoPressionar: !valido || enviando
              ? null
              : reembolso
                  ? () => setState(() {
                        erro = null;
                        _confirmando = true;
                      })
                  : encerrar,
        ),
      ],
    );
  }
}

class _ModalCheckin extends StatefulWidget {
  const _ModalCheckin(this.chamado);
  final Chamado chamado;

  @override
  State<_ModalCheckin> createState() => _ModalCheckinState();
}

class _ModalCheckinState extends State<_ModalCheckin> with _Envio {
  final _motivo = TextEditingController();

  @override
  void dispose() {
    _motivo.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final tamanho = _motivo.text.trim().length;
    final valido = tamanho >= kMotivoMinimo && tamanho <= 4000;
    return PopScope(
      canPop: !enviando,
      child: CorpoModal(
        titulo: 'Reconhecer o check-in do chamado ${widget.chamado.protocolo}?',
        consequencia: kEfeitoReconhecerCheckin,
        filhos: [
          ...avisoDeErro(),
          CampoMotivo(controle: _motivo, aoMudar: () => setState(() {}), rotulo: 'Motivo (nota interna)'),
          const SizedBox(height: EspacosTrato.x3),
          const AvisoAuditoria(),
        ],
        acoes: [
          BotaoTrato.secundario('Cancelar', aoPressionar: enviando ? null : () => Navigator.of(context).pop(false)),
          BotaoTrato.primario(
            'Confirmar reconhecimento',
            carregando: enviando,
            rotuloCarregando: 'Enviando',
            aoPressionar: !valido || enviando
                ? null
                : () => enviar(() async {
                      await context.api.reconhecerCheckin(widget.chamado.id, motivo: _motivo.text.trim());
                      if (!context.mounted) return;
                      mostrarAviso(context, 'Check-in reconhecido.');
                      Navigator.of(context).pop(true);
                    }),
          ),
        ],
      ),
    );
  }
}

class _ModalContato extends StatefulWidget {
  const _ModalContato();

  @override
  State<_ModalContato> createState() => _ModalContatoState();
}

class _ModalContatoState extends State<_ModalContato> with _Envio {
  String _canal = 'telefone';
  String _categoria = 'duvida';
  String _prioridade = 'normal';
  final _nome = TextEditingController();
  final _contato = TextEditingController();
  final _usuario = TextEditingController();
  final _pedido = TextEditingController();
  final _assunto = TextEditingController();
  final _texto = TextEditingController();
  Chamado? _criado;

  @override
  void dispose() {
    for (final c in [_nome, _contato, _usuario, _pedido, _assunto, _texto]) {
      c.dispose();
    }
    super.dispose();
  }

  String? _opcional(TextEditingController c) => c.text.trim().isEmpty ? null : c.text.trim();

  bool get _valido =>
      _assunto.text.trim().length >= 3 &&
      _texto.text.trim().isNotEmpty &&
      (_contato.text.trim().isNotEmpty || _usuario.text.trim().isNotEmpty);

  Widget _campo(String rotulo, TextEditingController c, int maximo, {int linhas = 1, String? ajuda}) => Padding(
        padding: const EdgeInsets.only(top: EspacosTrato.x3),
        child: TextField(
          controller: c,
          minLines: linhas,
          maxLines: linhas == 1 ? 1 : linhas + 3,
          maxLength: maximo,
          onChanged: (_) => setState(() {}),
          decoration: InputDecoration(labelText: rotulo, helperText: ajuda, helperMaxLines: 2, counterText: ''),
        ),
      );

  Widget _escolha(String rotulo, String valor, Map<String, String> opcoes, ValueChanged<String> aoMudar) => Padding(
        padding: const EdgeInsets.only(top: EspacosTrato.x3),
        child: DropdownButtonFormField<String>(
          initialValue: valor,
          isExpanded: true,
          decoration: InputDecoration(labelText: rotulo),
          items: [for (final e in opcoes.entries) DropdownMenuItem(value: e.key, child: Text(e.value))],
          onChanged: (v) => setState(() => aoMudar(v ?? valor)),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final criado = _criado;
    if (criado != null) {
      return CorpoModal(
        titulo: 'Contato registrado',
        consequencia: criado.usuarioId == null
            ? 'Informe o protocolo à pessoa agora: sem conta, o sistema não envia a confirmação por aqui.'
            : 'Informe o protocolo à pessoa agora, por escrito.',
        filhos: [
          SelectableText(criado.protocolo, style: TipografiaTrato.titulo),
          const SizedBox(height: EspacosTrato.x2),
          Linha('Responder até', formatarData(criado.prazo)),
        ],
        acoes: [BotaoTrato.primario('Concluir', aoPressionar: () => Navigator.of(context).pop(true))],
      );
    }
    return PopScope(
      canPop: !enviando,
      child: CorpoModal(
        titulo: 'Registrar contato',
        consequencia: 'Abre um chamado com protocolo para um contato recebido fora do aplicativo.',
        filhos: [
          ...avisoDeErro(),
          _escolha('Canal', _canal, {
            for (final e in kCanaisChamado.entries)
              if (e.key != 'app') e.key: e.value,
          }, (v) => _canal = v),
          _escolha('Categoria', _categoria, kCategoriasChamado, (v) => _categoria = v),
          _escolha('Prioridade', _prioridade, kPrioridadesChamado, (v) => _prioridade = v),
          _campo('Nome de quem entrou em contato', _nome, 200),
          _campo('Telefone ou e-mail', _contato, 320, ajuda: 'Obrigatório se não informar a conta.'),
          _campo('Código da conta (opcional)', _usuario, 64),
          _campo('Código do pedido (opcional)', _pedido, 64),
          _campo('Assunto', _assunto, 200),
          _campo('O que a pessoa disse', _texto, 4000, linhas: 3),
          const SizedBox(height: EspacosTrato.x3),
          const AvisoAuditoria(texto: 'O registro fica na auditoria com seu nome.'),
        ],
        acoes: [
          BotaoTrato.secundario('Cancelar', aoPressionar: enviando ? null : () => Navigator.of(context).pop(false)),
          BotaoTrato.primario(
            'Registrar e gerar protocolo',
            carregando: enviando,
            rotuloCarregando: 'Registrando',
            aoPressionar: !_valido || enviando
                ? null
                : () => enviar(() async {
                      final r = await context.api.registrarContato(NovoContato(
                        canal: _canal,
                        categoria: _categoria,
                        prioridade: _prioridade,
                        assunto: _assunto.text.trim(),
                        texto: _texto.text.trim(),
                        nomeContato: _opcional(_nome),
                        contato: _opcional(_contato),
                        usuarioId: _opcional(_usuario),
                        pedidoId: _opcional(_pedido),
                      ));
                      if (mounted) setState(() => _criado = r);
                    }),
          ),
        ],
      ),
    );
  }
}
