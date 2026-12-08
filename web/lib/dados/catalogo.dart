import 'cliente_api.dart';
import 'erros.dart';

// Catálogo em 3 níveis (docs/spec-catalogo-3-niveis.md): categoria (grupo) -> serviço ->
// subcategoria (item). Mesmo contrato de `app/lib/dados/catalogo_grupos.dart`.

class ItemCatalogo {
  const ItemCatalogo({required this.id, required this.nome, this.exigeRegistro = false});

  final String id;
  final String nome;
  final bool exigeRegistro;
}

/// Serviço (linha de `categorias`): é o `categoria_id` do pedido.
class ServicoCatalogo {
  const ServicoCatalogo({
    required this.id,
    required this.nome,
    this.presencial = true,
    this.itens = const [],
    this.exigeRegistro = false,
  });

  final String id;
  final String nome;
  final bool presencial;
  final List<ItemCatalogo> itens;
  final bool exigeRegistro;
}

/// Categoria mostrada na tela (o "grupo" do backend).
class GrupoCatalogo {
  const GrupoCatalogo({
    required this.id,
    required this.nome,
    this.ordem = 0,
    this.servicos = const [],
  });

  final String id;
  final String nome;
  final int ordem;
  final List<ServicoCatalogo> servicos;

  bool get exigeRegistro =>
      servicos.any((s) => s.exigeRegistro || s.itens.any((i) => i.exigeRegistro));
}

const avisoExigeRegistro =
    'Este serviço pode exigir registro profissional. O Trato não confere esse registro.';

List<Map<dynamic, dynamic>> _mapas(Object? bruto) =>
    bruto is List ? [for (final x in bruto) if (x is Map) x] : const [];

String _texto(Object? v) => v is String ? v.trim() : '';

bool _valido(Map<dynamic, dynamic> m) =>
    _texto(m['id']).isNotEmpty && _texto(m['nome']).isNotEmpty;

List<ItemCatalogo> _itens(Object? bruto) => [
      for (final i in _mapas(bruto))
        if (_valido(i))
          ItemCatalogo(
            id: _texto(i['id']),
            nome: _texto(i['nome']),
            exigeRegistro: i['exige_registro'] == true,
          ),
    ];

/// Corpo de `GET /v1/catalogo`. Formato desconhecido vira lista vazia.
List<GrupoCatalogo> lerCatalogo(Object? json) {
  if (json is! Map) return const [];
  return [
    for (final g in _mapas(json['categorias']))
      if (_valido(g))
        GrupoCatalogo(
          id: _texto(g['id']),
          nome: _texto(g['nome']),
          ordem: g['ordem'] is num ? (g['ordem'] as num).toInt() : 0,
          servicos: [
            for (final s in _mapas(g['servicos']))
              if (_valido(s))
                ServicoCatalogo(
                  id: _texto(s['id']),
                  nome: _texto(s['nome']),
                  presencial: s['presencial'] != false,
                  itens: _itens(s['itens']),
                  exigeRegistro: s['exige_registro'] == true,
                ),
          ],
        ),
  ].where((g) => g.servicos.isNotEmpty).toList()
    ..sort((a, b) => a.ordem.compareTo(b.ordem));
}

List<String> lerItensDoPedido(Map<String, dynamic> pedido) =>
    [for (final i in _itens(pedido['itens'])) i.nome];

bool lerExigeRegistro(Map<String, dynamic> pedido) => pedido['exige_registro'] == true;

class CidadeOpcao {
  const CidadeOpcao({required this.id, required this.rotulo});

  final String id;
  final String rotulo;
}

/// Pergunta que o admin configurou para o serviço.
class PerguntaPedido {
  const PerguntaPedido({
    required this.id,
    required this.texto,
    this.tipo = 'texto',
    this.opcoes = const [],
    this.obrigatoria = false,
  });

  final String id;
  final String texto;

  /// texto, numero, escolha_unica, multipla ou sim_nao.
  final String tipo;
  final List<String> opcoes;
  final bool obrigatoria;
}

/// O que o profissional já tem marcado (`GET /v1/profissional/perfil`).
class EscolhaProfissional {
  const EscolhaProfissional({
    this.grupoIds = const {},
    this.servicoIds = const {},
    this.aprovado = false,
  });

  /// Perfil aprovado: o backend não deixa mais trocar as categorias.
  final bool aprovado;

  final Set<String> grupoIds;
  final Set<String> servicoIds;

  /// Grupos marcados e os grupos dos serviços já vinculados (igual ao app).
  Set<String> marcados(List<GrupoCatalogo> grupos) => {
        for (final g in grupos)
          if (grupoIds.contains(g.id) || g.servicos.any((s) => servicoIds.contains(s.id))) g.id,
      };
}

Set<String> _ids(Object? bruto) => bruto is List ? {for (final id in bruto) '$id'} : <String>{};

class RepositorioCatalogo {
  RepositorioCatalogo(this._api);

  final ClienteApi _api;

  /// Sem a rota (servidor antigo) ou com falha, devolve vazio: o site segue como antes.
  Future<List<GrupoCatalogo>> grupos() async {
    try {
      return lerCatalogo(await _api.get('/v1/catalogo'));
    } on ErroTrato {
      return const [];
    }
  }

  Future<List<CidadeOpcao>> cidades() async => [
        for (final c in _mapas(await _api.get('/v1/catalogo/cidades')))
          if (_valido(c))
            CidadeOpcao(
              id: _texto(c['id']),
              rotulo: _texto(c['uf']).isEmpty
                  ? _texto(c['nome'])
                  : '${_texto(c['nome'])} · ${_texto(c['uf'])}',
            ),
      ];

  Future<List<PerguntaPedido>> perguntas(String servicoId) async => [
        for (final p in _mapas(await _api.get('/v1/catalogo/categorias/$servicoId/perguntas')))
          if (_texto(p['id']).isNotEmpty)
            PerguntaPedido(
              id: _texto(p['id']),
              texto: _texto(p['texto']),
              tipo: _texto(p['tipo']).isEmpty ? 'texto' : _texto(p['tipo']),
              opcoes: p['opcoes'] is List ? [for (final o in p['opcoes'] as List) '$o'] : const [],
              obrigatoria: p['obrigatoria'] == true,
            ),
      ];

  /// `POST /v1/pedidos`. Quem valida endereço, respostas e itens é o backend.
  Future<void> criarPedido(Map<String, Object?> corpo, {required String chave}) =>
      _api.post('/v1/pedidos', corpo: corpo, chaveIdempotencia: chave);

  Future<EscolhaProfissional> escolhaDoProfissional() async {
    final j = await _api.get('/v1/profissional/perfil') as Map<String, dynamic>;
    return EscolhaProfissional(
      grupoIds: _ids(j['grupo_ids']),
      servicoIds: _ids(j['categorias']),
      aprovado: j['status'] == 'aprovado',
    );
  }

  Future<void> salvarGrupos(Set<String> grupoIds) =>
      _api.patch('/v1/profissional/perfil', corpo: {'grupo_ids': grupoIds.toList()});
}
