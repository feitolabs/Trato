"""Painel: itens e marca de registro na lista de pedidos, e serviço novo só dentro de um grupo.
Postgres local descartável, antes e depois da migration do catálogo."""

from __future__ import annotations

from collections.abc import Iterator
from pathlib import Path

import pytest

pytest.importorskip("pgserver", reason="pgserver não instalado")
pytest.importorskip("psycopg")

from fastapi import HTTPException  # noqa: E402

from trato.api.admin.postgres import PedidosAdminPostgres  # noqa: E402
from trato.api.admin.rotas_catalogo import _grupo_do_servico_novo  # noqa: E402
from trato.persistencia.profissionais import CatalogoPostgres  # noqa: E402

from .conftest import Cenario, montar_cenario  # noqa: E402
from .pg_local import RAIZ, BancoLocal  # noqa: E402
from .test_fluxo_postgres import abrir_pedido  # noqa: E402


@pytest.fixture(scope="module")
def cenario(tmp_path_factory) -> Iterator[Cenario]:
    with pytest.MonkeyPatch.context() as mp:
        pular = ("*catalogo_3_niveis.sql", "*catalogo_suspensao_servico_novo.sql")
        mp.setattr(BancoLocal, "pular", pular)
        yield from montar_cenario(Path(tmp_path_factory.mktemp("pg3n-admin")))


def _listar(c: Cenario):
    itens, _ = PedidosAdminPostgres(c.banco).buscar(None, None, None, None, 20, 0)
    return {p.id: p for p in itens}


def test_lista_do_painel_e_servico_novo(cenario):
    c = cenario
    antigo = abrir_pedido(c)
    assert (_listar(c)[antigo].itens, _listar(c)[antigo].exige_registro) == ((), False)
    with c.banco.transacao() as con:
        assert _grupo_do_servico_novo(con, None) is None  # sem a migration, como antes

    sql = next((RAIZ / "supabase" / "migrations").glob("*_catalogo_3_niveis.sql"))
    with c.local.admin() as con:
        con.execute("update public.categorias set ativa = false where id = %s", (c.categoria_id,))
        con.execute(sql.read_text(encoding="utf-8"))

    grupos = CatalogoPostgres(c.banco).grupos_publicos()
    servico, item = next(
        (s, i) for g in grupos for s in g.servicos for i in s.itens if i.exige_registro
    )
    respostas = [
        {"pergunta_id": q.id, "resposta": q.opcoes[0] if q.opcoes else "1"}
        for q in c.contexto.pedidos.perguntas_da_categoria(servico.id)
        if q.obrigatoria
    ]
    novo = c.cliente.post(
        "/v1/pedidos",
        headers=c.token("cliente"),
        json={
            "categoria_id": servico.id,
            "item_ids": [item.id],
            "respostas": respostas,
            "cidade_id": c.cidade_id,
            "titulo": "Serviço de teste",
            "descricao": "Descrição de teste do serviço.",
            "endereco": {
                "cep": "30140000",
                "logradouro": "Rua Teste",
                "numero": "10",
                "bairro": "Savassi",
            },
        },
    )
    assert novo.status_code == 201, novo.text
    lista = _listar(c)
    assert lista[novo.json()["id"]].itens == ({"id": item.id, "nome": item.nome},)
    assert lista[novo.json()["id"]].exige_registro is True
    assert lista[antigo].itens == () and lista[antigo].exige_registro is False

    with c.banco.transacao() as con:
        for ruim in (None, "nao-e-uuid", c.categoria_id):
            with pytest.raises(HTTPException) as erro:
                _grupo_do_servico_novo(con, ruim)
            assert erro.value.status_code == 422
        assert _grupo_do_servico_novo(con, grupos[0].id) == grupos[0].id
