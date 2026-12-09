import 'dart:async';
import 'dart:convert';
import 'dart:io' show SocketException;
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:google_sign_in/google_sign_in.dart';
import 'package:sign_in_with_apple/sign_in_with_apple.dart';
import 'package:supabase_flutter/supabase_flutter.dart' as sb;

import '../telas/comuns/textos_dos_termos.dart';
import '../dados/cliente_api.dart';
import '../dados/erros.dart';
import 'armazenamento_sessao.dart';
import 'config_auth.dart';
import 'controle_codigo_celular.dart';
import 'servico_auth.dart';

/// Link de retorno do e-mail de confirmação (deep link do app). Precisa estar na lista de URLs
/// de redirecionamento do painel do Supabase (docs/login-configuracao.md).
const kUrlRetornoEmail = 'br.com.feitolabs.trato://login-callback';

/// Login de verdade, pelo Supabase Auth. Precisa de [ConfigAuth] preenchida e dos
/// provedores ligados no painel (docs/login-configuracao.md).
/// Testado com cliente simulado (`test/servico_auth_supabase_test.dart`).
class ServicoAuthSupabase implements ServicoAuth {
  ServicoAuthSupabase(
    this._config, {
    sb.SupabaseClient? cliente,
    ControleCodigoCelular? codigo,
    ClienteApi? api,
    Set<ProvedorAuth>? provedoresAtivos,
  })  : _cliente = cliente ?? sb.Supabase.instance.client,
        _provedoresAtivos = provedoresAtivos,
        _codigo = codigo ?? ControleCodigoCelular(),
        _api = api {
    _vigiarRecuperacao();
  }

  /// Inicializa o Supabase. Chame no `main` antes de `runApp`, só se
  /// `config.supabaseConfigurado`. [api] é a API do Trato, que guarda o CPF (fora do login).
  static Future<ServicoAuthSupabase> inicializar(ConfigAuth config, {ClienteApi? api}) async {
    // Sessão no Keychain/Keystore, nunca em SharedPreferences (revisão M13).
    await sb.Supabase.initialize(
      url: config.supabaseUrl,
      publishableKey: config.supabaseAnonKey,
      authOptions: sb.FlutterAuthClientOptions(
        localStorage: LocalStorageSeguro(chave: LocalStorageSeguro.chaveDaUrl(config.supabaseUrl)),
      ),
    );
    return ServicoAuthSupabase(
      config,
      api: api,
      provedoresAtivos: await provedoresLigadosNoServidor(config),
    );
  }

  /// Quais entradas (Google, Apple) o Supabase deste projeto aceita (`/auth/v1/settings`).
  /// Sem resposta, nulo: vale só a configuração do app. Evita mostrar um botão que o servidor
  /// vai recusar.
  static Future<Set<ProvedorAuth>?> provedoresLigadosNoServidor(
    ConfigAuth config, {
    http.Client? cliente,
  }) async {
    final c = cliente ?? http.Client();
    try {
      final r = await c.get(
        Uri.parse('${config.supabaseUrl}/auth/v1/settings'),
        headers: {'apikey': config.supabaseAnonKey},
      ).timeout(const Duration(seconds: 4));
      if (r.statusCode != 200) return null;
      final externos = (jsonDecode(r.body) as Map)['external'];
      if (externos is! Map) return null;
      return {
        if (externos['google'] == true) ProvedorAuth.google,
        if (externos['apple'] == true) ProvedorAuth.apple,
      };
    } on Object {
      return null;
    } finally {
      if (cliente == null) c.close();
    }
  }

  final ConfigAuth _config;
  final sb.SupabaseClient _cliente;
  final ControleCodigoCelular _codigo;
  final ClienteApi? _api;
  final Set<ProvedorAuth>? _provedoresAtivos;
  /// CPF e nascimento do cadastro que aguarda o e-mail, e de qual conta são. Só na memória.
  String? _cpfPendente;
  String? _nascimentoPendente;
  String? _cpfPendenteDe;

  void _esquecerCpfPendente() {
    _cpfPendente = null;
    _nascimentoPendente = null;
    _cpfPendenteDe = null;
  }

