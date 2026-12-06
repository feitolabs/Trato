import 'package:shared_preferences/shared_preferences.dart';

/// Lembra, só neste aparelho, que a conta ficou no modo profissional. Guarda o id do usuário
/// (outra conta não herda). Falha ao ler ou gravar nunca derruba o app.
abstract final class ModoSalvo {
  static const _chave = 'modo_profissional_de';
  static String? _usuario;

  static bool profissionalDe(String? usuarioId) =>
      usuarioId != null && usuarioId == _usuario;

  /// Chamado na partida, antes da primeira tela.
  static Future<void> carregar() async {
    try {
      _usuario = (await SharedPreferences.getInstance()).getString(_chave);
    } on Object {
      _usuario = null;
    }
  }

  /// [usuarioId] nulo = modo cliente.
  static Future<void> gravar(String? usuarioId) async {
    _usuario = usuarioId;
    try {
      final p = await SharedPreferences.getInstance();
      usuarioId == null
          ? await p.remove(_chave)
          : await p.setString(_chave, usuarioId);
    } on Object {
      // Fica só na memória.
    }
  }
}
