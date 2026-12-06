"""MEI obrigatório no cadastro do profissional e antes da aprovação (Receita sempre simulada)."""

# ruff: noqa: F811
from __future__ import annotations

import pytest
from admin_ambiente import adm  # noqa: F401
from conftest import cab
from test_profissional_upload import e2  # noqa: F401

from trato.api import rotas_mei
from trato.api.admin.repositorios import FiltroAuditoria
from trato.profissional.mei import RegistroMei, StatusMei

CNPJ_OK = "11222333000181"
BASE = {"categorias": ["cat-pintura"], "regioes": [{"cidade_id": "cid-bh"}]}
URL = "/v1/admin/verificacoes/ver-1"
APROVAR = {"aprovar": True, "motivo": "Tudo conferido"}


def _semear(status: StatusMei, tipo: str | None = None, cnpj: str | None = None) -> None:
    rotas_mei._PADRAO.repo.salvar(
        RegistroMei("pro-1", cnpj=cnpj, mei_status=status, tipo_cnpj=tipo, mei_motivo="x")
    )


# --- cadastro ----------------------------------------------------------------------------------


def test_cadastro_sem_cnpj_e_422(e2):
    assert e2.post("/v1/profissional/cadastro", "t-prof", BASE).status_code == 422


@pytest.mark.parametrize("cnpj", ["11222333000182", "123", "00000000000000", "abc"])
def test_cadastro_com_cnpj_invalido_e_422(e2, cnpj):
    r = e2.post("/v1/profissional/cadastro", "t-prof", {**BASE, "cnpj": cnpj})
    assert r.status_code == 422, r.text
    assert e2.get("/v1/profissional/perfil").status_code == 404  # nada foi criado


def test_cadastro_com_cnpj_valido_nasce_em_analise_e_valida_o_mei(e2):
    r = e2.post("/v1/profissional/cadastro", "t-prof", {**BASE, "cnpj": "11.222.333/0001-81"})
    assert r.status_code == 201, r.text
    assert r.json()["status"] == "em_analise" and r.json()["mei_status"] == "valido"
    assert CNPJ_OK not in r.text


def test_cadastro_com_receita_fora_do_ar_fica_pendente_sem_bloquear(e2, monkeypatch):
    def cai(_url):
        raise OSError("sem rede")

    monkeypatch.setattr(rotas_mei._PADRAO.consulta, "_buscador", cai)
    r = e2.post("/v1/profissional/cadastro", "t-prof", {**BASE, "cnpj": CNPJ_OK})
    assert r.status_code == 201, r.text
    assert r.json()["status"] == "em_analise" and r.json()["mei_status"] == "pendente"


def test_cadastro_com_cnpj_que_nao_e_mei_nao_bloqueia_o_cadastro(e2, monkeypatch):
    nao_mei = {"descricao_situacao_cadastral": "ATIVA", "opcao_pelo_mei": False}
    monkeypatch.setattr(rotas_mei._PADRAO.consulta, "_buscador", lambda _u: (200, nao_mei))
    r = e2.post("/v1/profissional/cadastro", "t-prof", {**BASE, "cnpj": CNPJ_OK})
    assert r.status_code == 201 and r.json()["mei_status"] == "invalido"


# --- aprovação ---------------------------------------------------------------------------------


@pytest.mark.parametrize(
    ("status", "tipo"),
    [
        (StatusMei.NAO_INFORMADO, None),
        (StatusMei.PENDENTE, None),
        (StatusMei.INVALIDO, None),
        (StatusMei.VALIDO, "outro"),
    ],
)
def test_aprovar_sem_mei_valido_e_409_mei_obrigatorio_e_nada_muda(adm, status, tipo):
    _semear(status, tipo, CNPJ_OK if status is StatusMei.VALIDO else None)
    r = adm.cliente.post(f"{URL}/decisao", json=APROVAR, headers=cab("t-cadastro"))
    assert r.status_code == 409 and r.json()["codigo"] == "mei_obrigatorio", r.text
    assert r.json()["detail"]
    assert adm.admin.verificacoes.obter("ver-1").status == "enviada"
    registros, _ = adm.admin.auditoria.listar(FiltroAuditoria(acao="verificacao."), 10, 0)
    assert not registros


