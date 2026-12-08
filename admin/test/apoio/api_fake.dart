import 'package:trato_admin/nucleo/papeis.dart';
import 'package:trato_admin/dados/api_admin.dart';
import 'package:trato_admin/dados/modelos.dart';

/// API de exemplo em memória, só até o backend admin existir. Tudo aqui é dado de teste.
///
/// Login: o papel vem do começo do e-mail (`financeiro@teste.local` -> papel `financeiro`) e a senha
/// só precisa ter 8 caracteres ou mais. Não há senha real em lugar nenhum do painel.
class ApiFake implements ApiAdmin {
  @override
  void Function()? aoPerderSessao;

  ApiFake({
    this.atraso = Duration.zero,
    this.erro = false,
    this.vazio = false,
    this.cadeiaQuebradaEm,
    this.moedasUsadoCentavos = 4200000,
    this.moedasUsadoDiaCentavos = 100000,
    this.moedasSemExtras = false,
    this.moedasSemChaves = const {},
  });

  /// Simula backend antigo: a config vem sem os 6 campos de exclusividade.
  final bool moedasSemExtras;

  /// Chaves específicas que faltam na resposta.
  final Set<String> moedasSemChaves;

  /// Quanto do teto diário já foi usado hoje (dado de teste).
  final int moedasUsadoDiaCentavos;

  /// Quanto do orçamento de moedas já foi usado no mês (dado de teste).
  final int moedasUsadoCentavos;

  final Duration atraso;

  /// Faz as leituras falharem (para ver o estado de erro).
  final bool erro;

  /// Devolve listas vazias (para ver o estado vazio).
  final bool vazio;

  /// Id da primeira linha de auditoria adulterada (simula a cadeia quebrada).
  final int? cadeiaQuebradaEm;

  UsuarioEquipe? _eu;
  final _base = DateTime(2026, 10, 29, 9);
  late final List<EntradaAuditoria> _auditoria = _auditoriaInicial();
  late List<Verificacao> _verificacoes = _verificacoesIniciais();
  late List<Disputa> _disputas = _disputasIniciais();
  late List<CategoriaAdmin> _categorias = _categoriasIniciais();
  late List<ConfigVersao> _versoes = _versoesIniciais();

  List<JanelaIndisponibilidade> janelas = [
    JanelaIndisponibilidade(
      id: 'jan-1',
      origem: 'pagamento',
      inicioEm: DateTime.utc(2026, 11, 27, 17, 30),
      ativa: true,
      motivo: 'Provedor de pagamento fora (exemplo)',
      criadaPor: 'op-exemplo',
    ),
  ];
  ErroApi? falhaIndisponibilidade;
  bool indisponibilidadeRepetida = false;
  final chamadasIndisponibilidade = <(String, Map<String, Object?>)>[];

  @override
  Future<PaginaRemota<JanelaIndisponibilidade>> listarIndisponibilidades(
      {String? origem, bool abertas = false, int deslocamento = 0, int limite = 20}) {
    chamadasIndisponibilidade.add(('listar', {'origem': origem, 'abertas': abertas, 'limite': limite}));
    final achadas = [
      for (final j in janelas)
        if ((origem == null || j.origem == origem) && (!abertas || j.ativa)) j,
    ];
    return _ler(() => _pagina(achadas, deslocamento, limite), const PaginaRemota([], 0));
  }

  Future<void> _gravarIndisponibilidade(String acao, Map<String, Object?> dados) async {
    chamadasIndisponibilidade.add((acao, dados));
    await Future<void>.delayed(atraso);
    if (falhaIndisponibilidade != null) throw falhaIndisponibilidade!;
  }

  @override
  Future<({JanelaIndisponibilidade janela, bool repetida})> registrarIndisponibilidade(
      {required String origem, required String inicioEm, String? fimEm, required String motivo}) async {
    await _gravarIndisponibilidade(
        'registrar', {'origem': origem, 'inicio_em': inicioEm, 'fim_em': fimEm, 'motivo': motivo});
    return (janela: janelas.first, repetida: indisponibilidadeRepetida);
  }

  @override
  Future<JanelaIndisponibilidade> encerrarIndisponibilidade(String id, {String? fimEm, required String motivo}) async {
    await _gravarIndisponibilidade('encerrar', {'id': id, 'fim_em': fimEm, 'motivo': motivo});
    return janelas.first;
  }

  List<CasoCheckoutSemCodigo> casosCheckoutSemCodigo = [
    CasoCheckoutSemCodigo(
      id: 'csc-vencido',
      pedidoId: 'ped-csc-1',
      clienteId: 'cli-csc-1',
      profissionalId: 'pro-csc-1',
      checkOutEm: DateTime.utc(2026, 11, 25, 13, 0),
      contatadoEm: DateTime.utc(2026, 11, 25, 14, 0),
      canal: 'app+email',
      responderAte: DateTime.utc(2026, 11, 27, 14, 0),
      vencido: true,
    ),
    CasoCheckoutSemCodigo(
      id: 'csc-sem-contato',
      pedidoId: 'ped-csc-2',
      clienteId: 'cli-csc-2',
      profissionalId: 'pro-csc-2',
      checkOutEm: DateTime.utc(2026, 11, 27, 15, 30),
    ),
    CasoCheckoutSemCodigo(
      id: 'csc-aguardando',
      pedidoId: 'ped-csc-3',
      clienteId: 'cli-csc-3',
      profissionalId: null,
      checkOutEm: DateTime.utc(2026, 11, 27, 16, 0),
      contatadoEm: DateTime.utc(2026, 11, 27, 16, 15),
      canal: 'whatsapp',
      responderAte: DateTime.utc(2026, 11, 29, 16, 15),
      vencido: false,
    ),
  ];
  ErroApi? falhaCheckoutSemCodigo;
  Object? falhaDecisaoCheckoutSemCodigo;
  bool decisaoCheckoutIdempotente = false;
  final chamadasCheckoutSemCodigo = <(String, Map<String, Object?>)>[];

  @override
  Future<PaginaRemota<CasoCheckoutSemCodigo>> listarCheckoutSemCodigo({int deslocamento = 0, int limite = 20}) {
    chamadasCheckoutSemCodigo.add(('listar', {'deslocamento': deslocamento, 'limite': limite}));
    return _ler(() => _pagina(casosCheckoutSemCodigo, deslocamento, limite), const PaginaRemota([], 0));
  }

  @override
  Future<CasoCheckoutSemCodigo> registrarContatoCheckoutSemCodigo(
    String casoId, {
    required String canal,
    required String motivo,
  }) async {
    chamadasCheckoutSemCodigo.add(('contato', {'caso_id': casoId, 'canal': canal, 'motivo': motivo}));
    await Future<void>.delayed(atraso);
    if (falhaCheckoutSemCodigo != null) throw falhaCheckoutSemCodigo!;
    final i = casosCheckoutSemCodigo.indexWhere((c) => c.id == casoId);
    if (i < 0) throw const ErroApi('Caso não encontrado.', status: 404);
    final atual = casosCheckoutSemCodigo[i];
    if (atual.contatadoEm != null) {
      throw const ErroApi('O contato deste caso já foi registrado.', status: 409);
    }
    final agora = DateTime.utc(2026, 11, 28, 3, 0);
    final ate = agora.add(const Duration(hours: 48));
    final novo = CasoCheckoutSemCodigo(
      id: atual.id,
      pedidoId: atual.pedidoId,
      clienteId: atual.clienteId,
      profissionalId: atual.profissionalId,
      checkOutEm: atual.checkOutEm,
      contatadoEm: agora,
      canal: canal,
      responderAte: ate,
      vencido: false,
    );
    casosCheckoutSemCodigo[i] = novo;
    _registrar(
      'checkout_sem_codigo.contato_manual',
      'pedidos:${atual.pedidoId}',
      motivo,
      detalhes: {
        'caso_id': atual.id,
        'canal': canal,
        'responder_ate': ate.toIso8601String(),
      },
    );
    return novo;
  }

  @override
  Future<ResultadoDecisaoCheckoutSemCodigo> decidirCheckoutSemCodigo(
    String casoId, {
    required String decisao,
    required String motivo,
    required String chaveIdempotencia,
  }) async {
    chamadasCheckoutSemCodigo.add((
      'decisao',
      {
        'caso_id': casoId,
        'decisao': decisao,
        'motivo': motivo,
        'chave_idempotencia': chaveIdempotencia,
      },
    ));
    await Future<void>.delayed(atraso);
    if (falhaDecisaoCheckoutSemCodigo != null) throw falhaDecisaoCheckoutSemCodigo!;
    final i = casosCheckoutSemCodigo.indexWhere((c) => c.id == casoId);
    if (i < 0) throw const ErroApi('Caso não encontrado.', status: 404);
    final atual = casosCheckoutSemCodigo.removeAt(i);
    final estado = decisao == 'liberar' ? 'concluido' : 'estornado';
    final agora = DateTime.utc(2026, 11, 28, 4, 0);
    _registrar(
      'financeiro.checkout_sem_codigo_decidido',
      'pedidos:${atual.pedidoId}',
      motivo,
      detalhes: {
        'caso_id': atual.id,
        'decisao': decisao,
        'estado': estado,
        'chave_idempotencia': chaveIdempotencia,
      },
    );
    return ResultadoDecisaoCheckoutSemCodigo(
      id: atual.id,
      pedidoId: atual.pedidoId,
      estadoPedido: estado,
      decisao: decisao,
      analistaId: 'op-exemplo',
      justificativa: motivo,
      decididoEm: agora,
      chaveIdempotencia: chaveIdempotencia,
      idempotente: decisaoCheckoutIdempotente,
    );
  }

  Future<T> _ler<T>(T Function() dados, T vazioValor) async {
    await Future<void>.delayed(atraso);
    if (erro) throw const ErroApi('Não foi possível falar com o servidor.');
    return vazio ? vazioValor : dados();
  }

  int? _ultimoRegistro;

  @override
  int? get ultimoRegistroAuditoria => _ultimoRegistro;

  void _registrar(String acao, String entidade, String? motivo, {Map<String, dynamic> detalhes = const {}}) {
    final id = _auditoria.length + 1;
    _ultimoRegistro = id;
    _auditoria.add(EntradaAuditoria(
      id: id,
      ocorridaEm: _base.add(Duration(minutes: 30 + id)),
      ator: _eu?.email ?? 'sistema',
      atorNome: _eu?.nome,
      acao: acao,
      entidade: entidade,
      motivo: motivo,
      detalhes: detalhes,
      hash: 'a${(id * 7919).toRadixString(16).padLeft(7, '0')}',
    ));
  }

  /// E-mails para os quais houve pedido de recuperação (os testes conferem).
  final recuperacoesPedidas = <String>[];

  /// Última senha definida pelo link (dado de teste) e o token usado.
  String? ultimaSenhaDefinida;
  String? ultimoTokenUsado;

  /// Token que o fake aceita; qualquer outro vale como link vencido.
  static const tokenValidoDeTeste = 'token-recovery-de-teste';

  @override
  Future<void> pedirRecuperacaoSenha(String email) async {
    await Future<void>.delayed(atraso);
    recuperacoesPedidas.add(email.trim());
  }

  @override
  Future<void> definirNovaSenha(String token, String novaSenha) async {
    await Future<void>.delayed(atraso);
    if (token != tokenValidoDeTeste) {
      throw const ErroApi('Este link expirou ou já foi usado. Volte ao login e use "Esqueci a senha" para receber outro.');
    }
    if (novaSenha.length < 8) {
      throw const ErroApi('Senha fraca ou recusada. Use pelo menos 8 caracteres, misturando letras e números.');
    }
    ultimoTokenUsado = token;
    ultimaSenhaDefinida = novaSenha;
  }

  @override
  Future<UsuarioEquipe> entrar(String email, String senha) async {
    await Future<void>.delayed(atraso);
    final nome = email.trim().toLowerCase();
    if (!nome.contains('@') || senha.length < 8) {
      throw const ErroApi('E-mail ou senha incorretos.');
    }
    final Papel? papel;
    final String rotuloUsuario;
    if (nome == 'joao.cardoso@example.test') {
      papel = Papel.administrador;
      rotuloUsuario = 'João Vitor Cardoso';
    } else if (nome == 'emanoel.cabral@example.test') {
      papel = Papel.administrador;
      rotuloUsuario = 'Emanoel Cabral';
    } else if (nome == 'gabriel.victor@example.test') {
      papel = Papel.administrador;
      rotuloUsuario = 'Gabriel Victor';
    } else {
      papel = Papel.doCodigo(nome.split('@').first);
      rotuloUsuario = papel?.rotulo ?? '';
    }
    if (papel == null) {
      throw const ErroApi('Esta conta não tem papel na equipe.', proibido: true);
    }
    _eu = UsuarioEquipe(
      id: 'eq-${papel.codigo}',
      nome: rotuloUsuario,
      email: nome,
      papel: papel,
      alcadaCentavos: switch (papel) {
        Papel.administrador => 1000000,
        Papel.liderSuporte => 200000,
        Papel.mediador => 50000,
        _ => 0,
      },
    );
    _registrar('equipe.login', 'equipe', null);
    return _eu!;
  }

  @override
  Future<void> sair() async {
    _registrar('equipe.logout', 'equipe', null);
    _eu = null;
  }

  // ---------- F7.1 ----------
  /// Quantas chamadas de lista a fila fez (os testes conferem que não há uma por item).
  int chamadasListaDisputas = 0;
  int chamadasDetalheDisputa = 0;

  static PaginaRemota<T> _pagina<T>(List<T> todos, int deslocamento, int limite) {
    final fim = deslocamento + limite > todos.length ? todos.length : deslocamento + limite;
    return PaginaRemota(deslocamento >= todos.length ? <T>[] : todos.sublist(deslocamento, fim), todos.length);
  }

  /// Troca a fila inteira (para testar paginação com muitos itens).
  set verificacoes(List<Verificacao> v) => _verificacoes = v;

  @override
  Future<PaginaRemota<Verificacao>> listarVerificacoes({
    List<StatusVerificacao> status = const [],
    String busca = '',
    int deslocamento = 0,
    int limite = 50,
  }) {
    final termo = busca.trim().toLowerCase();
    final achadas = [
      for (final v in _verificacoes)
        if ((status.isEmpty || status.contains(v.status)) &&
            (termo.isEmpty || v.profissional.toLowerCase().contains(termo) || v.idPublico.toLowerCase().contains(termo)))
          v,
    ]..sort((a, b) => a.enviadaEm.compareTo(b.enviadaEm));
    return _ler(() => _pagina(achadas, deslocamento, limite), const PaginaRemota([], 0));
  }

  @override
  Future<Map<StatusVerificacao, int>> contarVerificacoes() => _ler(
        () => {for (final s in StatusVerificacao.values) s: _verificacoes.where((v) => v.status == s).length},
        {for (final s in StatusVerificacao.values) s: 0},
      );

  @override
  Future<void> assumirVerificacao(String id, {required String motivo, bool substituir = false}) async {
    await Future<void>.delayed(atraso);
    final v = _verificacoes.firstWhere((x) => x.id == id);
    if (v.status == StatusVerificacao.aprovada || v.status == StatusVerificacao.recusada) {
      throw const ErroApi('Essa verificação já foi decidida.');
    }
    final outro = v.status == StatusVerificacao.emAnalise && v.analistaId != null && v.analistaId != _eu?.id;
    if (outro && !substituir) throw ErroApi('${v.analistaNome ?? 'Outra pessoa'} já está analisando este cadastro.');
    _verificacoes = [for (final x in _verificacoes) x.id == id ? x.assumidaPor(_eu?.id ?? '', _eu?.nome ?? '') : x];
    _registrar('verificacao.assumida', 'verificacao:$id', motivo);
  }

  @override
  Future<String?> revelarDocumento(String verificacaoId, String documento, String motivo) async {
    await Future<void>.delayed(atraso);
    _registrar('dado_pessoal.documento_revelado', 'verificacao:$verificacaoId', motivo);
    return 'https://storage.teste/assinado/doc.jpg';
  }

  @override
  Future<void> decidirVerificacao(String id, {required bool aprovar, required String motivo}) async {
    await Future<void>.delayed(atraso);
    if (falhaDecisaoVerificacao != null) throw falhaDecisaoVerificacao!;
    final atual = _verificacoes.firstWhere((x) => x.id == id);
    if (aprovar && atual.meiStatus != 'valido') {
      throw const ErroApi('Só dá para aprovar com o MEI válido.', status: 409, codigo: 'mei_obrigatorio');
    }
    if (atual.status == StatusVerificacao.emAnalise && atual.analistaId != null && atual.analistaId != _eu?.id) {
      throw ErroApi('${atual.analistaNome ?? 'Outra pessoa'} está analisando este cadastro. Assuma a análise antes de decidir.');
    }
    _verificacoes = [
      for (final v in _verificacoes)
        if (v.id == id)
          v.comStatus(aprovar ? StatusVerificacao.aprovada : StatusVerificacao.recusada, motivo)
        else
          v,
    ];
    _registrar(aprovar ? 'verificacao.aprovada' : 'verificacao.recusada', 'verificacao:$id', motivo);
  }

  // ---------- exclusividade ----------

  ErroApi? falhaTratoErro;
  String falhaTratoResultado = 'ok';
  final chamadasFalhaTrato = <(String, String)>[];

  @override
  Future<({String resultado, int moedasDevolvidas})> registrarFalhaTrato(String exclusividadeId,
      {required String motivo}) async {
    chamadasFalhaTrato.add((exclusividadeId, motivo));
    await Future<void>.delayed(atraso);
    if (falhaTratoErro != null) throw falhaTratoErro!;
    return (resultado: falhaTratoResultado, moedasDevolvidas: 150);
  }

  final acoesDeConta = <({String acao, String? motivoUsuario, List<String> clausulas})>[];

  // ---------- contestação de disputa ----------

  static ContestacaoDisputa contestacaoDeExemplo({
    String status = 'aberta',
    String efeito = 'nenhum',
    String? analistaId,
    String? decididaPor,
    int original = 0,
    int vigente = 0,
    String? resposta,
    String? novaDecisao,
  }) =>
      ContestacaoDisputa(
        id: 'cd-1',
        protocolo: 'CD-EXEMPLO-1',
        pedidoId: 'ped-exemplo-1',
        disputaId: 'disp-1',
        contestanteId: 'cli-1',
        contestantePapel: 'cliente',
        oQueFaltou: 'A análise não viu as fotos (exemplo)',
        anexos: const ['arq-1'],
        canal: 'app',
        status: status,
        abertaEm: DateTime(2026, 11, 20),
        contestarAte: DateTime(2026, 11, 27),
        responderAte: DateTime(2026, 12, 4),
        atrasada: true,
        analistaId: analistaId,
        resposta: resposta,
        novaDecisao: novaDecisao,
        efeitoFinanceiro: efeito,
        valorCongeladoCentavos: 30000,
        decisaoOriginal: DecisaoResumida('liberar_tudo', original),
        decisaoVigente: DecisaoResumida('reembolso_parcial', vigente),
        decididaPor: decididaPor,
      );

  List<ContestacaoDisputa> contestacoesDisputa = [contestacaoDeExemplo()];
  ErroApi? falhaContestacao;
  final chamadasContestacao = <(String, Map<String, Object?>)>[];
  FiltroContestacoes? ultimoFiltroContestacoes;

  Future<ContestacaoDisputa> _cont(String acao, Map<String, Object?> dados) async {
    chamadasContestacao.add((acao, dados));
    await Future<void>.delayed(atraso);
    if (falhaContestacao != null) throw falhaContestacao!;
    return contestacoesDisputa.first;
  }

  @override
  Future<PaginaRemota<ContestacaoDisputa>> listarContestacoesDisputa(FiltroContestacoes filtro,
      {int deslocamento = 0, int limite = 50}) {
    ultimoFiltroContestacoes = filtro;
    return _ler(() => _pagina(contestacoesDisputa, deslocamento, limite), const PaginaRemota([], 0));
  }

  @override
  Future<ContestacaoDisputa> obterContestacaoDisputa(String id) {
    ContestacaoDisputa achar() => contestacoesDisputa.firstWhere((c) => c.id == id);
    return _ler(achar, achar());
  }

  @override
  Future<({ContestacaoDisputa contestacao, bool repetida})> registrarContestacaoDisputa(
          {required String pedidoId,
          required String contestanteId,
          required String chamadoId,
          required String oQueFaltou,
          List<String> anexos = const []}) async =>
      (
        contestacao: await _cont('registrar', {
          'pedido': pedidoId,
          'contestante': contestanteId,
          'chamado': chamadoId,
          'texto': oQueFaltou,
          'anexos': anexos,
        }),
        repetida: false,
      );

  @override
  Future<ContestacaoDisputa> decidirContestacaoDisputa(String id,
          {required String resultado,
          required String resposta,
          String? novaDecisao,
          int? novoValorReembolsoCentavos}) =>
      _cont('decidir', {
        'resultado': resultado,
        'resposta': resposta,
        'nova': novaDecisao,
        'valor': novoValorReembolsoCentavos,
      });

