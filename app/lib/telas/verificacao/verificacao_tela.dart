import 'package:flutter/material.dart';

import '../../componentes/componentes.dart';
import '../../dados/erros.dart';
import '../../tema/tema.dart';
import '../profissional_apoio/apoio.dart';
import '../profissional_mei/mei.dart';
import 'verificacao.dart';

/// F6.1: verificação de identidade (documento + selfie) e status da análise.
/// Texto neutro: a verificação confere identidade, não garante o serviço.
class VerificacaoTela extends StatelessWidget {
  const VerificacaoTela({
    super.key,
    required this.servico,
    this.aoCapturarDocumento,
    this.aoCapturarSelfie,
    this.aoConcluir,
    this.obrigatoria = false,
    this.aoVoltarCliente,
    this.servicoMei,
    this.aoAbrirMei,
  });

  /// Para avisar, com a análise em andamento, que o MEI está pendente ou inválido.
  final ServicoMei? servicoMei;
  final VoidCallback? aoAbrirMei;
  final ServicoVerificacao servico;
  final CapturarFoto? aoCapturarDocumento;
  final CapturarFoto? aoCapturarSelfie;
  final bool obrigatoria;
  final VoidCallback? aoVoltarCliente;

  /// Depois que o envio foi aceito pelo serviço. Com a verificação já aprovada ou em análise,
  /// é o botão "Continuar".
  final VoidCallback? aoConcluir;

  @override
  Widget build(BuildContext context) {
    return PaginaCarregavel<(SituacaoVerificacao, TextoLgpd)>(
      titulo: 'Verificação',
      carregar: () async => (await servico.carregarSituacao(), await servico.carregarTextoLgpd()),
      construir: (context, d) => _Corpo(
        situacao: d.$1,
        lgpd: d.$2,
        servico: servico,
        aoCapturarDocumento: aoCapturarDocumento,
        aoCapturarSelfie: aoCapturarSelfie,
        aoConcluir: aoConcluir,
        obrigatoria: obrigatoria,
        aoVoltarCliente: aoVoltarCliente,
        servicoMei: servicoMei,
        aoAbrirMei: aoAbrirMei,
      ),
    );
  }
}

class _Corpo extends StatefulWidget {
  const _Corpo({
    required this.situacao,
    required this.lgpd,
    required this.servico,
    required this.aoCapturarDocumento,
    required this.aoCapturarSelfie,
    required this.aoConcluir,
    required this.obrigatoria,
    required this.aoVoltarCliente,
    this.servicoMei,
    this.aoAbrirMei,
  });

  final ServicoMei? servicoMei;
  final VoidCallback? aoAbrirMei;
  final SituacaoVerificacao situacao;
  final TextoLgpd lgpd;
  final ServicoVerificacao servico;
  final CapturarFoto? aoCapturarDocumento;
  final CapturarFoto? aoCapturarSelfie;
  final VoidCallback? aoConcluir;
  final bool obrigatoria;
  final VoidCallback? aoVoltarCliente;

  @override
  State<_Corpo> createState() => _CorpoState();
}

class _CorpoState extends State<_Corpo> {
  final _scrollController = ScrollController();
  String? _documento;
  String? _selfie;
  bool _ciente = false;
  bool _enviando = false;
  bool _enviado = false;
  String? _erro;

  late StatusVerificacao _status = widget.situacao.status;

  /// Situação do MEI; falha ao consultar = sem aviso (a análise segue normal).
  late final Future<DadosMei?> _mei = _carregarMei();