  /// Conta criada cujo `/v1/cadastro/vincular` falhou: tentar de novo não cria outra conta, e o
  /// próximo login reenvia [corpo]. Tem CPF e celular: fica só na memória (fechou o app, perde).
  ({String email, sb.User usuario, sb.Session? sessao, Map<String, Object> corpo})?
      _vinculoPendente;

  /// Depois de um login: reenvia o vínculo que falhou no cadastro, com o token da própria conta.
  /// Falha aqui não impede o login; o pendente continua para a próxima tentativa.
  Future<void> _reenviarVinculo(sb.AuthResponse r) async {
    final pendente = _vinculoPendente;
    final token = r.session?.accessToken;
    final api = _api;
    if (pendente == null || api == null || token == null || r.user?.id != pendente.usuario.id) {
      return;
    }
    try {
      await api.post('/v1/cadastro/vincular', corpo: pendente.corpo, token: token);
      _vinculoPendente = null;
    } on Object {
      // Sem registro em log: o corpo tem CPF e celular.
    }
  }

  // Link de recuperação: o evento pode chegar antes de a tela escutar (app fechado, aberto pelo
  // e-mail). Guardamos o aviso até o primeiro ouvinte.
  final _recuperacao = StreamController<void>.broadcast();
  var _recuperacaoPendente = false;
  StreamSubscription<sb.AuthState>? _escutaRecuperacao;

  sb.GoTrueClient get _auth => _cliente.auth;

  void _vigiarRecuperacao() {
    _escutaRecuperacao ??= _auth.onAuthStateChange.listen((e) {
      if (e.event != sb.AuthChangeEvent.passwordRecovery) return;
      if (_recuperacao.hasListener) {
        _recuperacao.add(null);
      } else {
        _recuperacaoPendente = true;
      }
    });
  }

  @override
  Stream<void> get recuperacaoDeSenha async* {
    if (_recuperacaoPendente) {
      _recuperacaoPendente = false;
      yield null;
    }
    yield* _recuperacao.stream;
  }

  @override
  Future<void> definirNovaSenha(String senha) =>
      _proteger(() => _auth.updateUser(sb.UserAttributes(password: senha)));

  @override
  Future<void> alterarEmail(String novoEmail) => _proteger(() async {
        final limpo = novoEmail.trim().toLowerCase();
        if (!limpo.contains('@') || !limpo.contains('.')) {
          throw const ErroAuth(TipoErroAuth.dadosInvalidos, 'Informe um e-mail válido.');
        }
        await _auth.updateUser(
          sb.UserAttributes(email: limpo),
          emailRedirectTo: kUrlRetornoEmail,
        );
      });

  @override
  bool provedorHabilitado(ProvedorAuth provedor) {
    final ativos = _provedoresAtivos;
    if (ativos != null && !ativos.contains(provedor)) return false;
    return switch (provedor) {
      ProvedorAuth.google =>
        _config.googleWebClientId.isNotEmpty || _config.googleIosClientId.isNotEmpty,
      ProvedorAuth.apple => defaultTargetPlatform == TargetPlatform.iOS,
    };
  }

  static SessaoAuth? _paraSessao(sb.User? u) => u == null
      ? null
      : SessaoAuth(
          id: u.id,
          email: u.email ?? '',
          nome: u.userMetadata?['nome'] as String?,
          celularConfirmado: u.phoneConfirmedAt != null,
          perfil: u.userMetadata?['perfil'] as String?,
        );

  @override
  SessaoAuth? get sessaoAtual => _paraSessao(_auth.currentUser);

  @override
  Stream<SessaoAuth?> get sessaoMudou =>
      _auth.onAuthStateChange.map((e) => _paraSessao(e.session?.user));

  @override
  String? get tokenAtual => _auth.currentSession?.accessToken;

  @override
  Future<String?> renovarToken() async {
    try {
      final r = await _auth.refreshSession();
      return r.session?.accessToken;
    } catch (_) {
      return null;
    }
  }