  @override
  Future<ContestacaoDisputa> aprovarContestacaoDisputa(String id, {required bool aprovar, required String motivo}) =>
      _cont('aprovacao', {'aprovar': aprovar, 'motivo': motivo});

  // ---------- regresso ----------

  static Regresso regressoDeExemplo({String status = 'proposta', String por = 'outra-pessoa'}) => Regresso(
        id: 'reg-1',
        pedidoId: 'ped-exemplo-1',
        profissionalId: 'pro-1',
        referencia: '0f8fad5b-d9cb-469f-a165-70867728950e',
        valorCentavos: 20050,
        motivo: 'Dano pago ao cliente (exemplo)',
        status: status,
        propostaPor: por,
        propostaEm: DateTime(2026, 11, 25),
      );

  List<Regresso> regressos = [regressoDeExemplo()];
  ErroApi? falhaRegresso;
  final chamadasRegresso = <(String, Map<String, Object?>)>[];
  String resultadoRegresso = 'ok';
  String? ultimoStatusRegresso;

  Future<Regresso> _reg(String acao, Map<String, Object?> dados) async {
    chamadasRegresso.add((acao, dados));
    await Future<void>.delayed(atraso);
    if (falhaRegresso != null) throw falhaRegresso!;
    return regressos.first;
  }

  @override
  Future<PaginaRemota<Regresso>> listarRegressos({String? status, int deslocamento = 0, int limite = 50}) {
    ultimoStatusRegresso = status;
    return _ler(() => _pagina(regressos, deslocamento, limite), const PaginaRemota([], 0));
  }

  @override
  Future<({String resultado, Regresso proposta})> proporRegresso(
          {required String pedidoId,
          required String referencia,
          required int valorCentavos,
          required String motivo}) async =>
      (
        proposta: await _reg('propor',
            {'pedido': pedidoId, 'referencia': referencia, 'valor': valorCentavos, 'motivo': motivo}),
        resultado: resultadoRegresso,
      );

  @override
  Future<({String resultado, Regresso proposta, bool avisado})> aprovarRegresso(String id) async =>
      (proposta: await _reg('aprovar', {'id': id}), resultado: resultadoRegresso, avisado: avisoDaCompensacao);

  @override
  Future<({String resultado, Regresso proposta})> recusarRegresso(String id, {required String motivo}) async =>
      (proposta: await _reg('recusar', {'id': id, 'motivo': motivo}), resultado: resultadoRegresso);

  // ---------- incidentes ----------

  static Incidente incidenteDeExemplo(
          {String status = 'aberto', DateTime? cautelaAte, List<MedidaIncidente> medidas = const [], bool atrasada = false}) =>
      Incidente(
        id: 'inc-1',
        protocolo: 'INC-2026-000001',
        canal: 'telefone',
        tipo: 'furto_roubo',
        descricao: 'Sumiu um objeto (exemplo)',
        contato: '31 0000-0000',
        pedidoId: 'ped-exemplo-1',
        status: status,
        abertoEm: DateTime(2026, 11, 20),
        cautelaAte: cautelaAte ?? DateTime(2099, 1, 1),
        medidas: medidas,
        cautelaAtrasada: atrasada,
      );

  List<Incidente> incidentes = [incidenteDeExemplo()];
  ErroApi? falhaIncidente;
  final chamadasIncidente = <(String, Map<String, Object?>)>[];
  String? ultimoStatusIncidente;

  Future<Incidente> _inc(String acao, Map<String, Object?> dados) async {
    chamadasIncidente.add((acao, dados));
    await Future<void>.delayed(atraso);
    if (falhaIncidente != null) throw falhaIncidente!;
    return incidentes.isEmpty ? incidenteDeExemplo() : incidentes.first;
  }

  @override
  Future<PaginaRemota<Incidente>> listarIncidentes(
      {String? status, String? pedidoId, int deslocamento = 0, int limite = 50}) {
    ultimoStatusIncidente = status;
    return _ler(() => _pagina(incidentes, deslocamento, limite), const PaginaRemota([], 0));
  }

  @override
  Future<Incidente> obterIncidente(String id) {
    Incidente achar() => incidentes.firstWhere((i) => i.id == id);
    return _ler(achar, achar());
  }

  bool incidenteRepetido = false;

  @override
  Future<({Incidente incidente, bool repetido})> registrarIncidente(
          {required String tipo,
          required String descricao,
          required String contato,
          required String canal,
          String? pedidoId}) async =>
      (
        incidente: await _inc('registrar',
            {'tipo': tipo, 'descricao': descricao, 'contato': contato, 'canal': canal, 'pedido': pedidoId}),
        repetido: incidenteRepetido,
      );

  @override
  Future<Incidente> adicionarMedidaIncidente(String id, {required String tipo, required String descricao}) =>
      _inc('medida', {'tipo': tipo, 'descricao': descricao});

  @override
  Future<Incidente> mudarStatusIncidente(String id, String status) => _inc('status', {'status': status});

  @override
  Future<Incidente> encerrarIncidente(String id, {required String desfecho}) =>
      _inc('encerrar', {'desfecho': desfecho});

  // ---------- moderação de avaliações ----------

  static RevisaoAvaliacao revisaoAvaliacaoDeExemplo({
    String id = 'rev-1',
    String protocolo = 'REV-2026-0001',
    String avaliacaoId = 'aval-1',
    String tipo = 'revisao',
    String status = 'aberta',
    String? ocultacaoId,
    DateTime? responderAte,
  }) =>
      RevisaoAvaliacao(
        id: id,
        protocolo: protocolo,
        avaliacaoId: avaliacaoId,
        tipo: tipo,
        ocultacaoId: ocultacaoId,
        solicitanteId: 'usr-1',
        justificativa: 'Avaliação contém ofensa sem relação com o serviço (exemplo).',
        anexos: const ['print-1.png'],
        canal: 'app',
        abertaEm: DateTime(2026, 11, 20, 10),
        responderAte: responderAte ?? DateTime(2027, 1, 10, 10),
        status: status,
      );

  static OcultacaoAvaliacao ocultacaoAvaliacaoDeExemplo(
          {String avaliacaoId = 'aval-1', String motivo = 'ofensa_ou_ilegal'}) =>
      OcultacaoAvaliacao(
        id: 'ocu-1',
        avaliacaoId: avaliacaoId,
        motivo: motivo,
        explicacao: 'Explicação registrada pela moderação (exemplo).',
        analistaId: 'u1',
        ocultadaEm: DateTime(2026, 11, 21, 10),
        statusAnterior: 'publicada',
      );

  late List<RevisaoAvaliacao> revisoesAvaliacao = [revisaoAvaliacaoDeExemplo()];
  final List<(String, Map<String, Object?>)> chamadasAvaliacao = [];
  Object? falhaAvaliacao;
  Object? falhaListaAvaliacao;
  String? ultimoStatusRevisaoAvaliacao;
  String? ultimoAvaliacaoIdFiltro;

  @override
  Future<PaginaRemota<RevisaoAvaliacao>> listarRevisoesAvaliacao(
      {String? status, String? avaliacaoId, int deslocamento = 0, int limite = 50}) async {
    ultimoStatusRevisaoAvaliacao = status;
    ultimoAvaliacaoIdFiltro = avaliacaoId;
    await Future<void>.delayed(atraso);
    if (falhaListaAvaliacao != null) throw falhaListaAvaliacao!;
    if (erro) throw const ErroApi('Não foi possível falar com o servidor.');
    return _pagina(revisoesAvaliacao, deslocamento, limite);
  }

  @override
  Future<RevisaoAvaliacao> analisarRevisaoAvaliacao(String revisaoId) async {
    chamadasAvaliacao.add(('analisar', {'id': revisaoId}));
    await Future<void>.delayed(atraso);
    if (falhaAvaliacao != null) throw falhaAvaliacao!;
    return revisoesAvaliacao.isEmpty ? revisaoAvaliacaoDeExemplo(status: 'em_analise') : revisoesAvaliacao.first;
  }

  @override
  Future<RevisaoAvaliacao> decidirRevisaoAvaliacao(
    String revisaoId, {
    required String status,
    required String resposta,
    String? ocultarMotivo,
    String? mesmoAnalistaJustificativa,
    String? justificativaAdiamento,
  }) async {
    ultimoAdiamento = justificativaAdiamento;
    chamadasAvaliacao.add((
      'decidir',
      {
        'id': revisaoId,
        'status': status,
        'resposta': resposta,
        'ocultar_motivo': ocultarMotivo,
        'mesmo_analista_justificativa': mesmoAnalistaJustificativa,
      },
    ));
    await Future<void>.delayed(atraso);
    if (falhaAvaliacao != null) throw falhaAvaliacao!;
    return revisoesAvaliacao.isEmpty ? revisaoAvaliacaoDeExemplo(status: status) : revisoesAvaliacao.first;
  }

  @override
  Future<OcultacaoAvaliacao> ocultarAvaliacao(
    String avaliacaoId, {
    required String motivo,
    required String explicacao,
    String? justificativaAdiamento,
  }) async {
    ultimoAdiamento = justificativaAdiamento;
    chamadasAvaliacao.add(('ocultar', {'avaliacao_id': avaliacaoId, 'motivo': motivo, 'explicacao': explicacao}));
    await Future<void>.delayed(atraso);
    if (falhaAvaliacao != null) throw falhaAvaliacao!;
    return ocultacaoAvaliacaoDeExemplo(avaliacaoId: avaliacaoId, motivo: motivo);
  }

  String? ultimoAdiamento;

  /// O que o servidor devolve no aviso ao autor; por padrão, avisado agora.
  DateTime? autorAvisadoEm = DateTime.utc(2026, 11, 27, 15);

  @override
  Future<OcultacaoAvaliacao> avisarAutorAvaliacao(String avaliacaoId) async {
    chamadasAvaliacao.add(('avisar-autor', {'avaliacao_id': avaliacaoId}));
    await Future<void>.delayed(atraso);
    if (falhaAvaliacao != null) throw falhaAvaliacao!;
    return ocultacaoAvaliacaoDeExemplo(avaliacaoId: avaliacaoId);
  }

  @override
  Future<OcultacaoAvaliacao> reverterOcultacaoAvaliacao(String avaliacaoId, {required String motivo}) async {
    chamadasAvaliacao.add(('reverter', {'avaliacao_id': avaliacaoId, 'motivo': motivo}));
    await Future<void>.delayed(atraso);
    if (falhaAvaliacao != null) throw falhaAvaliacao!;
    return ocultacaoAvaliacaoDeExemplo(avaliacaoId: avaliacaoId);
  }

  // ---------- pedidos de titular LGPD ----------

  static PedidoTitularLgpd pedidoLgpdDeExemplo({
    String id = 'lgpd-1',
    String protocolo = 'LGPD-2026-0001',
    String tipo = 'acesso',
    String status = 'aberto',
    String? decisaoAutomatizada,
    DateTime? responderAte,
  }) =>
      PedidoTitularLgpd(
        id: id,
        protocolo: protocolo,
        usuarioId: 'usr-1',
        contato: 'titular@teste.local',
        tipo: tipo,
        decisaoAutomatizada: decisaoAutomatizada,
        descricao: 'Solicitação de cópia dos dados pessoais (exemplo).',
        canal: 'app',
        abertoEm: DateTime(2026, 11, 20, 10),
        responderAte: responderAte ?? DateTime(2027, 1, 10, 10),
        status: status,
      );

  late List<PedidoTitularLgpd> pedidosLgpd = [pedidoLgpdDeExemplo()];
  final List<(String, Map<String, Object?>)> chamadasLgpd = [];
  Object? falhaLgpd;
  Object? falhaListaLgpd;
  String? ultimoStatusLgpd;
  String? ultimoTipoLgpd;
  String? ultimoUsuarioLgpd;

  @override
  Future<PaginaRemota<PedidoTitularLgpd>> listarPedidosLgpd(
      {String? status, String? tipo, String? usuarioId, int deslocamento = 0, int limite = 50}) async {
    ultimoStatusLgpd = status;
    ultimoTipoLgpd = tipo;
    ultimoUsuarioLgpd = usuarioId;
    await Future<void>.delayed(atraso);
    if (falhaListaLgpd != null) throw falhaListaLgpd!;
    if (erro) throw const ErroApi('Não foi possível falar com o servidor.');
    return _pagina(pedidosLgpd, deslocamento, limite);
  }

  @override
  Future<PedidoTitularLgpd> analisarPedidoLgpd(String pedidoId) async {
    chamadasLgpd.add(('analisar', {'id': pedidoId}));
    await Future<void>.delayed(atraso);
    if (falhaLgpd != null) throw falhaLgpd!;
    return pedidosLgpd.isEmpty ? pedidoLgpdDeExemplo(status: 'em_analise') : pedidosLgpd.first;
  }

  @override
  Future<PedidoTitularLgpd> responderPedidoLgpd(
    String pedidoId, {
    required String status,
    required String resposta,
    String? motivoNaoAtendido,
    String? criteriosInformados,
  }) async {
    chamadasLgpd.add((
      'responder',
      {
        'id': pedidoId,
        'status': status,
        'resposta': resposta,
        'motivo_nao_atendido': motivoNaoAtendido,
        'criterios_informados': criteriosInformados,
      },
    ));
    await Future<void>.delayed(atraso);
    if (falhaLgpd != null) throw falhaLgpd!;
    return pedidosLgpd.isEmpty ? pedidoLgpdDeExemplo(status: status) : pedidosLgpd.first;
  }

  // ---------- contestação de materiais ----------

  static ContestacaoMaterial contestacaoMaterialDeExemplo({
    String status = 'aberta',
    int? valorReconhecidoCentavos,
    String efeitoFinanceiro = 'nenhum',
    DateTime? responderAte,
  }) =>
      ContestacaoMaterial(
        id: 'cm-1',
        protocolo: 'MAT-2026-0001',
        pedidoId: 'ped-1',
        notaId: 'nota-1',
        clienteId: 'cli-1',
        motivo: 'nao_comprovado',
        descricao: 'Não recebi comprovante do material cobrado (exemplo).',
        valorContestadoCentavos: 15000,
        abertaEm: DateTime(2026, 11, 20, 10),
        responderAte: responderAte ?? DateTime(2099, 1, 1, 10),
        status: status,
        valorReconhecidoCentavos: valorReconhecidoCentavos,
        efeitoFinanceiro: efeitoFinanceiro,
      );

  late List<ContestacaoMaterial> contestacoesMaterial = [contestacaoMaterialDeExemplo()];
  final List<(String, Map<String, Object?>)> chamadasMaterial = [];
  Object? falhaMaterial;
  Object? falhaListaMaterial;

  @override
  Future<PaginaRemota<ContestacaoMaterial>> listarContestacoesMaterial(
      {String? status, String? pedidoId, int deslocamento = 0, int limite = 50}) async {
    await Future<void>.delayed(atraso);
    if (falhaListaMaterial != null) throw falhaListaMaterial!;
    if (erro) throw const ErroApi('Não foi possível falar com o servidor.');
    return _pagina(contestacoesMaterial, deslocamento, limite);
  }

  List<AnexoMaterial> anexosMaterial = const [
    AnexoMaterial(
      tipo: 'nota_material',
      enviadoPor: 'profissional',
      url: 'https://exemplo.supabase.co/ver/nota-1',
      tipoConteudo: 'image/jpeg',
      expiraEmSegundos: 300,
    ),
    AnexoMaterial(tipo: 'contestacao', enviadoPor: 'cliente'),
  ];
  Object? falhaAnexosMaterial;

  @override
  Future<List<AnexoMaterial>> abrirAnexosContestacaoMaterial(String contestacaoId, {required String motivo}) async {
    chamadasMaterial.add(('anexos', {'id': contestacaoId, 'motivo': motivo}));
    await Future<void>.delayed(atraso);
    if (falhaAnexosMaterial != null) throw falhaAnexosMaterial!;
    return anexosMaterial;
  }

  // ---------- foto de perfil e biografia ----------

  PerfilConteudo conteudoPerfil = const PerfilConteudo();
  final List<(String, String, Map<String, Object?>)> chamadasPerfil = [];
  int leiturasPerfil = 0;
  Object? falhaListaPerfil;
  Object? falhaRemoverPerfil;
  bool perfilJaRemovido = false;

  @override
  Future<PerfilConteudo> verConteudoPerfil(String usuarioId) async {
    leiturasPerfil++;
    if (falhaListaPerfil != null) throw falhaListaPerfil!;
    return conteudoPerfil;
  }

  Future<bool> _removerPerfil(String tipo, String id, String motivo, String? nota) async {
    chamadasPerfil.add((tipo, id, {'motivo': motivo, 'nota': nota}));
    if (falhaRemoverPerfil != null) throw falhaRemoverPerfil!;
    return perfilJaRemovido;
  }

  @override
  Future<bool> removerFotoPerfil(String usuarioId, String uploadId, {required String motivo, String? notaInterna}) =>
      _removerPerfil('foto', uploadId, motivo, notaInterna);

  @override
  Future<bool> removerBio(String usuarioId, String bioId, {required String motivo, String? notaInterna}) =>
      _removerPerfil('bio', bioId, motivo, notaInterna);

  // ---------- fotos de portfólio ----------

  static FotoPortfolio fotoDeExemplo(
          {String id = 'foto-1', bool removida = false, String? url = 'https://exemplo.supabase.co/ver/foto-1'}) =>
      FotoPortfolio(
        uploadId: id,
        estado: removida ? 'removida' : 'visivel',
        url: url,
        tipoConteudo: 'image/jpeg',
        enviadaEm: DateTime(2026, 11, 20, 10),
        medidaId: removida ? 'med-foto' : null,
        removidaEm: removida ? DateTime(2026, 11, 28, 10) : null,
      );

  List<FotoPortfolio> fotosPortfolio = [fotoDeExemplo()];
  bool portfolioTemMais = false;
  final List<(String, Map<String, Object?>)> chamadasPortfolio = [];
  int leiturasPortfolio = 0;
  Object? falhaListaPortfolio;
  Object? falhaRemoverFoto;
  bool fotoJaRemovida = false;

  @override
  Future<PortfolioProfissional> listarPortfolio(String profissionalId, {int limite = 100}) async {
    leiturasPortfolio++;
    await Future<void>.delayed(atraso);
    if (falhaListaPortfolio != null) throw falhaListaPortfolio!;
    return PortfolioProfissional(fotos: fotosPortfolio, temMais: portfolioTemMais, urlExpiraEmSegundos: 300);
  }

  @override
  Future<bool> removerFotoPortfolio(String uploadId, {required String motivo, String? notaInterna}) async {
    chamadasPortfolio.add((uploadId, {'motivo': motivo, 'nota': notaInterna}));
    await Future<void>.delayed(atraso);
    if (falhaRemoverFoto != null) throw falhaRemoverFoto!;
    return fotoJaRemovida;
  }

  // ---------- textos do portfólio ----------

  static TextoPortfolio textoDeExemplo({bool removido = false, bool noPerfil = true}) => TextoPortfolio(
        textoId: 'txt-1',
        estado: removido ? 'removido' : 'visivel',
        noPerfil: noPerfil,
        titulo: noPerfil ? 'Reforma de cozinha (exemplo)' : null,
        descricao: noPerfil ? 'Troca de piso e pintura (exemplo).' : null,
        medidaId: removido ? 'med-texto' : null,
        removidoEm: removido ? DateTime(2026, 11, 29, 10) : null,
        aviso: removido ? 'Item de texto removido do seu portfólio. Título: "Reforma de cozinha (exemplo)".' : null,
      );

  List<TextoPortfolio> textosPortfolio = [];
  final List<(String, String, Map<String, Object?>)> chamadasTexto = [];
  int leiturasTexto = 0;
  Object? falhaListaTextos;
  Object? falhaRemoverTexto;
  bool textoJaRemovido = false;

  @override
  Future<List<TextoPortfolio>> listarTextosPortfolio(String profissionalId) async {
    leiturasTexto++;
    await Future<void>.delayed(atraso);
    if (falhaListaTextos != null) throw falhaListaTextos!;
    return textosPortfolio;
  }

  @override
  Future<bool> removerTextoPortfolio(String profissionalId, String textoId,
      {required String motivo, String? notaInterna}) async {
    chamadasTexto.add((profissionalId, textoId, {'motivo': motivo, 'nota': notaInterna}));
    await Future<void>.delayed(atraso);
    if (falhaRemoverTexto != null) throw falhaRemoverTexto!;
    return textoJaRemovido;
  }

  // ---------- guarda de retenção ----------

  static GuardaPedido guardaDeExemplo({String id = 'g-1', bool aberta = true}) => GuardaPedido(
        id: id,
        pedidoId: 'ped-1',
        tipo: 'processo',
        motivo: 'Processo judicial em andamento (exemplo).',
        aberta: aberta,
        criadaPor: 'usr-dpo',
        criadaEm: DateTime.utc(2026, 11, 20, 13),
        encerradaEm: aberta ? null : DateTime.utc(2026, 11, 25, 13),
        encerradaPor: aberta ? null : 'usr-dpo',
      );

