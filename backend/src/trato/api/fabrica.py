"""Fábrica do app: escolhe repositórios em memória ou Postgres por configuração.

  TRATO_PERSISTENCIA=memoria   (padrão) rotas sem repositórios (503) até alguém ligar o contexto;
                               os testes montam o contexto com `api.memoria`.
  TRATO_PERSISTENCIA=postgres  Postgres do Supabase via DATABASE_URL + auth com o JWT do Supabase.

Em modo postgres TODO o dinheiro mora no banco (C1): ledger, lançamentos e partidas, disputas,
garantias e retrabalhos, avaliações, eventos de webhook e repasses (tabelas da F3.5/F3.6). Cada
operação financeira roda numa transação única (`Contexto.transacao`). Em produção a fábrica
RECUSA subir se algum repositório de dinheiro for em memória (`exigir_dinheiro_no_banco`).
"""

from __future__ import annotations

import logging
import threading
from collections.abc import AsyncIterator, Callable
from contextlib import asynccontextmanager
from datetime import datetime
from typing import Any

from fastapi import FastAPI

from trato import __version__
from trato.api.app import instalar
from trato.api.auth import ProvedorAuth
from trato.api.contexto import Contexto, agora_utc
from trato.api.memoria import (
    DisputasEmMemoria,
    EventosWebhookEmMemoria,
    GarantiasEmMemoria,
    LedgerEmMemoria,
    RepassesEmMemoria,
)
from trato.api.memoria_app import AvaliacoesEmMemoria
from trato.api.moedas import MoedasPostgres
from trato.api.rotas_pagamento import instalar_pagamento
from trato.config import Config, obter_config
from trato.pagamentos.montagem import escolher_provedor
from trato.pagamentos.orquestrador import ServicoPagamento
from trato.persistencia.acessos import AcessosPostgres
from trato.persistencia.app_extras import VerificacoesPostgres
from trato.persistencia.auditoria import AuditoriaPostgres
from trato.persistencia.ausencias import AusenciasPostgres
from trato.persistencia.avaliacoes_moderacao import ModeracaoAvaliacoesPostgres
from trato.persistencia.bloqueios_usuario import BloqueiosUsuarioPostgres
from trato.persistencia.cancelamentos import CancelamentosPostgres
from trato.persistencia.chamados import ChamadosPostgres
from trato.persistencia.checkout_sem_codigo import CheckoutSemCodigoPostgres
from trato.persistencia.compensacoes import CompensacoesPostgres
from trato.persistencia.conexao import Banco
from trato.persistencia.config import ConfigPostgres
from trato.persistencia.conta import ContaPostgres
from trato.persistencia.contestacoes import ContestacoesPostgres
from trato.persistencia.contestacoes_decisao import ContestacoesDecisaoPostgres
from trato.persistencia.contratos import ContratosPostgres
from trato.persistencia.conversas import ConversasPostgres, NotificacoesPostgres
from trato.persistencia.denuncias import DenunciasPostgres
from trato.persistencia.dinheiro import (
    AvaliacoesPostgres,
    DisputasPostgres,
    EventosWebhookPostgres,
    GarantiasPostgres,
    RepassesPostgres,
)
from trato.persistencia.disputa_pedidos_info import DisputaPedidosInfoPostgres
from trato.persistencia.exclusividades import ExclusividadesPostgres
from trato.persistencia.execucao import ExecucaoPostgres
from trato.persistencia.fechamentos import FechamentosPostgres
from trato.persistencia.forca_maior import ForcaMaiorPostgres
from trato.persistencia.incidentes import IncidentesPostgres
from trato.persistencia.indicacoes import IndicacoesPostgres
from trato.persistencia.indisponibilidades import IndisponibilidadesPostgres
from trato.persistencia.ledger import LedgerPostgres
from trato.persistencia.lgpd import criar_repositorios_lgpd_postgres
from trato.persistencia.lgpd_titular import LgpdTitularPostgres
from trato.persistencia.materiais_contestacao import ContestacaoMaterialPostgres
from trato.persistencia.medidas import MedidasPostgres
from trato.persistencia.orcamentos import OrcamentosPostgres
from trato.persistencia.pagamentos import (
    AditivosPostgres,
    CobrancasPostgres,
    ConfigPagamentoPostgres,
    OrdensEstornoPostgres,
)
from trato.persistencia.pedido_extras import NotasMaterialPostgres, RecusasPostgres
from trato.persistencia.pedido_guardas import PedidoGuardasPostgres
from trato.persistencia.pedidos import PedidosPostgres
from trato.persistencia.reagendamentos import ReagendamentosPostgres
from trato.persistencia.recorrencias import RecorrenciasPostgres
from trato.persistencia.retorno_conta import RetornoContaPostgres
from trato.persistencia.sac import SacPostgres
from trato.persistencia.selos import SelosPostgres
from trato.persistencia.usuarios import UsuariosPostgres
from trato.profissional.ranking import RankingPostgres
from trato.seguranca.config import parametros_docs

