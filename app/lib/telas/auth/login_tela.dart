import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../auth/servico_auth.dart';
import '../../componentes/componentes.dart';
import '../../dados/erros.dart';
import '../../tema/tema.dart';
import '../onboarding/escolha_perfil_tela.dart';
import '../comuns/foco_rolagem.dart';
import '../fluxo/rotas.dart';
import 'estrutura_auth.dart';
import 'recuperar_senha_tela.dart';
import 'validacao.dart';

/// Tela 4 do protótipo: "Entrar na sua conta".
/// Entrar com e-mail, Google e Apple usam o [ServicoAuth]; biometria fica fora do MVP.
/// Google e Apple só aparecem se o serviço diz que o provedor está habilitado (Apple só no iOS).
class LoginTela extends StatefulWidget {
  const LoginTela({super.key, this.servico, this.sessaoExpirada = false});

  /// Se nulo, usa [ServicoAuthPadrao.atual] (Supabase, ligado pelo main).
  final ServicoAuth? servico;

  /// Aberta por cima da tela em uso depois de um 401: avisa, e ao entrar só volta para a tela
  /// de baixo (o que a pessoa digitou lá continua no lugar).
  final bool sessaoExpirada;

  @override
  State<LoginTela> createState() => _LoginTelaState();
}

class _LoginTelaState extends State<LoginTela> {
  final _identificador = TextEditingController();
  final _senha = TextEditingController();
  final _scrollController = ScrollController();
  final _keyIdentificador = GlobalKey();
  final _keySenha = GlobalKey();
  final _focoIdentificador = FocusNode();
  final _focoSenha = FocusNode();
  var _mostrarSenha = false;
  var _tentou = false;
  var _carregando = false;
  var _precisaConfirmar = false;
  String? _aviso;
  late String? _erroServico = widget.sessaoExpirada ? ErroTrato.sessaoExpirada.mensagem : null;

  ServicoAuth get _servico => widget.servico ?? ServicoAuthPadrao.atual;

  bool _mostra(ProvedorAuth p) =>
      _servico.provedorHabilitado(p) &&
      (p != ProvedorAuth.apple || defaultTargetPlatform == TargetPlatform.iOS);

