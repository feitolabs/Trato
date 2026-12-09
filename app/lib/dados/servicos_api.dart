import '../telas/comuns/contagem_avaliacoes.dart';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' as crypto;
import 'package:flutter/foundation.dart' show Uint8List, kIsWeb;
import 'package:path_provider/path_provider.dart';

import '../componentes/imagem_trato.dart';
import '../dispositivo/servico_camera.dart';
import '../telas/comuns/textos_dos_termos.dart';
import '../telas/aditivo/aditivo.dart';
import '../telas/comuns/foco_rolagem.dart';
import 'repositorios.dart' show Cobranca, StatusPagamento;
import '../telas/disputa_acordo/acordo.dart';
import '../telas/comuns/resultado_esperado.dart';
import '../telas/disputa_profissional/disputa.dart';
import '../telas/legal/aceite_dos_termos.dart';
import '../telas/legal/historico_versoes.dart';
import '../telas/legal/registro_do_aceite.dart';
import '../telas/lgpd/modelos.dart';
import '../telas/contestacao_decisao/modelos.dart' show ErroDeArquivo;
import '../telas/medidas/modelos.dart' show ProvaEscolhida, textoProvaRecusada, tipoDaProva;
import '../telas/nota_material/contestacao_material.dart';
import '../telas/nota_material/nota_material.dart';
import '../telas/perfil_publico/perfil_publico.dart';
import '../telas/perfil_publico/revisao_avaliacao.dart';
import '../telas/profissional_inicio/primeiros_passos.dart';
import '../telas/profissional_cadastro/cadastro.dart';
import '../telas/verificacao/verificacao.dart';
import 'catalogo_grupos.dart';
import 'cliente_api.dart';
import 'config_publica.dart';
import 'envio_fotos.dart';
import 'erros.dart';
import 'servico_upload.dart';
import 'paralelo.dart';

// Serviços das telas de aditivo, nota de materiais, disputa e verificação, falando com a API.
// Só pedem e mostram: o total da nota, o estado do aditivo e a cobrança são do backend.

Map<String, dynamic> _mapa(Object? json) => json! as Map<String, dynamic>;
List<Map<String, dynamic>> _lista(Object? json) =>
    [for (final item in json! as List) item as Map<String, dynamic>];

/// Motivo da disputa como o cliente escolheu (o servidor guarda um código).
String _motivoDisputa(String? codigo) => switch (codigo) {
      // Os mesmos textos que o cliente vê ao abrir (TextosPadraoTelas.motivos).
      'mal_feito' => 'O problema voltou ou não foi resolvido',
      'diferente_do_combinado' => 'Qualidade abaixo do combinado',
      'cobranca_extra' => 'Cobrança extra não combinada',
      'dano' => 'Dano no local',
      'abandono' => 'O profissional abandonou o serviço',
      'nao_compareceu' => 'O profissional não compareceu',
      null || '' => 'Disputa',
      _ => codigo.replaceAll('_', ' '),
    };

/// "Eletricista · 14/11/2026": a categoria e o dia da avaliação (o que o servidor mandar).
String servicoDaAvaliacao(Map<dynamic, dynamic> a) {
  final categoria = (a['categoria'] as String?)?.trim() ?? '';
  final quando = DateTime.tryParse('${a['criada_em']}')?.toLocal();
  final dia = quando == null
      ? ''
      : '${quando.day.toString().padLeft(2, '0')}/${quando.month.toString().padLeft(2, '0')}/${quando.year}';
  final partes = [if (categoria.isNotEmpty) categoria, if (dia.isNotEmpty) dia];
  return partes.isEmpty ? 'Serviço concluído' : partes.join(' · ');
}

/// `[Foto:<id>]` vira a URL assinada da foto de trabalho; qualquer outra coisa (caminho antigo,
/// sem rede) fica como veio.
Future<String> _urlDaFotoDoPortfolio(ClienteApi api, String usuarioId, String ref) async {
  final achou = RegExp(r'^\[Foto:([^\]]+)\]$').firstMatch(ref);
  if (achou == null || usuarioId.isEmpty) return ref;
  try {
    final r = _mapa(await api.get('/v1/usuarios/$usuarioId/portfolio/${achou.group(1)}/foto'));
    return (r['url'] as String?) ?? ref;
  } on ErroTrato {
    return ref;
  }
}

/// Aditivo do contrato. As telas ainda passam o **id do pedido** no lugar do id do aditivo
/// (na demonstração não havia id próprio): aqui o id recebido é o do contrato e o aditivo
/// aberto (`proposto`) dele é o que se mostra e responde.
class ServicoAditivoApi implements ServicoAditivo {
  ServicoAditivoApi(this._api, {this.tituloPedido = 'Pedido', this.nomeProfissional = ''});

  final ClienteApi _api;
  final String tituloPedido;
  final String nomeProfissional;

  /// `POST /v1/contratos/{id}/aditivos` `{descricao, valor_centavos}`. Nada é cobrado aqui.
  @override
  Future<void> criar(NovoAditivo aditivo) async {
    await _api.post(
      '/v1/contratos/${aditivo.pedidoId}/aditivos',
      corpo: {'descricao': aditivo.motivo, 'valor_centavos': aditivo.valorCentavos},
    );
  }

  Future<Map<String, dynamic>?> _aberto(String contratoId) async {
    final todos = _lista(await _api.get('/v1/contratos/$contratoId/aditivos'));
    for (final a in todos) {
      if (a['estado'] == 'proposto') return a;
    }
    return null;
  }

  /// `GET /v1/contratos/{id}/aditivos`: o aditivo proposto, ou o último decidido (`aprovado`,
  /// `pago` ou `recusado`). `null` se não houver nenhum.
  @override
  Future<DetalheAditivo?> carregar(String aditivoId) async {
    final todos = _lista(await _api.get('/v1/contratos/$aditivoId/aditivos'));
    if (todos.isEmpty) return null;
    Map<String, dynamic>? escolhido;
    for (final a in todos) {
      if (a['estado'] == 'proposto') {
        escolhido = a;
        break;
      }
    }
    escolhido ??= todos.reversed.firstWhere(
      (a) => const {'aprovado', 'pago', 'recusado'}.contains(a['estado']),
      orElse: () => todos.last,
    );
    final a = escolhido;
    final estado = switch (a['estado']) {
      'aprovado' || 'pago' => EstadoAditivo.aprovado,
      'recusado' => EstadoAditivo.recusado,
      _ => EstadoAditivo.aguardando,
    };
    String? estadoDoPedido;
    if (const {'proposto', 'aprovado'}.contains(a['estado'])) {
      try {
        final p = await _api.get('/v1/pedidos/$aditivoId');
        if (p is Map && p['estado'] is String) estadoDoPedido = p['estado'] as String;
      } on Object {
        estadoDoPedido = null; // sem o estado, o servidor recusa se não valer mais
      }
    }
    // Quem pediu e qual pedido: sem rede para isso, o texto cai no genérico.
    var nome = nomeProfissional;
    if (nome.isEmpty) {
      try {
        final o = await _api.get('/v1/pedidos/$aditivoId/interlocutor');
        final n = (o is Map ? o['nome'] as String? : null)?.trim();
        if (n != null && n.isNotEmpty) nome = n;
      } on Object {
        nome = '';
      }
    }
    final curto = aditivoId.length >= 4 ? aditivoId.substring(0, 4).toUpperCase() : aditivoId;
    return DetalheAditivo(
      id: a['id'] as String,
      pedidoTitulo: tituloPedido == 'Pedido' ? 'Pedido #$curto' : tituloPedido,
      profissional: nome,
      motivo: a['descricao'] as String,
      valorCentavos: a['valor_centavos'] as int,
      estado: estado,
      pago: a['estado'] == 'pago',
      semValor: aditivoSemValor(a['estado'] as String?, estadoDoPedido),
    );
  }