PERSISTENCIAS = ("memoria", "postgres")

# Repositórios que guardam dinheiro (ou prova dele): nenhum pode ser em memória em produção.
_DINHEIRO_EM_MEMORIA = (
    LedgerEmMemoria,
    DisputasEmMemoria,
    GarantiasEmMemoria,
    EventosWebhookEmMemoria,
    RepassesEmMemoria,
    AvaliacoesEmMemoria,
)


def exigir_dinheiro_no_banco(contexto: Contexto) -> None:
    """Recusa subir se algum repositório de dinheiro for em memória (reiniciar perde dinheiro)."""
    for nome in ("ledger", "disputas", "garantias", "eventos_webhook", "repasses", "avaliacoes"):
        if isinstance(getattr(contexto, nome), _DINHEIRO_EM_MEMORIA):
            raise RuntimeError(f"Repositório de dinheiro em memória em produção: {nome}.")


def criar_contexto_postgres(
    banco: Banco,
    config: Config | None = None,
    *,
    agora: Callable[[], datetime] = agora_utc,
    auth: ProvedorAuth | None = None,
) -> Contexto:
    """Monta o contexto com repositórios Postgres. `auth` só é trocado em testes."""
    config = config or obter_config()
    segredo_codigos = config.trato_codigo_segredo.get_secret_value()
    if not segredo_codigos:
        raise RuntimeError("Defina TRATO_CODIGO_SEGREDO no .env (segredo dos códigos de check-in).")
    usuarios = UsuariosPostgres(banco)
    if auth is None:
        from trato.api.auth_supabase import ProvedorAuthSupabase

        jwks_url = config.supabase_jwks_url or (
            f"{config.supabase_url.rstrip('/')}/auth/v1/.well-known/jwks.json"
            if config.supabase_url
            else ""
        )
        if not (config.supabase_jwt_secret.get_secret_value() or jwks_url):
            raise RuntimeError("Defina SUPABASE_JWT_SECRET ou SUPABASE_JWKS_URL no .env.")
        auth = ProvedorAuthSupabase(
            usuarios,
            segredo_hs256=config.supabase_jwt_secret.get_secret_value,
            jwks_url=jwks_url,
            emissor=f"{config.supabase_url.rstrip('/')}/auth/v1" if config.supabase_url else "",
        )
    conversas = ConversasPostgres(banco)
    notificacoes = NotificacoesPostgres(banco)
    execucao = ExecucaoPostgres(banco)
    contexto = Contexto(
        auth=auth,
        pedidos=PedidosPostgres(banco, lambda: segredo_codigos),
        orcamentos=OrcamentosPostgres(banco),
        contratos=ContratosPostgres(banco),
        ledger=LedgerPostgres(banco),
        disputas=DisputasPostgres(banco),
        garantias=GarantiasPostgres(banco),
        eventos_webhook=EventosWebhookPostgres(banco),
        config=ConfigPostgres(banco),
        agora=agora,
        conversas=conversas,
        notificacoes=notificacoes,
        usuarios=usuarios,
        verificacoes=VerificacoesPostgres(banco),
        avaliacoes=AvaliacoesPostgres(banco),
        moedas=MoedasPostgres(banco),
        exclusividades=ExclusividadesPostgres(banco),
        reagendamentos=ReagendamentosPostgres(banco),
        denuncias=DenunciasPostgres(banco),
        indicacoes=IndicacoesPostgres(banco),
        recorrencias=RecorrenciasPostgres(banco),
        ranking=RankingPostgres(banco),
        repasses=RepassesPostgres(banco),
        contestacoes=ContestacoesPostgres(banco),
        fechamentos=FechamentosPostgres(banco),
        recusas=RecusasPostgres(banco),
        cancelamentos=CancelamentosPostgres(banco),
        ausencias=AusenciasPostgres(banco),
        bloqueios_usuario=BloqueiosUsuarioPostgres(banco),
        medidas=MedidasPostgres(banco),
        chamados=ChamadosPostgres(banco),
        sac=SacPostgres(banco),
        incidentes=IncidentesPostgres(banco),
        checkout_sem_codigo=CheckoutSemCodigoPostgres(banco),
        disputa_pedidos_info=DisputaPedidosInfoPostgres(banco),
        forca_maior=ForcaMaiorPostgres(banco),
        pedido_guardas=PedidoGuardasPostgres(banco),
        selos=SelosPostgres(banco),
        indisponibilidades=IndisponibilidadesPostgres(banco),
        materiais_contestacao=ContestacaoMaterialPostgres(banco),
        retorno_conta=RetornoContaPostgres(banco),
        lgpd_titular=LgpdTitularPostgres(banco),
        avaliacoes_moderacao=ModeracaoAvaliacoesPostgres(banco),
        compensacoes=CompensacoesPostgres(banco),
        contestacoes_decisao=ContestacoesDecisaoPostgres(banco),
        notas_material=NotasMaterialPostgres(banco, execucao),
        conta=ContaPostgres(banco),
        transacao_banco=banco.transacao,
        extras={
            "usuarios": usuarios,
            "execucao": execucao,
            "conversas": conversas,
            "notificacoes": notificacoes,
            "auditoria": AuditoriaPostgres(banco),
            "lgpd": criar_repositorios_lgpd_postgres(banco),
            "banco": banco,
            "acessos": AcessosPostgres(banco),
        },
    )
    if config.trato_ambiente.strip().lower() == "producao":
        exigir_dinheiro_no_banco(contexto)
    return contexto