  List<GuardaPedido> guardasPedido = [guardaDeExemplo()];
  RetencaoPedido retencaoPedido = const RetencaoPedido(
      pedidoId: 'ped-1', situacao: 'bloqueado', prazoAnos: 5, bloqueios: ['guarda_pedido', 'disputa_aberta']);
  final List<(String, Map<String, Object?>)> chamadasGuarda = [];
  Object? falhaGuarda;
  Object? falhaListaGuardas;
  Object? falhaRetencao;
  bool guardaRepetida = false;

  @override
  Future<List<GuardaPedido>> listarGuardasPedido(String pedidoId) async {
    await Future<void>.delayed(atraso);
    if (falhaListaGuardas != null) throw falhaListaGuardas!;
    return guardasPedido;
  }

  @override
  Future<RetencaoPedido> obterRetencaoPedido(String pedidoId) async {
    await Future<void>.delayed(atraso);
    if (falhaRetencao != null) throw falhaRetencao!;
    return retencaoPedido;
  }

  @override
  Future<({GuardaPedido guarda, bool repetida})> abrirGuardaPedido(String pedidoId,
      {required String tipo, required String motivo}) async {
    chamadasGuarda.add(('abrir', {'pedido': pedidoId, 'tipo': tipo, 'motivo': motivo}));
    await Future<void>.delayed(atraso);
    if (falhaGuarda != null) throw falhaGuarda!;
    return (guarda: guardaDeExemplo(), repetida: guardaRepetida);
  }

  @override
  Future<GuardaPedido> encerrarGuardaPedido(String pedidoId, String guardaId, {required String motivo}) async {
    chamadasGuarda.add(('encerrar', {'pedido': pedidoId, 'guarda': guardaId, 'motivo': motivo}));
    await Future<void>.delayed(atraso);
    if (falhaGuarda != null) throw falhaGuarda!;
    return guardaDeExemplo(id: guardaId, aberta: false);
  }

  @override
  Future<ContestacaoMaterial> aprovarFinanceiroContestacaoMaterial(String contestacaoId,
      {required String motivo}) async {
    chamadasMaterial.add(('aprovar-financeiro', {'id': contestacaoId, 'motivo': motivo}));
    await Future<void>.delayed(atraso);
    if (falhaMaterial != null) throw falhaMaterial!;
    return contestacaoMaterialDeExemplo(
        status: 'parcial', valorReconhecidoCentavos: 5000, efeitoFinanceiro: 'pendente_financeiro');
  }

  /// Valores de exemplo: o painel só mostra o que a API devolve.
  EstornoMaterial? estornoMaterial;

  @override
  Future<EstornoMaterial> executarEstornoMaterial(String contestacaoId,
      {required String motivo, required bool materialPagoNoApp}) async {
    chamadasMaterial.add(
        ('executar-estorno', {'id': contestacaoId, 'motivo': motivo, 'pago_no_app': materialPagoNoApp}));
    await Future<void>.delayed(atraso);
    if (falhaMaterial != null) throw falhaMaterial!;
    return estornoMaterial ??
        EstornoMaterial(
          resultado: 'ok',
          contestacao: contestacaoMaterialDeExemplo(
              status: 'parcial', valorReconhecidoCentavos: 5000, efeitoFinanceiro: 'executado'),
          valorReconhecidoCentavos: 5000,
          valorRetidoCentavos: 3000,
          valorCompensacaoCentavos: 2000,
          custoParcelamentoCentavos: 150,
          totalEstornadoCentavos: 5150,
          compensacaoId: 'comp-1',
          profissionalAvisado: true,
        );
  }

  @override
  Future<ContestacaoMaterial> analisarContestacaoMaterial(String contestacaoId) async {
    chamadasMaterial.add(('analisar', {'id': contestacaoId}));
    await Future<void>.delayed(atraso);
    if (falhaMaterial != null) throw falhaMaterial!;
    return contestacaoMaterialDeExemplo(status: 'em_analise');
  }

  @override
  Future<ContestacaoMaterial> decidirContestacaoMaterial(String contestacaoId,
      {required String status, required String resposta, int? valorReconhecidoCentavos}) async {
    chamadasMaterial.add((
      'decidir',
      {'id': contestacaoId, 'status': status, 'resposta': resposta, 'valor': valorReconhecidoCentavos},
    ));
    await Future<void>.delayed(atraso);
    if (falhaMaterial != null) throw falhaMaterial!;
    return contestacaoMaterialDeExemplo(status: status, valorReconhecidoCentavos: valorReconhecidoCentavos);
  }

  // ---------- retorno de conta e impedimentos ----------

  static PedidoRetornoConta retornoContaDeExemplo({
    String id = 'ret-1',
    String protocolo = 'RET-2026-0001',
    String status = 'aberto',
    bool riscoIdentificado = false,
  }) =>
      PedidoRetornoConta(
        id: id,
        protocolo: protocolo,
        usuarioId: 'usr-1',
        medidaId: 'med-1',
        justificativaUsuario: 'Regularizei minha situação e peço reavaliação da conta (exemplo).',
        canal: 'app',
        status: status,
        solicitadoEm: DateTime(2026, 11, 20, 10),
        prazoDiasAplicado: 180,
        elegivelAPartirDe: DateTime(2026, 11, 1, 10),
        riscoIdentificado: riscoIdentificado,
      );

  static ImpedimentoCadastro impedimentoDeExemplo({
    String id = 'imp-1',
    String medidaId = 'med-1',
    DateTime? revogadoEm,
  }) =>
      ImpedimentoCadastro(
        id: id,
        medidaId: medidaId,
        tipoIdentificador: 'cpf',
        criadoPor: 'u1',
        criadoEm: DateTime(2026, 10, 1, 10),
        revogadoEm: revogadoEm,
      );

  late List<PedidoRetornoConta> retornosConta = [retornoContaDeExemplo()];
  late List<ImpedimentoCadastro> impedimentosConta = [impedimentoDeExemplo()];
  final List<(String, Map<String, Object?>)> chamadasRetorno = [];
  Object? falhaRetorno;
  Object? falhaListaRetorno;
  String? ultimoStatusRetorno;
  String? ultimoUsuarioRetorno;
  String? ultimaMedidaImpedimento;
  bool? ultimoApenasAtivosImpedimento;

  @override
  Future<PaginaRemota<PedidoRetornoConta>> listarRetornosConta(
      {String? status, String? usuarioId, int deslocamento = 0, int limite = 50}) async {
    ultimoStatusRetorno = status;
    ultimoUsuarioRetorno = usuarioId;
    await Future<void>.delayed(atraso);
    if (falhaListaRetorno != null) throw falhaListaRetorno!;
    if (erro) throw const ErroApi('Não foi possível falar com o servidor.');
    return _pagina(retornosConta, deslocamento, limite);
  }

  @override
  Future<PedidoRetornoConta> analisarRetornoConta(String retornoId) async {
    chamadasRetorno.add(('analisar', {'id': retornoId}));
    await Future<void>.delayed(atraso);
    if (falhaRetorno != null) throw falhaRetorno!;
    return retornosConta.isEmpty ? retornoContaDeExemplo(status: 'em_analise') : retornosConta.first;
  }

  @override
  Future<PedidoRetornoConta> aprovarRetornoConta(String retornoId, {required String motivo}) async {
    chamadasRetorno.add(('aprovar', {'id': retornoId, 'motivo': motivo, 'risco_identificado': false}));
    await Future<void>.delayed(atraso);
    if (falhaRetorno != null) throw falhaRetorno!;
    return retornosConta.isEmpty ? retornoContaDeExemplo(status: 'aprovado') : retornosConta.first;
  }

  @override
  Future<PedidoRetornoConta> recusarRetornoConta(String retornoId,
      {required String motivo, required bool riscoIdentificado}) async {
    chamadasRetorno.add(('recusar', {'id': retornoId, 'motivo': motivo, 'risco_identificado': riscoIdentificado}));
    await Future<void>.delayed(atraso);
    if (falhaRetorno != null) throw falhaRetorno!;
    return retornosConta.isEmpty ? retornoContaDeExemplo(status: 'recusado') : retornosConta.first;
  }

  @override
  Future<PaginaRemota<ImpedimentoCadastro>> listarImpedimentosConta(
      {String? medidaId, bool apenasAtivos = false, int deslocamento = 0, int limite = 50}) async {
    ultimaMedidaImpedimento = medidaId;
    ultimoApenasAtivosImpedimento = apenasAtivos;
    await Future<void>.delayed(atraso);
    if (falhaListaRetorno != null) throw falhaListaRetorno!;
    if (erro) throw const ErroApi('Não foi possível falar com o servidor.');
    return _pagina(impedimentosConta, deslocamento, limite);
  }

  @override
  Future<ImpedimentoCadastro> revogarImpedimentoConta(String impedimentoId, {required String motivo}) async {
    chamadasRetorno.add(('revogar', {'id': impedimentoId, 'motivo': motivo}));
    await Future<void>.delayed(atraso);
    if (falhaRetorno != null) throw falhaRetorno!;
    return impedimentosConta.isEmpty ? impedimentoDeExemplo() : impedimentosConta.first;
  }

  // ---------- compensações ----------

  static Compensacao compensacaoDeExemplo(
          {String status = 'aberta', DateTime? avisadoEm, String origem = 'disputa', bool podeCancelar = true}) =>
      Compensacao(
        podeCancelar: podeCancelar,
        id: 'comp-div-1',
        pedidoId: 'ped-exemplo-1',
        origem: origem,
        valorCentavos: 15050,
        compensadoCentavos: 5000,
        restanteCentavos: 10050,
        motivo: 'Serviço refeito por terceiro (exemplo)',
        status: status,
        criadaEm: DateTime(2026, 11, 25),
        avisadoEm: avisadoEm,
      );

  List<Compensacao> compensacoes = [compensacaoDeExemplo()];
  ErroApi? falhaCompensacao;
  final chamadasCompensacao = <(String, Map<String, Object?>)>[];
  String resultadoCompensacao = 'ok';
  bool avisoDaCompensacao = true;
  String? ultimoStatusCompensacao;
  bool? ultimaRevisaoPendente;

  Future<Compensacao> _comp(String acao, Map<String, Object?> dados) async {
    chamadasCompensacao.add((acao, dados));
    await Future<void>.delayed(atraso);
    if (falhaCompensacao != null) throw falhaCompensacao!;
    return compensacoes.first;
  }

  @override
  Future<PaginaRemota<Compensacao>> listarCompensacoes(
      {String? profissionalId,
      String? pedidoId,
      String? status,
      bool revisaoPendente = false,
      int deslocamento = 0,
      int limite = 50}) {
    ultimoStatusCompensacao = status;
    ultimaRevisaoPendente = revisaoPendente;
    return _ler(() => _pagina(compensacoes, deslocamento, limite), const PaginaRemota([], 0));
  }

  @override
  Future<({String resultado, Compensacao compensacao, bool avisado})> registrarCompensacao(
          {required String pedidoId, String? contestacaoId, required int valorCentavos, required String motivo}) async =>
      (
        compensacao: await _comp('registrar',
            {'pedido': pedidoId, 'contestacao': contestacaoId, 'valor': valorCentavos, 'motivo': motivo}),
        resultado: resultadoCompensacao,
        avisado: avisoDaCompensacao,
      );

  @override
  Future<({Compensacao compensacao, bool avisado})> avisarCompensacao(String id) async =>
      (compensacao: await _comp('avisar', {'id': id}), avisado: avisoDaCompensacao);

  @override
  Future<({String resultado, int devolvidoCentavos, Compensacao compensacao})> reduzirCompensacao(String id,
          {required String contestacaoId, required int novoValorCentavos, required String motivo}) async =>
      (
        compensacao: await _comp(
            'reduzir', {'id': id, 'contestacao': contestacaoId, 'valor': novoValorCentavos, 'motivo': motivo}),
        resultado: resultadoCompensacao,
        devolvidoCentavos: 1000,
      );

  @override
  Future<({String resultado, int devolvidoCentavos, Compensacao compensacao})> cancelarCompensacao(String id,
          {required String motivo}) async =>
      (
        compensacao: await _comp('cancelar', {'id': id, 'motivo': motivo}),
        resultado: resultadoCompensacao,
        devolvidoCentavos: 5000,
      );

  /// Faz a leitura de conversa voltar sem nenhuma conversa.
  bool conversaVazia = false;

  // ---------- exclusividades e medidas ----------

  List<ExclusividadeCliente> exclusividades = [
    ExclusividadeCliente(
      id: '0f8fad5b-d9cb-469f-a165-70867728950e',
      pedidoId: 'ped-exemplo-1',
      clienteId: 'cli-1',
      clienteNome: 'Ana (exemplo)',
      profissionalId: 'pro-1',
      profissionalNome: 'Beto (exemplo)',
      status: 'cancelada',
      moedas: 150,
      estornada: false,
      criadaEm: DateTime(2026, 11, 20),
    ),
  ];
  ({String? pedidoId, String? clienteId, String? status})? ultimoFiltroExclusividades;

  @override
  Future<PaginaRemota<ExclusividadeCliente>> listarExclusividades(
      {String? pedidoId, String? clienteId, String? status, int deslocamento = 0, int limite = 20}) {
    ultimoFiltroExclusividades = (pedidoId: pedidoId, clienteId: clienteId, status: status);
    return _ler(() => _pagina(exclusividades, deslocamento, limite), const PaginaRemota([], 0));
  }

  List<Medida> medidas = [medidaDeExemplo()];
  ErroApi? falhaMedida;
  final chamadasMedida = <(String, Map<String, Object?>)>[];
  NovaMedida? ultimaMedida;
  bool medidaRepetida = false;

  static Medida medidaDeExemplo({String? aplicadaPor, ContestacaoMedida? contestacao}) => Medida(
        id: 'med-1',
        protocolo: 'MED-EXEMPLO-1',
        usuarioId: 'u-101',
        usuarioNome: 'Paulo (exemplo)',
        tipo: 'suspensao',
        motivoAoUsuario: 'Texto que o usuário lê (exemplo)',
        motivoCompleto: 'Texto que o usuário lê (exemplo)',
        clausulas: const ['9.2'],
        inicioEm: DateTime(2026, 11, 20),
        fimEm: DateTime(2026, 12, 20),
        efeito: 'Efeito (exemplo)',
        comoContestar: 'Como contestar (exemplo)',
        vigente: true,
        notaInterna: 'Nota só da equipe (exemplo)',
        aplicadaPor: aplicadaPor,
        contestacao: contestacao,
      );

  Future<Medida> _med(String acao, Map<String, Object?> dados) async {
    chamadasMedida.add((acao, dados));
    await Future<void>.delayed(atraso);
    if (falhaMedida != null) throw falhaMedida!;
    return medidas.first;
  }

  @override
  Future<PaginaRemota<Medida>> listarMedidas(FiltroMedidas filtro, {int deslocamento = 0, int limite = 50}) =>
      _ler(() => _pagina(medidas, deslocamento, limite), const PaginaRemota([], 0));

  @override
  Future<Medida> obterMedida(String id) {
    Medida achar() => medidas.firstWhere((m) => m.id == id);
    return _ler(achar, achar());
  }

  @override
  Future<({Medida medida, bool repetida})> aplicarMedida(NovaMedida nova) async {
    ultimaMedida = nova;
    return (medida: await _med('aplicar', {}), repetida: medidaRepetida);
  }

  @override
  Future<Medida> reverterMedida(String id, {required String motivo}) => _med('reverter', {'motivo': motivo});

  @override
  Future<Medida> registrarContestacaoMedida(String id, {required String versao, List<String> anexos = const []}) =>
      _med('contestacao', {'versao': versao, 'anexos': anexos});

  /// Ordem das chamadas de arquivo, para conferir pedir -> PUT -> concluir.
  final chamadasArquivo = <(String, Map<String, Object?>)>[];
  ErroApi? falhaEnvio;
  ErroApi? falhaConcluir;

  List<ArquivoComprovante> comprovantes = [comprovanteDeExemplo('comp-1')];

  static ArquivoComprovante comprovanteDeExemplo(String id, {String por = 'profissional'}) => ArquivoComprovante(
        arquivoId: id,
        finalidade: 'disputa',
        enviadoPor: por,
        tipoConteudo: 'image/jpeg',
        tamanhoBytes: 2048,
        enviadoEm: DateTime(2026, 11, 20),
        url: 'https://exemplo.supabase.co/ver/$id',
        expiraEmSegundos: 300,
      );

  @override
  Future<List<ArquivoComprovante>> listarComprovantes(String pedidoId, {required String motivo}) async {
    chamadasArquivo.add(('listar', {'pedido': pedidoId, 'motivo': motivo}));
    return [...comprovantes];
  }

  @override
  Future<EnvioAssinado> pedirEnvioComprovante(String pedidoId,
      {required String motivo,
      required String nomeArquivo,
      required String tipoConteudo,
      required int tamanhoBytes}) async {
    chamadasArquivo.add(('pedir', {'motivo': motivo, 'tipo': tipoConteudo, 'tamanho': tamanhoBytes}));
    return const EnvioAssinado(id: 'envio-1', url: 'https://exemplo.supabase.co/enviar', expiraEmSegundos: 300);
  }

  @override
  Future<void> enviarArquivo(String url, {required String tipoConteudo, required List<int> bytes}) async {
    chamadasArquivo.add(('put', {'url': url, 'tipo': tipoConteudo, 'tamanho': bytes.length}));
    await Future<void>.delayed(atraso);
    if (falhaEnvio != null) throw falhaEnvio!;
  }

  @override
  Future<ArquivoComprovante> concluirComprovante(String pedidoId, String envioId, {required String motivo}) async {
    chamadasArquivo.add(('concluir', {'envio': envioId, 'motivo': motivo}));
    if (falhaConcluir != null) throw falhaConcluir!;
    return comprovanteDeExemplo('comp-novo', por: 'equipe');
  }

  @override
  Future<EnvioAssinado> pedirAnexoContestacao(String medidaId,
      {required String nomeArquivo, required String tipoConteudo, required int tamanhoBytes}) async {
    chamadasArquivo.add(('pedirAnexo', {'tipo': tipoConteudo, 'tamanho': tamanhoBytes}));
    return const EnvioAssinado(id: 'anexo-1.pdf', url: 'https://exemplo.supabase.co/enviar', expiraEmSegundos: 300);
  }

  @override
  Future<List<AnexoContestacao>> abrirAnexosContestacao(String medidaId, {required String motivo}) async {
    chamadasArquivo.add(('abrirAnexos', {'medida': medidaId, 'motivo': motivo}));
    return const [
      AnexoContestacao(
          anexoId: 'a.pdf',
          tipoConteudo: 'application/pdf',
          tamanhoBytes: 5000,
          url: 'https://exemplo.supabase.co/prova',
          expiraEmSegundos: 300),
    ];
  }

  @override
  Future<Medida> decidirContestacaoMedida(String id,
          {required String resultado,
          required String resposta,
          int? diasAPartirDeHoje,
          String? mesmoAnalistaJustificativa}) =>
      _med('decisao', {
        'resultado': resultado,
        'resposta': resposta,
        'dias': diasAPartirDeHoje,
        'justificativa': mesmoAnalistaJustificativa,
      });

  // ---------- cliente ausente ----------

  /// Casos de exemplo; o teste pode trocar a lista.
  List<CasoAusencia> ausencias = [
    CasoAusencia(
      pedidoId: 'aus-analise-1',
      status: CasoAusencia.emAnalise,
      chegadaEm: DateTime(2026, 10, 28, 14),
      registradaEm: DateTime(2026, 10, 28, 14, 30),
      justificativaAte: DateTime(2026, 10, 29, 14, 30),
      justificativaTexto: 'Fiquei preso no trânsito (exemplo).',
      anexos: const ['arquivo-exemplo-1'],
    ),
    CasoAusencia(
      pedidoId: 'aus-espera-2',
      status: CasoAusencia.aguardandoJustificativa,
      chegadaEm: DateTime(2026, 10, 28, 10),
      justificativaAte: DateTime(2099, 1, 1),
    ),
    CasoAusencia(
      pedidoId: 'aus-proposta-3',
      status: CasoAusencia.recusada,
      chegadaEm: DateTime(2026, 10, 27, 10),
      justificativaAte: DateTime(2026, 10, 28, 10),
      retencaoCentavos: 4500,
      retencaoJustificativa: 'Deslocamento já realizado (exemplo).',
      retencaoComprovantes: const ['comprovante-exemplo'],
      cancelamentoStatus: CasoAusencia.propostaRetencao,
    ),
  ];

  /// Faz a próxima decisão ou confirmação falhar com esta recusa.
  ErroApi? falhaAusencia;
  Map<String, Object?>? ultimaDecisaoAusencia;
  bool? ultimaRetirada;
  String? ultimoMotivoConfirmacao;
  final chamadasAnexos = <(String, String)>[];
  List<AnexoCaso> anexosDeTeste = const [
    AnexoCaso(
        tipo: 'justificativa',
        arquivoId: 'arquivo-exemplo-1',
        enviadoPor: 'cliente',
        url: 'https://exemplo.supabase.co/assinado',
        tipoConteudo: 'image/jpeg',
        expiraEmSegundos: 300),
    AnexoCaso(tipo: 'registro_ausencia', arquivoId: 'arquivo-exemplo-2'),
  ];
  Map<String, Object?>? ultimaRevisao;
  final chamadasConversa = <(String, String, String, String?)>[];
  ErroApi? falhaConversa;

