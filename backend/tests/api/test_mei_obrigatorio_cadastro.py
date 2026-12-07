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


def _perfil_antigo(e2, quantas=23):
    """Perfil com `quantas` categorias (acima do limite de 10); a primeira já ficou INATIVA."""
    from dataclasses import replace

    e2.post("/v1/profissional/cadastro", "t-prof", {**BASE, "cnpj": CNPJ_OK})
    mod = e2.modulo
    ids = [f"cat-x{i}" for i in range(quantas + 2)]
    mod.catalogo.categorias.update({i: f"cat{n}" for n, i in enumerate(ids)})
    mod.catalogo.nomes.update({i: f"Cat {n}" for n, i in enumerate(ids)})
    perfil = next(iter(mod.repo._itens.values()))
    mod.repo.salvar(replace(perfil, categorias=tuple(ids[:quantas])))
    del mod.catalogo.categorias[ids[0]]  # a migration inativou esta
    return ids[:quantas], ids[quantas:]  # (as do perfil, duas ativas de fora)


def _editar(e2, **corpo):
    return e2.amb.cliente.patch("/v1/profissional/perfil", headers=cab("t-prof"), json=corpo)


def test_perfil_antigo_reenvia_o_mesmo_conjunto_com_inativa_e_a_bio_grava(e2):
    ids, _ = _perfil_antigo(e2)
    r = _editar(e2, categorias=ids, bio="Nova")
    assert r.status_code == 200, r.text
    assert r.json()["bio"] == "Nova" and len(r.json()["categorias"]) == 23


def test_perfil_antigo_tira_uma_categoria_e_passa(e2):  # 23 -> 22
    ids, _ = _perfil_antigo(e2)
    r = _editar(e2, categorias=ids[:22])  # mantém a inativa já existente
    assert r.status_code == 200 and len(r.json()["categorias"]) == 22


def test_perfil_antigo_troca_uma_por_outra_ativa_com_mesmo_tamanho(e2):  # 23 -> 23
    ids, fora = _perfil_antigo(e2)
    r = _editar(e2, categorias=ids[:22] + [fora[0]])
    assert r.status_code == 200 and len(r.json()["categorias"]) == 23


def test_perfil_antigo_crescer_acima_do_limite_e_422(e2):  # 23 -> 24
    ids, fora = _perfil_antigo(e2)
    r = _editar(e2, categorias=ids + [fora[0]])
    assert r.status_code == 422 and "Categorias: escolha no máximo" in r.json()["detail"]


def test_perfil_antigo_nao_ganha_categoria_inativa_nova(e2):
    ids, fora = _perfil_antigo(e2)
    del e2.modulo.catalogo.categorias[fora[0]]  # inativa e NÃO estava no perfil
    r = _editar(e2, categorias=ids[:22] + [fora[0]])
    assert r.status_code == 422 and "não está ativa" in r.json()["detail"]


def test_cadastro_novo_segue_com_limite_10_e_so_ativas(e2):
    ids = [f"cat-n{i}" for i in range(11)]
    e2.modulo.catalogo.categorias.update({i: f"n{n}" for n, i in enumerate(ids)})
    corpo = {**BASE, "cnpj": CNPJ_OK}
    r = e2.post("/v1/profissional/cadastro", "t-prof", {**corpo, "categorias": ids})
    assert r.status_code == 422 and "Categorias: escolha no máximo 10" in r.json()["detail"]
    r = e2.post("/v1/profissional/cadastro", "t-prof", {**corpo, "categorias": ["cat-fora"]})
    assert r.status_code == 422 and "não está ativa" in r.json()["detail"]
    r = e2.post("/v1/profissional/cadastro", "t-prof", {**corpo, "categorias": ids[:10]})
    assert r.status_code == 201


# --- trava por verificação com categoria inativa -------------------------------------------------


def _aprovado_com_inativa(e2):
    from dataclasses import replace

    ids, fora = _perfil_antigo(e2)  # ids[0] ficou inativa
    mod = e2.modulo
    perfil = next(iter(mod.repo._itens.values()))
    mod.repo.salvar(replace(perfil, status="aprovado"))
    return ids, fora, mod


def test_aprovado_salva_bio_sem_mandar_categorias(e2):
    _aprovado_com_inativa(e2)
    assert _editar(e2, bio="Nova bio").status_code == 200


def test_aprovado_reenvia_o_mesmo_conjunto_com_a_inativa(e2):
    ids, _, _ = _aprovado_com_inativa(e2)
    r = _editar(e2, categorias=ids, bio="Nova")
    assert r.status_code == 200 and len(r.json()["categorias"]) == 23


def test_aprovado_reenvia_so_as_ativas_e_a_inativa_continua_no_perfil(e2):
    ids, _, mod = _aprovado_com_inativa(e2)
    r = _editar(e2, categorias=ids[1:], bio="Nova")  # o app só vê as ativas
    assert r.status_code == 200, r.text
    salvas = next(iter(mod.repo._itens.values())).categorias
    assert set(salvas) == set(ids)  # a inativa não sumiu por omissão


def test_aprovado_remover_categoria_ativa_continua_409(e2):
    ids, _, _ = _aprovado_com_inativa(e2)
    r = _editar(e2, categorias=ids[2:])
    assert r.status_code == 409 and "vinculadas à sua verificação" in r.json()["detail"]


def test_aprovado_adicionar_categoria_continua_409(e2):
    ids, fora, _ = _aprovado_com_inativa(e2)
    r = _editar(e2, categorias=ids + [fora[0]])
    assert r.status_code in (409, 422)  # 23 -> 24: o limite ou a trava barram, nunca grava
    r = _editar(e2, categorias=ids[1:] + [fora[0]])  # mesmo tamanho: só a trava barra
    assert r.status_code == 409
