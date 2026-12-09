"""BUSCA-DESTAQUE-B: o destaque por indicação só reordena quem é relevante e atende a região."""

# ruff: noqa: F811 - fixtures importadas pelo pytest

from __future__ import annotations

from dataclasses import replace
from datetime import timedelta

import pytest
from conftest import AGORA, cab
from test_fundadores_destaque import _salvar_pro
from test_profissional_upload import e2  # noqa: F401

from trato.profissional.relevancia import maximo_de_destaque, palavras_uteis
from trato.profissional.repositorio import GrupoCatalogo, ItemCatalogo, Regiao, ServicoCatalogo

DESTAQUE = AGORA + timedelta(days=5)


def _pro(e2, uid, nome, categoria, *, destaque=False, regioes=None, nota=4.5, bio="Faço tudo."):
    _salvar_pro(e2, uid, nome, nota=nota, destaque_ate=DESTAQUE if destaque else None, bio=bio)
    perfil = e2.modulo.repo.obter(uid)
    e2.modulo.repo.salvar(
        replace(
            perfil,
            categorias=(categoria,),
            portfolio=(),
            regioes=perfil.regioes if regioes is None else regioes,
        )
    )


def _catalogo(e2):
    catalogo = e2.modulo.catalogo
    for i, nome in (("s-ele", "Eletricista"), ("s-chu", "Chuveiros"), ("s-pin", "Pintor")):
        catalogo.categorias[i] = nome.lower()
        catalogo.nomes[i] = nome
    catalogo.grupos = [
        GrupoCatalogo(
            "g-rep",
            "Reparos",
            "reparos",
            servicos=(
                ServicoCatalogo(
                    "s-ele", "Eletricista", "eletricista", itens=(ItemCatalogo("i-t", "Tomada"),)
                ),
                ServicoCatalogo("s-chu", "Chuveiros", "chuveiros"),
            ),
        ),
        GrupoCatalogo(
            "g-pin", "Pintura", "pintura", servicos=(ServicoCatalogo("s-pin", "Pintor", "pintor"),)
        ),
    ]


def _buscar(e2, consulta=""):
    r = e2.amb.cliente.get(f"/v1/profissionais?{consulta}", headers=cab("t-cliente"))
    assert r.status_code == 200, r.text
    return [(i["id"], i["destaque_indicacao"]) for i in r.json()["itens"]]


def test_relevancia_vem_antes_do_destaque_e_o_resto_nao_destaca(e2):
    _catalogo(e2)
    _pro(e2, "faz", "Ana Lima", "s-ele", nota=4.0)
    _pro(e2, "proximo", "Bia Reis", "s-chu", destaque=True, bio="Também troco tomada.")
    _pro(e2, "resto", "Caio Melo", "s-pin", destaque=True, nota=5.0, bio="Pintei tomada.")
    esperado = [("faz", False), ("proximo", True), ("resto", False)]
    assert _buscar(e2, "q=troca de tomada") == esperado


def test_destaque_reordena_dentro_da_mesma_faixa(e2):
    _catalogo(e2)
    _pro(e2, "forte", "Ana Lima", "s-ele", nota=5.0)
    _pro(e2, "fraco", "Bia Reis", "s-ele", nota=3.0, destaque=True)
    assert _buscar(e2, "q=tomada") == [("fraco", True), ("forte", False)]
    assert _buscar(e2) == [("fraco", True), ("forte", False)]  # sem texto, todos relevantes
    perfil = e2.modulo.repo.obter("fraco")
    e2.modulo.repo.salvar(replace(perfil, destaque_busca_ate=AGORA - timedelta(seconds=1)))
    assert _buscar(e2, "q=tomada") == [("forte", False), ("fraco", False)]


def test_nome_digitado_conta_como_faixa_zero(e2):
    _catalogo(e2)
    _pro(e2, "nome", "Marcos Lima", "s-pin", destaque=True)
    _pro(e2, "bio", "Bia Reis", "s-ele", bio="Aprendi com o Marcos.", nota=5.0, destaque=True)
    assert _buscar(e2, "q=marcos") == [("nome", True), ("bio", False)]


def test_regiao_antes_do_destaque_e_sem_regiao_continua_na_lista(e2):
    _catalogo(e2)
    _pro(e2, "atende", "Ana Lima", "s-ele", nota=3.0)
    _pro(e2, "sem-regiao", "Bia Reis", "s-ele", nota=5.0, destaque=True, regioes=())
    _pro(e2, "fora", "Caio Melo", "s-ele", destaque=True, regioes=(Regiao("outra", None),))
    assert _buscar(e2, "cidade_id=cid-bh&q=tomada") == [("atende", False), ("sem-regiao", False)]
    assert _buscar(e2, "cidade_id=cid-bh&bairro=Savassi")[-1] == ("sem-regiao", False)


@pytest.mark.parametrize(
    "texto, uteis",
    [
        ("troca de tomada", ["tomada"]),
        ("conserto de chuveiro eletrico", ["chuveiro", "eletrico"]),
        ("conserto", ["conserto"]),  # só genérica: vale o que foi digitado
        ("", []),
    ],
)
def test_palavras_uteis(texto, uteis):
    assert palavras_uteis(texto) == uteis


def test_destaque_acumula_no_maximo_30_dias_a_frente(e2):
    _salvar_pro(e2, "ind", "Indicador Um")
    repo = e2.modulo.repo
    ates = [repo.conceder_destaque_indicacao("ind", f"novo-{i}", AGORA) for i in range(6)]
    assert [(a - AGORA).days for a in ates] == [7, 14, 21, 28, 30, 30]
    assert repo.conceder_destaque_indicacao("ind", "novo-0", AGORA) is None  # idempotente
    depois = AGORA + timedelta(days=10)
    assert repo.conceder_destaque_indicacao("ind", "outro", depois) == AGORA + timedelta(days=37)


def test_teto_vem_da_configuracao_e_nunca_passa_de_30():
    class Config:
        def __init__(self, valor):
            self.valor = valor

        def parametro_inteiro(self, _):
            return self.valor

    assert [maximo_de_destaque(Config(v)) for v in (None, 14, 90, -1)] == [30, 14, 30, 0]
    assert maximo_de_destaque(object()) == 30
