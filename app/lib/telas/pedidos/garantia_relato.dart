/// Termos 8.3 e 8.4: relato do cliente na Garantia, depois da conclusão. Vai para um analista; o
/// app só envia e mostra o que o servidor devolve (protocolo e prazo de resposta).
library;

import 'package:flutter/material.dart';

import '../../componentes/componentes.dart';
import '../../dados/cliente_api.dart';
import '../../dados/envio_fotos.dart';
import '../../dados/erros.dart';
import '../../dados/servico_upload.dart';
import '../../tema/tema.dart';
import '../comuns/estados.dart';
import '../conclusao/campo_longo.dart';
import '../comuns/formato_aparelho.dart' show diaMesDoAparelho;

class SituacaoRelatoGarantia {
  const SituacaoRelatoGarantia({
    this.podeAbrir = false,
    this.prazoAte,
    this.protocolo,
    this.status,
    this.responderAte,
    this.decisao,
    this.contestarAte,
    this.contestacoes = const [],
  });

  factory SituacaoRelatoGarantia.deJson(Object? json) {
    final j = json is Map ? json : const {};
    String? texto(Object? v) =>
        v is String && v.trim().isNotEmpty ? v.trim() : null;
    return SituacaoRelatoGarantia(
      podeAbrir: j['pode_abrir'] == true,
      prazoAte: DateTime.tryParse('${j['prazo_ate']}'),
      protocolo: texto(j['protocolo']),
      status: texto(j['status']),
      responderAte: DateTime.tryParse('${j['responder_ate']}'),
      decisao: texto(j['decisao']),
      contestarAte: DateTime.tryParse('${j['contestar_ate']}'),
      contestacoes: ItemContestacao.lista(j['contestacoes']),
    );
  }

  final String? decisao;
  final DateTime? contestarAte;
  final List<ItemContestacao> contestacoes;
  final bool podeAbrir;
  final DateTime? prazoAte;
  final String? protocolo;
  final String? status;
  final DateTime? responderAte;

  bool get emAberto => protocolo != null && status != 'encerrado';

  /// Passou o prazo comum e não há relato em aberto: sobra o defeito que só apareceu agora.
  bool soVicioOculto(DateTime agora) =>
      !podeAbrir && !emAberto && prazoAte != null && agora.isAfter(prazoAte!);
}

/// O relato visto pelo profissional (Termos 8.5 e 8.7).
class ManifestacaoGarantia {
  const ManifestacaoGarantia({
    required this.protocolo,
    required this.relato,
    this.podeManifestar = false,
    this.decisao,
    this.contestarAte,
  });

  factory ManifestacaoGarantia.deJson(Object? json) {
    final j = json is Map ? json : const {};
    String texto(Object? v) => v is String ? v.trim() : '';
    final decisao = texto(j['decisao']);
    return ManifestacaoGarantia(
      protocolo: texto(j['protocolo']),
      relato: texto(j['relato']),
      podeManifestar: j['pode_manifestar'] == true,
      decisao: decisao.isEmpty ? null : decisao,
      contestarAte: DateTime.tryParse('${j['contestar_ate']}'),
    );
  }

  final String protocolo;
  final String relato;
  final bool podeManifestar;
  final String? decisao;
  final DateTime? contestarAte;
}

/// Uma contestação da lista (de qualquer das partes).
class ItemContestacao {
  const ItemContestacao({
    required this.protocolo,
    required this.texto,
    this.deProfissional = false,
    this.status,
    this.resultado,
    this.responderAte,
    this.minha = false,
    this.podeManifestar = false,
  });

  static List<ItemContestacao> lista(Object? json) => [
        for (final i in (json is List ? json : const []))
          if (i is Map)
            ItemContestacao(
              protocolo: '${i['protocolo'] ?? ''}',
              texto: '${i['texto'] ?? ''}',
              deProfissional: i['de'] == 'profissional',
              status: i['status'] as String?,
              resultado: i['resultado'] as String?,
              responderAte: DateTime.tryParse('${i['responder_ate']}'),
              minha: i['minha'] == true,
              podeManifestar: i['pode_manifestar'] == true,
            ),
      ];

