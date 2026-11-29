import 'dart:async';

import 'package:flutter/material.dart';

import '../componentes/base.dart';
import '../dados/modelos.dart';
import '../nucleo/escopo.dart';
import '../nucleo/formato.dart';
import '../tema/tema.dart';
import 'modal_sigiloso.dart';
import 'provas_modal.dart' show abrirLinkProtegido, formatoDoArquivo;

const kAvisoPortfolio = 'Remoção por direito autoral ou de imagem (Termos 21.9). A conta, os pedidos e os valores '
    'não mudam. Revertida a medida, a foto volta.';

const kEfeitoRemoverFoto = 'A foto sai do portfólio e não aparece para ninguém. A conta, os pedidos e os valores não '
    'mudam. O profissional pode contestar; revertida a medida, a foto volta.';

const kEfeitoReverterRemocaoFoto = 'A foto volta ao portfólio. O profissional é avisado da reversão; o motivo abaixo '
    'é interno.';

const kLinksVencidos = 'Os links das fotos venceram. Atualize para abrir de novo.';

const kRepetirRemocao = 'A remoção pode ter sido gravada. Repetir é seguro: enquanto a foto estiver removida, o '
    'servidor não cria outra medida.';

const _kMaximo = 2000;

String _mensagem(Object e) => e is ErroApi ? e.mensagem : 'Não deu para ler a resposta do servidor.';

/// Fotos de portfólio na ficha do profissional. Permissão `medidas_aplicar`. A falha daqui fica
/// dentro da seção: o resto da ficha continua.
class SecaoPortfolio extends StatefulWidget {
  const SecaoPortfolio({super.key, required this.profissionalId});
  final String profissionalId;

  @override
  State<SecaoPortfolio> createState() => _SecaoPortfolioState();
}

class _SecaoPortfolioState extends State<SecaoPortfolio> with SomeComASessao, AutomaticKeepAliveClientMixin {
  PortfolioProfissional? _dados;
  Timer? _validade;
  bool _venceu = false;
  bool _revertendo = false;
  String? _erro;
  String? _erroAcao;
  bool _iniciou = false;
  int _leitura = 0;

  @override
  bool get wantKeepAlive => true;

