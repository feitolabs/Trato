import '../comuns/contagem_avaliacoes.dart';
import '../../componentes/componentes.dart';
import '../comuns/prazo_avaliacao.dart';
import '../profissional/dinheiro.dart';

/// Modelos simples das telas de pedidos. Só descrevem o que é mostrado:
/// quem decide status, aditivo e dinheiro é o backend.

/// Formata centavos como "R$ 45,00" (só exibição, sem regra de dinheiro).
String formatarReais(int centavos) => Dinheiro.formatar(centavos);

class PedidoResumo {
  const PedidoResumo({
    required this.titulo,
    required this.subtitulo,
    required this.statusTexto,
    required this.statusTipo,
    this.id,
    this.estadoApi,
    this.profissionalNome = '',
    this.remoto = false,
    this.descricao,
    this.urgente = false,
    this.categoria,
    this.abertoEm,
  });

  /// Categoria do serviço (usada nos filtros de Seus pedidos).
  final String? categoria;

  /// Data de abertura do pedido (usada nos filtros de período e ordenação).
  final DateTime? abertoEm;

  /// Descrição do cliente, mostrada como subtítulo (opcional).
  final String? descricao;

  /// Atendimento remoto: a lista mostra o selo "Remoto".
  final bool remoto;

  /// Pedido urgente: a lista mostra o selo "Urgente".
  final bool urgente;

  /// Id do pedido na API (nulo nos dados de exemplo).
  final String? id;

  /// Estado do pedido como o backend informa ("em_andamento"...). Quem liga as telas usa isto
  /// para decidir a rota; o texto abaixo é só para exibir.
  final String? estadoApi;

  final String titulo;
  final String subtitulo;
  final String statusTexto;
  final TipoStatus statusTipo;
  final String profissionalNome;
}

/// Oferta de exclusividade de 48h vista pelo cliente no detalhe do pedido.
class OfertaExclusividadeCliente {
  const OfertaExclusividadeCliente({
    required this.id,
    required this.pedidoId,
    required this.status,
    this.profissionalId = '',
    this.profissionalNome,
    this.notaPublica,
    this.contagem,
    this.responderAte,
    this.prazoSuspenso = false,
    this.expiraEm,
    this.texto = 'Sem compromisso',
    this.outrosOrcamentosContinuamVisiveis = true,
  });

  final String id;
  final String pedidoId;
  final String profissionalId;
  final String? profissionalNome;
  final double? notaPublica;

  /// Termos 12.3. Nulo: servidor antigo (a tela fica como antes).
  final ContagemAvaliacoes? contagem;

  /// `aguardando_cliente`, `ativa` ou `recusada`.
  final String status;
  final DateTime? responderAte;

  /// Termos 22.3: falha da plataforma ativa; não mostrar contagem.
  final bool prazoSuspenso;
  final DateTime? expiraEm;
  final String texto;
  final bool outrosOrcamentosContinuamVisiveis;

  bool get aguardandoCliente => status == 'aguardando_cliente';
  bool get ativa => status == 'ativa';
  bool get recusada => status == 'recusada';
}

/// Proposta de nova data dentro do pedido (`/v1/pedidos/{id}/reagendamentos`). Só descreve o que
/// o backend devolve; quem aceita, recusa ou cancela é o backend.
class Reagendamento {
  const Reagendamento({
    required this.id,
    required this.propostoPor,
    required this.inicio,
    required this.fim,
    this.motivo = '',
    this.status = 'pendente',
    this.avisoPrazo,
  });

  final String id;

  /// Termos 7.5: aviso pronto do servidor (`aviso_prazo`). Nulo = nada a avisar ou
  /// servidor antigo. O app nunca calcula prazo.
  final String? avisoPrazo;

  /// Id de quem propôs (compara com o usuário logado).
  final String propostoPor;
  final DateTime inicio;
  final DateTime fim;
  final String motivo;

  /// `pendente`, `aceito`, `recusado` ou `cancelado`. Status novo/ausente conta como encerrado.
  final String status;

  bool get pendente => status == 'pendente';

