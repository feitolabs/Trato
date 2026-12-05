import 'package:flutter/foundation.dart';

import '../../dados/erros.dart';

/// Posição registrada, mas o app não conhece o endereço (só o backend confere a distância).
const int distanciaDesconhecidaMetros = -1;

/// Foto de chegada já tirada. [hora] pronta para exibir ("14h06") e [referencia] opcional.
class FotoChegada {
  const FotoChegada({required this.hora, this.referencia});

  final String hora;
  final String? referencia;
}

enum ResultadoInicio {
  iniciado,

  /// O backend recusou o código. O app nunca confere o código sozinho.
  codigoIncorreto,

  /// Sem internet: a prova ficou guardada no aparelho e sai quando a conexão voltar.
  /// O serviço ainda NÃO começou; quem confirma é o backend.
  guardadoOffline,
}

/// Envio guardado sem internet que o servidor recusou. O item só sai da fila depois que o
/// profissional vê a mensagem; sem quem mostre, ele fica guardado.
abstract final class RecusaDeReenvio {
  /// Mostra a recusa; devolve se a pessoa viu. Ligado no `main.dart`.
  static Future<bool> Function(ErroTrato erro)? mostrar;

  /// Última recusa vista, para a tela aberta tirar o "guardamos e enviamos depois".
  static final vista = ValueNotifier<ErroTrato?>(null);
}

/// Implementado pelos serviços que guardam check-in/check-out na fila offline.
abstract interface class ReenvioOffline {
  Future<int> reenviarPendentes();
}

/// Porta entre a tela de check-in e câmera, GPS e backend. Nenhuma validação de prova
/// acontece no app (escopo 4): o app captura e envia; o backend decide.
abstract interface class ServicoCheckIn {
  Future<FotoChegada?> tirarFoto();

  /// Distância até o endereço, em metros. Null se não conseguiu localizar.
  /// [distanciaDesconhecidaMetros] quando a posição foi registrada mas o app ainda não sabe
  /// onde fica o endereço (quem confere a distância é o backend).
  Future<int?> localizar();

  Future<void> enviarMensagemRapida(String mensagem);

  Future<void> avisarClienteAusente();

  Future<ResultadoInicio> iniciarServico(String codigo);
}