  /// "(31) 98765-4417" vira "+5531987654417".
  static String celularE164(String celular) => '+55${celular.replaceAll(RegExp(r'\D'), '')}';

  static String _digitos(String valor) => valor.replaceAll(RegExp(r'\D'), '');

  /// "15/03/1992" vira "1992-03-15" (formato ISO esperado pelo backend).
  static String? isoDataNascimento(String? valor) {
    if (valor == null) return null;
    final m = RegExp(r'^(\d{2})/(\d{2})/(\d{4})$').firstMatch(valor.trim());
    if (m == null) return null;
    final d = int.tryParse(m.group(1)!);
    final mes = int.tryParse(m.group(2)!);
    final ano = int.tryParse(m.group(3)!);
    if (d == null || mes == null || ano == null) return null;
    if (mes < 1 || mes > 12 || d < 1 || d > 31) return null;
    final parsed = DateTime.tryParse('$ano-${m.group(2)}-${m.group(1)}');
    if (parsed == null || parsed.year != ano || parsed.month != mes || parsed.day != d) {
      return null;
    }
    return '${m.group(3)}-${m.group(2)}-${m.group(1)}';
  }

  ErroAuth _deApi(ErroTrato erro) => erro.tipo == TipoErro.semInternet
      ? const ErroAuth(TipoErroAuth.semInternet)
      : ErroAuth(TipoErroAuth.dadosInvalidos, erro.mensagem);

  /// Antes de criar a conta: o backend diz se o CPF já pertence a outra conta.
  /// Sem API (modo demo), não há onde conferir nem gravar: o cadastro segue como antes.
  Future<void> _exigirCpfLivre(String cpf) async {
    final api = _api;
    if (api == null) return;
    try {
      final resposta = await api.post('/v1/cadastro/cpf', corpo: {'cpf': cpf});
      if (!(resposta is Map && resposta['disponivel'] == true)) {
        throw const ErroAuth(TipoErroAuth.cpfJaUsado);
      }
    } on ErroTrato catch (e) {
      throw _deApi(e);
    }
  }

  /// Depois do primeiro login: grava o CPF uma única vez. Se já for de outra conta, desloga.
  /// Sem API (modo demo), não grava: o CPF fica só na tela.
  Future<void> _gravarCpf(String cpf, {String? token, String? nascimentoIso}) async {
    final api = _api;
    if (api == null) return;
    final acesso = token ?? _auth.currentSession?.accessToken;
    if (acesso == null || acesso.isEmpty) {
      throw const ErroAuth(TipoErroAuth.cpfNaoVerificado);
    }
    try {
      await api.post(
        '/v1/me/dados-pessoais',
        corpo: {
          'cpf': cpf,
          if (nascimentoIso != null) 'data_nascimento': nascimentoIso,
        },
        token: acesso,
      );
    } on ErroTrato catch (e) {
      // Conta bloqueada ou inativa continua logada: a tela correspondente assume (sem logout).
      if (e.codigo == 'conta_bloqueada' || e.codigo == 'conta_inativa') return;
      try {
        await _auth.signOut();
      } catch (_) {
        // Sem sessão para encerrar: o erro abaixo já impede de prosseguir.
      }
      if (e.codigoHttp == 409) throw const ErroAuth(TipoErroAuth.cpfJaUsado);
      throw _deApi(e);
    }
  }

  Future<T> _proteger<T>(Future<T> Function() acao) async {
    try {
      return await acao();
    } on ErroAuth {
      rethrow;
    } catch (e) {
      throw traduzirErro(e);
    }
  }

