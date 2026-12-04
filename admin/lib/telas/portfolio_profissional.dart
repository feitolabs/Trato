import 'dart:async';

import 'package:flutter/material.dart';

import '../componentes/base.dart';
import '../dados/api_admin.dart';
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

const kAvisoTextoTravado = 'Enquanto houver um texto removido em vigor, o profissional pode apagar, reordenar e '
    'adicionar fotos, mas não pode criar nem alterar textos. Mudar maiúsculas, pontuação ou numeração não traz o '
    'texto de volta.';

const kEfeitoRemoverTexto = 'O item deixa de aparecer para outras pessoas. A conta, os pedidos e os valores não '
    'mudam. O profissional pode contestar.';

const kEfeitoReverterRemocaoTexto = 'O texto volta a aparecer se ainda estiver no portfólio. O '
    'profissional é avisado da reversão; o motivo abaixo é interno.';

const kEfeitoReverterRemocaoAvatar = 'Se a foto de perfil não tiver sido trocada, ela volta. O usuário é avisado da '
    'reversão; o motivo abaixo é interno.';

const kEfeitoReverterRemocaoBio = 'Volta a aparecer a biografia que continuar no perfil. O usuário é avisado da '
    'reversão; o motivo abaixo é interno.';

const kTextoForaDoPerfil = 'Este item não está mais no perfil. O texto removido está no aviso abaixo.';

/// Frase da reversão de uma medida de remoção de conteúdo, conforme o que foi removido.
String efeitoReverterRemocao(String? conteudoTipo) => switch (conteudoTipo) {
      'portfolio_foto' => kEfeitoReverterRemocaoFoto,
      'portfolio_texto' => kEfeitoReverterRemocaoTexto,
      'foto_perfil' => kEfeitoReverterRemocaoAvatar,
      'bio' => kEfeitoReverterRemocaoBio,
      _ => 'O conteúdo removido pode voltar a aparecer. O profissional é avisado da reversão; o motivo abaixo é '
          'interno.',
    };

String avisoDeVariantes(int quantas) =>
    'Este item tem $quantas versões de texto. A remoção vale para todas as que aparecem abaixo.';

/// Todos os pares de um item, numerados quando há mais de um.
List<Widget> _linhasDoTexto(List<VarianteTexto> textos) => [
      if (textos.length > 1) ...[
        BannerInfo(avisoDeVariantes(textos.length), tom: Tom.alerta),
        const SizedBox(height: EspacosTrato.x2),
      ],
      for (final (i, v) in textos.indexed) ...[
        if (textos.length > 1) ...[
          if (i > 0) const Divider(),
          Text('Versão ${i + 1} de ${textos.length}', style: TipografiaTrato.corpoForte),
        ],
        Linha('Título', v.titulo?.isNotEmpty == true ? v.titulo! : 'Sem título'),
        Linha('Descrição', v.descricao?.isNotEmpty == true ? v.descricao! : 'Sem descrição'),
      ],
    ];

const kRepetirRemocaoTexto = 'A remoção pode ter sido gravada. Repetir é seguro: enquanto o texto estiver removido, '
    'o servidor não cria outra medida.';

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
      construir: (_) => ModalRemover(
        titulo: 'Remover foto do portfólio',
        consequencia: kEfeitoRemoverFoto,
        detalhes: [Linha('Foto enviada em', formatarData(foto.enviadaEm))],
        enviar: (api, motivo, nota) => api.removerFotoPortfolio(foto.uploadId, motivo: motivo, notaInterna: nota),
        removido: 'Foto removida do portfólio.',
        jaRemovido: 'Esta foto já estava removida. Nada novo foi criado.',
        repetir: kRepetirRemocao,
        aoEnviar: () => enviou = true,
      ),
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

/// Itens de texto do portfólio (Termos 21.9), com o mesmo padrão das fotos.
class SecaoTextosPortfolio extends StatefulWidget {
  const SecaoTextosPortfolio({super.key, required this.profissionalId});
  final String profissionalId;

  @override
  State<SecaoTextosPortfolio> createState() => _SecaoTextosPortfolioState();
}

