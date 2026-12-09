import '../telas/comuns/contagem_avaliacoes.dart';
import '../dispositivo/servico_localizacao.dart';
import 'dart:async';
import 'dart:io';

import 'package:crypto/crypto.dart' as crypto;

import '../auth/servico_auth.dart';
import '../componentes/componentes.dart';
import '../dispositivo/seletor_arquivo_entrega.dart';
import '../dispositivo/servico_camera.dart';
import '../telas/aditivo/aditivo.dart' show aditivoSemValor;
import '../telas/pedidos/documentos_contratacao.dart';
import '../telas/exclusividade_cliente/modelos.dart';
import '../telas/ausencia/modelos.dart';
import '../telas/desistencia/modelos.dart';
import '../telas/comuns/textos_dos_termos.dart';
import '../telas/comuns/prazo_avaliacao.dart';
import '../telas/carteira/modelos.dart' hide ResumoCarteira;
import '../telas/conclusao/modelos.dart';
import '../telas/orcamentos/modelos.dart';
import '../telas/pagamento/estorno_pedido.dart';
import '../telas/pagamento/modelos.dart';
import '../telas/pedido_novo/modelos.dart';
import '../telas/comuns/resultado_esperado.dart';
import '../telas/pedidos/modelos.dart';
import '../telas/cliente/modelos.dart' show Avaliacao;
import '../telas/perfil_cliente/modelos.dart';
import '../telas/profissional/dinheiro.dart';
import '../telas/profissional/servico_check_in.dart';
import '../telas/profissional/servico_check_out.dart';
import '../telas/profissional/servico_orcamento.dart';
import '../telas/profissional_inicio/modelos.dart';
import '../telas/comuns/desconto_moedas.dart';
import '../telas/comuns/formato_aparelho.dart';
import '../telas/conta_bloqueada/pedidos_contratados.dart';
import 'catalogo_grupos.dart';
import 'cliente_api.dart';
import 'config_publica.dart';
import 'envio_fotos.dart';
import 'erros.dart';
import 'fila_offline.dart';
import 'modelos_api.dart';
import 'repositorios.dart';
import 'servico_upload.dart';
import 'servicos_api.dart' show servicoDaAvaliacao;
import 'paralelo.dart';

// IMPLEMENTAÇÕES QUE FALAM COM A API (modo `api`). Só pedem e mostram; o backend decide.
// Onde a rota ainda não existe no backend, a classe lança [ErroTrato.indisponivel] e o
// comentário diz qual rota falta. Ver `docs/app-ligacao.md`.

String _doisDigitos(int n) => n.toString().padLeft(2, '0');
String _dia(DateTime d) => '${_doisDigitos(d.day)}/${_doisDigitos(d.month)}';
String _hora(DateTime d) => horaDoAparelho(d);

Map<String, dynamic> _mapa(Object? json) => json is Map<String, dynamic>
    ? json
    : (json is Map ? Map<String, dynamic>.from(json) : const <String, dynamic>{});
List<Map<String, dynamic>> _lista(Object? json) => [
      for (final item in (json is List ? json : const []))
        if (item is Map) Map<String, dynamic>.from(item)
    ];

const _estadosFinalizados = {'concluido', 'cancelado'};

/// Todo valor parado é por relato de garantia (senão, o texto genérico de análise).
bool _soRelatoDeGarantia(Object? previstas) {
  final motivos = [
    if (previstas is List)
      for (final l in previstas)
        if (l is Map && l['retido_por'] != null) l['retido_por'],
  ];
  return motivos.isNotEmpty && motivos.every((m) => m == 'relato_de_garantia');
}

/// A fase da garantia só vale para o cartão quando é a mesma em tudo o que está parado.
String? _faseComum(Object? previstas) {
  final fases = {
    if (previstas is List)
      for (final l in previstas)
        if (l is Map && (l['retido_por'] != null || l['garantia_fase'] != null))
          textoDaFaseDaGarantia(l['garantia_fase'], l['garantia_contestar_ate']),
  };
  return fases.length == 1 ? fases.single : null;
}

/// Motivos da tela → motivos aceitos pelo backend (`MotivoDisputa`), na ordem da tela.
const _motivosDisputa = [
  'mal_feito',
  'diferente_do_combinado',
  'cobranca_extra',
  'dano',
  'abandono',
  'nao_compareceu',
];

/// Textos e opções de tela que a API ainda não entrega. NÃO são regra de negócio.
class TextosPadraoTelas {
  const TextosPadraoTelas();

  List<String> get motivos => const [
        'O problema voltou ou não foi resolvido',
        'Qualidade abaixo do combinado',
        'Cobrança extra não combinada',
        'Dano no local',
        'O profissional abandonou o serviço',
        'O profissional não compareceu',
      ];
  List<String> get solucoes =>
      const ['Retrabalho sem custo', 'Reembolso parcial', 'Reembolso total'];
  int get prazoRespostaHoras => ConfigPublica.atual.prazoRespostaDisputaHoras;
  List<String> get criterios =>
      const ['Pontualidade', 'Qualidade', 'Limpeza', 'Comunicação', 'Preço justo'];
  List<int> get gorjetas => const [1000, 2000];
  String get garantiaCobre => 'Refazer o que está no orçamento, sem custo.';
  String get garantiaNaoCobre => 'Não cobre problemas novos nem serviços fora do orçamento.';
  int get prazoAtendimentoRetrabalhoDias => ConfigPublica.atual.prazoRetrabalhoDias;
  List<String> get respostasRapidas =>
      const ['Tudo certo', 'Pode me mandar foto?', 'Que horas termina?'];
}

/// Selo do nível de verificação: vazio no nível básico (a tela esconde o selo).
String seloDeVerificacao(String? nivel) => switch (nivel) {
      'verificado_plus' => 'Verificado Plus',
      'verificado' => 'Verificado',
      _ => '',
    };

/// "12 horas", "40 minutos" até [fim]; vazio se já passou.
String _tempoRestante(DateTime fim, {DateTime? agora}) {
  final falta = fim.toLocal().difference((agora ?? DateTime.now()).toLocal());
  if (falta.inMinutes <= 0) return '';
  if (falta.inHours >= 1) return ConfigPublica.horas(falta.inHours);
  return '${falta.inMinutes} ${falta.inMinutes == 1 ? 'minuto' : 'minutos'}';
}

/// Resposta do cliente em texto: "Sim"/"Não", lista separada por vírgula, número ou texto.
String textoDaResposta(Object? r) => switch (r) {
      true => 'Sim',
      false => 'Não',
      final List<dynamic> l => l.join(', '),
      null => '—',
      _ => '$r',
    };

String _quandoRelativo(DateTime data, {DateTime? agora}) {
  final dif = (agora ?? DateTime.now()).difference(data.toLocal());
  if (dif.inMinutes < 1) return 'agora';
  if (dif.inMinutes < 60) return 'há ${dif.inMinutes} min';
  if (dif.inHours < 24) return 'há ${dif.inHours} h';
  if (dif.inDays == 1) return 'ontem';
  return 'há ${dif.inDays} dias';
}

String _iniciais(String nome) {
  final partes = nome.trim().split(RegExp(r'\s+')).where((p) => p.isNotEmpty).toList();
  if (partes.isEmpty) return '?';
  final primeira = partes.first[0].toUpperCase();
  return partes.length == 1 ? primeira : primeira + partes.last[0].toUpperCase();
}