  /// `POST .../aditivos/{aditivo_id}/aprovar` (a cobrança nasce `aguardando_confirmacao`) ou
  /// `.../recusar`. Só o cliente decide; o profissional recebe 403.
  @override
  Future<Cobranca?> responder(String aditivoId, {required bool aprovar}) async {
    final a = await _aberto(aditivoId);
    if (a == null) {
      throw const ErroTrato(TipoErro.naoEncontrado, 'Este aditivo já foi respondido.');
    }
    final acao = aprovar ? 'aprovar' : 'recusar';
    final r = await _api.post(
      '/v1/contratos/$aditivoId/aditivos/${a['id']}/$acao',
      // Cartão: é o meio que o Stripe da conta já aceita (o Pix ainda não está liberado).
      corpo: aprovar ? {'meio': 'cartao'} : null,
    );
    final c = (aprovar && r is Map) ? r['cobranca'] : null;
    if (c is! Map) return null;
    return Cobranca(
      id: c['cobranca_id'] as String,
      pixCopiaECola: c['tipo_instrucao'] == 'pix_copia_e_cola' ? c['instrucao'] as String? : null,
      segredoCartao:
          c['tipo_instrucao'] == 'cartao_segredo_do_cliente' ? c['instrucao'] as String? : null,
      clienteCartaoId: c['cliente_externo_id'] as String?,
      chaveEfemera: c['chave_efemera'] as String?,
      pixExpiraEm: DateTime.tryParse('${c['pix_expira_em'] ?? ''}')?.toLocal(),
      pixValidadeMinutos: (c['pix_validade_minutos'] as num?)?.toInt(),
      estornoStatus: (c['estorno_status'] as String?)?.trim().isEmpty == true
          ? null
          : c['estorno_status'] as String?,
      estornoPrazoEstimado: (c['estorno_prazo_estimado'] as String?)?.trim().isEmpty == true
          ? null
          : c['estorno_prazo_estimado'] as String?,
    );
  }

  /// O aditivo aprovado do contrato virou `pago` (webhook)? Se não, segue aguardando.
  @override
  Future<StatusPagamento> statusDoPagamento(String contratoId) async {
    final todos = _lista(await _api.get('/v1/contratos/$contratoId/aditivos'));
    for (final a in todos) {
      if (a['estado'] == 'pago') return StatusPagamento.pago;
    }
    return StatusPagamento.aguardando;
  }
}

/// Nota de materiais. O total sai do backend (quantidade × unitário); o app não soma.
class ServicoNotaMaterialApi implements ServicoNotaMaterial, ServicoContestacaoMaterial {
  ServicoNotaMaterialApi(
    this._api, {
    this.tituloPedido = 'Pedido',
    this.nomeProfissional = '',
    this.upload,
  });

  final ClienteApi _api;
  final String tituloPedido;
  final String nomeProfissional;
  final ServicoUpload? upload;

  @override
  bool get podeAnexar => upload != null;

  @override
  Future<List<ContestacaoMaterial>?> listarContestacoes(String pedidoId) async {
    try {
      final j = await _api.get('/v1/pedidos/$pedidoId/materiais/contestacoes');
      final itens = j is Map ? j['itens'] : null;
      return [
        if (itens is List)
          for (final item in itens)
            if (item is Map) ContestacaoMaterial.deJson(item),
      ];
    } on ErroTrato catch (e) {
      if (const {403, 404, 503}.contains(e.codigoHttp)) return null;
      rethrow;
    }
  }

  @override
  Future<ContestacaoMaterial> contestarMaterial(
    String pedidoId,
    String notaId, {
    required String motivo,
    required String descricao,
    required int valorCentavos,
    String? itemId,
    List<ProvaEscolhida> arquivos = const [],
  }) async {
    // A foto que já subiu guarda o id: "tentar de novo" não envia outra vez.
    for (final (i, a) in arquivos.indexed) {
      if (a.anexoId != null) continue;
      final tipo = tipoDaProva(a.bytes);
      final envio = upload;
      if (tipo == null || envio == null) throw ErroDeArquivo(i, textoProvaRecusada);
      try {
        final enviado = await envio.enviar(
          ArquivoCapturado(
            bytes: a.bytes,
            sha256: crypto.sha256.convert(a.bytes).toString(),
            capturadaEm: DateTime.now().toUtc(),
            mime: tipo,
          ),
          // O destino de provas que o cliente pode usar neste pedido.
          FinalidadeArquivo.evidenciaDisputa,
          pedidoId: pedidoId,
        );
        a.anexoId = enviado.arquivoId;
      } on ErroTrato catch (e) {
        throw ErroDeArquivo(i, e.mensagem);
      }
    }
    try {
      final j = await _api.post(
        '/v1/pedidos/$pedidoId/materiais/$notaId/contestar',
        corpo: {
          'motivo': motivo,
          'descricao': descricao.trim(),
          'valor_contestado_centavos': valorCentavos,
          if (itemId != null) 'item_id': itemId,
          if (arquivos.isNotEmpty) 'anexos': [for (final a in arquivos) a.anexoId],
        },
      );
      return ContestacaoMaterial.deJson(j is Map ? j : const {});
    } on ErroTrato catch (e) {
      if (e.codigo == 'anexo_invalido') {
        for (final a in arquivos) {
          a.anexoId = null;
        }
      }
      rethrow;
    }
  }

  /// `GET /v1/contratos/{id}/notas-material`: a nota mais recente, ou `null`.
  @override
  Future<NotaMaterial?> carregar(String pedidoId) async {
    final todas = await carregarTodas(pedidoId);
    return todas.isEmpty ? null : todas.last;
  }

  /// `GET /v1/contratos/{id}/notas-material`: todas, da mais antiga para a mais nova.
  @override
  Future<List<NotaMaterial>> carregarTodas(String pedidoId) async {
    final notas = _lista(await _api.get('/v1/contratos/$pedidoId/notas-material'));
    if (notas.isEmpty) return const [];
    notas.sort((a, b) => (a['enviada_em'] as String).compareTo(b['enviada_em'] as String));
    // Quem enviou e qual pedido: sem rede para isso, o texto cai no genérico.
    var nome = nomeProfissional;
    if (nome.isEmpty) {
      try {
        final o = await _api.get('/v1/pedidos/$pedidoId/interlocutor');
        final n = (o is Map ? o['nome'] as String? : null)?.trim();
        if (n != null && n.isNotEmpty) nome = n;
      } on Object {
        nome = '';
      }
    }
    final curto = pedidoId.length >= 4 ? pedidoId.substring(0, 4).toUpperCase() : pedidoId;
    return [
      for (final n in notas)
        NotaMaterial(
          id: n['id'] is String ? n['id'] as String : null,
          pedidoTitulo: tituloPedido == 'Pedido' ? 'Pedido #$curto' : tituloPedido,
          profissional: nome.isEmpty ? 'Profissional' : nome,
          enviadaEm: DateTime.parse(n['enviada_em'] as String).toLocal(),
          fotoNota: (n['foto_url'] as String?)?.isNotEmpty == true ? n['foto_url'] as String : null,
          itens: [
            for (final i in (n['itens'] as List).cast<Map<String, dynamic>>())
              ItemNota(
                id: i['id'] is String ? i['id'] as String : null,
                descricao: i['descricao'] as String,
                // O backend manda a quantidade como texto decimal ("2.00").
                quantidade: num.tryParse('${i['quantidade']}')?.toInt() ?? 1,
                valorUnitarioCentavos: (i['valor_unitario_centavos'] is num)
                    ? (i['valor_unitario_centavos'] as num).toInt()
                    : (i['total_centavos'] as int? ?? 0),
              ),
          ],
        ),
    ];
  }

  /// Foto que já subiu e ainda não virou nota (por pedido e foto): tentar de novo reaproveita o
  /// mesmo `midia_id`, e o servidor continua reconhecendo uma nota repetida.
  final _fotosEnviadas = <(String, String), String>{};

