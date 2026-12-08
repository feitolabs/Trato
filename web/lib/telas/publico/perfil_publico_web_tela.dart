import 'package:flutter/material.dart';

import '../../dados/erros.dart';
import '../../dados/perfil_publico.dart';
import '../../tema/tema.dart';

/// Página pública do profissional (`/p/<profissional_id>`), acessível sem login.
class PerfilPublicoWebTela extends StatefulWidget {
  const PerfilPublicoWebTela({
    super.key,
    required this.profissionalId,
    required this.repositorio,
    required this.aoSolicitarOrcamento,
  });

  final String profissionalId;
  final RepositorioPerfilPublico repositorio;
  final VoidCallback aoSolicitarOrcamento;

  @override
  State<PerfilPublicoWebTela> createState() => _PerfilPublicoWebTelaState();
}

class _PerfilPublicoWebTelaState extends State<PerfilPublicoWebTela> {
  late Future<PerfilPublicoWeb> _futuro;

  @override
  void initState() {
    super.initState();
    _futuro = widget.repositorio.carregar(widget.profissionalId);
  }

  @override
  void didUpdateWidget(covariant PerfilPublicoWebTela oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.profissionalId != widget.profissionalId ||
        oldWidget.repositorio != widget.repositorio) {
      _futuro = widget.repositorio.carregar(widget.profissionalId);
    }
  }

  void _recarregar() {
    setState(() {
      _futuro = widget.repositorio.carregar(widget.profissionalId);
    });
  }

  @override
  Widget build(BuildContext context) {
    final cores = context.cores;
    return Scaffold(
      backgroundColor: cores.fundo,
      body: Column(
        children: [
          _BarraPublica(aoEntrar: widget.aoSolicitarOrcamento),
          Expanded(
            child: FutureBuilder<PerfilPublicoWeb>(
              future: _futuro,
              builder: (context, snapshot) {
                if (snapshot.connectionState == ConnectionState.waiting) {
                  return const Center(child: CircularProgressIndicator());
                }
                if (snapshot.hasError) {
                  return _EstadoErro(
                    erro: snapshot.error!,
                    aoTentarDeNovo: _recarregar,
                    aoIrParaLogin: widget.aoSolicitarOrcamento,
                  );
                }
                return _CorpoPerfilPublico(
                  perfil: snapshot.data!,
                  aoSolicitarOrcamento: widget.aoSolicitarOrcamento,
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

class _BarraPublica extends StatelessWidget {
  const _BarraPublica({required this.aoEntrar});

  final VoidCallback aoEntrar;

  @override
  Widget build(BuildContext context) {
    final cores = context.cores;
    return Container(
      width: double.infinity,
      decoration: BoxDecoration(
        color: cores.superficie,
        border: Border(bottom: BorderSide(color: cores.borda)),
      ),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 920),
          child: Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: EspacosTrato.x5,
              vertical: EspacosTrato.x3,
            ),
            child: Row(
              children: [
                Container(
                  width: 34,
                  height: 34,
                  decoration: BoxDecoration(
                    color: cores.petroleo,
                    borderRadius: BorderRadius.circular(EspacosTrato.raioPequeno),
                  ),
                  alignment: Alignment.center,
                  child: Text(
                    'T',
                    style: TipografiaTrato.tituloCartao.copyWith(color: cores.sobrePetroleo),
                  ),
                ),
                const SizedBox(width: EspacosTrato.x3),
                Text(
                  'Trato',
                  style: TipografiaTrato.titulo.copyWith(color: cores.petroleo),
                ),
                const Spacer(),
                OutlinedButton(
                  onPressed: aoEntrar,
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size(0, 40),
                    padding: const EdgeInsets.symmetric(horizontal: EspacosTrato.x4),
                  ),
                  child: const Text('Entrar'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _EstadoErro extends StatelessWidget {
  const _EstadoErro({
    required this.erro,
    required this.aoTentarDeNovo,
    required this.aoIrParaLogin,
  });

  final Object erro;
  final VoidCallback aoTentarDeNovo;
  final VoidCallback aoIrParaLogin;

  @override
  Widget build(BuildContext context) {
    final cores = context.cores;
    final naoEncontrado = erro is ErroTrato && (erro as ErroTrato).tipo == TipoErro.naoEncontrado;
    final titulo = naoEncontrado ? 'Perfil não encontrado' : 'Não foi possível carregar o perfil';
    final descricao = naoEncontrado
        ? 'Este link pode estar incorreto ou o profissional não está disponível no momento.'
        : mensagemErroTrato(erro);

    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(EspacosTrato.x6),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 460),
          child: Container(
            padding: const EdgeInsets.all(EspacosTrato.x6),
            decoration: BoxDecoration(
              color: cores.superficie,
              borderRadius: BorderRadius.circular(EspacosTrato.raioGrande),
              border: Border.all(color: cores.borda),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  naoEncontrado ? Icons.person_search_rounded : Icons.wifi_off_rounded,
                  size: 48,
                  color: cores.petroleo,
                ),
                const SizedBox(height: EspacosTrato.x4),
                Text(
                  titulo,
                  style: TipografiaTrato.titulo,
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: EspacosTrato.x2),
                Text(
                  descricao,
                  style: TipografiaTrato.corpo.copyWith(color: cores.textoSecundario),
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: EspacosTrato.x6),
                if (naoEncontrado)
                  FilledButton(
                    onPressed: aoIrParaLogin,
                    child: const Text('Ir para o Trato'),
                  )
                else
                  FilledButton(
                    onPressed: aoTentarDeNovo,
                    child: const Text('Tentar novamente'),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _CorpoPerfilPublico extends StatelessWidget {
  const _CorpoPerfilPublico({
    required this.perfil,
    required this.aoSolicitarOrcamento,
  });

  final PerfilPublicoWeb perfil;
  final VoidCallback aoSolicitarOrcamento;

  @override
  Widget build(BuildContext context) {
    final largura = MediaQuery.sizeOf(context).width;
    final largo = largura >= 720;

    return SingleChildScrollView(
      padding: EdgeInsets.symmetric(
        horizontal: largo ? EspacosTrato.x6 : EspacosTrato.x4,
        vertical: EspacosTrato.x6,
      ),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 920),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _CartaoCabecalho(
                perfil: perfil,
                largo: largo,
                aoSolicitarOrcamento: aoSolicitarOrcamento,
              ),
              if (perfil.categorias.isNotEmpty) ...[
                const SizedBox(height: EspacosTrato.x4),
                _SecaoCartao(
                  titulo: 'Serviços oferecidos',
                  child: Wrap(
                    spacing: EspacosTrato.x2,
                    runSpacing: EspacosTrato.x2,
                    children: [
                      for (final categoria in perfil.categorias)
                        _Etiqueta(
                          texto: categoria,
                          fundo: context.cores.azulSuave,
                          textoCor: context.cores.azulTexto,
                        ),
                    ],
                  ),
                ),
              ],
              if (perfil.bio != null) ...[
                const SizedBox(height: EspacosTrato.x4),
                _SecaoCartao(
                  titulo: 'Sobre',
                  child: Text(
                    perfil.bio!,
                    style: TipografiaTrato.corpo.copyWith(color: context.cores.textoSecundario),
                  ),
                ),
              ],
              if (perfil.portfolio.isNotEmpty) ...[
                const SizedBox(height: EspacosTrato.x4),
                _SecaoCartao(
                  titulo: 'Portfólio',
                  child: _GradePortfolio(urls: perfil.portfolio, largo: largo),
                ),
              ],
              const SizedBox(height: EspacosTrato.x6),
              _CartaoCtaRodape(
                nome: perfil.nome,
                aoSolicitarOrcamento: aoSolicitarOrcamento,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _CartaoCabecalho extends StatelessWidget {
  const _CartaoCabecalho({
    required this.perfil,
    required this.largo,
    required this.aoSolicitarOrcamento,
  });

  final PerfilPublicoWeb perfil;
  final bool largo;
  final VoidCallback aoSolicitarOrcamento;

  @override
  Widget build(BuildContext context) {
    final cores = context.cores;
    final avatar = _AvatarProfissional(fotoUrl: perfil.fotoUrl, iniciais: perfil.iniciais);
    final info = _InfoProfissional(perfil: perfil);
    final botaoCta = FilledButton.icon(
      onPressed: aoSolicitarOrcamento,
      icon: const Icon(Icons.request_quote_outlined, size: 20),
      label: const Text('Solicitar orçamento no Trato'),
      style: FilledButton.styleFrom(
        minimumSize: Size(largo ? 0 : double.infinity, EspacosTrato.alturaBotao),
        padding: const EdgeInsets.symmetric(horizontal: EspacosTrato.x5),
      ),
    );

    return Container(
      padding: EdgeInsets.all(largo ? EspacosTrato.x6 : EspacosTrato.x5),
      decoration: BoxDecoration(
        color: cores.superficie,
        borderRadius: BorderRadius.circular(EspacosTrato.raioGrande),
        border: Border.all(color: cores.borda),
      ),
      child: largo
          ? Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                avatar,
                const SizedBox(width: EspacosTrato.x5),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      info,
                      const SizedBox(height: EspacosTrato.x5),
                      botaoCta,
                    ],
                  ),
                ),
              ],
            )
          : Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    avatar,
                    const SizedBox(width: EspacosTrato.x4),
                    Expanded(
                      child: Text(
                        perfil.nome,
                        style: TipografiaTrato.titulo,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: EspacosTrato.x4),
                _InfoProfissional(perfil: perfil, mostrarNome: false),
                const SizedBox(height: EspacosTrato.x5),
                botaoCta,
              ],
            ),
    );
  }
}

class _AvatarProfissional extends StatelessWidget {
  const _AvatarProfissional({required this.fotoUrl, required this.iniciais});

  final String? fotoUrl;
  final String iniciais;

  @override
  Widget build(BuildContext context) {
    final cores = context.cores;
    final url = fotoUrl;
    return ClipOval(
      child: Container(
        width: 84,
        height: 84,
        color: cores.petroleo,
        alignment: Alignment.center,
        child: url != null
            ? Image.network(
                url,
                width: 84,
                height: 84,
                fit: BoxFit.cover,
                errorBuilder: (_, _, _) => _Iniciais(iniciais: iniciais),
              )
            : _Iniciais(iniciais: iniciais),
      ),
    );
  }
}

class _Iniciais extends StatelessWidget {
  const _Iniciais({required this.iniciais});

  final String iniciais;

  @override
  Widget build(BuildContext context) {
    return Text(
      iniciais,
      style: TipografiaTrato.titulo.copyWith(color: context.cores.sobrePetroleo),
    );
  }
}

class _InfoProfissional extends StatelessWidget {
  const _InfoProfissional({required this.perfil, this.mostrarNome = true});

  final PerfilPublicoWeb perfil;
  final bool mostrarNome;

  @override
  Widget build(BuildContext context) {
    final cores = context.cores;
    final localizacao = perfil.localizacaoResumo;
    final textoAvaliacao = _textoAvaliacoes(perfil);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (mostrarNome) ...[
          Text(perfil.nome, style: TipografiaTrato.tituloGrande),
          const SizedBox(height: EspacosTrato.x2),
        ],
        if (perfil.fundador || perfil.verificado) ...[
          Wrap(
            spacing: EspacosTrato.x2,
            runSpacing: EspacosTrato.x2,
            children: [
              if (perfil.fundador)
                _Etiqueta(
                  texto: 'Fundador',
                  icone: Icons.workspace_premium_rounded,
                  fundo: cores.ambarSuave,
                  textoCor: cores.ambarTexto,
                  bordaCor: CoresTrato.moedaOuro,
                ),
              if (perfil.verificado)
                _Etiqueta(
                  texto: 'Identidade verificada',
                  icone: Icons.verified_rounded,
                  fundo: cores.verdeSuave,
                  textoCor: cores.verdeTexto,
                ),
            ],
          ),
          const SizedBox(height: EspacosTrato.x3),
        ],
        Wrap(
          spacing: EspacosTrato.x4,
          runSpacing: EspacosTrato.x2,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.star_rounded, size: 20, color: CoresTrato.moedaOuroEscuro),
                const SizedBox(width: EspacosTrato.x1),
                Text(
                  textoAvaliacao,
                  style: TipografiaTrato.corpoForte,
                ),
              ],
            ),
            if (perfil.servicosConcluidos > 0)
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.check_circle_outline_rounded, size: 18, color: cores.textoSecundario),
                  const SizedBox(width: EspacosTrato.x1),
                  Text(
                    perfil.servicosConcluidos == 1
                        ? '1 serviço concluído'
                        : '${perfil.servicosConcluidos} serviços concluídos',
                    style: TipografiaTrato.corpoPequeno.copyWith(color: cores.textoSecundario),
                  ),
                ],
              ),
          ],
        ),
        if (localizacao != null) ...[
          const SizedBox(height: EspacosTrato.x2),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Icon(Icons.location_on_outlined, size: 18, color: cores.textoSecundario),
              ),
              const SizedBox(width: EspacosTrato.x1),
              Expanded(
                child: Text(
                  localizacao,
                  style: TipografiaTrato.corpoPequeno.copyWith(color: cores.textoSecundario),
                ),
              ),
            ],
          ),
        ],
      ],
    );
  }

  String _textoAvaliacoes(PerfilPublicoWeb p) {
    if (p.notaMedia == null) {
      return p.totalAvaliacoes > 0
          ? '${p.totalAvaliacoes} ${p.totalAvaliacoes == 1 ? 'avaliação' : 'avaliações'}'
          : 'Novo no Trato';
    }
    final nota = p.notaMedia!.toStringAsFixed(1).replaceAll('.', ',');
    final rotulo = p.totalAvaliacoes == 1 ? 'avaliação' : 'avaliações';
    return '$nota (${p.totalAvaliacoes} $rotulo)';
  }
}