  @override
  Future<List<AnexoCaso>> anexosAusencia(String pedidoId, {required String motivo}) async {
    chamadasAnexos.add((pedidoId, motivo));
    await Future<void>.delayed(atraso);
    return anexosDeTeste;
  }

  @override
  Future<CasoAusencia> decidirContestacaoAusencia(String pedidoId,
      {required String resultado, required String resposta, int? retencaoCentavos}) async {
    await Future<void>.delayed(atraso);
    if (falhaAusencia != null) throw falhaAusencia!;
    ultimaRevisao = {'resultado': resultado, 'resposta': resposta, 'retencao': retencaoCentavos};
    return ausencias.firstWhere((a) => a.pedidoId == pedidoId);
  }

  @override
  Future<List<ConversaLida>> lerConversas(String pedidoId,
      {required String motivo, required String base, String? referencia}) async {
    chamadasConversa.add((pedidoId, motivo, base, referencia));
    await Future<void>.delayed(atraso);
    if (falhaConversa != null) throw falhaConversa!;
    if (conversaVazia) return [];
    return [
      ConversaLida(id: 'c1', profissionalId: 'prof-1', mensagens: [
        MensagemLida(
            autorId: 'prof-1',
            texto: 'Meu numero e 31 99999-0000 (exemplo)',
            textoExibido: 'Meu numero e *** (exemplo)',
            mascarada: true,
            enviadaEm: DateTime(2026, 10, 28, 9)),
      ]),
    ];
  }

  @override
  Future<List<CasoAusencia>> listarAusencias() => _ler(() => [...ausencias], <CasoAusencia>[]);

  @override
  Future<CasoAusencia> obterAusencia(String pedidoId) {
    CasoAusencia achar() => ausencias.firstWhere((a) => a.pedidoId == pedidoId);
    return _ler(achar, achar());
  }

  @override
  Future<CasoAusencia> decidirAusencia(
    String pedidoId, {
    required bool aceitarJustificativa,
    required String justificativa,
    int retencaoCentavos = 0,
    String? retencaoJustificativa,
    List<String> retencaoComprovantes = const [],
  }) async {
    await Future<void>.delayed(atraso);
    if (falhaAusencia != null) throw falhaAusencia!;
    ultimaDecisaoAusencia = {
      'pedido': pedidoId,
      'aceitar': aceitarJustificativa,
      'justificativa': justificativa,
      'retencao': retencaoCentavos,
      'retencaoJustificativa': retencaoJustificativa,
      'comprovantes': retencaoComprovantes,
    };
    final antes = ausencias.firstWhere((a) => a.pedidoId == pedidoId);
    _registrar('financeiro.ausencia_cliente_decidida', 'pedidos:$pedidoId', justificativa);
    return CasoAusencia(
      pedidoId: pedidoId,
      status: aceitarJustificativa ? CasoAusencia.aceita : CasoAusencia.recusada,
      chegadaEm: antes.chegadaEm,
      decisao: justificativa,
      retencaoCentavos: retencaoCentavos,
      cancelamentoStatus: retencaoCentavos > 0 ? CasoAusencia.propostaRetencao : null,
    );
  }

  @override
  Future<CasoAusencia> confirmarAusencia(String pedidoId,
      {required bool retirarRetencao, required String motivo}) async {
    ultimoMotivoConfirmacao = motivo;
    await Future<void>.delayed(atraso);
    if (falhaAusencia != null) throw falhaAusencia!;
    ultimaRetirada = retirarRetencao;
    final antes = ausencias.firstWhere((a) => a.pedidoId == pedidoId);
    ausencias = [for (final a in ausencias) if (a.pedidoId != pedidoId) a];
    return CasoAusencia(pedidoId: pedidoId, status: antes.status, chegadaEm: antes.chegadaEm);
  }

  // ---------- F7.2 ----------
  @override
  Future<PaginaRemota<Disputa>> listarDisputas({String situacao = 'abertas', int deslocamento = 0, int limite = 50}) {
    chamadasListaDisputas++;
    final achadas = [
      for (final d in _disputas)
        if (situacao == 'todas' || (situacao == 'decididas') == d.status.encerrada) d,
    ]..sort((a, b) => a.decisaoAte.compareTo(b.decisaoAte));
    return _ler(() => _pagina(achadas, deslocamento, limite), const PaginaRemota([], 0));
  }

  List<EventoForcaMaior> eventosForcaMaior = [
    EventoForcaMaior(
      id: 'fm-1',
      pedidoId: 'ped-fm-1',
      solicitanteId: 'cli-fm-1',
      solicitantePapel: 'cliente',
      acaoSolicitada: 'cancelar',
      descricao: 'Enchente impediu acesso ao bairro no horário agendado.',
      comprovantes: ['boletim-defesa-civil.pdf', 'foto-rua.jpg'],
      status: 'pendente',
      criadoEm: DateTime.utc(2026, 11, 27, 15, 0),
    ),
    EventoForcaMaior(
      id: 'fm-2',
      pedidoId: 'ped-fm-2',
      solicitanteId: 'pro-fm-2',
      solicitantePapel: 'profissional',
      acaoSolicitada: 'reagendar',
      descricao: 'Falta de energia elétrica na região.',
      comprovantes: ['protocolo-energia.png'],
      status: 'aprovado',
      criadoEm: DateTime.utc(2026, 11, 25, 14, 0),
      analistaId: 'op-exemplo',
      justificativaDecisao: 'Protocolo confirmado com a concessionária.',
      decididoEm: DateTime.utc(2026, 11, 25, 16, 0),
    ),
  ];
  Object? falhaForcaMaior;
  bool forcaMaiorIdempotente = false;
  final chamadasForcaMaior = <(String, Map<String, Object?>)>[];

  @override
  Future<PaginaRemota<EventoForcaMaior>> listarForcaMaior({
    String? status = 'pendente',
    int deslocamento = 0,
    int limite = 20,
  }) {
    chamadasForcaMaior.add(('listar', {'status': status, 'deslocamento': deslocamento, 'limite': limite}));
    final filtrados = [
      for (final e in eventosForcaMaior)
        if (status == null || e.status == status) e,
    ];
    return _ler(() => _pagina(filtrados, deslocamento, limite), const PaginaRemota([], 0));
  }

  @override
  Future<EventoForcaMaior> decidirForcaMaior(
    String eventoId, {
    required String decisao,
    required String justificativa,
    required String chaveIdempotencia,
  }) async {
    chamadasForcaMaior.add((
      'decisao',
      {
        'evento_id': eventoId,
        'decisao': decisao,
        'justificativa': justificativa,
        'chave_idempotencia': chaveIdempotencia,
      },
    ));
    await Future<void>.delayed(atraso);
    if (falhaForcaMaior != null) throw falhaForcaMaior!;
    final i = eventosForcaMaior.indexWhere((e) => e.id == eventoId);
    if (i < 0) throw const ErroApi('Solicitação não encontrada.', status: 404);
    final atual = eventosForcaMaior[i];
    final agora = DateTime.utc(2026, 11, 28, 4, 30);
    final novo = EventoForcaMaior(
      id: atual.id,
      pedidoId: atual.pedidoId,
      solicitanteId: atual.solicitanteId,
      solicitantePapel: atual.solicitantePapel,
      acaoSolicitada: atual.acaoSolicitada,
      descricao: atual.descricao,
      comprovantes: atual.comprovantes,
      status: decisao,
      criadoEm: atual.criadoEm,
      analistaId: 'op-exemplo',
      justificativaDecisao: justificativa,
      decididoEm: agora,
      chaveIdempotencia: chaveIdempotencia,
      idempotente: forcaMaiorIdempotente,
    );
    eventosForcaMaior[i] = novo;
    _registrar(
      'forca_maior.decidido',
      'pedidos:${atual.pedidoId}',
      justificativa,
      detalhes: {
        'evento_id': atual.id,
        'acao_solicitada': atual.acaoSolicitada,
        'decisao': decisao,
        'chave_idempotencia': chaveIdempotencia,
      },
    );
    return novo;
  }

  List<FaltaRepetidaProfissional> faltasRepetidas = [
    FaltaRepetidaProfissional(
      profissionalId: 'pro-falta-1',
      totalCancelamentos: 5,
      ultimoCancelamentoEm: DateTime.utc(2026, 11, 27, 15, 0),
      periodoDias: 90,
    ),
    FaltaRepetidaProfissional(
      profissionalId: 'pro-falta-2',
      totalCancelamentos: 2,
      ultimoCancelamentoEm: DateTime.utc(2026, 11, 20, 18, 30),
      periodoDias: 90,
    ),
  ];
  Object? falhaFaltasRepetidas;
  final chamadasFaltasRepetidas = <Map<String, Object?>>[];

  @override
  Future<List<FaltaRepetidaProfissional>> listarFaltasRepetidas({int dias = 90, int minimo = 2}) async {
    chamadasFaltasRepetidas.add({'dias': dias, 'minimo': minimo});
    await Future<void>.delayed(atraso);
    if (falhaFaltasRepetidas != null) throw falhaFaltasRepetidas!;
    if (erro) throw const ErroApi('Não foi possível falar com o servidor.');
    if (vazio) return const [];
    return [
      for (final f in faltasRepetidas)
        if (f.totalCancelamentos >= minimo)
          FaltaRepetidaProfissional(
            profissionalId: f.profissionalId,
            totalCancelamentos: f.totalCancelamentos,
            ultimoCancelamentoEm: f.ultimoCancelamentoEm,
            periodoDias: dias,
          ),
    ];
  }

  Map<String, List<PedidoInfoDisputa>> pedidosInfoDisputa = {};
  Object? falhaPedidosInfoDisputa;
  Object? falhaAcaoPedidoInfoDisputa;
  final chamadasPedidosInfoDisputa = <(String, Map<String, Object?>)>[];

  @override
  Future<List<PedidoInfoDisputa>> listarPedidosInfoDisputa(String disputaId) async {
    chamadasPedidosInfoDisputa.add(('listar', {'disputa_id': disputaId}));
    await Future<void>.delayed(atraso);
    if (falhaPedidosInfoDisputa != null) throw falhaPedidosInfoDisputa!;
    return List.of(pedidosInfoDisputa[disputaId] ?? const []);
  }

  @override
  Future<PedidoInfoDisputa> solicitarInfoDisputa(
    String disputaId, {
    required String destinatarioPapel,
    required String mensagem,
  }) async {
    chamadasPedidosInfoDisputa.add((
      'solicitar',
      {
        'disputa_id': disputaId,
        'destinatario_papel': destinatarioPapel,
        'mensagem': mensagem,
      },
    ));
    await Future<void>.delayed(atraso);
    if (falhaAcaoPedidoInfoDisputa != null) throw falhaAcaoPedidoInfoDisputa!;
    final lista = pedidosInfoDisputa.putIfAbsent(disputaId, () => []);
    final agora = DateTime.utc(2026, 11, 28, 4, 0);
    final criado = PedidoInfoDisputa(
      id: 'pinfo-${lista.length + 1}',
      disputaId: disputaId,
      pedidoId: 'ped-$disputaId',
      solicitanteId: 'op-exemplo',
      destinatarioPapel: destinatarioPapel,
      mensagem: mensagem,
      solicitadoEm: agora,
      responderAte: agora.add(const Duration(days: 14)),
      status: 'aguardando_resposta',
    );
    lista.add(criado);
    _registrar(
      'disputa.pedido_informacao_solicitado',
      'pedidos:${criado.pedidoId}',
      mensagem,
      detalhes: {
        'pedido_info_id': criado.id,
        'disputa_id': disputaId,
        'destinatario_papel': destinatarioPapel,
        'responder_ate': criado.responderAte.toIso8601String(),
      },
    );
    return criado;
  }

  @override
  Future<PedidoInfoDisputa> encerrarPedidoInfoSemResposta(
    String disputaId,
    String pedidoInfoId, {
    required String motivo,
  }) async {
    chamadasPedidosInfoDisputa.add((
      'encerrar',
      {
        'disputa_id': disputaId,
        'pedido_info_id': pedidoInfoId,
        'motivo': motivo,
      },
    ));
    await Future<void>.delayed(atraso);
    if (falhaAcaoPedidoInfoDisputa != null) throw falhaAcaoPedidoInfoDisputa!;
    final lista = pedidosInfoDisputa[disputaId] ?? const <PedidoInfoDisputa>[];
    final i = lista.indexWhere((p) => p.id == pedidoInfoId);
    if (i < 0) throw const ErroApi('Pedido de informação não encontrado.', status: 404);
    final atual = lista[i];
    if (atual.status != 'vencido') {
      throw const ErroApi('O prazo para resposta ainda não venceu.', status: 409);
    }
    final agora = DateTime.utc(2026, 11, 28, 4, 15);
    final novo = PedidoInfoDisputa(
      id: atual.id,
      disputaId: atual.disputaId,
      pedidoId: atual.pedidoId,
      solicitanteId: atual.solicitanteId,
      destinatarioPapel: atual.destinatarioPapel,
      mensagem: atual.mensagem,
      solicitadoEm: atual.solicitadoEm,
      responderAte: atual.responderAte,
      encerradoSemRespostaEm: agora,
      status: 'encerrado_sem_resposta',
    );
    lista[i] = novo;
    _registrar(
      'disputa.pedido_informacao_encerrado_sem_resposta',
      'pedidos:${atual.pedidoId}',
      motivo,
      detalhes: {
        'pedido_info_id': atual.id,
        'disputa_id': disputaId,
        'encerrado_sem_resposta_em': agora.toIso8601String(),
      },
    );
    return novo;
  }

  @override
  Future<Disputa> obterDisputa(String id) {
    chamadasDetalheDisputa++;
    return _ler(() => _disputas.firstWhere((d) => d.id == id), _disputas.firstWhere((d) => d.id == id));
  }

  final chamadasEntregaRemota = <(String, String)>[];
  Object? falhaEntregaRemota;

  @override
  Future<List<AnexoEntrega>> abrirAnexosEntregaRemota(String pedidoId, {required String motivo}) async {
    chamadasEntregaRemota.add((pedidoId, motivo));
    if (falhaEntregaRemota != null) throw falhaEntregaRemota!;
    return const [AnexoEntrega(id: 'mid-1', url: 'https://exemplo.supabase.co/ver/mid-1', expiraEmSegundos: 300)];
  }

  /// Grava a entrega remota na primeira disputa (para os testes).
  void comEntregaRemota(EntregaRemota entrega) {
    final d = _disputas.first;
    _disputas = [
      Disputa(
        id: d.id,
        pedido: d.pedido,
        cliente: d.cliente,
        profissional: d.profissional,
        motivo: d.motivo,
        descricao: d.descricao,
        valorEmAnaliseCentavos: d.valorEmAnaliseCentavos,
        decisaoAte: d.decisaoAte,
        evidencias: d.evidencias,
        linhaDoTempo: d.linhaDoTempo,
        status: d.status,
        titulo: d.titulo,
        entregaRemota: entrega,
      ),
    ];
  }

  @override
  Future<({int abertas, int decididas})> contarDisputas() => _ler(() {
        final decididas = _disputas.where((d) => d.status.encerrada).length;
        return (abertas: _disputas.length - decididas, decididas: decididas);
      }, (abertas: 0, decididas: 0));

  @override
  Future<void> assumirDisputa(String id, {required String motivo, bool substituir = false}) async {
    await Future<void>.delayed(atraso);
    final d = _disputas.firstWhere((x) => x.id == id);
    if (d.status == StatusDisputa.decidida) throw const ErroApi('Essa disputa já foi decidida.');
    if (d.responsavelId != null && d.responsavelId != _eu?.id && !substituir) {
      throw ErroApi('${d.responsavelNome ?? 'Outra pessoa'} já está analisando esta disputa.');
    }
    _disputas = [for (final x in _disputas) x.id == id ? x.assumidaPor(_eu?.id ?? '', _eu?.nome ?? '') : x];
    _registrar('disputa.assumida', 'disputa:$id', motivo);
  }

  /// Simula outra pessoa assumindo a disputa.
  /// Marca a disputa como caso de desistência com o serviço iniciado.
  void marcarDesistencia(String id) {
    _disputas = [
      for (final d in _disputas)
        d.id == id
            ? Disputa(
                id: d.id,
                pedido: d.pedido,
                cliente: d.cliente,
                profissional: d.profissional,
                motivo: d.motivo,
                descricao: d.descricao,
                valorEmAnaliseCentavos: d.valorEmAnaliseCentavos,
                decisaoAte: d.decisaoAte,
                evidencias: d.evidencias,
                linhaDoTempo: d.linhaDoTempo,
                status: d.status,
                titulo: d.titulo,
                desistencia: true,
                resultadoEsperado: d.resultadoEsperado,
              )
            : d,
    ];
  }

  /// Preenche o "o que o cliente pede" (Termos 8.4) em todas as disputas de exemplo.
  void definirResultadoEsperado(String codigo) {
    _disputas = [
      for (final d in _disputas)
        Disputa(
          id: d.id,
          pedido: d.pedido,
          cliente: d.cliente,
          profissional: d.profissional,
          motivo: d.motivo,
          descricao: d.descricao,
          valorEmAnaliseCentavos: d.valorEmAnaliseCentavos,
          decisaoAte: d.decisaoAte,
          evidencias: d.evidencias,
          linhaDoTempo: d.linhaDoTempo,
          status: d.status,
          titulo: d.titulo,
          resultadoEsperado: codigo,
        ),
    ];
  }

  Future<List<Disputa>> get disputasDeTeste async => [..._disputas];

  void assumirDisputaComo(String id, String membroId, String nome) {
    _disputas = [for (final x in _disputas) x.id == id ? x.assumidaPor(membroId, nome) : x];
  }

  /// Simula outra pessoa mexendo na disputa enquanto a tela está aberta.
  void mudarEstadoDisputa(
    String id,
    StatusDisputa novo, {
    DecisaoDisputa? decisao,
    DivisaoDisputa? divisao,
    bool limparDecisao = false,
  }) {
    _disputas = [
      for (final d in _disputas)
        d.id == id
            ? d.comDecisao(
                novo,
                limparDecisao ? null : (decisao ?? d.decisao ?? DecisaoDisputa.liberarTudo),
                divisao?.paraClienteCentavos ?? d.valorReembolsoCentavos,
                divisao: divisao,
                manterDecididoPor: !limparDecisao && novo != StatusDisputa.acordo,
              )
            : d,
    ];
  }

  @override
  Future<ResultadoDecisao> decidirDisputa(
    String id, {
    required DecisaoDisputa decisao,
    int? valorReembolsoCentavos,
    required String justificativa,
    StatusDisputa? estadoEsperado,
  }) async {
    await Future<void>.delayed(atraso);
    final d = _disputas.firstWhere((x) => x.id == id);
    if (d.responsavelId != null && d.responsavelId != _eu?.id) {
      throw ErroApi('${d.responsavelNome ?? 'Outra pessoa'} está analisando esta disputa. Assuma a análise antes de decidir.');
    }
    if (estadoEsperado != null && estadoEsperado != d.status) {
      throw const ErroApi('A disputa mudou desde que você abriu (nova resposta ou decisão de outra pessoa). '
          'Atualize e confira antes de decidir.');
    }
    final valor = switch (decisao) {
      DecisaoDisputa.reembolsoTotal => d.valorEmAnaliseCentavos,
      DecisaoDisputa.reembolsoParcial => valorReembolsoCentavos,
      _ => null,
    };
    final acima = (valor ?? 0) > (_eu?.alcadaCentavos ?? 0);
    final novo = acima ? StatusDisputa.aguardandoSegundaPessoa : StatusDisputa.decidida;
    _disputas = [for (final x in _disputas) x.id == id ? x.comDecisao(novo, decisao, valor, por: _eu?.id) : x];
    _registrar('disputa.decidida', 'disputa:$id', justificativa);
    return ResultadoDecisao(
      status: novo,
      mensagem: acima ? 'Acima da alçada: aguarda a aprovação de outra pessoa.' : 'Decisão registrada.',
    );
  }

  @override
  Future<ResultadoDecisao> aprovarDisputa(String id, {required String justificativa}) async {
    await Future<void>.delayed(atraso);
    final d = _disputas.firstWhere((x) => x.id == id);
    if (d.decididoPor == _eu?.id) {
      throw const ErroApi('Quem decidiu não aprova a própria decisão.', proibido: true);
    }
    _disputas = [
      for (final x in _disputas) x.id == id ? x.comDecisao(StatusDisputa.decidida, x.decisao!, x.valorReembolsoCentavos) : x,
    ];
    _registrar('financeiro.disputa_decidida', 'disputa:$id', justificativa);
    return const ResultadoDecisao(status: StatusDisputa.decidida, mensagem: 'Decisão aprovada.');
  }

  // ---------- F7.3 ----------
  final _conciliados = <String>{};

