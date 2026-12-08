import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import 'erros.dart';

/// Dados públicos de um profissional exibidos em `/p/<profissional_id>`, sem login.
/// Compatível com o contrato de `GET /v1/publico/profissionais/{profissional_id}`.
class PerfilPublicoWeb {
  const PerfilPublicoWeb({
    required this.id,
    required this.nome,
    this.fotoUrl,
    this.bio,
    this.categorias = const [],
    this.cidades = const [],
    this.bairros = const [],
    this.notaMedia,
    this.totalAvaliacoes = 0,
    this.servicosConcluidos = 0,
    this.verificado = false,
    this.nivelVerificacao,
    this.fundador = false,
    this.destaqueAtivo = false,
    this.portfolio = const [],
  });

  final String id;
  final String nome;
  final String? fotoUrl;
  final String? bio;
  final List<String> categorias;
  final List<String> cidades;
  final List<String> bairros;
  final double? notaMedia;
  final int totalAvaliacoes;
  final int servicosConcluidos;
  final bool verificado;
  final String? nivelVerificacao;
  final bool fundador;
  final bool destaqueAtivo;
  final List<String> portfolio;

  String get iniciais {
    final partes = nome.trim().split(RegExp(r'\s+')).where((p) => p.isNotEmpty).toList();
    if (partes.isEmpty) return 'T';
    if (partes.length == 1) return partes.first[0].toUpperCase();
    return '${partes.first[0]}${partes.last[0]}'.toUpperCase();
  }

  /// Texto resumido de cidade(s) e bairros atendidos, se informados.
  String? get localizacaoResumo {
    final blocos = <String>[];
    if (cidades.isNotEmpty) blocos.add(cidades.join(' · '));
    if (bairros.isNotEmpty) blocos.add(bairros.join(', '));
    if (blocos.isEmpty) return null;
    return blocos.join(' — ');
  }

  factory PerfilPublicoWeb.deJson(Map<String, dynamic> json) {
    final nomeBruto = (json['nome'] as String?)?.trim();
    final bioBruta = ((json['bio'] ?? json['sobre']) as String?)?.trim();
    final fotoBruta = (json['foto_url'] as String?)?.trim();
    final nivel = (json['nivel_verificacao'] as String?)?.trim();

    final cidadesLista = _listaStrings(json['cidades']);
    final cidadeUnica = (json['cidade'] as String?)?.trim();
    if (cidadesLista.isEmpty && cidadeUnica != null && cidadeUnica.isNotEmpty) {
      cidadesLista.add(cidadeUnica);
    }

    final identidadeVerificada = json['identidade_verificada'] == true;
    final verificadoPorNivel = nivel != null &&
        nivel.isNotEmpty &&
        nivel.toLowerCase() != 'nenhum' &&
        nivel.toLowerCase() != 'nao_verificado';

    return PerfilPublicoWeb(
      id: (json['id'] ?? '').toString(),
      nome: (nomeBruto != null && nomeBruto.isNotEmpty) ? nomeBruto : 'Profissional',
      fotoUrl: (fotoBruta != null && fotoBruta.isNotEmpty) ? fotoBruta : null,
      bio: (bioBruta != null && bioBruta.isNotEmpty) ? bioBruta : null,
      categorias: _listaStrings(json['categorias']),
      cidades: cidadesLista,
      bairros: _listaStrings(json['bairros']),
      notaMedia: _numero(json['nota_media']),
      totalAvaliacoes: _inteiro(json['total_avaliacoes'] ?? json['avaliacoes_total']),
      servicosConcluidos: _inteiro(json['servicos_concluidos']),
      verificado: identidadeVerificada || verificadoPorNivel,
      nivelVerificacao: (nivel != null && nivel.isNotEmpty) ? nivel : null,
      fundador: json['fundador'] == true,
      destaqueAtivo: json['destaque_ativo'] == true,
      portfolio: _listaPortfolio(json['portfolio']),
    );
  }

  static List<String> _listaStrings(Object? valor) {
    if (valor is! List) return <String>[];
    final saida = <String>[];
    for (final item in valor) {
      if (item is String && item.trim().isNotEmpty) {
        saida.add(item.trim());
      } else if (item is Map) {
        final texto = (item['nome'] ?? item['titulo'] ?? item['label'])?.toString().trim();
        if (texto != null && texto.isNotEmpty) saida.add(texto);
      }
    }
    return saida;
  }

  static List<String> _listaPortfolio(Object? valor) {
    if (valor is! List) return <String>[];
    final urls = <String>[];
    for (final item in valor) {
      if (item is String && item.trim().isNotEmpty) {
        urls.add(item.trim());
      } else if (item is Map) {
        final url = (item['url'] ?? item['foto_url'])?.toString().trim();
        if (url != null && url.isNotEmpty) urls.add(url);
      }
    }
    return urls;
  }

  static double? _numero(Object? valor) {
    if (valor is num) return valor.toDouble();
    if (valor is String) return double.tryParse(valor);
    return null;
  }

  static int _inteiro(Object? valor) {
    if (valor is int) return valor;
    if (valor is num) return valor.toInt();
    if (valor is String) return int.tryParse(valor) ?? 0;
    return 0;
  }
}

/// Cliente público (sem token) para `GET /v1/publico/profissionais/{profissional_id}`.
class RepositorioPerfilPublico {
  RepositorioPerfilPublico({
    required this.urlBase,
    http.Client? cliente,
    this.tempoLimite = const Duration(seconds: 20),
  }) : _cliente = cliente ?? http.Client();

  final String urlBase;
  final http.Client _cliente;
  final Duration tempoLimite;

  Future<PerfilPublicoWeb> carregar(String profissionalId) async {
    final base = urlBase.endsWith('/') ? urlBase.substring(0, urlBase.length - 1) : urlBase;
    final idCodificado = Uri.encodeComponent(profissionalId);
    final uri = Uri.parse('$base/v1/publico/profissionais/$idCodificado');

    http.Response resposta;
    try {
      resposta = await _cliente
          .get(uri, headers: const {'Accept': 'application/json'})
          .timeout(tempoLimite);
    } on TimeoutException {
      throw ErroTrato.semInternet;
    } on http.ClientException {
      throw ErroTrato.semInternet;
    }

    if (resposta.statusCode == 200) {
      try {
        final corpo = jsonDecode(utf8.decode(resposta.bodyBytes));
        if (corpo is Map<String, dynamic>) {
          return PerfilPublicoWeb.deJson(corpo);
        }
        throw ErroTrato.servidor;
      } on FormatException {
        throw ErroTrato.servidor;
      }
    }

    if (resposta.statusCode == 404) {
      throw const ErroTrato(TipoErro.naoEncontrado, 'Perfil não encontrado');
    }

    if (resposta.statusCode >= 500) {
      throw ErroTrato.servidor;
    }

    throw const ErroTrato(
      TipoErro.recusado,
      'Não foi possível carregar este perfil agora. Tente novamente.',
    );
  }

  void fechar() => _cliente.close();
}