def test_aprovar_sem_nenhum_registro_de_mei_e_409(adm):
    r = adm.cliente.post(f"{URL}/decisao", json=APROVAR, headers=cab("t-cadastro"))
    assert r.status_code == 409 and r.json()["codigo"] == "mei_obrigatorio"


def test_aprovar_com_mei_valido_aprova(adm):
    _semear(StatusMei.VALIDO, "mei", CNPJ_OK)
    r = adm.cliente.post(f"{URL}/decisao", json=APROVAR, headers=cab("t-cadastro"))
    assert r.status_code == 200, r.text
    assert r.json()["status"] == "aprovada" and r.json()["mei_status"] == "valido"


def test_recusar_continua_livre_sem_mei(adm):
    recusa = {"aprovar": False, "motivo": "Selfie ilegível"}
    r = adm.cliente.post(f"{URL}/decisao", json=recusa, headers=cab("t-cadastro"))
    assert r.status_code == 200 and r.json()["status"] == "recusada"


def test_quem_ja_esta_aprovado_nao_e_afetado(adm):
    adm.contexto.usuarios.profissionais.add("pro-1")  # já é profissional
    adm.contexto.usuarios.status_perfis["pro-1"] = "aprovado"
    r = adm.cliente.post(f"{URL}/decisao", json=APROVAR, headers=cab("t-cadastro"))
    assert r.status_code == 200, r.text


# --- detalhe -----------------------------------------------------------------------------------


def test_detalhe_e_fila_mostram_mei_status_e_so_os_4_ultimos_digitos(adm):
    for chamada in (f"{URL}", "/v1/admin/verificacoes"):
        r = adm.cliente.get(chamada, headers=cab("t-cadastro"))
        corpo = r.json() if chamada == URL else r.json()["itens"][0]
        assert corpo["mei_status"] == "nao_informado" and corpo["cnpj_mascarado"] is None
    _semear(StatusMei.VALIDO, "mei", CNPJ_OK)
    r = adm.cliente.get(URL, headers=cab("t-cadastro"))
    assert r.json()["mei_status"] == "valido"
    assert r.json()["cnpj_mascarado"] == "*" * 10 + CNPJ_OK[-4:]
    assert CNPJ_OK not in r.text


# --- limite de categorias no perfil (perfil antigo) ----------------------------------------------


def test_perfil_antigo_com_mais_categorias_que_o_limite_salva_outras_partes(e2):
    e2.post("/v1/profissional/cadastro", "t-prof", {**BASE, "cnpj": CNPJ_OK})
    mod = e2.modulo
    ids = [f"cat-x{i}" for i in range(23)]
    mod.catalogo.categorias.update({i: f"cat{n}" for n, i in enumerate(ids)})
    mod.catalogo.nomes.update({i: f"Cat {n}" for n, i in enumerate(ids)})
    perfil = next(iter(mod.repo._itens.values()))
    from dataclasses import replace

    mod.repo.salvar(replace(perfil, categorias=tuple(ids)))
    patch = e2.amb.cliente.patch
    # o app reenvia as 23 de sempre junto com a bio nova: passa e a bio grava
    r = patch(
        "/v1/profissional/perfil", headers=cab("t-prof"), json={"categorias": ids, "bio": "Nova"}
    )
    assert r.status_code == 200 and r.json()["bio"] == "Nova" and len(r.json()["categorias"]) == 23
    # acima do limite com um conjunto DIFERENTE continua barrado, com mensagem clara
    outro = ids[:-1] + ["cat-x-nova"]
    mod.catalogo.categorias["cat-x-nova"] = "nova"
    r = patch("/v1/profissional/perfil", headers=cab("t-prof"), json={"categorias": outro})
    assert r.status_code == 422 and "Categorias: escolha no máximo" in r.json()["detail"]