  @override
  void dispose() {
    _identificador.dispose();
    _senha.dispose();
    _focoIdentificador.dispose();
    _focoSenha.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  void _rolarParaInicio() {
    if (_scrollController.hasClients) {
      _scrollController.animateTo(
        0,
        duration: const Duration(milliseconds: 300),
        curve: Curves.easeOut,
      );
    }
  }

  void _abrir(Widget tela) =>
      Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => tela));

  String? get _erroIdentificador =>
      _tentou ? ValidacaoAuth.identificadorLogin(_identificador.text) : null;

  String? get _erroSenha =>
      _tentou ? ValidacaoAuth.obrigatorio(_senha.text, 'Informe sua senha.') : null;

  /// Roda [acao]; se der certo vai para o app, se não mostra o erro em português.
  Future<void> _tentar(Future<SessaoAuth> Function() acao) async {
    SessaoAuth sessao;
    setState(() {
      _carregando = true;
      _erroServico = null;
      _precisaConfirmar = false;
      _aviso = null;
    });
    try {
      sessao = await acao();
    } on ErroAuth catch (e) {
      if (!mounted) return;
      // Cancelar o Google/Apple não é erro.
      setState(() {
        _carregando = false;
        _erroServico = e.tipo == TipoErroAuth.cancelado ? null : e.mensagem;
        _precisaConfirmar = e.tipo == TipoErroAuth.emailNaoConfirmado;
      });
      _rolarParaInicio();
      return;
    }
    if (!mounted) return;
    setState(() => _carregando = false);
    if (widget.sessaoExpirada && Navigator.of(context).canPop()) {
      Navigator.of(context).pop();
      return;
    }
    RotasTrato.irParaInicio(context, sessao);
  }

  Future<void> _reenviarConfirmacao() async {
    if (_carregando) return;
    setState(() {
      _carregando = true;
      _erroServico = null;
      _aviso = null;
    });
    String? erro;
    try {
      await _servico.reenviarEmailConfirmacao(_identificador.text.trim());
    } on ErroAuth catch (e) {
      erro = e.mensagem;
    }
    if (!mounted) return;
    setState(() {
      _carregando = false;
      _erroServico = erro;
      _precisaConfirmar = erro != null;
      if (erro == null) _aviso = 'Enviamos um e-mail novo. Abra o link e entre. $textoOlheOSpam';
    });
  }

  void _entrar() {
    if (_carregando) return;
    setState(() => _tentou = true);
    if (_erroIdentificador != null || _erroSenha != null) {
      focarPrimeiroErro([
        EntradaCampoErro(
          key: _keyIdentificador,
          focusNode: _focoIdentificador,
          temErro: () => _erroIdentificador != null,
        ),
        EntradaCampoErro(
          key: _keySenha,
          focusNode: _focoSenha,
          temErro: () => _erroSenha != null,
        ),
      ]);
      return;
    }
    _tentar(() => _servico.entrarComEmail(
          email: _identificador.text.trim(),
          senha: _senha.text,
        ));
  }

  @override
  Widget build(BuildContext context) {
    return EstruturaAuth(
      comVoltar: false,
      scrollController: _scrollController,
      // Rodapé é só um link: com o teclado aberto vai para a rolagem e não esmaga o "Entrar".
      rodapeFixoComTeclado: false,
      rodape: Wrap(
        alignment: WrapAlignment.center,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Text('Não tem conta? ', style: TipografiaTrato.corpo),
          BotaoLink(
            texto: 'Criar conta',
            aoTocar: () => _abrir(EscolhaPerfilTela(servico: widget.servico)),
          ),
        ],
      ),
      children: [
        const SizedBox(height: EspacosTrato.x6),
        Text('Trato', style: TipografiaTrato.marcaPequena.copyWith(fontSize: 40)),
        const SizedBox(height: EspacosTrato.x1),
        Text(
          'Conectando Clientes a Profissionais de Qualidade.',
          key: const Key('frase-principal'),
          style: TipografiaTrato.corpo.copyWith(color: context.cores.textoSecundario),
        ),
        const SizedBox(height: EspacosTrato.x4),
        Text('Entrar na sua conta', style: TipografiaTrato.tituloGrande),
        const SizedBox(height: EspacosTrato.x6),
        KeyedSubtree(
          key: _keyIdentificador,
          child: CampoTrato(
            rotulo: 'E-mail, CPF ou telefone',
            controlador: _identificador,
            foco: _focoIdentificador,
            dica: 'voce@email.com, CPF ou celular',
            teclado: TextInputType.emailAddress,
            erro: _erroIdentificador,
            aoMudar: (_) => setState(() {}),
          ),
        ),
        const SizedBox(height: EspacosTrato.x5),
        KeyedSubtree(
          key: _keySenha,
          child: CampoTrato(
            rotulo: 'Senha',
            controlador: _senha,
            foco: _focoSenha,
            senha: !_mostrarSenha,
            erro: _erroSenha,
            textoAcao: _mostrarSenha ? 'Ocultar' : 'Mostrar',
            aoTocarAcao: () => setState(() => _mostrarSenha = !_mostrarSenha),
            aoMudar: (_) => setState(() {}),
          ),
        ),
        Align(
          alignment: Alignment.centerRight,
          child: BotaoLink(
            texto: 'Esqueci minha senha',
            aoTocar: () => _abrir(RecuperarSenhaTela(servico: widget.servico)),
          ),
        ),
        const SizedBox(height: EspacosTrato.x3),
        MensagemErroAuth(_erroServico),
        if (_precisaConfirmar)
          BotaoLink(texto: 'Reenviar e-mail de confirmação', aoTocar: _reenviarConfirmacao),
        if (_aviso != null)
          Padding(
            padding: const EdgeInsets.only(bottom: EspacosTrato.x3),
            child:
                Text(_aviso!, style: TipografiaTrato.corpo.copyWith(color: context.cores.azulTexto)),
          ),
        BotaoPrimario(texto: 'Entrar', aoTocar: _entrar, carregando: _carregando),
        const SizedBox(height: EspacosTrato.x4),
        if (_mostra(ProvedorAuth.google) || _mostra(ProvedorAuth.apple)) ...[
          const _DivisorOu(),
          const SizedBox(height: EspacosTrato.x4),
        ],
        if (_mostra(ProvedorAuth.google)) ...[
          BotaoSecundario(
            texto: 'Entrar com Google',
            aoTocar: _carregando
                ? null
                : () => _tentar(() => _servico.entrarComProvedor(ProvedorAuth.google)),
          ),
          const SizedBox(height: EspacosTrato.x3),
        ],
        if (_mostra(ProvedorAuth.apple)) ...[
          BotaoSecundario(
            texto: 'Entrar com Apple',
            aoTocar: _carregando
                ? null
                : () => _tentar(() => _servico.entrarComProvedor(ProvedorAuth.apple)),
          ),
          const SizedBox(height: EspacosTrato.x3),
        ],
        const SizedBox(height: EspacosTrato.x4),
      ],
    );
  }
}

class _DivisorOu extends StatelessWidget {
  const _DivisorOu();

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        const Expanded(child: Divider()),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: EspacosTrato.x3),
          child: Text(
            'ou',
            style: TipografiaTrato.corpoPequeno.copyWith(color: context.cores.textoSecundario),
          ),
        ),
        const Expanded(child: Divider()),
      ],
    );
  }
}