  /// Lê um item da API; devolve nulo se faltar id ou datas (a lista ignora o item).
  static Reagendamento? deJson(Object? bruto) {
    if (bruto is! Map) return null;
    final id = bruto['id'];
    final inicio = DateTime.tryParse('${bruto['nova_janela_inicio'] ?? ''}');
    final fim = DateTime.tryParse('${bruto['nova_janela_fim'] ?? ''}');
    if (id is! String || inicio == null || fim == null) return null;
    final aviso = bruto['aviso_prazo'];
    return Reagendamento(
      avisoPrazo: aviso is String && aviso.trim().isNotEmpty ? aviso.trim() : null,
      id: id,
      propostoPor: (bruto['proposto_por'] as String?) ?? '',
      inicio: inicio.toLocal(),
      fim: fim.toLocal(),
      motivo: (bruto['motivo'] as String?) ?? '',
      status: (bruto['status'] as String?) ?? '',
    );
  }
}

enum EstadoAditivo { aguardando, aprovado, recusado }

class Aditivo {
  const Aditivo({
    required this.titulo,
    required this.valorCentavos,
    required this.descricao,
    this.estado = EstadoAditivo.aguardando,
  });

  final String titulo;
  final int valorCentavos;
  final String descricao;
  final EstadoAditivo estado;

  Aditivo comEstado(EstadoAditivo novo) => Aditivo(
        titulo: titulo,
        valorCentavos: valorCentavos,
        descricao: descricao,
        estado: novo,
      );
}

class ItemResumoAditivo {
  const ItemResumoAditivo({
    required this.id,
    required this.descricao,
    required this.valorCentavos,
    required this.estadoTexto,
    required this.estado,
  });

  final String id;
  final String descricao;
  final int valorCentavos;
  final String estadoTexto;
  final String estado;
}

class AnexoEntregaRemota {
  const AnexoEntregaRemota({
    required this.id,
    required this.finalidade,
    required this.url,
    this.contentType,
    this.nomeArquivo,
    this.expiraEmSegundos,
    this.obtidoEm,
  });

  final String id;
  final String finalidade;
  final String url;
  final String? contentType;
  final String? nomeArquivo;
  final int? expiraEmSegundos;
  final DateTime? obtidoEm;

  bool get ehPdf =>
      (contentType ?? '').toLowerCase().contains('pdf') ||
      (nomeArquivo ?? '').toLowerCase().endsWith('.pdf') ||
      (Uri.tryParse(url)?.path.toLowerCase().endsWith('.pdf') ?? false);

  bool expiradoEm(DateTime agora) =>
      expiraEmSegundos != null &&
      obtidoEm != null &&
      agora.difference(obtidoEm!).inSeconds >= expiraEmSegundos!;
}

class EntregaRemota {
  const EntregaRemota({
    this.entregueEm,
    this.registroEntrega,
    this.anexos = const [],
  });

  final DateTime? entregueEm;
  final String? registroEntrega;
  final List<AnexoEntregaRemota> anexos;

  bool get temConteudo => (registroEntrega ?? '').trim().isNotEmpty || anexos.isNotEmpty;
}

class ItemResumoNota {
  const ItemResumoNota({
    required this.numero,
    required this.totalCentavos,
    required this.itensResumo,
    required this.enviadaEm,
  });

  final int numero;
  final int totalCentavos;
  final String itensResumo;
  final DateTime enviadaEm;
}

class PedidoEmExecucao {
  const PedidoEmExecucao({
    required this.numero,
    required this.titulo,
    required this.etapas,
    required this.fotos,
    this.aditivo,
    this.aditivos = const [],
    this.notas = const [],
    this.orcamentoCentavos,
    this.totalAtualizadoCentavos,
    this.reembolsadoCentavos = 0,
    this.totalNotasCentavos,
    this.codigoInicio,
    this.codigoConclusao,
    this.podeVerConclusao = true,
    this.pagamentoConfirmado = true,
    this.estadoApi,
    this.remoto = false,
    this.visita,
    this.prazoConfirmacao,
    this.categoriaNome,
    this.descricao,
    this.jaAvaliou = false,
    this.prazoAvaliacao = PrazoAvaliacao.desconhecido,
    this.urgente = false,
    this.profissionalNome,
    this.profissionalId,
    this.enderecoResumo,
    this.substituiPedidoId,
    this.canceladoPorProfissional = false,
    this.entregaRemota,
  });