class _SecaoTextosPortfolioState extends State<SecaoTextosPortfolio>
    with SomeComASessao, AutomaticKeepAliveClientMixin {
  List<TextoPortfolio>? _itens;
  bool _revertendo = false;
  String? _erro;
  String? _erroAcao;
  bool _iniciou = false;
  int _leitura = 0;

  @override
  bool get wantKeepAlive => true;

  @override
  void limparSigiloso() => _itens = null;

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
    setState(() {
      _itens = null;
      _erro = null;
    });
    try {
      final r = await context.api.listarTextosPortfolio(widget.profissionalId);
      // A sessão caiu enquanto carregava: o texto é descartado.
      if (!mounted || leitura != _leitura || !context.sessao.logado) return;
      setState(() => _itens = r);
    } catch (e) {
      if (mounted && leitura == _leitura) setState(() => _erro = _mensagem(e));
    }
  }

  Future<void> _remover(TextoPortfolio item) async {
    var enviou = false;
    setState(() => _erroAcao = null);
    await mostrarModal<void>(
      context,
      largura: 560,
      construir: (_) => ModalRemover(
        titulo: 'Remover texto do portfólio',
        consequencia: kEfeitoRemoverTexto,
        aviso: kAvisoTextoTravado,
        detalhes: _linhasDoTexto(item.textos),
        enviar: (api, motivo, nota) =>
            api.removerTextoPortfolio(widget.profissionalId, item.textoId, motivo: motivo, notaInterna: nota),
        removido: 'Texto removido do portfólio.',
        jaRemovido: 'Este texto já estava removido. Nada novo foi criado.',
        repetir: kRepetirRemocaoTexto,
        aoEnviar: () => enviou = true,
      ),
    );
    if (enviou && mounted) await _carregar();
  }

  Future<void> _reverter(String medidaId) async {
    if (_revertendo) return;
    final motivo = await pedirMotivo(
      context,
      titulo: 'Reverter a remoção?',
      descricao: kEfeitoReverterRemocaoTexto,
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
      if (mounted) mostrarAviso(context, 'Medida revertida.');
    } catch (e) {
      if (mounted) setState(() => _erroAcao = _mensagem(e));
    }
    if (!mounted) return;
    await _carregar();
    if (mounted) setState(() => _revertendo = false);
  }

  Widget _item(TextoPortfolio t, int numero) {
    final removido = t.estado == 'removido';
    return Padding(
      padding: const EdgeInsets.only(bottom: EspacosTrato.intervaloCartoes),
      child: CartaoSecao(
        titulo: 'Texto $numero',
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Align(
              alignment: Alignment.centerLeft,
              child: ChipEstado(
                switch (t.estado) { 'visivel' => 'Visível', 'removido' => 'Removido', final outro => outro },
                tom: removido ? Tom.erro : Tom.ok,
              ),
            ),
            const SizedBox(height: EspacosTrato.x2),
            if (!t.noPerfil) Text(kTextoForaDoPerfil, style: TipografiaTrato.legenda),
            ..._linhasDoTexto(t.textos),
            if (t.removidoEm case final em?) Linha('Removido em', formatarData(em)),
            if (t.aviso case final aviso?) Linha('Aviso ao profissional', aviso),
            if (t.estado == 'visivel' || (removido && t.medidaId != null)) ...[
              const SizedBox(height: EspacosTrato.x2),
              Align(
                alignment: Alignment.centerLeft,
                child: removido
                    ? BotaoTrato.secundario('Reverter remoção do texto',
                        aoPressionar: _revertendo ? null : () => _reverter(t.medidaId!))
                    : BotaoTrato.destrutivo('Remover texto',
                        aoPressionar: _revertendo ? null : () => _remover(t)),
              ),
            ],
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final itens = _itens;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('Textos do portfólio', style: TipografiaTrato.secao),
        const SizedBox(height: EspacosTrato.x2),
        const BannerInfo(kAvisoTextoTravado, tom: Tom.alerta),
        const SizedBox(height: EspacosTrato.x2),
        if (_erroAcao case final erro?) ...[
          BannerInfo(erro, titulo: 'Não foi feito.', tom: Tom.erro),
          const SizedBox(height: EspacosTrato.x2),
        ],
        if (_erro case final erro?) ...[
          BannerInfo(erro, titulo: 'Não foi possível carregar os textos.', tom: Tom.erro),
          const SizedBox(height: EspacosTrato.x2),
          Align(alignment: Alignment.centerLeft, child: BotaoTrato.secundario('Tentar novamente', aoPressionar: _carregar)),
        ] else if (itens == null)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: EspacosTrato.x4),
            child: Center(child: CircularProgressIndicator()),
          )
        else ...[
          Align(alignment: Alignment.centerLeft, child: BotaoTrato.secundario('Atualizar textos', aoPressionar: _carregar)),
          const SizedBox(height: EspacosTrato.x3),
          if (itens.isEmpty)
            Text('Nenhum item de texto no portfólio.', style: TipografiaTrato.corpo.copyWith(color: CoresTrato.textoMudo))
          else
            for (final (i, t) in itens.indexed) _item(t, i + 1),
        ],
      ],
    );
  }
}

/// Remoção de foto ou de texto: motivo, nota interna, revisão e confirmação.
class ModalRemover extends StatefulWidget {
  const ModalRemover({
    super.key,
    required this.titulo,
    required this.consequencia,
    required this.detalhes,
    required this.enviar,
    required this.removido,
    required this.jaRemovido,
    required this.repetir,
    required this.aoEnviar,
    this.aviso,
  });
  final String titulo;
  final String consequencia;
  final List<Widget> detalhes;

  /// True: já estava removido.
  final Future<bool> Function(ApiAdmin api, String motivo, String? notaInterna) enviar;
  final String removido;
  final String jaRemovido;
  final String repetir;
  final String? aviso;
  final VoidCallback aoEnviar;

  @override
  State<ModalRemover> createState() => _ModalRemoverState();
}

class _ModalRemoverState extends State<ModalRemover> with SomeComASessao {
  final _motivo = TextEditingController();
  final _nota = TextEditingController();
  bool _revisando = false;
  bool _enviando = false;
  String? _erro;

  @override
  void limparSigiloso() {
    _motivo.clear();
    _nota.clear();
  }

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
      final repetida = await widget.enviar(context.api, _motivo.text.trim(), nota.isEmpty ? null : nota);
      if (!mounted) return;
      mostrarAviso(context, repetida ? widget.jaRemovido : widget.removido);
      Navigator.of(context).pop();
    } catch (e) {
      if (!mounted) return;
      // Sem código HTTP: a resposta se perdeu ou o servidor falhou no meio.
      final semResposta = e is! ErroApi || (e.status == null && !e.proibido && !e.sessao);
      setState(() {
        _erro = semResposta ? '${_mensagem(e)} ${widget.repetir}' : _mensagem(e);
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
        titulo: _revisando ? 'Confirmar a remoção?' : widget.titulo,
        consequencia: widget.consequencia,
        filhos: [
          if (_erro != null) ...[
            BannerInfo(_erro!, titulo: 'Não foi feito.', tom: Tom.erro),
            const SizedBox(height: EspacosTrato.x3),
          ],
          if (widget.aviso case final aviso?) ...[
            BannerInfo(aviso, tom: Tom.alerta),
            const SizedBox(height: EspacosTrato.x3),
          ],
          ...widget.detalhes,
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