  @override
  Future<ResumoConciliacao> resumoConciliacao({int? dias}) => _ler(
        () => ResumoConciliacao(
          confirmadoCentavos: 1284500,
          estornadoCentavos: 12000,
          emAndamentoCentavos: 96000,
          divergencias: _conciliados.contains('l-4') ? 0 : 1,
          atualizadoEm: _base,
          cobrancas: 412,
          reembolsos: 9,
          valorDivergenteCentavos: _conciliados.contains('l-4') ? 0 : 15000,
        ),
        ResumoConciliacao(
          confirmadoCentavos: 0,
          estornadoCentavos: 0,
          emAndamentoCentavos: 0,
          divergencias: 0,
          atualizadoEm: _base,
        ),
      );

  @override
  Future<void> conciliarDivergencia(String lancamentoId, {required String motivo}) async {
    await Future<void>.delayed(atraso);
    _conciliados.add(lancamentoId);
    _registrar('pagamento.divergencia_conciliada', 'lancamento:$lancamentoId', motivo);
  }

  @override
  Future<List<LancamentoEspelho>> extrato({int? dias}) => _ler(
        () => [
          LancamentoEspelho(
            id: 'l-1',
            data: _base,
            descricao: 'Sinal do orçamento',
            valorCentavos: 36000,
            status: StatusProvedor.confirmado,
            pedido: 'PED-10490',
            refProvedor: 'pay_8f21...c3a',
          ),
          LancamentoEspelho(
            id: 'l-2',
            data: _base.subtract(const Duration(hours: 5)),
            descricao: 'Pagamento final',
            valorCentavos: 84000,
            status: StatusProvedor.aguardandoConfirmacao,
            pedido: 'PED-10482',
            refProvedor: 'pay_3e9f...b77',
          ),
          LancamentoEspelho(
            id: 'l-3',
            data: _base.subtract(const Duration(days: 1)),
            descricao: 'Reembolso decidido em disputa',
            valorCentavos: -12000,
            status: StatusProvedor.reembolsado,
            pedido: 'PED-10455',
            refProvedor: 'rf_19bd...a40',
            tipo: 'Reembolso',
          ),
          LancamentoEspelho(
            id: 'l-4',
            data: _base.subtract(const Duration(days: 2)),
            descricao: 'Pagamento recusado pelo cartão',
            valorCentavos: 15000,
            status: StatusProvedor.falhou,
            pedido: 'PED-10471',
            refProvedor: 'pay_77c0...d12',
            divergente: !_conciliados.contains('l-4'),
            conciliado: _conciliados.contains('l-4'),
          ),
        ],
        const [],
      );

  // ---------- F7.4 ----------
  List<UsuarioBusca> get _usuarios => [
        const UsuarioBusca(
          id: 'u-1',
          nome: 'Marina Souza',
          tipo: 'Cliente',
          status: 'ativo',
          idPublico: 'CLI-1042',
          cidade: 'Belo Horizonte',
          emailMascarado: 'm•••••@exemplo.com',
          telefoneMascarado: '(31) •••••-1190',
        ),
        UsuarioBusca(
          id: 'u-2',
          nome: 'Carlos Pereira',
          tipo: 'Profissional',
          status: 'ativo',
          idPublico: 'PRO-2281',
          cidade: 'Belo Horizonte',
          emailMascarado: 'c•••••@exemplo.com',
          telefoneMascarado: '(31) •••••-4821',
          categorias: const [
            CategoriaProfissional(nome: 'Pintor', ativaNoPerfil: true, ativaNaPlataforma: true),
            CategoriaProfissional(nome: 'Eletricista', ativaNoPerfil: false, ativaNaPlataforma: true),
          ],
          historico: [
            EventoUsuario(_base.subtract(const Duration(days: 4)), 'Categoria Eletricista desativada pelo profissional'),
            EventoUsuario(_base.subtract(const Duration(days: 5)), 'Pedido PED-10482 concluído'),
            EventoUsuario(_base.subtract(const Duration(days: 14)), 'Verificação aprovada por Emanuel Cabral'),
          ],
        ),
        const UsuarioBusca(
          id: 'u-3',
          nome: 'Paulo Lima',
          tipo: 'Profissional',
          status: 'restrito',
          idPublico: 'PRO-3307',
          cidade: 'Contagem',
          emailMascarado: 'p•••••@exemplo.com',
          telefoneMascarado: '(31) •••••-7734',
        ),
      ];

  /// MEI que a API "devolve" na ficha dos profissionais. Null = API sem o campo.
  String? meiDosProfissionais;
  String? cnpjDosProfissionais;

  UsuarioBusca _comStatusAtual(UsuarioBusca u) {
    final s = _statusUsuariosOverride[u.id];
    final temFundador = fundadoresPorUsuario.containsKey(u.id);
    final base = (s == null && !temFundador) ? u : _copiarUsuarioComStatus(u, s ?? u.status);
    if (u.tipo != 'Profissional' || (meiDosProfissionais == null && cnpjDosProfissionais == null)) return base;
    return _copiarUsuarioComStatus(base, base.status, mei: meiDosProfissionais, cnpj: cnpjDosProfissionais);
  }

  @override
  Future<List<UsuarioBusca>> buscarUsuarios(String termo) => _ler(() {
        final t = termo.trim().toLowerCase();
        return [
          for (final u in _usuarios.map(_comStatusAtual))
            if (t.isEmpty ||
                u.nome.toLowerCase().contains(t) ||
                u.idPublico.toLowerCase().contains(t) ||
                (u.emailMascarado ?? '').toLowerCase().contains(t))
              u,
        ];
      }, const []);

  @override
  Future<UsuarioBusca> detalheUsuario(String usuarioId) async {
    await Future<void>.delayed(atraso);
    return _comStatusAtual(_usuarios.firstWhere((u) => u.id == usuarioId));
  }

  @override
  Future<DiagnosticoPedido> diagnosticarPedido(String usuarioId, String pedido) async {
    await Future<void>.delayed(atraso);
    if (pedido.trim().isEmpty) throw const ErroApi('Pedido não encontrado.');
    return const DiagnosticoPedido(
      pedido: 'PED-10482',
      titulo: 'Troca de fiação do quarto',
      categoria: 'Eletricista',
      aparece: false,
      itens: [
        ItemDiagnostico(
          ok: false,
          titulo: 'Não tem a categoria ativa.',
          detalhe: 'O pedido é de Eletricista, e essa categoria está inativa no perfil dele.',
        ),
        ItemDiagnostico(
          ok: true,
          titulo: 'Categoria ativa na plataforma.',
          detalhe: 'Eletricista não foi desativada em Categorias.',
        ),
        ItemDiagnostico(ok: true, titulo: 'Profissional verificado.', detalhe: 'Aprovado em 20/10/2026.'),
        ItemDiagnostico(ok: true, titulo: 'Sem bloqueio na conta.', detalhe: 'Nenhum bloqueio preventivo ativo.'),
      ],
    );
  }

  @override
  Future<DadosPessoais> revelarDadosPessoais(String usuarioId, String motivo) async {
    await Future<void>.delayed(atraso);
    _registrar('dado_pessoal.revelado', 'usuario:$usuarioId', motivo);
    return const DadosPessoais(email: 'pessoa@exemplo.com', cpf: '000.000.000-00', telefone: '(31) 90000-0000');
  }

  @override
  Future<List<PedidoBusca>> buscarPedidos(String termo) => _ler(() {
        const todos = [
          PedidoBusca(
            id: 'p-1',
            codigo: 'PED-10482',
            titulo: 'Troca de chuveiro',
            cliente: 'Marina Souza',
            profissional: 'Carlos Pereira',
            categoria: 'Eletricista',
            cidade: 'Belo Horizonte',
            status: 'Em andamento',
            valorCentavos: 120000,
            itens: ['disjuntores', 'tomadas'],
            exigeRegistro: true,
          ),
          PedidoBusca(
            id: 'p-2',
            codigo: 'PED-10455',
            titulo: 'Pintura de sala',
            cliente: 'Marina Souza',
            profissional: 'Paulo Lima',
            categoria: 'Pintor',
            cidade: 'Belo Horizonte',
            status: 'Em disputa',
            valorCentavos: 240000,
          ),
        ];
        final t = termo.trim().toLowerCase();
        return [
          for (final p in todos)
            if (t.isEmpty || p.codigo.toLowerCase().contains(t) || p.titulo.toLowerCase().contains(t)) p,
        ];
      }, const []);

  // ---------- atendimento ----------

  List<Chamado> chamados = [
    Chamado(
      id: 'ch-1',
      protocolo: 'SAC-EXEMPLO-000031',
      assunto: 'Não recebi o código (exemplo)',
      solicitante: 'Paulo Lima',
      status: 'aberto',
      abertoEm: DateTime(2026, 10, 28),
      categoria: 'duvida',
      canal: 'app',
      responderAte: DateTime(2026, 11, 4),
      atrasado: true,
      mensagens: [
        MensagemChamado(autor: 'usuario', texto: 'Cadê o código? (exemplo)', criadaEm: DateTime(2026, 10, 28)),
        MensagemChamado(autor: 'equipe', texto: 'Conferir cadastro (exemplo)', criadaEm: DateTime(2026, 10, 29), interna: true),
      ],
    ),
  ];
  ErroApi? falhaChamado;
  final chamadasSac = <(String, Map<String, Object?>)>[];
  FiltroChamados? ultimoFiltroChamados;

  Future<Chamado> _sac(String acao, String id, Map<String, Object?> dados) async {
    chamadasSac.add((acao, dados));
    await Future<void>.delayed(atraso);
    if (falhaChamado != null) throw falhaChamado!;
    return chamados.firstWhere((c) => c.id == id, orElse: () => chamados.first);
  }

  @override
  Future<PaginaRemota<Chamado>> listarChamados(FiltroChamados filtro, {int deslocamento = 0, int limite = 50}) {
    ultimoFiltroChamados = filtro;
    return _ler(() => _pagina(chamados, deslocamento, limite), const PaginaRemota([], 0));
  }

  @override
  Future<Chamado> obterChamado(String id) {
    Chamado achar() => chamados.firstWhere((c) => c.id == id);
    return _ler(achar, achar());
  }

  @override
  Future<Chamado> registrarContato(NovoContato c) => _sac('registrar', 'ch-1', {
        'canal': c.canal,
        'categoria': c.categoria,
        'assunto': c.assunto,
        'texto': c.texto,
        'contato': c.contato,
        'usuario': c.usuarioId,
      });

  @override
  Future<Chamado> assumirChamado(String id, {bool substituir = false}) =>
      _sac('assumir', id, {'substituir': substituir});

  @override
  Future<Chamado> responderChamado(String id, {required String texto, bool interna = false, bool aguardarUsuario = false}) =>
      _sac('responder', id, {'texto': texto, 'interna': interna, 'aguardar': aguardarUsuario});

  @override
  Future<Chamado> estenderPrazoChamado(String id, {required DateTime ate, required String motivo}) =>
      _sac('prazo', id, {'ate': ate, 'motivo': motivo});

  @override
  Future<Chamado> encerrarChamado(String id,
          {required String mensagem, String? decisao, String? resultado, String? solucao, int? valorCentavos}) =>
      _sac('encerrar', id, {
        'mensagem': mensagem,
        'decisao': ?decisao,
        'resultado': ?resultado,
        'solucao': ?solucao,
        'valor_centavos': ?valorCentavos,
      });

  List<AnexoRelato> anexosRelato = const [
    AnexoRelato(tamanhoBytes: 2048, tipoConteudo: 'image/jpeg', url: 'https://exemplo.supabase.co/ver/a1', expiraEmSegundos: 300),
  ];

  @override
  Future<List<AnexoRelato>> abrirAnexosDoRelato(String chamadoId, {required String motivo}) async {
    await _sac('anexos', chamadoId, {'motivo': motivo});
    return anexosRelato;
  }

  @override
  Future<Chamado> reconhecerCheckin(String id, {required String motivo}) =>
      _sac('reconhecer-checkin', id, {'motivo': motivo});

  @override
  Future<List<CategoriaAdmin>> listarCategorias() => _ler(() => _categorias, const []);

  String? ultimoGrupoId;

  List<GrupoCatalogo> catalogo = const [
    GrupoCatalogo(
      id: 'g-casa',
      nome: 'Casa e reparos',
      servicos: [
        ServicoCatalogo(
          nome: 'Eletricista',
          itens: [ItemCatalogo('tomadas'), ItemCatalogo('disjuntores', exigeRegistro: true)],
        ),
      ],
    ),
    GrupoCatalogo(
      id: 'g-consultoria',
      nome: 'Consultoria',
      servicos: [ServicoCatalogo(nome: 'Consultoria jurídica', presencial: false, remoto: true, exigeRegistro: true)],
    ),
  ];

  @override
  Future<List<GrupoCatalogo>> verCatalogo() => _ler(() => catalogo, const []);

  @override
  Future<ResumoPedidos?> alterarStatusUsuario(String usuarioId, {required String status, required String motivo, String? motivoUsuario, List<String> clausulas = const []}) async {
    acoesDeConta.add((acao: 'alterarStatusUsuario', motivoUsuario: motivoUsuario, clausulas: clausulas));
    await Future<void>.delayed(atraso);
    _registrar('usuario.status_alterado', 'usuario:$usuarioId', motivo);
    return resumoDoBloqueio;
  }

  ResumoPedidos? resumoDoBloqueio;

  /// Recusas do selo, uma por envio (null = aceita).
  final falhasSelo = <ErroApi?>[];
  final chamadasSelo = <({String usuarioId, String operacao, String motivo, String chave})>[];

  @override
  Future<ResultadoSeloAdmin> mudarSelo(String usuarioId, String operacao,
      {required String motivo, required String chaveIdempotencia}) async {
    chamadasSelo.add((usuarioId: usuarioId, operacao: operacao, motivo: motivo, chave: chaveIdempotencia));
    await Future<void>.delayed(atraso);
    final falha = falhasSelo.isEmpty ? null : falhasSelo.removeAt(0);
    if (falha != null) throw falha;
    final retirada = operacao == 'retirar';
    return ResultadoSeloAdmin(
        jaExistia: false, nivelVerificacao: retirada ? 'basico' : 'verificado', retiradaAberta: retirada);
  }

  int fundadoresTotal = 12;
  int fundadoresLimite = 50;
  final fundadoresPorUsuario = <String, bool>{};
  ErroApi? falhaResumoFundadores;
  ErroApi? falhaDefinirFundador;
  final chamadasFundador = <({String usuarioId, bool fundador, String motivo})>[];

  @override
  Future<ResumoFundadores> resumoFundadores() async {
    await Future<void>.delayed(atraso);
    if (falhaResumoFundadores != null) throw falhaResumoFundadores!;
    return ResumoFundadores(total: fundadoresTotal, limite: fundadoresLimite);
  }

  @override
  Future<bool> definirFundador(String usuarioId, {required bool fundador, required String motivo}) async {
    chamadasFundador.add((usuarioId: usuarioId, fundador: fundador, motivo: motivo));
    await Future<void>.delayed(atraso);
    if (falhaDefinirFundador != null) throw falhaDefinirFundador!;
    if (motivo.trim().length < 3) {
      throw const ErroApi('Motivo deve ter pelo menos 3 caracteres.', status: 422);
    }
    final atual = fundadoresPorUsuario[usuarioId] ?? false;
    if (fundador && !atual && fundadoresTotal >= fundadoresLimite) {
      throw const ErroApi('Limite de 50 fundadores atingido.', status: 409);
    }
    if (fundador != atual) {
      fundadoresTotal = (fundadoresTotal + (fundador ? 1 : -1)).clamp(0, fundadoresLimite);
    }
    fundadoresPorUsuario[usuarioId] = fundador;
    _registrar(fundador ? 'profissional.fundador.conceder' : 'profissional.fundador.remover', 'usuario:', motivo);
    return fundador;
  }

  ErroApi? falhaDecisaoVerificacao;

  ErroApi? falhaInativarUsuario;
  ErroApi? falhaReativarUsuario;
  final _statusUsuariosOverride = <String, String>{};
  final acoesInatividadeUsuario = <({String usuarioId, String acao, String motivo})>[];

  UsuarioBusca _copiarUsuarioComStatus(UsuarioBusca u, String novoStatus, {String? mei, String? cnpj}) => UsuarioBusca(
        meiStatus: mei ?? u.meiStatus,
        cnpjMascarado: cnpj ?? u.cnpjMascarado,
        fundador: fundadoresPorUsuario.containsKey(u.id) ? fundadoresPorUsuario[u.id] : u.fundador,
        id: u.id,
        nome: u.nome,
        tipo: u.tipo,
        status: novoStatus,
        emailMascarado: u.emailMascarado,
        cpfMascarado: u.cpfMascarado,
        telefoneMascarado: u.telefoneMascarado,
        idPublico: u.idPublico,
        cidade: u.cidade,
        nivelVerificacao: u.nivelVerificacao,
        travaFraudeVigente: u.travaFraudeVigente,
        categorias: u.categorias,
        historico: u.historico,
      );

  List<UsuarioBusca> get usuariosFake => List.unmodifiable(_usuarios.map(_comStatusAtual));

  void definirStatusUsuarioFake(String usuarioId, String status) {
    _statusUsuariosOverride[usuarioId] = status;
  }

  @override
  Future<UsuarioBusca> inativarUsuario(String usuarioId, {required String motivo}) async {
    await Future<void>.delayed(atraso);
    if (falhaInativarUsuario != null) throw falhaInativarUsuario!;
    final i = _usuarios.indexWhere((u) => u.id == usuarioId);
    if (i < 0) throw const ErroApi('Usuário não encontrado.', status: 404);
    final atual = _comStatusAtual(_usuarios[i]);
    if (atual.status != 'ativo' && atual.status != 'restrito') {
      throw const ErroApi('Só contas ativas ou restritas podem ser inativadas.', status: 409);
    }
    _statusUsuariosOverride[usuarioId] = 'inativo';
    final atualizado = _copiarUsuarioComStatus(atual, 'inativo');
    acoesInatividadeUsuario.add((usuarioId: usuarioId, acao: 'inativar', motivo: motivo));
    _registrar('usuario.inativar', 'usuarios:$usuarioId', motivo);
    return atualizado;
  }

  @override
  Future<UsuarioBusca> reativarUsuario(String usuarioId, {required String motivo}) async {
    await Future<void>.delayed(atraso);
    if (falhaReativarUsuario != null) throw falhaReativarUsuario!;
    final i = _usuarios.indexWhere((u) => u.id == usuarioId);
    if (i < 0) throw const ErroApi('Usuário não encontrado.', status: 404);
    final atual = _comStatusAtual(_usuarios[i]);
    if (atual.status != 'inativo') {
      throw const ErroApi('Só contas inativas podem ser reativadas por esta rota.', status: 409);
    }
    _statusUsuariosOverride[usuarioId] = 'ativo';
    final atualizado = _copiarUsuarioComStatus(atual, 'ativo');
    acoesInatividadeUsuario.add((usuarioId: usuarioId, acao: 'reativar', motivo: motivo));
    _registrar('usuario.reativar', 'usuarios:$usuarioId', motivo);
    return atualizado;
  }

  @override
  Future<void> alterarCategoria(String id, {required bool ativa, required String motivo}) async {
    await Future<void>.delayed(atraso);
    _categorias = [for (final c in _categorias) c.id == id ? c.comAtiva(ativa) : c];
    _registrar(ativa ? 'categoria.ativada' : 'categoria.desativada', 'categoria:$id', motivo);
  }

  @override
  Future<CategoriaAdmin> criarCategoria({
    required String nome,
    String? slug,
    String? icone,
    int? garantiaDias,
    int ordem = 0,
    bool ativa = true,
    bool aceitaRemoto = false,
    String? grupoId,
    required String motivo,
  }) async {
    await Future<void>.delayed(atraso);
    ultimoGrupoId = grupoId;
    final cat = CategoriaAdmin(
      id: 'c-${_categorias.length + 1}',
      nome: nome,
      slug: slug ?? nome.toLowerCase(),
      icone: icone,
      garantiaDias: garantiaDias,
      ordem: ordem,
      ativa: ativa,
      profissionais: 0,
      aceitaRemoto: aceitaRemoto,
    );
    _categorias = [..._categorias, cat];
    _registrar('categoria.criada', 'categoria:${cat.id}', motivo);
    return cat;
  }

  @override
  Future<CategoriaAdmin> editarCategoria(
    String id, {
    String? nome,
    String? slug,
    String? icone,
    int? garantiaDias,
    int? ordem,
    bool? ativa,
    bool? aceitaRemoto,
    required String motivo,
  }) async {
    await Future<void>.delayed(atraso);
    CategoriaAdmin? atualizada;
    _categorias = [
      for (final c in _categorias)
        if (c.id == id)
          atualizada = CategoriaAdmin(
            id: c.id,
            nome: nome ?? c.nome,
            slug: slug ?? c.slug,
            icone: icone ?? c.icone,
            garantiaDias: garantiaDias ?? c.garantiaDias,
            ordem: ordem ?? c.ordem,
            ativa: ativa ?? c.ativa,
            profissionais: c.profissionais,
            aceitaRemoto: aceitaRemoto ?? c.aceitaRemoto,
          )
        else
          c,
    ];
    _registrar('categoria.editada', 'categoria:$id', motivo);
    return atualizada ?? _categorias.first;
  }