class _SecaoCartao extends StatelessWidget {
  const _SecaoCartao({required this.titulo, required this.child});

  final String titulo;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final cores = context.cores;
    return Container(
      padding: const EdgeInsets.all(EspacosTrato.x5),
      decoration: BoxDecoration(
        color: cores.superficie,
        borderRadius: BorderRadius.circular(EspacosTrato.raioGrande),
        border: Border.all(color: cores.borda),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(titulo, style: TipografiaTrato.tituloCartao),
          const SizedBox(height: EspacosTrato.x3),
          child,
        ],
      ),
    );
  }
}

class _Etiqueta extends StatelessWidget {
  const _Etiqueta({
    required this.texto,
    required this.fundo,
    required this.textoCor,
    this.icone,
    this.bordaCor,
  });

  final String texto;
  final Color fundo;
  final Color textoCor;
  final IconData? icone;
  final Color? bordaCor;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: EspacosTrato.x3, vertical: 6),
      decoration: BoxDecoration(
        color: fundo,
        borderRadius: BorderRadius.circular(EspacosTrato.raioPilula),
        border: bordaCor != null ? Border.all(color: bordaCor!) : null,
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icone != null) ...[
            Icon(icone, size: 16, color: textoCor),
            const SizedBox(width: 6),
          ],
          Text(
            texto,
            style: TipografiaTrato.corpoPequeno.copyWith(
              color: textoCor,
              fontWeight: FontWeight.w700,
            ),
          ),
        ],
      ),
    );
  }
}

