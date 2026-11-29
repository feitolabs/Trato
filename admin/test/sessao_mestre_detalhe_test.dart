import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:trato_admin/componentes/base.dart';
import 'package:trato_admin/nucleo/escopo.dart';
import 'package:trato_admin/telas/shell.dart';

import 'ajuda.dart';
import 'apoio/api_fake.dart';

/// Quando a sessão cai, nada pode ficar por cima do login (celular, 360 px).
const _barraDeBaixo = {'verificacao', 'disputas', 'busca', 'risco', 'dashboard'};

Finder get _mestre => find.byWidgetPredicate((w) => w is MestreDetalhe);

/// (nome da tela, seção do menu, aba dentro da seção)
const _telas = <(String, String, String?)>[
  ('Atendimento', 'atendimento', null),
  ('Cliente ausente', 'ausencias', null),
  ('Avaliações', 'avaliacoes', null),
  ('Busca de usuários', 'busca', null),
  ('Compensações', 'compensacoes', null),
  ('Regressos', 'compensacoes', 'Pedidos de volta'),
  ('Contestação de decisão', 'contestacoes', null),
  ('Disputas', 'disputas', null),
  ('Incidentes', 'incidentes', null),
  ('Pedidos LGPD', 'lgpd', null),
  ('Contestação de materiais', 'materiais', null),
  ('Medidas de conta', 'medidas', null),
  ('Retorno de conta', 'retorno_conta', null),
  ('Impedimentos de cadastro', 'retorno_conta', 'Impedimentos'),
  ('Risco e antifraude', 'risco', null),
  ('Verificação', 'verificacao', null),
];

Future<void> _irNoCelular(WidgetTester tester, String secao) async {
  if (_barraDeBaixo.contains(secao)) {
    await tester.tap(find.byKey(ValueKey('menu-$secao')));
    await tester.pumpAndSettle();
  } else {
    await tester.tap(find.byKey(const ValueKey('menu-mais')));
    await tester.pumpAndSettle();
    await tocarNoMais(tester, secao);
  }
}

Future<void> _abrirDetalhe(WidgetTester tester, String secao, String? aba) async {
  await _irNoCelular(tester, secao);
  if (aba != null) {
    final alvo = find.textContaining(aba).first;
    await tester.ensureVisible(alvo);
    await tester.tap(alvo);
    await tester.pumpAndSettle();
  }
  final item = find.descendant(of: _mestre, matching: find.byType(CartaoLista)).first;
  await tester.ensureVisible(item);
  await tester.pumpAndSettle();
  await tester.tap(item);
  await tester.pumpAndSettle();
  expect(find.byType(BackButton), findsOneWidget, reason: 'o detalhe abriu como página empilhada');
}

void _soOLogin(WidgetTester tester) {
  expect(find.text('Esqueci a senha').hitTestable(), findsOneWidget);
  expect(find.byType(BackButton), findsNothing);
  expect(find.byType(CartaoLista), findsNothing);
  expect(find.byType(CorpoModal), findsNothing);
  expect(find.byType(Dialog), findsNothing);
  expect(find.byType(BottomSheet), findsNothing);
  expect(find.byType(SnackBar), findsNothing);
  expect(Navigator.of(tester.element(find.text('Esqueci a senha'))).canPop(), isFalse);
  expect(tester.takeException(), isNull);
}

Future<void> _derrubar(WidgetTester tester) async {
  tester.element(find.byType(Scaffold).last).sessao.saiu();
  await tester.pumpAndSettle();
}

void main() {
  for (final (nome, secao, aba) in _telas) {
    testWidgets('$nome: com o detalhe aberto em 360 px, só o login fica', (tester) async {
      await abrirPainel(tester, papel: 'administrador', largura: 360, altura: 740);
      await _abrirDetalhe(tester, secao, aba);
      await _derrubar(tester);
      _soOLogin(tester);
    });
  }

  testWidgets('dado pessoal já revelado some junto com a página', (tester) async {
    await abrirPainel(tester, papel: 'administrador', largura: 360, altura: 740);
    await _abrirDetalhe(tester, 'busca', null);
    await tester.tap(find.text('Revelar dados pessoais'));
    await tester.pumpAndSettle();
    await confirmarMotivo(tester, 'Revelar');
    final revelado = [
      for (final l in tester.widgetList<Linha>(find.byType(Linha)))
        if (const ['E-mail', 'CPF', 'Telefone'].contains(l.rotulo)) l.valor,
    ];
    expect(revelado, isNotEmpty);
    expect(revelado.where((v) => v.contains('•')), isEmpty, reason: 'os dados estão revelados, sem máscara');
    await _derrubar(tester);
    _soOLogin(tester);
    for (final valor in revelado) {
      expect(find.textContaining(valor, skipOffstage: false), findsNothing, reason: valor);
    }
  });

  testWidgets('modal e aviso abertos sobre o detalhe também somem', (tester) async {
    await abrirPainel(tester, papel: 'administrador', largura: 360, altura: 740);
    await _abrirDetalhe(tester, 'busca', null);
    final contexto = tester.element(find.byType(BackButton));
    mostrarAviso(contexto, 'Aviso com dado do caso (exemplo).');
    pedirMotivo(contexto, titulo: 'Modal sem proteção própria (exemplo)');
    await tester.pumpAndSettle();
    expect(find.byType(CorpoModal), findsOneWidget);
    await _derrubar(tester);
    _soOLogin(tester);
    expect(find.textContaining('exemplo'), findsNothing);
  });

  testWidgets('folha "Mais" aberta some', (tester) async {
    await abrirPainel(tester, papel: 'administrador', largura: 360, altura: 740);
    await tester.tap(find.byKey(const ValueKey('menu-mais')));
    await tester.pumpAndSettle();
    expect(find.byType(BottomSheet), findsOneWidget);
    await _derrubar(tester);
    _soOLogin(tester);
  });

  testWidgets('queda por inatividade com o detalhe aberto mostra o login', (tester) async {
    await abrirPainel(tester, papel: 'administrador', largura: 360, altura: 740);
    await _abrirDetalhe(tester, 'disputas', null);
    await tester.pump(const Duration(minutes: kSessaoInativaMinutos, seconds: 1));
    await tester.pumpAndSettle();
    _soOLogin(tester);
  });

  testWidgets('depois de entrar de novo, o painel abre sem a página antiga', (tester) async {
    final api = ApiFake();
    await abrirPainel(tester, papel: 'administrador', api: api, largura: 360, altura: 740);
    await _abrirDetalhe(tester, 'busca', null);
    await _derrubar(tester);
    await entrar(tester, 'administrador');
    expect(find.byType(BackButton), findsNothing);
    expect(find.byKey(const ValueKey('menu-mais')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
