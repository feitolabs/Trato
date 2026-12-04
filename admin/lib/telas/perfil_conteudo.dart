import 'dart:async';

import 'package:flutter/material.dart';

import '../componentes/base.dart';
import '../dados/api_admin.dart';
import '../dados/modelos.dart';
import '../nucleo/escopo.dart';
import '../nucleo/formato.dart';
import '../tema/tema.dart';
import 'modal_sigiloso.dart';
import 'portfolio_profissional.dart';
import 'provas_modal.dart' show abrirLinkProtegido;

const kAvisoConteudoPerfil = 'Remoção por direito autoral ou de imagem (Termos 21.9). A conta, os pedidos e os '
    'valores não mudam.';

const kEfeitoRemoverAvatar = 'A foto de perfil não aparece para ninguém. A pessoa pode enviar outra foto e pode '
    'contestar. A conta, os pedidos e os valores não mudam.';

const kEfeitoRemoverBio = 'A biografia não aparece para outras pessoas. Enquanto a remoção valer, a pessoa pode '
    'apagar a biografia, mas não escrever outra, e pode contestar.';

const kFotoNaoRemovivel = 'Esta foto não tem envio registrado e não pode ser removida por aqui.';

const kLinkPerfilVencido = 'O link da foto venceu. Atualize para abrir de novo.';

const kRepetirRemocaoPerfil = 'A remoção pode ter sido gravada. Repetir é seguro: enquanto a remoção valer, o '
    'servidor não cria outra medida.';

/// Validade do link assinado da foto; o servidor não informa o prazo nesta rota.
const _kValidadeLink = Duration(seconds: 300);

String _mensagem(Object e) => e is ErroApi ? e.mensagem : 'Não deu para ler a resposta do servidor.';

/// Foto de perfil e biografia na ficha (Termos 21.9). Permissão `medidas_aplicar`.
class SecaoConteudoPerfil extends StatefulWidget {
  const SecaoConteudoPerfil({super.key, required this.usuarioId});
  final String usuarioId;

  @override
  State<SecaoConteudoPerfil> createState() => _SecaoConteudoPerfilState();
}