  /// `POST /v1/contratos/{id}/notas-material`. A tela informa descrição e valor de cada item;
  /// a quantidade vai como 1 e o valor como unitário.
  ///
  /// A foto vai sempre pelo envio conferido (`midia_id`): o caminho solto (`foto_storage_path`)
  /// não abre no painel, e a equipe ficaria sem a prova (6.9).
  @override
  Future<void> enviar(EnvioNota envio) async {
    final chave = (envio.pedidoId, envio.fotoNota);
    final midiaId = _fotosEnviadas[chave] ??= await _enviarFotoDaNota(envio);
    try {
      await _api.post(
        '/v1/contratos/${envio.pedidoId}/notas-material',
        corpo: {
          'midia_id': midiaId,
          'itens': [
            for (final i in envio.itens)
              {
                'descricao': i.descricao,
                'quantidade': i.quantidade,
                'valor_unitario_centavos': i.valorUnitarioCentavos,
              },
          ],
        },
      );
    } on ErroTrato catch (e) {
      // 422: o servidor pode ter recusado a foto; a próxima tentativa envia de novo.
      if (e.codigoHttp == 422) _fotosEnviadas.remove(chave);
      rethrow;
    }
    _fotosEnviadas.remove(chave);
  }

  Future<String> _enviarFotoDaNota(EnvioNota envio) async {
    final up = upload;
    if (up == null) {
      throw const ErroTrato(
        TipoErro.recusado,
        'Não dá para enviar a foto da nota agora. Atualize o app e tente de novo.',
      );
    }
    const semLeitura =
        ErroTrato(TipoErro.recusado, 'Não conseguimos ler a foto da nota. Tire outra.');
    final fotoPath = envio.fotoNota;
    Uint8List? bytes;
    try {
      bytes = obterBytesImagem(fotoPath);
      if ((bytes == null || bytes.isEmpty) && temArquivoImagem(fotoPath)) {
        final f = File(obterCaminhoImagem(fotoPath) ?? fotoPath);
        if (f.existsSync()) bytes = await f.readAsBytes();
      }
    } on Object {
      throw semLeitura;
    }
    if (bytes == null || bytes.isEmpty) throw semLeitura;
    const falha = 'A foto da nota não foi enviada, então a nota não foi registrada.';
    try {
      final res = await up.enviar(
        ArquivoCapturado(
          bytes: bytes,
          sha256: crypto.sha256.convert(bytes).toString(),
          capturadaEm: DateTime.now().toUtc(),
        ),
        FinalidadeArquivo.notaMaterial,
        pedidoId: envio.pedidoId,
      );
      return res.arquivoId;
    } on ErroTrato catch (e) {
      // Sem internet e sessão vencida têm tratamento próprio.
      if (e.tipo == TipoErro.semInternet || e.tipo == TipoErro.sessaoExpirada) rethrow;
      throw ErroTrato(
        e.tipo,
        '$falha ${e.mensagem} Tente de novo.',
        codigoHttp: e.codigoHttp,
        codigo: e.codigo,
      );
    } on Object {
      throw const ErroTrato(TipoErro.servidor, '$falha Tente de novo.');
    }
  }
}

/// Verificação do profissional (documento e selfie). As fotos sobem antes, por URL assinada
/// ([CapturaVerificacao]); aqui só se manda a referência (`upload_id`) de cada uma.
class ServicoVerificacaoApi implements ServicoVerificacao {
  ServicoVerificacaoApi(this._api);

  final ClienteApi _api;
  List<Map<String, dynamic>>? _cache;

  Future<List<Map<String, dynamic>>> _todas() async =>
      _cache = _lista(await _api.get('/v1/profissional/verificacao'));

  /// `GET /v1/profissional/verificacao`: a mais recente manda.
  @override
  Future<SituacaoVerificacao> carregarSituacao() async {
    final todas = await _todas();
    if (todas.isEmpty) return const SituacaoVerificacao(status: StatusVerificacao.naoEnviada);
    todas.sort((a, b) => (a['enviada_em'] as String).compareTo(b['enviada_em'] as String));
    final v = todas.last;
    final status = switch (v['status_app']) {
      'aprovado' => StatusVerificacao.aprovada,
      'pendente' => StatusVerificacao.pendente,
      _ => StatusVerificacao.emAnalise,
    };
    return SituacaoVerificacao(
      status: status,
      motivo: v['motivo'] as String?,
      atualizadaEm: DateTime.parse(v['enviada_em'] as String).toLocal(),
    );
  }

  /// Finalidade e retenção vêm do backend quando já há uma verificação; antes do primeiro
  /// envio a rota não devolve o texto, então vale o texto provisório da tela.
  @override
  Future<TextoLgpd> carregarTextoLgpd() async {
    final todas = _cache ?? await _todas();
    if (todas.isEmpty) return textoLgpdPadrao;
    final v = todas.last;
    return TextoLgpd(
      finalidade: v['finalidade'] as String,
      retencao: 'Guardamos enquanto você mantiver sua conta ativa. '
          'Se a análise for recusada ou substituída, apagamos em até ${v['retencao_dias'] ?? 90} dias.',
      quemVe: textoLgpdPadrao.quemVe,
    );
  }

  /// `POST /v1/profissional/verificacao`. [EnvioVerificacao.documento] e `.selfie` são os
  /// `upload_id` devolvidos por [CapturaVerificacao]. O envio só acontece depois de a tela
  /// mostrar o aviso de privacidade (LGPD) e a pessoa tocar em enviar.
  @override
  Future<void> enviar(EnvioVerificacao envio) async {
    try {
      await _api.post(
        '/v1/profissional/verificacao',
        corpo: {
          'nivel_solicitado': 'verificado',
          'consentimento_lgpd': true,
          'documentos': [
            {'tipo': 'documento_frente', 'upload_id': envio.documento},
            {'tipo': 'selfie', 'upload_id': envio.selfie},
          ],
        },
      );
      _cache = null;
    } on ErroTrato catch (e) {
      // Se já está em análise ou já foi enviada, considera concluído com sucesso.
      if (e.codigoHttp == 409 || e.mensagem.contains('já tem uma verificação')) {
        _cache = null;
        return;
      }
      rethrow;
    }
  }
}

/// Câmera + upload da verificação: tira a foto, envia por URL assinada e devolve o `upload_id`,
/// que a tela guarda como referência (é o que `CapturarFoto` espera). Retorna `null` se a
/// pessoa cancelou a câmera.
class CapturaVerificacao {
  CapturaVerificacao(this._camera, this._upload);

  final ServicoCamera _camera;
  final ServicoUpload _upload;

  Future<String?> documento() async {
    final foto = await _camera.tirarFoto();
    if (foto == null) return null;
    final enviado = await _upload.enviar(foto, FinalidadeArquivo.documento);
    registrarImagemEmMemoria(enviado.arquivoId, bytes: foto.bytes);
    return enviado.arquivoId;
  }

  Future<String?> selfie() async {
    final foto = await _camera.tirarFoto(frontal: true);
    if (foto == null) return null;
    final enviado = await _upload.enviar(foto, FinalidadeArquivo.selfie);
    registrarImagemEmMemoria(enviado.arquivoId, bytes: foto.bytes);
    return enviado.arquivoId;
  }
}

String _iniciaisNome(String nome) {
  final partes = nome.trim().split(RegExp(r'\s+')).where((p) => p.isNotEmpty).toList();
  if (partes.isEmpty) return '?';
  final primeira = partes.first[0].toUpperCase();
  return partes.length == 1 ? primeira : primeira + partes.last[0].toUpperCase();
}

/// Cadastro e edição de perfil do profissional falando com a API real:
/// `GET /v1/catalogo/categorias`, `GET /v1/catalogo/cidades`, `PATCH /v1/me`,
/// `POST /v1/profissional/cadastro` e `PATCH /v1/profissional/perfil`.
class ServicoCadastroProfissionalApi implements ServicoCadastroProfissional {
  ServicoCadastroProfissionalApi(this._api, {this.upload});

  final ClienteApi _api;

