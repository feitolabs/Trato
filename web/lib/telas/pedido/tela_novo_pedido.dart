import 'package:flutter/material.dart';

import '../../dados/catalogo.dart';
import '../../dados/erros.dart';
import '../../tema/tema.dart';
import 'aviso_registro.dart';

/// Novo pedido: categoria -> serviço -> subcategorias (ao menos 1 quando houver) e o local.
/// Pedido novo é presencial (Termos 3.7). Quem valida os dados é o backend.
class TelaNovoPedido extends StatefulWidget {
  const TelaNovoPedido({super.key, required this.catalogo, required this.grupos});

  final RepositorioCatalogo catalogo;
  final List<GrupoCatalogo> grupos;

  @override
  State<TelaNovoPedido> createState() => _TelaNovoPedidoState();
}

class _TelaNovoPedidoState extends State<TelaNovoPedido> {
  final _formulario = GlobalKey<FormState>();
  final _descricao = TextEditingController();
  final _logradouro = TextEditingController();
  final _numero = TextEditingController();
  final _complemento = TextEditingController();
  final _bairro = TextEditingController();
  final _cep = TextEditingController();
  // A mesma chave em todas as tentativas desta tela: reenviar não duplica o pedido.
  final _chave = 'pedido-web-${DateTime.now().microsecondsSinceEpoch}';

  GrupoCatalogo? _grupo;
  ServicoCatalogo? _servico;
  final _itens = <String>{};
  final _respostas = <String, Object>{};
  var _perguntas = const <PerguntaPedido>[];
  var _cidades = const <CidadeOpcao>[];
  String? _cidadeId;
  String? _erro;
  var _ocupado = false;