class RepositorioPedidosApi
    implements
        RepositorioPedidos,
        ServicoContratacao,
        PedidosComContaBloqueada,
        EstornosDoPedido,
        PropostaComAviso,
        SubstituicaoDePedido {
  RepositorioPedidosApi(
    this._api, {
    this.textos = const TextosPadraoTelas(),
    this.upload,
  });

  final ClienteApi _api;
  final TextosPadraoTelas textos;
  final ServicoUpload? upload;

  Future<PedidoApi> _pedido(String id) async =>
      PedidoApi.deJson(_mapa(await _api.get('/v1/pedidos/$id')));

  static DadosDoPedido dadosDeJson(Map<String, dynamic> j) => _dadosDeJson(j);

  static DadosDoPedido _dadosDeJson(Map<String, dynamic> j, {String? categoriaNome}) {
    final e = j['endereco'] as Map<String, dynamic>?;
    final categoria = (categoriaNome ?? j['categoria_nome'] as String?)?.trim();
    return DadosDoPedido(
      categoriaNome: (categoria ?? '').isEmpty ? null : categoria,
      titulo: j['titulo'] as String,
      descricao: j['descricao'] as String,
      faixaMinCentavos: j['faixa_preco_min_centavos'] as int?,
      faixaMaxCentavos: j['faixa_preco_max_centavos'] as int?,
      logradouro: e?['logradouro'] as String?,
      numero: e?['numero'] as String?,
      bairro: e?['bairro'] as String?,
      complemento: e?['complemento'] as String?,
      cep: e?['cep'] as String?,
      referencia: e?['referencia'] as String?,
      modalidade: (j['modalidade'] as String?) ?? 'presencial',
      fotos: [
        for (final u in (j['fotos_urls'] as List? ?? const []))
          if (u is String && u.isNotEmpty) u,
      ],
      profissionalConvidadoId: j['profissional_convidado_id'] as String?,
      estado: (j['estado'] as String?) ?? 'aberto',
      orcamentosRecebidos: (j['orcamentos_recebidos'] as num?)?.toInt() ?? 0,
      urgente: j['urgente'] == true,
      subcategorias: lerItensDoPedido(j),
      exigeRegistro: lerExigeRegistro(j),
    );
  }

  Future<List<String>> fotosDoPedidoAberto(String pedidoId) async {
    try {
      final itens = _lista(
        await _api.get('/v1/pedidos/$pedidoId/fotos', consulta: const {'finalidade': 'pedido'}),
      );
      return [
        for (final f in itens)
          if (f['url'] is String && (f['url'] as String).isNotEmpty) f['url'] as String,
      ];
    } on Object {
      return const [];
    }
  }

  @override
  Future<DadosDoPedido> dados(String pedidoId) async {
    final bruto = _mapa(await _api.get('/v1/pedidos/$pedidoId/dados'));
    String? categoria = (bruto['categoria_nome'] as String?)?.trim();
    if ((categoria ?? '').isEmpty) {
      try {
        categoria = (await _pedido(pedidoId)).categoriaNome;
      } on Object {
        categoria = null;
      }
    }
    final base = _dadosDeJson(bruto, categoriaNome: categoria);
    var orcamentosRecebidos = base.orcamentosRecebidos;
    if (bruto['orcamentos_recebidos'] == null) {
      try {
        orcamentosRecebidos = _lista(await _api.get('/v1/pedidos/$pedidoId/orcamentos')).length;
      } on Object {
        orcamentosRecebidos = base.orcamentosRecebidos;
      }
    }
    OfertaExclusividadeCliente? oferta;
    try {
      oferta = await ofertaExclusividade(pedidoId);
    } on Object {
      oferta = null;
    }
    if (oferta == null && orcamentosRecebidos == base.orcamentosRecebidos) return base;
    return DadosDoPedido(
      categoriaNome: base.categoriaNome,
      titulo: base.titulo,
      descricao: base.descricao,
      faixaMinCentavos: base.faixaMinCentavos,
      faixaMaxCentavos: base.faixaMaxCentavos,
      logradouro: base.logradouro,
      numero: base.numero,
      bairro: base.bairro,
      complemento: base.complemento,
      cep: base.cep,
      referencia: base.referencia,
      modalidade: base.modalidade,
      fotos: base.fotos,
      profissionalConvidadoId: base.profissionalConvidadoId,
      estado: oferta?.ativa == true ? 'reservado' : base.estado,
      ofertaExclusividade: oferta,
      orcamentosRecebidos: orcamentosRecebidos,
      urgente: base.urgente,
      subcategorias: base.subcategorias,
      exigeRegistro: base.exigeRegistro,
    );
  }

  @override
  Future<OfertaExclusividadeCliente?> ofertaExclusividade(String pedidoId) async {
    final resposta = await _api.get('/v1/pedidos/$pedidoId/exclusividade');
    if (resposta == null) return null;
    final j = _mapa(resposta);
    if (j.isEmpty || j['id'] is! String) return null;
    final o = OfertaExclusividadeApi.deJson(j);
    return OfertaExclusividadeCliente(
      id: o.id,
      pedidoId: o.pedidoId,
      profissionalId: o.profissionalId,
      profissionalNome: o.profissionalNome,
      notaPublica: o.notaPublica,
      contagem: o.contagem,
      status: o.status,
      responderAte: o.responderAte,
      prazoSuspenso: o.prazoSuspenso,
      expiraEm: o.expiraEm,
      texto: o.texto,
    );
  }

  @override
  Future<OfertaExclusividadeCliente> responderExclusividade(
    String pedidoId,
    String exclusividadeId,
    String decisao,
  ) async {
    final j = _mapa(
      await _api.post(
        '/v1/pedidos/$pedidoId/exclusividade/$exclusividadeId/responder',
        corpo: {'decisao': decisao},
      ),
    );
    final r = RespostaExclusividadeApi.deJson(j);
    return OfertaExclusividadeCliente(
      id: r.id,
      pedidoId: r.pedidoId,
      status: r.status,
      expiraEm: r.expiraEm,
      outrosOrcamentosContinuamVisiveis: r.outrosOrcamentosContinuamVisiveis,
    );
  }

  @override
  Future<DadosDoPedido> editar(
    String pedidoId, {
    String? descricao,
    int? faixaMinCentavos,
    int? faixaMaxCentavos,
    String? cep,
    String? logradouro,
    String? numero,
    String? bairro,
    String? complemento,
  }) async {
    final cepLimpo = cep?.replaceAll(RegExp(r'\D'), '');
    final corpo = <String, Object?>{
      if (descricao != null) 'descricao': descricao,
      if (faixaMinCentavos != null) 'faixa_preco_min_centavos': faixaMinCentavos,
      if (faixaMaxCentavos != null) 'faixa_preco_max_centavos': faixaMaxCentavos,
      if (logradouro != null && logradouro.trim().isNotEmpty)
        'endereco': {
          if (cepLimpo != null && cepLimpo.length == 8) 'cep': cepLimpo,
          'logradouro': logradouro.trim(),
          if (numero != null && numero.trim().isNotEmpty) 'numero': numero.trim(),
          if (bairro != null && bairro.trim().isNotEmpty) 'bairro': bairro.trim(),
          if (complemento != null && complemento.trim().isNotEmpty)
            'complemento': complemento.trim(),
        },
    };
    return _dadosDeJson(_mapa(await _api.patch('/v1/pedidos/$pedidoId', corpo: corpo)));
  }

  Future<SaldoPedidoApi> _saldo(String id) async =>
      SaldoPedidoApi.deJson(_mapa(await _api.get('/v1/pedidos/$id/saldo')));

  /// `GET /v1/pedidos/{id}/fotos`: URLs assinadas e curtas das fotos do serviço. "antes" é a foto
  /// de chegada (ou "antes"), "depois" a foto final (ou "depois"). Falha de rede = sem fotos.
  Future<Map<String, String>> _fotosDoServico(String pedidoId) async {
    final porFinalidade = <String, String>{};
    try {
      for (final f in _lista(await _api.get('/v1/pedidos/$pedidoId/fotos'))) {
        final url = f['url'];
        if (url is! String) continue;
        switch (f['finalidade']) {
          case 'checkin' || 'antes':
            porFinalidade.putIfAbsent('antes', () => url);
          case 'checkout' || 'depois':
            porFinalidade['depois'] = url;
        }
      }
    } catch (_) {}
    return porFinalidade;
  }

  /// Nome do profissional do pedido (`GET /v1/profissionais/{id}`). Sem nome, "o profissional":
  /// as frases das telas funcionam com os dois (início de frase ganha maiúscula).
  Future<String> _nomeDoProfissional(PedidoApi pedido) async {
    final id = pedido.profissionalId;
    if (id == null) return 'o profissional';
    try {
      final nome = (_mapa(await _api.get('/v1/profissionais/$id'))['nome'] as String?)?.trim();
      return (nome == null || nome.isEmpty) ? 'o profissional' : nome;
    } catch (_) {
      return 'o profissional';
    }
  }

  @override
  Future<PedidosDoCliente> listar() async {
    final pedidos = [
      for (final j in _lista(await _api.get('/v1/pedidos', consulta: const {'como': 'cliente'})))
        PedidoApi.deJson(j)
    ];
    return PedidosDoCliente(
      emAndamento: [
        for (final p in pedidos)
          if (!_estadosFinalizados.contains(p.estado)) _resumo(p),
      ],
      finalizados: [
        for (final p in pedidos)
          if (_estadosFinalizados.contains(p.estado)) _resumo(p),
      ],
    );
  }

  PedidoResumo _resumo(PedidoApi p) {
    final (texto, tipo) = switch (p.estado) {
      'aberto' => (p.textoAberto, TipoStatus.info),
      'reservado' => ('Reservado (48h)', TipoStatus.sucesso),
      'orcamento_aceito' => ('Aguardando pagamento', TipoStatus.alerta),
      'pago_e_retido' => ('Pagamento confirmado · a agendar', TipoStatus.info),
      'agendado' => ('Agendado', TipoStatus.info),
      'em_andamento' => ('Em execução · pagamento retido', TipoStatus.info),
      'em_confirmacao' => ('Em execução · aguardando sua confirmação', TipoStatus.info),
      'concluido' => ('Finalizado', TipoStatus.sucesso),
      'cancelado' => ('Cancelado', TipoStatus.alerta),
      'em_disputa' => ('Disputa aberta · valor congelado', TipoStatus.alerta),
      'retrabalho' => ('Retrabalho em andamento', TipoStatus.info),
      _ => (p.estadoNome, TipoStatus.info),
    };
    return PedidoResumo(
      id: p.id,
      estadoApi: p.estado,
      profissionalNome: p.profissionalNome ?? '',
      remoto: p.remoto,
      urgente: p.urgente,
      categoria: (p.categoriaNome ?? '').trim().isEmpty ? null : p.categoriaNome!.trim(),
      abertoEm: p.abertoEm,
      descricao: (p.descricao ?? '').trim().isEmpty ? null : p.descricao!.trim(),
      titulo: p.rotulo,
      subtitulo: p.rotulo == 'Pedido ${p.numero}'
          ? 'Aberto em ${_dia(p.abertoEm)}'
          : 'Pedido ${p.numero} · aberto em ${_dia(p.abertoEm)}',
      statusTexto: texto,
      statusTipo: tipo,
    );
  }

  @override
  Future<String> criar(RascunhoPedido rascunho) async {
    final categoriaId = rascunho.categoriaId;
    final cidadeId = rascunho.cidadeId;
    if (categoriaId == null || cidadeId == null) {
      throw const ErroTrato(TipoErro.recusado, 'Escolha a categoria e a cidade do serviço.');
    }
    // Termos 14.12: criar o pedido não lê a localização; vale o endereço digitado.
    final corpo = <String, dynamic>{
      'categoria_id': categoriaId,
      if (rascunho.itemIds.isNotEmpty) 'item_ids': rascunho.itemIds,
      'cidade_id': cidadeId,
      if (rascunho.endereco != null && rascunho.modalidade == Modalidade.presencial)
        'bairro': rascunho.endereco!.bairro.trim()
      else if (rascunho.bairro != null && rascunho.bairro!.isNotEmpty)
        'bairro': rascunho.bairro,
      'modalidade': rascunho.modalidade.codigo,
      // Presencial leva o endereço completo (o profissional só o vê depois de contratado).
      if (rascunho.modalidade == Modalidade.presencial && rascunho.endereco != null)
        'endereco': rascunho.endereco!.paraJson(),
      if (rascunho.prazoDesejado != null)
        'prazo_desejado': rascunho.prazoDesejado!.toIso8601String().substring(0, 10),
      'titulo': rascunho.servicos.isNotEmpty ? rascunho.servicos.join(', ') : 'Pedido de serviço',
      'descricao': rascunho.descricao.trim().isNotEmpty
          ? rascunho.descricao.trim()
          : 'Serviço solicitado pelo cliente',
      'faixa_preco_min_centavos': rascunho.faixa.minimoCentavos,
      'faixa_preco_max_centavos': rascunho.faixa.maximoCentavos,
      'urgente': rascunho.urgente,
      if ((rascunho.profissionalConvidadoId ?? '').trim().isNotEmpty)
        'profissional_convidado_id': rascunho.profissionalConvidadoId!.trim(),
      'respostas': [
        for (final e in rascunho.respostas.entries) {'pergunta_id': e.key, 'resposta': e.value},
        if (rascunho.servicos.isNotEmpty)
          {'pergunta_id': 'servicos', 'resposta': rascunho.servicos.join(', ')},
        if (rascunho.quantidade > 0)
          {'pergunta_id': 'quantidade', 'resposta': rascunho.quantidade.toString()},
        if (rascunho.voltagem.isNotEmpty)
          {'pergunta_id': 'voltagem', 'resposta': rascunho.voltagem},
        if (rascunho.prazo.isNotEmpty) {'pergunta_id': 'prazo', 'resposta': rascunho.prazo},
      ],
    };
    // Só ASCII: a chave vai num cabeçalho HTTP e o nome do serviço tem acento ("Orçamento geral").
    final chaveIdemp =
        'pedido-${DateTime.now().millisecondsSinceEpoch}-${rascunho.servicos.join('|').hashCode.abs()}-${rascunho.descricao.hashCode.abs()}';
    final criado = PedidoApi.deJson(
      _mapa(await _api.post('/v1/pedidos', corpo: corpo, chaveIdempotencia: chaveIdemp)),
    );
    final up = upload;
    if (up != null && rascunho.fotos.isNotEmpty) {
      await Future.wait(
        rascunho.fotos.map((ref) async {
          try {
            final bytes = obterBytesImagem(ref);
            if (bytes != null && bytes.isNotEmpty) {
              final cap = ArquivoCapturado(
                bytes: bytes,
                sha256: crypto.sha256.convert(bytes).toString(),
                capturadaEm: DateTime.now().toUtc(),
              );
              await up.enviar(cap, FinalidadeArquivo.fotoPedido, pedidoId: criado.id);
            } else if (temArquivoImagem(ref)) {
              final caminho = obterCaminhoImagem(ref) ?? ref;
              final f = File(caminho);
              if (f.existsSync()) {
                final b = await f.readAsBytes();
                final cap = ArquivoCapturado(
                  bytes: b,
                  sha256: crypto.sha256.convert(b).toString(),
                  capturadaEm: DateTime.now().toUtc(),
                );
                await up.enviar(cap, FinalidadeArquivo.fotoPedido, pedidoId: criado.id);
              }
            }
          } catch (_) {
            // Erro no upload de foto secundária não impede a criação do pedido
          }
        }),
      );
    }
    return criado.id;
  }

  @override
  Future<PedidoEmExecucao> acompanhar(String pedidoId) async {
    // Em paralelo: pedido, eventos, saldo, aditivos e notas de materiais.
    final ((pedido, eventosBrutos), (saldo, (aditivosBruto, notasBruto))) = await emParalelo2(
      emParalelo2(
        _pedido(pedidoId),
        _api.get('/v1/pedidos/$pedidoId/eventos'),
      ),
      emParalelo2(
        _saldo(pedidoId).then<SaldoPedidoApi?>((v) => v).catchError((Object _) => null),
        emParalelo2(
          _api
              .get('/v1/contratos/$pedidoId/aditivos')
              .then<Object?>((v) => v)
              .catchError((Object _) => null),
          _api
              .get('/v1/contratos/$pedidoId/notas-material')
              .then<Object?>((v) => v)
              .catchError((Object _) => null),
        ),
      ),
    );
    final eventos = [
      for (final j in _lista(eventosBrutos)) EventoApi.deJson(j),
    ];
    // Etapas da linha do tempo (índice = posição). O check-in cobre "Chegou" e "Em execução".
    const etapaDaAcao = {
      'aceitar_orcamento': 0,
      'confirmar_agenda': 1,
      'fazer_check_in': 3,
      'fazer_check_out': 4,
      'confirmar_conclusao': 5,
    };
    const etapaDoEstado = {
      'orcamento_aceito': 0,
      'pago_e_retido': 0,
      'agendado': 1,
      'em_andamento': 3,
      'em_confirmacao': 4,
      'concluido': 6,
    };
    const titulos = [
      'Contratado',
      'Visita marcada',
      'Chegou',
      'Em execução',
      'Aguardando sua confirmação',
      'Finalizado',
    ];
    final etapaMapeada = etapaDoEstado[pedido.estado];
    final quando = <int, DateTime>{};
    for (final e in eventos) {
      final etapa = etapaDaAcao[e.acao];
      if (etapa != null) quando[etapa] = e.em.toLocal();
    }
    final checkIn = quando[3];
    if (checkIn != null) quando[2] = checkIn;
    var maiorRegistrada = -1;
    for (final k in quando.keys) {
      if (k > maiorRegistrada) maiorRegistrada = k;
    }
    final etapas = [
      for (var i = 0; i < titulos.length; i++)
        EtapaLinhaDoTempo(
          titulo: pedido.remoto && i == 1 ? 'Início combinado' : titulos[i],
          detalhe: quando[i] != null ? '${_dia(quando[i]!)} · ${_hora(quando[i]!)}' : '',
          estado: etapaMapeada != null
              ? (i < etapaMapeada
                  ? EstadoEtapa.feita
                  : i == etapaMapeada
                      ? EstadoEtapa.atual
                      : EstadoEtapa.futura)
              : pedido.estado == 'cancelado'
                  ? (quando.containsKey(i) ? EstadoEtapa.feita : EstadoEtapa.futura)
                  : quando.containsKey(5)
                      ? EstadoEtapa.feita
                      : (i < maiorRegistrada
                          ? EstadoEtapa.feita
                          : i == maiorRegistrada
                              ? EstadoEtapa.atual
                              : EstadoEtapa.futura),
        ),
    ];
    // Remoto não tem chegada: a etapa "Chegou" não aparece.
    if (pedido.remoto) etapas.removeAt(2);
    final fimConfirmacao = quando[4];
    final horasPrazo = ConfigPublica.atual.prazoConfirmacaoHoras;
    String? prazoConfirmacao;
    if (pedido.estado == 'em_confirmacao' && pedido.checkOutSemCodigo) {
      // Termos 5.7: sem o código não há confirmação tácita.
      prazoConfirmacao = textoEncerradoSemCodigo;
    } else if (pedido.estado == 'em_confirmacao' && fimConfirmacao != null && horasPrazo > 0) {
      final limite = fimConfirmacao.add(Duration(hours: horasPrazo));
      prazoConfirmacao = 'Você tem ${ConfigPublica.horas(horasPrazo)} para confirmar, '
          'até ${_dia(limite)} · ${_hora(limite)}. '
          'Se você não responder, o serviço é confirmado e o pagamento é liberado ao profissional.';
    }
    // Descrição do pedido (quando há categoria) e endereço (para compartilhar/SOS em execução).
    String? descricaoPedido;
    String? enderecoResumo;
    final categoria = pedido.categoriaNome?.trim() ?? '';
    final precisaEndereco = !pedido.remoto && pedido.estado == 'em_andamento';
    if (categoria.isNotEmpty || precisaEndereco) {
      try {
        final d = _mapa(await _api.get('/v1/pedidos/$pedidoId/dados'));
        if (categoria.isNotEmpty) {
          final texto = (d['descricao'] as String?)?.trim() ?? '';
          if (texto.isNotEmpty) descricaoPedido = texto;
        }
        if (precisaEndereco) {
          enderecoResumo = _dadosDeJson(d, categoriaNome: categoria).enderecoCompleto;
        }
      } on Object {
        descricaoPedido = null;
      }
    }
    Aditivo? aditivoPendente;
    Aditivo? aditivoAprovado;
    final aditivos = <ItemResumoAditivo>[];
    var aditivosPagos = 0;
    if (aditivosBruto is List) {
      for (final a in _lista(aditivosBruto)) {
        final estado = (a['estado'] as String?) ?? 'proposto';
        final valor = (a['valor_centavos'] as num?)?.toInt() ?? 0;
        final desc = (a['descricao'] as String?) ?? '';
        // Termos 6.8: acabada a execução, o que não foi pago não vale mais.
        final semValor = aditivoSemValor(estado, pedido.estado);
        if (estado == 'proposto' && !semValor && aditivoPendente == null) {
          aditivoPendente = Aditivo(
            titulo: 'Aditivo proposto',
            valorCentavos: valor,
            descricao: desc,
          );
        } else if (estado == 'aprovado' && !semValor && aditivoAprovado == null) {
          aditivoAprovado = Aditivo(
            titulo: 'Aditivo',
            valorCentavos: valor,
            descricao: desc,
            estado: EstadoAditivo.aprovado,
          );
        }
        if (estado == 'pago') aditivosPagos += valor;
        aditivos.add(
          ItemResumoAditivo(
            id: (a['id'] as String?) ?? '',
            descricao: desc,
            valorCentavos: valor,
            estado: semValor ? 'sem_valor' : estado,
            estadoTexto: switch (estado) {
              _ when semValor => 'Não vale mais',
              'aprovado' => 'Aguardando pagamento',
              'pago' => 'Pago',
              'recusado' => 'Recusado',
              _ => 'Aguardando aprovação',
            },
          ),
        );
      }
    }
    final notas = <ItemResumoNota>[];
    var totalNotas = 0;
    if (notasBruto is List) {
      final notasLista = _lista(notasBruto)
        ..sort((a, b) =>
            ((a['enviada_em'] as String?) ?? '').compareTo((b['enviada_em'] as String?) ?? ''));
      for (var i = 0; i < notasLista.length; i++) {
        final n = notasLista[i];
        final valor = (n['total_centavos'] as num?)?.toInt() ?? 0;
        totalNotas += valor;
        final itens = [
          for (final item in (n['itens'] as List? ?? const []))
            if (item is Map && item['descricao'] is String) (item['descricao'] as String).trim(),
        ].where((s) => s.isNotEmpty).toList();
        final enviadaRaw = n['enviada_em'] as String?;
        notas.add(
          ItemResumoNota(
            numero: i + 1,
            totalCentavos: valor,
            itensResumo: itens.join(', '),
            enviadaEm: enviadaRaw == null ? DateTime.now() : DateTime.parse(enviadaRaw).toLocal(),
          ),
        );
      }
    }
    int? orcamentoCentavos;
    int? totalAtualizadoCentavos;
    if (saldo != null && (saldo.clientePagouCentavos > 0 || saldo.reembolsadoCentavos > 0)) {
      // Com reembolso, o contratado continua o mesmo: vale o que o servidor manda.
      final base = saldo.valorContratadoCentavos ??
          (saldo.clientePagouCentavos >= aditivosPagos
              ? saldo.clientePagouCentavos - aditivosPagos
              : saldo.clientePagouCentavos);
      orcamentoCentavos = base;
      totalAtualizadoCentavos = base + aditivosPagos;
    }
    final prazoAvaliacao = pedido.estado == 'concluido' && !pedido.jaAvaliou
        ? await _prazoDaAvaliacao(pedidoId)
        : PrazoAvaliacao.desconhecido;
    return PedidoEmExecucao(
      prazoAvaliacao: prazoAvaliacao,
      numero: pedido.numero,
      titulo: switch (pedido.estado) {
        'aberto' => pedido.textoAberto,
        'reservado' => 'Aguardando orçamentos',
        'orcamento_aceito' => 'Aguardando o pagamento',
        'pago_e_retido' => 'Pagamento confirmado',
        'agendado' => pedido.remoto ? 'Início combinado' : 'Visita marcada',
        'em_andamento' => 'Serviço em execução',
        'em_confirmacao' => 'Confirme o serviço',
        'concluido' => 'Serviço finalizado',
        'em_disputa' => 'Reclamação em análise',
        'retrabalho' => 'Retrabalho em andamento',
        'cancelado' => 'Pedido cancelado',
        _ => 'Seu pedido',
      },
      podeVerConclusao: const {'em_confirmacao', 'concluido'}.contains(pedido.estado),
      pagamentoConfirmado: pedido.pagamentoConfirmado,
      estadoApi: pedido.estado,
      substituiPedidoId: pedido.substituiPedidoId,
      canceladoPorProfissional: pedido.estado == 'cancelado' &&
          eventos.any(
            (e) =>
                e.acao == 'registrar_ausencia' ||
                (e.acao == 'cancelar' && e.atorPapel == 'profissional'),
          ),
      remoto: pedido.remoto,
      categoriaNome: categoria.isEmpty ? null : categoria,
      descricao: descricaoPedido,
      jaAvaliou: pedido.jaAvaliou,
      urgente: pedido.urgente,
      profissionalNome: pedido.profissionalNome,
      profissionalId: pedido.profissionalId,
      enderecoResumo: enderecoResumo,
      visita: pedido.janelaRotulo,
      prazoConfirmacao: prazoConfirmacao,
      etapas: etapas,
      aditivo: aditivoPendente ?? aditivoAprovado,
      aditivos: aditivos,
      notas: notas,
      orcamentoCentavos: orcamentoCentavos,
      totalAtualizadoCentavos: totalAtualizadoCentavos,
      reembolsadoCentavos: saldo?.reembolsadoCentavos ?? 0,
      totalNotasCentavos: notas.isEmpty ? null : totalNotas,
      fotos: const [],
      // O código de conclusão é o que o cliente passa ao profissional para encerrar o serviço.
      // Só dispensa código quando o servidor marca `remoto_sem_codigo: true` no pedido.
      codigoConclusao: pedido.estado == 'em_andamento' &&
              !pedido.remotoSemCodigo &&
              (pedido.codigoConclusao ?? '').isNotEmpty
          ? pedido.codigoConclusao
          : null,
      // O código de início só serve até o profissional chegar (e não aparece em disputa ou remoto sem código).
      codigoInicio: const {'em_andamento', 'em_confirmacao', 'concluido', 'em_disputa'}
                  .contains(pedido.estado) ||
              pedido.remotoSemCodigo
          ? null
          : pedido.codigoInicio,
      entregaRemota: pedido.entregaRemota,
    );
  }

  @override
  Future<String> substituir(String pedidoId) async {
    final j = _mapa(await _api.post('/v1/pedidos/$pedidoId/substituir'));
    return j['id'] as String;
  }

  /// Sem resposta ou servidor antigo: sem prazo conhecido (a tela fica como antes).
  Future<PrazoAvaliacao> _prazoDaAvaliacao(String pedidoId) async {
    try {
      return PrazoAvaliacao.deJson(_mapa(await _api.get('/v1/pedidos/$pedidoId/avaliacao')));
    } on Object {
      return PrazoAvaliacao.desconhecido;
    }
  }

  @override
  Future<ResumoConclusao> conclusao(String pedidoId) async {
    final (pedido, saldo, fotos) =
        await emParalelo3(_pedido(pedidoId), _saldo(pedidoId), _fotosDoServico(pedidoId));
    // Aditivos já pagos: saem do total para a linha "Orçamento" mostrar só o combinado.
    var aditivosPagos = 0;
    try {
      for (final a in _lista(await _api.get('/v1/contratos/$pedidoId/aditivos'))) {
        if (a['estado'] == 'pago') aditivosPagos += (a['valor_centavos'] as num).toInt();
      }
    } on ErroTrato {
      aditivosPagos = 0;
    }
    if (aditivosPagos > saldo.clientePagouCentavos) aditivosPagos = 0;
    // Quem decide se ainda há o que confirmar é a API.
    final podeConfirmar = pedido.acoesPermitidas.contains('confirmar_conclusao');
    // Prazo e garantia só enfeitam a tela: se faltar dado, a linha simplesmente não aparece.
    // Em consulta (nada a confirmar) eles nem são buscados.
    String? prazoConfirmacao;
    String? garantiaTexto;
    if (podeConfirmar) {
      try {
        // Termos 5.7: sem o código não há confirmação tácita nem prazo para ela.
        if (pedido.checkOutSemCodigo) throw const FormatException('sem prazo');
        final horas = ConfigPublica.atual.prazoConfirmacaoHoras;
        final eventos = [
          for (final j in _lista(await _api.get('/v1/pedidos/$pedidoId/eventos')))
            EventoApi.deJson(j)
        ];
        final fim = eventos
            .where((e) => e.acao == 'fazer_check_out')
            .map((e) => e.em)
            .fold<DateTime?>(null, (a, b) => a == null || b.isAfter(a) ? b : a);
        if (fim != null && horas > 0) {
          final limite = fim.toLocal().add(Duration(hours: horas));
          prazoConfirmacao = 'Você tem ${ConfigPublica.horas(horas)} para confirmar, '
              'até ${_dia(limite)} · ${_hora(limite)}. '
              'Se você não responder, o serviço é confirmado e o pagamento é liberado ao profissional.';
        }
      } on Object {
        prazoConfirmacao = null;
      }
      try {
        final g = _mapa(await _api.get('/v1/contratos/$pedidoId/garantia'));
        final dias = (g['dias'] as num?)?.toInt() ?? 0;
        if (dias > 0) {
          garantiaTexto = 'Garantia de ${ConfigPublica.dias(dias)} a partir da sua confirmação.';
        }
      } on Object {
        garantiaTexto = null;
      }
    }
    return ResumoConclusao(
      podeConfirmar: podeConfirmar,
      podeRelatarProblema: pedido.acoesPermitidas.contains('abrir_disputa'),
      concluido: pedido.estado == 'concluido',
      remoto: pedido.remoto,
      prazoConfirmacao: prazoConfirmacao,
      garantiaTexto: garantiaTexto,
      numeroPedido: pedido.numero,
      nomeProfissional: await _nomeDoProfissional(pedido),
      fotoAntes: fotos['antes'],
      fotoDepois: fotos['depois'],
      fotosCarregadas: true,
      legendaFotoAntes: 'Antes',
      legendaFotoDepois: 'Depois',
      orcamentoCentavos:
          saldo.valorContratadoCentavos ?? saldo.clientePagouCentavos - aditivosPagos,
      aditivoCentavos: aditivosPagos,
      reembolsadoCentavos: saldo.reembolsadoCentavos,
      totalPagoCentavos: saldo.pagoCentavos ??
          (saldo.valorContratadoCentavos == null ? null : saldo.clientePagouCentavos),
      codigo: podeConfirmar ? pedido.codigoConclusao ?? '' : '',
      avisoLiberacao: ConfigPublica.atual.textoLiberacao,
      checkOutSemCodigo: pedido.checkOutSemCodigo,
    );
  }

  // --- Conta bloqueada: só as rotas que o servidor abre ao cliente do pedido contratado ------

  @override
  List<MotivoDoRelato> get motivosDoRelato => [
        for (var i = 0; i < _motivosDisputa.length && i < textos.motivos.length; i++)
          (codigo: _motivosDisputa[i], texto: textos.motivos[i]),
      ];

  @override
  List<String> get solucoesDoRelato => textos.solucoes;

  @override
  Future<List<PedidoDeContaBloqueada>> pedidosContratados() async {
    try {
      final j = await _api.get('/v1/pedidos', consulta: const {'como': 'cliente'});
      return [
        for (final i in _lista(j))
          if (PedidoDeContaBloqueada.deJson(i) case final p?) p,
      ];
    } on ErroTrato catch (e) {
      if (e.codigoHttp == 403) return const [];
      rethrow;
    }
  }

  @override
  Future<PedidoDeContaBloqueada> pedidoContratado(String pedidoId) async {
    final p = PedidoDeContaBloqueada.deJson(await _api.get('/v1/pedidos/$pedidoId'));
    if (p == null) throw ErroTrato.servidor;
    return p;
  }

  @override
  Future<void> confirmarPedidoContratado(String pedidoId) async {
    await _api.post('/v1/pedidos/$pedidoId/acoes/confirmar_conclusao');
  }

  @override
  Future<void> relatarPedidoContratado(
    String pedidoId, {
    required String motivo,
    required String descricao,
    List<String> fotos = const [],
    String? resultadoEsperado,
  }) async {
    final enviadas = fotos.isEmpty
        ? null
        : await enviarFotosLocais(
            upload,
            fotos,
            FinalidadeArquivo.evidenciaDisputa,
            pedidoId: pedidoId,
          );
    await _abrirDisputa(
      pedidoId,
      {
        'motivo': motivo,
        'descricao': descricao,
        if (enviadas != null) 'fotos': enviadas,
      },
      resultadoEsperado,
    );
  }

  /// Termos 8.4: `resultado_esperado` na abertura. Servidor antigo recusa campo desconhecido
  /// (422 sem código, nada é gravado): tenta uma vez sem ele; a escolha segue no relato.
  Future<void> _abrirDisputa(String pedidoId, Map<String, Object?> corpo, String? esperado) async {
    final rota = '/v1/pedidos/$pedidoId/disputa';
    if (esperado == null) {
      await _api.post(rota, corpo: corpo);
      return;
    }
    try {
      await _api.post(rota, corpo: {...corpo, 'resultado_esperado': esperado});
    } on ErroTrato catch (e) {
      if (e.codigoHttp != 422 || e.codigo != null) rethrow;
      await _api.post(rota, corpo: corpo);
    }
  }

  @override
  Future<RelatoDoPedido?> relatoDoPedidoContratado(String pedidoId) async {
    final Map<String, dynamic> j;
    try {
      j = _mapa(await _api.get('/v1/pedidos/$pedidoId/disputa'));
    } on ErroTrato catch (e) {
      if (e.codigoHttp == 404) return null;
      rethrow;
    }
    final codigo = '${j['motivo'] ?? ''}';
    final indice = _motivosDisputa.indexOf(codigo);
    final (:descricao, :pedido) = separarRelato(j['descricao'], j['resultado_esperado']);
    return RelatoDoPedido(
      resultadoEsperado: pedido,
      motivo: indice < 0 || indice >= textos.motivos.length ? 'Problema' : textos.motivos[indice],
      descricao: descricao.isEmpty ? null : descricao,
      abertoEm: DateTime.tryParse('${j['aberta_em']}'),
      respostaAte: DateTime.tryParse('${j['resposta_ate']}'),
      decisaoAte: DateTime.tryParse('${j['decisao_ate']}'),
    );
  }

  @override
  Future<void> confirmarConclusao(String pedidoId) async {
    await _api.post('/v1/pedidos/$pedidoId/acoes/confirmar_conclusao', corpo: <String, Object?>{});
  }

  @override
  Future<DadosRelatoProblema> dadosRelato(String pedidoId) async {
    final (pedido, saldo) = await emParalelo2(_pedido(pedidoId), _saldo(pedidoId));
    return DadosRelatoProblema(
      casoEmAnalise: pedido.estado == 'em_disputa',
      titulo: pedido.rotulo,
      valorCongeladoCentavos: saldo.retidoCentavos + saldo.aLiberarCentavos,
      motivos: textos.motivos,
      solucoes: textos.solucoes,
      prazoRespostaHoras: textos.prazoRespostaHoras,
      nomeProfissional: await _nomeDoProfissional(pedido),
    );
  }

  @override
  Future<void> relatarProblema(String pedidoId, EnvioRelato relato) async {
    final indice = textos.motivos.indexOf(relato.motivo);
    final fotos = await enviarFotosLocais(
      upload,
      relato.fotos,
      FinalidadeArquivo.evidenciaDisputa,
      pedidoId: pedidoId,
    );
    final escolha = textos.solucoes.indexOf(relato.solucao);
    await _abrirDisputa(
      pedidoId,
      {
        'motivo': _motivosDisputa[indice < 0 ? 0 : indice],
        'descricao': '${relato.descricao}\n\n$marcaSolucaoPreferida ${relato.solucao}',
        'fotos': fotos,
      },
      escolha >= 0 && escolha < codigosResultadoEsperado.length
          ? codigosResultadoEsperado[escolha]
          : null,
    );
  }

  /// `POST /v1/contratos/{id}/avaliacao`. A nota geral é a média das notas dadas por critério
  /// (arredondada, de 1 a 5). Gorjeta não tem rota: em vez de sumir em silêncio, recusa.
  @override
  Future<int> avaliar(String pedidoId, EnvioAvaliacao avaliacao) async {
    if (avaliacao.gorjetaCentavos > 0) {
      throw const ErroTrato(
        TipoErro.recusado,
        'A gorjeta ainda não está disponível. Envie a avaliação sem gorjeta.',
      );
    }
    final dadas = [
      for (final n in avaliacao.notas)
        if (n > 0) n
    ];
    if (dadas.isEmpty) {
      throw const ErroTrato(TipoErro.recusado, 'Dê uma nota de 1 a 5 antes de enviar.');
    }
    final mediaBruta = dadas.reduce((a, b) => a + b) / dadas.length;
    final notaGeral = mediaBruta.round().clamp(1, 5);
    final notaDecimal = (mediaBruta * 100).round() / 100.0;
    final enviarDecimal =
        notaDecimal >= 1.0 && notaDecimal <= 5.0 && (notaDecimal - notaGeral).abs() <= 0.5;
    final criterios = <String, int>{};
    const chavesCriterios = [
      'pontualidade',
      'qualidade',
      'limpeza',
      'comunicacao',
      'preco_justo',
    ];
    for (var i = 0; i < avaliacao.notas.length && i < chavesCriterios.length; i++) {
      final n = avaliacao.notas[i];
      if (n > 0) criterios[chavesCriterios[i]] = n.clamp(1, 5);
    }
    final comentario = avaliacao.comentario.trim();
    final resposta = await _api.post(
      '/v1/contratos/$pedidoId/avaliacao',
      corpo: {
        'nota_geral': notaGeral,
        if (enviarDecimal) 'nota_decimal': notaDecimal,
        if (criterios.isNotEmpty) 'criterios': criterios,
        if (comentario.isNotEmpty) 'comentario': comentario,
        if (avaliacao.etiquetas.isNotEmpty) 'etiquetas': avaliacao.etiquetas,
      },
    );
    if (resposta is Map && resposta['moedas_ganhas'] is int) {
      return resposta['moedas_ganhas'] as int;
    }
    return 0;
  }

  @override
  Future<DadosAvaliacao> dadosAvaliacao(String pedidoId) async {
    final (saldo, pedido) = await emParalelo2(_saldo(pedidoId), _pedido(pedidoId));
    var bonusDisponivel = false;
    var bonusMoedas = 0;
    var jaAvaliou = pedido.jaAvaliou;
    var prazo = PrazoAvaliacao.desconhecido;
    try {
      final info = _mapa(await _api.get('/v1/pedidos/$pedidoId/avaliacao'));
      bonusDisponivel = info['bonus_disponivel'] == true;
      bonusMoedas = (info['bonus_moedas'] as num?)?.toInt() ?? 0;
      if (info['ja_avaliou'] == true) jaAvaliou = true;
      prazo = PrazoAvaliacao.deJson(info);
    } on Object {
      // Fallback seguro: servidor antigo ou erro transitório não promete bônus.
    }
    return DadosAvaliacao(
      nomeProfissional: await _nomeDoProfissional(pedido),
      valorLiberadoCentavos: saldo.pagoCentavos ?? saldo.clientePagouCentavos,
      criterios: textos.criterios,
      gorjetasCentavos: textos.gorjetas,
      // Sem rota de gorjeta no servidor: a tela não oferece o que não dá para pagar.
      gorjetaDisponivel: false,
      profissionalId: pedido.profissionalId,
      bonusDisponivel: bonusDisponivel,
      bonusMoedas: bonusMoedas,
      bonusValidadeDias: prazo.bonusValidadeDias,
      jaAvaliou: jaAvaliou,
      avaliarAte: prazo.ate,
      prazoEncerrado: prazo.encerrado,
    );
  }

  /// `GET /v1/contratos/{id}/garantia`. Os dias e as datas são do backend; aqui só se mostra
  /// quanto falta até `fim_em`.
  @override
  Future<DadosGarantia> garantia(String pedidoId) async {
    final j = _mapa(await _api.get('/v1/contratos/$pedidoId/garantia'));
    if (j['iniciada'] != true) {
      throw const ErroTrato(
        TipoErro.recusado,
        'A garantia começa quando o serviço for concluído.',
      );
    }
    final fim = DateTime.parse(j['fim_em'] as String);
    final falta = fim.toLocal().difference(DateTime.now()).inDays;
    final fotos = await _fotosDoServico(pedidoId);
    return DadosGarantia(
      fotoAntes: fotos['antes'],
      fotoDepois: fotos['depois'],
      titulo: 'Garantia do pedido ${PedidoApi.numeroDe(pedidoId)}',
      diasTotal: (j['dias'] as int?) ?? 0,
      diasRestantes: falta < 0 ? 0 : falta,
      fimEm: fim.toLocal(),
      cobre: textos.garantiaCobre,
      naoCobre: textos.garantiaNaoCobre,
      prazoAtendimentoDias: textos.prazoAtendimentoRetrabalhoDias,
    );
  }

  /// O contrato: pedido (`/v1/pedidos/{id}`), o que foi descrito (`/dados`), o saldo do ledger,
  /// os aditivos e o nome de quem contratou (`/v1/me`). Falha numa parte só esconde a parte.
  @override
  Future<DadosContrato> contrato(String pedidoId) async {
    final pedido = await _pedido(pedidoId);
    Map<String, dynamic> dados = const {};
    try {
      dados = _mapa(await _api.get('/v1/pedidos/$pedidoId/dados'));
    } on ErroTrato {
      dados = const {};
    }
    int? pago;
    try {
      final s = await _saldo(pedidoId);
      pago = pedido.pagamentoConfirmado ? s.pagoCentavos ?? s.clientePagouCentavos : null;
    } on ErroTrato {
      pago = null;
    }
    var aditivos = <Map<String, dynamic>>[];
    try {
      aditivos = _lista(await _api.get('/v1/contratos/$pedidoId/aditivos'));
    } on ErroTrato {
      aditivos = [];
    }
    String? cliente;
    try {
      final eu = _mapa(await _api.get('/v1/me'));
      final nome = ((eu['nome'] as String?) ?? '').trim();
      cliente = nome.isEmpty ? null : nome;
    } on ErroTrato {
      cliente = null;
    }
    final remoto = dados['modalidade'] == 'remoto' || pedido.remoto;
    final endereco =
        dados.isEmpty ? null : RepositorioPedidosApi.dadosDeJson(dados).enderecoCompleto;
    String situacao(String? e) => switch (e) {
          'proposto' => 'aguardando sua aprovação',
          'aprovado' => 'aprovado, aguardando pagamento',
          'pago' => 'pago',
          'recusado' => 'recusado',
          _ => e ?? '',
        };
    final aceite = pedido.contratadoEm?.toLocal();
    return DadosContrato(
      numeroPedido: pedido.numero,
      titulo: pedido.rotulo,
      descricao: ((dados['descricao'] as String?) ?? '').trim(),
      local: remoto
          ? 'Atendimento remoto'
          : (endereco == null || endereco.isEmpty ? 'Endereço não informado' : endereco),
      cliente: cliente,
      contratadoEm: aceite == null
          ? null
          : '${_doisDigitos(aceite.day)}/${_doisDigitos(aceite.month)}/${aceite.year}',
      visita: pedido.janelaRotulo,
      respostas: [
        if (lerItensDoPedido(dados) case final itens when itens.isNotEmpty)
          LinhaContrato('Subcategorias', itens.join(', ')),
        if (lerExigeRegistro(dados)) const LinhaContrato('Atenção', avisoExigeRegistro),
        for (final r in _lista(dados['respostas'] ?? const []))
          LinhaContrato('${r['pergunta']}', textoDaResposta(r['resposta'])),
      ],
      pagoCentavos: pago,
      aditivos: [
        for (final a in aditivos)
          LinhaContrato(
            '${a['descricao'] ?? 'Aditivo'} · ${situacao(a['estado'] as String?)}',
            formatarReais((a['valor_centavos'] as num?)?.toInt() ?? 0),
          ),
      ],
      prazoRetrabalhoDias: ConfigPublica.atual.prazoRetrabalhoDias,
    );
  }

  /// `POST /v1/pedidos/{id}/acoes/cancelar` `{prova: {motivo}}`.
  @override
  Future<List<EstornoDoPedido>> estornosDoPedido(String pedidoId) async {
    try {
      return [
        for (final j in _lista(await _api.get('/v1/pedidos/$pedidoId/cobrancas')))
          if (EstornoDoPedido.deJson(j) case final e?) e,
      ];
    } on ErroTrato catch (e) {
      // Servidor antigo sem a rota, ou que ainda a nega à conta bloqueada: nada a mostrar.
      if (e.tipo == TipoErro.naoEncontrado ||
          e.tipo == TipoErro.indisponivel ||
          e.codigo == 'conta_bloqueada') {
        return const [];
      }
      rethrow;
    }
  }

  @override
  Future<List<Reagendamento>> reagendamentos(String pedidoId) async {
    final itens = _lista(await _api.get('/v1/pedidos/$pedidoId/reagendamentos'));
    return [
      for (final j in itens)
        if (Reagendamento.deJson(j) case final r?) r,
    ];
  }

  @override
  Future<void> proporReagendamento(
    String pedidoId, {
    required DateTime inicio,
    required DateTime fim,
    String? motivo,
  }) async {
    await proporReagendamentoComAviso(pedidoId, inicio: inicio, fim: fim, motivo: motivo);
  }

  @override
  Future<String?> proporReagendamentoComAviso(
    String pedidoId, {
    required DateTime inicio,
    required DateTime fim,
    String? motivo,
  }) async {
    final resposta = await _api.post(
      '/v1/pedidos/$pedidoId/reagendamentos',
      corpo: {
        'nova_janela_inicio': inicio.toUtc().toIso8601String(),
        'nova_janela_fim': fim.toUtc().toIso8601String(),
        if (motivo != null && motivo.trim().isNotEmpty) 'motivo': motivo.trim(),
      },
    );
    return Reagendamento.deJson(resposta)?.avisoPrazo;
  }

  @override
  Future<void> aceitarReagendamento(String pedidoId, String reagendamentoId) async {
    await _api.post('/v1/pedidos/$pedidoId/reagendamentos/$reagendamentoId/aceitar');
  }

  @override
  Future<void> recusarReagendamento(String pedidoId, String reagendamentoId) async {
    await _api.post('/v1/pedidos/$pedidoId/reagendamentos/$reagendamentoId/recusar');
  }

  @override
  Future<List<int>> baixarReciboPdf(String pedidoId) =>
      _api.getBytes('/v1/pedidos/$pedidoId/recibo.pdf');

  @override
  Future<ContratacaoDoPedido?> contratacao(String pedidoId) async {
    try {
      return ContratacaoDoPedido.deJson(await _api.get('/v1/pedidos/$pedidoId/contratacao'));
    } on ErroTrato catch (e) {
      // 409: pagamento ainda não confirmado. 404/503: servidor sem a função.
      if (const {403, 404, 409, 503}.contains(e.codigoHttp)) return null;
      rethrow;
    }
  }

  // Caminho fixo, e não o link da resposta: o token só vai para a API do Trato.
  @override
  Future<List<int>> baixarDocumentoContratacao(String pedidoId, DocumentoContratacao documento) =>
      _api.getBytes('/v1/pedidos/$pedidoId/contratacao/${documento.arquivo}.pdf');

  @override
  Future<SituacaoExclusividadeCliente?> situacaoExclusividadeCliente(String pedidoId) async {
    try {
      return SituacaoExclusividadeCliente.deJson(
        _mapa(await _api.get('/v1/pedidos/$pedidoId/exclusividade-cliente')),
      );
    } on ErroTrato catch (e) {
      if (e.codigoHttp == 404 || e.codigoHttp == 503) return null;
      rethrow;
    }
  }

  @override
  Future<void> pedirExclusividadeCliente(
    String pedidoId,
    EscolhaExclusividade escolha,
    String chaveIdempotencia,
  ) async {
    await _api.post(
      '/v1/pedidos/$pedidoId/exclusividade-cliente',
      corpo: {
        if (escolha.orcamentoId != null) 'orcamento_id': escolha.orcamentoId,
        if (escolha.profissionalId != null) 'profissional_id': escolha.profissionalId,
        'chave_idempotencia': chaveIdempotencia,
      },
    );
  }

  @override
  Future<CasoAusencia?> casoDeAusencia(String pedidoId) => _lerAusencia(_api, pedidoId);

  @override
  Future<CasoAusencia> justificarAusencia(
    String pedidoId,
    String texto,
    List<String> fotos,
  ) async {
    final anexos = await enviarFotosLocais(
      upload,
      fotos,
      FinalidadeArquivo.evidenciaDisputa,
      pedidoId: pedidoId,
    );
    return CasoAusencia.deJson(
      _mapa(await _api.post(
        '/v1/pedidos/$pedidoId/ausencia/justificativa',
        corpo: {'texto': texto.trim(), 'anexos': anexos},
      )),
    );
  }

  @override
  Future<List<AnexoAusencia>?> anexosDaAusencia(String pedidoId) async {
    try {
      return [
        for (final j in _lista(await _api.get('/v1/pedidos/$pedidoId/ausencia/anexos')))
          AnexoAusencia.deJson(j),
      ];
    } on ErroTrato catch (e) {
      if (e.codigoHttp == 404 || e.codigoHttp == 503) return null;
      rethrow;
    }
  }

  @override
  Future<CasoAusencia> contestarAusencia(
    String pedidoId,
    String texto,
    List<String> fotos,
  ) async {
    final anexos = await enviarFotosLocais(
      upload,
      fotos,
      FinalidadeArquivo.evidenciaDisputa,
      pedidoId: pedidoId,
    );
    try {
      return CasoAusencia.deJson(
        _mapa(await _api.post(
          '/v1/pedidos/$pedidoId/ausencia/contestacao',
          corpo: {'texto': texto.trim(), 'anexos': anexos},
        )),
      );
    } on ErroTrato catch (e) {
      if (e.codigoHttp != 404 && e.codigoHttp != 503) rethrow;
      throw const ErroTrato(
        TipoErro.recusado,
        'A contestação pelo app está indisponível. Fale com o suporte.',
      );
    }
  }

  @override
  Future<SituacaoDesistencia?> situacaoDesistencia(String pedidoId) async {
    try {
      return SituacaoDesistencia.deJson(
        _mapa(await _api
            .get('/v1/pedidos/$pedidoId/desistencia')
            .timeout(const Duration(seconds: 6))),
      );
    } on ErroTrato catch (e) {
      if (e.codigoHttp == 404) return null; // servidor sem a rota
      rethrow;
    }
  }

  @override
  Future<RegistroDesistencia> desistir(String pedidoId, String motivo) async {
    final limpo = motivo.trim();
    return RegistroDesistencia.deJson(
      _mapa(await _api.post(
        '/v1/pedidos/$pedidoId/desistir',
        corpo: {if (limpo.isNotEmpty) 'motivo': limpo},
      )),
    );
  }

  @override
  Future<void> cancelar(String pedidoId, String motivo) async {
    await _api.post(
      '/v1/pedidos/$pedidoId/acoes/cancelar',
      corpo: {
        'prova': {'motivo': motivo},
      },
    );
  }

  @override
  Future<void> pedirRetrabalho(
    String pedidoId,
    String descricao, {
    List<String> fotos = const [],
  }) async {
    final enviadas = await enviarFotosLocais(
      upload,
      fotos,
      FinalidadeArquivo.retrabalho,
      pedidoId: pedidoId,
    );
    await _api.post(
      '/v1/pedidos/$pedidoId/retrabalho',
      corpo: {'descricao': descricao, 'fotos': enviadas},
    );
  }
}