  /// Registro e anexos da entrega de um pedido remoto (nulo no presencial ou antes da entrega).
  final EntregaRemota? entregaRemota;

  /// Termos 7.7: id do pedido original que este substitui (nulo se ausente).
  final String? substituiPedidoId;

  /// Termos 7.7: cancelado por desistência ou ausência do profissional.
  final bool canceladoPorProfissional;

  /// Id do profissional contratado, para a foto no atendimento.
  final String? profissionalId;

  /// Nome da categoria (`categoria_nome`, opcional). Vindo, vira o título da tela.
  final String? categoriaNome;

  /// O que o cliente pediu; subtítulo quando há [categoriaNome].
  final String? descricao;

  /// O cliente já avaliou: a ação "Avaliar" some.
  final bool jaAvaliou;

  /// Termos 12.1: prazo para avaliar, do servidor (só vem no concluído ainda não avaliado).
  final PrazoAvaliacao prazoAvaliacao;

  /// Pedido urgente (para hoje).
  final bool urgente;

  /// Nome do profissional contratado e endereço resumido (para compartilhar/SOS).
  final String? profissionalNome;
  final String? enderecoResumo;

  /// Serviço remoto: a tela esconde o que é presencial.
  final bool remoto;

  /// Dia e janela da visita (ou do início combinado, no remoto); nulo enquanto não marcada.
  final String? visita;

  /// Prazo para o cliente confirmar, com a data limite; nulo fora do estado de confirmação.
  final String? prazoConfirmacao;

  /// Estado atual na API (`pago_e_retido`, `agendado`, ...).
  final String? estadoApi;

  /// O parceiro de pagamento já confirmou? Antes disso o selo diz que aguarda o pagamento.
  final bool pagamentoConfirmado;

  /// Código que o cliente passa ao profissional para encerrar o serviço (check-out). Só aparece
  /// com o serviço em andamento.
  final String? codigoConclusao;

  /// "Ver conclusão" só faz sentido quando o profissional já terminou o serviço. Antes disso o
  /// botão abria "fulano terminou o serviço" com um pedido que nem tinha começado.
  final bool podeVerConclusao;

  /// Código que o cliente passa ao profissional para começar. Só o backend o gera e confere.
  final String? codigoInicio;

  final String numero;
  final String titulo;
  final List<EtapaLinhaDoTempo> etapas;

  /// Rótulos das fotos de check-in ("[Check-in · 14h06]", "[Antes]").
  final List<String> fotos;
  final Aditivo? aditivo;
  final List<ItemResumoAditivo> aditivos;
  final List<ItemResumoNota> notas;
  final int? orcamentoCentavos;
  final int? totalAtualizadoCentavos;
  final int reembolsadoCentavos;
  final int? totalNotasCentavos;
}

enum TipoMensagem { texto, foto, sistema }

/// Proposta de valor/prazo vinda na conversa (`[contraproposta:...]` do cliente ou
/// `[proposta:...]` do profissional).
class ContrapropostaChat {
  const ContrapropostaChat({
    required this.orcamentoId,
    required this.valorCentavos,
    this.prazoExecucaoDias,
    this.ehPropostaDoProfissional = false,
  });

  final String orcamentoId;
  final int valorCentavos;
  final int? prazoExecucaoDias;
  final bool ehPropostaDoProfissional;

  /// Lê `[contraproposta:<orcamento>:<centavos>(:<dias>)?] texto` ou
  /// `[proposta:<orcamento>:<centavos>(:<dias>)?] texto`.
  static (ContrapropostaChat?, String) ler(String texto) {
    final m = RegExp(
      r'^\[(contraproposta|proposta):([^:\]]+):(\d+)(?::(\d+))?\]\s*',
    ).firstMatch(texto);
    if (m == null) return (null, texto);
    final diasStr = m.group(4);
    return (
      ContrapropostaChat(
        orcamentoId: m.group(2)!,
        valorCentavos: int.parse(m.group(3)!),
        prazoExecucaoDias: diasStr == null ? null : int.parse(diasStr),
        ehPropostaDoProfissional: m.group(1) == 'proposta',
      ),
      texto.substring(m.end),
    );
  }
}