  @override
  Future<void> excluirCategoria(String id, {required String motivo}) async {
    await Future<void>.delayed(atraso);
    _categorias = [for (final c in _categorias) if (c.id != id) c];
    _registrar('categoria.excluida', 'categoria:$id', motivo);
  }

  late List<CidadeAdmin> _cidades = [
    const CidadeAdmin(id: 'cid-1', nome: 'Belo Horizonte', uf: 'MG', ativa: true),
    const CidadeAdmin(id: 'cid-2', nome: 'Divinópolis', uf: 'MG', ativa: true),
  ];

  @override
  Future<List<CidadeAdmin>> listarCidades() => _ler(() => _cidades, const []);

  @override
  Future<CidadeAdmin> criarCidade({
    required String nome,
    required String uf,
    bool ativa = true,
    double? centroLat,
    double? centroLng,
    required String motivo,
  }) async {
    await Future<void>.delayed(atraso);
    final cid = CidadeAdmin(
      id: 'cid-${_cidades.length + 1}',
      nome: nome,
      uf: uf,
      ativa: ativa,
      centroLat: centroLat,
      centroLng: centroLng,
    );
    _cidades = [..._cidades, cid];
    _registrar('cidade.criada', 'cidade:${cid.id}', motivo);
    return cid;
  }

  @override
  Future<void> alterarCidade(String id, {required bool ativa, required String motivo}) async {
    await Future<void>.delayed(atraso);
    _cidades = [
      for (final c in _cidades)
        if (c.id == id)
          CidadeAdmin(
            id: c.id,
            nome: c.nome,
            uf: c.uf,
            ativa: ativa,
            centroLat: c.centroLat,
            centroLng: c.centroLng,
          )
        else
          c,
    ];
    _registrar(ativa ? 'cidade.ativada' : 'cidade.desativada', 'cidade:$id', motivo);
  }

  // ---------- F7.5 ----------
  static ConfigDefinicao _def(
    String chave,
    String descricao,
    UnidadeConfig unidade,
    int minimo,
    int maximo, {
    bool dupla = false,
  }) =>
      ConfigDefinicao(
        chave: chave,
        descricao: descricao,
        unidade: unidade,
        minimo: minimo,
        maximo: maximo,
        exigeDuplaAprovacao: dupla,
      );

  static final _definicoes = [
    _def('adiantamento_bps', 'Adiantamento ao iniciar o serviço', UnidadeConfig.bps, 0, 10000),
    _def('prazo_liberacao_dias', 'Prazo para liberar o repasse ao profissional', UnidadeConfig.dias, 0, 30, dupla: true),
    _def('janela_chargeback_dias', 'Janela de reclamação do cliente', UnidadeConfig.dias, 1, 30, dupla: true),
    _def('prazo_confirmacao_cliente_horas', 'Prazo para o cliente confirmar o serviço', UnidadeConfig.horas, 1, 720),
    _def('prazo_pagamento_pendente_horas', 'Prazo do pagamento pendente', UnidadeConfig.horas, 1, 72),
    _def('garantia_retrabalho_dias_padrao', 'Garantia de retrabalho (padrão)', UnidadeConfig.dias, 0, 365),
    _def('prazo_retrabalho_atendimento_dias', 'Prazo para atender o retrabalho', UnidadeConfig.dias, 1, 60),
    _def('prazo_resposta_disputa_horas', 'Prazo de resposta da disputa', UnidadeConfig.horas, 1, 720),
    _def('prazo_congelar_disputa_horas', 'Prazo para congelar o repasse na disputa', UnidadeConfig.horas, 1, 720),
    _def('prazo_decisao_disputa_dias_uteis', 'Prazo de decisão da disputa', UnidadeConfig.diasUteis, 1, 30),
    _def('limite_orcamentos_por_pedido', 'Máximo de orçamentos por pedido', UnidadeConfig.quantidade, 1, 20),
    _def('validade_pedido_horas', 'Validade do pedido aberto', UnidadeConfig.horas, 1, 720),
    _def('tolerancia_comparecimento_horas', 'Tolerância de comparecimento', UnidadeConfig.horas, 0, 24),
    _def('valor_minimo_servico_centavos', 'Valor mínimo do pedido', UnidadeConfig.centavos, 1000, 100000),
    _def('valor_maximo_servico_centavos', 'Teto de valor do pedido', UnidadeConfig.centavos, 10000, 1000000, dupla: true),
    _def('limite_valor_atipico_centavos', 'Limite de valor atípico', UnidadeConfig.centavos, 10000, 1000000, dupla: true),
  ];

  List<ConfigVersao> _versoesIniciais() {
    const vigente = {
      'adiantamento_bps': 0,
      'prazo_liberacao_dias': 0,
      'janela_chargeback_dias': 7,
      'prazo_confirmacao_cliente_horas': 48,
      'prazo_pagamento_pendente_horas': 2,
      'garantia_retrabalho_dias_padrao': 30,
      'prazo_retrabalho_atendimento_dias': 7,
      'prazo_resposta_disputa_horas': 24,
      'prazo_congelar_disputa_horas': 72,
      'prazo_decisao_disputa_dias_uteis': 5,
      'limite_orcamentos_por_pedido': 5,
      'validade_pedido_horas': 48,
      'tolerancia_comparecimento_horas': 1,
      'valor_minimo_servico_centavos': 3000,
      'valor_maximo_servico_centavos': 100000,
      'limite_valor_atipico_centavos': 100000,
    };
    return [
      ConfigVersao(
        id: 'v3',
        numero: 3,
        status: StatusVersao.aguardandoAprovacao,
        motivo: 'volume alto de feriado',
        criadaPor: 'eq-financeiro',
        criadaPorNome: 'João Vitor Cardoso',
        criadaEm: _base.subtract(const Duration(hours: 2)),
        valores: {...vigente, 'prazo_resposta_disputa_horas': 72},
      ),
      ConfigVersao(
        id: 'v2',
        numero: 2,
        status: StatusVersao.vigente,
        motivo: 'Valores do piloto',
        criadaPor: 'eq-financeiro',
        criadaPorNome: 'Emanuel Cabral',
        aprovadaPor: 'eq-administrador',
        aprovadaPorNome: 'João Vitor Cardoso',
        criadaEm: _base.subtract(const Duration(days: 3)),
        valores: vigente,
      ),
      ConfigVersao(
        id: 'v1',
        numero: 1,
        status: StatusVersao.substituida,
        motivo: 'Valores iniciais',
        criadaPor: 'eq-financeiro',
        criadaPorNome: 'João Vitor Cardoso',
        aprovadaPor: 'eq-administrador',
        aprovadaPorNome: 'Emanuel Cabral',
        criadaEm: _base.subtract(const Duration(days: 20)),
        valores: {...vigente, 'adiantamento_bps': 3000, 'valor_minimo_servico_centavos': 2000},
      ),
    ];
  }

  @override
  Future<ConfigAtual> carregarConfig() => _ler(
        () => ConfigAtual(definicoes: _definicoes, versoes: _versoes),
        const ConfigAtual(definicoes: [], versoes: []),
      );

  void _exigirFaixa(Map<String, int> valores) {
    for (final d in _definicoes) {
      final v = valores[d.chave];
      if (v == null) continue;
      if (v < d.minimo || v > d.maximo) {
        throw ErroApi('${d.descricao}: o valor precisa ficar entre ${d.minimo} e ${d.maximo}.');
      }
    }
  }

  @override
  Future<void> proporConfig(Map<String, int> valores, String motivo) async {
    await Future<void>.delayed(atraso);
    _exigirFaixa(valores);
    final vigente = _versoes.firstWhere((v) => v.status == StatusVersao.vigente);
    final numero = _versoes.first.numero + 1;
    _versoes = [
      ConfigVersao(
        id: 'v$numero',
        numero: numero,
        status: StatusVersao.aguardandoAprovacao,
        motivo: motivo,
        criadaPor: _eu?.id ?? '',
        criadaPorNome: _eu?.nome,
        criadaEm: _base.add(Duration(hours: numero)),
        valores: {...vigente.valores, ...valores},
      ),
      ..._versoes,
    ];
    _registrar('config.proposta', 'config:v$numero', motivo);
  }

  @override
  Future<void> aprovarConfig(String versaoId, String motivo) async {
    await Future<void>.delayed(atraso);
    final alvo = _versoes.firstWhere((v) => v.id == versaoId);
    if (alvo.criadaPor == _eu?.id) {
      throw const ErroApi('Quem propôs a mudança não pode aprová-la. Peça a outra pessoa.');
    }
    _versoes = [
      for (final v in _versoes)
        if (v.id == versaoId)
          v.comStatus(StatusVersao.vigente, aprovadaPor: _eu?.id, aprovadaPorNome: _eu?.nome)
        else if (v.status == StatusVersao.vigente)
          v.comStatus(StatusVersao.substituida)
        else
          v,
    ];
    _registrar('config.publicada', 'config:$versaoId', motivo);
  }

  @override
  Future<void> publicarConfig(String versaoId, String motivo) => aprovarConfig(versaoId, motivo);

  @override
  Future<void> recusarConfig(String versaoId, String motivo) async {
    await Future<void>.delayed(atraso);
    _versoes = [for (final v in _versoes) if (v.id != versaoId) v];
    _registrar('config.rascunho_descartado', 'config_versoes:$versaoId', motivo);
  }

  @override
  Future<void> reverterConfig(String versaoId, String motivo) async {
    await Future<void>.delayed(atraso);
    final antiga = _versoes.firstWhere((v) => v.id == versaoId);
    await proporConfig(antiga.valores, 'Reversão para a versão ${antiga.numero}: $motivo');
    _registrar('config.reversao_pedida', 'config:$versaoId', motivo);
  }

  // ---------- F7.6 ----------
  @override
  Future<PaginaAuditoria> listarAuditoria({
    String? acao,
    String? ator,
    String? entidade,
    DateTime? desde,
    DateTime? ate,
    int limite = 25,
    int deslocamento = 0,
  }) =>
      _ler(() {
        final a = acao?.trim().toLowerCase() ?? '';
        final p = ator?.trim().toLowerCase() ?? '';
        final todos = [
          for (final e in _auditoria.reversed)
            if ((a.isEmpty || e.acao.toLowerCase().contains(a)) &&
                (p.isEmpty || e.ator.toLowerCase().contains(p) || (e.atorNome ?? '').toLowerCase().contains(p)) &&
                (entidade == null || e.entidade.startsWith(entidade)))
              e,
        ];
        final fim = (deslocamento + limite).clamp(0, todos.length);
        return PaginaAuditoria(itens: todos.sublist(deslocamento.clamp(0, todos.length), fim), total: todos.length);
      }, const PaginaAuditoria(itens: [], total: 0));

  @override
  Future<ResultadoCadeia> verificarCadeia() async {
    await Future<void>.delayed(atraso);
    if (erro) throw const ErroApi('Não foi possível falar com o servidor.');
    _registrar('auditoria.cadeia_verificada', 'auditoria', null);
    final quebra = cadeiaQuebradaEm;
    return ResultadoCadeia(ok: quebra == null, verificadas: _auditoria.length, primeiraQuebraId: quebra);
  }

  // ---------- dados iniciais ----------
  List<EntradaAuditoria> _auditoriaInicial() => [
        EntradaAuditoria(
          id: 1,
          ocorridaEm: _base.subtract(const Duration(days: 1)),
          ator: 'eq-administrador',
          atorNome: 'Emanuel Cabral',
          acao: 'config.publicada',
          entidade: 'config_versoes:v2',
          entidadeNome: 'Versão 2',
          motivo: 'Valores do piloto',
          hash: 'a0001f3',
        ),
        EntradaAuditoria(
          id: 2,
          ocorridaEm: _base.subtract(const Duration(hours: 20)),
          ator: 'mediador@teste.local',
          atorNome: 'Mediador',
          acao: 'financeiro.disputa_decidida',
          entidade: 'pedidos:d-0',
          entidadeNome: 'PED-10455 · Pintura de sala',
          motivo: 'Cliente não comprovou o problema',
          hash: 'a0002b9',
        ),
      ];

  List<Verificacao> _verificacoesIniciais() => [
        Verificacao(
          id: 'ver-1',
          profissionalId: 'pro-1',
          profissional: 'Carlos Pereira',
          idPublico: 'PRO-2281',
          nivel: 'Verificado',
          categorias: const ['Eletricista', 'Pintor'],
          cidade: 'Belo Horizonte',
          enviadaEm: _base.subtract(const Duration(hours: 6)),
          cpfMascarado: '***.***.***-45',
          meiStatus: 'valido',
          cnpjMascarado: '**.***.***/****-90',
          documentos: const ['Frente do documento', 'Verso do documento', 'Selfie'],
          enviosAnteriores: [
            EnvioVerificacao(
              enviadoEm: _base.subtract(const Duration(days: 9)),
              aprovado: false,
              motivo: 'Selfie não confere',
            ),
          ],
        ),
        Verificacao(
          id: 'ver-2',
          profissionalId: 'pro-2',
          profissional: 'Ana Ribeiro',
          idPublico: 'PRO-3307',
          nivel: 'Verificado',
          categorias: const ['Pintor'],
          cidade: 'Belo Horizonte',
          enviadaEm: _base.subtract(const Duration(days: 1)),
          documentos: const ['Frente do documento', 'Selfie'],
          status: StatusVerificacao.emAnalise,
          meiStatus: 'valido',
          cnpjMascarado: '**.***.***/****-31',
        ),
        Verificacao(
          id: 'ver-3',
          profissionalId: 'pro-3',
          profissional: 'José Roberto Alves',
          idPublico: 'PRO-4410',
          nivel: 'Verificado',
          categorias: const ['Encanador'],
          cidade: 'Contagem',
          enviadaEm: _base.subtract(const Duration(days: 3)),
          cpfMascarado: '***.***.***-77',
          documentos: const ['Frente do documento', 'Verso do documento', 'Selfie'],
          status: StatusVerificacao.aprovada,
        ),
      ];

  List<Disputa> _disputasIniciais() => [
        Disputa(
          id: 'd-1',
          pedido: 'PED-10482',
          titulo: 'Pintura de sala e cozinha',
          respostaAte: _base.add(const Duration(hours: 20)),
          cliente: 'Marina Souza',
          profissional: 'Carlos Pereira',
          motivo: 'Serviço mal feito',
          descricao: 'A pintura ficou com manchas na parede da sala.',
          valorEmAnaliseCentavos: 240000,
          decisaoAte: _base.add(const Duration(days: 3)),
          evidencias: const [
            EvidenciaDisputa(autor: 'Marina Souza', tipo: 'relato', texto: 'Manchas visíveis com luz natural.'),
            EvidenciaDisputa(autor: 'Marina Souza', tipo: 'foto', texto: '3 fotos da parede (enviadas 28/10)'),
            EvidenciaDisputa(
              autor: 'Carlos Pereira',
              tipo: 'resposta',
              texto: 'A parede tinha umidade; avisei antes de começar.',
            ),
            EvidenciaDisputa(
              autor: 'Mediador',
              tipo: 'nota_interna',
              texto: 'Conferir se o aviso de umidade consta no chat.',
              nota: true,
            ),
          ],
          linhaDoTempo: [
            EventoDisputa(_base.subtract(const Duration(days: 5)), 'Sistema', 'Orçamento aceito e sinal confirmado'),
            EventoDisputa(_base.subtract(const Duration(days: 3)), 'Carlos Pereira', 'Serviço marcado como concluído'),
            EventoDisputa(_base.subtract(const Duration(days: 2)), 'Marina Souza', 'Problema relatado'),
            EventoDisputa(_base.subtract(const Duration(days: 1)), 'Carlos Pereira', 'Resposta enviada'),
          ],
        ),
        Disputa(
          id: 'd-2',
          pedido: 'PED-10471',
          titulo: 'Limpeza pós-obra',
          respostaAte: _base.add(const Duration(hours: 31)),
          cliente: 'Paulo Lima',
          profissional: 'Ana Ribeiro',
          motivo: 'Não compareceu',
          descricao: 'O profissional não apareceu no horário combinado.',
          valorEmAnaliseCentavos: 18000,
          decisaoAte: _base.add(const Duration(days: 5)),
          status: StatusDisputa.aguardandoProfissional,
          evidencias: const [
            EvidenciaDisputa(autor: 'Paulo Lima', tipo: 'relato', texto: 'Esperei das 9h às 11h.'),
          ],
          linhaDoTempo: [
            EventoDisputa(_base.subtract(const Duration(hours: 30)), 'Paulo Lima', 'Problema relatado'),
          ],
        ),
      ];

  List<CategoriaAdmin> _categoriasIniciais() => const [
        CategoriaAdmin(id: 'c-1', nome: 'Elétrica', ativa: true, profissionais: 14),
        CategoriaAdmin(id: 'c-2', nome: 'Pintura', ativa: true, profissionais: 22),
        CategoriaAdmin(id: 'c-3', nome: 'Jardinagem', ativa: false, profissionais: 3),
      ];

  // ===========================================================================
  // MÓDULOS 1 A 7 NA API FAKE
  // ===========================================================================

  @override
  Future<MetricasDashboard> metricasDashboard({int dias = 30, DateTime? inicio, DateTime? fim}) => _ler(
        () => const MetricasDashboard(
          gmvCentavos: 12540000,
          pedidosTotal: 142,
          pedidosConcluidos: 98,
          pedidosEmAndamento: 24,
          pedidosAbertos: 16,
          pedidosDisputa: 4,
          clientesTotal: 340,
          profissionaisTotal: 85,
          profissionaisPendentes: 3,
          cidadesAtivas: 2,
          categoriasAtivas: 12,
          gmvAnteriorCentavos: 11160000,
          pedidosAtivos: 214,
          pedidosAtivosAnterior: 221,
          baseUsuarios: 3902,
          baseUsuariosAnterior: 3695,
          disputasAbertas: 2,
          alertasRiscoAbertos: 2,
        ),
        const MetricasDashboard(
          gmvCentavos: 0,
          pedidosTotal: 0,
          pedidosConcluidos: 0,
          pedidosEmAndamento: 0,
          pedidosAbertos: 0,
          pedidosDisputa: 0,
          clientesTotal: 0,
          profissionaisTotal: 0,
          profissionaisPendentes: 0,
          cidadesAtivas: 0,
          categoriasAtivas: 0,
        ),
      );

  @override
  Future<SeriesDashboard> seriesDashboard({int dias = 30, DateTime? inicio, DateTime? fim}) => _ler(
        () => const SeriesDashboard(
          historicoDias: [
            PontoSerieDashboard(data: '2026-10-27', pedidos: 8, gmvCentavos: 96000),
            PontoSerieDashboard(data: '2026-10-28', pedidos: 12, gmvCentavos: 144000),
            PontoSerieDashboard(data: '2026-10-29', pedidos: 15, gmvCentavos: 210000),
            PontoSerieDashboard(data: '2026-10-30', pedidos: 11, gmvCentavos: 135000),
            PontoSerieDashboard(data: '2026-10-31', pedidos: 19, gmvCentavos: 280000),
            PontoSerieDashboard(data: '2026-11-01', pedidos: 22, gmvCentavos: 310000),
            PontoSerieDashboard(data: '2026-11-02', pedidos: 14, gmvCentavos: 185000),
          ],
          funil: [
            EtapaFunilDashboard(etapa: 'Pedidos criados', quantidade: 142, taxaConversaoPct: 100.0),
            EtapaFunilDashboard(etapa: 'Propostas recebidas', quantidade: 128, taxaConversaoPct: 90.1),
            EtapaFunilDashboard(etapa: 'Pedidos fechados', quantidade: 105, taxaConversaoPct: 73.9),
            EtapaFunilDashboard(etapa: 'Serviços concluídos', quantidade: 98, taxaConversaoPct: 69.0),
          ],
        ),
        const SeriesDashboard(historicoDias: [], funil: []),
      );

  final List<PerguntaCategoriaAdmin> _perguntas = [
    const PerguntaCategoriaAdmin(
      id: 'p-1',
      categoriaId: 'c-1',
      texto: 'Qual a voltagem do local?',
      tipo: 'escolha_unica',
      opcoes: ['110V', '220V', 'Bivolt'],
      obrigatoria: true,
      ordem: 1,
      ativa: true,
    ),
    const PerguntaCategoriaAdmin(
      id: 'p-2',
      categoriaId: 'c-1',
      texto: 'O imóvel possui escada disponível?',
      tipo: 'sim_nao',
      obrigatoria: false,
      ordem: 2,
      ativa: true,
    ),
  ];

  @override
  Future<List<PerguntaCategoriaAdmin>> listarPerguntasCategoria(String categoriaId) => _ler(
        () => _perguntas.where((p) => p.categoriaId == categoriaId).toList(),
        [],
      );

  @override
  Future<PerguntaCategoriaAdmin> criarPerguntaCategoria(
    String categoriaId, {
    required String texto,
    required String tipo,
    List<String>? opcoes,
    bool obrigatoria = false,
    int ordem = 0,
    required String motivo,
  }) async {
    final p = PerguntaCategoriaAdmin(
      id: 'p-${_perguntas.length + 1}',
      categoriaId: categoriaId,
      texto: texto,
      tipo: tipo,
      opcoes: opcoes,
      obrigatoria: obrigatoria,
      ordem: ordem,
      ativa: true,
    );
    _perguntas.add(p);
    _registrar('categoria.pergunta_criada', 'categoria_perguntas', motivo);
    return p;
  }