class RepositorioOrcamentosApi implements RepositorioOrcamentos {
  RepositorioOrcamentosApi(this._api);

  final ClienteApi _api;

  /// `POST /v1/pedidos/{id}/orcamentos/{orc}/recusar` -> `{"orcamento_id", "pedido_id", "status": "recusado"}`.
  @override
  Future<void> recusar(String pedidoId, String orcamentoId) async {
    await _api.post('/v1/pedidos/$pedidoId/orcamentos/$orcamentoId/recusar');
  }

  /// `POST /v1/pedidos/{id}/orcamentos/{orc}/contraproposta` `{valor_centavos, prazo_execucao_dias?, mensagem?}`.
  @override
  Future<void> contraproporValor(
    String pedidoId,
    String orcamentoId,
    int valorCentavos, {
    int? prazoExecucaoDias,
    String? mensagem,
  }) async {
    await _api.post(
      '/v1/pedidos/$pedidoId/orcamentos/$orcamentoId/contraproposta',
      corpo: {
        'valor_centavos': valorCentavos,
        if (prazoExecucaoDias != null) 'prazo_execucao_dias': prazoExecucaoDias,
        if (mensagem != null && mensagem.trim().isNotEmpty) 'mensagem': mensagem.trim(),
      },
    );
  }

  /// `POST .../contraproposta/aceitar` `{valor_centavos, prazo_execucao_dias?}`: nova versão do orçamento.
  @override
  Future<void> aceitarContraproposta(
    String pedidoId,
    String orcamentoId,
    int valorCentavos, {
    int? prazoExecucaoDias,
  }) async {
    await _api.post(
      '/v1/pedidos/$pedidoId/orcamentos/$orcamentoId/contraproposta/aceitar',
      corpo: {
        'valor_centavos': valorCentavos,
        if (prazoExecucaoDias != null) 'prazo_execucao_dias': prazoExecucaoDias,
      },
    );
  }

  /// `POST /v1/pedidos/{id}/orcamentos/{orc}/propor` `{valor_centavos, prazo_execucao_dias?, mensagem?}`.
  @override
  Future<void> proporNovaCondicao(
    String pedidoId,
    String orcamentoId,
    int valorCentavos, {
    int? prazoExecucaoDias,
    String? mensagem,
  }) async {
    await _api.post(
      '/v1/pedidos/$pedidoId/orcamentos/$orcamentoId/propor',
      corpo: {
        'valor_centavos': valorCentavos,
        if (prazoExecucaoDias != null) 'prazo_execucao_dias': prazoExecucaoDias,
        if (mensagem != null && mensagem.trim().isNotEmpty) 'mensagem': mensagem.trim(),
      },
    );
  }

  /// `GET /v1/pedidos/{id}/orcamentos` (do mais barato ao mais caro) e, para cada um,
  /// `GET /v1/orcamentos/{id}` (itens, validade, fora do escopo). Falha no detalhe de um
  /// orçamento não derruba a lista: ele só aparece sem detalhe.
  @override
  Future<OrcamentosDoPedido> listar(String pedidoId) async {
    final (pedidoBruto, orcamentosBrutos) = await emParalelo2(
      _api.get('/v1/pedidos/$pedidoId'),
      _api.get('/v1/pedidos/$pedidoId/orcamentos'),
    );
    final pedido = PedidoApi.deJson(_mapa(pedidoBruto));
    final brutos = _lista(orcamentosBrutos);
    final detalhes = await Future.wait([
      for (final j in brutos) _detalhe(j['id'] as String),
    ]);
    return OrcamentosDoPedido(
      pedido: ResumoPedido(
        numero: PedidoApi.numeroDe(pedido.id).substring(1),
        titulo: pedido.rotulo,
        recebidos: brutos.length,
        // O limite e a janela vêm da configuração (`limite_orcamentos_por_pedido` e
        // `validade_pedido_horas`); o tempo restante só enquanto o pedido está aberto.
        limite: brutos.length > ConfigPublica.atual.limiteOrcamentos
            ? brutos.length
            : ConfigPublica.atual.limiteOrcamentos,
        tempoRestante: pedido.estado == 'aberto'
            ? _tempoRestante(
                pedido.abertoEm.add(Duration(hours: ConfigPublica.atual.validadePedidoHoras)),
              )
            : '',
      ),
      orcamentos: [
        for (var i = 0; i < brutos.length; i++) _orcamento(brutos[i], detalhes[i]),
      ],
    );
  }