  final String protocolo;
  final String texto;
  final bool deProfissional;
  final String? status;
  final String? resultado;
  final DateTime? responderAte;
  final bool minha;
  final bool podeManifestar;
}

const avisoTextoDoRelato =
    'O profissional vai ler este texto. Não inclua dados pessoais nem contato.';

const avisoTextoDaContestacao =
    'A outra parte vai ler este texto. Não inclua dados pessoais '
    'nem contato.';

/// Só cabe contestar com decisão, dentro do prazo e sem ter contestado.
bool cabeContestar(
        String? decisao, DateTime? ate, List<ItemContestacao> lista) =>
    decisao != null &&
    (ate == null || !DateTime.now().isAfter(ate)) &&
    !lista.any((c) => c.minha);

String textoDaDecisao(String decisao) => switch (decisao) {
      'procedente' => 'O relato foi considerado procedente.',
      'improcedente' => 'O relato foi considerado improcedente.',
      _ => decisao,
    };

/// Contestação da decisão (Termos 8.7): o que o servidor devolve.
class ContestacaoGarantia {
  const ContestacaoGarantia({required this.protocolo, this.responderAte});

  factory ContestacaoGarantia.deJson(Object? json) {
    final j = json is Map ? json : const {};
    return ContestacaoGarantia(
      protocolo: '${j['protocolo'] ?? ''}',
      responderAte: DateTime.tryParse('${j['responder_ate']}'),
    );
  }

  final String protocolo;
  final DateTime? responderAte;
}

abstract interface class ServicoGarantiaRelato {
  Future<ContestacaoGarantia> contestar(String pedidoId, String texto);

  /// Lista das duas partes; vazia se o servidor não tiver o que mostrar.
  Future<List<ItemContestacao>> contestacoes(String pedidoId);

  Future<void> responderContestacao(String pedidoId, String texto);

  /// Lado do profissional. Nulo: sem relato (404), sem acesso ou servidor sem a rota.
  Future<ManifestacaoGarantia?> verManifestacao(String pedidoId);

  Future<ManifestacaoGarantia> manifestar(String pedidoId, String texto);

  /// Nulo: nada a mostrar (servidor sem a rota, indisponível ou pessoa sem acesso).
  Future<SituacaoRelatoGarantia?> ver(String pedidoId);

  /// [fotos] são referências locais; sobem antes do relato.
  Future<SituacaoRelatoGarantia> relatar(
    String pedidoId, {
    required String descricao,
    required String resultadoEsperado,
    List<String> fotos = const [],
    bool vicioOculto = false,
  });
}

class ServicoGarantiaRelatoApi implements ServicoGarantiaRelato {
  ServicoGarantiaRelatoApi(this._api, {this.upload});

  final ClienteApi _api;
  final ServicoUpload? upload;

  static String _rota(String pedidoId) =>
      '/v1/pedidos/$pedidoId/garantia/relato';

  @override
  Future<ContestacaoGarantia> contestar(String pedidoId, String texto) async =>
      ContestacaoGarantia.deJson(
        await _api
            .post('${_rota(pedidoId)}/contestacao', corpo: {'texto': texto}),
      );

  @override
  Future<List<ItemContestacao>> contestacoes(String pedidoId) async {
    try {
      return ItemContestacao.lista(
          await _api.get('${_rota(pedidoId)}/contestacao'));
    } on ErroTrato catch (e) {
      if (const {403, 404, 503}.contains(e.codigoHttp)) return const [];
      rethrow;
    }
  }

  @override
  Future<void> responderContestacao(String pedidoId, String texto) async {
    await _api.post('${_rota(pedidoId)}/contestacao/manifestacao',
        corpo: {'texto': texto});
  }

