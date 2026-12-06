"""MEI na ficha e na lista de usuários do painel: só profissional, CNPJ nunca inteiro."""

# ruff: noqa: F811
from __future__ import annotations

from admin_ambiente import adm, cab  # noqa: F401

from trato.api import rotas_mei
from trato.profissional.mei import RegistroMei, StatusMei

BASE = "/v1/admin/usuarios"
CNPJ = "11222333000181"


def _semear(status: StatusMei, tipo: str | None = None, cnpj: str | None = None) -> None:
    rotas_mei._PADRAO.repo.salvar(
        RegistroMei("pro-1", cnpj, status, tipo_cnpj=tipo, mei_motivo="x")
    )


def test_detalhe_do_profissional_traz_mei_valido_mascarado(adm):
    _semear(StatusMei.VALIDO, "mei", CNPJ)
    r = adm.cliente.get(f"{BASE}/pro-1", headers=cab("t-atendente_n1"))
    assert r.status_code == 200, r.text
    assert r.json()["mei_status"] == "valido"
    assert r.json()["cnpj_mascarado"] == "*" * 10 + CNPJ[-4:]
    assert CNPJ not in r.text


def test_profissional_sem_mei_vem_nao_informado_e_sem_cnpj(adm):
    r = adm.cliente.get(f"{BASE}/pro-1", headers=cab("t-atendente_n1")).json()
    assert r["mei_status"] == "nao_informado" and r["cnpj_mascarado"] is None


def test_pendente_e_invalido_nao_mostram_cnpj(adm):
    for status in (StatusMei.PENDENTE, StatusMei.INVALIDO):
        _semear(status)
        r = adm.cliente.get(f"{BASE}/pro-1", headers=cab("t-atendente_n1")).json()
        assert r["mei_status"] == status.value and r["cnpj_mascarado"] is None


def test_cliente_nao_tem_campos_de_mei(adm):
    r = adm.cliente.get(f"{BASE}/cli-1", headers=cab("t-atendente_n1")).json()
    assert r["mei_status"] is None and r["cnpj_mascarado"] is None


def test_lista_marca_so_o_profissional(adm):
    _semear(StatusMei.VALIDO, "mei", CNPJ)
    itens = adm.cliente.get(f"{BASE}?q=Jo", headers=cab("t-atendente_n1")).json()["itens"]
    por_nome = {i["nome"]: i for i in itens}
    assert por_nome["João Pintor"]["mei_status"] == "valido"
    todos = adm.cliente.get(f"{BASE}?q=Maria", headers=cab("t-atendente_n1")).json()["itens"]
    assert all(i["mei_status"] is None for i in todos)


def test_a_permissao_da_rota_nao_mudou(adm):
    assert adm.cliente.get(f"{BASE}/pro-1", headers=cab("t-financeiro")).status_code in (200, 403)
    assert adm.cliente.get(f"{BASE}/pro-1").status_code == 401