  @override
  Future<PerguntaCategoriaAdmin> editarPerguntaCategoria(
    String categoriaId,
    String perguntaId, {
    String? texto,
    String? tipo,
    List<String>? opcoes,
    bool? obrigatoria,
    int? ordem,
    bool? ativa,
    required String motivo,
  }) async {
    final idx = _perguntas.indexWhere((p) => p.id == perguntaId);
    if (idx < 0) throw const ErroApi('Pergunta não encontrada.');
    final anterior = _perguntas[idx];
    final atualizado = PerguntaCategoriaAdmin(
      id: anterior.id,
      categoriaId: anterior.categoriaId,
      texto: texto ?? anterior.texto,
      tipo: tipo ?? anterior.tipo,
      opcoes: opcoes ?? anterior.opcoes,
      obrigatoria: obrigatoria ?? anterior.obrigatoria,
      ordem: ordem ?? anterior.ordem,
      ativa: ativa ?? anterior.ativa,
    );
    _perguntas[idx] = atualizado;
    _registrar('categoria.pergunta_editada', 'categoria_perguntas', motivo);
    return atualizado;
  }

  @override
  Future<void> desativarPerguntaCategoria(String categoriaId, String perguntaId, {required String motivo}) async {
    final idx = _perguntas.indexWhere((p) => p.id == perguntaId);
    if (idx >= 0) {
      final p = _perguntas[idx];
      _perguntas[idx] = PerguntaCategoriaAdmin(
        id: p.id,
        categoriaId: p.categoriaId,
        texto: p.texto,
        tipo: p.tipo,
        opcoes: p.opcoes,
        obrigatoria: p.obrigatoria,
        ordem: p.ordem,
        ativa: false,
      );
      _registrar('categoria.pergunta_desativada', 'categoria_perguntas', motivo);
    }
  }

  List<AlertaRisco> _alertasRisco = [
    const AlertaRisco(
      id: 'r-1',
      usuarioId: 'u-101',
      usuarioNome: 'Paulo R.',
      usuarioTipo: 'cliente',
      usuarioStatus: 'ativo',
      pedido: 'PED-10498',
      pedidoId: 'ped-exemplo-10498',
      tipo: 'valor_atipico',
      severidade: 'critica',
      detalhes: 'Pedido criado com valor de R\$ 3.000,00. O limite de atipicidade é R\$ 800,00 e o teto do pedido '
          'é R\$ 1.000,00, então a criação deveria ter sido barrada.',
      criadoEm: '2026-11-02T13:40:00Z',
    ),
    const AlertaRisco(
      id: 'r-2',
      usuarioId: 'u-102',
      usuarioNome: 'Marcos V.',
      usuarioTipo: 'profissional',
      usuarioStatus: 'ativo',
      pedido: 'PED-10482',
      pedidoId: 'ped-exemplo-10482',
      tipo: 'varios_pedidos_em_pouco_tempo',
      severidade: 'alta',
      detalhes: '3 pedidos de valor alto em 2 horas.',
      status: 'em_analise',
      responsavel: 'Emanuel Cabral',
      criadoEm: '2026-11-02T10:15:00Z',
    ),
    const AlertaRisco(
      id: 'r-3',
      usuarioId: 'u-103',
      usuarioNome: 'Carla M.',
      usuarioTipo: 'profissional',
      usuarioStatus: 'ativo',
      tipo: 'troca_de_chave_pix',
      severidade: 'media',
      detalhes: 'Chave alterada 2 vezes em 24 horas.',
      criadoEm: '2026-11-01T14:30:00Z',
    ),
  ];

  @override
  Future<List<AlertaRisco>> listarAlertasRisco() => _ler(() => List.of(_alertasRisco), []);

  /// `mensagem` devolvida pela trava e pela remoção; null = resposta sem o campo.
  String? mensagemRisco;

  /// Prazo máximo da trava por fraude; null = a rota falha.
  int? prazoMaximoTrava = 30;
  int leiturasDoPrazo = 0;

  @override
  Future<int> prazoMaximoTravaFraude() async {
    leiturasDoPrazo++;
    return prazoMaximoTrava ?? (throw const ErroApi('Indisponível (exemplo)', status: 503));
  }

  Map<String, Object?>? ultimaTrava;

  void _statusDoUsuario(String usuarioId, String status) {
    _alertasRisco = [for (final a in _alertasRisco) a.usuarioId == usuarioId ? a.comUsuarioStatus(status) : a];
  }

  @override
  Future<void> aplicarBloqueioPreventivo(String usuarioId, {required String motivo, String? motivoUsuario, List<String> clausulas = const []}) async {
    acoesDeConta.add((acao: 'aplicarBloqueioPreventivo', motivoUsuario: motivoUsuario, clausulas: clausulas));
    await Future<void>.delayed(atraso);
    _statusDoUsuario(usuarioId, 'bloqueado');
    _registrar('risco.bloqueio_preventivo', 'usuarios', motivo);
  }

  @override
  Future<void> desbloquearConta(String usuarioId, {required String motivo}) async {
    await Future<void>.delayed(atraso);
    _statusDoUsuario(usuarioId, 'ativo');
    _registrar('risco.desbloqueio', 'usuarios', motivo);
  }

  @override
  Future<String?> travarSaque(String usuarioId,
      {required String motivo,
      String? motivoUsuario,
      List<String> clausulas = const [],
      bool motivoFraude = false,
      int? limiteRetencaoCentavos,
      int? dias}) async {
    ultimaTrava = {'fraude': motivoFraude, 'limite': limiteRetencaoCentavos, 'dias': dias};
    acoesDeConta.add((acao: 'travarSaque', motivoUsuario: motivoUsuario, clausulas: clausulas));
    await Future<void>.delayed(atraso);
    _statusDoUsuario(usuarioId, 'restrito');
    _registrar('risco.saque_travado', 'perfis_profissional', motivo);
    return mensagemRisco;
  }

  @override
  Future<String?> destravarSaque(String usuarioId, {required String motivo}) async {
    await Future<void>.delayed(atraso);
    _statusDoUsuario(usuarioId, 'ativo');
    _registrar('risco.saque_destravado', 'perfis_profissional', motivo);
    return mensagemRisco;
  }

  @override
  Future<void> assumirAlertaRisco(String alertaId, {required String motivo}) async {
    await Future<void>.delayed(atraso);
    _alertasRisco = [
      for (final a in _alertasRisco)
        if (a.id == alertaId)
          AlertaRisco(
            id: a.id,
            usuarioId: a.usuarioId,
            usuarioNome: a.usuarioNome,
            usuarioTipo: a.usuarioTipo,
            usuarioStatus: a.usuarioStatus,
            pedido: a.pedido,
            pedidoId: a.pedidoId,
            tipo: a.tipo,
            severidade: a.severidade,
            detalhes: a.detalhes,
            status: 'em_analise',
            responsavel: _eu?.nome,
            criadoEm: a.criadoEm,
          )
        else
          a,
    ];
    _registrar('risco.alerta_assumido', 'alertas_risco', motivo);
  }

  @override
  Future<void> resolverAlertaRisco(String alertaId, {required String resultado, required String motivo}) async {
    await Future<void>.delayed(atraso);
    _alertasRisco = [for (final a in _alertasRisco) a.id == alertaId ? a.comResolucao(resultado) : a];
    _registrar('risco.alerta_resolvido', 'alertas_risco', motivo);
  }

  final List<CampanhaNotificacao> _campanhas = [
    const CampanhaNotificacao(
      id: 'cmp-1',
      titulo: 'Bem-vindo ao Trato',
      mensagem: 'Peça orçamentos de profissionais verificados na sua região.',
      segmento: 'clientes',
      totalDestinatarios: 2410,
      criadoEm: '2026-10-28T16:00:00Z',
      autor: 'Emanuel Cabral',
      enviados: 2410,
      entregues: 2356,
      abertos: 612,
    ),
    const CampanhaNotificacao(
      id: 'cmp-2',
      titulo: 'Atualize seus documentos',
      mensagem: 'Documentos vencidos impedem novos pedidos.',
      segmento: 'profissionais',
      tipo: 'operacional',
      totalDestinatarios: 1040,
      criadoEm: '2026-10-21T16:00:00Z',
      autor: 'Emanuel Cabral',
      enviados: 1040,
      entregues: 1028,
      abertos: 497,
    ),
  ];

  @override
  Future<List<CampanhaNotificacao>> listarCampanhasNotificacao() => _ler(() => List.of(_campanhas), []);

  /// Recusa da estimativa e do disparo (ex.: 503 sem ler o consentimento).
  ErroApi? falhaCampanha;

  @override
  Future<EstimativaCampanha> estimarCampanhaNotificacao({
    required String segmento,
    required String tipo,
    String? categoriaId,
    String? cidadeId,
  }) async {
    if (falhaCampanha != null) throw falhaCampanha!;
    await Future<void>.delayed(atraso);
    final base = switch (segmento) {
      'clientes' => 3000,
      'profissionais' => 902,
      'todos' => 3902,
      _ => 640,
    };
    final fora = tipo == 'marketing' ? 412 : 0;
    return EstimativaCampanha(destinatarios: base - fora, desativaram: fora);
  }

  @override
  Future<CampanhaNotificacao> dispararCampanhaNotificacao({
    required String titulo,
    required String mensagem,
    required String segmento,
    String tipo = 'marketing',
    String? categoriaId,
    String? cidadeId,
    required String motivo,
  }) async {
    if (falhaCampanha != null) throw falhaCampanha!;
    await Future<void>.delayed(atraso);
    final c = CampanhaNotificacao(
      id: 'cmp-${_campanhas.length + 1}',
      titulo: titulo,
      mensagem: mensagem,
      segmento: segmento,
      tipo: tipo,
      categoriaId: categoriaId,
      cidadeId: cidadeId,
      totalDestinatarios: 120,
      criadoEm: DateTime.now().toIso8601String(),
      autor: _eu?.nome,
      enviados: 120,
    );
    _campanhas.insert(0, c);
    _registrar('notificacao.campanha_disparada', 'campanhas_notificacao', motivo);
    return c;
  }

  final List<CupomAdmin> _cupons = [
    const CupomAdmin(
      id: 'cup-1',
      codigo: 'BEMVINDO10',
      tipo: 'percentual',
      valor: 10,
      valorMinimoCentavos: 5000,
      limiteUsos: 100,
      limitePorUsuario: 1,
      usosAtuais: 14,
      validoAte: '2026-12-31',
      campanha: 'Boas-vindas',
      ativo: true,
      criadoEm: '2026-10-29T10:00:00Z',
    ),
    const CupomAdmin(
      id: 'cup-2',
      codigo: 'PINTURA20',
      tipo: 'fixo',
      valor: 2000,
      valorMinimoCentavos: 15000,
      limiteUsos: 150,
      usosAtuais: 37,
      validoAte: '2026-11-30',
      campanha: 'Lançamento Pintor',
      ativo: true,
      criadoEm: '2026-10-30T10:00:00Z',
    ),
    const CupomAdmin(
      id: 'cup-3',
      codigo: 'TESTEJUNHO',
      tipo: 'percentual',
      valor: 5,
      valorMinimoCentavos: 0,
      limiteUsos: 50,
      usosAtuais: 0,
      ativo: false,
      criadoEm: '2026-10-31T10:00:00Z',
    ),
  ];

  @override
  Future<List<CupomAdmin>> listarCupons() => _ler(() => List.of(_cupons), []);

  @override
  Future<CupomAdmin> criarCupom({
    required String codigo,
    required String tipo,
    required int valor,
    int valorMinimoCentavos = 0,
    int? limiteUsos,
    int? limitePorUsuario,
    String? validoDesde,
    String? validoAte,
    String? campanha,
    required String motivo,
  }) async {
    await Future<void>.delayed(atraso);
    if (_cupons.any((c) => c.codigo == codigo.toUpperCase())) {
      throw ErroApi("O cupom '${codigo.toUpperCase()}' já está cadastrado.");
    }
    final c = CupomAdmin(
      id: 'cup-${_cupons.length + 1}',
      codigo: codigo.toUpperCase(),
      tipo: tipo,
      valor: valor,
      valorMinimoCentavos: valorMinimoCentavos,
      limiteUsos: limiteUsos,
      limitePorUsuario: limitePorUsuario,
      usosAtuais: 0,
      validoDesde: validoDesde,
      validoAte: validoAte,
      campanha: campanha,
      ativo: true,
      criadoEm: DateTime.now().toIso8601String(),
    );
    _cupons.insert(0, c);
    _registrar('cupom.criado', 'cupons', motivo);
    return c;
  }

  @override
  Future<CupomAdmin> alterarStatusCupom(String cupomId, {required bool ativo, required String motivo}) async {
    await Future<void>.delayed(atraso);
    final idx = _cupons.indexWhere((c) => c.id == cupomId);
    if (idx < 0) throw const ErroApi('Cupom não encontrado.');
    _cupons[idx] = _cupons[idx].comAtivo(ativo);
    _registrar(ativo ? 'cupom.ativado' : 'cupom.desativado', 'cupons', motivo);
    return _cupons[idx];
  }

  @override
  Future<void> excluirCupom(String cupomId, {required String motivo}) async {
    _cupons.removeWhere((c) => c.id == cupomId);
    _registrar('cupom.excluido', 'cupons', motivo);
  }

  MoedasConfig _moedas = const MoedasConfig(
    ativo: true,
    bonusAvaliacaoMoedas: 5,
    valorMoedaCentavos: 10,
    tetoMensalMoedas: 200,
    minServicoCentavos: 5000,
    maxBonusPorProfissionalMes: 100,
    maxDescontoPercentual: 20,
    validadeDias: 90,
    orcamentoMensalDescontoCentavos: 5000000,
    avisoPercentual: 80,
    tetoDescontoClienteMesCentavos: 20000,
    tetoDiarioDescontoCentavos: 200000,
    diasLiberacaoBonus: 7,
    extras: {
      'bonus_avaliacao_profissional_moedas': 50,
      'exclusividade_custo_moedas': 100,
      'exclusividade_duracao_horas': 48,
      'exclusividade_max_simultaneas': 3,
      'exclusividade_prazo_resposta_horas': 6,
      'exclusividade_bloqueio_recusa_dias': 30,
    },
  );

  /// Última configuração gravada (para os testes conferirem o que foi ao backend).
  MoedasConfig get moedasConfigAtual => _moedas;

  @override
  Future<MoedasOrcamento> orcamentoMoedas() => _ler(() {
        final total = _moedas.orcamentoMensalDescontoCentavos;
        final pct = total == 0 ? 0.0 : moedasUsadoCentavos * 100 / total;
        return MoedasOrcamento(
          mesRef: '2026-11',
          orcamentoCentavos: total,
          usadoCentavos: moedasUsadoCentavos,
          percentualUsado: pct,
          aviso: pct >= _moedas.avisoPercentual,
          diaRef: '2026-11-20',
          usadoDiaCentavos: moedasUsadoDiaCentavos,
          tetoDiaCentavos: _moedas.tetoDiarioDescontoCentavos,
        );
      }, const MoedasOrcamento(mesRef: '2026-11', orcamentoCentavos: 0, usadoCentavos: 0, percentualUsado: 0, aviso: false));

  @override
  Future<MoedasConfig> carregarMoedasConfig() => _ler(() => _moedasVisivel, _moedasVisivel);

  MoedasConfig get _moedasVisivel {
    final m = _moedas;
    if (!moedasSemExtras && moedasSemChaves.isEmpty) return m;
    return MoedasConfig(
      ativo: m.ativo,
      bonusAvaliacaoMoedas: m.bonusAvaliacaoMoedas,
      valorMoedaCentavos: m.valorMoedaCentavos,
      tetoMensalMoedas: m.tetoMensalMoedas,
      minServicoCentavos: m.minServicoCentavos,
      maxBonusPorProfissionalMes: m.maxBonusPorProfissionalMes,
      maxDescontoPercentual: m.maxDescontoPercentual,
      validadeDias: m.validadeDias,
      orcamentoMensalDescontoCentavos: m.orcamentoMensalDescontoCentavos,
      avisoPercentual: m.avisoPercentual,
      tetoDescontoClienteMesCentavos: m.tetoDescontoClienteMesCentavos,
      tetoDiarioDescontoCentavos: m.tetoDiarioDescontoCentavos,
      diasLiberacaoBonus: m.diasLiberacaoBonus,
      extras: {
        for (final e in m.extras.entries)
          if (!moedasSemExtras && !moedasSemChaves.contains(e.key)) e.key: e.value,
      },
    );
  }

  @override
  Future<MoedasConfig> salvarMoedasConfig(MoedasConfig config, {required String motivo, String? avisoReferencia}) async {
    await Future<void>.delayed(atraso);
    ultimaReferenciaDeAviso = avisoReferencia;
    if (falhaMoedas != null) throw falhaMoedas!;
    _moedas = config;
    _registrar('moedas.config_alterada', 'moedas_config', motivo);
    return _moedas;
  }

  ErroApi? falhaMoedas;
  ErroApi? falhaMoedasUsuario;
  String? ultimaReferenciaDeAviso;
  final moedasPorUsuario = <String, MoedasUsuario>{};
  final concessoesMoedas = <Map<String, Object?>>[];
  final cancelamentosFraudeMoedas = <Map<String, Object?>>[];

  @override
  Future<MoedasUsuario> consultarMoedasUsuario(String usuarioId, {int limite = 30}) async {
    await Future<void>.delayed(atraso);
    if (falhaMoedasUsuario != null) throw falhaMoedasUsuario!;
    final atual = moedasPorUsuario[usuarioId] ??
        MoedasUsuario(usuarioId: usuarioId, saldoCliente: 0, saldoProfissional: 0);
    return MoedasUsuario(
      usuarioId: atual.usuarioId,
      saldoCliente: atual.saldoCliente,
      saldoProfissional: atual.saldoProfissional,
      pendentesCliente: atual.pendentesCliente,
      pendentesProfissional: atual.pendentesProfissional,
      extratoCliente: atual.extratoCliente.take(limite).toList(),
      extratoProfissional: atual.extratoProfissional.take(limite).toList(),
    );
  }

  @override
  Future<ResultadoConcederMoedas> concederMoedasUsuario(
    String usuarioId, {
    required String carteira,
    required int quantidade,
    int? validadeDias,
    required String motivo,
    String? chaveIdempotencia,
    String? referenciaId,
  }) async {
    await Future<void>.delayed(atraso);
    if (falhaMoedasUsuario != null) throw falhaMoedasUsuario!;
    final limpo = motivo.trim();
    if (limpo.length < 10) {
      throw const ErroApi('Informe um motivo com pelo menos 10 caracteres.', status: 422);
    }
    if (quantidade <= 0) {
      throw const ErroApi('Quantidade deve ser maior que zero.', status: 422);
    }
    concessoesMoedas.add({
      'usuario_id': usuarioId,
      'carteira': carteira,
      'quantidade': quantidade,
      'validade_dias': validadeDias,
      'motivo': limpo,
      'chave_idempotencia': chaveIdempotencia,
      'referencia_id': referenciaId,
    });
    final atual = moedasPorUsuario[usuarioId] ??
        MoedasUsuario(usuarioId: usuarioId, saldoCliente: 0, saldoProfissional: 0);
    final agora = DateTime(2026, 11, 27, 15, 0);
    final dias = validadeDias ?? _moedas.validadeDias ?? 90;
    final expiraEm = agora.add(Duration(days: dias));
    final chave = 'admin-conceder:$usuarioId:$carteira:${chaveIdempotencia ?? 'fake-${concessoesMoedas.length}'}';
    final lanc = LancamentoMoedaUsuario(
      tipo: 'ajuste',
      quantidade: quantidade,
      carteira: carteira,
      chaveIdempotencia: chave,
      criadaEm: agora,
      expiraEm: expiraEm,
      referenciaId: referenciaId,
    );
    final novoSaldoCliente = carteira == 'cliente' ? atual.saldoCliente + quantidade : atual.saldoCliente;
    final novoSaldoProf = carteira == 'profissional' ? atual.saldoProfissional + quantidade : atual.saldoProfissional;
    moedasPorUsuario[usuarioId] = MoedasUsuario(
      usuarioId: usuarioId,
      saldoCliente: novoSaldoCliente,
      saldoProfissional: novoSaldoProf,
      pendentesCliente: atual.pendentesCliente,
      pendentesProfissional: atual.pendentesProfissional,
      extratoCliente: carteira == 'cliente' ? [lanc, ...atual.extratoCliente] : atual.extratoCliente,
      extratoProfissional: carteira == 'profissional' ? [lanc, ...atual.extratoProfissional] : atual.extratoProfissional,
    );
    _registrar('moedas.conceder_compensacao', 'moedas_lancamentos', limpo);
    return ResultadoConcederMoedas(
      usuarioId: usuarioId,
      carteira: carteira,
      quantidade: quantidade,
      expiraEm: expiraEm,
      chaveIdempotencia: chave,
      idempotente: false,
      saldoAtual: carteira == 'cliente' ? novoSaldoCliente : novoSaldoProf,
    );
  }

