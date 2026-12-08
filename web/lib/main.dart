import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart' as sb;

import 'auth/sessao_auth.dart';
import 'dados/catalogo.dart';
import 'dados/cliente_api.dart';
import 'dados/config_web.dart';
import 'dados/erros.dart';
import 'dados/orcamentos.dart';
import 'dados/pedidos.dart';
import 'dados/perfil.dart';
import 'dados/perfil_publico.dart';
import 'dados/sessao.dart';
import 'telas/auth/tela_login.dart';
import 'telas/casca_cliente.dart';
import 'telas/casca_profissional.dart';
import 'telas/publico/perfil_publico_web_tela.dart';
import 'telas/tela_sem_configuracao.dart';
import 'tema/tema.dart';

/// Extrai `<profissional_id>` de uma rota pública `/p/<profissional_id>`.
/// Retorna `null` para qualquer outra rota ou quando o identificador está vazio.
String? extrairProfissionalIdPublico(String? caminho) {
  if (caminho == null || caminho.isEmpty) return null;
  final uri = Uri.tryParse(caminho);
  if (uri == null) return null;
  final segmentos = uri.pathSegments.where((s) => s.isNotEmpty).toList();
  if (segmentos.length != 2 || segmentos[0] != 'p') return null;
  final id = segmentos[1].trim();
  return id.isEmpty ? null : id;
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final config = ConfigWeb.doAmbiente();
  final problemas = config.problemas;
  if (problemas.isNotEmpty) {
    // Sem configuração válida o site não tenta falar com ninguém: mostra o que falta.
    debugPrint('Trato web sem configuração: ${problemas.join('; ')}');
    runApp(TelaSemConfiguracao(problemas: problemas));
    return;
  }
  await sb.Supabase.initialize(url: config.urlSupabase, publishableKey: config.chaveAnon);
  runApp(TratoWebApp(config: config));
}

/// App web do Trato: login real (Supabase, mesma conta do app) e dados reais do backend
/// (endereços em [ConfigWeb]). Nada de dados mockados nem regra de dinheiro aqui.
class TratoWebApp extends StatefulWidget {
  const TratoWebApp({
    super.key,
    required this.config,
    this.rotaInicial,
    this.repositorioPerfilPublico,
  });

  final ConfigWeb config;

  /// Usado em testes para simular a URL inicial (ex.: `/p/prof-123`).
  /// Quando omitido, usa `Uri.base.path`.
  final String? rotaInicial;

  /// Permite injetar o repositório público em testes sem tocar na rede.
  final RepositorioPerfilPublico? repositorioPerfilPublico;

  @override
  State<TratoWebApp> createState() => _TratoWebAppState();
}

class _TratoWebAppState extends State<TratoWebApp> {
  final _sessao = SessaoTrato();
  late final _auth = ServicoAuthWeb(_sessao);
  late final _api = ClienteApi(urlBase: widget.config.urlApi, sessao: _sessao);
  late final _repoPerfil = RepositorioPerfil(_api);
  late final _repoPedidos = RepositorioPedidos(_api);
  late final _repoCatalogo = RepositorioCatalogo(_api);
  late final _repoOrcamentos = RepositorioOrcamentos(_api);
  late final _repoPerfilPublico =
      widget.repositorioPerfilPublico ?? RepositorioPerfilPublico(urlBase: widget.config.urlApi);
  late final _donoRepoPublico = widget.repositorioPerfilPublico == null;

