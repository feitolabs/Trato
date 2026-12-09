"""Catálogo em 3 níveis no Postgres local descartável: antes e depois da migration do Banco."""

from __future__ import annotations

from collections.abc import Iterator
from pathlib import Path

import pytest

pytest.importorskip("pgserver", reason="pgserver não instalado")
pytest.importorskip("psycopg")

from trato.persistencia.profissionais import (  # noqa: E402
    CatalogoPostgres,
    ProfissionaisPostgres,
)
from trato.profissional.repositorio import FiltroBusca  # noqa: E402

from .conftest import Cenario, montar_cenario  # noqa: E402
from .pg_local import RAIZ, BancoLocal  # noqa: E402


@pytest.fixture(scope="module")
def cenario(tmp_path_factory) -> Iterator[Cenario]:
    with pytest.MonkeyPatch.context() as mp:
        pular = ("*catalogo_3_niveis.sql", "*catalogo_suspensao_servico_novo.sql")
        mp.setattr(BancoLocal, "pular", pular)
        yield from montar_cenario(Path(tmp_path_factory.mktemp("pg3n")))


def test_antes_e_depois_da_migration(cenario):
    c = cenario
    catalogo, repo = CatalogoPostgres(c.banco), ProfissionaisPostgres(c.banco)
    pro = c.ids["profissional"]

    # Sem a migration: catálogo novo vazio e o resto como antes.
    assert catalogo.grupos_publicos() == [] and catalogo.mapa_antigas() == {}
    assert repo.obter(pro).grupos == ()
    repo.buscar(FiltroBusca(texto="pintura"))
    pedido_antigo = _abrir(c, c.categoria_id)
    assert pedido_antigo.status_code == 201, pedido_antigo.text

    sql = next((RAIZ / "supabase" / "migrations").glob("*_catalogo_3_niveis.sql"))
    with c.local.admin() as con:
        # A categoria fictícia do cenário não está na planilha: a migration exige mapa ou inativa.
        con.execute("update public.categorias set ativa = false where id = %s", (c.categoria_id,))
        con.execute(sql.read_text(encoding="utf-8"))

    grupos = catalogo.grupos_publicos()
    servicos = [s for g in grupos for s in g.servicos]
    assert (len(grupos), len(servicos), sum(len(s.itens) for s in servicos)) == (8, 51, 266)

    assert sum(s.exige_registro for s in servicos) == 1
    assert sum(i.exige_registro for s in servicos for i in s.itens) == 7

    # Slugs antigos continuam valendo para verificação e piso de garantia.
    antigos = catalogo.slugs_antigos()
    assert antigos and set(antigos) <= {s.id for s in servicos}

    # Profissional marca a categoria: grava o grupo e um vínculo por serviço.
    grupo = grupos[0]
    perfil = repo.obter(pro)
    from dataclasses import replace

    repo.salvar(replace(perfil, categorias=tuple(s.id for s in grupo.servicos), grupos=(grupo.id,)))
    lido = repo.obter(pro)
    assert lido.grupos == (grupo.id,)
    assert set(lido.categorias) == {s.id for s in grupo.servicos}

    # Busca por nome de item e de categoria.
    servico = next(s for s in grupo.servicos if s.itens)
    for texto in (servico.itens[0].nome, grupo.nome):
        achados, _ = repo.buscar(FiltroBusca(texto=texto))
        assert pro in [r.usuario_id for r in achados], texto

    # Pedido com itens: grava, devolve no detalhe e recusa item de outro serviço.
    item = servico.itens[0]
    outro = next(i for s in servicos if s.id != servico.id for i in s.itens)
    assert _abrir(c, servico.id, item_ids=[outro.id]).status_code == 422
    criado = _abrir(c, servico.id, item_ids=[item.id])
    assert criado.status_code == 201, criado.text
    dados = c.cliente.get(f"/v1/pedidos/{criado.json()['id']}/dados", headers=c.token("cliente"))
    assert dados.status_code == 200, dados.text
    assert dados.json()["itens"] == [{"id": item.id, "nome": item.nome}]


def _abrir(c: Cenario, categoria_id: str, **extra):
    perguntas = c.contexto.pedidos.perguntas_da_categoria(categoria_id)
    respostas = [
        {"pergunta_id": q.id, "resposta": q.opcoes[0] if q.opcoes else "1"}
        for q in perguntas
        if q.obrigatoria
    ]
    corpo = {
        "categoria_id": categoria_id,
        "cidade_id": c.cidade_id,
        "titulo": "Serviço de teste",
        "descricao": "Descrição de teste do serviço.",
        "respostas": respostas,
        "endereco": {
            "cep": "30140000",
            "logradouro": "Rua Teste",
            "numero": "10",
            "bairro": "Savassi",
        },
        **extra,
    }
    return c.cliente.post("/v1/pedidos", json=corpo, headers=c.token("cliente"))