  /// Converte qualquer erro do Supabase ou da rede em [ErroAuth] com texto em português.
  @visibleForTesting
  static ErroAuth traduzirErro(Object e) {
    if (e is ErroAuth) return e;
    if (e is ErroTrato) {
      return e.tipo == TipoErro.semInternet
          ? const ErroAuth(TipoErroAuth.semInternet)
          : ErroAuth(TipoErroAuth.dadosInvalidos, e.mensagem);
    }
    // A biblioteca usa a mesma exceção para erro 5xx (tem status) e falha de conexão (não tem).
    if (e is sb.AuthRetryableFetchException && e.statusCode != null) {
      return const ErroAuth(TipoErroAuth.falhaNoServidor);
    }
    if (e is SocketException || e is sb.AuthRetryableFetchException) {
      return const ErroAuth(TipoErroAuth.semInternet);
    }
    if (e is sb.AuthException) {
      final codigo = e.code ?? '';
      final msg = e.message.toLowerCase();
      if (codigo == 'invalid_credentials' || msg.contains('invalid login credentials')) {
        return const ErroAuth(TipoErroAuth.credenciaisInvalidas);
      }
      if (codigo == 'email_not_confirmed' || msg.contains('email not confirmed')) {
        return const ErroAuth(TipoErroAuth.emailNaoConfirmado);
      }
      if (codigo == 'user_already_exists' ||
          codigo == 'email_exists' ||
          codigo == 'phone_exists' ||
          msg.contains('already registered')) {
        return const ErroAuth(TipoErroAuth.emailJaUsado);
      }
      if (codigo == 'weak_password') return const ErroAuth(TipoErroAuth.senhaFraca);
      if (codigo == 'otp_expired' || msg.contains('invalid') && msg.contains('token')) {
        return const ErroAuth(TipoErroAuth.codigoInvalido);
      }
      if (codigo == 'over_email_send_rate_limit') {
        return const ErroAuth(TipoErroAuth.limiteEmail);
      }
      if (codigo == 'over_sms_send_rate_limit' || codigo == 'over_request_rate_limit') {
        return const ErroAuth(TipoErroAuth.reenviosEsgotados);
      }
      if (codigo == 'validation_failed') return const ErroAuth(TipoErroAuth.dadosInvalidos);
      if (codigo == 'signup_disabled') return const ErroAuth(TipoErroAuth.cadastroDesativado);
      if (codigo == 'provider_disabled' || codigo == 'sms_send_failed') {
        return const ErroAuth(TipoErroAuth.provedorIndisponivel);
      }
    }
    final texto = e.toString();
    if (texto.contains('SocketException') || texto.contains('ClientException')) {
      return const ErroAuth(TipoErroAuth.semInternet);
    }
    // Só tipo e código, nunca a mensagem (pode ter e-mail ou telefone).
    debugPrint(
        'Auth: erro não mapeado (${e.runtimeType}, código ${e is sb.AuthException ? e.code : '-'})');
    return const ErroAuth(TipoErroAuth.desconhecido);
  }

  Future<String> _resolverIdentificador(String identificador) async {
    final api = _api;
    if (api == null) throw const ErroAuth(TipoErroAuth.credenciaisInvalidas);
    try {
      final resposta = await api.post(
        '/v1/cadastro/identificador',
        corpo: {'identificador': _digitos(identificador)},
      );
      final email = resposta is Map ? resposta['email'] as String? : null;
      if (email == null || email.isEmpty) {
        throw const ErroAuth(TipoErroAuth.credenciaisInvalidas);
      }
      return email;
    } on ErroTrato catch (e) {
      if (e.tipo == TipoErro.semInternet) {
        throw const ErroAuth(TipoErroAuth.semInternet);
      }
      throw const ErroAuth(TipoErroAuth.credenciaisInvalidas);
    }
  }

  @override
  Future<SessaoAuth> entrarComEmail({required String email, required String senha}) =>
      _proteger(() async {
        final limpo = email.trim();
        final emailLogin = limpo.contains('@') ? limpo : await _resolverIdentificador(limpo);
        final r = await _auth.signInWithPassword(email: emailLogin, password: senha);
        await _reenviarVinculo(r);
        // Só para a conta que digitou o CPF; o login de outra pessoa não o recebe nem o apaga.
        final minha = _cpfPendenteDe != null && r.user?.id == _cpfPendenteDe;
        final pendente = minha ? _cpfPendente : null;
        final nascPendente = minha ? _nascimentoPendente : null;
        if (minha) _esquecerCpfPendente();
        if (pendente != null && pendente.isNotEmpty && r.session != null) {
          try {
            await _gravarCpf(pendente, token: r.session!.accessToken, nascimentoIso: nascPendente);
          } on Object {
            // Se falhar, não impede o login.
          }
        }
        return _paraSessao(r.user) ?? (throw const ErroAuth(TipoErroAuth.desconhecido));
      });