  Future<DetalheOrcamento?> _detalhe(String id) async {
    try {
      final j = _mapa(await _api.get('/v1/orcamentos/$id'));
      final itens = [
        for (final i in (j['itens'] as List? ?? const []).cast<Map<String, dynamic>>())
          // Item de hora com valor zero é só a informação das horas (numa contraproposta aceita,
          // o preço já está no valor combinado): vai no bloco de horas, não numa linha de R$ 0,00.
          if (!(const {'horas', 'deslocamento'}.contains(i['tipo']) && i['total_centavos'] == 0))
            ItemOrcamento(
              descricao: i['descricao'] as String,
              centavos: i['total_centavos'] as int,
              // O backend manda a quantidade como texto decimal ("45.00").
              quantidade: double.tryParse('${i['quantidade']}'),
              unitarioCentavos: (i['valor_unitario_centavos'] as num?)?.toInt(),
              porHora: const {'horas', 'deslocamento'}.contains(i['tipo']),
            ),
      ];
      final validade = j['validade_ate'] as String?;
      final garantia = j['garantia_dias'] as int?;
      final prazo = j['prazo_execucao_dias'] as int?;
      return DetalheOrcamento(
        validoAte: validade == null ? '' : _dia(DateTime.parse(validade).toLocal()),
        venceEm: validade == null ? null : DateTime.tryParse(validade),
        itens: itens,
        notaMaterial: _sinalMaterial(j['sinal_material_centavos'] as int?),
        totalHoras: _horasTexto(j['total_horas']),
        horasDeslocamento: _horasTexto(j['horas_deslocamento']),
        horasTrabalhadas: _horasTexto(j['horas_trabalhadas']),
        agendaTitulo: prazo == null ? '' : 'Prazo de execução',
        agendaDetalhe: prazo == null ? '' : '$prazo ${prazo == 1 ? 'dia' : 'dias'}',
        garantiaTitulo: garantia == null ? '' : 'Garantia',
        garantiaDetalhe: garantia == null ? '' : '$garantia dias',
        foraDoEscopo: (j['fora_do_escopo'] as String?) ?? '',
        cancelamento: '',
        tiposDosItens: [
          for (final i in (j['itens'] as List? ?? const []))
            if (i is Map && i['tipo'] is String) i['tipo'] as String,
        ],
      );
    } on ErroTrato catch (erro) {
      if (erro.tipo == TipoErro.sessaoExpirada) rethrow;
      return null;
    }
  }

  /// "5.5" -> "5,5 h"; "3" -> "3 h"; nulo -> "".
  static String _horasTexto(Object? bruto) {
    final horas = double.tryParse('${bruto ?? ''}');
    if (horas == null || horas <= 0) return '';
    return Dinheiro.formatarHoras((horas * 10).round());
  }

  String _sinalMaterial(int? centavos) =>
      centavos == null || centavos == 0 ? '' : 'Sinal de material: ${Dinheiro.formatar(centavos)}';

  Orcamento _orcamento(Map<String, dynamic> j, DetalheOrcamento? detalhe) {
    final nome = (j['profissional_nome'] as String?) ?? 'Profissional';
    final enviado = j['enviado_em'] as String?;
    final enviadoEm = enviado == null ? DateTime.now() : DateTime.parse(enviado);
    final garantia = j['garantia_dias'] as int?;
    final nota = (j['profissional_nota'] as num?)?.toDouble();
    final servicos = (j['profissional_servicos_concluidos'] as num?)?.toInt();
    final contagem = ContagemAvaliacoes.deJson(j, chaveTotal: 'profissional_avaliacoes_total');
    final novo = contagem?.novoNoTrato ?? false;
    return Orcamento(
      contagem: contagem,
      id: j['id'] as String,
      profissional: nome,
      iniciais: _iniciais(nome),
      verificacao: seloDeVerificacao(j['profissional_nivel_verificacao'] as String?),
      totalCentavos: j['valor_centavos'] as int,
      nota: novo ? 0 : nota ?? 0,
      notaResumo:
          novo || nota == null ? semAvaliacoes : nota.toStringAsFixed(1).replaceAll('.', ','),
      servicosResumo: '${servicos ?? 0}',
      servicosConcluidos: servicos ?? 0,
      quando: _quandoRelativo(enviadoEm),
      inicio: enviadoEm,
      garantia: garantia == null ? '' : '$garantia dias',
      observacao: (j['observacoes'] as String?) ?? '',
      detalhe: detalhe,
      aceito: j['aceito'] == true,
      profissionalId: j['profissional_id'] as String?,
    );
  }

  @override
  Future<void> aceitar(String pedidoId, String orcamentoId) async {
    await _api.post(
      '/v1/pedidos/$pedidoId/acoes/aceitar_orcamento',
      corpo: {
        'prova': {'orcamento_id': orcamentoId},
      },
    );
  }
}

/// Pagamento. O app só pede a cobrança e consulta; "pago" é só o que o backend diz, depois do
/// webhook assinado do provedor (D13).
class RepositorioPagamentoApi implements RepositorioPagamento {
  RepositorioPagamentoApi(this._api);

  final ClienteApi _api;

  DadosPagamento _dadosDeMapa(String pedidoId, Map<String, dynamic> j) {
    final valor = j['valor_centavos'] as int?;
    if (valor == null) {
      throw const ErroTrato(
        TipoErro.recusado,
        'Este pedido ainda não tem um valor a pagar. Volte ao pedido e peça um orçamento novo.',
      );
    }
    final meios = [for (final m in (j['meios_disponiveis'] as List? ?? const [])) m as String];
    return DadosPagamento(
      subtitulo: 'Pedido ${PedidoApi.numeroDe(pedidoId)}',
      validadeAte: DateTime.tryParse('${j['validade_ate'] ?? ''}')?.toLocal(),
      pagoOuEmConfirmacao:
          j['pagamento_confirmado'] == true || j['estado'] == 'aguardando_confirmacao',
      pixExpiraEm: lerDataIso(j['pix_expira_em']),
      pixValidadeMinutos: (j['pix_validade_minutos'] as num?)?.toInt(),
      estornoStatus: (j['estorno_status'] as String?)?.trim().isEmpty == true
          ? null
          : j['estorno_status'] as String?,
      estornoPrazoEstimado: (j['estorno_prazo_estimado'] as String?)?.trim().isEmpty == true
          ? null
          : j['estorno_prazo_estimado'] as String?,
      valorAgoraCentavos: (j['total_a_pagar_centavos'] as num?)?.toInt() ?? valor,
      descontoCentavos: (j['desconto_centavos'] as num?)?.toInt() ?? 0,
      descontoCupomCentavos: (j['desconto_cupom_centavos'] as num?)?.toInt(),
      cupomCodigo: j['cupom_codigo'] as String?,
      moedasSaldo: (j['moedas_saldo'] as num?)?.toInt() ?? 0,
      moedasUsadas: (j['moedas_usadas'] as num?)?.toInt() ?? 0,
      moedasDescontoCentavos: (j['moedas_desconto_centavos'] as num?)?.toInt() ?? 0,
      moedaValorCentavos: (j['valor_moeda_centavos'] as num?)?.toInt(),
      descontoPossivelCentavos: (j['desconto_possivel_centavos'] as num?)?.toInt(),
      descontoVoltaEm: lerDataIso(j['desconto_volta_em']),
      descontoDisponivel: j['desconto_disponivel'] != false, // ausente (backend antigo) = true
      descontoIndisponivelMotivo:
          MotivoDescontoIndisponivel.deTexto(j['desconto_indisponivel_motivo']),
      parcelamento: [
        for (final o in (j['opcoes_parcelamento'] as List? ?? const []))
          _lerOpcaoParcelamento(o as Map),
      ],
      opcoes: [
        // `pix_disponivel: false` (campo opcional) esconde o Pix; ausente = como antes.
        if (meios.contains('pix') && j['pix_disponivel'] != false)
          const OpcaoPagamento(
            metodo: MetodoPagamento.pix,
            titulo: 'Pix',
            descricao: 'Você copia o código e paga no app do seu banco.',
          ),
        if (meios.contains('cartao'))
          const OpcaoPagamento(
            metodo: MetodoPagamento.cartao,
            titulo: 'Cartão',
            descricao: 'Pagamento seguro processado no app.',
          ),
      ],
    );
  }

  static OpcaoParcelamento _lerOpcaoParcelamento(Map o) {
    final valoresBrutos = o['valores_parcelas_centavos'];
    final valoresParcelas = valoresBrutos is List
        ? [
            for (final v in valoresBrutos)
              if (v is num) v.toInt(),
          ]
        : const <int>[];
    final ultimaBruta = o['ultima_parcela_centavos'];
    final ultima = ultimaBruta is num
        ? ultimaBruta.toInt()
        : (valoresParcelas.isNotEmpty ? valoresParcelas.last : null);
    final custoBps = o['custo_total_bps'];
    final diferenca = o['diferenca_a_vista_centavos'];
    final semJuros = o['sem_juros'];
    final jurosMensal = o['juros_mensal_bps'];
    return OpcaoParcelamento(
      parcelas: (o['parcelas'] as num).toInt(),
      custoCentavos: (o['custo_centavos'] as num).toInt(),
      totalCentavos: (o['total_centavos'] as num).toInt(),
      valorParcelaCentavos: (o['valor_parcela_centavos'] as num).toInt(),
      valoresParcelasCentavos: valoresParcelas,
      ultimaParcelaCentavos: ultima,
      custoTotalBps: custoBps is num ? custoBps.toInt() : null,
      diferencaAVistaCentavos: diferenca is num ? diferenca.toInt() : null,
      semJuros: semJuros is bool ? semJuros : null,
      jurosMensalBps: jurosMensal is num ? jurosMensal.toInt() : null,
    );
  }

  /// `GET /v1/pedidos/{id}/pagamento`: valor do contrato e meios disponíveis (`pix`, `cartao`).
  @override
  Future<DadosPagamento> dados(String pedidoId) async {
    final mapa = _mapa(await _api.get('/v1/pedidos/$pedidoId/pagamento'));
    var cpfCadastrado = true;
    try {
      final me = _mapa(await _api.get('/v1/me'));
      if (me.containsKey('cpf_cadastrado')) {
        cpfCadastrado = me['cpf_cadastrado'] != false;
      }
    } on Object {
      cpfCadastrado = true;
    }
    final dados = _dadosDeMapa(pedidoId, mapa);
    int? teto;
    int? usado;
    if (dados.moedasSaldo > 0) {
      try {
        // Limite de uso, para mostrar antes de usar os Tratinhos.
        final m = _mapa(await _api.get('/v1/me/moedas'));
        teto = (m['teto_desconto_mes_centavos'] as num?)?.toInt();
        usado = (m['desconto_usado_mes_centavos'] as num?)?.toInt();
      } on Object {
        // Sem o limite, a tela diz que não foi informado; o pagamento segue.
      }
    }
    return dados.copiarCom(
      cpfCadastrado: cpfCadastrado,
      tetoDescontoMesCentavos: teto,
      descontoUsadoMesCentavos: usado,
    );
  }

  @override
  Future<void> cadastrarCpf(String cpf, String nascimentoIso) async {
    await _api.post(
      '/v1/me/cpf',
      corpo: {
        'cpf': cpf.replaceAll(RegExp(r'\D'), ''),
        'data_nascimento': nascimentoIso,
      },
    );
  }

  @override
  Future<DadosPagamento> recalcular(
    String pedidoId, {
    String? cupom,
    bool usarMoedas = false,
  }) async {
    final limpo = (cupom ?? '').trim();
    return _dadosDeMapa(
      pedidoId,
      _mapa(await _api.get(
        '/v1/pedidos/$pedidoId/pagamento',
        consulta: {
          if (limpo.isNotEmpty) 'cupom': limpo,
          if (usarMoedas) 'usar_moedas': 'true',
        },
      )),
    );
  }

  /// `POST /v1/contratos/{id}/cupom` `{codigo}`: valida e calcula desconto no servidor.
  @override
  Future<DadosPagamento> aplicarCupom(String pedidoId, String codigo) async {
    final limpo = codigo.trim();
    if (limpo.isEmpty) {
      return dados(pedidoId);
    }
    final j = _mapa(
      await _api.post('/v1/contratos/$pedidoId/cupom', corpo: {'codigo': limpo}),
    );
    return _dadosDeMapa(pedidoId, j);
  }

  /// `POST /v1/contratos/{id}/cobranca` `{meio, parcelas, cupom}`. Repetir devolve a mesma cobrança pendente.
  /// O segredo do cartão (`instrucao`) nunca vai para a tela.
  @override
  Future<Cobranca> criarCobranca(
    String pedidoId,
    MetodoPagamento metodo, {
    int parcelas = 1,
    String? cupom,
    bool usarMoedas = false,
    bool execucaoImediata = false,
  }) async {
    final meio = metodo == MetodoPagamento.pix ? 'pix' : 'cartao';
    final cupomLimpo = (cupom ?? '').trim();
    final sufixoParcela = metodo == MetodoPagamento.cartao && parcelas > 1 ? '-${parcelas}x' : '';
    final sufixoCupom =
        (cupomLimpo.isEmpty ? '' : '-${cupomLimpo.toUpperCase()}') + (usarMoedas ? '-moedas' : '');
    final j = _mapa(
      await _api.post(
        '/v1/contratos/$pedidoId/cobranca',
        corpo: {
          'meio': meio,
          if (metodo == MetodoPagamento.cartao && parcelas > 1) 'parcelas': parcelas,
          if (cupomLimpo.isNotEmpty) 'cupom': cupomLimpo,
          if (usarMoedas) 'usar_moedas': true,
          // Termos 7.3: só vai quando o cliente marcou (servidor antigo recusa campo extra).
          if (execucaoImediata) 'consentimento_execucao_imediata': true,
        },
        chaveIdempotencia: 'cobranca-$pedidoId-$meio$sufixoParcela$sufixoCupom'
            '${execucaoImediata ? '-execucao' : ''}',
      ),
    );
    return Cobranca(
      id: j['cobranca_id'] as String,
      pixCopiaECola: j['tipo_instrucao'] == 'pix_copia_e_cola' ? j['instrucao'] as String? : null,
      segredoCartao:
          j['tipo_instrucao'] == 'cartao_segredo_do_cliente' ? j['instrucao'] as String? : null,
      clienteCartaoId: j['cliente_externo_id'] as String?,
      chaveEfemera: j['chave_efemera'] as String?,
      pixExpiraEm: lerDataIso(j['pix_expira_em']),
      pixValidadeMinutos: (j['pix_validade_minutos'] as num?)?.toInt(),
      estornoStatus: (j['estorno_status'] as String?)?.trim().isEmpty == true
          ? null
          : j['estorno_status'] as String?,
      estornoPrazoEstimado: (j['estorno_prazo_estimado'] as String?)?.trim().isEmpty == true
          ? null
          : j['estorno_prazo_estimado'] as String?,
    );
  }

  /// `GET /v1/contratos/{id}/pagamento`. Só `pago: true` vira [StatusPagamento.pago].
  @override
  Future<StatusPagamento> status(String pedidoId) async {
    final Map<String, dynamic> j;
    try {
      j = _mapa(await _api.get('/v1/contratos/$pedidoId/pagamento'));
    } on ErroTrato catch (e) {
      // Sem contrato (pagamento expirado: o pedido voltou a ficar aberto).
      if (e.codigoHttp == 404) return StatusPagamento.semContrato;
      rethrow;
    }
    if (j['pago'] == true) return StatusPagamento.pago;
    final estado = j['estado_pagamento'] as String?;
    if (estado == 'devolvida') return StatusPagamento.devolvido;
    if (estado == 'falhou' || estado == 'cancelada') return StatusPagamento.falhou;
    return StatusPagamento.aguardando;
  }
}

/// `GET/POST /v1/pedidos/{id}/mensagens`. Telefone e e-mail já saem mascarados do backend.
class RepositorioChatApi implements RepositorioChat {
  RepositorioChatApi(this._api, {this.textos = const TextosPadraoTelas(), this.upload});

  @override
  Future<ResumoPerfilCliente?> perfilClienteDoPedido(String pedidoId) async {
    final j = _mapa(await _api.get('/v1/pedidos/$pedidoId/perfil-cliente'));
    final nome = (j['nome'] as String?)?.trim() ?? '';
    return ResumoPerfilCliente(
      nome: nome.isEmpty ? 'Cliente' : nome,
      notaMedia: j['nota_media'] is num ? (j['nota_media'] as num).toDouble() : null,
      totalAvaliacoes: (j['total_avaliacoes'] as num?)?.toInt() ?? 0,
      servicosConcluidos: (j['servicos_concluidos'] as num?)?.toInt() ?? 0,
      membroDesde: j['membro_desde'] is String ? (j['membro_desde'] as String).trim() : null,
    );
  }

  final ClienteApi _api;
  final TextosPadraoTelas textos;

  /// Sobe a foto do chat. Sem ele (testes, demonstração), a referência segue como veio.
  final ServicoUpload? upload;

  /// A mensagem de foto leva `[Foto:<id da mídia>]`; a imagem abre por URL assinada curta.
  static final _marcadorFoto = RegExp(r'^\[Foto:([0-9a-fA-F-]{16,40})\]$');

  /// URL curta da foto por mídia (vale 4 min; a do backend expira em 5).
  final Map<String, (DateTime, String?)> _urlsDeFotos = {};

  Future<String?> _urlDaFoto(String pedidoId, String midiaId) async {
    final guardada = _urlsDeFotos[midiaId];
    if (guardada != null && DateTime.now().difference(guardada.$1).inMinutes < 4) {
      return guardada.$2;
    }
    String? url;
    try {
      url = _mapa(await _api.get('/v1/pedidos/$pedidoId/anexos-chat/$midiaId'))['url'] as String?;
    } on Object {
      url = null; // sem rede ou sem a foto: a conversa abre, a imagem fica como "Foto"
    }
    if (url != null) _urlsDeFotos[midiaId] = (DateTime.now(), url);
    return url;
  }

  static bool ehMensagemFoto(String texto) {
    final t = texto.trim();
    return t.startsWith('[Foto') ||
        t.startsWith('midia://') ||
        t.startsWith('arq-') ||
        t.startsWith('up-') ||
        ehUrlImagem(t) ||
        temArquivoImagem(t);
  }

  static MensagemChat _mensagem(Map<String, dynamic> m) {
    final bruto = (m['texto'] as String?) ?? '';
    final (contra, semContra) = ContrapropostaChat.ler(bruto);
    final (agenda, texto) = contra == null ? PropostaAgendaChat.ler(semContra) : (null, semContra);
    return MensagemChat(
      id: (m['id'] as num?)?.toInt(),
      tipo: contra == null && agenda == null && ehMensagemFoto(bruto)
          ? TipoMensagem.foto
          : TipoMensagem.texto,
      hora: _hora(DateTime.parse(m['enviada_em'] as String).toLocal()),
      texto: texto,
      minha: m['minha'] == true,
      lida: m['lida_em'] != null,
      recebida: m['entregue_em'] != null || m['lida_em'] != null,
      contraproposta: contra,
      propostaAgenda: agenda,
    );
  }

  @override
  Future<void> proporAgenda(
    String pedidoId,
    DateTime inicio,
    DateTime fim, {
    String justificativa = '',
  }) async {
    await _api.post(
      '/v1/pedidos/$pedidoId/agenda/propor',
      corpo: {
        'janela': {
          'inicio': inicio.toUtc().toIso8601String(),
          'fim': fim.toUtc().toIso8601String(),
        },
        if (justificativa.trim().isNotEmpty) 'justificativa': justificativa.trim(),
      },
    );
  }

  @override
  Future<void> aceitarAgenda(
    String pedidoId, {
    int? mensagemId,
    DateTime? inicio,
    DateTime? fim,
  }) async {
    await _api.post(
      '/v1/pedidos/$pedidoId/agenda/aceitar',
      corpo: {
        if (mensagemId != null) 'mensagem_id': mensagemId,
        if (inicio != null && fim != null)
          'janela': {
            'inicio': inicio.toUtc().toIso8601String(),
            'fim': fim.toUtc().toIso8601String(),
          },
      },
    );
  }

  static String _iniciaisDe(String nome) {
    final partes = nome.split(RegExp(r'\s+')).where((p) => p.isNotEmpty).toList();
    if (partes.isEmpty) return '#';
    final primeira = partes.first[0].toUpperCase();
    return partes.length == 1 ? primeira : '$primeira${partes.last[0].toUpperCase()}';
  }