class _GradePortfolio extends StatelessWidget {
  const _GradePortfolio({required this.urls, required this.largo});

  final List<String> urls;
  final bool largo;

  @override
  Widget build(BuildContext context) {
    final cores = context.cores;
    final colunas = largo ? 3 : 2;
    return GridView.builder(
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      itemCount: urls.length,
      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: colunas,
        crossAxisSpacing: EspacosTrato.x3,
        mainAxisSpacing: EspacosTrato.x3,
        childAspectRatio: 4 / 3,
      ),
      itemBuilder: (context, index) {
        return ClipRRect(
          borderRadius: BorderRadius.circular(EspacosTrato.raio),
          child: Container(
            color: cores.fundo,
            child: Image.network(
              urls[index],
              fit: BoxFit.cover,
              errorBuilder: (_, _, _) => Center(
                child: Icon(
                  Icons.photo_outlined,
                  size: 32,
                  color: cores.textoDica,
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

class _CartaoCtaRodape extends StatelessWidget {
  const _CartaoCtaRodape({
    required this.nome,
    required this.aoSolicitarOrcamento,
  });

  final String nome;
  final VoidCallback aoSolicitarOrcamento;

  @override
  Widget build(BuildContext context) {
    final cores = context.cores;
    return Container(
      padding: const EdgeInsets.all(EspacosTrato.x5),
      decoration: BoxDecoration(
        color: cores.petroleo,
        borderRadius: BorderRadius.circular(EspacosTrato.raioGrande),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Precisa de um serviço com $nome?',
            style: TipografiaTrato.titulo.copyWith(color: cores.sobrePetroleo),
          ),
          const SizedBox(height: EspacosTrato.x2),
          Text(
            'Entre no Trato para pedir orçamento, combinar detalhes pelo chat e pagar com segurança.',
            style: TipografiaTrato.corpo.copyWith(color: CoresTrato.azulClaro),
          ),
          const SizedBox(height: EspacosTrato.x4),
          FilledButton(
            onPressed: aoSolicitarOrcamento,
            style: FilledButton.styleFrom(
              backgroundColor: cores.laranja,
              foregroundColor: cores.petroleo,
              minimumSize: const Size(0, EspacosTrato.alturaBotao),
              padding: const EdgeInsets.symmetric(horizontal: EspacosTrato.x5),
            ),
            child: const Text('Solicitar orçamento no Trato'),
          ),
        ],
      ),
    );
  }
}