  /// Sobe as fotos de trabalhos escolhidas no celular. Sem ele, o caminho local vai como estava.
  final ServicoUpload? upload;
  Map<String, String> _idPorNomeCategoria = {};
  Map<String, String> _idPorNomeCidade = {};

  static const _diaParaIndice = {
    'Seg': 0,
    'Ter': 1,
    'Qua': 2,
    'Qui': 3,
    'Sex': 4,
    'Sáb': 5,
    'Dom': 6,
  };

  static const _periodoParaJanela = {
    'Manhã': ('08:00', '12:00'),
    'Tarde': ('13:00', '18:00'),
    'Noite': ('18:00', '22:00'),
  };

  /// Categorias e cidades vêm do banco. Se qualquer chamada falhar, o erro vai para a tela
  /// ("Tentar de novo"): nunca lista de exemplo. Raio, dias e períodos são opções fixas.
  /// Carga das opções em curso: [carregarAtual] reaproveita em vez de buscar de novo
  /// (a tela pede as duas coisas ao mesmo tempo).
  Future<OpcoesCadastro>? _opcoesEmCurso;

  @override
  Future<OpcoesCadastro> carregarOpcoes() => _opcoesEmCurso = _buscarOpcoes();

  /// `GET /v1/profissional/perfil` em linguagem da tela: ids viram nomes e janelas viram
  /// dias e períodos. Sem cadastro (404), `null`. O raio não é guardado no backend: vem 0.
  @override
  Future<DadosCadastroProfissional?> carregarAtual() async {
    final Object? bruto;
    try {
      bruto = (await emParalelo2(
        _api.get('/v1/profissional/perfil'),
        _opcoesEmCurso ?? carregarOpcoes(),
      ))
          .$1;
    } on ErroTrato catch (e) {
      if (e.codigoHttp == 404) return null;
      rethrow;
    }
    final p = _mapa(bruto);
    final nomePorIdCategoria = {for (final e in _idPorNomeCategoria.entries) e.value: e.key};
    final nomePorIdCidade = {for (final e in _idPorNomeCidade.entries) e.value: e.key};
    final diaPorIndice = {for (final e in _diaParaIndice.entries) e.value: e.key};
    final dias = <String>{};
    final periodos = <String>{};
    for (final j in _lista(p['disponibilidade'] ?? const [])) {
      final dia = diaPorIndice[j['dia_semana']];
      final periodo = _periodoDaJanela(j['inicio'] as String?, j['fim'] as String?);
      if (dia != null) dias.add(dia);
      if (periodo != null) periodos.add(periodo);
    }
    final regioes = _lista(p['regioes'] ?? const []);
    final donoId = (p['usuario_id'] as String?) ?? '';
    final portfolio = [
      for (final item in _lista(p['portfolio'] ?? const []))
        if (item['descricao'] case final String ref when ref.isNotEmpty) ref,
    ];
    final urlsDasFotos = <String, String>{};
    final urlsResolvidas = await Future.wait([
      for (final ref in portfolio) _urlDaFotoDoPortfolio(_api, donoId, ref),
    ]);
    for (var i = 0; i < portfolio.length; i++) {
      if (urlsResolvidas[i] != portfolio[i]) {
        urlsDasFotos[portfolio[i]] = urlsResolvidas[i];
      }
    }
    final resultado = DadosCadastroProfissional(
      urlsDasFotos: urlsDasFotos,
      nome: '',
      sobre: (p['bio'] as String?) ?? '',
      categorias: {
        for (final id in _idsMarcados(p))
          if (nomePorIdCategoria[id] case final String nome) nome,
      },
      cidade: regioes.isEmpty ? '' : (nomePorIdCidade[regioes.first['cidade_id']] ?? ''),
      raioKm: 0,
      dias: dias,
      periodos: periodos,
      portfolio: portfolio,
      atendePresencial: p['atende_presencial'] as bool? ?? true,
      atendeRemoto: p['atende_remoto'] as bool? ?? false,
      categoriasTravadas: (p['status'] as String?) == 'aprovado' ||
          (p['nivel_verificacao'] as String?) == 'verificado' ||
          const {'enviada', 'em_analise', 'aprovada'}.contains(p['status_verificacao']),
    );
    _perfilCarregado = resultado;
    return resultado;
  }

  DadosCadastroProfissional? _perfilCarregado;

  static bool _mesmoConjunto(Set<String> a, Set<String> b) =>
      a.length == b.length && a.containsAll(b);

  /// Foto escolhida no celular (caminho de arquivo) sobe como foto de portfólio e vira
  /// `[Foto:<id>]`, que qualquer aparelho consegue abrir. O que já é `[Foto:...]` fica como está.
  Future<List<String>> _enviarFotosDoPortfolio(List<String> refs) async {
    final envio = upload;
    final saida = <String>[];
    for (final ref in refs) {
      final arquivo = File(ref);
      if (envio == null || ref.startsWith('[') || !arquivo.existsSync()) {
        saida.add(ref);
        continue;
      }
      final bytes = await arquivo.readAsBytes();
      final enviado = await envio.enviar(
        ArquivoCapturado(
          bytes: bytes,
          sha256: crypto.sha256.convert(bytes).toString(),
          capturadaEm: DateTime.now().toUtc(),
        ),
        FinalidadeArquivo.portfolio,
      );
      saida.add('[Foto:${enviado.arquivoId}]');
    }
    return saida;
  }

  /// Manhã/Tarde/Noite da janela salva: a exata de [_periodoParaJanela] ou, se o horário foi
  /// gravado de outro jeito, pela hora de início.
  static String? _periodoDaJanela(String? inicio, String? fim) {
    if (inicio == null) return null;
    for (final e in _periodoParaJanela.entries) {
      if (e.value.$1 == inicio && e.value.$2 == fim) return e.key;
    }
    final hora = int.tryParse(inicio.split(':').first);
    if (hora == null) return null;
    return hora < 12 ? 'Manhã' : (hora < 18 ? 'Tarde' : 'Noite');
  }

  Future<OpcoesCadastro> _buscarOpcoes() async {
    final ((catsBrutas, cidsBrutas), grupos) = await emParalelo2(
      emParalelo2(
        _api.get('/v1/catalogo/categorias'),
        _api.get('/v1/catalogo/cidades'),
      ),
      buscarCatalogo(_api),
    );
    _grupos = grupos;
    final cats = _lista(catsBrutas);
    final cids = _lista(cidsBrutas);
    // Com o catálogo em níveis, o profissional marca a categoria inteira (o grupo).
    _idPorNomeCategoria = grupos.isNotEmpty
        ? {for (final g in grupos) g.nome: g.id}
        : {
            for (final c in cats)
              if (c['nome'] is String && c['id'] is String)
                (c['nome'] as String): (c['id'] as String),
          };
    _idPorNomeCidade = {
      for (final c in cids)
        if (c['nome'] is String && c['id'] is String) (c['nome'] as String): (c['id'] as String),
    };
    final categoriasOrdenadas = _idPorNomeCategoria.keys.toList()..sort(compararAlfabeticoPtBr);
    final cidadesOrdenadas = _idPorNomeCidade.keys.toList()..sort(compararAlfabeticoPtBr);
    return OpcoesCadastro(
      categorias: categoriasOrdenadas,
      porGrupo: grupos.isNotEmpty,
      servicosPorCategoria: {for (final g in grupos) g.nome: g.servicos.length},
      comRegistro: {
        for (final g in grupos)
          if (g.exigeRegistro) g.nome,
      },
      cidades: cidadesOrdenadas,
      raiosKm: const [],
      dias: opcoesCadastroPadrao.dias,
      periodos: opcoesCadastroPadrao.periodos,
    );
  }

  List<GrupoCatalogo> _grupos = const [];

  /// Ids marcados no perfil. Em níveis: os `grupo_ids` e os grupos dos serviços já vinculados.
  Iterable<Object?> _idsMarcados(Map<String, dynamic> perfil) {
    final servicos = (perfil['categorias'] as List?) ?? const <Object?>[];
    if (_grupos.isEmpty) return servicos;
    final marcados = lerGrupoIds(perfil);
    return [
      for (final g in _grupos)
        if (marcados.contains(g.id) || g.servicos.any((s) => servicos.contains(s.id))) g.id,
    ];
  }