class _SecaoConteudoPerfilState extends State<SecaoConteudoPerfil>
    with SomeComASessao, AutomaticKeepAliveClientMixin {
  PerfilConteudo? _dados;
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
      final r = await context.api.verConteudoPerfil(widget.usuarioId);
      if (!mounted || leitura != _leitura || !context.sessao.logado) return;
      if (r.foto?.url != null) {
        _validade = Timer(_kValidadeLink, () {
          if (mounted) setState(() => _venceu = true);
        });
      }
      setState(() => _dados = r);
    } catch (e) {
      if (mounted && leitura == _leitura) setState(() => _erro = _mensagem(e));
    }
  }

  Future<void> _remover({
    required String titulo,
    required String consequencia,
    required List<Widget> detalhes,
    required Future<bool> Function(ApiAdmin, String, String?) enviar,
    required String removido,
    required String jaRemovido,
  }) async {
    var enviou = false;
    setState(() => _erroAcao = null);
    await mostrarModal<void>(
      context,
      largura: 560,
      construir: (_) => ModalRemover(
        titulo: titulo,
        consequencia: consequencia,
        detalhes: detalhes,
        enviar: enviar,
        removido: removido,
        jaRemovido: jaRemovido,
        repetir: kRepetirRemocaoPerfil,
        aoEnviar: () => enviou = true,
      ),
    );
    // Com ou sem sucesso, relê: o servidor é quem sabe o estado.
    if (enviou && mounted) await _carregar();
  }

  void _removerFoto(String uploadId) => _remover(
        titulo: 'Remover foto de perfil',
        consequencia: kEfeitoRemoverAvatar,
        detalhes: const [],
        enviar: (api, motivo, nota) =>
            api.removerFotoPerfil(widget.usuarioId, uploadId, motivo: motivo, notaInterna: nota),
        removido: 'Foto de perfil removida.',
        jaRemovido: 'Esta foto já estava removida. Nada novo foi criado.',
      );

  void _removerBio(BioPerfil bio) => _remover(
        titulo: 'Remover biografia',
        consequencia: kEfeitoRemoverBio,
        detalhes: [Linha('Biografia', bio.texto)],
        enviar: (api, motivo, nota) =>
            api.removerBio(widget.usuarioId, bio.bioId, motivo: motivo, notaInterna: nota),
        removido: 'Biografia removida.',
        jaRemovido: 'Esta biografia já estava removida. Nada novo foi criado.',
      );

  /// Desfazer usa a mesma reversão de medida da tela de Medidas.
  Future<void> _reverter(String medidaId, String efeito) async {
    if (_revertendo) return;
    final motivo = await pedirMotivo(
      context,
      titulo: 'Reverter a remoção?',
      descricao: efeito,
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

  Widget _chip(bool removida, String estado) => Align(
        alignment: Alignment.centerLeft,
        child: ChipEstado(
          switch (estado) { 'visivel' => 'Visível', 'removida' => 'Removida', final outro => outro },
          tom: removida ? Tom.erro : Tom.ok,
        ),
      );

  Widget _botoes(List<Widget> botoes) =>
      Wrap(spacing: EspacosTrato.x2, runSpacing: EspacosTrato.x2, children: botoes);

  Widget _cartao(String titulo, List<Widget> filhos) => Padding(
        padding: const EdgeInsets.only(bottom: EspacosTrato.intervaloCartoes),
        child: CartaoSecao(
          titulo: titulo,
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: filhos),
        ),
      );

  Widget _mudo(String texto) => Text(texto, style: TipografiaTrato.corpo.copyWith(color: CoresTrato.textoMudo));

  /// Remoções em vigor de um conteúdo que já não é o atual: só dá para reverter.
  List<Widget> _anteriores(List<String> medidas, String? atual, String rotulo, String efeito) {
    final outras = [for (final m in medidas) if (m != atual) m];
    return [
      for (final (i, m) in outras.indexed) ...[
        const SizedBox(height: EspacosTrato.x2),
        Text('Há uma remoção anterior em vigor ($rotulo).', style: TipografiaTrato.legenda),
        const SizedBox(height: EspacosTrato.x1),
        _botoes([
          BotaoTrato.secundario(
            'Reverter remoção anterior ($rotulo${outras.length > 1 ? ' ${i + 1}' : ''})',
            aoPressionar: _revertendo ? null : () => _reverter(m, efeito),
          ),
        ]),
      ],
    ];
  }

  Widget _foto(PerfilConteudo d) {
    final f = d.foto;
    final removida = f?.estado == 'removida';
    final url = _venceu ? null : f?.url;
    return _cartao('Foto de perfil', [
      if (f == null)
        _mudo('Sem foto de perfil.')
      else ...[
        _chip(removida, f.estado),
        const SizedBox(height: EspacosTrato.x2),
        if (f.removidaEm case final em?) Linha('Removida em', formatarData(em)),
        if (f.url == null)
          Text('Arquivo indisponível agora. Atualize para tentar de novo.', style: TipografiaTrato.legenda),
        if (_venceu) const BannerInfo(kLinkPerfilVencido, tom: Tom.alerta),
        if (f.estado == 'visivel' && f.uploadId == null) Text(kFotoNaoRemovivel, style: TipografiaTrato.legenda),
        const SizedBox(height: EspacosTrato.x2),
        _botoes([
          if (url != null)
            BotaoTrato.secundario('Abrir foto de perfil', aoPressionar: () => abrirLinkProtegido(context, url)),
          if (f.estado == 'visivel' && f.uploadId != null)
            BotaoTrato.destrutivo('Remover foto de perfil',
                aoPressionar: _revertendo ? null : () => _removerFoto(f.uploadId!)),
          if (removida && f.medidaId != null)
            BotaoTrato.secundario('Reverter remoção da foto de perfil',
                aoPressionar: _revertendo ? null : () => _reverter(f.medidaId!, kEfeitoReverterRemocaoAvatar)),
        ]),
      ],
      ..._anteriores(d.medidasFoto, f?.medidaId, 'foto', kEfeitoReverterRemocaoAvatar),
    ]);
  }

  Widget _bio(PerfilConteudo d) {
    final b = d.bio;
    final removida = b?.estado == 'removida';
    return _cartao('Biografia', [
      if (b == null)
        _mudo('Sem biografia.')
      else ...[
        _chip(removida, b.estado),
        const SizedBox(height: EspacosTrato.x2),
        Linha('Texto', b.texto),
        if (b.removidaEm case final em?) Linha('Removida em', formatarData(em)),
        const SizedBox(height: EspacosTrato.x2),
        _botoes([
          if (b.estado == 'visivel')
            BotaoTrato.destrutivo('Remover biografia', aoPressionar: _revertendo ? null : () => _removerBio(b)),
          if (removida && b.medidaId != null)
            BotaoTrato.secundario('Reverter remoção da biografia',
                aoPressionar: _revertendo ? null : () => _reverter(b.medidaId!, kEfeitoReverterRemocaoBio)),
        ]),
      ],
      ..._anteriores(d.medidasBio, b?.medidaId, 'biografia', kEfeitoReverterRemocaoBio),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final dados = _dados;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('Foto de perfil e biografia', style: TipografiaTrato.secao),
        const SizedBox(height: EspacosTrato.x2),
        Text(kAvisoConteudoPerfil, style: TipografiaTrato.legenda),
        const SizedBox(height: EspacosTrato.x2),
        if (_erroAcao case final erro?) ...[
          BannerInfo(erro, titulo: 'Não foi feito.', tom: Tom.erro),
          const SizedBox(height: EspacosTrato.x2),
        ],
        if (_erro case final erro?) ...[
          BannerInfo(erro, titulo: 'Não foi possível carregar o perfil.', tom: Tom.erro),
          const SizedBox(height: EspacosTrato.x2),
          Align(alignment: Alignment.centerLeft, child: BotaoTrato.secundario('Tentar novamente', aoPressionar: _carregar)),
        ] else if (dados == null)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: EspacosTrato.x4),
            child: Center(child: CircularProgressIndicator()),
          )
        else ...[
          Align(alignment: Alignment.centerLeft, child: BotaoTrato.secundario('Atualizar perfil', aoPressionar: _carregar)),
          const SizedBox(height: EspacosTrato.x3),
          _foto(dados),
          _bio(dados),
        ],
      ],
    );
  }
}
