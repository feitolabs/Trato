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
    );
  }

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

abstract interface class ServicoGarantiaRelato {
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