  @override
  Future<ResultadoCancelarFraudeMoedas> cancelarFraudeMoedasUsuario(
    String usuarioId, {
    required String carteira,
    required int quantidade,
    required bool cancelarPendentes,
    required String motivo,
    String? chaveIdempotencia,
    String? referenciaId,
  }) async {
    await Future<void>.delayed(atraso);
    if (falhaMoedasUsuario != null) throw falhaMoedasUsuario!;
    final limpo = motivo.trim();
    if (limpo.length < 10) {
      throw const ErroApi('Informe um motivo com pelo menos 10 caracteres.', status: 422);
    }
    if (quantidade == 0 && !cancelarPendentes) {
      throw const ErroApi('Informe quantidade maior que zero ou marque cancelar pendentes.', status: 422);
    }
    final atual = moedasPorUsuario[usuarioId] ??
        MoedasUsuario(usuarioId: usuarioId, saldoCliente: 0, saldoProfissional: 0);
    final saldoAntes = carteira == 'cliente' ? atual.saldoCliente : atual.saldoProfissional;
    if (quantidade > saldoAntes) {
      throw ErroApi(
        'Saldo insuficiente na carteira $carteira (disponível: $saldoAntes, solicitado: $quantidade).',
        status: 409,
      );
    }
    cancelamentosFraudeMoedas.add({
      'usuario_id': usuarioId,
      'carteira': carteira,
      'quantidade': quantidade,
      'cancelar_pendentes': cancelarPendentes,
      'motivo': limpo,
      'chave_idempotencia': chaveIdempotencia,
      'referencia_id': referenciaId,
    });
    final agora = DateTime(2026, 11, 27, 15, 0);
    final chave = 'admin-fraude:$usuarioId:$carteira:${chaveIdempotencia ?? 'fake-${cancelamentosFraudeMoedas.length}'}';
    final pendentesCancelados = cancelarPendentes
        ? (carteira == 'cliente' ? atual.pendentesCliente.length : atual.pendentesProfissional.length)
        : 0;
    final novoSaldoCliente = carteira == 'cliente' ? atual.saldoCliente - quantidade : atual.saldoCliente;
    final novoSaldoProf = carteira == 'profissional' ? atual.saldoProfissional - quantidade : atual.saldoProfissional;
    final lanc = quantidade > 0
        ? LancamentoMoedaUsuario(
            tipo: 'ajuste',
            quantidade: -quantidade,
            carteira: carteira,
            chaveIdempotencia: chave,
            criadaEm: agora,
            referenciaId: referenciaId,
          )
        : null;
    moedasPorUsuario[usuarioId] = MoedasUsuario(
      usuarioId: usuarioId,
      saldoCliente: novoSaldoCliente,
      saldoProfissional: novoSaldoProf,
      pendentesCliente: carteira == 'cliente' && cancelarPendentes ? const [] : atual.pendentesCliente,
      pendentesProfissional: carteira == 'profissional' && cancelarPendentes ? const [] : atual.pendentesProfissional,
      extratoCliente: carteira == 'cliente' && lanc != null ? [lanc, ...atual.extratoCliente] : atual.extratoCliente,
      extratoProfissional:
          carteira == 'profissional' && lanc != null ? [lanc, ...atual.extratoProfissional] : atual.extratoProfissional,
    );
    if (quantidade > 0 || pendentesCancelados > 0) {
      _registrar('moedas.cancelar_fraude', 'moedas_lancamentos', limpo);
    }
    return ResultadoCancelarFraudeMoedas(
      usuarioId: usuarioId,
      carteira: carteira,
      quantidadeDebitada: quantidade,
      pendentesCancelados: pendentesCancelados,
      chaveIdempotencia: chave,
      idempotente: false,
      saldoAtual: carteira == 'cliente' ? novoSaldoCliente : novoSaldoProf,
    );
  }
  final avisosTratinhos = <Map<String, Object>>[];

  /// Falhas devolvidas por envio, na ordem; sem item = zero.
  List<int> falhasDoAviso = [];

  @override
  Future<ResultadoAvisoPrevio> enviarAvisoTratinhos(
      {required String referencia,
      required DateTime vigencia,
      required String resumo,
      required String motivo,
      Map<String, Object> mudancas = const {}}) async {
    await Future<void>.delayed(atraso);
    final falhas = avisosTratinhos.length < falhasDoAviso.length ? falhasDoAviso[avisosTratinhos.length] : 0;
    avisosTratinhos.add({'referencia': referencia, 'resumo': resumo, 'motivo': motivo, 'mudancas': mudancas});
    return ResultadoAvisoPrevio(antecedenciaMinimaDias: 30, destinatarios: 10, avisosNovos: 20, falhas: falhas);
  }

  final outrosAvisosPrevios = <Map<String, Object>>[];

  Future<ResultadoAvisoPrevio> _outroAviso(Map<String, Object> dados) async {
    await Future<void>.delayed(atraso);
    final falhas = outrosAvisosPrevios.length < falhasDoAviso.length ? falhasDoAviso[outrosAvisosPrevios.length] : 0;
    outrosAvisosPrevios.add(dados);
    return ResultadoAvisoPrevio(antecedenciaMinimaDias: 30, destinatarios: 1, avisosNovos: 2, falhas: falhas);
  }

  @override
  Future<ResultadoAvisoPrevio> enviarAvisoTermos(
          {required String referencia,
          required DateTime vigencia,
          required String resumo,
          required String motivo,
          required String link}) =>
      _outroAviso({'tipo': 'termos', 'referencia': referencia, 'resumo': resumo, 'motivo': motivo, 'link': link});

  @override
  Future<ResultadoAvisoPrevio> enviarAvisoInatividade(
          {required String usuarioId, required String referencia, required DateTime vigencia}) =>
      _outroAviso({'tipo': 'inatividade', 'usuario_id': usuarioId, 'referencia': referencia});

  static const _tetos = {
    'administrador': 500000,
    'financeiro': 200000,
    'lider_suporte': 200000,
    'mediador': 50000,
    'atendente_n2': 50000,
    'atendente_n1': 30000,
  };

  List<MembroEquipeAdmin> _equipe = [
    const MembroEquipeAdmin(
      usuarioId: 'eq-1',
      nome: 'Emanuel Cabral',
      email: 'emanuel@example.test',
      papel: 'administrador',
      ativo: true,
      alcadaCentavos: 500000,
      criadoEm: '2026-10-29T09:00:00Z',
      ultimoAcesso: '2026-11-02T14:20:00Z',
      tetoPapelCentavos: 500000,
    ),
    const MembroEquipeAdmin(
      usuarioId: 'eq-2',
      nome: 'João Vitor Cardoso',
      email: 'joao.cardoso@example.test',
      papel: 'financeiro',
      ativo: true,
      alcadaCentavos: 200000,
      criadoEm: '2026-10-29T09:00:00Z',
      ultimoAcesso: '2026-11-01T18:02:00Z',
      tetoPapelCentavos: 200000,
    ),
    const MembroEquipeAdmin(
      usuarioId: 'eq-3',
      nome: 'Bruna Teixeira',
      email: 'bruna.teixeira@example.test',
      papel: 'atendente_n1',
      ativo: true,
      alcadaCentavos: 30000,
      criadoEm: '2026-10-30T09:00:00Z',
      ultimoAcesso: '2026-11-01T09:00:00Z',
      tetoPapelCentavos: 30000,
    ),
    const MembroEquipeAdmin(
      usuarioId: 'eq-4',
      nome: 'Larissa Prado',
      email: 'larissa.prado@example.test',
      papel: 'atendente_n1',
      ativo: true,
      alcadaCentavos: 0,
      criadoEm: '2026-10-31T09:00:00Z',
      status: 'convite_enviado',
      tetoPapelCentavos: 30000,
    ),
  ];

  @override
  Future<List<MembroEquipeAdmin>> listarEquipe() => _ler(() => List.of(_equipe), []);

  @override
  Future<Map<String, int>> tetosDosPapeis() async => Map.of(_tetos);

  void _validarConcessao(String papel, int alcada) {
    final teto = _tetos[papel] ?? 0;
    if (alcada > teto) throw const ErroApi('A alçada passa do teto do papel. Ajuste o valor.');
  }

  int _administradoresAtivos([String? exceto]) =>
      _equipe.where((m) => m.papel == 'administrador' && m.ativo && m.usuarioId != exceto).length;

  @override
  Future<MembroEquipeAdmin> adicionarMembroEquipe({
    required String nome,
    required String email,
    required String papel,
    int alcadaCentavos = 0,
    required String motivo,
  }) async {
    await Future<void>.delayed(atraso);
    _validarConcessao(papel, alcadaCentavos);
    if (_equipe.any((m) => m.email.toLowerCase() == email.trim().toLowerCase() && m.ativo)) {
      throw const ErroApi('Este e-mail já tem acesso. Edite o colaborador existente.');
    }
    final m = MembroEquipeAdmin(
      usuarioId: 'eq-${_equipe.length + 1}',
      nome: nome,
      email: email,
      papel: papel,
      ativo: true,
      alcadaCentavos: alcadaCentavos,
      criadoEm: DateTime.now().toIso8601String(),
      status: 'convite_enviado',
      tetoPapelCentavos: _tetos[papel] ?? 0,
    );
    _equipe = [..._equipe, m];
    _registrar('equipe.membro_adicionado', 'equipe', motivo);
    return m;
  }

  MembroEquipeAdmin _copia(MembroEquipeAdmin m, {String? papel, int? alcada, bool? ativo}) => MembroEquipeAdmin(
        usuarioId: m.usuarioId,
        nome: m.nome,
        email: m.email,
        papel: papel ?? m.papel,
        ativo: ativo ?? m.ativo,
        alcadaCentavos: alcada ?? m.alcadaCentavos,
        criadoEm: m.criadoEm,
        status: (ativo ?? m.ativo) ? (m.status == 'revogado' ? 'ativo' : m.status) : 'revogado',
        ultimoAcesso: m.ultimoAcesso,
        tetoPapelCentavos: _tetos[papel ?? m.papel] ?? m.tetoPapelCentavos,
      );

  @override
  Future<MembroEquipeAdmin> editarMembroEquipe(
    String usuarioId, {
    String? papel,
    int? alcadaCentavos,
    bool? ativo,
    required String motivo,
  }) async {
    await Future<void>.delayed(atraso);
    final idx = _equipe.indexWhere((m) => m.usuarioId == usuarioId);
    if (idx < 0) throw const ErroApi('Membro da equipe não encontrado.');
    final ant = _equipe[idx];
    final novoPapel = papel ?? ant.papel;
    _validarConcessao(novoPapel, alcadaCentavos ?? ant.alcadaCentavos);
    final deixaDeSerAdmin = ant.papel == 'administrador' && ant.ativo && (novoPapel != 'administrador' || ativo == false);
    if (deixaDeSerAdmin && _administradoresAtivos(usuarioId) == 0) {
      throw const ErroApi('Este é o único Administrador ativo: não pode ser revogado nem rebaixado.');
    }
    final atualizado = _copia(ant, papel: papel, alcada: alcadaCentavos, ativo: ativo);
    _equipe = [for (var i = 0; i < _equipe.length; i++) i == idx ? atualizado : _equipe[i]];
    _registrar('equipe.membro_atualizado', 'equipe', motivo);
    return atualizado;
  }

  @override
  Future<void> revogarMembroEquipe(String usuarioId, {required String motivo}) async {
    await Future<void>.delayed(atraso);
    final idx = _equipe.indexWhere((m) => m.usuarioId == usuarioId);
    if (idx < 0) return;
    final ant = _equipe[idx];
    if (ant.papel == 'administrador' && ant.ativo && _administradoresAtivos(usuarioId) == 0) {
      throw const ErroApi('Este é o único Administrador ativo: não pode ser revogado nem rebaixado.');
    }
    _equipe = [for (var i = 0; i < _equipe.length; i++) i == idx ? _copia(ant, ativo: false) : _equipe[i]];
    _registrar('equipe.acesso_revogado', 'equipe', motivo);
  }

  // ---------- Financeiro: contestações, alertas, conciliação, fechamento ----------

  final Set<String> _mesesFechados = {};

  @override
  Future<List<ContestacaoCartao>> listarContestacoes({String? status}) => _ler(
        () => [
          ContestacaoCartao(
            id: 'dp_1',
            pedido: 'PED-10482 · Pintura da sala',
            valorCentavos: 107500,
            motivo: 'Cliente diz que não fez a compra',
            status: 'aberta',
            abertaEm: _base.subtract(const Duration(days: 1)),
            prazoProvas: _base.add(const Duration(days: 6)),
            horasParaPrazo: 144,
            cobrancaId: 'pi_1',
          ),
          ContestacaoCartao(
            id: 'dp_2',
            pedido: 'PED-10390 · Instalação de chuveiro',
            valorCentavos: 18000,
            motivo: 'Cliente diz que o serviço ficou ruim',
            status: 'perdida',
            abertaEm: _base.subtract(const Duration(days: 30)),
            encerradaEm: _base.subtract(const Duration(days: 2)),
            repasseLiberado: true,
          ),
        ].where((c) => status == null || (status == 'em_aberto' ? c.emAberto : c.status == status)).toList(),
        const <ContestacaoCartao>[],
      );

  @override
  Future<AlertasFinanceiros> alertasFinanceiros() => _ler(
        () => AlertasFinanceiros(
          minutosPagamentoParado: 30,
          provedorLigado: true,
          pagamentosParados: [
            PagamentoParado(
              cobrancaId: 'pi_parado',
              pedido: 'PED-10501',
              valorCentavos: 32250,
              meio: 'pix',
              criadaEm: _base.subtract(const Duration(minutes: 52)),
              minutosParado: 52,
              clienteAvisou: true,
            ),
          ],
          repassesComFalha: [
            EventoEmRevisao(
              eventoId: 'evt_falha',
              tipo: 'payout.failed',
              recebidoEm: _base,
              motivo: 'repasse falhou (payout.failed): Conta encerrada no banco; repasse r-1 do pedido p-1',
            ),
          ],
          estornosPendentes: const [],
          eventosEmRevisao: const [],
          contestacoesEmAberto: 1,
        ),
        const AlertasFinanceiros(
          minutosPagamentoParado: 30,
          provedorLigado: true,
          pagamentosParados: [],
          repassesComFalha: [],
          estornosPendentes: [],
          eventosEmRevisao: [],
          contestacoesEmAberto: 0,
        ),
      );

  @override
  Future<ConsultaCobranca> consultarCobranca(String cobrancaId) async {
    await Future<void>.delayed(atraso);
    _registrar('pagamento.consultado_no_provedor', 'pagamentos:$cobrancaId', null);
    return const ConsultaCobranca(
      statusNoProvedor: 'paga',
      statusNoTrato: 'aguardando',
      orientacao: 'O provedor já confirmou o pagamento, mas o aviso não chegou ao Trato. Reenvie o evento '
          'payment_intent.succeeded pelo painel do provedor: o Trato só marca pago pelo aviso assinado.',
    );
  }

  @override
  Future<ConciliacaoDia> conciliacaoDoDia(DateTime dia) => _ler(
        () {
          const linhas = [
            LinhaConciliacao(
              tipo: 'cobranca',
              referencia: 'pi_1',
              pedido: 'PED-10482',
              valorProvedorCentavos: 107500,
              valorTratoCentavos: 107500,
              situacao: 'confere',
            ),
            LinhaConciliacao(
              tipo: 'cobranca',
              referencia: 'pi_9',
              pedido: null,
              valorProvedorCentavos: 5000,
              valorTratoCentavos: 0,
              situacao: 'so_no_provedor',
            ),
          ];
          return ConciliacaoDia(
            dia: dia,
            confere: false,
            cobradoProvedorCentavos: 112500,
            cobradoTratoCentavos: 107500,
            taxasProvedorCentavos: 4300,
            divergencias: [linhas[1]],
            linhas: linhas,
          );
        },
        ConciliacaoDia(
          dia: dia,
          confere: true,
          cobradoProvedorCentavos: 0,
          cobradoTratoCentavos: 0,
          taxasProvedorCentavos: 0,
          divergencias: const [],
          linhas: const [],
        ),
      );

  @override
  Future<List<EventoProvedor>> listarEventosProvedor({int limite = 50}) => _ler(
        () => [
          EventoProvedor(
            eventoId: 'evt_falha',
            tipo: 'payout.failed',
            recebidoEm: _base,
            revisao: 'repasse falhou (payout.failed): Conta encerrada no banco.',
          ),
          EventoProvedor(
            eventoId: 'evt_1',
            tipo: 'payment_intent.succeeded',
            recebidoEm: _base.subtract(const Duration(hours: 2)),
            pedidoId: 'p-1',
            referencia: 'pi_1',
            valorCentavos: 107500,
          ),
        ],
        const <EventoProvedor>[],
      );

  @override
  Future<List<MesFinanceiro>> listarMeses({int ultimos = 12}) => _ler(
        () => [
          const MesFinanceiro(mes: '2026-10', fechado: false, podeFechar: false),
          MesFinanceiro(mes: '2026-09', fechado: _mesesFechados.contains('2026-09'), podeFechar: !_mesesFechados.contains('2026-09')),
        ],
        const <MesFinanceiro>[],
      );

  static const _totaisSetembro = {
    'cobrancas': 38,
    'cobrado_centavos': 1284500,
    'devolvido_centavos': 12000,
    'entrada_liquida_centavos': 1272500,
    'receita_taxas_centavos': 89300,
    'liberado_profissionais_centavos': 1080000,
    'pago_profissionais_centavos': 0,
    'retido_fim_centavos': 103200,
    'a_liberar_fim_centavos': 0,
    'liberado_fim_centavos': 1080000,
    'contestacoes_perdidas': 1,
    'contestacoes_perdidas_centavos': 18000,
    'custo_cupons_centavos': 4500,
    'lancamentos': 131,
  };

  @override
  Future<FechamentoMes> verFechamento(String mes) => _ler(
        () {
          final fechado = _mesesFechados.contains(mes);
          return FechamentoMes(
            mes: mes,
            fechado: fechado,
            podeFechar: !fechado && mes != '2026-10',
            totais: _totaisSetembro,
            gravado: fechado ? _totaisSetembro : null,
            confere: fechado ? true : null,
            hash: fechado ? 'a' * 64 : null,
            fechadoPorNome: fechado ? 'Financeiro de teste' : null,
            fechadoEm: fechado ? _base : null,
          );
        },
        FechamentoMes(mes: mes, fechado: false, podeFechar: false, totais: const {}),
      );

  @override
  Future<FechamentoMes> fecharMes(String mes, {required String motivo}) async {
    await Future<void>.delayed(atraso);
    _mesesFechados.add(mes);
    _registrar('financeiro.mes_fechado', 'fechamentos_mensais:$mes', motivo);
    return verFechamento(mes);
  }

  @override
  Future<ArquivoPronto> exportarFechamento(String mes) async {
    await Future<void>.delayed(atraso);
    _registrar('relatorio.exportado', 'relatorios', null);
    return ArquivoPronto(url: 'https://exemplo.test/baixar/fechamento-$mes', nomeArquivo: 'trato_fechamento_$mes.csv');
  }

  @override
  Future<ArquivoPronto> extratoProfissional(
    String usuarioId, {
    required DateTime inicio,
    required DateTime fim,
    required String motivo,
  }) async {
    await Future<void>.delayed(atraso);
    _registrar('relatorio.exportado', 'usuarios:$usuarioId', motivo);
    return const ArquivoPronto(url: 'https://exemplo.test/baixar/extrato', nomeArquivo: 'trato_extrato.pdf');
  }

  /// Downloads pedidos pela tela (url, nome).
  final List<(String, String)> downloads = [];

  /// Erro a lançar no próximo download (simula link usado/vencido).
  Object? erroDownload;

  @override
  Future<void> baixarArquivo(String url, String nomeArquivo) async {
    await Future<void>.delayed(atraso);
    final e = erroDownload;
    if (e != null) throw e;
    downloads.add((url, nomeArquivo));
  }

  @override
  Future<RelatorioPronto> solicitarRelatorio(
    String tipo, {
    DateTime? inicio,
    DateTime? fim,
    String? cidadeId,
    String formato = 'excel_br',
    required String motivo,
  }) async {
    await Future<void>.delayed(atraso);
    _registrar(
      'relatorio.exportado',
      'relatorios',
      motivo,
      detalhes: {
        'relatorio': tipo,
        'inicio': inicio?.toIso8601String().substring(0, 10),
        'fim': fim?.toIso8601String().substring(0, 10),
        'formato': formato,
      },
    );
    return RelatorioPronto(
      url: 'https://api.trato.local/v1/admin/relatorios/baixar/exemplo',
      nomeArquivo: 'trato_${tipo}_exemplo.csv',
      linhas: 128,
      colunas: tipo == 'financeiro' ? 15 : (tipo == 'pedidos' ? 10 : 11),
      comDadosPessoais: tipo == 'financeiro',
    );
  }
}
