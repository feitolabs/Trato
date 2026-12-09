import 'cliente_api.dart';
import 'erros.dart';

// CATÁLOGO EM 3 NÍVEIS (docs/spec-catalogo-3-niveis.md): categoria (grupo) -> serviço ->
// subcategoria (item). TODA a leitura desse contrato fica neste arquivo: se o backend mudar um
// nome de campo, o ajuste é só aqui.

class ItemCatalogo {
  const ItemCatalogo(
      {required this.id, required this.nome, this.exigeRegistro = false});

  final bool exigeRegistro;

  final String id;
  final String nome;
}

/// Serviço (linha de `categorias`): é o `categoria_id` do pedido.
class ServicoCatalogo {
  const ServicoCatalogo({
    required this.id,
    required this.nome,
    this.slug = '',
    this.remoto = false,
    this.presencial = true,
    this.itens = const [],
    this.exigeRegistro = false,
  });

  final bool exigeRegistro;
  final String id;
  final String nome;
  final String slug;
  final bool remoto;
  final bool presencial;
  final List<ItemCatalogo> itens;
}

/// Categoria mostrada na tela (o "grupo" do backend).
class GrupoCatalogo {
  const GrupoCatalogo({
    required this.id,
    required this.nome,
    this.slug = '',
    this.ordem = 0,
    this.servicos = const [],
  });

  final String id;
  final String nome;
  final String slug;
  final int ordem;
  final List<ServicoCatalogo> servicos;

  /// Algum serviço ou item da categoria é regulado.
  bool get exigeRegistro => servicos
      .any((s) => s.exigeRegistro || s.itens.any((i) => i.exigeRegistro));
}

/// Aviso dos serviços regulados (decisão do João, 08/12).
const avisoExigeRegistro =
    'Este serviço pode exigir registro profissional. O Trato não confere esse registro.';

/// O mesmo aviso quando o que se marca é a categoria inteira (cadastro do profissional).
const avisoCategoriaExigeRegistro = 'Esta categoria inclui serviços que podem exigir registro '
    'profissional. O Trato não confere esse registro.';

/// Repositório que sabe ler o catálogo em níveis. Lista vazia = servidor sem o catálogo novo.
abstract interface class CatalogoEmNiveis {
  Future<List<GrupoCatalogo>> grupos();
}

List<Map<dynamic, dynamic>> _mapas(Object? bruto) => bruto is List
    ? [
        for (final x in bruto)
          if (x is Map) x
      ]
    : const [];

String _texto(Object? v) => v is String ? v.trim() : '';

/// Entradas com `id` e `nome`; as outras são ignoradas.
List<ItemCatalogo> _itens(Object? bruto) => [
      for (final i in _mapas(bruto))
        if (_texto(i['id']).isNotEmpty && _texto(i['nome']).isNotEmpty)
          ItemCatalogo(
            id: _texto(i['id']),
            nome: _texto(i['nome']),
            exigeRegistro: i['exige_registro'] == true,
          ),
    ];

/// Corpo de `GET /v1/catalogo`. Formato desconhecido vira lista vazia.
List<GrupoCatalogo> lerCatalogo(Object? json) {
  if (json is! Map) return const [];
  final grupos = [
    for (final g in _mapas(json['categorias']))
      if (_texto(g['id']).isNotEmpty && _texto(g['nome']).isNotEmpty)
        GrupoCatalogo(
          id: _texto(g['id']),
          nome: _texto(g['nome']),
          slug: _texto(g['slug']),
          ordem: g['ordem'] is num ? (g['ordem'] as num).toInt() : 0,
          servicos: [
            for (final s in _mapas(g['servicos']))
              if (_texto(s['id']).isNotEmpty && _texto(s['nome']).isNotEmpty)
                ServicoCatalogo(
                  id: _texto(s['id']),
                  nome: _texto(s['nome']),
                  slug: _texto(s['slug']),
                  remoto: s['remoto'] == true,
                  presencial: s['presencial'] != false,
                  itens: _itens(s['itens']),
                  exigeRegistro: s['exige_registro'] == true,
                ),
          ],
        ),
  ].where((g) => g.servicos.isNotEmpty).toList()
    ..sort((a, b) => a.ordem.compareTo(b.ordem));
  return grupos;
}

/// `GET /v1/catalogo`. Sem a rota (servidor antigo) ou com falha, devolve vazio: as telas
/// seguem com a lista simples de sempre.
Future<List<GrupoCatalogo>> buscarCatalogo(ClienteApi api) async {
  try {
    return lerCatalogo(await api.get('/v1/catalogo'));
  } on ErroTrato {
    return const [];
  }
}

/// `grupo_ids` do perfil do profissional. Ausente = vazio.
Set<String> lerGrupoIds(Map<String, dynamic> perfil) {
  final bruto = perfil['grupo_ids'];
  return bruto is List ? {for (final id in bruto) '$id'} : const {};
}

/// O que mostrar como "categorias" do profissional: o nome da categoria quando ele a marcou
/// (`grupo_ids`) ou atende todos os serviços dela; o resto continua pelo nome do serviço.
List<String> categoriasDoProfissional(
  List<GrupoCatalogo> grupos,
  Iterable<String> servicoIds,
  Map<String, String> nomesDosServicos, {
  Set<String> grupoIds = const {},
}) {
  final restantes = {...servicoIds};
  final nomes = <String>{};
  for (final g in grupos) {
    if (grupoIds.contains(g.id) || g.servicos.every((s) => restantes.contains(s.id))) {
      nomes.add(g.nome);
      restantes.removeAll([for (final s in g.servicos) s.id]);
    }
  }
  for (final id in restantes) {
    if (nomesDosServicos[id] case final nome?) nomes.add(nome);
  }
  return nomes.toList();
}

/// Marca `exige_registro` do pedido (o servidor decide). Ausente = sem aviso.
bool lerExigeRegistro(Map<String, dynamic> pedido) =>
    pedido['exige_registro'] == true;

/// Nomes das subcategorias no detalhe do pedido (`itens: [{id, nome}]`). Pedido antigo = vazio.
List<String> lerItensDoPedido(Map<String, dynamic> pedido) =>
    [for (final i in _itens(pedido['itens'])) i.nome];