  @override
  Future<ManifestacaoGarantia?> verManifestacao(String pedidoId) async {
    try {
      return ManifestacaoGarantia.deJson(
          await _api.get('${_rota(pedidoId)}/manifestacao'));
    } on ErroTrato catch (e) {
      if (const {403, 404, 503}.contains(e.codigoHttp)) return null;
      rethrow;
    }
  }

  @override
  Future<ManifestacaoGarantia> manifestar(
          String pedidoId, String texto) async =>
      ManifestacaoGarantia.deJson(
        await _api
            .post('${_rota(pedidoId)}/manifestacao', corpo: {'texto': texto}),
      );

  @override
  Future<SituacaoRelatoGarantia?> ver(String pedidoId) async {
    try {
      return SituacaoRelatoGarantia.deJson(await _api.get(_rota(pedidoId)));
    } on ErroTrato catch (e) {
      if (const {403, 404, 503}.contains(e.codigoHttp)) return null;
      rethrow;
    }
  }

  @override
  Future<SituacaoRelatoGarantia> relatar(
    String pedidoId, {
    required String descricao,
    required String resultadoEsperado,
    List<String> fotos = const [],
    bool vicioOculto = false,
  }) async {
    final enviadas = await enviarFotosLocais(
      upload,
      fotos,
      FinalidadeArquivo.retrabalho,
      pedidoId: pedidoId,
    );
    return SituacaoRelatoGarantia.deJson(
      await _api.post(_rota(pedidoId), corpo: {
        'descricao': descricao,
        'resultado_esperado': resultadoEsperado,
        if (enviadas.isNotEmpty)
          'midia_ids': [for (final f in enviadas) f['arquivo_id']],
        if (vicioOculto) 'vicio_oculto': true,
      }),
    );
  }
}

/// No pedido concluído: o relato já feito ou o botão para fazer um.
class SecaoGarantiaRelato extends StatefulWidget {
  const SecaoGarantiaRelato({
    super.key,
    required this.servico,
    required this.pedidoId,
    this.capturarFoto,
  });

  final ServicoGarantiaRelato servico;
  final String pedidoId;
  final Future<String?> Function()? capturarFoto;

  @override
  State<SecaoGarantiaRelato> createState() => _SecaoGarantiaRelatoState();
}

class _SecaoGarantiaRelatoState extends State<SecaoGarantiaRelato> {
  SituacaoRelatoGarantia? _situacao;
  var _carregando = true;
  String? _erro;

  @override
  void initState() {
    super.initState();
    _carregar();
  }

  Future<void> _carregar() async {
    setState(() {
      _carregando = true;
      _erro = null;
    });
    try {
      final s = await widget.servico.ver(widget.pedidoId);
      if (mounted) setState(() => _situacao = s);
    } on Object catch (e) {
      if (mounted) {
        setState(() => _erro = e is ErroTrato
            ? e.mensagem
            : 'Não deu para consultar a garantia. Tente de novo.');
      }
    } finally {
      if (mounted) setState(() => _carregando = false);
    }
  }

  Future<void> _abrir({required bool vicioOculto}) async {
    final nova = await Navigator.of(context).push<SituacaoRelatoGarantia>(
      MaterialPageRoute(
        builder: (_) => RelatoGarantiaTela(
          servico: widget.servico,
          pedidoId: widget.pedidoId,
          capturarFoto: widget.capturarFoto,
          vicioOculto: vicioOculto,
        ),
      ),
    );
    if (!mounted) return;
    if (nova != null) setState(() => _situacao = nova);
    await _carregar();
  }