  @override
  Future<ResultadoCadastro> criarConta(DadosCadastro dados) => _proteger(() async {
        final cpf = _digitos(dados.cpf);
        final nascIso = isoDataNascimento(dados.nascimento);
        // Cadastro leve: só confere CPF antes quando informado.
        if (cpf.isNotEmpty) await _exigirCpfLivre(cpf);
        final email = dados.email.trim();
        var pendente = _vinculoPendente;
        if (pendente?.email != email.toLowerCase()) pendente = null;
        sb.User? usuario = pendente?.usuario;
        sb.Session? sessaoNova = pendente?.sessao;
        if (pendente == null) {
          final r = await _auth.signUp(
            email: email,
            password: dados.senha,
            emailRedirectTo: kUrlRetornoEmail,
            // Metadados do usuário: não exigem sessão (nada de updateUser/SMS, D16).
            // O CPF NÃO vai aqui: iria no token. O backend grava depois do login.
            data: {
              'nome': dados.nome,
              'celular': celularE164(dados.celular),
              if (dados.perfil != null) 'perfil': dados.perfil,
              'termos_aceitos': dados.termosAceitos,
              'termos_aceitos_em': DateTime.now().toUtc().toIso8601String(),
              'termos_versao': versaoDosTermos,
            },
          );
          // Com confirmação de e-mail ligada, e-mail repetido volta sem erro e sem identidades.
          if (r.user?.identities?.isEmpty ?? false) {
            throw const ErroAuth(TipoErroAuth.emailJaUsado);
          }
          usuario = r.user;
          sessaoNova = r.session;
        }
        if (usuario != null && _api != null) {
          final corpo = <String, Object>{
            'usuario_id': usuario.id,
            'email': email,
            'nome': dados.nome,
            if (cpf.isNotEmpty) 'cpf': cpf,
            'telefone': celularE164(dados.celular),
            if (nascIso != null) 'data_nascimento': nascIso,
          };
          try {
            await _api.post('/v1/cadastro/vincular', corpo: corpo);
          } on Object catch (e) {
            _vinculoPendente = (
              email: email.toLowerCase(),
              usuario: usuario,
              sessao: sessaoNova,
              corpo: corpo,
            );
            throw ErroAuth(
              TipoErroAuth.cadastroNaoVinculado,
              e is ErroTrato
                  ? 'Sua conta foi criada, mas não salvamos seus dados. ${e.mensagem} '
                      'Toque em "Tentar de novo".'
                  : null,
            );
          }
        }
        _vinculoPendente = null;
        final sessao = sessaoNova == null ? null : _paraSessao(usuario);
        if (sessao != null) {
          if (cpf.isNotEmpty) {
            await _gravarCpf(cpf, token: sessaoNova!.accessToken, nascimentoIso: nascIso);
          }
          return CadastroComSessao(sessao);
        }
        _cpfPendente = cpf.isEmpty ? null : cpf;
        _nascimentoPendente = nascIso;
        _cpfPendenteDe = usuario?.id;
        return CadastroAguardandoEmail(dados.email.trim());
      });

  @override
  Future<bool> cpfDisponivel(String cpf) => _proteger(() async {
        final api = _api;
        if (api == null) return true; // modo demo: sem backend, não há o que conferir
        try {
          final resposta = await api.post(
            '/v1/cadastro/cpf',
            corpo: {'cpf': _digitos(cpf)},
          );
          return resposta is Map && resposta['disponivel'] == true;
        } on ErroTrato catch (e) {
          throw _deApi(e);
        }
      });

  @override
  Future<void> registrarCpf(String cpf) => _proteger(() {
        _esquecerCpfPendente();
        return _gravarCpf(_digitos(cpf));
      });

  @override
  Future<void> reenviarEmailConfirmacao(String email) => _proteger(() => _auth.resend(
        type: sb.OtpType.signup,
        email: email.trim(),
        emailRedirectTo: kUrlRetornoEmail,
      ));