  @override
  void limparSigiloso() {
    _validade?.cancel();
    _dados = null;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_iniciou) return;
    _iniciou = true;
    _carregar();
  }

  @override
  void dispose() {
    limparSigiloso();
    super.dispose();
  }

  Future<void> _carregar() async {
    final leitura = ++_leitura;
    _validade?.cancel();
    setState(() {
      _dados = null;
      _erro = null;
      _venceu = false;
    });
    try {
      final r = await context.api.listarPortfolio(widget.profissionalId);
      if (!mounted || leitura != _leitura || !context.sessao.logado) return;
      _validade = Timer(Duration(seconds: r.urlExpiraEmSegundos), () {
        if (mounted) setState(() => _venceu = true);
      });
      setState(() => _dados = r);
    } catch (e) {
      if (mounted && leitura == _leitura) setState(() => _erro = _mensagem(e));
    }
  }

  Future<void> _remover(FotoPortfolio foto) async {
    var enviou = false;
    setState(() => _erroAcao = null);
    await mostrarModal<void>(
      context,
      largura: 560,
      construir: (_) => _ModalRemoverFoto(foto: foto, aoEnviar: () => enviou = true),
    );
    // Com ou sem sucesso, relê: o servidor é quem sabe o estado da foto.
    if (enviou && mounted) await _carregar();
  }

  /// Desfazer usa a mesma reversão de medida da tela de Medidas.
  Future<void> _reverter(String medidaId) async {
    if (_revertendo) return;
    final motivo = await pedirMotivo(
      context,
      titulo: 'Reverter a remoção?',
      descricao: kEfeitoReverterRemocaoFoto,
      rotuloConfirmar: 'Reverter medida',
    );
    if (motivo == null || !mounted || _revertendo) return;
    final api = context.api;
    setState(() {
      _revertendo = true;
      _erroAcao = null;
    });
    try {
      await api.reverterMedida(medidaId, motivo: motivo);
      if (mounted) mostrarAviso(context, 'Medida revertida. A foto volta ao portfólio.');
    } catch (e) {
      if (mounted) setState(() => _erroAcao = _mensagem(e));
    }
    if (!mounted) return;
    await _carregar();
    if (mounted) setState(() => _revertendo = false);
  }

  Widget _foto(FotoPortfolio f, int numero) {
    final removida = f.estado == 'removida';
    final url = _venceu ? null : f.url;
    return Padding(
      padding: const EdgeInsets.only(bottom: EspacosTrato.intervaloCartoes),
      child: CartaoSecao(
        titulo: 'Foto $numero',
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Align(
              alignment: Alignment.centerLeft,
              child: ChipEstado(
                switch (f.estado) { 'visivel' => 'Visível', 'removida' => 'Removida', final outro => outro },
                tom: removida ? Tom.erro : Tom.ok,
              ),
            ),
            const SizedBox(height: EspacosTrato.x2),
            Linha('Formato', formatoDoArquivo(f.tipoConteudo) ?? 'arquivo'),
            Linha('Enviada em', formatarData(f.enviadaEm)),
            if (f.removidaEm case final em?) Linha('Removida em', formatarData(em)),
            if (f.url == null)
              Text('Arquivo indisponível agora. Atualize para tentar de novo.', style: TipografiaTrato.legenda),
            const SizedBox(height: EspacosTrato.x2),
            Wrap(
              spacing: EspacosTrato.x2,
              runSpacing: EspacosTrato.x2,
              children: [
                if (url != null)
                  BotaoTrato.secundario('Abrir foto', aoPressionar: () => abrirLinkProtegido(context, url)),
                if (f.estado == 'visivel')
                  BotaoTrato.destrutivo('Remover foto', aoPressionar: _revertendo ? null : () => _remover(f)),
                if (removida && f.medidaId != null)
                  BotaoTrato.secundario('Reverter remoção',
                      aoPressionar: _revertendo ? null : () => _reverter(f.medidaId!)),
              ],
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final dados = _dados;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('Fotos do portfólio', style: TipografiaTrato.secao),
        const SizedBox(height: EspacosTrato.x2),
        Text(kAvisoPortfolio, style: TipografiaTrato.legenda),
        const SizedBox(height: EspacosTrato.x2),
        if (_erroAcao case final erro?) ...[
          BannerInfo(erro, titulo: 'Não foi feito.', tom: Tom.erro),
          const SizedBox(height: EspacosTrato.x2),
        ],
        if (_erro case final erro?) ...[
          BannerInfo(erro, titulo: 'Não foi possível carregar as fotos.', tom: Tom.erro),
          const SizedBox(height: EspacosTrato.x2),
          Align(alignment: Alignment.centerLeft, child: BotaoTrato.secundario('Tentar novamente', aoPressionar: _carregar)),
        ] else if (dados == null)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: EspacosTrato.x4),
            child: Center(child: CircularProgressIndicator()),
          )
        else ...[
          if (_venceu) ...[
            const BannerInfo(kLinksVencidos, tom: Tom.alerta),
            const SizedBox(height: EspacosTrato.x2),
          ],
          Align(alignment: Alignment.centerLeft, child: BotaoTrato.secundario('Atualizar fotos', aoPressionar: _carregar)),
          const SizedBox(height: EspacosTrato.x3),
          if (dados.fotos.isEmpty)
            Text('Nenhuma foto no portfólio.', style: TipografiaTrato.corpo.copyWith(color: CoresTrato.textoMudo))
          else
            for (final (i, f) in dados.fotos.indexed) _foto(f, i + 1),
          if (dados.temMais)
            BannerInfo(
              'Há fotos mais antigas que não aparecem aqui. A lista mostra ${dados.fotos.length}.',
              titulo: 'Tem mais fotos.',
              tom: Tom.alerta,
            ),
        ],
      ],
    );
  }
}