  Future<DadosMei?> _carregarMei() async {
    final s = widget.servicoMei;
    if (s == null) return null;
    try {
      return await s.carregar();
    } on Object {
      return null;
    }
  }

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  void _rolarParaErro() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scrollController.hasClients) {
        _scrollController.animateTo(
          _scrollController.position.maxScrollExtent,
          duration: const Duration(milliseconds: 300),
          curve: Curves.easeOut,
        );
      }
    });
  }

  bool get _podeEnviar =>
      _status == StatusVerificacao.naoEnviada || _status == StatusVerificacao.pendente;
  bool get _completo => _documento != null && _selfie != null && _ciente;

  Future<void> _capturar(CapturarFoto? captura, void Function(String) guardar) async {
    setState(() => _erro = null);
    try {
      final ref = await captura?.call();
      if (ref != null && mounted) setState(() => guardar(ref));
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _erro = e is ErroTrato
            ? e.mensagem
            : 'Não foi possível capturar ou enviar a imagem. Tente novamente.';
      });
      _rolarParaErro();
    }
  }

  Future<void> _enviar() async {
    if (_enviando) return;
    setState(() {
      _enviando = true;
      _erro = null;
    });
    try {
      await widget.servico.enviar(EnvioVerificacao(documento: _documento!, selfie: _selfie!));
      if (!mounted) return;
      setState(() {
        _enviando = false;
        _enviado = true;
        _status = StatusVerificacao.emAnalise;
      });
      widget.aoConcluir?.call();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _enviando = false;
        _erro = e is ErroTrato ? e.mensagem : 'Não foi possível enviar. Tente de novo.';
      });
      _rolarParaErro();
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = widget.lgpd;
    final bloquearSaida = widget.obrigatoria && _podeEnviar && !_enviado;
    return PopScope(
      canPop: !bloquearSaida,
      child: CorpoRolavel(
        scrollController: _scrollController,
        rodape: _podeEnviar
            ? Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (_erro != null) ...[
                    AvisoFaixa(texto: _erro!, tipo: TipoStatus.perigo, icone: Icons.error_outline),
                    const SizedBox(height: EspacosTrato.x3),
                  ],
                  BotaoPrimario(
                    texto: 'Enviar para análise',
                    carregando: _enviando,
                    aoTocar: _completo ? _enviar : null,
                  ),
                  if (widget.aoVoltarCliente != null) ...[
                    const SizedBox(height: EspacosTrato.x2),
                    BotaoSecundario(
                      texto: 'Voltar para modo cliente',
                      aoTocar: widget.aoVoltarCliente,
                    ),
                  ],
                ],
              )
            // Já aprovada ou em análise dentro de um fluxo (ex.: depois do cadastro): nada a
            // enviar, mas a pessoa precisa de um caminho para seguir em frente.
            : (widget.aoConcluir != null && !_enviado)
                ? BotaoPrimario(texto: 'Continuar', aoTocar: widget.aoConcluir)
                : null,
        children: [
          Text('Confirme sua identidade', style: TipografiaTrato.tituloGrande),
          const SizedBox(height: EspacosTrato.x3),
          _CartaoStatus(status: _status, motivo: widget.situacao.motivo),
          if (_status == StatusVerificacao.emAnalise && widget.servicoMei != null)
            FutureBuilder<DadosMei?>(
              future: _mei,
              builder: (context, snap) {
                final s = snap.data?.status;
                if (s != StatusMei.pendente && s != StatusMei.invalido) {
                  return const SizedBox.shrink();
                }
                return Padding(
                  key: const Key('aviso-mei-verificacao'),
                  padding: const EdgeInsets.only(top: EspacosTrato.x3),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      AvisoFaixa(
                        texto: s == StatusMei.invalido
                            ? 'Seu MEI não foi aceito. Seu cadastro só é aprovado com MEI ativo: confira o CNPJ.'
                            : 'Seu MEI ainda não foi confirmado. Seu cadastro só é aprovado com MEI ativo.',
                        tipo: TipoStatus.alerta,
                        icone: Icons.error_outline,
                      ),
                      if (widget.aoAbrirMei != null) ...[
                        const SizedBox(height: EspacosTrato.x2),
                        BotaoSecundario(texto: 'Conferir meu CNPJ', aoTocar: widget.aoAbrirMei),
                      ],
                    ],
                  ),
                );
              },
            ),
          const SizedBox(height: EspacosTrato.x3),
          Text(
            'A verificação confere sua identidade para dar mais segurança a quem contrata, '
            'junto com avaliações reais de clientes e pagamento protegido no app.',
            style: TipografiaTrato.corpoPequeno.copyWith(color: context.cores.textoSecundario),
          ),
          if (_podeEnviar) ...[
            const SizedBox(height: EspacosTrato.x4),
            CartaoTrato(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(Icons.badge_outlined, color: context.cores.petroleo, size: 20),
                      const SizedBox(width: EspacosTrato.x2),
                      Expanded(
                        child: Text('Documentos e orientações', style: TipografiaTrato.corpoForte),
                      ),
                    ],
                  ),
                  const SizedBox(height: EspacosTrato.x3),
                  Text(
                    '• Documentos aceitos: CNH ou RG original (físico ou digital emitido pelo gov.br), legível e dentro da validade.',
                    style: TipografiaTrato.corpoPequeno,
                  ),
                  const SizedBox(height: EspacosTrato.x2),
                  Text(
                    '• Como mandar o documento: Retire do plástico protetor. Posicione sobre uma superfície plana, em ambiente bem iluminado. Enquadre a CNH aberta ou frente e verso do RG sem cortar bordas e sem reflexos.',
                    style: TipografiaTrato.corpoPequeno,
                  ),
                  const SizedBox(height: EspacosTrato.x2),
                  Text(
                    '• Como tirar a selfie: Segure o mesmo documento ao lado do seu rosto, olhando para a câmera em local iluminado. Não cubra o rosto nem os dados do documento. Não use óculos escuros, boné ou máscara.',
                    style: TipografiaTrato.corpoPequeno,
                  ),
                ],
              ),
            ),
            const TituloSecao('Envie duas fotos'),
            CampoFoto(
              rotulo: 'Foto do documento',
              dica: 'CNH aberta ou RG (frente e verso), fora do plástico e legível',
              referencia: _documento,
              aoTocar: () => _capturar(widget.aoCapturarDocumento, (r) => _documento = r),
            ),
            const SizedBox(height: EspacosTrato.x3),
            CampoFoto(
              rotulo: 'Selfie segurando o documento',
              dica: 'Segure o documento ao lado do rosto, bem iluminado e nítido',
              referencia: _selfie,
              aoTocar: () => _capturar(widget.aoCapturarSelfie, (r) => _selfie = r),
            ),
          ],
          const TituloSecao('Seus dados, em linguagem simples'),
          CartaoTrato(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _BlocoLgpd(titulo: 'Para que usamos', texto: l.finalidade),
                const SizedBox(height: EspacosTrato.x3),
                _BlocoLgpd(titulo: 'Por quanto tempo guardamos', texto: l.retencao),
                const SizedBox(height: EspacosTrato.x3),
                _BlocoLgpd(titulo: 'Quem pode ver', texto: l.quemVe),
              ],
            ),
          ),
          if (_podeEnviar) ...[
            const SizedBox(height: EspacosTrato.x3),
            CheckboxListTile(
              key: const Key('ciente_lgpd'),
              value: _ciente,
              onChanged: (v) => setState(() => _ciente = v ?? false),
              controlAffinity: ListTileControlAffinity.leading,
              contentPadding: EdgeInsets.zero,
              activeColor: context.cores.petroleo,
              title: Text(
                'Li como meus dados serão usados e quero enviar.',
                style: TipografiaTrato.corpo,
              ),
            ),
          ],
          if (_enviado) ...[
            const SizedBox(height: EspacosTrato.x3),
            const AvisoFaixa(
              texto: 'Recebemos suas fotos. Avisaremos quando a análise terminar.',
              tipo: TipoStatus.info,
              icone: Icons.info_outline,
            ),
          ],
        ],
      ),
    );
  }
}

