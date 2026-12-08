import '../telas/lgpd/bloqueios.dart';
import 'cliente_api.dart';

/// Implementação real de `/v1/bloqueios*` (contrato-bloqueio.md).
class ServicoBloqueioApi implements ServicoBloqueio {
  ServicoBloqueioApi(this._api);

  final ClienteApi _api;

  static PessoaBloqueada _deJson(Map<String, dynamic> j) => PessoaBloqueada(
        usuarioId: (j['usuario_id'] as String?) ?? '',
        nome: (j['nome'] as String?) ?? 'Usuário',
        criadoEm: DateTime.tryParse('${j['criado_em'] ?? ''}')?.toLocal() ?? DateTime.now(),
      );

  @override
  Future<List<PessoaBloqueada>> listar() async {
    final bruto = await _api.get('/v1/bloqueios');
    if (bruto is! List) return const [];
    return [
      for (final item in bruto)
        if (item is Map<String, dynamic>) _deJson(item),
    ];
  }

  @override
  Future<PessoaBloqueada> bloquear(String usuarioId, {String? motivo}) async {
    final limpo = motivo?.trim() ?? '';
    final bruto = await _api.post(
      '/v1/bloqueios',
      corpo: {
        'usuario_id': usuarioId,
        if (limpo.isNotEmpty) 'motivo': limpo,
      },
    );
    if (bruto is Map<String, dynamic>) return _deJson(bruto);
    return PessoaBloqueada(usuarioId: usuarioId, nome: 'Usuário', criadoEm: DateTime.now());
  }

  @override
  Future<void> desbloquear(String usuarioId) async {
    await _api.delete('/v1/bloqueios/$usuarioId');
  }
}

/// Implementação em memória para o modo demonstração.
class ServicoBloqueioMemoria implements ServicoBloqueio {
  final Map<String, PessoaBloqueada> _itens = {};

  @override
  Future<List<PessoaBloqueada>> listar() async =>
      _itens.values.toList()..sort((a, b) => b.criadoEm.compareTo(a.criadoEm));

  @override
  Future<PessoaBloqueada> bloquear(String usuarioId, {String? motivo}) async {
    return _itens.putIfAbsent(
      usuarioId,
      () => PessoaBloqueada(usuarioId: usuarioId, nome: 'Usuário', criadoEm: DateTime.now()),
    );
  }

  @override
  Future<void> desbloquear(String usuarioId) async {
    _itens.remove(usuarioId);
  }
}