class _ModalRemoverFoto extends StatefulWidget {
  const _ModalRemoverFoto({required this.foto, required this.aoEnviar});
  final FotoPortfolio foto;
  final VoidCallback aoEnviar;

  @override
  State<_ModalRemoverFoto> createState() => _ModalRemoverFotoState();
}

class _ModalRemoverFotoState extends State<_ModalRemoverFoto> {
  final _motivo = TextEditingController();
  final _nota = TextEditingController();
  bool _revisando = false;
  bool _enviando = false;
  String? _erro;

  @override
  void dispose() {
    _motivo.dispose();
    _nota.dispose();
    super.dispose();
  }

  bool get _valido {
    final n = _motivo.text.trim().length;
    return n >= kMotivoMinimo && n <= _kMaximo && _nota.text.trim().length <= _kMaximo;
  }

  Future<void> _enviar() async {
    if (_enviando) return;
    setState(() {
      _enviando = true;
      _erro = null;
    });
    widget.aoEnviar();
    final nota = _nota.text.trim();
    try {
      final jaRemovida = await context.api.removerFotoPortfolio(widget.foto.uploadId,
          motivo: _motivo.text.trim(), notaInterna: nota.isEmpty ? null : nota);
      if (!mounted) return;
      mostrarAviso(context,
          jaRemovida ? 'Esta foto já estava removida. Nada novo foi criado.' : 'Foto removida do portfólio.');
      Navigator.of(context).pop();
    } catch (e) {
      if (!mounted) return;
      // Sem código HTTP: a resposta se perdeu ou o servidor falhou no meio.
      final semResposta = e is! ErroApi || (e.status == null && !e.proibido && !e.sessao);
      setState(() {
        _erro = semResposta ? '${_mensagem(e)} $kRepetirRemocao' : _mensagem(e);
        _enviando = false;
        _revisando = false;
      });
    }
  }

  Widget _campo(TextEditingController c, String rotulo, String ajuda) => Padding(
        padding: const EdgeInsets.only(top: EspacosTrato.x3),
        child: TextField(
          controller: c,
          minLines: 2,
          maxLines: 5,
          maxLength: _kMaximo,
          onChanged: (_) => setState(() {}),
          decoration: InputDecoration(labelText: rotulo, helperText: ajuda, helperMaxLines: 2),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final nota = _nota.text.trim();
    return PopScope(
      canPop: !_enviando,
      child: CorpoModal(
        titulo: _revisando ? 'Confirmar a remoção?' : 'Remover foto do portfólio',
        consequencia: kEfeitoRemoverFoto,
        filhos: [
          if (_erro != null) ...[
            BannerInfo(_erro!, titulo: 'Não foi feito.', tom: Tom.erro),
            const SizedBox(height: EspacosTrato.x3),
          ],
          Linha('Foto enviada em', formatarData(widget.foto.enviadaEm)),
          if (_revisando) ...[
            Linha('Motivo (o profissional lê)', _motivo.text.trim()),
            Linha('Nota interna', nota.isEmpty ? 'Nenhuma' : nota),
          ] else ...[
            _campo(_motivo, 'Motivo (o profissional lê)', 'Pelo menos $kMotivoMinimo caracteres'),
            _campo(_nota, 'Nota interna (opcional)', 'Só aparece no painel'),
          ],
          const SizedBox(height: EspacosTrato.x3),
          const AvisoAuditoria(),
        ],
        acoes: [
          BotaoTrato.secundario(
            _revisando ? 'Voltar' : 'Cancelar',
            aoPressionar: _enviando
                ? null
                : () => _revisando ? setState(() => _revisando = false) : Navigator.of(context).pop(),
          ),
          if (_revisando)
            BotaoTrato.destrutivo(
              'Confirmar remoção',
              carregando: _enviando,
              rotuloCarregando: 'Removendo',
              aoPressionar: _enviando ? null : _enviar,
            )
          else
            BotaoTrato.primario(
              'Revisar',
              aoPressionar: _valido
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