  @override
  void dispose() {
    if (_donoRepoPublico) _repoPerfilPublico.fechar();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final caminhoBase = widget.rotaInicial ?? Uri.base.path;
    final rotaInicialEfetiva =
        extrairProfissionalIdPublico(caminhoBase) != null ? caminhoBase : '/';

    return MaterialApp(
      title: 'Trato',
      debugShowCheckedModeBanner: false,
      theme: TemaTrato.claro,
      initialRoute: rotaInicialEfetiva,
      onGenerateRoute: (settings) {
        final profissionalId = extrairProfissionalIdPublico(settings.name);
        if (profissionalId != null) {
          return MaterialPageRoute<void>(
            settings: settings,
            builder: (routeContext) => PerfilPublicoWebTela(
              profissionalId: profissionalId,
              repositorio: _repoPerfilPublico,
              aoSolicitarOrcamento: () => Navigator.of(routeContext).pushReplacementNamed('/'),
            ),
          );
        }
        return MaterialPageRoute<void>(
          settings: settings,
          builder: (_) => _PortaDeEntrada(
            auth: _auth,
            repoPerfil: _repoPerfil,
            repoPedidos: _repoPedidos,
            repoCatalogo: _repoCatalogo,
            repoOrcamentos: _repoOrcamentos,
          ),
        );
      },
    );
  }
}

class _PortaDeEntrada extends StatefulWidget {
  const _PortaDeEntrada({
    required this.auth,
    required this.repoPerfil,
    required this.repoPedidos,
    required this.repoCatalogo,
    required this.repoOrcamentos,
  });

  final ServicoAuthWeb auth;
  final RepositorioPerfil repoPerfil;
  final RepositorioPedidos repoPedidos;
  final RepositorioCatalogo repoCatalogo;
  final RepositorioOrcamentos repoOrcamentos;

  @override
  State<_PortaDeEntrada> createState() => _PortaDeEntradaState();
}

class _PortaDeEntradaState extends State<_PortaDeEntrada> {
  Future<PerfilTrato>? _futuroPerfil;

  @override
  void initState() {
    super.initState();
    widget.auth.logado.addListener(_aoMudarLogado);
    if (widget.auth.logado.value) _futuroPerfil = widget.repoPerfil.carregar();
  }

  @override
  void dispose() {
    widget.auth.logado.removeListener(_aoMudarLogado);
    super.dispose();
  }

  void _aoMudarLogado() {
    setState(() {
      _futuroPerfil = widget.auth.logado.value ? widget.repoPerfil.carregar() : null;
    });
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.auth.logado.value || _futuroPerfil == null) {
      return TelaLogin(servico: widget.auth);
    }
    return FutureBuilder<PerfilTrato>(
      future: _futuroPerfil,
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting) {
          return const Scaffold(body: Center(child: CircularProgressIndicator()));
        }
        if (snapshot.hasError) {
          return _TelaErroPerfil(
            erro: snapshot.error!,
            aoTentarDeNovo: () => setState(() => _futuroPerfil = widget.repoPerfil.carregar()),
            aoSair: widget.auth.sair,
          );
        }
        final perfil = snapshot.data!;
        return perfil.ehProfissional
            ? CascaProfissional(
                perfil: perfil,
                repositorioPedidos: widget.repoPedidos,
                repositorioOrcamentos: widget.repoOrcamentos,
                repositorioCatalogo: widget.repoCatalogo,
                servicoAuth: widget.auth,
              )
            : CascaCliente(
                perfil: perfil,
                repositorioCatalogo: widget.repoCatalogo,
                repositorioPedidos: widget.repoPedidos,
                servicoAuth: widget.auth,
              );
      },
    );
  }
}

class _TelaErroPerfil extends StatelessWidget {
  const _TelaErroPerfil({required this.erro, required this.aoTentarDeNovo, required this.aoSair});

  final Object erro;
  final VoidCallback aoTentarDeNovo;
  final VoidCallback aoSair;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: ConteudoResponsivo(
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.error_outline_rounded, size: 48, color: CoresTrato.vermelhoTexto),
              const SizedBox(height: EspacosTrato.x4),
              Text(mensagemErroTrato(erro), style: TipografiaTrato.corpo, textAlign: TextAlign.center),
              const SizedBox(height: EspacosTrato.x6),
              FilledButton(onPressed: aoTentarDeNovo, child: const Text('Tentar novamente')),
              const SizedBox(height: EspacosTrato.x3),
              TextButton(onPressed: aoSair, child: const Text('Sair')),
            ],
          ),
        ),
      ),
    );
  }
}
