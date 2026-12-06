/// Modelos e serviço do aditivo com preço (F6.5 do profissional, F5.9 do cliente).
/// Só vale com aprovação do cliente no app (D9). Valores em centavos inteiros.
library;

import '../../dados/repositorios.dart' show Cobranca, StatusPagamento;
import '../pedidos/modelos.dart' show EstadoAditivo;

export '../pedidos/modelos.dart' show EstadoAditivo;

class NovoAditivo {
  const NovoAditivo({required this.pedidoId, required this.motivo, required this.valorCentavos});

  final String pedidoId;
  final String motivo;
  final int valorCentavos;
}

/// Aditivo como o cliente vê.
class DetalheAditivo {
  const DetalheAditivo({
    required this.id,
    required this.pedidoTitulo,
    required this.profissional,
    required this.motivo,
    required this.valorCentavos,
    this.estado = EstadoAditivo.aguardando,
    this.semValor = false,
    this.pago = false,
  });

  /// O servidor diz que o aditivo já foi pago (`estado: pago`). Aprovado e não pago = aguardando.
  final bool pago;

  /// Termos 6.8: não foi pago e a execução acabou; não há o que aprovar nem pagar.
  final bool semValor;

  final String id;
  final String pedidoTitulo;
  final String profissional;
  final String motivo;
  final int valorCentavos;
  final EstadoAditivo estado;
}

/// [estado] do aditivo e do pedido como a API manda. Pedido sem estado: o servidor decide.
bool aditivoSemValor(String? estado, String? estadoDoPedido) =>
    const {'cancelado', 'expirado'}.contains(estado) ||
    (const {'proposto', 'aprovado'}.contains(estado) &&
        estadoDoPedido != null &&
        estadoDoPedido.isNotEmpty &&
        estadoDoPedido != 'em_andamento');

abstract interface class ServicoAditivo {
  Future<void> criar(NovoAditivo aditivo);

  /// null = não há aditivo para este pedido.
  Future<DetalheAditivo?> carregar(String aditivoId);

  /// Quem decide e registra é o backend. O app só pede. Ao aprovar, devolve a cobrança do aditivo
  /// (para o cliente pagar); ao recusar, `null`.
  Future<Cobranca?> responder(String aditivoId, {required bool aprovar});

  /// Se o aditivo aprovado deste contrato já foi pago (só o backend, pelo webhook, diz que sim).
  Future<StatusPagamento> statusDoPagamento(String contratoId);
}