  Map<String, String>? _consulta(String? profissionalId) =>
      profissionalId == null || profissionalId.isEmpty ? null : {'profissional_id': profissionalId};

  @override
  Future<ConversaPedido> conversa(String pedidoId, {String? profissionalId}) async {
    final numero = PedidoApi.numeroDe(pedidoId);
    final ((mensagens, orcamentos), (pedidoObj, interlocutor)) = await emParalelo2(
      emParalelo2(
        _api
            .get('/v1/pedidos/$pedidoId/mensagens', consulta: _consulta(profissionalId))
            .then(_lista),
        _api
            .get('/v1/pedidos/$pedidoId/orcamentos')
            .then(_lista)
            .catchError((Object _) => const <Map<String, dynamic>>[]),
      ),
      emParalelo2(
        _api
            .get('/v1/pedidos/$pedidoId')
            .then<PedidoApi?>((b) => PedidoApi.deJson(_mapa(b)))
            .catchError((Object e) {
          if (e is ErroTrato && e.tipo != TipoErro.naoEncontrado) throw e;
          return null;
        }),
        _api
            .get('/v1/pedidos/$pedidoId/interlocutor', consulta: _consulta(profissionalId))
            .then<Map<String, dynamic>?>((b) => _mapa(b))
            .catchError((Object _) => null),
      ),
    );
    // Para profissional ainda não contratado, `GET /v1/pedidos/{id}` devolve 404 (só libera
    // participantes), enquanto `/mensagens` libera pedidos abertos/reservados. Buscamos o detalhe
    // aberto para recuperar categoria e modalidade, mantendo `estadoApi: 'aberto'` para o roteiro.
    Map<String, dynamic>? pedidoAbertoDetalhe;
    if (pedidoObj == null) {
      pedidoAbertoDetalhe = await _api
          .get('/v1/profissional/pedidos-abertos/$pedidoId')
          .then<Map<String, dynamic>?>((b) => _mapa(b))
          .catchError((Object _) => null);
    }
    String? textoNaoVazio(Object? valor) {
      if (valor is! String) return null;
      final t = valor.trim();
      return t.isEmpty ? null : t;
    }

    final situacao = pedidoObj?.estadoNome ?? 'Pedido aberto';
    final pedidoAberto = pedidoObj == null || pedidoObj.estado == 'aberto';
    final estadoApi = pedidoObj?.estado ?? 'aberto';
    final categoriaNome = pedidoObj != null
        ? (textoNaoVazio(pedidoObj.categoriaNome) ?? textoNaoVazio(pedidoObj.titulo))
        : (textoNaoVazio(pedidoAbertoDetalhe?['categoria_nome']) ??
            textoNaoVazio(pedidoAbertoDetalhe?['titulo']));
    final remoto =
        pedidoObj != null ? pedidoObj.remoto : pedidoAbertoDetalhe?['modalidade'] == 'remoto';
    final orcamentosAtivos = {
      for (final o in orcamentos)
        if (o['id'] is String && o['aceito'] != true && pedidoAberto) o['id'] as String,
    };
    var nome = 'Pedido $numero';
    var iniciais = '#';
    String? outroId;
    if (interlocutor != null) {
      final n = ((interlocutor['nome'] as String?) ?? '').trim();
      if (n.isNotEmpty) {
        nome = n;
        iniciais = _iniciaisDe(n);
        outroId = interlocutor['id'] as String?;
      }
    }
    final meuId = ServicoAuthPadrao.atual.sessaoAtual?.id;
    final souCliente = interlocutor?['papel'] == 'cliente'
        ? false
        : (interlocutor?['papel'] == 'profissional'
            ? true
            : (pedidoObj != null && meuId != null
                ? pedidoObj.clienteId == meuId
                : ServicoAuthPadrao.atual.sessaoAtual?.ehProfissional != true));
    return ConversaPedido(
      pedidoId: pedidoId,
      estadoApi: estadoApi,
      categoriaNome: categoriaNome,
      usuarioId: outroId,
      nome: nome,
      iniciais: iniciais,
      numeroPedido: numero,
      situacao: situacao,
      mensagens: [
        for (final m in await _comFotos(pedidoId, mensagens)) _mensagem(m),
      ],
      respostasRapidas: remoto ? const [] : textos.respostasRapidas,
      remoto: remoto,
      orcamentosAtivos: orcamentosAtivos,
      pedidoAberto: pedidoAberto,
      souCliente: souCliente,
    );
  }

  /// Troca `[Foto:<id>]` pela URL da imagem (em paralelo). Sem URL, vira o texto "Foto".
  Future<List<Map<String, dynamic>>> _comFotos(
    String pedidoId,
    List<Map<String, dynamic>> brutas,
  ) async {
    return Future.wait([
      for (final m in brutas)
        () async {
          final texto = ((m['texto'] as String?) ?? '').trim();
          final achou = _marcadorFoto.firstMatch(texto);
          // Foto enviada por versão antiga do app: o texto é o CAMINHO do arquivo no celular de
          // quem mandou. Em outro aparelho não abre (e mostrar o caminho confunde).
          if (achou == null && m['minha'] != true && _ehCaminhoLocal(texto)) {
            return {...m, 'texto': '[Foto indisponível]'};
          }
          if (achou == null) return m;
          final url = await _urlDaFoto(pedidoId, achou.group(1)!);
          return {...m, 'texto': url ?? '[Foto indisponível]'};
        }(),
    ]);
  }

  @override
  Future<void> enviar(
    String pedidoId,
    String texto, {
    String? profissionalId,
    String? chaveIdempotencia,
  }) async {
    await _api.post(
      '/v1/pedidos/$pedidoId/mensagens',
      consulta: _consulta(profissionalId),
      corpo: {'texto': texto},
      chaveIdempotencia: chaveIdempotencia,
    );
  }

  @override
  Future<void> enviarFoto(String pedidoId, String referencia, {String? profissionalId}) async {
    var texto = referencia;
    final servico = upload;
    // Foto tirada agora: sobe como anexo de chat e a mensagem leva só o id. Antes, o app mandava
    // o CAMINHO do arquivo no celular de quem enviou, que não abre em outro aparelho.
    if (servico != null && _ehArquivoLocal(referencia)) {
      final bytes = await File(referencia).readAsBytes();
      final enviado = await servico.enviar(
        ArquivoCapturado(
          bytes: bytes,
          sha256: crypto.sha256.convert(bytes).toString(),
          capturadaEm: DateTime.now().toUtc(),
        ),
        FinalidadeArquivo.chat,
        pedidoId: pedidoId,
      );
      texto = '[Foto:${enviado.arquivoId}]';
    }
    await _api.post(
      '/v1/pedidos/$pedidoId/mensagens',
      consulta: _consulta(profissionalId),
      corpo: {'texto': texto},
    );
  }

  static bool _ehCaminhoLocal(String texto) =>
      RegExp(r'^(/|file://)[^\s]+\.(jpe?g|png|webp|heic)$', caseSensitive: false).hasMatch(texto);

  static bool _ehArquivoLocal(String referencia) {
    if (referencia.startsWith('[') || referencia.startsWith('http')) return false;
    try {
      return File(referencia).existsSync();
    } on Object {
      return false;
    }
  }
}

/// `GET /v1/notificacoes`. Marcar como lida, preferências e registro do token de push não
/// têm rota no backend (`docs/app-divergencias.md`).
class RepositorioNotificacoesApi implements RepositorioNotificacoes {
  RepositorioNotificacoesApi(this._api);

  final ClienteApi _api;

  @override
  Future<List<Notificacao>> listar() async {
    final itens = _lista(await _api.get('/v1/notificacoes'));
    return [
      for (final n in itens)
        Notificacao(
          id: n['id'] as String,
          titulo: n['titulo'] as String,
          texto: (n['corpo'] as String?) ?? '',
          quando: _quandoRelativo(DateTime.parse(n['criada_em'] as String)),
          lida: n['lida'] == true,
          tipo: n['tipo'] as String?,
          destinoId: _destino(n['dados']),
          tela: _textoDoDado(n['dados'], 'tela'),
          papel: _textoDoDado(n['dados'], 'papel'),
          recorrenciaId: _textoDoDado(n['dados'], 'recorrencia_id'),
          chamadoId: _textoDoDado(n['dados'], 'chamado_id'),
          compensacaoId: _textoDoDado(n['dados'], 'compensacao_id'),
          avaliacaoId: _textoDoDado(n['dados'], 'avaliacao_id'),
        ),
    ];
  }

  /// `POST /v1/notificacoes/{id}/lida`. Repetir é seguro.
  @override
  Future<void> marcarLida(String id) async {
    await _api.post('/v1/notificacoes/$id/lida');
  }

  String? _textoDoDado(Object? dados, String chave) {
    if (dados is! Map) return null;
    final v = dados[chave];
    return v is String && v.trim().isNotEmpty ? v.trim() : null;
  }

  String? _destino(Object? dados) {
    if (dados is! Map) return null;
    final id = dados['disputa_id'] ?? dados['pedido_id'];
    return id is String ? id : null;
  }

  @override
  Future<List<PreferenciaNotificacao>> carregarPreferencias() async {
    return _preferenciasDe(_mapa(await _api.get('/v1/notificacoes/preferencias')));
  }

  /// `obrigatorias` (opcional): categorias que o servidor não deixa desligar. Ausente: nulo.
  List<PreferenciaNotificacao> _preferenciasDe(Map<String, dynamic> j) {
    final cats = _mapa(j['categorias']);
    final lista = j['obrigatorias'];
    final obrigatorias = lista is List ? {for (final c in lista) '$c'} : null;
    return [
      for (final e in cats.entries)
        () {
          final canais = _mapa(e.value);
          return PreferenciaNotificacao(
            categoria: e.key,
            app: canais['app'] != false,
            push: canais['push'] != false,
            email: canais['email'] != false,
            obrigatoria: obrigatorias?.contains(e.key),
          );
        }(),
    ];
  }

  @override
  Future<List<PreferenciaNotificacao>> salvarPreferencias(
    List<PreferenciaNotificacao> itens,
  ) async {
    final payload = {
      'categorias': {
        for (final item in itens)
          item.categoria: {
            'app': item.app,
            'push': item.push,
            'email': item.email,
          },
      },
    };
    return _preferenciasDe(
      _mapa(await _api.put('/v1/notificacoes/preferencias', corpo: payload)),
    );
  }

  @override
  Future<void> registrarDispositivo(String token, String plataforma) async {
    final limpo = token.trim();
    if (limpo.length < 8) return;
    await _api.post(
      '/v1/dispositivos',
      corpo: {'token': limpo, 'plataforma': plataforma},
    );
  }

  @override
  Future<void> removerDispositivo(String token) async {
    final limpo = token.trim();
    if (limpo.length < 8) return;
    await _api.delete('/v1/dispositivos', corpo: {'token': limpo});
  }
}

/// `GET` e `PATCH /v1/me`. O primeiro `GET /v1/me` depois do login cria o usuário no backend.
class RepositorioPerfilApi
    implements RepositorioPerfil, AvaliacoesRecebidasCliente, ReativacaoConta {
  RepositorioPerfilApi(this._api, {this.upload});

  final ClienteApi _api;
  final ServicoUpload? upload;
  String? _ultimoNome;
  String? _meuId;
  Future<PerfilCliente>? _carregarEmVoo;

  /// URL curta da foto por usuário; vale 45 s (a URL do backend expira em 5). Curto de propósito:
  /// quem troca a foto aparece com a nova na lista de mensagens e no perfil quase na hora.
  final Map<String, (DateTime, Future<String?>)> _fotos = {};

  @override
  Future<List<Avaliacao>> avaliacoesRecebidas() async {
    final brutas = _lista(await _api.get('/v1/me/avaliacoes/recebidas'));
    return [
      for (final a in brutas)
        () {
          final criterios = Avaliacao.lerCriterios(a['criterios']);
          final notaBruta = a['nota_decimal'] is num ? a['nota_decimal'] : a['nota_geral'];
          final nome = ((a['cliente_nome'] as String?) ?? '').trim();
          return Avaliacao(
            id: a['id'] as String?,
            cliente: nome.isEmpty ? 'Profissional' : nome,
            servico: servicoDaAvaliacao(a),
            nota: (notaBruta is num ? notaBruta : 0).toDouble(),
            comentario: (a['comentario'] as String?) ?? '',
            detalhes: Avaliacao.formatarCriterios(criterios),
            criterios: criterios,
            etiquetas: [for (final e in (a['etiquetas'] as List? ?? const [])) '$e'],
            resposta: a['resposta'] as String?,
          );
        }(),
    ];
  }

  @override
  Future<String?> responderAvaliacao(String avaliacaoId, String resposta) async {
    final texto = resposta.trim();
    final j = _mapa(
      await _api.post('/v1/avaliacoes/$avaliacaoId/responder', corpo: {'resposta': texto}),
    );
    return (j['resposta'] as String?) ?? texto;
  }

  @override
  Future<bool> reativarConta() async {
    final j = _mapa(await _api.post('/v1/me/reativar'));
    return j['reativada'] == true || j['status'] == 'ativo';
  }

  @override
  Future<String?> fotoDe(String usuarioId) {
    final guardada = _fotos[usuarioId];
    if (guardada != null && DateTime.now().difference(guardada.$1).inSeconds < 45) {
      return guardada.$2;
    }
    final busca = () async {
      try {
        final j = _mapa(await _api.get('/v1/usuarios/$usuarioId/foto'));
        return j['url'] as String?;
      } on Object {
        return null; // sem foto, sem rede ou erro: as iniciais bastam (nunca derruba a tela)
      }
    }();
    _fotos[usuarioId] = (DateTime.now(), busca);
    return busca;
  }

  @override
  Future<void> enviarFoto(String caminhoLocal) async {
    final servico = upload;
    if (servico == null) return;
    final bytes = await File(caminhoLocal).readAsBytes();
    await servico.enviar(
      ArquivoCapturado(
        bytes: bytes,
        sha256: crypto.sha256.convert(bytes).toString(),
        capturadaEm: DateTime.now().toUtc(),
      ),
      FinalidadeArquivo.avatar,
    );
    final id = _meuId;
    if (id != null) _fotos.remove(id);
  }

  @override
  String? get nomeSalvo => _ultimoNome;

  @override
  Future<PerfilCliente> carregar() {
    final ativo = _carregarEmVoo;
    if (ativo != null) return ativo;
    final busca = _carregarDoServidor();
    _carregarEmVoo = busca;
    return busca.whenComplete(() {
      if (identical(_carregarEmVoo, busca)) _carregarEmVoo = null;
    });
  }

  Future<PerfilCliente> _carregarDoServidor() async {
    final j = _mapa(await _api.get('/v1/me'));
    final nome = (j['nome'] as String?)?.trim();
    if (nome != null && nome.isNotEmpty && nome != 'Sua conta') {
      _ultimoNome = nome;
    }
    _meuId = j['id'] as String?;
    final foto = _meuId == null ? null : await fotoDe(_meuId!);
    final nota = j['nota_publica'] as num?;
    final concluidos = j['servicos_concluidos'] as int?;
    // 12.3: só para quem tem dados de profissional; cliente sem serviços não vira "Novo".
    final contagem = concluidos == null ? null : ContagemAvaliacoes.deJson(j);
    final novo = contagem?.novoNoTrato ?? false;
    final partes = [
      if (novo)
        semAvaliacoes
      else if (nota != null)
        'Nota ${nota.toStringAsFixed(1).replaceAll('.', ',')}',
      if (concluidos != null) '$concluidos ${concluidos == 1 ? 'serviço' : 'serviços'}',
      if (contagem != null) contagem.textoAvaliacoes,
    ];
    int? moedas;
    var descontoDisponivel = true;
    MotivoDescontoIndisponivel? motivo;
    var pendentes = 0;
    DateTime? liberacao;
    DateTime? voltaEm;
    int? valorMoeda;
    DateTime? venceEm;
    int? tetoMes;
    int? usadoMes;
    var extratoMoedas = const <LancamentoTratinho>[];
    var creditosMoedas = const <CreditoPorValidade>[];
    try {
      final m = _mapa(await _api.get('/v1/me/moedas'));
      venceEm = DateTime.tryParse('${m['saldo_vence_em'] ?? ''}')?.toLocal();
      tetoMes = (m['teto_desconto_mes_centavos'] as num?)?.toInt();
      usadoMes = (m['desconto_usado_mes_centavos'] as num?)?.toInt();
      moedas = m['saldo'] as int?;
      pendentes = (m['moedas_pendentes'] as num?)?.toInt() ?? 0; // ausente = 0
      liberacao = lerDataIso(m['proxima_liberacao']);
      voltaEm = lerDataIso(m['desconto_volta_em']);
      valorMoeda = (m['valor_moeda_centavos'] as num?)?.toInt();
      descontoDisponivel = m['desconto_disponivel'] != false; // ausente = true
      motivo = MotivoDescontoIndisponivel.deTexto(m['desconto_indisponivel_motivo']);
      creditosMoedas = [
        for (final c in (m['creditos'] as List? ?? const []))
          if (c is Map && c['moedas'] is num && (c['moedas'] as num) > 0)
            CreditoPorValidade(
              moedas: (c['moedas'] as num).toInt(),
              expiraEm: DateTime.tryParse('${c['expira_em'] ?? ''}')?.toLocal(),
            ),
      ];
      extratoMoedas = [
        for (final item in (m['extrato'] as List? ?? const []))
          if (item is Map && item['quantidade'] is num)
            LancamentoTratinho(
              tipo: '${item['tipo'] ?? ''}',
              quantidade: (item['quantidade'] as num).toInt(),
              criadaEm: DateTime.tryParse('${item['criada_em'] ?? ''}')?.toLocal(),
              expiraEm: DateTime.tryParse('${item['expira_em'] ?? ''}')?.toLocal(),
            ),
      ];
    } on Object {
      moedas = null; // moedas são extra: falha aqui não derruba o perfil
    }
    return PerfilCliente(
      moedas: moedas,
      moedasDescontoDisponivel: descontoDisponivel,
      moedasDescontoMotivo: motivo,
      moedasDescontoVoltaEm: voltaEm,
      moedasPendentes: pendentes,
      moedasProximaLiberacao: liberacao,
      moedasValorCentavos: valorMoeda,
      moedasVenceEm: venceEm,
      tetoDescontoMesCentavos: tetoMes,
      descontoUsadoMesCentavos: usadoMes,
      moedasExtrato: extratoMoedas,
      moedasCreditos: creditosMoedas,
      nome: (nome == null || nome.isEmpty) ? 'Sua conta' : nome,
      iniciais: _iniciais(nome ?? ''),
      resumo: partes.join(' · '),
      fotoReferencia: foto,
      exclusaoAgendadaEm: lerDataIso(j['exclusao_agendada_em']),
      grupos: const [
        GrupoPerfil(
          titulo: 'CONTA',
          itens: [
            ItemPerfil(acao: AcaoPerfil.dadosPessoais, titulo: 'Dados pessoais'),
            ItemPerfil(acao: AcaoPerfil.enderecos, titulo: 'Endereços salvos'),
            ItemPerfil(acao: AcaoPerfil.favoritos, titulo: 'Profissionais de confiança'),
            ItemPerfil(acao: AcaoPerfil.avaliacoesRecebidas, titulo: 'Avaliações recebidas'),
            ItemPerfil(acao: AcaoPerfil.servicosRecorrentes, titulo: 'Serviços recorrentes'),
            ItemPerfil(acao: AcaoPerfil.indiqueEGanhe, titulo: 'Indique e ganhe'),
          ],
        ),
        GrupoPerfil(
          titulo: 'SEGURANÇA E AVISOS',
          itens: [
            ItemPerfil(acao: AcaoPerfil.contatosConfianca, titulo: 'Contatos de confiança'),
            ItemPerfil(acao: AcaoPerfil.notificacoes, titulo: 'Notificações'),
            ItemPerfil(acao: AcaoPerfil.usarComoProfissional, titulo: 'Usar como profissional'),
          ],
        ),
        GrupoPerfil(
          titulo: 'PRIVACIDADE E AJUDA',
          itens: [
            ItemPerfil(acao: AcaoPerfil.meusDados, titulo: 'Meus dados (LGPD)'),
            ItemPerfil(acao: AcaoPerfil.centralAjuda, titulo: 'Central de ajuda'),
            ItemPerfil(acao: AcaoPerfil.termos, titulo: 'Termos e políticas'),
          ],
        ),
      ],
    );
  }

  /// `PATCH /v1/me` `{nome}` (2 a 120 caracteres). Devolve o nome salvo.
  Future<String?> atualizarNome(String nome) async {
    final j = _mapa(await _api.patch('/v1/me', corpo: {'nome': nome}));
    return j['nome'] as String?;
  }
}

class RepositorioProfissionalApi implements RepositorioProfissional {
  RepositorioProfissionalApi(
    this._api, {
    this.captura = const CapturaIndisponivel(),
    this.capturaDoPedido,
    this.capturaFinalDoPedido,
    this.upload,
    this.fila,
    this.posicao,
    DateTime Function()? agora,
  }) : _agora = agora ?? DateTime.now;

