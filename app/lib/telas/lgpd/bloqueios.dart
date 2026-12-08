import 'package:flutter/material.dart';

import '../../componentes/componentes.dart';
import '../../dados/erros.dart';
import '../../tema/tema.dart';
import '../comuns/estados.dart';
import '../comuns/formato_aparelho.dart' show diaMesDoAparelho;

/// Mensagem neutra ao receber 403 de bloqueio em envio (chat, orçamento ou convite).
const textoErroBloqueio403 = 'Não é possível enviar para esta pessoa.';

/// Mensagem quando o servidor devolve 503 (recurso ainda não ativo no ambiente).
const textoBloqueioIndisponivel = 'O bloqueio de usuários está indisponível no momento.';

/// Registro retornado por `GET /v1/bloqueios` e `POST /v1/bloqueios`.
class PessoaBloqueada {
  const PessoaBloqueada({
    required this.usuarioId,
    required this.nome,
    required this.criadoEm,
  });

  final String usuarioId;
  final String nome;
  final DateTime criadoEm;
}

/// Porta entre as telas e as rotas `/v1/bloqueios*`. O app não decide regra; o servidor decide.
abstract interface class ServicoBloqueio {
  Future<List<PessoaBloqueada>> listar();
  Future<PessoaBloqueada> bloquear(String usuarioId, {String? motivo});
  Future<void> desbloquear(String usuarioId);
}

/// Diálogo de confirmação antes de bloquear alguém, explicando que não cancela serviços contratados.
Future<bool?> confirmarBloqueio(BuildContext context, {String? nome}) {
  final limpo = (nome ?? '').trim();
  return showDialog<bool>(
    context: context,
    builder: (c) => AlertDialog(
      title: Text(limpo.isNotEmpty ? 'Bloquear $limpo?' : 'Bloquear esta pessoa?'),
      content: const Text(
        'Vocês não poderão mais trocar mensagens nem enviar novos orçamentos ou convites. '
        'Serviços já contratados não são cancelados e seguem normalmente.',
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancelar')),
        TextButton(onPressed: () => Navigator.pop(c, true), child: const Text('Bloquear')),
      ],
    ),
  );
}

/// Lista de pessoas bloqueadas em Privacidade, com opção de desbloquear.
class PessoasBloqueadasTela extends StatefulWidget {
  const PessoasBloqueadasTela({super.key, required this.servico});

  final ServicoBloqueio servico;

  @override
  State<PessoasBloqueadasTela> createState() => _PessoasBloqueadasTelaState();
}

class _PessoasBloqueadasTelaState extends State<PessoasBloqueadasTela> {
  List<PessoaBloqueada>? _itens;
  bool _carregando = true;
  bool _indisponivel = false;
  String? _erro;
  final Set<String> _desbloqueando = {};
  final Map<String, String> _erroItem = {};

  @override
  void initState() {
    super.initState();
    _carregar();
  }

  Future<void> _carregar() async {
    setState(() {
      _carregando = true;
      _indisponivel = false;
      _erro = null;
    });
    try {
      final lista = await widget.servico.listar();
      if (!mounted) return;
      setState(() {
        _itens = lista;
        _carregando = false;
      });
    } on ErroTrato catch (e) {
      if (!mounted) return;
      setState(() {
        _carregando = false;
        if (e.codigoHttp == 503) {
          _indisponivel = true;
        } else {
          _erro = e.mensagem;
        }
      });
    } on Object {
      if (!mounted) return;
      setState(() {
        _carregando = false;
        _erro = 'Não foi possível carregar as pessoas bloqueadas.';
      });
    }
  }

