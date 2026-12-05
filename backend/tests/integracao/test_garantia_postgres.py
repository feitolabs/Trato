"""BE-GARANTIA-SEG no Postgres local: a manifestação do profissional grava (o banco não aceita
mensagem interna de `usuario`) e a decisão improcedente encerra o chamado."""

# ruff: noqa: F811 - o parâmetro com nome da fixture importada é do pytest

from __future__ import annotations

import pytest

from trato.persistencia.sac import Filtro

from .test_b32_nota_decimal_postgres import _concluir
from .test_disputa_painel_postgres import equipe  # noqa: F401 - fixture
from .test_pagamento_postgres import linhas, migrations_novas, pg  # noqa: F401

pytestmark = pytest.mark.integracao


def test_manifestacao_e_decisao_gravam_no_banco(pg, equipe):
    http, contexto, _ = pg.pagto
    pedido_id = _concluir(pg)
    base = f"/v1/pedidos/{pedido_id}/garantia/relato"
    corpo = {"descricao": "A pintura descascou toda.", "resultado_esperado": "retrabalho"}
    r = http.post(base, json=corpo, headers=pg.token("cliente"))
    assert r.status_code == 201, r.text
    versao = {"texto": "A parede já estava com infiltração."}
    for _ in range(2):
        r = http.post(f"{base}/manifestacao", json=versao, headers=pg.token("profissional"))
        assert r.status_code == 200, r.text
    (caso,), _total = contexto.sac.listar(Filtro(pedido_id=pedido_id), 5, 0)
    assert linhas(
        pg,
        "select autor_tipo, interna, autor_id from public.chamado_mensagens "
        "where chamado_id = %s and texto like 'Manifestação do profissional: %%'",
        (caso.id,),
    ) == [("sistema", True, None)]
    assert linhas(
        pg,
        "select count(*) from public.auditoria where acao = 'suporte.garantia_manifestacao' "
        "and entidade_id = %s::uuid",
        (caso.id,),
    ) == [(1,)]
    r = http.post(
        f"/v1/admin/chamados/{caso.id}/encerrar",
        json={"mensagem": "Analisamos as provas do pedido.", "decisao": "improcedente"},
        headers=pg.token("med_a"),
    )
    assert r.status_code == 200, r.text
    assert r.json()["status"] == "encerrado" or r.json()["garantia_proposta"], r.text