  final DateTime Function() _agora;

  /// Onde o profissional está agora (para calcular a distância dos pedidos). Pode ser nula.
  final Future<PosicaoAtual?> Function()? posicao;

  final ClienteApi _api;
  final CapturaCheckIn captura;

  /// Câmera e GPS ligados ao pedido (a foto sobe com o `pedido_id`). Sem ele vale [captura].
  final CapturaCheckIn Function(String pedidoId)? capturaDoPedido;

  /// Igual à de cima, mas a foto sobe com a finalidade `checkout` (foto final do serviço).
  final CapturaCheckIn Function(String pedidoId)? capturaFinalDoPedido;
  final ServicoUpload? upload;
  final FilaOffline? fila;
  Future<InicioProfissional>? _inicioEmVoo;

  /// A última posição vale por este tempo: a Home atualiza a cada poucos segundos e cada pedido de
  /// localização acorda o serviço de GPS do Android (e na thread principal: travava o app, ANR).
  static const validadePosicao = Duration(minutes: 2);

  /// Depois de uma falha ou demora, não tenta de novo por este tempo.
  static const pausaAposFalhaDePosicao = Duration(minutes: 1);

  PosicaoAtual? _ultimaPosicao;
  DateTime? _posicaoLidaEm;
  DateTime? _semPosicaoAte;
  Future<PosicaoAtual?>? _posicaoEmVoo;

  /// `GET /v1/profissional/pedidos-abertos`. O backend já filtra por categoria, cidade, bairro,
  /// faixa de preço e recusas; não vêm distância, nem quantos já orçaram.
  @override
  Future<List<PedidoAberto>> pedidosAbertos(FiltroPedidosAbertos filtro) async {
    final onde = await _posicaoRapida();
    final consulta = {
      ...filtro.consulta,
      if (onde != null) 'lat': '${onde.latitude}',
      if (onde != null) 'lng': '${onde.longitude}',
    };
    final itens = _lista(await _api.get('/v1/profissional/pedidos-abertos', consulta: consulta));
    final meuId = ServicoAuthPadrao.atual.sessaoAtual?.id;
    return [
      for (final j in itens)
        if (meuId == null || j['cliente_id'] != meuId) _pedidoAberto(j),
    ];
  }

  /// A localização só serve para mostrar a distância dos pedidos (limite curto de 1,5 s para não
  /// travar a tela inicial do profissional). Reusa a última posição por [validadePosicao], nunca
  /// tem mais de um pedido de localização em andamento e, se falhar ou demorar, espera
  /// [pausaAposFalhaDePosicao]: o `timeout` só para de esperar, não cancela o GPS no aparelho.
  Future<PosicaoAtual?> _posicaoRapida() async {
    final buscar = posicao;
    if (buscar == null) return null;
    final agora = _agora();
    final lidaEm = _posicaoLidaEm;
    if (_ultimaPosicao != null && lidaEm != null && agora.difference(lidaEm) < validadePosicao) {
      return _ultimaPosicao;
    }
    final pausa = _semPosicaoAte;
    if (pausa != null && agora.isBefore(pausa)) return _ultimaPosicao;
    final emVoo = _posicaoEmVoo ??= _buscarPosicao(buscar);
    try {
      return await emVoo.timeout(const Duration(milliseconds: 1500));
    } on Object {
      // Demorou: segue sem distância agora; o pedido em andamento continua e, se terminar bem,
      // a posição fica guardada para as próximas atualizações.
      _semPosicaoAte = _agora().add(pausaAposFalhaDePosicao);
      return _ultimaPosicao;
    }
  }

  Future<PosicaoAtual?> _buscarPosicao(Future<PosicaoAtual?> Function() buscar) async {
    try {
      final p = await buscar();
      if (p != null) {
        _ultimaPosicao = p;
        _posicaoLidaEm = _agora();
        _semPosicaoAte = null;
      } else {
        _semPosicaoAte = _agora().add(pausaAposFalhaDePosicao);
      }
      return p;
    } on Object {
      _semPosicaoAte = _agora().add(pausaAposFalhaDePosicao);
      return null;
    } finally {
      _posicaoEmVoo = null;
    }
  }

  PedidoAberto _pedidoAberto(Map<String, dynamic> j) {
    final prazo = j['prazo_desejado'] as String?;
    final urgente = j['urgente'] == true;
    final textoData = prazo == null ? 'Sem data fixa' : 'Até ${_dia(DateTime.parse(prazo))}';
    return PedidoAberto(
      id: j['id'] as String,
      // `categoria_nome` (opcional) é o título; sem ele, o título de antes.
      titulo: ((j['categoria_nome'] as String?)?.trim().isNotEmpty ?? false)
          ? (j['categoria_nome'] as String).trim()
          : j['titulo'] as String,
      bairro: (j['bairro'] as String?) ?? '',
      prazo: urgente
          ? (prazo == null ? 'Urgente' : 'Urgente · até ${_dia(DateTime.parse(prazo))}')
          : textoData,
      faixaMinCentavos: j['faixa_preco_min_centavos'] as int?,
      faixaMaxCentavos: j['faixa_preco_max_centavos'] as int?,
      urgente: urgente,
      distanciaKm: (j['distancia_km'] as num?)?.toDouble(),
      latitude: (j['local_aprox_lat'] as num?)?.toDouble(),
      longitude: (j['local_aprox_lng'] as num?)?.toDouble(),
      clienteId: j['cliente_id'] as String?,
      clienteNome: j['cliente_nome'] as String?,
      modalidade: (j['modalidade'] as String?) ?? 'presencial',
      convidado: j['convidado'] == true,
      estado: (j['estado'] as String?) ?? 'aberto',
      permiteExclusividade: j['permite_exclusividade'] != false,
      categoriaId: (j['categoria_id'] as String?)?.trim().isEmpty ?? true
          ? null
          : (j['categoria_id'] as String).trim(),
    );
  }

  /// Início = nome (`/v1/me`) + pedidos abertos + próximo atendimento (`/v1/pedidos`) + carteira
  /// (`/v1/profissionais/me/saldo`), tudo em paralelo.
  @override
  Future<InicioProfissional> inicio() {
    final emVoo = _inicioEmVoo;
    if (emVoo != null) return emVoo;
    final novo = _carregarInicio();
    _inicioEmVoo = novo;
    novo.whenComplete(() {
      if (identical(_inicioEmVoo, novo)) _inicioEmVoo = null;
    }).ignore();
    return novo;
  }

  Future<InicioProfissional> _carregarInicio() async {
    unawaited(_reenviarFila());
    unawaited(ConfigPublica.garantirAtualizada(_api));
    Object? primeiroErro;
    T? tentar<T>(T? Function() ler) {
      try {
        return ler();
      } catch (e) {
        primeiroErro ??= e;
        return null;
      }
    }

    Map<String, dynamic> me = const {};
    var abertos = <PedidoAberto>[];
    var emAnalise = false;
    ProximoAtendimento? proximo;
    var contratados = <PedidoContratado>[];
    var enviados = <OrcamentoEnviado>[];
    var meusPedidos = <PedidoApi>[];
    Map<String, DadosDoPedido> enderecosMeus = const {};
    var carteira = const ResumoCarteira(retidoCentavos: 0, paraSacarCentavos: 0);
    var deuCerto = false;

    final futMe = _api.get('/v1/me').then((b) {
      me = _mapa(b);
      deuCerto = true;
    }).catchError((Object e) {
      primeiroErro ??= e;
    });
    final futAbertos = pedidosAbertos(const FiltroPedidosAbertos(limite: 20)).then((lista) {
      abertos = lista;
      deuCerto = true;
    }).catchError((Object e) {
      if (e is ErroTrato && e.codigoHttp == 403) {
        emAnalise = true;
        abertos = const [];
        deuCerto = true;
        return;
      }
      primeiroErro ??= e;
    });
    final futSaldo = _api.get('/v1/profissionais/me/saldo').then((b) {
      final saldo = _mapa(b);
      carteira = ResumoCarteira(
        retidoCentavos: (saldo['a_liberar_centavos'] as num?)?.toInt() ?? 0,
        paraSacarCentavos: (saldo['liberado_centavos'] as num?)?.toInt() ?? 0,
        retidoDesdePagamentoCentavos: (saldo['retido_centavos'] as num?)?.toInt(),
        aLiberarRetidoCentavos: (saldo['a_liberar_retido_centavos'] as num?)?.toInt() ?? 0,
        retidoPorGarantia: _soRelatoDeGarantia(saldo['liberacoes_previstas']),
        faseDaRetencao: _faseComum(saldo['liberacoes_previstas']),
        proximaLiberacao: DateTime.tryParse('${saldo['proxima_liberacao_em'] ?? ''}')?.toLocal(),
        liberacoesPrevistas: [
          for (final l in (saldo['liberacoes_previstas'] as List? ?? const []))
            if (l is Map && l['valor_centavos'] is num)
              LiberacaoPrevista(
                pedidoNumero: _curto('${l['pedido_id'] ?? ''}'),
                valorCentavos: (l['valor_centavos'] as num).toInt(),
                liberacaoPrevistaEm:
                    DateTime.tryParse('${l['liberacao_prevista_em'] ?? ''}')?.toLocal(),
              ),
        ],
      );
      deuCerto = true;
    }).catchError((Object e) {
      primeiroErro ??= e;
    });
    final meuIdInicial = ServicoAuthPadrao.atual.sessaoAtual?.id;
    final futPedidos =
        _api.get('/v1/pedidos', consulta: const {'como': 'profissional'}).then((b) async {
      final itensBrutos = _lista(b);
      final meus = <PedidoApi>[];
      for (final j in itensBrutos) {
        final p = tentar(() => PedidoApi.deJson(j));
        if (p != null && (meuIdInicial == null || p.clienteId != meuIdInicial)) {
          meus.add(p);
        }
      }
      meusPedidos = meus;
      enderecosMeus = await _enderecosDosContratados([
        for (final p in meus)
          if (_estadosDoProfissional.contains(p.estado) && !p.remoto) p.id,
      ]);
      deuCerto = true;
    }).catchError((Object e) {
      primeiroErro ??= e;
    });
    final futOrcamentos = _api.get('/v1/profissional/orcamentos').then((b) {
      enviados = [
        for (final j in _lista(b))
          if (tentar(() => _orcamentoEnviado(j)) case final o?) o,
      ];
    }).catchError((Object _) {});
    ResumoExclusividades? exclusividades;
    final futExclusividades = minhasExclusividades().then((r) {
      exclusividades = r;
    }).catchError((Object _) {});

    await Future.wait([
      futMe,
      futAbertos,
      futSaldo,
      futPedidos,
      futOrcamentos,
      futExclusividades,
    ]);
    if (!deuCerto && primeiroErro != null) throw primeiroErro!;
    final meuId = ServicoAuthPadrao.atual.sessaoAtual?.id ?? (me['id'] as String?);
    if (meuId != null) {
      abertos = abertos.where((p) => p.clienteId != meuId).toList();
      meusPedidos = meusPedidos.where((p) => p.clienteId != meuId).toList();
    }
    final idsEmDisputa = [
      for (final p in meusPedidos)
        if (p.estado == 'em_disputa') p.id,
    ];
    final disputasRespondidas = <String>{};
    if (idsEmDisputa.isNotEmpty) {
      await Future.wait([
        for (final id in idsEmDisputa)
          _api.get('/v1/pedidos/$id/disputa').then((bruto) {
            final j = _mapa(bruto);
            final estado = '${j['estado'] ?? j['status'] ?? ''}'.toLowerCase();
            if (j['respondida_em'] != null || (estado.isNotEmpty && estado != 'aberta')) {
              disputasRespondidas.add(id);
            }
          }).catchError((Object _) {}),
      ]);
    }
    contratados = [
      for (final p in meusPedidos)
        if (_estadosDoProfissional.contains(p.estado))
          _contratado(
            p,
            enderecosMeus[p.id],
            PrazoAvaliacao.desconhecido,
            disputasRespondidas.contains(p.id),
          ),
    ];
    // O que acabou (concluído ou cancelado) sai de "Em andamento" mas continua acessível em
    // "Finalizados": é de lá que o profissional avalia o cliente.
    // Termos 12.1: o prazo para avaliar o cliente. Só dos concluídos sem avaliação (30 por vez;
    // o que já foi lido fica guardado).
    final semAvaliar = [
      for (final p in meusPedidos)
        if (p.estado == 'concluido' && !p.jaAvaliou) p.id,
    ].take(30).toList();
    final lidos = await Future.wait([for (final id in semAvaliar) prazoDaAvaliacao(id)]);
    final prazos = {for (var i = 0; i < semAvaliar.length; i++) semAvaliar[i]: lidos[i]};
    final finalizados = [
      for (final p in meusPedidos)
        if (const {'concluido', 'cancelado'}.contains(p.estado))
          _contratado(p, null, prazos[p.id] ?? PrazoAvaliacao.desconhecido),
    ];
    for (final p in meusPedidos) {
      if (const {'pago_e_retido', 'agendado', 'em_andamento'}.contains(p.estado)) {
        proximo = ProximoAtendimento(
          pedidoId: p.id,
          quando: p.janelaRotulo ?? 'Data da visita ainda não marcada',
          titulo: p.clienteNome == null ? p.rotulo : '${p.rotulo} · ${p.clienteNome}',
          endereco: p.remoto ? 'Atendimento remoto' : (enderecosMeus[p.id]?.enderecoCompleto ?? ''),
          janelaInicio: p.janelaInicio?.toLocal(),
          emAndamento: p.estado == 'em_andamento',
          remoto: p.remoto,
          remotoSemCodigo: p.remotoSemCodigo,
          estadoApi: p.estado,
        );
        break;
      }
    }
    final nomeMe = ((me['nome'] as String?) ?? '').trim();
    final primeiroNome = nomeMe.isNotEmpty ? nomeMe.split(' ').first : 'Profissional';
    final porPedido = <String, ExclusividadeProfissional>{};
    if (exclusividades != null) {
      for (final ex in exclusividades!.itens) {
        if (ex.emAndamento) {
          porPedido[ex.pedidoId] = ex;
        }
      }
      abertos = [
        for (final p in abertos)
          if (porPedido[p.id] case final ex?)
            PedidoAberto(
              id: p.id,
              titulo: p.titulo,
              bairro: p.bairro,
              distanciaKm: p.distanciaKm,
              prazo: p.prazo,
              orcaram: p.orcaram,
              limiteOrcamentos: p.limiteOrcamentos,
              faixaMinCentavos: p.faixaMinCentavos,
              faixaMaxCentavos: p.faixaMaxCentavos,
              urgente: p.urgente,
              latitude: p.latitude,
              longitude: p.longitude,
              clienteId: p.clienteId,
              clienteNome: p.clienteNome,
              modalidade: p.modalidade,
              convidado: p.convidado,
              estado: p.estado,
              permiteExclusividade: p.permiteExclusividade,
              exclusividade: ex,
              categoriaId: p.categoriaId,
            )
          else
            p,
      ];
    }
    return InicioProfissional(
      nome: primeiroNome.isEmpty ? 'Profissional' : primeiroNome,
      disponivelAgora: me['disponivel_agora'] == true,
      carteira: carteira,
      pedidos: abertos,
      proximo: proximo,
      contratados: contratados,
      finalizados: finalizados,
      orcamentosEnviados: enviados,
      emAnalise: emAnalise,
      exclusividades: exclusividades,
    );
  }

  OrcamentoEnviado _orcamentoEnviado(Map<String, dynamic> j) {
    final pedidoId = j['pedido_id'] as String;
    final orcamentoId = (j['orcamento_id'] as String?) ?? (j['id'] as String?) ?? '';
    final titulo = ((j['titulo_pedido'] as String?) ?? '').trim();
    final enviado = j['enviado_em'] as String?;
    return OrcamentoEnviado(
      orcamentoId: orcamentoId,
      pedidoId: pedidoId,
      titulo: titulo.isEmpty ? 'Pedido ${PedidoApi.numeroDe(pedidoId)}' : titulo,
      valorCentavos: j['valor_centavos'] as int,
      versao: (j['versao'] as int?) ?? 1,
      situacao: (j['situacao'] as String?) ?? 'aguardando',
      enviadoEm: enviado == null ? null : DateTime.parse(enviado).toLocal(),
      prazoExecucaoDias: j['prazo_execucao_dias'] as int?,
    );
  }

  /// Estados em que o pedido já é do profissional e ainda pede atenção dele. `concluido`,
  /// `cancelado` e o resto saem: o histórico fica na carteira e no perfil.
  static const _estadosDoProfissional = {
    'orcamento_aceito',
    'aguardando_confirmacao',
    'pago_e_retido',
    'agendado',
    'em_andamento',
    'em_confirmacao',
    'em_disputa',
    'retrabalho',
  };

  /// Estado de cada pedido do profissional (`GET /v1/pedidos?como=profissional`), só id e estado:
  /// serve para rotular as conversas ("Concluído", "Cancelado") sem recarregar o Início todo.
  @override
  Future<Map<String, String>> estadosDosPedidos() async {
    final lista = _lista(await _api.get('/v1/pedidos', consulta: const {'como': 'profissional'}));
    return {
      for (final j in lista)
        if (j['id'] is String && j['estado'] is String) j['id'] as String: j['estado'] as String,
    };
  }

  /// `GET /v1/pedidos/{id}/dados` de cada pedido, em paralelo. Falha em um não derruba o Início:
  /// aquele pedido só fica sem o endereço na tela.
  Future<Map<String, DadosDoPedido>> _enderecosDosContratados(List<String> ids) async {
    final achados = await Future.wait([
      for (final id in ids)
        () async {
          try {
            return MapEntry(
              id,
              RepositorioPedidosApi.dadosDeJson(_mapa(await _api.get('/v1/pedidos/$id/dados'))),
            );
          } on Object {
            return null;
          }
        }(),
    ]);
    return {
      for (final e in achados)
        if (e != null) e.key: e.value
    };
  }

  PedidoContratado _contratado(
    PedidoApi p, [
    DadosDoPedido? dados,
    PrazoAvaliacao prazo = PrazoAvaliacao.desconhecido,
    bool disputaRespondida = false,
  ]) {
    final situacao = switch (p.estado) {
      'orcamento_aceito' => 'Orçamento aceito · aguardando o pagamento do cliente',
      'aguardando_confirmacao' => 'Pagamento sendo confirmado pelo parceiro',
      'pago_e_retido' => 'Pago · marque a data da visita',
      'agendado' => 'Agendado',
      'em_andamento' => 'Em execução',
      'em_confirmacao' => 'Aguardando a confirmação do cliente',
      'em_disputa' => 'Em análise (reclamação aberta)',
      'retrabalho' => 'Retrabalho em andamento',
      'concluido' => 'Concluído',
      'cancelado' => 'Cancelado',
      _ => p.estadoNome,
    };
    return PedidoContratado(
      pedidoId: p.id,
      titulo: p.rotulo,
      cliente: p.clienteNome,
      situacao: situacao,
      estadoApi: p.estado,
      quando: p.janelaRotulo,
      janelaInicio: p.janelaInicio?.toLocal(),
      remoto: p.remoto,
      remotoSemCodigo: p.remotoSemCodigo,
      jaAvaliou: p.jaAvaliou,
      disputaRespondida: disputaRespondida,
      prazoAvaliacao: prazo,
      endereco: dados?.enderecoCompleto,
      consultaMapa: dados?.consultaDoMapa,
    );
  }

  /// `POST /v1/pedidos/{id}/acoes/confirmar_agenda`: tira o pedido pago de `pago_e_retido` e
  /// libera o check-in. O backend confere a janela e gera o código de início do cliente.
  /// `POST /v1/profissional/pedidos/{id}/a-caminho` `{eta_minutos?}`. 409 = pedido não agendado.
  @override
  Future<AvisoACaminho> avisarACaminho(String pedidoId, {int? etaMinutos}) async {
    final r = _mapa(
      await _api.post(
        '/v1/profissional/pedidos/$pedidoId/a-caminho',
        corpo: {if (etaMinutos != null) 'eta_minutos': etaMinutos},
      ),
    );
    return AvisoACaminho(
      enviado: r['enviado'] == true,
      etaMinutos: (r['eta_minutos'] as num?)?.toInt(),
    );
  }

  @override
  Future<void> confirmarAgenda(String pedidoId, DateTime inicio, DateTime fim) async {
    await _api.post(
      '/v1/pedidos/$pedidoId/acoes/confirmar_agenda',
      corpo: {
        'prova': {
          'janela': {
            'inicio': inicio.toUtc().toIso8601String(),
            'fim': fim.toUtc().toIso8601String(),
          },
        },
      },
    );
  }