  @override
  void dispose() {
    for (final c in [_descricao, _logradouro, _numero, _complemento, _bairro, _cep]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _escolherServico(ServicoCatalogo servico) async {
    setState(() {
      _servico = servico;
      _itens.clear();
      _respostas.clear();
      _perguntas = const [];
      _erro = null;
      _ocupado = true;
    });
    try {
      final cidades = await widget.catalogo.cidades();
      final perguntas = await widget.catalogo.perguntas(servico.id);
      if (!mounted || _servico != servico) return;
      setState(() {
        _cidades = cidades;
        _perguntas = perguntas;
        _ocupado = false;
      });
    } on ErroTrato catch (e) {
      if (!mounted || _servico != servico) return;
      setState(() {
        _servico = null;
        _erro = e.mensagem;
        _ocupado = false;
      });
    }
  }

  Future<void> _enviar() async {
    final servico = _servico!;
    if (!_formulario.currentState!.validate()) return;
    if (servico.itens.isNotEmpty && _itens.isEmpty) {
      setState(() => _erro = 'Escolha ao menos uma subcategoria.');
      return;
    }
    setState(() {
      _erro = null;
      _ocupado = true;
    });
    final nomes = [for (final i in servico.itens) if (_itens.contains(i.id)) i.nome];
    final complemento = _complemento.text.trim();
    try {
      await widget.catalogo.criarPedido({
        'categoria_id': servico.id,
        if (_itens.isNotEmpty) 'item_ids': _itens.toList(),
        'cidade_id': _cidadeId,
        'modalidade': 'presencial',
        'titulo': nomes.isEmpty ? servico.nome : '${servico.nome}: ${nomes.join(', ')}',
        'descricao': _descricao.text.trim(),
        'bairro': _bairro.text.trim(),
        'endereco': {
          'logradouro': _logradouro.text.trim(),
          'numero': _numero.text.trim(),
          if (complemento.isNotEmpty) 'complemento': complemento,
          'bairro': _bairro.text.trim(),
          'cep': _cep.text.trim(),
        },
        'respostas': [
          for (final e in _respostas.entries) {'pergunta_id': e.key, 'resposta': e.value},
        ],
      }, chave: _chave);
      if (mounted) Navigator.of(context).pop(true);
    } on ErroTrato catch (e) {
      if (!mounted) return;
      setState(() {
        _erro = e.mensagem;
        _ocupado = false;
      });
    }
  }

  Widget _campo(TextEditingController c, String rotulo, {bool obrigatorio = true, int linhas = 1}) =>
      Padding(
        padding: const EdgeInsets.only(top: EspacosTrato.x3),
        child: TextFormField(
          controller: c,
          maxLines: linhas,
          decoration: InputDecoration(labelText: rotulo),
          validator: (v) =>
              obrigatorio && (v ?? '').trim().isEmpty ? 'Preencha este campo.' : null,
        ),
      );

  Widget _pergunta(PerguntaPedido p) {
    final rotulo = p.obrigatoria ? '${p.texto} *' : p.texto;
    final opcoes = p.tipo == 'sim_nao' ? const ['Sim', 'Não'] : p.opcoes;
    if (opcoes.isEmpty) {
      return TextFormField(
        key: ValueKey(p.id),
        decoration: InputDecoration(labelText: rotulo),
        keyboardType: p.tipo == 'numero' ? TextInputType.number : null,
        onChanged: (v) {
          if (v.trim().isEmpty) {
            _respostas.remove(p.id);
          } else {
            _respostas[p.id] = v.trim();
          }
        },
      );
    }
    final multipla = p.tipo == 'multipla';
    final atual = _respostas[p.id];
    final marcadas = atual is List<String> ? atual : const <String>[];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(rotulo, style: TipografiaTrato.corpoForte),
        Wrap(
          spacing: EspacosTrato.x2,
          children: [
            for (final o in opcoes)
              FilterChip(
                label: Text(o),
                selected: multipla ? marcadas.contains(o) : atual == o,
                onSelected: (sim) => setState(() {
                  if (multipla) {
                    final novas = <String>[
                      for (final x in marcadas)
                        if (x != o) x,
                      if (sim) o,
                    ];
                    if (novas.isEmpty) {
                      _respostas.remove(p.id);
                    } else {
                      _respostas[p.id] = novas;
                    }
                  } else if (sim) {
                    _respostas[p.id] = o;
                  } else {
                    _respostas.remove(p.id);
                  }
                }),
              ),
          ],
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final grupo = _grupo;
    final servico = _servico;
    final regulado = servico != null &&
        (servico.exigeRegistro ||
            servico.itens.any((i) => i.exigeRegistro && _itens.contains(i.id)));
    return Scaffold(
      backgroundColor: CoresTrato.creme,
      appBar: AppBar(title: const Text('Novo pedido')),
      body: ConteudoResponsivo(
        child: SingleChildScrollView(
          padding: const EdgeInsets.symmetric(vertical: EspacosTrato.x4),
          child: Form(
            key: _formulario,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Categoria', style: TipografiaTrato.tituloCartao),
                Wrap(
                  spacing: EspacosTrato.x2,
                  runSpacing: EspacosTrato.x2,
                  children: [
                    for (final g in widget.grupos)
                      ChoiceChip(
                        label: Text(g.nome),
                        selected: grupo == g,
                        onSelected: (_) => setState(() {
                          _grupo = g;
                          _servico = null;
                          _itens.clear();
                          _erro = null;
                          _ocupado = false;
                        }),
                      ),
                  ],
                ),
                if (grupo != null) ...[
                  const SizedBox(height: EspacosTrato.x4),
                  Text('Serviço', style: TipografiaTrato.tituloCartao),
                  Wrap(
                    spacing: EspacosTrato.x2,
                    runSpacing: EspacosTrato.x2,
                    children: [
                      // Só presencial: pedido remoto novo é recusado pelo backend.
                      for (final s in grupo.servicos.where((s) => s.presencial))
                        ChoiceChip(
                          label: Text(s.nome),
                          selected: servico == s,
                          onSelected: (_) => _escolherServico(s),
                        ),
                    ],
                  ),
                ],
                if (servico != null && servico.itens.isNotEmpty) ...[
                  const SizedBox(height: EspacosTrato.x4),
                  Text('Subcategorias (ao menos uma)', style: TipografiaTrato.tituloCartao),
                  Wrap(
                    spacing: EspacosTrato.x2,
                    runSpacing: EspacosTrato.x2,
                    children: [
                      for (final i in servico.itens)
                        FilterChip(
                          label: Text(i.nome),
                          selected: _itens.contains(i.id),
                          onSelected: (sim) => setState(() {
                            _erro = null;
                            sim ? _itens.add(i.id) : _itens.remove(i.id);
                          }),
                        ),
                    ],
                  ),
                ],
                if (regulado) const AvisoRegistro(),
                if (servico != null && !_ocupado) ...[
                  for (final p in _perguntas)
                    Padding(
                      padding: const EdgeInsets.only(top: EspacosTrato.x3),
                      child: _pergunta(p),
                    ),
                  _campo(_descricao, 'Descreva o serviço', linhas: 4),
                  const SizedBox(height: EspacosTrato.x3),
                  DropdownButtonFormField<String>(
                    initialValue: _cidadeId,
                    isExpanded: true,
                    decoration: const InputDecoration(labelText: 'Cidade'),
                    items: [
                      for (final c in _cidades)
                        DropdownMenuItem(value: c.id, child: Text(c.rotulo)),
                    ],
                    onChanged: (v) => _cidadeId = v,
                    validator: (v) => v == null ? 'Escolha a cidade.' : null,
                  ),
                  _campo(_logradouro, 'Rua'),
                  _campo(_numero, 'Número'),
                  _campo(_complemento, 'Complemento (opcional)', obrigatorio: false),
                  _campo(_bairro, 'Bairro'),
                  _campo(_cep, 'CEP'),
                  const SizedBox(height: EspacosTrato.x2),
                  Text(
                    'O endereço completo só aparece para o profissional contratado.',
                    style: TipografiaTrato.corpoPequeno,
                  ),
                ],
                if (_erro != null)
                  Padding(
                    padding: const EdgeInsets.only(top: EspacosTrato.x3),
                    child: Text(
                      _erro!,
                      style: TipografiaTrato.corpo.copyWith(color: CoresTrato.vermelhoTexto),
                    ),
                  ),
                const SizedBox(height: EspacosTrato.x4),
                if (_ocupado)
                  const Center(child: CircularProgressIndicator())
                else if (servico != null)
                  FilledButton(onPressed: _enviar, child: const Text('Enviar pedido')),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