class _BlocoLgpd extends StatelessWidget {
  const _BlocoLgpd({required this.titulo, required this.texto});

  final String titulo;
  final String texto;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(titulo, style: TipografiaTrato.corpoForte),
        const SizedBox(height: EspacosTrato.x1),
        Text(texto, style: TipografiaTrato.corpo),
      ],
    );
  }
}

class _CartaoStatus extends StatelessWidget {
  const _CartaoStatus({required this.status, required this.motivo});

  final StatusVerificacao status;
  final String? motivo;

  @override
  Widget build(BuildContext context) {
    final (texto, tipo, icone, explica) = switch (status) {
      StatusVerificacao.naoEnviada => (
          'Ainda não enviada',
          TipoStatus.alerta,
          Icons.hourglass_empty,
          'Envie as fotos abaixo para começar a análise.'
        ),
      StatusVerificacao.emAnalise => (
          'Em análise',
          TipoStatus.info,
          Icons.hourglass_top,
          'Estamos conferindo suas fotos. Você será avisado quando terminar.'
        ),
      StatusVerificacao.aprovada => (
          'Aprovada',
          TipoStatus.sucesso,
          Icons.check_circle_outline,
          'Seu documento foi conferido.'
        ),
      StatusVerificacao.pendente => (
          'Pendente',
          TipoStatus.alerta,
          Icons.error_outline,
          'Precisamos que você envie de novo.'
        ),
    };
    return CartaoTrato(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ChipStatus(texto: texto, tipo: tipo, icone: icone),
          const SizedBox(height: EspacosTrato.x2),
          Text(explica, style: TipografiaTrato.corpo),
          if (status == StatusVerificacao.pendente && motivo != null) ...[
            const SizedBox(height: EspacosTrato.x2),
            Text('Motivo: $motivo', style: TipografiaTrato.corpoForte),
          ],
        ],
      ),
    );
  }
}