  /// `GET /v1/profissional/pedidos-abertos/{id}`: pedido que não está mais disponível responde 404.
  @override
  Future<DetalhePedido> detalhe(String pedidoId) async {
    final Map<String, dynamic> j;
    try {
      j = _mapa(await _api.get('/v1/profissional/pedidos-abertos/$pedidoId'));
    } on ErroTrato catch (e) {
      if (e.tipo == TipoErro.naoEncontrado) {
        throw const ErroTrato(TipoErro.naoEncontrado, 'Este pedido não está mais disponível.');
      }
      rethrow;
    }
    var fotos = [
      for (final u in (j['fotos_urls'] as List? ?? const []))
        if (u is String && u.isNotEmpty) u,
    ];
    if (fotos.isEmpty) {
      try {
        final itens = _lista(
          await _api.get('/v1/pedidos/$pedidoId/fotos', consulta: const {'finalidade': 'pedido'}),
        );
        fotos = [
          for (final f in itens)
            if (f['url'] is String && (f['url'] as String).isNotEmpty) f['url'] as String,
        ];
      } on Object {
        fotos = const [];
      }
    }
    final aberto = _pedidoAberto(j);
    ResumoExclusividades? exclusividades;
    ExclusividadeProfissional? exclusividadeDoPedido;
    var bloqueadoRecusa = false;
    DateTime? bloqueadoAte;
    try {
      exclusividades = await minhasExclusividades();
      for (final ex in exclusividades.itens) {
        if (ex.pedidoId == pedidoId && ex.emAndamento) {
          exclusividadeDoPedido = ex;
          break;
        }
      }
      if (exclusividadeDoPedido == null && aberto.clienteId != null) {
        final agora = DateTime.now();
        for (final ex in exclusividades.itens) {
          final fim = ex.bloqueadoAte;
          if (ex.clienteId == aberto.clienteId &&
              ex.status == 'recusada' &&
              fim != null &&
              fim.isAfter(agora) &&
              (bloqueadoAte == null || fim.isAfter(bloqueadoAte))) {
            bloqueadoAte = fim;
          }
        }
        bloqueadoRecusa = bloqueadoAte != null;
      }
    } on Object {
      // Backend antigo sem rota de exclusividades: segue sem quebrar.
    }
    // Resumo do que o cliente pediu de prazo (o nome já aparece em cima, com o avatar).
    final prazo = DateTime.tryParse('${j['prazo_desejado']}');
    final resumo = [
      if (j['urgente'] == true) 'Urgente',
      if (prazo != null) 'Para até ${_dia(prazo)}',
    ].join(' · ');
    return DetalhePedido(
      pedido: aberto,
      fechaEm: 'Publicado ${_quandoRelativo(DateTime.parse(j['aberto_em'] as String))}',
      clienteResumo: resumo,
      legendasFotos: fotos,
      descricao: (j['descricao'] as String?) ?? '',
      linhas: [
        LinhaDetalhe('Modalidade', aberto.remoto ? 'Remoto' : 'Presencial'),
        if (!aberto.remoto && aberto.bairro.isNotEmpty) LinhaDetalhe('Bairro', aberto.bairro),
        if (lerItensDoPedido(j) case final itens when itens.isNotEmpty)
          LinhaDetalhe('Subcategorias', itens.join(', ')),
        if (lerExigeRegistro(j)) const LinhaDetalhe('Atenção', avisoExigeRegistro),
        // O que o cliente respondeu às perguntas da categoria (evita repetir o prazo já resumido acima).
        for (final r in _lista(j['respostas'] ?? const []))
          if ('${r['pergunta']}'.toLowerCase() != 'prazo')
            LinhaDetalhe('${r['pergunta']}', textoDaResposta(r['resposta'])),
      ],
      exclusividade: exclusividadeDoPedido,
      exclusividades: exclusividades,
      bloqueadoRecusa: bloqueadoRecusa,
      bloqueadoAte: bloqueadoAte,
    );
  }

  /// `POST /v1/pedidos/{id}/recusar` `{motivo}`. Não avisa o cliente; repetir é seguro.
  @override
  Future<void> recusar(String pedidoId, MotivoRecusa motivo) async {
    await _api.post('/v1/pedidos/$pedidoId/recusar', corpo: {'motivo': motivo.texto});
  }

  /// Extrato do ledger (D15). Cada lançamento vira uma linha; propaga erro real da API.
  @override
  Future<List<ItemExtrato>> extrato({int limite = 50, int deslocamento = 0}) async {
    final json = _mapa(
      await _api.get(
        '/v1/extrato',
        consulta: {
          'como': 'profissional',
          'limite': '$limite',
          'deslocamento': '$deslocamento',
        },
      ),
    );
    return [
      for (final l in ExtratoApi.deJson(json).itens)
        ItemExtrato(
          titulo:
              'Pedido ${_curto(l.pedidoId)} · ${l.ehCompensacao ? 'Compensação' : l.ehCompensacaoDevolvida ? 'Compensação devolvida' : switch (l.tipo) {
                  'retencao' => 'entrada do pagamento',
                  'repasse' => 'valor liberado',
                  'cobranca' => 'pagamento',
                  'taxa' => 'custo do parcelamento',
                  'estorno' => 'estorno',
                  'reembolso' => 'reembolso ao cliente',
                  _ => l.tipo.replaceAll('_', ' '),
                }}',
          detalheData: _dia(l.data.toLocal()),
          brutoCentavos: l.valorCentavos,
          pedidoId: l.pedidoId,
          textoTaxa: l.estornoDe != null ? 'Estorno' : 'Toque para ver os valores',
          rodape: l.tipo == 'reembolso'
              ? 'Devolvido ao cliente'
              : l.ehCompensacao
                  ? 'Descontado do repasse'
                  : l.ehCompensacaoDevolvida
                      ? 'Desconto devolvido'
                      : null,
          // A compensação sai do que seria repassado: aparece com sinal de menos.
          liquidoCentavos: l.tipo == 'reembolso'
              ? -l.valorCentavos.abs()
              : (l.ehCompensacao ? -l.valorCentavos : l.valorCentavos),
          // O lançamento é histórico: a entrada do pagamento não quer dizer "liberado".
          status:
              const {'retencao', 'cobranca', 'reembolso'}.contains(l.tipo) && l.estornoDe == null
                  ? StatusExtrato.registrado
                  : StatusExtrato.liberado,
        ),
    ];
  }

  /// `GET /v1/pedidos/{id}/saldo` (ledger), `GET /v1/contratos/{id}/aditivos` e `.../notas-material`.
  @override
  Future<DetalheValoresPedido> valoresDoPedido(String pedidoId) async {
    final saldo = _mapa(await _api.get('/v1/pedidos/$pedidoId/saldo'));
    var concluidoSemAvaliar = false;
    var emDisputa = false;
    var prazo = PrazoAvaliacao.desconhecido;
    try {
      final pedido = _mapa(await _api.get('/v1/pedidos/$pedidoId'));
      emDisputa = pedido['estado'] == 'em_disputa';
      concluidoSemAvaliar = pedido['estado'] == 'concluido' && pedido['ja_avaliou'] != true;
    } on ErroTrato {
      concluidoSemAvaliar = false;
    }
    if (concluidoSemAvaliar) prazo = await prazoDaAvaliacao(pedidoId);
    var aditivos = <Map<String, dynamic>>[];
    var notas = <Map<String, dynamic>>[];
    try {
      aditivos = _lista(await _api.get('/v1/contratos/$pedidoId/aditivos'));
    } on ErroTrato {
      aditivos = [];
    }
    try {
      notas = _lista(await _api.get('/v1/contratos/$pedidoId/notas-material'));
    } on ErroTrato {
      notas = [];
    }
    int cent(Object? v) => v is num ? v.toInt() : 0;
    final retido = cent(saldo['retido_centavos']);
    final aLiberar = cent(saldo['a_liberar_centavos']);
    final liberado = cent(saldo['liberado_centavos']);
    final retidaPor = saldo['liberacao_retida_por'] as String?;
    final fase = textoDaFaseDaGarantia(saldo['garantia_fase'], saldo['garantia_contestar_ate']);
    // Pedido em disputa: mesmo termo da carteira ("Repasse retido: em análise pela equipe").
    final retidoPorDisputa =
        fase == null && retidaPor == null && emDisputa && retido + aLiberar > 0;
    // `liberacao_retida_por` pode vir com saldo só em "retido" (disputa): conta como repasse retido.
    final retidaComSaldo = retidaPor != null && retido + aLiberar > 0;
    final situacao = fase != null
        ? '$fase.'
        : retidoPorDisputa
            ? 'Repasse retido: ${motivoDaRetencao(false)}.'
            : retidaComSaldo
                ? 'Repasse retido: ${motivoDaRetencao(retidaPor == 'relato_de_garantia')}.'
                : liberado > 0
                    ? 'Valor já liberado para você.'
                    : aLiberar > 0
                        ? 'Serviço concluído: o valor está a liberar.'
                        : 'Retido até o cliente confirmar o serviço.';
    String estadoAditivo(String? e) => switch (e) {
          'proposto' => 'Aguardando o cliente aprovar',
          'aprovado' => 'Aprovado: aguardando o pagamento do cliente',
          'pago' => 'Pago pelo cliente',
          'recusado' => 'Recusado pelo cliente',
          _ => e ?? '',
        };
    notas.sort((a, b) => '${a['enviada_em']}'.compareTo('${b['enviada_em']}'));
    return DetalheValoresPedido(
      pedidoNumero: _curto(pedidoId),
      pagoPeloClienteCentavos: cent(saldo['cliente_pagou_centavos']),
      voceRecebeCentavos: retido + aLiberar + liberado,
      situacao: situacao,
      repasseRetido: retidoPorDisputa || fase != null || retidaComSaldo,
      valorContratadoCentavos: (saldo['valor_contratado_centavos'] as num?)?.toInt(),
      reembolsadoCentavos: cent(saldo['reembolsado_centavos']),
      retidoCentavos: retido,
      aLiberarCentavos: aLiberar,
      liberadoCentavos: liberado,
      liberaEm: DateTime.tryParse('${saldo['liberacao_prevista_em'] ?? ''}')?.toLocal(),
      podeAvaliarCliente: concluidoSemAvaliar && !prazo.encerrado,
      avaliarAte: prazo.ate,
      aditivos: [
        for (final a in aditivos)
          LinhaDeValor(
            '${a['descricao'] ?? 'Aditivo'}',
            cent(a['valor_centavos']),
            nota: estadoAditivo(a['estado'] as String?),
          ),
      ],
      notas: [
        for (var i = 0; i < notas.length; i++)
          LinhaDeValor('Nota ${i + 1}', cent(notas[i]['total_centavos'])),
      ],
    );
  }

  String _curto(String id) => '#${id.substring(0, id.length < 4 ? id.length : 4).toUpperCase()}';

  /// Manda o que ficou guardado sem internet (check-in e check-out). Roda sempre que o início do
  /// profissional carrega, que é atualizado sozinho; falha em silêncio e tenta de novo depois.
  Future<void> _reenviarFila() async {
    final f = fila;
    if (f == null || f.pendentes.isEmpty) return;
    for (final id in {for (final a in f.pendentes) a.pedidoId}) {
      try {
        await (servicoCheckIn(id) as ServicoCheckInApi).reenviarPendentes();
      } on Object {
        // sem internet de novo: fica na fila
      }
    }
  }

  /// Prazos já lidos: o encerrado não muda mais; o aberto vale até passar do instante dele.
  final _prazos = <String, PrazoAvaliacao>{};

  @override
  Future<PrazoAvaliacao> prazoDaAvaliacao(String pedidoId) async {
    final guardado = _prazos[pedidoId];
    if (guardado != null &&
        (guardado.encerrado || (guardado.ate?.isAfter(DateTime.now()) ?? false))) {
      return guardado;
    }
    try {
      // Só informa o prazo: resposta lenta não segura a tela.
      final lido = PrazoAvaliacao.deJson(
        _mapa(
            await _api.get('/v1/pedidos/$pedidoId/avaliacao').timeout(const Duration(seconds: 4))),
      );
      _prazos[pedidoId] = lido;
      return lido;
    } on Object {
      return PrazoAvaliacao.desconhecido;
    }
  }

  /// `POST /v1/pedidos/{id}/avaliacao` `{nota_geral}`: o servidor vê que quem avalia é o
  /// profissional e grava como avaliação do cliente.
  @override
  Future<int> avaliarCliente(String pedidoId, int nota, String comentario) async {
    final resposta = await _api.post(
      '/v1/pedidos/$pedidoId/avaliacao',
      corpo: {
        'nota_geral': nota,
        if (comentario.isNotEmpty) 'comentario': comentario,
      },
    );
    if (resposta is Map && resposta['moedas_ganhas'] is int) {
      return resposta['moedas_ganhas'] as int;
    }
    return 0;
  }

  ExclusividadeProfissional _exclusividadeDeApi(ExclusividadeApi ex) => ExclusividadeProfissional(
        id: ex.id,
        pedidoId: ex.pedidoId,
        clienteId: ex.clienteId,
        status: ex.status,
        moedasCobradas: ex.moedasCobradas,
        responderAte: ex.responderAte,
        prazoSuspenso: ex.prazoSuspenso,
        expiraEm: ex.expiraEm,
        saldoRestante: ex.saldoRestante,
        bloqueadoAte: ex.bloqueadoAte?.toLocal(),
        pagador: ex.pagador,
      );

  @override
  Future<void> desistirDaExclusividade(String exclusividadeId) async {
    await _api.post('/v1/profissional/exclusividades/$exclusividadeId/desistir');
  }

  @override
  Future<ResumoExclusividades> minhasExclusividades() async {
    final lista = ListaExclusividadesApi.deJson(
      _mapa(await _api.get('/v1/profissional/exclusividades')),
    );
    var pendentes = 0;
    DateTime? liberacaoMoedas;
    int? valorMoeda;
    var creditosProfissional = const <CreditoPorValidade>[];
    try {
      final moedas = _mapa(await _api.get('/v1/me/moedas'));
      pendentes = (moedas['moedas_pendentes_profissional'] as num?)?.toInt() ?? 0;
      liberacaoMoedas = lerDataIso(moedas['proxima_liberacao_profissional']);
      valorMoeda = (moedas['valor_moeda_centavos'] as num?)?.toInt();
      creditosProfissional = [
        for (final c in (moedas['creditos_profissional'] as List? ?? const []))
          if (c is Map && c['moedas'] is num && (c['moedas'] as num) > 0)
            CreditoPorValidade(
              moedas: (c['moedas'] as num).toInt(),
              expiraEm: DateTime.tryParse('${c['expira_em'] ?? ''}')?.toLocal(),
            ),
      ];
    } on Object {
      pendentes = 0;
    }
    return ResumoExclusividades(
      itens: [for (final i in lista.itens) _exclusividadeDeApi(i)],
      ativasOuPendentes: lista.ativasOuPendentes,
      limiteMaximo: lista.limiteMaximo,
      saldoProfissional: lista.saldoProfissional,
      moedasPendentesProfissional: pendentes,
      moedasPendentesLiberacao: liberacaoMoedas,
      moedaValorCentavos: valorMoeda,
      creditosProfissional: creditosProfissional,
    );
  }

  @override
  Future<ExclusividadeProfissional> solicitarExclusividade(
    String pedidoId,
    String chaveIdempotencia,
  ) async {
    final resposta = _mapa(
      await _api.post(
        '/v1/profissional/exclusividades',
        corpo: {
          'pedido_id': pedidoId,
          'chave_idempotencia': chaveIdempotencia,
        },
      ),
    );
    return _exclusividadeDeApi(ExclusividadeApi.deJson(resposta));
  }

  @override
  ServicoOrcamento servicoOrcamento(String pedidoId) =>
      ServicoOrcamentoApi(_api, pedidoId: pedidoId);

  @override
  ServicoCheckIn servicoCheckIn(
    String pedidoId, {
    bool remoto = false,
    bool remotoSemCodigo = false,
  }) =>
      ServicoCheckInApi(
        _api,
        pedidoId: pedidoId,
        captura: capturaDoPedido?.call(pedidoId) ?? captura,
        upload: upload,
        fila: fila,
        remoto: remoto,
        remotoSemCodigo: remotoSemCodigo,
      );

  @override
  ServicoCheckOut servicoCheckOut(
    String pedidoId, {
    bool remoto = false,
    bool remotoSemCodigo = false,
  }) {
    final captura = capturaFinalDoPedido?.call(pedidoId) ?? this.captura;
    final checkIn = ServicoCheckInApi(
      _api,
      pedidoId: pedidoId,
      captura: captura,
      upload: upload,
      fila: fila,
      remoto: remoto,
      remotoSemCodigo: remotoSemCodigo,
    );
    return ServicoCheckOutApi(checkIn, captura);
  }

  ContaRecebimento _contaRecebimentoDeJson(Map<String, dynamic> j) => ContaRecebimento(
        cadastrada: j['cadastrada'] == true,
        tipoPix: j['tipo_pix'] as String?,
        chavePix: j['chave_pix'] as String?,
        chavePixMascarada: j['chave_pix_mascarada'] as String?,
        bancoCodigo: j['banco_codigo'] as String?,
        bancoNome: j['banco_nome'] as String?,
        agencia: j['agencia'] as String?,
        conta: j['conta'] as String?,
        tipoConta: j['tipo_conta'] as String?,
        resumoExibicao: j['resumo_exibicao'] as String?,
      );

  @override
  Future<ContaRecebimento> obterContaRecebimento() async {
    final j = _mapa(await _api.get('/v1/profissional/conta-recebimento'));
    return _contaRecebimentoDeJson(j);
  }

  @override
  Future<ContaRecebimento> salvarContaRecebimento({
    required String tipoPix,
    required String chavePix,
    String? bancoCodigo,
    String? bancoNome,
    String? agencia,
    String? conta,
    String? tipoConta,
  }) async {
    final corpo = <String, Object?>{
      'tipo_pix': tipoPix,
      'chave_pix': chavePix.trim(),
      if (bancoCodigo != null && bancoCodigo.trim().isNotEmpty) 'banco_codigo': bancoCodigo.trim(),
      if (bancoNome != null && bancoNome.trim().isNotEmpty) 'banco_nome': bancoNome.trim(),
      if (agencia != null && agencia.trim().isNotEmpty) 'agencia': agencia.trim(),
      if (conta != null && conta.trim().isNotEmpty) 'conta': conta.trim(),
      if (tipoConta != null && tipoConta.trim().isNotEmpty) 'tipo_conta': tipoConta.trim(),
    };
    final j = _mapa(await _api.put('/v1/profissional/conta-recebimento', corpo: corpo));
    return _contaRecebimentoDeJson(j);
  }

  @override
  Future<List<int>> baixarExtratoPdf({String? mes}) => _api.getBytes(
        '/v1/profissionais/me/extrato.pdf',
        consulta: mes != null && mes.trim().isNotEmpty ? {'mes': mes.trim()} : null,
      );

  @override
  Future<bool> alterarDisponivelAgora(bool disponivel) async {
    final j = _mapa(
      await _api.patch('/v1/profissional/perfil', corpo: {'disponivel_agora': disponivel}),
    );
    return j['disponivel_agora'] == true;
  }

  @override
  Future<DetalheOrcamentoEnviado> meuOrcamento(
    String orcamentoId, {
    String? tituloPedido,
    String? situacao,
  }) async {
    final j = _mapa(await _api.get('/v1/orcamentos/$orcamentoId'));
    final valido = j['validade_ate'] as String?;
    final itens = [
      for (final raw in _lista(j['itens'] ?? const []))
        ItemOrcamentoEnviado(
          tipo: (raw['tipo'] as String?) ?? 'outro',
          descricao: (raw['descricao'] as String?) ?? '',
          quantidade: '${raw['quantidade'] ?? '1'}',
          valorUnitarioCentavos: (raw['valor_unitario_centavos'] as num?)?.toInt() ?? 0,
          totalCentavos: (raw['total_centavos'] as num?)?.toInt() ?? 0,
        ),
    ];
    final statusApi = (j['status'] as String?) ?? 'enviado';
    final sit = situacao ??
        (j['aceito'] == true ? 'aceito' : (statusApi == 'enviado' ? 'aguardando' : 'encerrado'));
    return DetalheOrcamentoEnviado(
      orcamentoId: (j['id'] as String?) ?? orcamentoId,
      pedidoId: (j['pedido_id'] as String?) ?? '',
      tituloPedido: (tituloPedido != null && tituloPedido.isNotEmpty)
          ? tituloPedido
          : 'Pedido ${PedidoApi.numeroDe((j['pedido_id'] as String?) ?? orcamentoId)}',
      versao: (j['versao'] as num?)?.toInt() ?? 1,
      situacao: sit,
      valorCentavos: (j['valor_centavos'] as num?)?.toInt() ?? 0,
      prazoExecucaoDias: (j['prazo_execucao_dias'] as num?)?.toInt(),
      garantiaDias: (j['garantia_dias'] as num?)?.toInt(),
      foraDoEscopo: j['fora_do_escopo'] as String?,
      observacoes: j['observacoes'] as String?,
      validoAte: valido == null ? null : DateTime.tryParse(valido)?.toLocal(),
      horasDeslocamento: j['horas_deslocamento'] as String?,
      horasTrabalhadas: j['horas_trabalhadas'] as String?,
      itens: itens,
    );
  }
}