  @override
  Widget build(BuildContext context) {
    final s = _situacao;
    final secundario = TipografiaTrato.corpoPequeno
        .copyWith(color: context.cores.textoSecundario);
    final filhos = <Widget>[
      if (s == null && _carregando)
        const Center(child: CircularProgressIndicator()),
      if (s == null && _erro != null) ...[
        Text(_erro!, style: secundario),
        BotaoLink(texto: 'Tentar de novo', aoTocar: _carregar),
      ],
      if (s?.protocolo != null)
        CartaoTrato(
          key: const ValueKey('relato-garantia'),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text('Problema relatado na garantia',
                  style: TipografiaTrato.tituloCartao),
              const SizedBox(height: EspacosTrato.x2),
              Text('Protocolo: ${s!.protocolo}',
                  style: TipografiaTrato.corpoForte),
              Text(
                s.status == 'encerrado'
                    ? 'Atendimento encerrado.'
                    : s.responderAte == null
                        ? 'Um analista vai avaliar.'
                        : 'Um analista vai avaliar. Prazo de resposta: '
                            '${diaMesDoAparelho(s.responderAte!.toLocal())}.',
                style: secundario,
              ),
            ],
          ),
        ),
      if (s?.decisao != null)
        Text(textoDaDecisao(s!.decisao!), style: TipografiaTrato.corpo),
      if (s != null && cabeContestar(s.decisao, s.contestarAte, s.contestacoes))
        ContestarDecisaoGarantia(
          servico: widget.servico,
          pedidoId: widget.pedidoId,
          aoEnviar: _carregar,
        ),
      if (s != null && s.contestacoes.isNotEmpty)
        ListaContestacoes(
          servico: widget.servico,
          pedidoId: widget.pedidoId,
          itens: s.contestacoes,
          aoEnviar: _carregar,
        ),
      if (s != null && s.podeAbrir)
        BotaoSecundario(
          key: const ValueKey('relatar-na-garantia'),
          texto: 'Relatar problema',
          aoTocar: () => _abrir(vicioOculto: false),
        ),
      if (s != null && s.soVicioOculto(DateTime.now()))
        BotaoLink(
          key: const ValueKey('relatar-vicio-oculto'),
          texto: 'O defeito só apareceu agora',
          aoTocar: () => _abrir(vicioOculto: true),
        ),
    ];
    if (filhos.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: EspacosTrato.x4),
      child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch, children: filhos),
    );
  }
}

const _resultados = <String, String>{
  'retrabalho': 'Correção ou retrabalho',
  'reembolso_parcial': 'Reembolso parcial',
  'reembolso_total': 'Reembolso total',
};

class RelatoGarantiaTela extends StatefulWidget {
  const RelatoGarantiaTela({
    super.key,
    required this.servico,
    required this.pedidoId,
    this.capturarFoto,
    this.vicioOculto = false,
  });

  final ServicoGarantiaRelato servico;
  final String pedidoId;
  final Future<String?> Function()? capturarFoto;
  final bool vicioOculto;

  @override
  State<RelatoGarantiaTela> createState() => _RelatoGarantiaTelaState();
}

class _RelatoGarantiaTelaState extends State<RelatoGarantiaTela> {
  final _descricao = TextEditingController();
  final _fotos = <String>[];
  String? _resultado;
  String? _erroDescricao;
  String? _erroResultado;
  String? _erro;
  var _enviando = false;

  @override
  void dispose() {
    _descricao.dispose();
    super.dispose();
  }

  Future<void> _foto() async {
    final ref = await widget.capturarFoto!();
    if (ref != null && mounted && _fotos.length < 10) {
      setState(() => _fotos.add(ref));
    }
  }

