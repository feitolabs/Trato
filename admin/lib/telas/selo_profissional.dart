import 'dart:math';

import 'package:flutter/material.dart';

import '../componentes/base.dart';
import '../dados/modelos.dart';
import '../nucleo/escopo.dart';
import '../nucleo/papeis.dart';
import '../tema/tema.dart';

const kAvisoMotivoDoSelo = 'O profissional lê este motivo e não dá para apagar nem mudar. Não escreva dado pessoal '
    'nem de saúde (CPF, contato, link, endereço).';

const kOrientacaoSeloRetirado = 'Nada foi aprovado. Regularize o selo antes, em Busca e suporte, no usuário, em '
    '"Selo de verificação" (Cadastro ou Administrador). Depois volte aqui e decida de novo.';

const kMotivoTravado = 'O envio anterior ficou sem resposta e pode ter sido gravado. Repita com o mesmo motivo: ele '
    'fica travado porque um texto novo seria ignorado sem aviso. Se precisar mudar o texto, confira antes na '
    'auditoria se a ação foi gravada.';

const kSeloSemConsulta = 'O painel não consulta o estado do selo: o servidor confere cada ação e recusa a que não '
    'couber (Termos 10.3).';

const _kMotivoMaximo = 1000;
const _kMotivoFundadorMinimo = 3;
const _kErroLimiteFundadores = 'Limite de 50 fundadores atingido.';

enum AcaoSelo {
  retirar('Retirar selo', 'Selo retirado.',
      'O selo sai até a regularização e, até lá, o profissional não envia orçamentos novos.'),
  reconferencia('Pedir reconferência', 'Reconferência pedida.',
      'Pede uma nova conferência da identidade. Não muda o nível de verificação.'),
  regularizar('Regularizar selo', 'Selo regularizado.', 'Devolve o nível que o profissional tinha antes da retirada.');

  const AcaoSelo(this.rotulo, this.feito, this.efeito);
  final String rotulo;
  final String feito;
  final String efeito;

  Permissao get permissao => this == regularizar ? Permissao.seloRegularizar : Permissao.seloRetirar;
}

/// Uma chave por ação; a mesma chave vai em toda repetição do envio (8 a 100 caracteres).
String gerarChaveDoSelo([Random? sorteio]) {
  final r = sorteio ?? Random.secure();
  return 'selo-${List.generate(16, (_) => r.nextInt(256).toRadixString(16).padLeft(2, '0')).join()}';
}

/// Envio sem resposta definitiva: a chave e o motivo ficam para a repetição.
class _Tentativa {
  String chave = gerarChaveDoSelo();
  String motivo = '';

  /// Enviado sem resposta definitiva: o servidor pode ter gravado, então o motivo não muda
  /// enquanto a chave for esta.
  bool semResposta = false;
}

/// Ações sobre o selo do profissional (Termos 10.3). O painel pede; o backend decide.
class CartaoSelo extends StatefulWidget {
  const CartaoSelo({super.key, required this.usuarioId, required this.nome, this.nivel, this.fundador});
  final String usuarioId;
  final String nome;

  /// `nivel_verificacao` do usuário, como o servidor mandou. Null = não informado.
  final String? nivel;

  /// Selo Fundador do profissional, como o servidor mandou. Null = não informado.
  final bool? fundador;

  @override
  State<CartaoSelo> createState() => _CartaoSeloState();
}

class _CartaoSeloState extends State<CartaoSelo> {
  final _tentativas = <AcaoSelo, _Tentativa>{};
  final _motivoFundador = TextEditingController();
  ResultadoSeloAdmin? _ultimo;
  ResumoFundadores? _resumoFundadores;
  bool? _fundadorAtual;
  bool _resumoIniciado = false;
  bool _carregandoFundadores = false;
  bool _enviandoFundador = false;
  String? _erroResumoFundadores;
  String? _erroFundador;

  @override
  void initState() {
    super.initState();
    _fundadorAtual = widget.fundador;
  }

  bool _podeVerFundador(BuildContext context) =>
      context.pode(Permissao.verificacoesVer) || context.pode(Permissao.usuariosBuscar);

