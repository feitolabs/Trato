"""Catálogo em 3 níveis: rota, cadastro por categoria, itens no pedido e busca (memória)."""

# ruff: noqa: F811 - fixtures importadas pelo pytest

from __future__ import annotations

from dataclasses import replace

import pytest
from conftest import AGORA, cab
from fastapi import HTTPException
from test_profissional_upload import e2  # noqa: F401

from trato.api.admin.memoria import PedidosAdminEmMemoria, UsuariosAdminEmMemoria
from trato.api.repositorios import DadosPedido
from trato.api.rotas_pedidos import _com_itens, _com_servico_atual, _dados_out
from trato.garantias.config import garantia_minima_do_slug
from trato.pedidos.estados import Ator, Papel, abrir_pedido
from trato.profissional.config import ConfigProfissional
from trato.profissional.repositorio import (
    GrupoCatalogo,
    ItemCatalogo,
    ServicoCatalogo,
    pedido_exige_registro,
    slugs,
)


def cadastrar(e2, categorias=(), **extra):
    corpo = {"categorias": list(categorias), "regioes": [{"cidade_id": "cid-bh"}], **extra}
    return e2.post("/v1/profissional/cadastro", "t-prof", {**corpo, "cnpj": "11222333000181"})


def _montar(e2) -> None:
    cat = e2.modulo.catalogo
    cat.categorias.update({"s-ele": "eletricista", "s-enc": "encanador"})
    cat.nomes.update({"s-ele": "Eletricista", "s-enc": "Encanador"})
    cat.grupos = [
        GrupoCatalogo(
            "g-casa",
            "Casa e reparos",
            "casa",
            1,
            (
                ServicoCatalogo(
                    "s-ele",
                    "Eletricista",
                    "eletricista",
                    itens=(ItemCatalogo("i-tom", "Tomada", exige_registro=True),),
                ),
                ServicoCatalogo("s-enc", "Encanador", "encanador", remoto=True),
            ),
        )
    ]
    cat.mapeamento = {"velha": "s-ele"}


def _requisicao(e2):
    class _R:
        app = e2.amb.cliente.app

    return _R()


def _dados(categoria: str, *itens: str) -> DadosPedido:
    return DadosPedido(categoria, "c", "t", "d", itens=tuple((i, "") for i in itens))


def test_catalogo_devolve_tres_niveis_e_vazio_sem_migration(e2):
    r = e2.amb.cliente.get("/v1/catalogo", headers=cab("t-cliente"))
    assert r.status_code == 200 and r.json() == {"categorias": []}
    _montar(e2)
    grupo = e2.amb.cliente.get("/v1/catalogo", headers=cab("t-cliente")).json()["categorias"][0]
    assert (grupo["id"], grupo["ordem"]) == ("g-casa", 1)
    assert grupo["servicos"][0] == {
        "id": "s-ele",
        "nome": "Eletricista",
        "slug": "eletricista",
        "remoto": False,
        "presencial": True,
        "exige_registro": False,
        "itens": [{"id": "i-tom", "nome": "Tomada", "exige_registro": True}],
    }


def test_cadastro_por_grupo_vincula_servicos_e_limite_conta_por_grupo(e2):
    _montar(e2)
    e2.modulo.config = e2.modulo.config.model_copy(update={"categorias_max": 1})
    r = cadastrar(e2, categorias=(), grupo_ids=["g-casa"])
    assert r.status_code == 201, r.text
    assert r.json()["grupo_ids"] == ["g-casa"]
    assert r.json()["categorias"] == ["s-ele", "s-enc"]  # 2 serviços contam como 1 categoria


def test_grupo_desconhecido_ou_sem_migration(e2):
    assert cadastrar(e2, categorias=(), grupo_ids=["g-casa"]).status_code == 503
    _montar(e2)
    assert cadastrar(e2, categorias=(), grupo_ids=["nao"]).status_code == 422
    assert cadastrar(e2, categorias=()).status_code == 422


def test_itens_precisam_ser_do_servico_e_saem_no_detalhe(e2):
    _montar(e2)
    req = _requisicao(e2)
    dados = _com_itens(_dados("s-ele", "i-tom"), req)
    assert [i.model_dump() for i in _dados_out(dados).itens] == [{"id": "i-tom", "nome": "Tomada"}]
    with pytest.raises(HTTPException) as erro:
        _com_itens(_dados("s-enc", "i-tom"), req)
    assert erro.value.status_code == 422
    catalogo = e2.modulo.catalogo
    assert pedido_exige_registro(catalogo, "s-ele", ["i-tom"])
    assert not pedido_exige_registro(catalogo, "s-ele")
    sem = _dados("s-enc")
    assert _com_itens(sem, req) is sem  # pedido sem itens segue como antes
    assert _com_servico_atual(_dados("velha"), req) == replace(
        _dados("velha"), categoria_id="s-ele"
    )


@pytest.mark.parametrize(
    "consulta", ["q=tomada", "q=reparos", "servico=tomada", "categoria_id=velha"]
)
def test_busca_encontra_por_item_e_por_categoria(e2, consulta):
    _montar(e2)
    assert cadastrar(e2, categorias=("s-ele",)).status_code == 201
    perfil = e2.modulo.repo.obter("pro-1")
    e2.modulo.repo.salvar(replace(perfil, status="aprovado"))
    r = e2.amb.cliente.get(f"/v1/profissionais?{consulta}", headers=cab("t-cliente"))
    assert r.status_code == 200, r.text
    assert [i["id"] for i in r.json()["itens"]] == ["pro-1"]


def test_regra_por_slug_antigo_continua_valendo(e2):
    _montar(e2)
    catalogo = e2.modulo.catalogo
    catalogo.antigos = {"s-enc": ("pintura-interna",)}
    cfg = ConfigProfissional(verificacao_nivel_por_categoria={"pintura-interna": "verificado_plus"})
    assert cfg.nivel_exigido(slugs(catalogo, ["s-enc"])) == "verificado_plus"
    assert cfg.nivel_exigido(slugs(catalogo, ["s-ele"])) == "verificado"
    assert garantia_minima_do_slug("novo", ("pintura-interna",)) == 90
    assert garantia_minima_do_slug("novo") == 30


def test_lista_de_pedidos_do_painel_traz_itens_e_marca(e2):
    _montar(e2)
    amb = e2.amb
    pedidos = amb.contexto.pedidos
    pedido = abrir_pedido("ped-itens", Ator(Papel.CLIENTE, "cli-1"), AGORA)
    pedidos.salvar(pedido, None, _com_itens(_dados("s-ele", "i-tom"), _requisicao(e2)))
    amb.admin.pedidos = PedidosAdminEmMemoria(
        amb.contexto, UsuariosAdminEmMemoria(amb.admin.auditoria)
    )
    r = amb.cliente.get("/v1/admin/pedidos", headers=cab("t-n1"))
    assert r.status_code == 200, r.text
    achado = next(i for i in r.json()["itens"] if i["id"] == "ped-itens")
    assert achado["itens"] == [{"id": "i-tom", "nome": "Tomada"}]
    assert achado["exige_registro"] is True
