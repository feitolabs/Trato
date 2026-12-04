// APP-219-PERFIL: o servidor recusa o envio da mesma imagem de perfil removida (409).
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:trato/dados/erros.dart';
import 'package:trato/telas/fluxo/rotas.dart';
import 'package:trato/tema/tema.dart';

import 'apoio/exemplos/dados/repositorios_fake.dart';
import 'apoio/exemplos/demo.dart';
import 'apoio/fontes.dart';

const _recusa = 'Esta foto foi removida e não pode voltar.';

class _Perfil extends RepositorioPerfilFake {
  _Perfil(this.erro);
  final ErroTrato erro;

  @override
  Future<void> enviarFoto(String caminhoLocal) async => throw erro;
}

void main() {
  setUpAll(carregarFontesTrato);

  for (final (nome, erro, recusada) in [
    ('409', const ErroTrato(TipoErro.recusado, _recusa, codigoHttp: 409), true),
    ('sem internet', ErroTrato.semInternet, false),
  ]) {
    testWidgets('foto de perfil, $nome', (t) async {
      ligarDemoNosTestes();
      RotasTrato.repos = repositoriosDemo(perfil: _Perfil(erro));
      late BuildContext ctx;
      await t.pumpWidget(MaterialApp(
        theme: TemaTrato.claro,
        home: Scaffold(body: Builder(builder: (c) {
          ctx = c;
          return const SizedBox();
        })),
      ));
      final foto =
          await t.runAsync(() => RotasTrato.fotografarPerfilParaTeste(ctx));
      await t.pump();
      expect(foto, recusada ? isNull : isNotNull);
      expect(find.text(_recusa), recusada ? findsOneWidget : findsNothing);
    });
  }
}