  @override
  Future<SessaoAuth> entrarComProvedor(ProvedorAuth provedor) => _proteger(() async {
        if (!provedorHabilitado(provedor)) {
          throw const ErroAuth(TipoErroAuth.provedorIndisponivel);
        }
        final r = switch (provedor) {
          ProvedorAuth.google => await _entrarGoogle(),
          ProvedorAuth.apple => await _entrarApple(),
        };
        await _reenviarVinculo(r);
        return _paraSessao(r.user) ?? (throw const ErroAuth(TipoErroAuth.desconhecido));
      });

  Future<sb.AuthResponse> _entrarGoogle() async {
    final google = GoogleSignIn(
      clientId: _config.googleIosClientId.isEmpty ? null : _config.googleIosClientId,
      serverClientId: _config.googleWebClientId.isEmpty ? null : _config.googleWebClientId,
    );
    final GoogleSignInAccount? conta;
    try {
      conta = await google.signIn();
    } on Object catch (e) {
      final msg = e.toString().toLowerCase();
      if (msg.contains('canceled') ||
          msg.contains('cancelled') ||
          msg.contains('sign_in_canceled')) {
        throw const ErroAuth(TipoErroAuth.cancelado);
      }
      throw const ErroAuth(TipoErroAuth.provedorIndisponivel);
    }
    if (conta == null) throw const ErroAuth(TipoErroAuth.cancelado);
    final aut = await conta.authentication;
    final idToken = aut.idToken;
    if (idToken == null) throw const ErroAuth(TipoErroAuth.provedorIndisponivel);
    return _auth.signInWithIdToken(
      provider: sb.OAuthProvider.google,
      idToken: idToken,
      accessToken: aut.accessToken,
    );
  }

  Future<sb.AuthResponse> _entrarApple() async {
    final acaso = Random.secure();
    final bruto = base64UrlEncode(List<int>.generate(32, (_) => acaso.nextInt(256)));
    final hash = sha256.convert(utf8.encode(bruto)).toString();
    try {
      final c = await SignInWithApple.getAppleIDCredential(
        scopes: [AppleIDAuthorizationScopes.email, AppleIDAuthorizationScopes.fullName],
        nonce: hash,
      );
      final idToken = c.identityToken;
      if (idToken == null) throw const ErroAuth(TipoErroAuth.desconhecido);
      return await _auth.signInWithIdToken(
        provider: sb.OAuthProvider.apple,
        idToken: idToken,
        nonce: bruto,
      );
    } on SignInWithAppleAuthorizationException catch (e) {
      throw e.code == AuthorizationErrorCode.canceled
          ? const ErroAuth(TipoErroAuth.cancelado)
          : const ErroAuth(TipoErroAuth.desconhecido);
    }
  }

  @override
  Future<void> sair() => _proteger(() {
        _vinculoPendente = null;
        _esquecerCpfPendente();
        return _auth.signOut();
      });

  @override
  Future<void> recuperarSenha(String email) =>
      _proteger(() => _auth.resetPasswordForEmail(email.trim(), redirectTo: kUrlRetornoEmail));

  @override
  Future<void> reenviarCodigoCelular(String celular) => _proteger(() async {
        _codigo.registrarReenvio();
        await _auth.resend(type: sb.OtpType.phoneChange, phone: celularE164(celular));
      });

  @override
  Future<SessaoAuth> confirmarCelular({required String celular, required String codigo}) =>
      _proteger(() async {
        _codigo.checarTentativa();
        try {
          final r = await _auth.verifyOTP(
            type: sb.OtpType.phoneChange,
            phone: celularE164(celular),
            token: codigo,
          );
          return _paraSessao(r.user ?? _auth.currentUser) ??
              (throw const ErroAuth(TipoErroAuth.desconhecido));
        } on sb.AuthException catch (e) {
          final erro = traduzirErro(e);
          if (erro.tipo == TipoErroAuth.codigoInvalido) throw _codigo.registrarErro();
          throw erro;
        }
      });
}
