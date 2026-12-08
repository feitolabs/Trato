import 'package:flutter/material.dart';

import '../../dados/catalogo.dart';
import '../../dados/erros.dart';
import '../../tema/tema.dart';
import 'aviso_registro.dart';

const avisoCategoriasTravadas =
    'Suas categorias estão vinculadas à sua verificação (aprovada ou em análise) e não podem '
    'ser alteradas.';

/// "Minhas categorias": o profissional marca a categoria inteira (`grupo_ids`).
/// Sem catálogo em níveis no servidor, não mostra nada.
class CategoriasProfissional extends StatefulWidget {
  const CategoriasProfissional({super.key, required this.repositorio});

  final RepositorioCatalogo repositorio;

  @override
  State<CategoriasProfissional> createState() => _CategoriasProfissionalState();
}

class _CategoriasProfissionalState extends State<CategoriasProfissional> {
  var _grupos = const <GrupoCatalogo>[];
  var _marcados = <String>{};
  var _salvos = <String>{};
  var _travado = false;
  var _salvando = false;
  String? _mensagem;

  @override
  void initState() {
    super.initState();
    _carregar();
  }

  Future<void> _carregar() async {
    final grupos = await widget.repositorio.grupos();
    if (grupos.isEmpty) return;
    try {
      final escolha = await widget.repositorio.escolhaDoProfissional();
      if (!mounted) return;
      setState(() {
        _grupos = grupos;
        _marcados = escolha.marcados(grupos);
        _salvos = {..._marcados};
        _travado = escolha.aprovado;
      });
    } on ErroTrato {
      // Sem saber o que já está marcado, não mostra: salvar por cima apagaria a escolha.
    }
  }

  Future<void> _salvar() async {
    setState(() {
      _salvando = true;
      _mensagem = null;
    });
    String? mensagem;
    var travado = false;
    try {
      await widget.repositorio.salvarGrupos(_marcados);
      _salvos = {..._marcados};
      mensagem = 'Categorias salvas.';
    } on ErroTrato catch (e) {
      // 409: em verificação. Explica, volta ao que está gravado e trava a escolha.
      travado = e.codigoHttp == 409;
      if (!travado) mensagem = e.mensagem;
    }
    if (!mounted) return;
    setState(() {
      _salvando = false;
      _mensagem = mensagem;
      if (travado) {
        _travado = true;
        _marcados = {..._salvos};
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    if (_grupos.isEmpty) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SizedBox(height: EspacosTrato.x5),
        Text('Minhas categorias', style: TipografiaTrato.titulo.copyWith(color: CoresTrato.petroleo)),
        Text(
          'Você recebe os pedidos de todos os serviços da categoria e aceita ou não cada um.',
          style: TipografiaTrato.corpoPequeno,
        ),
        const SizedBox(height: EspacosTrato.x2),
        Wrap(
          spacing: EspacosTrato.x2,
          runSpacing: EspacosTrato.x2,
          children: [
            for (final g in _grupos)
              FilterChip(
                label: Text(g.nome),
                selected: _marcados.contains(g.id),
                onSelected: _travado
                    ? null
                    : (sim) => setState(() {
                          _mensagem = null;
                          sim ? _marcados.add(g.id) : _marcados.remove(g.id);
                        }),
              ),
          ],
        ),
        if (_grupos.any((g) => _marcados.contains(g.id) && g.exigeRegistro))
          const AvisoRegistro(),
        const SizedBox(height: EspacosTrato.x3),
        if (_travado)
          Text(avisoCategoriasTravadas, style: TipografiaTrato.corpoPequeno)
        else
          FilledButton(
            onPressed: _salvando || _marcados.isEmpty ? null : _salvar,
            child: const Text('Salvar categorias'),
          ),
        if (_mensagem != null) Text(_mensagem!, style: TipografiaTrato.corpoPequeno),
      ],
    );
  }
}
