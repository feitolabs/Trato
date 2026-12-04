"""BE-MEI-30D (Termos 23.2): o bloqueio por MEI só começa 30 dias depois do aviso."""

# ruff: noqa: F811 - o parâmetro com nome da fixture importada é do pytest

from __future__ import annotations

from datetime import UTC, date, datetime, timedelta

import pytest
from conftest import PROFISSIONAL, cab
from test_avisos_previos import dia, enviar, preparar
from test_mei_profissional import ORCAMENTO

from trato.pedidos.estados import Estado
from trato.profissional.mei import ConfigMei, ServicoMei, obter_config_mei

AVISO = date(2026, 12, 10)
INICIO = date(2027, 1, 9)


def servico(agora: datetime, **cfg) -> ServicoMei:
    cfg.setdefault("aviso_em", AVISO)
    return ServicoMei(config=ConfigMei(**cfg), agora=lambda: agora)


@pytest.mark.parametrize(
    ("agora", "livre"),
    [
        (datetime(2027, 1, 9, 2, 59, 59, tzinfo=UTC), True),  # 08/01 23:59:59 em Brasília
        (datetime(2027, 1, 9, 3, 0, tzinfo=UTC), False),  # 09/01 00:00 em Brasília
        (datetime(2026, 12, 10, 12, 0, tzinfo=UTC), True),
        (datetime(2027, 2, 1, 12, 0, tzinfo=UTC), False),
    ],
)
def test_borda_no_fuso_de_brasilia(agora, livre):
    assert servico(agora).liberado("pro-1") is livre


def test_sem_data_ou_desligado_nunca_bloqueia_e_o_prazo_nao_encurta():
    muito_depois = datetime(2030, 1, 1, tzinfo=UTC)
    assert servico(muito_depois, aviso_em=None).liberado("pro-1")
    assert servico(muito_depois, obrigatorio=False).liberado("pro-1")
    assert ConfigMei(aviso_em=AVISO, prazo_aviso_dias=1).bloqueio_a_partir_de() == INICIO
    assert ConfigMei(aviso_em=AVISO, prazo_aviso_dias=45).bloqueio_a_partir_de() == date(
        2027, 1, 24
    )


@pytest.mark.parametrize(
    ("valor", "esperado"), [("", None), ("10/12/2026", None), ("2026-12-10", AVISO)]
)
def test_data_do_aviso_vem_do_ambiente(monkeypatch, valor, esperado):
    monkeypatch.setenv("TRATO_MEI_AVISO_EM", valor)
    assert obter_config_mei().aviso_em == esperado


def test_status_informa_a_data_antes_de_comecar_e_o_orcamento_passa(amb):
    amb.semear_pedido(Estado.ABERTO, profissional_id=None, orcamento_id=None)
    amb.cliente.app.state.servico_mei = servico(datetime(2026, 12, 20, tzinfo=UTC))
    r = amb.cliente.get("/v1/profissional/mei", headers=cab("t-prof")).json()
    assert r["bloqueio_a_partir_de"] == INICIO.isoformat() and r["bloqueio_ativo"] is False
    assert r["pode_orcar_e_receber"] is True and r["mei_status"] == "nao_informado"
    r = amb.cliente.post("/v1/pedidos/ped-1/orcamentos", json=ORCAMENTO, headers=cab("t-prof"))
    assert r.status_code == 201, r.text


def test_aviso_do_mei_vai_so_a_profissionais_com_app_e_email_e_a_data_confere(amb):
    preparar(amb)
    amb.contexto.usuarios.profissionais.add(PROFISSIONAL.id)  # o cliente fica sem cadastro
    corpo = {
        "tipo": "mei",
        "referencia": "mei-2026",
        "vigencia": dia(amb, 30),
        "resumo": "Só MEI ativo poderá enviar orçamentos.",
        "motivo": "Cláusulas 4.6 e 19.1 dos Termos.",
        "link": "https://exemplo.com/termos",
    }
    hoje = date.fromisoformat(dia(amb, 0))
    amb.cliente.app.state.servico_mei = ServicoMei(
        config=ConfigMei(aviso_em=hoje + timedelta(days=5))
    )
    assert enviar(amb, corpo).status_code == 422  # data diferente da do bloqueio
    amb.cliente.app.state.servico_mei = ServicoMei(config=ConfigMei(aviso_em=hoje))
    r = enviar(amb, corpo)
    assert r.status_code == 200, r.text
    profissionais = [
        i
        for i in amb.contexto.usuarios.ids_para_aviso(None, 500)
        if amb.contexto.usuarios.status_perfil_profissional(i) is not None
    ]
    assert profissionais == [PROFISSIONAL.id]
    assert r.json()["destinatarios"] == 1
    assert enviar(amb, corpo).json()["avisos_novos"] == 0
    assert enviar(amb, {**corpo, "vigencia": dia(amb, 29)}).status_code == 422
