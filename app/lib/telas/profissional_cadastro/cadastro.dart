/// Modelos e serviço do cadastro do profissional (F6.1).
/// PROVISÓRIO: as opções (categorias, raios, dias) vêm do backend; os valores aqui são exemplos.
library;

/// Opções que o backend oferece para montar o formulário.
class OpcoesCadastro {
  const OpcoesCadastro({
    required this.categorias,
    required this.raiosKm,
    required this.dias,
    required this.periodos,
    this.cidades = const [],
    this.porGrupo = false,
    this.comRegistro = const {},
    this.servicosPorCategoria = const {},
  });

  /// Categorias com algum serviço regulado (mostram o aviso de registro).
  final Set<String> comRegistro;

  /// Quantos serviços tem cada categoria (nome -> total), só com o catálogo em níveis.
  final Map<String, int> servicosPorCategoria;

  /// [categorias] são categorias inteiras (catálogo em níveis), não serviços avulsos.
  final bool porGrupo;

  final List<String> categorias;

  /// Cidades em que o Trato atende (as do banco). O profissional escolhe uma, não digita.
  final List<String> cidades;
  final List<int> raiosKm;
  final List<String> dias;
  final List<String> periodos;

  bool get vazio => categorias.isEmpty || cidades.isEmpty;
}

/// O que o profissional preencheu. A tela só coleta; o backend valida e grava.
class DadosCadastroProfissional {
  const DadosCadastroProfissional({
    required this.nome,
    required this.sobre,
    required this.categorias,
    required this.cidade,
    required this.raioKm,
    required this.dias,
    required this.periodos,
    required this.portfolio,
    this.atendePresencial = true,
    this.atendeRemoto = false,
    this.urlsDasFotos = const {},
    this.categoriasTravadas = false,
    this.cnpj = '',
    this.enviarCategorias,
    this.enviarRegioes,
    this.enviarDisponibilidade,
  });

  /// Categorias já vinculadas à verificação (não podem ser alteradas sem nova verificação).
  final bool categoriasTravadas;

  DadosCadastroProfissional comCategoriasTravadas(bool valor) => DadosCadastroProfissional(
        nome: nome,
        sobre: sobre,
        categorias: categorias,
        cidade: cidade,
        raioKm: raioKm,
        dias: dias,
        periodos: periodos,
        portfolio: portfolio,
        atendePresencial: atendePresencial,
        atendeRemoto: atendeRemoto,
        urlsDasFotos: urlsDasFotos,
        categoriasTravadas: valor,
        cnpj: cnpj,
        enviarCategorias: enviarCategorias,
        enviarRegioes: enviarRegioes,
        enviarDisponibilidade: enviarDisponibilidade,
      );

  /// Para mostrar na edição as fotos já enviadas: `[Foto:id]` → URL assinada da imagem.
  final Map<String, String> urlsDasFotos;

  /// Atende no local do cliente (padrão) e/ou à distância. Pelo menos um dos dois.
  final bool atendePresencial;
  final bool atendeRemoto;

  /// CNPJ do MEI, só dígitos. Obrigatório no cadastro novo; vazio na edição (o servidor decide).
  final String cnpj;

  /// No PATCH de edição, indica se cada lista deve ir no corpo (`false` = omitir, `true` = enviar,
  /// inclusive vazia se a pessoa limpou; `null` = serviço decide pelo perfil carregado).
  final bool? enviarCategorias;
  final bool? enviarRegioes;
  final bool? enviarDisponibilidade;

  final String nome;
  final String sobre;
  final Set<String> categorias;
  final String cidade;
  final int raioKm;
  final Set<String> dias;
  final Set<String> periodos;

  /// Referências das fotos de trabalhos anteriores (devolvidas por quem captura a foto).
  final List<String> portfolio;
}

abstract interface class ServicoCadastroProfissional {
  Future<OpcoesCadastro> carregarOpcoes();

  /// O cadastro já salvo, para a edição começar preenchida. `null` quando ainda não existe.
  /// [DadosCadastroProfissional.raioKm] vem 0 quando o backend não guarda o raio.
  Future<DadosCadastroProfissional?> carregarAtual();

  /// Lança exceção se não conseguir salvar; a tela mostra mensagem simples e deixa tentar de novo.
  Future<void> salvar(DadosCadastroProfissional dados);
}

const opcoesCadastroPadrao = OpcoesCadastro(
  categorias: ['Eletricista', 'Encanador', 'Pintor', 'Diarista', 'Montador de móveis'],
  raiosKm: [5, 10, 20, 30],
  dias: ['Seg', 'Ter', 'Qua', 'Qui', 'Sex', 'Sáb', 'Dom'],
  periodos: ['Manhã', 'Tarde', 'Noite'],
  cidades: ['Belo Horizonte', 'Divinopolis'],
);
