import 'servico_check_in.dart';

enum ResultadoFim {
  concluido,

  /// O backend recusou o código de conclusão.
  codigoIncorreto,

  /// Sem internet: a prova ficou guardada e sai quando a conexão voltar.
  guardadoOffline,
}

/// Porta entre a tela de check-out (foto final + código de conclusão) e o backend.
abstract interface class ServicoCheckOut {
  Future<FotoChegada?> tirarFotoFinal();
  Future<int?> localizar();
  Future<ResultadoFim> finalizar(
    String codigo, {
    bool semCodigo = false,
    String? justificativa,
  });
}

/// Entrega de serviço remoto: texto (`registro_entrega`) e/ou anexos (até 10 mídias do pedido).
abstract interface class ServicoEntregaRemota {
  /// Envia um anexo da entrega (finalidade `checkout`/`depois`) e devolve o ID da mídia.
  Future<String?> anexarArquivoEntrega();

  /// Envia `POST /v1/pedidos/{id}/acoes/fazer_check_out` com `registro_entrega` e/ou `anexos`.
  Future<ResultadoFim> entregarRemoto({
    String? registroEntrega,
    List<String> anexos = const [],
  });
}