  Future<void> _desbloquear(PessoaBloqueada pessoa) async {
    if (_desbloqueando.contains(pessoa.usuarioId)) return;
    setState(() {
      _desbloqueando.add(pessoa.usuarioId);
      _erroItem.remove(pessoa.usuarioId);
    });
    try {
      await widget.servico.desbloquear(pessoa.usuarioId);
      if (!mounted) return;
      setState(() {
        _desbloqueando.remove(pessoa.usuarioId);
        _itens = [
          for (final item in _itens ?? const <PessoaBloqueada>[])
            if (item.usuarioId != pessoa.usuarioId) item,
        ];
      });
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text('${pessoa.nome} foi desbloqueado(a).')));
    } on ErroTrato catch (e) {
      if (!mounted) return;
      setState(() {
        _desbloqueando.remove(pessoa.usuarioId);
        _erroItem[pessoa.usuarioId] = e.codigoHttp == 503 ? textoBloqueioIndisponivel : e.mensagem;
      });
    } on Object {
      if (!mounted) return;
      setState(() {
        _desbloqueando.remove(pessoa.usuarioId);
        _erroItem[pessoa.usuarioId] = 'Não foi possível desbloquear agora. Tente de novo.';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.cores;
    final Widget corpo;
    if (_carregando) {
      corpo = const Center(child: CircularProgressIndicator());
    } else if (_indisponivel) {
      corpo = Center(
        child: Padding(
          padding: const EdgeInsets.all(EspacosTrato.x5),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.block_outlined, size: 40, color: c.textoSecundario),
              const SizedBox(height: EspacosTrato.x3),
              Text(
                textoBloqueioIndisponivel,
                key: const ValueKey('bloqueio-indisponivel'),
                textAlign: TextAlign.center,
                style: TipografiaTrato.corpo,
              ),
              const SizedBox(height: EspacosTrato.x4),
              BotaoSecundario(texto: 'Tentar de novo', aoTocar: _carregar),
            ],
          ),
        ),
      );
    } else if (_erro != null) {
      corpo = Center(
        child: Padding(
          padding: const EdgeInsets.all(EspacosTrato.x5),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(_erro!, textAlign: TextAlign.center, style: TipografiaTrato.corpo),
              const SizedBox(height: EspacosTrato.x4),
              BotaoSecundario(texto: 'Tentar de novo', aoTocar: _carregar),
            ],
          ),
        ),
      );
    } else if ((_itens ?? const []).isEmpty) {
      corpo = Center(
        child: Padding(
          padding: const EdgeInsets.all(EspacosTrato.x5),
          child: Text(
            'Você não bloqueou ninguém.',
            key: const ValueKey('bloqueio-vazio'),
            textAlign: TextAlign.center,
            style: TipografiaTrato.corpo.copyWith(color: c.textoSecundario),
          ),
        ),
      );
    } else {
      final itens = _itens!;
      corpo = RefreshIndicator(
        onRefresh: _carregar,
        child: ListView.separated(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.only(bottom: EspacosTrato.x6),
          itemCount: itens.length,
          separatorBuilder: (_, __) => const SizedBox(height: EspacosTrato.x3),
          itemBuilder: (context, i) {
            final pessoa = itens[i];
            final ocupada = _desbloqueando.contains(pessoa.usuarioId);
            final erro = _erroItem[pessoa.usuarioId];
            return CartaoTrato(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(pessoa.nome, style: TipografiaTrato.tituloCartao),
                            const SizedBox(height: EspacosTrato.x1),
                            Text(
                              'Bloqueado em ${diaMesDoAparelho(pessoa.criadoEm)}',
                              style: TipografiaTrato.legenda.copyWith(color: c.textoSecundario),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: EspacosTrato.x2),
                      BotaoLink(
                        key: ValueKey('desbloquear-${pessoa.usuarioId}'),
                        texto: ocupada ? 'Desbloqueando...' : 'Desbloquear',
                        aoTocar: ocupada ? null : () => _desbloquear(pessoa),
                      ),
                    ],
                  ),
                  if (erro != null) ...[
                    const SizedBox(height: EspacosTrato.x2),
                    Text(
                      erro,
                      style: TipografiaTrato.corpoPequeno.copyWith(color: c.vermelhoTexto),
                    ),
                  ],
                ],
              ),
            );
          },
        ),
      );
    }
    return MolduraTelaComum(titulo: 'Pessoas bloqueadas', child: corpo);
  }
}
