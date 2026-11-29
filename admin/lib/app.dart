import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';

import 'dados/api_admin.dart';
import 'nucleo/escopo.dart';
import 'nucleo/recuperacao_senha.dart';
import 'telas/nova_senha_tela.dart';
import 'telas/login_tela.dart';
import 'telas/shell.dart';
import 'tema/tema.dart';

class PainelApp extends StatefulWidget {
  const PainelApp({super.key, required this.api, this.ambienteTeste = false, this.linkRecuperacao});

  /// Link de redefinição de senha com que o painel foi aberto (já lido da URL; o token fica só em memória).
  final LinkRecuperacao? linkRecuperacao;

  final ApiAdmin api;

  /// Mostra a faixa fixa que identifica o ambiente de teste (RNF-07).
  final bool ambienteTeste;

  @override
  State<PainelApp> createState() => _PainelAppState();
}

class _PainelAppState extends State<PainelApp> {
  final _sessao = Sessao();
  final _navegador = GlobalKey<NavigatorState>();
  final _avisos = GlobalKey<ScaffoldMessengerState>();
  bool _estavaLogado = false;
  late LinkRecuperacao? _link = widget.linkRecuperacao;
  String? _avisoLogin;

  @override
  void initState() {
    super.initState();
    _sessao.addListener(_aoMudarSessao);
    widget.api.aoPerderSessao = _aoRecusarOLogin;
  }

  @override
  void didUpdateWidget(covariant PainelApp antigo) {
    super.didUpdateWidget(antigo);
    if (identical(antigo.api, widget.api)) return;
    antigo.api.aoPerderSessao = null;
    widget.api.aoPerderSessao = _aoRecusarOLogin;
  }

  /// O servidor recusou o login (401): mesma queda do "Sair", com o motivo na tela de login.
  void _aoRecusarOLogin() {
    if (!mounted || !_sessao.logado) return;
    _avisoLogin = 'Sua sessão acabou. Entre de novo.';
    _sessao.saiu();
  }

  /// A sessão caiu (sair ou inatividade): trocar a tela inicial não basta. Páginas empilhadas (o
  /// detalhe no celular), modais, folhas, menus e avisos ficam por cima do login com dados.
  void _aoMudarSessao() {
    final caiu = _estavaLogado && !_sessao.logado;
    _estavaLogado = _sessao.logado;
    if (_sessao.logado) _avisoLogin = null; // o aviso do login anterior não volta depois
    if (!caiu) return;
    _navegador.currentState?.popUntil((rota) => rota.isFirst);
    _avisos.currentState
      ?..clearSnackBars()
      ..removeCurrentSnackBar();
  }

  @override
  void dispose() {
    widget.api.aoPerderSessao = null;
    _sessao.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return EscopoAdmin(
      api: widget.api,
      sessao: _sessao,
      child: MaterialApp(
        navigatorKey: _navegador,
        scaffoldMessengerKey: _avisos,
        title: 'Trato — Painel',
        debugShowCheckedModeBanner: false,
        theme: TemaTrato.claro,
        locale: const Locale('pt', 'BR'),
        supportedLocales: const [Locale('pt', 'BR')],
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        builder: (context, child) => EscalaFonteLimitada(child: child!),
        home: ListenableBuilder(
          listenable: _sessao,
          builder: (context, _) {
            final link = _link;
            if (link != null) {
              return NovaSenhaTela(
                link: link,
                aoConcluir: ({required bool definida}) => setState(() {
                  _link = null;
                  _avisoLogin = definida ? 'Senha definida. Entre com a nova senha.' : null;
                }),
              );
            }
            return _sessao.logado
                ? ShellPainel(ambienteTeste: widget.ambienteTeste)
                : LoginTela(aviso: _avisoLogin);
          },
        ),
      ),
    );
  }
}