  String _resolverCategoriaId(String nome) {
    final id = _idPorNomeCategoria[nome];
    if (id == null) {
      throw ErroTrato(TipoErro.recusado, 'A categoria "$nome" não está mais disponível.');
    }
    return id;
  }

  /// Compara sem acento: "Divinópolis" digitado tem de achar "Divinopolis" do catálogo.
  static String _semAcento(String texto) {
    const de = 'áàâãäéèêëíìîïóòôõöúùûüç';
    const para = 'aaaaaeeeeiiiiooooouuuuc';
    final minusculo = texto.trim().toLowerCase();
    return [
      for (final letra in minusculo.split('')) de.contains(letra) ? para[de.indexOf(letra)] : letra,
    ].join();
  }

  /// O id da cidade digitada. Sem cidade conhecida, recusa: gravar outra cidade esconderia
  /// do profissional todos os pedidos da região dele, sem nenhum aviso.
  String _resolverCidadeId(String cidade) {
    final limpo = _semAcento(cidade);
    for (final entry in _idPorNomeCidade.entries) {
      if (_semAcento(entry.key) == limpo) return entry.value;
    }
    if (limpo.isNotEmpty) {
      for (final entry in _idPorNomeCidade.entries) {
        final nome = _semAcento(entry.key);
        if (limpo.contains(nome) || nome.contains(limpo)) return entry.value;
      }
    }
    throw ErroTrato(
      TipoErro.recusado,
      _idPorNomeCidade.isEmpty
          ? 'Não conseguimos carregar as cidades. Tente de novo.'
          : 'Ainda não atendemos essa cidade. Atendemos: ${_idPorNomeCidade.keys.join(', ')}.',
    );
  }

  @override
  Future<void> salvar(DadosCadastroProfissional dados) async {
    // Edição (sem CNPJ): só omite um campo quando o perfil carregado já era vazio (ou categorias
    // não mudaram). Se tinha dados e a pessoa esvaziou, manda a lista vazia para atualizar no servidor.
    final edicao = dados.cnpj.replaceAll(RegExp(r'\D'), '').isEmpty;
    final carregado = _perfilCarregado;
    final enviarCategorias = !edicao
        ? true
        : (dados.enviarCategorias ??
            (carregado != null
                ? !_mesmoConjunto(carregado.categorias, dados.categorias)
                : dados.categorias.isNotEmpty));
    final enviarRegioes = !edicao
        ? true
        : (dados.enviarRegioes ??
            (dados.cidade.trim().isNotEmpty ||
                (carregado != null && carregado.cidade.trim().isNotEmpty)));
    final disponibilidade = <Map<String, Object>>[
      for (final d in dados.dias)
        if (_diaParaIndice.containsKey(d))
          for (final p in dados.periodos)
            if (_periodoParaJanela.containsKey(p))
              {
                'dia_semana': _diaParaIndice[d]!,
                'inicio': _periodoParaJanela[p]!.$1,
                'fim': _periodoParaJanela[p]!.$2,
              },
    ];
    final enviarDisponibilidade = !edicao
        ? true
        : (dados.enviarDisponibilidade ??
            (disponibilidade.isNotEmpty ||
                (carregado != null && carregado.dias.isNotEmpty && carregado.periodos.isNotEmpty)));
    final categoriasIds = enviarCategorias
        ? [for (final c in dados.categorias) _resolverCategoriaId(c)]
        : const <String>[];
    final cidadeId = !enviarRegioes || (edicao && dados.cidade.trim().isEmpty)
        ? null
        : _resolverCidadeId(dados.cidade);
    // A tela pede só a cidade: sem `bairro`, o profissional atende a cidade inteira. O nome da
    // cidade não pode ir como bairro, porque o filtro de pedidos abertos compara bairro exato.
    final regioes = [
      if (cidadeId != null) {'cidade_id': cidadeId},
    ];
    final referencias = await _enviarFotosDoPortfolio(dados.portfolio);
    final portfolio = [
      for (var i = 0; i < referencias.length; i++)
        {
          'titulo': 'Trabalho ${i + 1}',
          'descricao': referencias[i],
        },
    ];
    final corpo = <String, Object?>{
      if (enviarCategorias) (_grupos.isEmpty ? 'categorias' : 'grupo_ids'): categoriasIds,
      if (enviarRegioes) 'regioes': regioes,
      if (enviarDisponibilidade) 'disponibilidade': disponibilidade,
      'bio': dados.sobre.trim(),
      'portfolio': portfolio,
      'atende_presencial': dados.atendePresencial,
      'atende_remoto': dados.atendeRemoto,
    };
    // O CNPJ vai só no cadastro novo e nunca é registrado em log.
    final cnpj = dados.cnpj.replaceAll(RegExp(r'\D'), '');
    try {
      if (cnpj.isEmpty) {
        // Edição (sem CNPJ): atualiza o perfil direto. O POST exige CNPJ e recusaria com 422.
        await _api.patch('/v1/profissional/perfil', corpo: corpo);
      } else {
        await _api.post('/v1/profissional/cadastro', corpo: {...corpo, 'cnpj': cnpj});
      }
    } on ErroTrato catch (e) {
      // 21.9: o 409 da trava do portfólio não é "já tem cadastro": o `detail` vai para a tela.
      if (cnpj.isNotEmpty &&
          e.codigo != 'texto_portfolio_travado' &&
          e.codigo != 'bio_travada' &&
          (e.codigoHttp == 409 || e.mensagem.contains('já tem cadastro'))) {
        await _api.patch('/v1/profissional/perfil', corpo: corpo);
      } else {
        rethrow;
      }
    }
    // O nome só vai depois que o cadastro foi aceito: numa recusa, nada é salvo.
    final nomeTrim = dados.nome.trim();
    if (nomeTrim.length >= 2) {
      await _api.patch('/v1/me', corpo: {'nome': nomeTrim});
    }
  }
}

/// Dados da trilha dos primeiros passos: `GET /v1/profissional/perfil` e `GET /v1/me`
/// (rotas que o app já usa). Falha em uma das duas = o passo fica pendente.
class ServicoPrimeirosPassosApi {
  ServicoPrimeirosPassosApi(this._api);

  final ClienteApi _api;

  Future<DadosPrimeirosPassos> carregar() async {
    Map<String, dynamic>? perfil;
    try {
      perfil = _mapa(await _api.get('/v1/profissional/perfil'));
    } on Object {
      perfil = null;
    }
    Object? concluidos;
    Object? usuarioId;
    try {
      final me = _mapa(await _api.get('/v1/me'));
      concluidos = me['servicos_concluidos'];
      usuarioId = me['id'];
    } on Object {
      concluidos = null;
      usuarioId = null;
    }
    return DadosPrimeirosPassos.deApi(
      perfil: perfil,
      servicosConcluidos: concluidos,
      usuarioId: usuarioId,
    );
  }
}