def montar_servico_pagamento(banco: Banco, config: Config) -> ServicoPagamento:
    """O serviço de pagamento com tudo no Postgres e o provedor escolhido pela configuração."""
    return ServicoPagamento(
        escolher_provedor(config),
        ConfigPagamentoPostgres(banco),
        CobrancasPostgres(banco),
        AditivosPostgres(banco),
        OrdensEstornoPostgres(banco),
    )


def iniciar_agendador_embutido(
    config: Config,
    parar: threading.Event,
    montar: Callable[[], Any] | None = None,
    banco: Banco | None = None,
) -> threading.Thread | None:
    """Liga o agendador num fio do próprio processo. Se não conseguir montar, a API segue de pé
    (o erro vai para o log) em vez de não subir. Com `banco`, usa o MESMO pool da API (não abre
    outro: o pooler do Supabase tem poucas conexões)."""
    try:
        if montar is None:
            from trato.agendador.__main__ import montar as montar_padrao

            def montar() -> Any:
                return montar_padrao(banco)

        agendador, banco_agendador, intervalo = montar()
    except (Exception, SystemExit):
        logging.getLogger(__name__).exception("Agendador embutido não subiu")
        return None

    def laco() -> None:
        try:
            agendador.rodar_sempre(parar, intervalo)
        finally:
            if banco_agendador is not banco:  # o pool compartilhado quem fecha é a API
                banco_agendador.fechar()

    fio = threading.Thread(target=laco, name="agendador", daemon=True)
    fio.start()
    return fio


def criar_app_da_config(config: Config | None = None) -> FastAPI:
    """O app de produção/desenvolvimento, conforme `TRATO_PERSISTENCIA`."""
    config = config or obter_config()
    modo = config.trato_persistencia.strip().lower()
    if modo not in PERSISTENCIAS:
        raise RuntimeError(f"TRATO_PERSISTENCIA inválido: {modo!r} (use memoria ou postgres).")
    if modo == "memoria":
        return instalar(
            FastAPI(
                title="Trato API", version=__version__, **parametros_docs(config.trato_ambiente)
            )
        )

    dsn = config.database_url.get_secret_value()
    if not dsn:
        raise RuntimeError("Defina DATABASE_URL no .env para usar TRATO_PERSISTENCIA=postgres.")
    banco = Banco(
        dsn,
        papel=config.trato_banco_papel,
        tamanho_min=config.trato_banco_pool_min,
        tamanho_max=config.trato_banco_pool_max,
        abrir=False,
    )

    @asynccontextmanager
    async def ciclo(_: FastAPI) -> AsyncIterator[None]:
        banco.abrir()
        parar = threading.Event()
        fio = (
            iniciar_agendador_embutido(config, parar, banco=banco)
            if config.trato_agendador_embutido
            else None
        )
        try:
            yield
        finally:
            parar.set()
            if fio is not None:
                fio.join(timeout=10)
            banco.fechar()

    app = FastAPI(
        title="Trato API",
        version=__version__,
        lifespan=ciclo,
        **parametros_docs(config.trato_ambiente),
    )
    contexto = criar_contexto_postgres(banco, config)
    instalar(app, contexto)
    return instalar_pagamento(app, contexto, montar_servico_pagamento(banco, config))
