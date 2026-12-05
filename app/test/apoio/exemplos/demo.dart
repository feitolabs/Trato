// Só para testes: o app não tem modo de demonstração. Monta os repositórios e serviços de
// mentira que os testes de widget usam no lugar da API.
import 'package:trato/telas/pedidos/garantia_relato.dart';
import 'package:trato/dados/repositorios.dart';
import 'package:trato/telas/compensacoes/modelos.dart';
import 'package:trato/telas/contestacao_decisao/modelos.dart';
import 'package:trato/telas/medidas/modelos.dart';
import 'package:trato/telas/atendimento/modelos.dart';
import 'package:trato/auth/servico_auth.dart';
import 'package:trato/dados/repositorios_catalogo.dart'
    show RepositorioCatalogo;
import 'package:trato/dados/repositorios_trato.dart';
import 'package:trato/telas/lgpd/modelos.dart' show ServicoPrivacidade;
import 'package:trato/dispositivo/dispositivo.dart';
import 'package:trato/dispositivo/servicos_dispositivo.dart';
import 'package:trato/telas/fluxo/rotas.dart';
import 'package:trato/telas/mensagens/modelos.dart';
import 'package:trato/telas/profissional_mei/mei.dart' show ServicoMei;

import 'auth/servico_auth_fake.dart';
import 'dados/repositorios_catalogo_fake.dart';
import 'dados/repositorios_fake.dart';
import 'dados/servico_upload_fake.dart';
import 'dispositivo/dispositivo_fake.dart';
import 'dispositivo/permissao_fake.dart';
import 'dispositivo/servico_camera_fake.dart';
import 'dispositivo/servico_localizacao_fake.dart';
import 'telas/aditivo/aditivo_fake.dart';
import 'telas/disputa_profissional/disputa_fake.dart';
import 'telas/lgpd/servico_fake.dart';
import 'telas/mensagens/servico_fake.dart';
import 'telas/nota_material/nota_material_fake.dart';
import 'telas/perfil_publico/perfil_publico_fake.dart';
import 'telas/profissional_cadastro/cadastro_fake.dart';
import 'telas/verificacao/verificacao_fake.dart';

RepositoriosTrato repositoriosDemo({
  RepositorioPedidos? pedidos,
  RepositorioCatalogo? catalogo,
  ServicoMei? mei,
  RepositorioProfissional? profissional,
  ServicoMensagens? mensagens,
  ServicoSac? sac,
  ServicoMedidas? medidas,
  ServicoCompensacoes? compensacoes,
  ServicoContestacaoDecisao? contestacaoDecisao,
  ServicoPrivacidade? privacidade,
  RepositorioOrcamentos? orcamentos,
  RepositorioChat? chat,
  RepositorioPerfil? perfil,
  ServicoGarantiaRelato? garantiaRelato,
}) =>
    RepositoriosTrato(
      pedidos: pedidos ?? RepositorioPedidosFake(),
      orcamentos: orcamentos ?? RepositorioOrcamentosFake(),
      pagamento: RepositorioPagamentoFake(),
      chat: chat ?? RepositorioChatFake(),
      notificacoes: RepositorioNotificacoesFake(),
      perfil: perfil ?? RepositorioPerfilFake(),
      profissional: profissional ?? RepositorioProfissionalFake(),
      catalogo: catalogo ?? RepositorioCatalogoFake(),
      mei: mei,
      garantiaRelato: garantiaRelato,
      servicos: RepositorioServicosClienteFake(),
      agenda: RepositorioAgendaFake(),
      aditivo: ServicoAditivoFake(detalhe: aditivoExemplo),
      notaMaterial: ServicoNotaMaterialFake(nota: notaMaterialExemplo),
      disputaProfissional: ServicoDisputaProfissionalFake(
          disputa: disputaExemplo, retrabalho: retrabalhoExemplo),
      perfilPublico: ServicoPerfilPublicoFake(),
      cadastroProfissional: ServicoCadastroProfissionalFake(),
      verificacao: ServicoVerificacaoFake(),
      privacidade: privacidade ?? ServicoPrivacidadeFake(),
      mensagens: mensagens ?? const ServicoMensagensFake(),
      mensagensProfissional: const ServicoMensagensFake(),
      sac: sac,
      medidas: medidas,
      compensacoes: compensacoes,
      contestacaoDecisao: contestacaoDecisao,
    );

DispositivoTrato dispositivoDemo() =>
    DispositivoTrato(camera: CapturaFotoFake(), localizador: LocalizadorFake());

ServicosDispositivo servicosDispositivoFake() => ServicosDispositivo(
      camera: ServicoCameraFake(),
      localizacao: ServicoLocalizacaoFake(),
      permissao: ServicoPermissaoFake(),
      upload: ServicoUploadFake(),
    );

/// Estado inicial de cada teste: o que o `main.dart` liga em produção, ligado aos fakes.
void ligarDemoNosTestes() {
  ServicoAuthPadrao.atual = ServicoAuthFake();
  RotasTrato.repos = repositoriosDemo();
  RotasTrato.dispositivo = dispositivoDemo();
  RotasTrato.permissao = ServicoPermissaoFake();
  RotasTrato.mensagensNaoLidas.value = 0;
  RotasTrato.esquecerBloqueio();
  RotasTrato.notificacoesNaoLidas.value = 0;
}