/// Sugestão de janela de visita vinda na conversa (`[agenda:<inicio_iso>|<fim_iso>] texto`).
class PropostaAgendaChat {
  const PropostaAgendaChat({
    required this.inicio,
    required this.fim,
  });

  final DateTime inicio;
  final DateTime fim;

  static (PropostaAgendaChat?, String) ler(String texto) {
    final m = RegExp(r'^\[agenda:([^|\]]+)\|([^\]]+)\]\s*').firstMatch(texto);
    if (m == null) return (null, texto);
    final inicio = DateTime.tryParse(m.group(1)!);
    final fim = DateTime.tryParse(m.group(2)!);
    if (inicio == null || fim == null) return (null, texto);
    return (
      PropostaAgendaChat(inicio: inicio.toLocal(), fim: fim.toLocal()),
      texto.substring(m.end),
    );
  }
}

class MensagemChat {
  const MensagemChat({
    required this.tipo,
    required this.hora,
    this.id,
    this.texto,
    this.minha = false,
    this.lida = false,
    this.recebida = false,
    this.contraproposta,
    this.propostaAgenda,
  });

  /// Id da mensagem na API (para aceitar proposta de agenda no chat).
  final int? id;

  /// Preenchida quando a mensagem é uma contraproposta de valor.
  final ContrapropostaChat? contraproposta;

  /// Preenchida quando a mensagem é uma sugestão de dia e horário da visita.
  final PropostaAgendaChat? propostaAgenda;

  /// Chegou ao aparelho de quem recebeu (✓✓ cinza). Mensagem lida conta como recebida.
  final bool recebida;

  final TipoMensagem tipo;
  final String hora;

  /// Texto da mensagem; na foto, o rótulo do espaço da foto.
  final String? texto;
  final bool minha;
  final bool lida;
}

class ConversaPedido {
  const ConversaPedido({
    required this.nome,
    required this.iniciais,
    required this.numeroPedido,
    required this.situacao,
    required this.mensagens,
    required this.respostasRapidas,
    this.usuarioId,
    this.orcamentosAtivos = const {},
    this.pedidoAberto = true,
    this.souCliente = true,
    this.remoto = false,
    this.pedidoId,
    this.estadoApi,
    this.categoriaNome,
  });

  /// Id do pedido, estado da API (`aberto`, `agendado`...) e categoria: só para o roteiro de
  /// sugestões do chat. Nulos (dados antigos ou de exemplo) = sem sugestões.
  final String? pedidoId;
  final String? estadoApi;
  final String? categoriaNome;

  /// Serviço remoto: sem respostas rápidas nem sugestão de horário de visita.
  final bool remoto;

  /// Quem está do outro lado (para buscar a foto de perfil).
  final String? usuarioId;
  final Set<String> orcamentosAtivos;
  final bool pedidoAberto;
  final bool souCliente;
  final String nome;
  final String iniciais;
  final String numeroPedido;
  final String situacao;
  final List<MensagemChat> mensagens;
  final List<String> respostasRapidas;

  /// Copia a conversa completando categoria/papel conhecidos pela rota de origem sem perder
  /// mensagens nem o estado vindo da API.
  ConversaPedido comContexto({String? categoriaNome, bool? souCliente}) => ConversaPedido(
        nome: nome,
        iniciais: iniciais,
        numeroPedido: numeroPedido,
        situacao: situacao,
        mensagens: mensagens,
        respostasRapidas: respostasRapidas,
        usuarioId: usuarioId,
        orcamentosAtivos: orcamentosAtivos,
        pedidoAberto: pedidoAberto,
        souCliente: souCliente ?? this.souCliente,
        remoto: remoto,
        pedidoId: pedidoId,
        estadoApi: estadoApi,
        categoriaNome: categoriaNome ?? this.categoriaNome,
      );
}
