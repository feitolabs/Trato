"""BE-VALOR-PRESO no Postgres local: o banco aceita o caso em análise sem "cliente ausente"
registrado, e a saída sem retenção devolve tudo."""

# ruff: noqa: F811 - o parâmetro com nome da fixture importada é do pytest

from __future__ import annotations

from datetime import UTC, datetime, timedelta

from trato.financeiro.ledger import CUSTODIA

from .test_ausencia_cliente_postgres import CASO, _no_passado, _post, _prova, ausente
from .test_desistencia_postgres import agendado, ordens
from .test_disputa_painel_postgres import equipe  # noqa: F401 - fixture
from .test_pagamento_postgres import (  # noqa: F401 - `pg` e `migrations_novas` são fixtures
    VALOR_ORCAMENTO,
    estado_pedido,
    linhas,
    migrations_novas,
    pg,
)


def test_caso_preso_vai_para_analise_e_so_sai_sem_retencao(pg, equipe):
    pid, _ = agendado(pg)
    contexto = pg.pagto[1]
    agora = datetime.now(UTC)
    _no_passado(
        pg,
        "update public.agendamentos ag set janela_inicio = %s, janela_fim = %s, data = %s "
        "from public.contratos k where k.id = ag.contrato_id and k.pedido_id = %s",
        (agora - timedelta(minutes=30), agora + timedelta(hours=2), agora.date(), pid),
    )
    r = _post(pg, "profissional", f"/v1/pedidos/{pid}/ausencia/chegada", _prova())
    assert r.status_code == 200, r.text
    _no_passado(
        pg,
        "update public.ausencias_cliente set chegada_em = chegada_em - interval '25 minutes' "
        "where pedido_id = %s",
        (pid,),
    )
    pedido = contexto.pedidos.obter(pid)
    conversa = contexto.conversas.abrir(pid, pedido.profissional_id)
    contexto.conversas.enviar(conversa, pedido.cliente_id, "Já estou indo.")
    antes = contexto.ledger.lancamentos(pid)
    for _ in range(2):
        r = ausente(pg, pid)
        assert r.status_code == 409, r.text
    assert linhas(pg, CASO, (pid,)) == [("em_analise", None, None, None)]
    assert linhas(
        pg,
        "select ausencia_registrada_em, justificativa_ate from public.ausencias_cliente "
        "where pedido_id = %s",
        (pid,),
    ) == [(None, None)]
    assert estado_pedido(pg, pid) == "agendado" and ordens(pg, pid) == []
    assert contexto.ledger.lancamentos(pid) == antes

    url = f"/v1/admin/ausencias/{pid}/decisao"
    base = {"justificativa": "Conferidas a chegada e a conversa.", "aceitar_justificativa": False}
    retencao = {
        "retencao_centavos": 1,
        "retencao_justificativa": "Deslocamento comprovado do profissional.",
        "retencao_comprovantes": ["nota-1"],
    }
    r = _post(pg, "med_a", url, base | retencao)
    assert r.status_code == 409, r.text
    assert ordens(pg, pid) == []
    r = _post(pg, "med_a", url, base)
    assert r.status_code == 200, r.text
    assert estado_pedido(pg, pid) == "cancelado"
    assert ordens(pg, pid) == [VALOR_ORCAMENTO]
    assert contexto.ledger.saldo_da_conta(CUSTODIA, pid) == 0
    assert _post(pg, "med_a", url, base).status_code == 409
    assert ordens(pg, pid) == [VALOR_ORCAMENTO]