  bool _podeAlterarFundador(BuildContext context) =>
      context.pode(Permissao.verificacoesDecidir) || context.pode(Permissao.usuariosStatus);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_resumoIniciado && _podeVerFundador(context)) {
      _resumoIniciado = true;
      _carregarResumoFundadores();
    }
  }

  @override
  void didUpdateWidget(covariant CartaoSelo oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.usuarioId != widget.usuarioId) {
      _fundadorAtual = widget.fundador;
      _erroFundador = null;
      _motivoFundador.clear();
      if (_podeVerFundador(context)) _carregarResumoFundadores();
    } else if (_fundadorAtual == null && widget.fundador != null) {
      _fundadorAtual = widget.fundador;
    }
  }

  @override
  void dispose() {
    _motivoFundador.dispose();
    super.dispose();
  }

  Future<void> _carregarResumoFundadores() async {
    if (!mounted) return;
    setState(() {
      _carregandoFundadores = true;
      _erroResumoFundadores = null;
    });
    try {
      final resumo = await context.api.resumoFundadores();
      if (!mounted) return;
      setState(() {
        _resumoFundadores = resumo;
        _carregandoFundadores = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _erroResumoFundadores = e.toString();
        _carregandoFundadores = false;
      });
    }
  }

  Future<void> _alterarFundador(bool conceder) async {
    if (_enviandoFundador || !_podeAlterarFundador(context)) return;
    final motivo = _motivoFundador.text.trim();
    if (motivo.length < _kMotivoFundadorMinimo) return;
    setState(() {
      _enviandoFundador = true;
      _erroFundador = null;
    });
    try {
      final novoEstado = await context.api.definirFundador(widget.usuarioId, fundador: conceder, motivo: motivo);
      if (!mounted) return;
      _motivoFundador.clear();
      setState(() {
        _fundadorAtual = novoEstado;
        _enviandoFundador = false;
      });
      mostrarAviso(context, novoEstado ? 'Selo Fundador concedido.' : 'Selo Fundador removido.');
      await _carregarResumoFundadores();
    } catch (e) {
      if (!mounted) return;
      final mensagem = (e is ErroApi && e.status == 409) ? _kErroLimiteFundadores : e.toString();
      setState(() {
        _erroFundador = mensagem;
        _enviandoFundador = false;
      });
    }
  }

  Future<void> _abrir(AcaoSelo acao) async {
    final tentativa = _tentativas.putIfAbsent(acao, _Tentativa.new);
    final r = await mostrarModal<ResultadoSeloAdmin>(
      context,
      construir: (_) => _ModalSelo(
        usuarioId: widget.usuarioId,
        nome: widget.nome,
        acao: acao,
        tentativa: tentativa,
        // Gravada: a próxima ação ganha chave e motivo novos.
        aoGravar: () => _tentativas.remove(acao),
      ),
    );
    if (r != null && mounted) setState(() => _ultimo = r);
  }

  String _tituloFundador() {
    final resumo = _resumoFundadores;
    return resumo == null ? 'Selo Fundador (—/50)' : 'Selo Fundador (${resumo.total}/${resumo.limite})';
  }

  @override
  Widget build(BuildContext context) {
    final acoes = [for (final a in AcaoSelo.values) if (context.pode(a.permissao)) a];
    final verFundador = _podeVerFundador(context);
    final alterarFundador = _podeAlterarFundador(context);
    if (acoes.isEmpty && !verFundador) return const SizedBox.shrink();
    if (acoes.isEmpty && verFundador) {
      return CartaoSecao(
        titulo: _tituloFundador(),
        child: _blocoFundador(podeAlterar: alterarFundador, incluirTitulo: false),
      );
    }
    final nivel = _ultimo?.nivelVerificacao ?? widget.nivel;
    return CartaoSecao(
      titulo: 'Selo de verificação',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Linha('Nível de verificação', nivel == null || nivel.isEmpty ? 'Não informado' : nivel),
          if (_ultimo case final u?) Linha('Retirada em aberto', u.retiradaAberta ? 'Sim' : 'Não'),
          const SizedBox(height: EspacosTrato.x2),
          Text(kSeloSemConsulta, style: TipografiaTrato.legenda),
          const SizedBox(height: EspacosTrato.x3),
          Wrap(
            spacing: EspacosTrato.x2,
            runSpacing: EspacosTrato.x2,
            children: [for (final a in acoes) BotaoTrato.secundario(a.rotulo, aoPressionar: () => _abrir(a))],
          ),
          if (verFundador) ...[
            const SizedBox(height: EspacosTrato.x5),
            const Divider(height: 1),
            const SizedBox(height: EspacosTrato.x4),
            _blocoFundador(podeAlterar: alterarFundador),
          ],
        ],
      ),
    );
  }

  Widget _blocoFundador({required bool podeAlterar, bool incluirTitulo = true}) {
    final resumo = _resumoFundadores;
    final tituloFundador = _tituloFundador();
    final motivoValido = _motivoFundador.text.trim().length >= _kMotivoFundadorMinimo;
    final (rotuloStatus, tomStatus) = switch (_fundadorAtual) {
      true => ('Fundador ativo', Tom.ok),
      false => ('Não é fundador', Tom.neutro),
      null => ('Não informado', Tom.neutro),
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (incluirTitulo)
          Wrap(
            spacing: EspacosTrato.x2,
            runSpacing: EspacosTrato.x2,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(tituloFundador, style: TipografiaTrato.secao),
              ChipEstado(rotuloStatus, tom: tomStatus),
            ],
          )
        else
          Align(
            alignment: Alignment.centerLeft,
            child: ChipEstado(rotuloStatus, tom: tomStatus),
          ),
        const SizedBox(height: EspacosTrato.x2),
        if (_carregandoFundadores && resumo == null)
          Text('Carregando contador de fundadores...', style: TipografiaTrato.legenda)
        else if (resumo != null)
          Linha('Fundadores ativos', '${resumo.total}/${resumo.limite}'),
        if (_erroResumoFundadores case final erroResumo?) ...[
          const SizedBox(height: EspacosTrato.x2),
          BannerInfo(erroResumo, tom: Tom.alerta),
          const SizedBox(height: EspacosTrato.x2),
          Align(
            alignment: Alignment.centerLeft,
            child: BotaoTrato.secundario('Tentar novamente', aoPressionar: _carregarResumoFundadores),
          ),
        ],
        if (podeAlterar) ...[
          if (_erroFundador case final erro?) ...[
            const SizedBox(height: EspacosTrato.x3),
            BannerInfo(erro, titulo: 'Não foi possível atualizar o Selo Fundador.', tom: Tom.erro),
          ],
          const SizedBox(height: EspacosTrato.x3),
          TextField(
            controller: _motivoFundador,
            enabled: !_enviandoFundador,
            minLines: 1,
            maxLines: 3,
            maxLength: _kMotivoMaximo,
            onChanged: (_) => setState(() {}),
            decoration: const InputDecoration(
              labelText: 'Motivo do Selo Fundador',
              helperText: 'Pelo menos $_kMotivoFundadorMinimo caracteres',
            ),
          ),
          const SizedBox(height: EspacosTrato.x2),
          Wrap(
            spacing: EspacosTrato.x2,
            runSpacing: EspacosTrato.x2,
            children: [
              if (_fundadorAtual != true)
                BotaoTrato.primario(
                  'Conceder selo Fundador',
                  carregando: _enviandoFundador,
                  rotuloCarregando: 'Salvando',
                  aoPressionar: motivoValido && !_enviandoFundador ? () => _alterarFundador(true) : null,
                ),
              if (_fundadorAtual != false)
                BotaoTrato.secundario(
                  'Remover selo Fundador',
                  carregando: _enviandoFundador && _fundadorAtual == true,
                  rotuloCarregando: 'Salvando',
                  aoPressionar: motivoValido && !_enviandoFundador ? () => _alterarFundador(false) : null,
                ),
            ],
          ),
          const SizedBox(height: EspacosTrato.x2),
          const AvisoAuditoria(),
        ],
      ],
    );
  }
}