/// Perfil público do próprio profissional (`GET /v1/me` + `GET /v1/profissional/perfil`
/// + `GET /v1/profissionais/{id}`).
class ServicoPerfilPublicoApi
    implements ServicoPerfilPublico, RespostaAvaliacao, RevisaoDeAvaliacao {
  ServicoPerfilPublicoApi(this._api);

  final ClienteApi _api;

  @override
  Future<List<PedidoRevisaoAvaliacao>?> pedidosDeRevisao() async {
    const porPagina = 100;
    final pedidos = <PedidoRevisaoAvaliacao>[];
    var lidos = 0;
    try {
      while (true) {
        final j = await _api.get(
          '/v1/me/avaliacoes/revisoes',
          consulta: {'limite': '$porPagina', 'deslocamento': '$lidos'},
        );
        if (j is! Map || j['itens'] is! List) return null;
        final itens = j['itens'] as List;
        pedidos.addAll([
          for (final i in itens)
            if (PedidoRevisaoAvaliacao.deJson(i) case final p?) p,
        ]);
        lidos += itens.length;
        final total = j['total'];
        if (itens.isEmpty || total is! int || lidos >= total) return pedidos;
      }
    } on ErroTrato catch (e) {
      if (const {404, 503}.contains(e.codigoHttp)) return null;
      rethrow;
    }
  }

  @override
  Future<void> pedirRevisao(String avaliacaoId, String justificativa) async {
    await _api.post(
      '/v1/avaliacoes/$avaliacaoId/revisoes',
      corpo: {'justificativa': justificativa.trim(), 'tipo': 'revisao'},
    );
  }

  @override
  Future<PerfilPublico> carregarPerfil() async {
    final me = _mapa(await _api.get('/v1/me'));
    final usuarioId = (me['id'] as String?) ?? '';
    final nome = ((me['nome'] as String?) ?? '').trim();
    final nomeExibicao = nome.isEmpty ? 'Profissional' : nome;
    final nota = (me['nota_publica'] as num?)?.toDouble() ?? 0.0;
    final concluidos = (me['servicos_concluidos'] as int?) ?? 0;

    Map<String, dynamic>? prof;
    try {
      prof = _mapa(await _api.get('/v1/profissional/perfil'));
    } on ErroTrato {
      prof = null;
    }

    var avaliacoes = <Avaliacao>[];
    var etiquetasTop = <EtiquetaTop>[];
    String? respondeEmFaixa;
    var cidades = <String>[];
    var noTratoDesde = DateTime.now().year;
    DateTime? seloConferidoEm;
    var fundador = prof?['fundador'] == true;
    if (usuarioId.isNotEmpty) {
      try {
        final pub = _mapa(await _api.get('/v1/profissionais/$usuarioId'));
        if (pub['no_trato_desde'] is String) {
          noTratoDesde = DateTime.parse(pub['no_trato_desde'] as String).year;
        }
        cidades = [for (final c in (pub['cidades'] as List? ?? const [])) '$c'];
        seloConferidoEm = DateTime.tryParse('${pub['selo_conferido_em'] ?? ''}');
        avaliacoes = _converterAvaliacoes(pub['avaliacoes'] as List? ?? const []);
        etiquetasTop = EtiquetaTop.listaDeJson(pub['etiquetas_top']);
        respondeEmFaixa = DetalhePerfil.lerFaixaResposta(pub['responde_em_faixa']);
        if (pub['fundador'] == true) fundador = true;
      } on ErroTrato {
        // Perfil ainda em análise (não aprovado publicamente): usa dados privados de /v1/profissional/perfil.
      }
    }

    final mapaNomesCategorias = <String, String>{};
    try {
      final cats = _lista(await _api.get('/v1/catalogo/categorias'));
      for (final c in cats) {
        if (c['id'] is String && c['nome'] is String) {
          mapaNomesCategorias[c['id'] as String] = c['nome'] as String;
        }
      }
    } catch (_) {}

    final categoriasRaw = [for (final c in (prof?['categorias'] as List? ?? const [])) '$c'];
    final categoriasNomes = categoriasDoProfissional(
      await buscarCatalogo(_api),
      categoriasRaw,
      {
        // Sem o nome no catálogo, só mostra o que já for um nome (nunca um id).
        for (final c in categoriasRaw)
          if (!c.contains('-')) c: c,
        ...mapaNomesCategorias,
      },
      grupoIds: prof == null ? const {} : lerGrupoIds(prof),
    );
    final portfolioBruto = (prof?['portfolio'] as List? ?? const []).cast<Map<String, dynamic>>();
    final fotosPortfolio = await Future.wait([
      for (final item in portfolioBruto)
        _urlDaFotoDoPortfolio(
          _api,
          usuarioId,
          ((item['descricao'] as String?)?.isNotEmpty == true
              ? item['descricao'] as String
              : (item['titulo'] as String? ?? 'Foto')),
        ),
    ]);
    final status = (prof?['status'] as String?) ?? '';
    final nivel = (prof?['nivel_verificacao'] as String?) ?? '';
    final estaAprovado = status == 'aprovado';
    final String? verificacao;
    if (!estaAprovado || nivel == 'basico' || nivel.isEmpty) {
      verificacao = null;
    } else if (nivel.contains('plus')) {
      verificacao = 'Identidade e antecedentes conferidos';
    } else if (nivel == 'verificado') {
      verificacao = 'Identidade conferida';
    } else {
      verificacao = null;
    }

    // Foto de perfil (se o profissional já enviou). Sem foto ou sem rede, ficam as iniciais.
    String? fotoUrl;
    if (usuarioId.isNotEmpty) {
      try {
        fotoUrl = (_mapa(await _api.get('/v1/usuarios/$usuarioId/foto')))['url'] as String?;
      } on ErroTrato {
        fotoUrl = null;
      }
    }

    return PerfilPublico(
      id: usuarioId.isEmpty ? null : usuarioId,
      fundador: fundador,
      fotoReferencia: fotoUrl,
      nome: nomeExibicao,
      iniciais: _iniciaisNome(nomeExibicao),
      categoria: categoriasNomes.isEmpty ? 'Profissional' : categoriasNomes.join(', '),
      verificacao: verificacao,
      seloConferidoEm: seloConferidoEm,
      noTratoDesde: noTratoDesde,
      nota: nota,
      contagem: ContagemAvaliacoes.deJson(me),
      totalAvaliacoes: ContagemAvaliacoes.deJson(me)?.total ?? avaliacoes.length,
      servicosConcluidos: concluidos,
      sobre: (prof?['bio'] as String?) ?? 'Perfil profissional cadastrado no Trato.',
      cidade: cidades.isNotEmpty ? cidades.first : '',
      fotosPortfolio: fotosPortfolio.length,
      ultimasAvaliacoes: avaliacoes,
      etiquetasTop: etiquetasTop,
      respondeEmFaixa: respondeEmFaixa,
      listaFotosPortfolio: fotosPortfolio,
    );
  }

  @override
  Future<List<Avaliacao>> carregarAvaliacoes() async {
    final perfil = await carregarPerfil();
    return perfil.ultimasAvaliacoes;
  }

  @override
  Future<bool> temPerfilProfissional() async {
    try {
      final p = await _api.get('/v1/profissional/perfil');
      return p is Map;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<String?> responderAvaliacao(String avaliacaoId, String resposta) async {
    final texto = resposta.trim();
    final j = _mapa(
      await _api.post('/v1/avaliacoes/$avaliacaoId/responder', corpo: {'resposta': texto}),
    );
    return (j['resposta'] as String?) ?? texto;
  }

  List<Avaliacao> _converterAvaliacoes(List<dynamic> brutas) => [
        for (final a in brutas)
          if (a is Map)
            () {
              final criterios = Avaliacao.lerCriterios(a['criterios']);
              return Avaliacao(
                id: a['id'] as String?,
                cliente: (a['cliente_nome'] as String?) ?? 'Cliente',
                servico: servicoDaAvaliacao(a),
                nota: (a['nota_decimal'] is num ? a['nota_decimal'] as num : a['nota_geral'] as num)
                    .toDouble(),
                comentario: (a['comentario'] as String?) ?? '',
                detalhes: Avaliacao.formatarCriterios(criterios),
                criterios: criterios,
                etiquetas: [for (final e in (a['etiquetas'] as List? ?? const [])) '$e'],
                resposta: a['resposta'] as String?,
              );
            }(),
      ];
}

/// Disputa e retrabalho do lado do profissional falando com a API.
class ServicoDisputaProfissionalApi implements ServicoDisputaProfissional {
  ServicoDisputaProfissionalApi(this._api, {this.upload});

  final ClienteApi _api;

  /// Sobe as fotos de prova da resposta. Sem ele, a resposta vai sem fotos.
  final ServicoUpload? upload;

  @override
  Future<DetalheDisputa?> carregarDisputa(String disputaId) async {
    try {
      final j = _mapa(await _api.get('/v1/pedidos/$disputaId/disputa'));
      // Termos 8.4: `resultado_esperado`; disputa antiga só tem a linha no fim do relato.
      final (:descricao, :pedido) = separarRelato(j['descricao'], j['resultado_esperado']);
      // Prazo real desta disputa (resposta_ate - aberta_em); sem as datas, o da configuração.
      final aberta = DateTime.tryParse('${j['aberta_em']}');
      final ate = DateTime.tryParse('${j['resposta_ate']}');
      final prazo = aberta != null && ate != null && ate.isAfter(aberta)
          ? ate.difference(aberta).inHours
          : ConfigPublica.atual.prazoRespostaDisputaHoras;
      var cliente = 'Cliente';
      try {
        final o = await _api.get('/v1/pedidos/$disputaId/interlocutor');
        final n = (o is Map ? o['nome'] as String? : null)?.trim();
        if (n != null && n.isNotEmpty) cliente = n;
      } on Object {
        cliente = 'Cliente';
      }
      return DetalheDisputa(
        id: disputaId,
        titulo:
            'Disputa do pedido #${disputaId.substring(0, disputaId.length < 4 ? disputaId.length : 4).toUpperCase()}',
        cliente: cliente,
        motivo: _motivoDisputa(j['motivo'] as String?),
        descricao: descricao,
        solucaoPedida: pedido ?? 'Não informada',
        prazoRespostaHoras: prazo,
        valorCongeladoCentavos: (j['valor_congelado_centavos'] as int?) ?? 0,
        // Sem o campo (servidor antigo), como antes: espera a resposta.
        estado: j['estado'] is String ? j['estado'] as String : 'aberta',
        acordo: AcordoDisputa.deJson(j['acordo']),
      );
    } on ErroTrato {
      // 404/403 sobem: a tela mostra "não encontrado", não "Nenhum problema aberto".
      rethrow;
    }
  }

  @override
  Future<void> responder(RespostaDisputa resposta) async {
    final fotos = await enviarFotosLocais(
      upload,
      resposta.evidencias,
      FinalidadeArquivo.evidenciaDisputa,
      pedidoId: resposta.disputaId,
    );
    await _api.post(
      '/v1/pedidos/${resposta.disputaId}/disputa/resposta',
      corpo: {
        'mensagem': resposta.mensagem,
        'solucao': switch (resposta.tipo) {
          TipoRespostaDisputa.atenderRetrabalho => 'retrabalho',
          TipoRespostaDisputa.proporReembolsoParcial => 'reembolso_parcial',
          TipoRespostaDisputa.discordar => 'discordar',
        },
        if (resposta.reembolsoParcialCentavos != null)
          'reembolso_parcial_centavos': resposta.reembolsoParcialCentavos,
        'fotos': fotos,
      },
    );
  }

  @override
  Future<DadosRetrabalho?> carregarRetrabalho(String disputaId) async {
    try {
      final lista = _lista(await _api.get('/v1/pedidos/$disputaId/retrabalho'));
      // Só o que ainda pede ação do profissional; retrabalho resolvido ou vencido não abre tela.
      const emCurso = {'aberto', 'aceito', 'em_execucao'};
      final abertos = [
        for (final r in lista)
          if (emCurso.contains(r['estado'])) r
      ];
      if (abertos.isEmpty) return null;
      final ultimo = abertos.last;
      return DadosRetrabalho(
        estado: ultimo['estado'] as String,
        disputaId: disputaId,
        titulo:
            'Retrabalho do pedido #${disputaId.substring(0, disputaId.length < 4 ? disputaId.length : 4).toUpperCase()}',
        descricaoProblema: (ultimo['descricao'] as String?) ?? 'Retrabalho solicitado',
        prazoAtendimentoDias: ConfigPublica.atual.prazoRetrabalhoDias,
        opcoesHorario: const ['Manhã', 'Tarde'],
      );
    } on ErroTrato {
      // 404/403 sobem: a tela mostra "não encontrado"; lista vazia (200) segue como "sem retrabalho".
      rethrow;
    }
  }

  @override
  Future<void> agendarRetrabalho(AgendamentoRetrabalho agendamento) async {
    await _api.post(
      '/v1/pedidos/${agendamento.disputaId}/retrabalho/atender',
      corpo: {'etapa': 'aceitar'},
    );
    // O horário e o recado do profissional vão para o cliente pelo chat do pedido (fica guardado).
    final recado = agendamento.mensagem.isEmpty ? '' : ' ${agendamento.mensagem}';
    try {
      await _api.post(
        '/v1/pedidos/${agendamento.disputaId}/mensagens',
        corpo: {'texto': 'Retrabalho aceito. Posso voltar: ${agendamento.horario}.$recado'},
      );
    } on ErroTrato {
      // O retrabalho já foi aceito; o recado é cortesia e não deve desfazer isso.
    }
  }

  @override
  Future<void> avancarRetrabalho(String disputaId, String etapa) async {
    await _api.post('/v1/pedidos/$disputaId/retrabalho/atender', corpo: {'etapa': etapa});
  }
}

/// Central de privacidade e exclusão da conta (LGPD) falando com a API real:
/// `GET /v1/me/consentimentos`, `POST /v1/me/consentimentos`, `GET /v1/me/dados`, `POST /v1/me/exclusao`.
class ServicoPrivacidadeApi
    implements
        ServicoPrivacidade,
        CancelamentoExclusao,
        ConsultaDeTratinhos,
        PedidosDoTitular,
        ServicoAceiteDosTermos,
        ConsultaDoAceite,
        ConsultaDeVersoes {
  ServicoPrivacidadeApi(this._api);

  final ClienteApi _api;

  @override
  Future<AceitePendente?> aceitePendente() async {
    try {
      return AceitePendente.deJson(await _api.get('/v1/me/termos'));
    } on ErroTrato catch (e) {
      if (const {403, 404, 503}.contains(e.codigoHttp)) return null;
      rethrow;
    }
  }

  @override
  Future<List<VersaoDosTermosPublicada>?> versoesDosTermos() async {
    try {
      final j = await _api.get('/v1/termos/versoes');
      if (j is! Map || j['itens'] is! List) return null;
      return [
        for (final i in j['itens'] as List)
          if (VersaoDosTermosPublicada.deJson(i) case final v?) v,
      ];
    } on ErroTrato catch (e) {
      if (e.codigoHttp == 404) return null;
      rethrow;
    }
  }

  @override
  Future<String?> textoDaVersao(String versao) async {
    try {
      final j = await _api.get('/v1/termos/versoes/${Uri.encodeComponent(versao)}');
      return j is Map && j['texto'] is String ? j['texto'] as String : null;
    } on ErroTrato catch (e) {
      if (e.codigoHttp == 404) return null;
      rethrow;
    }
  }

  @override
  Future<RegistroDoAceite?> registroDoAceite() async {
    try {
      return RegistroDoAceite.deJson(await _api.get('/v1/me/termos'));
    } on ErroTrato catch (e) {
      if (const {404, 503}.contains(e.codigoHttp)) return null;
      rethrow;
    }
  }

  @override
  Future<void> aceitarTermos(String versaoMostrada) async {
    await _api.post('/v1/me/termos/aceite', corpo: {'versao': versaoMostrada});
  }

  static const _caminhoPedidosLgpd = '/v1/me/lgpd/pedidos';

  @override
  Future<PaginaPedidosLgpd?> listarPedidosLgpd({int deslocamento = 0}) async {
    try {
      final j = await _api.get(
        _caminhoPedidosLgpd,
        consulta: {'limite': '20', 'deslocamento': '$deslocamento'},
      );
      final brutos = j is Map ? j['itens'] : null;
      final itens = [
        if (brutos is List)
          for (final item in brutos)
            if (item is Map) PedidoLgpd.deJson(item),
      ];
      return PaginaPedidosLgpd(
        itens: itens,
        total: _lerInteiroNaoNegativo(j, 'total') ?? deslocamento + itens.length,
      );
    } on ErroTrato catch (e) {
      if (e.codigoHttp == 404 || e.codigoHttp == 503) return null;
      rethrow;
    }
  }

  @override
  Future<PedidoLgpd> abrirPedidoLgpd({
    required String tipo,
    String descricao = '',
    String? decisaoAutomatizada,
  }) async {
    final j = await _api.post(
      _caminhoPedidosLgpd,
      corpo: {
        'tipo': tipo,
        if (descricao.isNotEmpty) 'descricao': descricao,
        if (decisaoAutomatizada != null) 'decisao_automatizada': decisaoAutomatizada,
      },
    );
    return PedidoLgpd.deJson(j is Map ? j : const {});
  }

  static const _mapaUiParaBackend = {
    'dados_pedido': 'termos_de_uso',
    'localizacao': 'localizacao_no_servico',
    'avisos': 'comunicacoes_marketing',
  };

  static const _mapaBackendParaUi = {
    'termos_de_uso': 'dados_pedido',
    'politica_privacidade': 'dados_pedido',
    'localizacao_no_servico': 'localizacao',
    'comunicacoes_marketing': 'avisos',
  };

  @override
  Future<List<Consentimento>> consentimentos() async {
    final res = await _api.get('/v1/me/consentimentos');
    {
      final mapa = (res is Map<String, dynamic>) ? res : <String, dynamic>{};
      final ativosPorFinalidade = <String, bool>{};
      final vigentes = mapa['vigentes'];
      if (vigentes is Map) {
        for (final entry in vigentes.entries) {
          final chave = entry.key.toString();
          final val = entry.value;
          final aceito = val is Map ? (val['aceito'] as bool? ?? false) : false;
          final chaveUi = _mapaBackendParaUi[chave] ?? chave;
          ativosPorFinalidade[chaveUi] = aceito;
        }
      } else if (vigentes is List) {
        for (final v in vigentes) {
          if (v is Map && v['finalidade'] is String && v['aceito'] is bool) {
            final f = v['finalidade'] as String;
            final chaveUi = _mapaBackendParaUi[f] ?? f;
            ativosPorFinalidade[chaveUi] = v['aceito'] as bool;
          }
        }
      }
      return [
        for (final item in consentimentosPadrao)
          Consentimento(
            id: item.id,
            titulo: item.titulo,
            descricao: item.descricao,
            ativo: ativosPorFinalidade[item.id] ?? item.ativo,
            obrigatorio: item.obrigatorio,
          ),
      ];
    }
  }

  @override
  Future<void> alterarConsentimento(String id, {required bool ativo}) async {
    final finalidadeBackend = _mapaUiParaBackend[id] ?? id;
    await _api.post(
      '/v1/me/consentimentos',
      corpo: {
        'finalidade': finalidadeBackend,
        'aceito': ativo,
        // A versão do texto que o app mostra, cada documento com a sua.
        'versao_texto':
            finalidadeBackend == 'termos_de_uso' ? versaoDosTermos : versaoDaPrivacidade,
      },
    );
  }

  @override
  Future<String?> solicitarExportacao() async {
    final dados = await _api.get('/v1/me/dados');
    final jsonFormatado = const JsonEncoder.withIndent('  ').convert(dados);
    if (!kIsWeb) {
      try {
        final dir = await getTemporaryDirectory();
        final arquivo = File('${dir.path}${Platform.pathSeparator}trato_meus_dados.json');
        await arquivo.writeAsString(jsonFormatado);
      } on Object {
        // Sem acesso ao diretório temporário (ex.: testes): devolve o JSON mesmo assim.
      }
    }
    return jsonFormatado;
  }

  static int? _lerInteiroNaoNegativo(Object? json, String chave) {
    if (json is! Map) return null;
    final valor = json[chave];
    if (valor is int && valor >= 0) return valor;
    return null;
  }

  static List<String> _lerPendencias(Object? json) {
    final lista = json is Map ? json['pendencias'] : null;
    if (lista is! List) return const [];
    return [
      for (final p in lista)
        if (p is String && p.trim().isNotEmpty) p.trim(),
    ];
  }

  static DateTime? _lerGuarda(Object? json) {
    final v = json is Map ? json['tratinhos_guardados_ate'] : null;
    return v is String ? DateTime.tryParse(v)?.toLocal() : null;
  }

  /// Consulta `GET /v1/me/exclusao` para ler `tratinhos_a_perder` (campo opcional).
  Future<PreviaExclusao?> consultarExclusao() async {
    try {
      final j = await _api.get('/v1/me/exclusao');
      return PreviaExclusao(
        tratinhosAPerder: _lerInteiroNaoNegativo(j, 'tratinhos_a_perder'),
        pendencias: _lerPendencias(j),
        guardadosAte: _lerGuarda(j),
      );
    } on ErroTrato catch (e) {
      if (e.codigoHttp == 404 || e.codigoHttp == 503) return null;
      rethrow;
    }
  }

  /// Passo 1 de `POST /v1/me/exclusao`: devolve o token de confirmação e `tratinhos_a_perder`.
  Future<PreviaExclusao> iniciarExclusao() async {
    final r1 = await _api.post('/v1/me/exclusao');
    final mapa1 = (r1 is Map<String, dynamic>) ? r1 : <String, dynamic>{};
    final token = mapa1['token_confirmacao'] as String?;
    return PreviaExclusao(
      tokenConfirmacao: (token != null && token.isNotEmpty) ? token : null,
      tratinhosAPerder: _lerInteiroNaoNegativo(mapa1, 'tratinhos_a_perder'),
      pendencias: _lerPendencias(mapa1),
      guardadosAte: _lerGuarda(mapa1),
    );
  }

  /// Passo 2 de `POST /v1/me/exclusao`: confirma o pedido com o token do passo 1.
  Future<void> confirmarExclusao(String token) async {
    await _api.post('/v1/me/exclusao', corpo: {'token_confirmacao': token});
  }

  @override
  Future<SaldoTratinhos?> saldoDeTratinhos() async {
    int? aPerder;
    var pendencias = const <String>[];
    DateTime? guardadosAte;
    var exclusaoIndisponivel = false;
    try {
      final previa = await consultarExclusao();
      if (previa == null) {
        exclusaoIndisponivel = true;
      } else {
        aPerder = previa.tratinhosAPerder;
        pendencias = previa.pendencias;
        guardadosAte = previa.guardadosAte;
      }
    } on ErroTrato {
      // Se /v1/me/exclusao falhar, tenta /v1/me/moedas antes de falhar.
      exclusaoIndisponivel = true;
    }
    try {
      final j = await _api.get('/v1/me/moedas');
      return SaldoTratinhos(
        tratinhosAPerder: aPerder,
        pendencias: pendencias,
        guardadosAte: guardadosAte,
        cliente: _lerInteiroNaoNegativo(j, 'saldo'),
        profissional: _lerInteiroNaoNegativo(j, 'saldo_profissional'),
        valorMoedaCentavos: _lerInteiroNaoNegativo(j, 'valor_moeda_centavos'),
      );
    } on ErroTrato catch (e) {
      if (aPerder != null || pendencias.isNotEmpty || guardadosAte != null) {
        return SaldoTratinhos(
          tratinhosAPerder: aPerder,
          pendencias: pendencias,
          guardadosAte: guardadosAte,
        );
      }
      if (e.codigoHttp == 404 || e.codigoHttp == 503) {
        return exclusaoIndisponivel ? null : const SaldoTratinhos();
      }
      rethrow;
    }
  }

  @override
  Future<void> cancelarExclusao() async {
    await _api.delete('/v1/me/exclusao');
  }

  @override
  Future<void> solicitarExclusao() async {
    final previa = await iniciarExclusao();
    final token = previa.tokenConfirmacao;
    if (token != null && token.isNotEmpty) {
      await confirmarExclusao(token);
    }
  }
}