/// `POST /v1/orcamentos/resumo` `{valor_centavos}` e `POST /v1/pedidos/{pedido_id}/orcamentos`.
/// O Trato não cobra taxa: o profissional recebe o valor inteiro do orçamento.
class ServicoOrcamentoApi implements ServicoOrcamento {
  ServicoOrcamentoApi(this._api, {this.pedidoId});

  final ClienteApi _api;
  final String? pedidoId;

  @override
  Future<ResumoOrcamento> resumir(int totalCentavos) async {
    final j = _mapa(
      await _api.post('/v1/orcamentos/resumo', corpo: {'valor_centavos': totalCentavos}),
    );
    return ResumoOrcamento(totalCentavos: j['valor_centavos'] as int);
  }

  @override
  Future<void> enviar(OrcamentoPronto pronto) async {
    final id = pedidoId;
    if (id == null || id.isEmpty) {
      throw const ErroTrato(
        TipoErro.recusado,
        'Identificador do pedido obrigatório para enviar orçamento',
      );
    }

    final itens = <Map<String, dynamic>>[];
    if (pronto.valorFechadoCentavos != null && pronto.valorFechadoCentavos! > 0) {
      itens.add({
        'tipo': 'outro',
        'descricao': 'Serviço (valor fechado / diária)',
        'quantidade': 1,
        'valor_unitario_centavos': pronto.valorFechadoCentavos!,
      });
    }
    // Por hora: a quantidade é o número de horas e o valor unitário é o valor da hora. Assim o
    // cliente vê as horas (deslocamento e trabalhadas) e o backend soma o total.
    if (pronto.decimosDeslocamento > 0 && pronto.valorHoraCentavos > 0) {
      itens.add({
        'tipo': 'deslocamento',
        'descricao': 'Horas de deslocamento',
        'quantidade': pronto.decimosDeslocamento / 10,
        'valor_unitario_centavos': pronto.valorHoraCentavos,
      });
    }
    if (pronto.decimosDeHora > 0 && pronto.valorHoraCentavos > 0) {
      itens.add({
        'tipo': 'horas',
        'descricao': 'Horas trabalhadas',
        'quantidade': pronto.decimosDeHora / 10,
        'valor_unitario_centavos': pronto.valorHoraCentavos,
      });
    }
    if (pronto.materialPorMim) {
      for (final item in pronto.itens) {
        if (item.centavos > 0) {
          itens.add({
            'tipo': 'material',
            'descricao': item.nome,
            'quantidade': 1,
            'valor_unitario_centavos': item.centavos,
          });
        }
      }
    }
    if (itens.isEmpty && pronto.totalCentavos > 0) {
      itens.add({
        'tipo': 'outro',
        'descricao': 'Serviço',
        'quantidade': 1,
        'valor_unitario_centavos': pronto.totalCentavos,
      });
    }

    final totalMaterial =
        pronto.materialPorMim ? pronto.itens.fold(0, (s, i) => s + i.centavos) : 0;
    final sinal = pronto.pedirSinalMaterial ? totalMaterial : 0;

    await _api.post(
      '/v1/pedidos/$id/orcamentos',
      corpo: {
        'itens': itens,
        'prazo_execucao_dias': pronto.prazoExecucaoDias,
        'validade_ate':
            DateTime.now().toUtc().add(Duration(days: pronto.validadeDias)).toIso8601String(),
        'sinal_material_centavos': sinal,
        'garantia_dias': pronto.garantiaDias,
        if (pronto.foraDoEscopo != null && pronto.foraDoEscopo!.trim().isNotEmpty)
          'fora_do_escopo': pronto.foraDoEscopo!.trim(),
        if (pronto.observacoes != null && pronto.observacoes!.trim().isNotEmpty)
          'observacoes': pronto.observacoes!.trim(),
      },
    );
  }
}

/// Foto do check-in. Com [arquivoId] ela já está no armazenamento; sem ele (sem internet na
/// hora) o arquivo fica em [local] e é enviado depois.
class FotoCapturada {
  const FotoCapturada({this.arquivoId, required this.tiradaEm, this.local});

  final String? arquivoId;

  /// Relógio do aparelho; a hora válida é a do servidor.
  final DateTime tiradaEm;
  final ArquivoCapturado? local;

  bool get pendente => arquivoId == null;
}

class PosicaoCapturada {
  const PosicaoCapturada(this.latitude, this.longitude, {this.distanciaMetros});

  final double latitude;
  final double longitude;

  /// Distância até o endereço, só para mostrar. Quem confere é o backend.
  final int? distanciaMetros;
}

/// Câmera e GPS do aparelho. O app captura e envia; o backend valida a prova.
abstract interface class CapturaCheckIn {
  Future<FotoCapturada?> foto();
  Future<PosicaoCapturada?> posicao();
}

/// Sem câmera e GPS (demonstração): nada é capturado.
class CapturaIndisponivel implements CapturaCheckIn {
  const CapturaIndisponivel();

  @override
  Future<FotoCapturada?> foto() async => null;

  @override
  Future<PosicaoCapturada?> posicao() async => null;
}

/// `GET /v1/pedidos/{id}/ausencia`. 404 (sem registro ou servidor antigo) e 503: nulo.
Future<CasoAusencia?> _lerAusencia(ClienteApi api, String pedidoId) async {
  try {
    return CasoAusencia.deJson(_mapa(await api.get('/v1/pedidos/$pedidoId/ausencia')));
  } on ErroTrato catch (e) {
    if (e.codigoHttp == 404 || e.codigoHttp == 503) return null;
    rethrow;
  }
}

class ServicoCheckInApi implements ServicoCheckIn, ReenvioOffline, ServicoChegadaAusencia {
  ServicoCheckInApi(
    this._api, {
    required this.pedidoId,
    required this.captura,
    this.upload,
    this.fila,
    this.remoto = false,
    this.remotoSemCodigo = false,
  });

  /// Serviço remoto: sem foto, localização nem fila offline.
  final bool remoto;

  /// Definido pelo servidor (`remoto_sem_codigo`): dispensa código no check-in/check-out.
  final bool remotoSemCodigo;

  final ClienteApi _api;
  final String pedidoId;
  final CapturaCheckIn captura;

  /// Necessário para enviar foto capturada sem internet.
  final ServicoUpload? upload;

  /// Se houver, check-in e check-out feitos sem internet ficam guardados e saem depois.
  final FilaOffline? fila;
  FotoCapturada? _foto;
  PosicaoCapturada? _posicao;

  @override
  Future<FotoChegada?> tirarFoto() async {
    final foto = _foto = await captura.foto();
    return foto == null
        ? null
        : FotoChegada(
            hora: _hora(foto.tiradaEm.toLocal()),
            referencia: foto.arquivoId ?? foto.local?.sha256,
          );
  }

  /// A conferência é do backend; a distância aqui, quando existe, é só informativa.
  @override
  Future<int?> localizar() async {
    final posicao = _posicao = await captura.posicao();
    if (posicao == null) return null;
    return posicao.distanciaMetros ?? distanciaDesconhecidaMetros;
  }

  /// Mensagem rápida e aviso de cliente ausente saem como mensagem normal no chat do pedido: o
  /// cliente vê na conversa (e na notificação de mensagem nova), e fica guardada como prova.
  @override
  Future<void> enviarMensagemRapida(String mensagem) async {
    await _api.post('/v1/pedidos/$pedidoId/mensagens', corpo: {'texto': mensagem});
  }

  @override
  Future<CasoAusencia?> casoDeAusencia() => _lerAusencia(_api, pedidoId);

  @override
  Future<CasoAusencia?> registrarChegada() async {
    final corpo = <String, Object?>{};
    if (!remoto) {
      final foto = _foto;
      final posicao = _posicao;
      if (foto == null || posicao == null) {
        throw const ErroTrato(
          TipoErro.recusado,
          'Tire a foto do local e registre a localização antes de informar cliente ausente.',
        );
      }
      final enviada = _foto = await _enviada(foto, FinalidadeArquivo.checkIn);
      corpo['foto'] = _fotoJson(enviada);
      corpo['localizacao'] = {'latitude': posicao.latitude, 'longitude': posicao.longitude};
    }
    try {
      return CasoAusencia.deJson(
        _mapa(await _api.post('/v1/pedidos/$pedidoId/ausencia/chegada', corpo: corpo)),
      );
    } on ErroTrato catch (e) {
      if (e.codigoHttp == 404 || e.codigoHttp == 503) return null;
      rethrow;
    }
  }

  @override
  Future<void> avisarClienteAusente() async {
    if (remoto) {
      await _api.post(
        '/v1/pedidos/$pedidoId/acoes/registrar_cliente_ausente',
        corpo: {'prova': <String, Object?>{}},
      );
      return;
    }
    final foto = _foto;
    final posicao = _posicao;
    if (foto == null || posicao == null) {
      throw const ErroTrato(
        TipoErro.recusado,
        'Tire a foto do local e registre a localização antes de informar cliente ausente.',
      );
    }
    final enviada = await _enviada(foto, FinalidadeArquivo.checkIn);
    await _api.post(
      '/v1/pedidos/$pedidoId/acoes/registrar_cliente_ausente',
      corpo: {
        'prova': {
          'foto': _fotoJson(enviada),
          'localizacao': {'latitude': posicao.latitude, 'longitude': posicao.longitude},
        },
      },
    );
  }

  Map<String, Object?> _fotoJson(FotoCapturada f) =>
      {'arquivo_id': f.arquivoId, 'tirada_em': f.tiradaEm.toUtc().toIso8601String()};

  Future<FotoCapturada> _enviada(FotoCapturada f, FinalidadeArquivo finalidade) async {
    if (!f.pendente) return f;
    final envio = upload;
    final arquivo = f.local;
    if (envio == null || arquivo == null) throw ErroTrato.semInternet;
    final r = await envio.enviar(arquivo, finalidade, pedidoId: pedidoId);
    return FotoCapturada(arquivoId: r.arquivoId, tiradaEm: f.tiradaEm);
  }

  Future<void> _postar(AcaoOffline a, {required bool tardio}) async {
    final fin =
        a.tipo == TipoAcaoOffline.checkIn ? FinalidadeArquivo.checkIn : FinalidadeArquivo.checkOut;
    final foto = await _enviada(a.foto, fin);
    final posicao = a.posicao;
    final justificativaLimpa = a.justificativa?.trim() ?? '';
    final Map<String, Object?> prova = a.tipo == TipoAcaoOffline.checkIn
        ? {
            'foto': _fotoJson(foto),
            'localizacao': {'latitude': posicao!.latitude, 'longitude': posicao.longitude},
            // Termos 5.5: o check-in sempre leva o Código de Início.
            'codigo_inicio': a.codigo,
          }
        : {
            'foto_final': _fotoJson(foto),
            if (posicao != null)
              'localizacao': {'latitude': posicao.latitude, 'longitude': posicao.longitude},
            if (a.semCodigo) ...{
              'sem_codigo': true,
              if (justificativaLimpa.isNotEmpty) 'justificativa': justificativaLimpa,
            } else
              'codigo_conclusao': a.codigo,
          };
    // Quando a prova foi feita sem internet, o servidor recebe a hora do aparelho como dica
    // (`offline_capturada_em`). A hora que vale é sempre a do servidor.
    if (tardio || a.foto.pendente) {
      prova['offline_capturada_em'] = a.foto.tiradaEm.toUtc().toIso8601String();
    }
    final acao = a.tipo == TipoAcaoOffline.checkIn ? 'fazer_check_in' : 'fazer_check_out';
    await _api.post('/v1/pedidos/$pedidoId/acoes/$acao', corpo: {'prova': prova});
  }

  /// Guarda para enviar depois, se houver fila. Devolve se guardou.
  bool _guardar(AcaoOffline a) {
    final f = fila;
    if (f == null) return false;
    f.guardar(a);
    return true;
  }

  /// Serviço remoto: a prova é só o código. Código errado = recusado pelo backend.
  Future<bool> _postarSoComCodigo(String acao, String chave, String codigo) async {
    await _api.post('/v1/pedidos/$pedidoId/acoes/$acao', corpo: {
      'prova': {chave: codigo},
    });
    return true;
  }

  /// A API não manda um `codigo` para o código errado: vale o texto ("O código de início não
  /// confere.").
  static bool _ehCodigoErrado(ErroTrato erro) =>
      erro.tipo == TipoErro.recusado &&
      erro.codigo != 'checkin_offline_em_analise' &&
      RegExp(r'c[óo]digo\b.*(n[ãa]o confere|errado|incorreto)', caseSensitive: false)
          .hasMatch(erro.mensagem);

  @override
  Future<ResultadoInicio> iniciarServico(String codigo) async {
    if (remoto) {
      try {
        if (remotoSemCodigo && codigo.trim().isEmpty) {
          await _api.post(
            '/v1/pedidos/$pedidoId/acoes/fazer_check_in',
            corpo: const {'prova': <String, Object?>{}},
          );
        } else {
          await _postarSoComCodigo('fazer_check_in', 'codigo_inicio', codigo);
        }
        return ResultadoInicio.iniciado;
      } on ErroTrato catch (erro) {
        if (_ehCodigoErrado(erro)) return ResultadoInicio.codigoIncorreto;
        rethrow;
      }
    }
    final foto = _foto;
    final posicao = _posicao;
    if (foto == null || posicao == null) {
      throw const ErroTrato(
        TipoErro.recusado,
        'Tire a foto de chegada e permita a localização antes de iniciar.',
      );
    }
    final acao = AcaoOffline(
      pedidoId: pedidoId,
      tipo: TipoAcaoOffline.checkIn,
      codigo: codigo,
      foto: foto,
      posicao: posicao,
    );
    try {
      await _postar(acao, tardio: false);
      return ResultadoInicio.iniciado;
    } on ErroTrato catch (erro) {
      if (erro.tipo == TipoErro.semInternet && _guardar(acao)) {
        return ResultadoInicio.guardadoOffline;
      }
      // Só o código errado vira "código incorreto"; outra recusa sobe com o texto do servidor.
      if (_ehCodigoErrado(erro)) {
        return ResultadoInicio.codigoIncorreto;
      }
      rethrow;
    }
  }

  /// Check-out: foto final e código de conclusão que o cliente informa. Devolve `false` se
  /// ficou guardado para enviar quando a internet voltar.
  /// Check-out remoto: só o código de conclusão. Devolve sempre `true` (sem fila offline).
  Future<bool> fazerCheckOutRemoto(
    String codigo, {
    bool semCodigo = false,
    String? justificativa,
  }) async {
    if (!semCodigo) {
      return _postarSoComCodigo('fazer_check_out', 'codigo_conclusao', codigo);
    }
    final motivo = justificativa?.trim() ?? '';
    await _api.post('/v1/pedidos/$pedidoId/acoes/fazer_check_out', corpo: {
      'prova': {
        'sem_codigo': true,
        if (motivo.isNotEmpty) 'justificativa': motivo,
      },
    });
    return true;
  }

  Future<bool> fazerCheckOut({
    required FotoCapturada fotoFinal,
    required String codigo,
    PosicaoCapturada? posicao,
    bool semCodigo = false,
    String? justificativa,
  }) async {
    final acao = AcaoOffline(
      pedidoId: pedidoId,
      tipo: TipoAcaoOffline.checkOut,
      codigo: codigo,
      foto: fotoFinal,
      posicao: posicao,
      semCodigo: semCodigo,
      justificativa: justificativa,
    );
    try {
      await _postar(acao, tardio: false);
      return true;
    } on ErroTrato catch (erro) {
      if (erro.tipo == TipoErro.semInternet && _guardar(acao)) return false;
      rethrow;
    }
  }

  /// Tenta enviar o que ficou guardado deste pedido. Devolve quantas ações saíram. Chamar ao
  /// abrir a tela e quando a conexão voltar. Ação recusada pelo backend só sai da fila depois
  /// que o profissional vê o motivo ([RecusaDeReenvio]).
  @override
  Future<int> reenviarPendentes() async {
    final f = fila;
    if (f == null) return 0;
    var enviadas = 0;
    for (final a in f.pendentes.where((a) => a.pedidoId == pedidoId).toList()) {
      if (_recusasNaTela.contains(a)) continue;
      try {
        await _postar(a, tardio: true);
        f.remover(a);
        enviadas++;
      } on ErroTrato catch (erro) {
        if (erro.tipo == TipoErro.semInternet) break;
        // 503 `indisponivel` é erro de servidor: sobe e o item fica na fila.
        if (erro.tipo != TipoErro.recusado) rethrow;
        unawaited(_avisarRecusa(f, a, erro));
      }
    }
    return enviadas;
  }

  /// Compartilhado entre instâncias: o mesmo item não abre dois avisos.
  static final _recusasNaTela = <AcaoOffline>{};

  Future<void> _avisarRecusa(FilaOffline f, AcaoOffline a, ErroTrato erro) async {
    final mostrar = RecusaDeReenvio.mostrar;
    if (mostrar == null) return;
    _recusasNaTela.add(a);
    try {
      if (await mostrar(erro)) {
        f.remover(a);
        RecusaDeReenvio.vista.value = erro;
      }
    } finally {
      _recusasNaTela.remove(a);
    }
  }
}

/// Check-out: foto final + código de conclusão (ou entrega remota com texto/anexos).
/// O app envia; o backend confere.
class ServicoCheckOutApi implements ServicoCheckOut, ReenvioOffline, ServicoEntregaRemota {
  ServicoCheckOutApi(
    this._checkIn,
    this._captura, {
    Future<({String nome, ArquivoCapturado arquivo})?> Function()? escolherArquivo,
  }) : _escolherArquivo = escolherArquivo ?? escolherArquivoEntregaDoAparelho;

  final ServicoCheckInApi _checkIn;
  final CapturaCheckIn _captura;
  final Future<({String nome, ArquivoCapturado arquivo})?> Function() _escolherArquivo;
  FotoCapturada? _foto;

  @override
  Future<String?> anexarArquivoEntrega() async {
    final foto = await _captura.foto();
    if (foto == null) return null;
    if (foto.arquivoId != null && foto.arquivoId!.isNotEmpty) return foto.arquivoId;
    final enviada = await _checkIn._enviada(foto, FinalidadeArquivo.checkOut);
    return enviada.arquivoId;
  }

  @override
  Future<({String id, String nome})?> anexarDocumentoEntrega() async {
    final escolhido = await _escolherArquivo();
    if (escolhido == null) return null;
    final envio = _checkIn.upload;
    if (envio == null) {
      throw const ErroTrato(
        TipoErro.recusado,
        'Envio de arquivos indisponível neste modo.',
      );
    }
    final enviado = await envio.enviar(
      escolhido.arquivo,
      FinalidadeArquivo.depois,
      pedidoId: _checkIn.pedidoId,
    );
    return (id: enviado.arquivoId, nome: escolhido.nome);
  }

  @override
  Future<ResultadoFim> entregarRemoto({
    String? registroEntrega,
    List<String> anexos = const [],
  }) async {
    final texto = registroEntrega?.trim() ?? '';
    await _checkIn._api.post(
      '/v1/pedidos/${_checkIn.pedidoId}/acoes/fazer_check_out',
      corpo: {
        'prova': {
          if (anexos.isNotEmpty) 'anexos': anexos,
          if (texto.isNotEmpty) 'registro_entrega': texto,
        },
      },
    );
    return ResultadoFim.concluido;
  }

  @override
  Future<FotoChegada?> tirarFotoFinal() async {
    final foto = _foto = await _captura.foto();
    return foto == null
        ? null
        : FotoChegada(
            hora: _hora(foto.tiradaEm.toLocal()),
            referencia: foto.arquivoId ?? foto.local?.sha256,
          );
  }

  @override
  Future<int?> localizar() => _checkIn.localizar();

  @override
  Future<int> reenviarPendentes() => _checkIn.reenviarPendentes();

  @override
  Future<ResultadoFim> finalizar(
    String codigo, {
    bool semCodigo = false,
    String? justificativa,
  }) async {
    if (_checkIn.remoto) {
      try {
        await _checkIn.fazerCheckOutRemoto(
          codigo,
          semCodigo: semCodigo,
          justificativa: justificativa,
        );
        return ResultadoFim.concluido;
      } on ErroTrato catch (erro) {
        if (erro.tipo == TipoErro.recusado) return ResultadoFim.codigoIncorreto;
        rethrow;
      }
    }
    final foto = _foto;
    if (foto == null) {
      throw const ErroTrato(TipoErro.recusado, 'Tire a foto final antes de concluir.');
    }
    final posicao = _checkIn._posicao;
    if (semCodigo && posicao == null) {
      throw const ErroTrato(
        TipoErro.recusado,
        'Registre a localização antes de encerrar sem código.',
      );
    }
    try {
      final enviado = await _checkIn.fazerCheckOut(
        fotoFinal: foto,
        codigo: codigo,
        posicao: semCodigo ? posicao : null,
        semCodigo: semCodigo,
        justificativa: justificativa,
      );
      return enviado ? ResultadoFim.concluido : ResultadoFim.guardadoOffline;
    } on ErroTrato catch (erro) {
      if (erro.tipo == TipoErro.recusado) return ResultadoFim.codigoIncorreto;
      rethrow;
    }
  }
}