  Future<void> _enviar() async {
    if (_enviando) return;
    final texto = _descricao.text.trim();
    setState(() {
      _erro = null;
      _erroDescricao = texto.length < 10 || texto.length > 2000
          ? 'Descreva o problema em 10 a 2000 letras.'
          : null;
      _erroResultado = _resultado == null ? 'Escolha o que você espera.' : null;
    });
    if (_erroDescricao != null || _erroResultado != null) return;
    setState(() => _enviando = true);
    try {
      final nova = await widget.servico.relatar(
        widget.pedidoId,
        descricao: texto,
        resultadoEsperado: _resultado!,
        fotos: [..._fotos],
        vicioOculto: widget.vicioOculto,
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(nova.protocolo == null
            ? 'Relato enviado.'
            : 'Relato registrado. Protocolo ${nova.protocolo}.'),
      ));
      Navigator.of(context).pop(nova);
    } on Object catch (e) {
      if (!mounted) return;
      setState(() {
        _enviando = false;
        _erro = e is ErroTrato
            ? e.mensagem
            : 'Não foi possível enviar. Tente de novo.';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.cores;
    final secundario =
        TipografiaTrato.corpoPequeno.copyWith(color: c.textoSecundario);
    return MolduraTelaComum(
      titulo: 'Relatar problema',
      child: ListView(
        padding: const EdgeInsets.only(bottom: EspacosTrato.x6),
        children: [
          if (widget.vicioOculto) ...[
            Text(
              'O prazo da garantia terminou. Conte quando o defeito apareceu: o analista vai '
              'conferir a data.',
              style: TipografiaTrato.corpo,
            ),
            const SizedBox(height: EspacosTrato.x4),
          ],
          CampoLongo(
            rotulo: 'Descreva o problema',
            controlador: _descricao,
            linhas: 4,
            aoMudar: (_) => setState(() => _erroDescricao = null),
          ),
          Text(avisoTextoDoRelato, style: secundario),
          if (_erroDescricao != null)
            Text(_erroDescricao!,
                style: secundario.copyWith(color: c.vermelhoTexto)),
          const SizedBox(height: EspacosTrato.x4),
          DropdownButtonFormField<String>(
            key: const ValueKey('garantia-resultado'),
            initialValue: _resultado,
            isExpanded: true,
            hint: const Text('O que você espera?'),
            decoration: InputDecoration(errorText: _erroResultado),
            style: TipografiaTrato.corpo.copyWith(color: c.texto),
            items: [
              for (final r in _resultados.entries)
                DropdownMenuItem(value: r.key, child: Text(r.value)),
            ],
            onChanged: (v) => setState(() {
              _resultado = v;
              _erroResultado = null;
            }),
          ),
          const SizedBox(height: EspacosTrato.x2),
          Text('É o seu pedido; quem decide é o analista, com as provas.',
              style: secundario),
          if (widget.capturarFoto != null) ...[
            const SizedBox(height: EspacosTrato.x4),
            if (_fotos.isNotEmpty)
              Text('Fotos anexadas: ${_fotos.length}', style: secundario),
            if (_fotos.length < 10)
              BotaoLink(texto: 'Adicionar foto', aoTocar: _foto),
          ],
          const SizedBox(height: EspacosTrato.x4),
          if (_erro != null) ...[
            Semantics(
              liveRegion: true,
              child: Text(_erro!,
                  style: secundario.copyWith(color: c.vermelhoTexto)),
            ),
            const SizedBox(height: EspacosTrato.x2),
          ],
          BotaoPrimario(
            key: const ValueKey('enviar-relato-garantia'),
            texto: 'Enviar relato',
            carregando: _enviando,
            aoTocar: _enviar,
          ),
        ],
      ),
    );
  }
}

/// No pedido do profissional: o que o cliente relatou, a resposta dele e a decisão.
class SecaoManifestacaoGarantia extends StatefulWidget {
  const SecaoManifestacaoGarantia({
    super.key,
    required this.servico,
    required this.pedidoId,
    this.aoSuporte,
  });

  final ServicoGarantiaRelato servico;
  final String pedidoId;
  final VoidCallback? aoSuporte;

  @override
  State<SecaoManifestacaoGarantia> createState() =>
      _SecaoManifestacaoGarantiaState();
}

class _SecaoManifestacaoGarantiaState extends State<SecaoManifestacaoGarantia> {
  final _texto = TextEditingController();
  ManifestacaoGarantia? _caso;
  var _contestacoes = const <ItemContestacao>[];
  var _carregando = true;
  var _enviando = false;
  var _enviada = false;
  String? _erroCarga;
  String? _erroEnvio;

  @override
  void initState() {
    super.initState();
    _carregar();
  }

  @override
  void dispose() {
    _texto.dispose();
    super.dispose();
  }

  Future<void> _carregar() async {
    setState(() {
      _carregando = true;
      _erroCarga = null;
    });
    try {
      final caso = await widget.servico.verManifestacao(widget.pedidoId);
      final lista = caso == null
          ? const <ItemContestacao>[]
          : await widget.servico.contestacoes(widget.pedidoId);
      if (mounted) {
        setState(() {
          _caso = caso;
          _contestacoes = lista;
        });
      }
    } on Object catch (e) {
      if (mounted) {
        setState(() => _erroCarga = e is ErroTrato
            ? e.mensagem
            : 'Não deu para consultar a garantia. Tente de novo.');
      }
    } finally {
      if (mounted) setState(() => _carregando = false);
    }
  }

  Future<void> _enviar() async {
    if (_enviando) return;
    final texto = _texto.text.trim();
    if (texto.length < 10 || texto.length > 2000) {
      setState(() => _erroEnvio = 'Escreva a sua versão em 10 a 2000 letras.');
      return;
    }
    setState(() {
      _enviando = true;
      _enviada = false;
      _erroEnvio = null;
    });
    try {
      final caso = await widget.servico.manifestar(widget.pedidoId, texto);
      if (!mounted) return;
      _texto.clear();
      setState(() {
        _caso = caso;
        _enviada = true;
      });
    } on Object catch (e) {
      if (!mounted) return;
      setState(() => _erroEnvio = e is ErroTrato
          ? e.mensagem
          : 'Não foi possível enviar. Tente de novo.');
    } finally {
      if (mounted) setState(() => _enviando = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.cores;
    final secundario =
        TipografiaTrato.corpoPequeno.copyWith(color: c.textoSecundario);
    final erro = secundario.copyWith(color: c.vermelhoTexto);
    final caso = _caso;
    if (caso == null) {
      if (_carregando) return const Center(child: CircularProgressIndicator());
      if (_erroCarga == null) return const SizedBox.shrink();
      return Column(children: [
        Text(_erroCarga!, style: secundario),
        BotaoLink(texto: 'Tentar de novo', aoTocar: _carregar),
      ]);
    }
    final ate = caso.contestarAte?.toLocal();
    return Padding(
      padding: const EdgeInsets.only(top: EspacosTrato.x4),
      child: CartaoTrato(
        key: const ValueKey('manifestacao-garantia'),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('Problema relatado na garantia',
                style: TipografiaTrato.tituloCartao),
            Text('Protocolo: ${caso.protocolo}', style: secundario),
            const SizedBox(height: EspacosTrato.x2),
            Text(caso.relato, style: TipografiaTrato.corpo),
            if (caso.decisao != null) ...[
              const SizedBox(height: EspacosTrato.x3),
              Text('Decisão da equipe', style: TipografiaTrato.corpoForte),
              Text(textoDaDecisao(caso.decisao!), style: TipografiaTrato.corpo),
            ],
            if (!caso.podeManifestar) ...[
              const SizedBox(height: EspacosTrato.x2),
              if (!_contestacoes.any((c) => c.minha))
                Text(
                  ate == null
                      ? 'Este caso foi encerrado.'
                      : DateTime.now().isAfter(ate)
                          ? 'O prazo para contestar terminou em ${diaMesDoAparelho(ate)}.'
                          : 'Você pode contestar até ${diaMesDoAparelho(ate)}.',
                  style: secundario,
                ),
              if (cabeContestar(caso.decisao, ate, _contestacoes))
                ContestarDecisaoGarantia(
                  servico: widget.servico,
                  pedidoId: widget.pedidoId,
                  aoEnviar: _carregar,
                ),
              if (_contestacoes.isNotEmpty)
                ListaContestacoes(
                  servico: widget.servico,
                  pedidoId: widget.pedidoId,
                  itens: _contestacoes,
                  aoEnviar: _carregar,
                ),
              if (widget.aoSuporte != null)
                BotaoLink(
                    texto: 'Falar com o suporte', aoTocar: widget.aoSuporte!),
            ] else ...[
              const SizedBox(height: EspacosTrato.x3),
              CampoLongo(
                rotulo: 'Sua versão',
                controlador: _texto,
                linhas: 4,
                aoMudar: (_) => setState(() => _erroEnvio = null),
              ),
              Text('Só a equipe do Trato lê.', style: secundario),
              if (_erroEnvio != null)
                Semantics(
                    liveRegion: true, child: Text(_erroEnvio!, style: erro)),
              if (_enviada)
                Text('Sua resposta foi enviada.', style: secundario),
              const SizedBox(height: EspacosTrato.x2),
              BotaoPrimario(
                key: const ValueKey('enviar-manifestacao'),
                texto: 'Enviar resposta',
                carregando: _enviando,
                aoTocar: _enviar,
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// "Contestar decisão" para os dois lados; depois de enviar, o protocolo e o prazo de resposta.
class ContestarDecisaoGarantia extends StatefulWidget {
  const ContestarDecisaoGarantia({
    super.key,
    required this.servico,
    required this.pedidoId,
    this.aoEnviar,
  });

  final VoidCallback? aoEnviar;

  final ServicoGarantiaRelato servico;
  final String pedidoId;

  @override
  State<ContestarDecisaoGarantia> createState() =>
      _ContestarDecisaoGarantiaState();
}

class _ContestarDecisaoGarantiaState extends State<ContestarDecisaoGarantia> {
  ContestacaoGarantia? _enviada;

  Future<void> _abrir() async {
    final nova = await Navigator.of(context).push<ContestacaoGarantia>(
      MaterialPageRoute(
        builder: (_) => _TextoGarantiaTela<ContestacaoGarantia>(
          titulo: 'Contestar decisão',
          rotulo: 'O que a análise não considerou?',
          botao: 'Enviar contestação',
          nota: avisoTextoDaContestacao,
          enviar: (texto) => widget.servico.contestar(widget.pedidoId, texto),
        ),
      ),
    );
    if (nova != null && mounted) {
      setState(() => _enviada = nova);
      widget.aoEnviar?.call();
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = _enviada;
    if (c == null) {
      return Padding(
        padding: const EdgeInsets.only(top: EspacosTrato.x2),
        child: BotaoSecundario(
          key: const ValueKey('contestar-decisao'),
          texto: 'Contestar decisão',
          aoTocar: _abrir,
        ),
      );
    }
    final ate = c.responderAte?.toLocal();
    return Padding(
      padding: const EdgeInsets.only(top: EspacosTrato.x2),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('Contestação enviada. Protocolo: ${c.protocolo}',
              style: TipografiaTrato.corpoForte),
          Text(
            ate == null
                ? 'Outro analista vai avaliar.'
                : 'Outro analista vai avaliar. Prazo de resposta: ${diaMesDoAparelho(ate)}.',
            style: TipografiaTrato.corpoPequeno
                .copyWith(color: context.cores.textoSecundario),
          ),
        ],
      ),
    );
  }
}

/// Um texto de 10 a 2000 letras; volta com o que [enviar] devolveu.
class _TextoGarantiaTela<T> extends StatefulWidget {
  const _TextoGarantiaTela({
    required this.titulo,
    required this.rotulo,
    required this.botao,
    required this.enviar,
    this.nota,
  });

  final String titulo;
  final String rotulo;
  final String botao;
  final String? nota;
  final Future<T> Function(String texto) enviar;

  @override
  State<_TextoGarantiaTela<T>> createState() => _TextoGarantiaTelaState<T>();
}

class _TextoGarantiaTelaState<T> extends State<_TextoGarantiaTela<T>> {
  final _texto = TextEditingController();
  var _enviando = false;
  String? _erro;

  @override
  void dispose() {
    _texto.dispose();
    super.dispose();
  }

  Future<void> _enviar() async {
    if (_enviando) return;
    final texto = _texto.text.trim();
    if (texto.length < 10 || texto.length > 2000) {
      setState(() => _erro = 'Escreva de 10 a 2000 letras.');
      return;
    }
    setState(() {
      _enviando = true;
      _erro = null;
    });
    try {
      final nova = await widget.enviar(texto);
      if (mounted) Navigator.of(context).pop(nova);
    } on Object catch (e) {
      if (!mounted) return;
      setState(() {
        _enviando = false;
        _erro = e is ErroTrato
            ? e.mensagem
            : 'Não foi possível enviar. Tente de novo.';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.cores;
    return MolduraTelaComum(
      titulo: widget.titulo,
      child: ListView(
        padding: const EdgeInsets.only(bottom: EspacosTrato.x6),
        children: [
          CampoLongo(
            rotulo: widget.rotulo,
            controlador: _texto,
            linhas: 5,
            aoMudar: (_) => setState(() => _erro = null),
          ),
          if (_erro != null)
            Semantics(
              liveRegion: true,
              child: Text(_erro!,
                  style: TipografiaTrato.corpoPequeno
                      .copyWith(color: c.vermelhoTexto)),
            ),
          if (widget.nota != null)
            Text(widget.nota!,
                style: TipografiaTrato.corpoPequeno
                    .copyWith(color: c.textoSecundario)),
          const SizedBox(height: EspacosTrato.x4),
          BotaoPrimario(
            key: const ValueKey('enviar-contestacao'),
            texto: widget.botao,
            carregando: _enviando,
            aoTocar: _enviar,
          ),
        ],
      ),
    );
  }
}

/// Contestações das duas partes, com o resultado; quem pode, responde (só a equipe lê).
class ListaContestacoes extends StatefulWidget {
  const ListaContestacoes({
    super.key,
    required this.servico,
    required this.pedidoId,
    required this.itens,
    this.aoEnviar,
  });

  final ServicoGarantiaRelato servico;
  final String pedidoId;
  final List<ItemContestacao> itens;
  final VoidCallback? aoEnviar;

  @override
  State<ListaContestacoes> createState() => _ListaContestacoesState();
}

class _ListaContestacoesState extends State<ListaContestacoes> {
  final _respondidas = <String>{};

  Future<void> _responder(ItemContestacao item) async {
    final ok = await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (_) => _TextoGarantiaTela<bool>(
          titulo: 'Responder à contestação',
          rotulo: 'Sua versão',
          botao: 'Enviar resposta',
          nota: 'Só a equipe do Trato lê.',
          enviar: (texto) async {
            await widget.servico.responderContestacao(widget.pedidoId, texto);
            return true;
          },
        ),
      ),
    );
    if (ok == true && mounted) {
      setState(() => _respondidas.add(item.protocolo));
      widget.aoEnviar?.call();
    }
  }

  @override
  Widget build(BuildContext context) {
    final secundario = TipografiaTrato.corpoPequeno
        .copyWith(color: context.cores.textoSecundario);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final c in widget.itens) ...[
          const SizedBox(height: EspacosTrato.x3),
          Text(
            c.minha
                ? 'Sua contestação'
                : c.deProfissional
                    ? 'Contestação do profissional'
                    : 'Contestação do cliente',
            style: TipografiaTrato.corpoForte,
          ),
          Text('Protocolo: ${c.protocolo}', style: secundario),
          if (c.texto.trim().isNotEmpty)
            Text(c.texto, style: TipografiaTrato.corpo),
          Text(
            switch (c.resultado) {
              'mantida' => 'Resultado: decisão mantida.',
              'revista' => 'Resultado: decisão revista.',
              _ when c.status == 'encerrado' => 'Encerrada.',
              _ when c.responderAte != null =>
                'Em análise. Prazo de resposta: ${diaMesDoAparelho(c.responderAte!.toLocal())}.',
              _ => 'Em análise.',
            },
            style: secundario,
          ),
          if (_respondidas.contains(c.protocolo))
            Text('Sua resposta foi enviada.', style: secundario)
          else if (c.podeManifestar)
            BotaoLink(
              key: ValueKey('responder-contestacao-${c.protocolo}'),
              texto: 'Responder à contestação',
              aoTocar: () => _responder(c),
            ),
        ],
      ],
    );
  }
}