class _ModalSelo extends StatefulWidget {
  const _ModalSelo(
      {required this.usuarioId, required this.nome, required this.acao, required this.tentativa, required this.aoGravar});
  final String usuarioId;
  final String nome;
  final AcaoSelo acao;
  final _Tentativa tentativa;
  final VoidCallback aoGravar;

  @override
  State<_ModalSelo> createState() => _ModalSeloState();
}

class _ModalSeloState extends State<_ModalSelo> {
  late final _motivo = TextEditingController(text: widget.tentativa.motivo);
  bool _revisando = false;
  bool _enviando = false;
  String? _erro;

  @override
  void dispose() {
    _motivo.dispose();
    super.dispose();
  }

  Future<void> _enviar() async {
    if (_enviando) return;
    setState(() {
      _enviando = true;
      _erro = null;
    });
    final tentativa = widget.tentativa;
    final motivo = tentativa.motivo = _motivo.text.trim();
    try {
      final r = await context.api
          .mudarSelo(widget.usuarioId, widget.acao.name, motivo: motivo, chaveIdempotencia: tentativa.chave);
      widget.aoGravar();
      if (!mounted) return;
      mostrarAviso(context, r.jaExistia ? 'Essa ação já estava registrada. Nada novo foi criado.' : widget.acao.feito);
      Navigator.of(context).pop(r);
    } catch (e) {
      // 409 e 422 provam que nada ficou gravado com esta chave. 403 e 404 podem ser barrados antes
      // de o servidor olhar a chave: só liberam se não houve envio sem resposta antes. No resto
      // (sem resposta, 5xx), a chave e o motivo ficam.
      final status = e is ErroApi ? e.status : null;
      if (status == 409 || status == 422 || (!tentativa.semResposta && (status == 403 || status == 404))) {
        tentativa
          ..chave = gerarChaveDoSelo()
          ..semResposta = false;
      } else {
        tentativa.semResposta = true;
      }
      if (mounted) {
        setState(() {
          _erro = e.toString();
          _enviando = false;
          _revisando = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final valido = _motivo.text.trim().length >= kMotivoMinimo;
    return PopScope(
      canPop: !_enviando,
      child: CorpoModal(
        titulo: _revisando ? 'Confirmar: ${widget.acao.rotulo.toLowerCase()}?' : widget.acao.rotulo,
        consequencia: widget.acao.efeito,
        filhos: [
          if (_erro != null) ...[
            BannerInfo(_erro!, titulo: 'Não foi confirmado.', tom: Tom.erro),
            const SizedBox(height: EspacosTrato.x3),
          ],
          Linha('Profissional', widget.nome),
          const SizedBox(height: EspacosTrato.x2),
          const BannerInfo(kAvisoMotivoDoSelo, tom: Tom.alerta),
          const SizedBox(height: EspacosTrato.x3),
          if (widget.tentativa.semResposta) ...[
            const BannerInfo(kMotivoTravado, titulo: 'Motivo travado.', tom: Tom.info),
            const SizedBox(height: EspacosTrato.x3),
          ],
          if (_revisando)
            Linha('Motivo', _motivo.text.trim())
          else
            TextField(
              controller: _motivo,
              readOnly: widget.tentativa.semResposta,
              minLines: 2,
              maxLines: 5,
              maxLength: _kMotivoMaximo,
              onChanged: (_) => setState(() {}),
              decoration: const InputDecoration(labelText: 'Motivo', helperText: 'Pelo menos $kMotivoMinimo caracteres'),
            ),
          const SizedBox(height: EspacosTrato.x2),
          const AvisoAuditoria(),
        ],
        acoes: [
          BotaoTrato.secundario(
            _revisando ? 'Voltar' : 'Cancelar',
            aoPressionar: _enviando
                ? null
                : () => _revisando ? setState(() => _revisando = false) : Navigator.of(context).pop(),
          ),
          _revisando
              ? BotaoTrato.primario(
                  'Confirmar',
                  carregando: _enviando,
                  rotuloCarregando: 'Enviando',
                  aoPressionar: _enviando ? null : _enviar,
                )
              : BotaoTrato.primario(
                  'Revisar',
                  aoPressionar: valido
                      ? () => setState(() {
                            _erro = null;
                            _revisando = true;
                          })
                      : null,
                ),
        ],
      ),
    );
  }
}
