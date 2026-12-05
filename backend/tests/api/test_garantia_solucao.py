"""BE-GARANTIA-SAIDA (8.6 e 8.7): o procedente tem saída em dinheiro, só sobre o não liberado."""

# ruff: noqa: F811 - o parâmetro com nome da fixture importada é do pytest

from __future__ import annotations

from dataclasses import replace
from datetime import timedelta

import pytest
from test_fixseg import com_equipe
from test_fluxo_pagamento_e2e import fluxo  # noqa: F401
from test_garantia_relato import encerrar

from trato.pedidos.estados import Estado
from trato.persistencia.sac import Filtro


def _com_relato(fluxo):
    pid = fluxo.ate_em_confirmacao()
    fluxo.concluir(pid)
    url = f"/v1/pedidos/{pid}/garantia/relato"
    corpo = {"descricao": "A pintura descascou toda.", "resultado_esperado": "reembolso_parcial"}
    r = fluxo.chamar("POST", url, "t-cliente", corpo)
    assert r.status_code == 201, r.text
    (caso,), _ = fluxo.ctx.sac.listar(Filtro(pedido_id=pid), 5, 0)
    return pid, caso


def _livro(fluxo, pid):
    return list(fluxo.ctx.ledger.lancamentos(pid))


@pytest.mark.parametrize("solucao", ["reembolso_parcial", "reembolso_total", "liberar_restante"])
def test_cada_solucao_move_so_o_nao_liberado_uma_vez(fluxo, solucao):
    pid, caso = _com_relato(fluxo)
    antes = fluxo.saldo(pid)
    total = antes["a_liberar_centavos"] + antes["retido_centavos"]
    assert total > 0 and antes["liberado_centavos"] == 0
    extra = {"solucao": solucao}
    if solucao == "reembolso_parcial":
        extra["valor_centavos"] = 12_345
    linhas = _livro(fluxo, pid)
    r = encerrar(fluxo.amb, caso.id, "procedente", **extra)
    assert r.status_code == 200, r.text
    depois = fluxo.saldo(pid)
    resta = depois["a_liberar_centavos"] + depois["retido_centavos"]
    esperado = {
        "reembolso_parcial": total - 12_345,
        "reembolso_total": 0,
        "liberar_restante": total,
    }
    assert resta == esperado[solucao] and depois["liberado_centavos"] == 0
    assert _livro(fluxo, pid)[: len(linhas)] == linhas  # imutável: só acrescenta
    gravado = _livro(fluxo, pid)
    assert encerrar(fluxo.amb, caso.id, "procedente", **extra).status_code == 200
    assert _livro(fluxo, pid) == gravado
    assert encerrar(fluxo.amb, caso.id, "improcedente").status_code == 409
    assert r.json()["garantia_solucao"].startswith(f"{solucao}:")


def test_o_resto_so_sai_depois_da_contestacao(fluxo):
    from trato.api.liberacao import relato_de_garantia

    pid, caso = _com_relato(fluxo)
    encerrar(fluxo.amb, caso.id, "procedente", solucao="liberar_restante")
    assert relato_de_garantia(fluxo.ctx, pid)
    fluxo.amb.relogio.agora += timedelta(days=12)
    assert not relato_de_garantia(fluxo.ctx, pid)


def _alcada(amb, token, centavos):
    equipe = amb.admin.equipe
    usuario = amb.contexto.auth._usuarios[token]
    equipe._itens[usuario.id] = replace(equipe.obter(usuario.id), alcada_centavos=centavos)


def test_atendente_nao_decide_e_acima_da_alcada_pede_segunda_pessoa(fluxo):
    com_equipe(fluxo.amb)
    pid, caso = _com_relato(fluxo)
    extra = {"solucao": "reembolso_total"}
    assert encerrar(fluxo.amb, caso.id, "procedente", "t-n1", **extra).status_code == 403
    _alcada(fluxo.amb, "t-mediador", 1)
    linhas = _livro(fluxo, pid)
    for _ in range(2):
        r = encerrar(fluxo.amb, caso.id, "procedente", **extra)
        assert r.status_code == 200 and r.json()["status"] != "encerrado", r.text
        assert r.json()["garantia_proposta"].startswith("procedente|reembolso_total|")
    assert _livro(fluxo, pid) == linhas  # proposta não move dinheiro
    outra = encerrar(fluxo.amb, caso.id, "improcedente")
    assert outra.status_code == 403
    r = encerrar(fluxo.amb, caso.id, "procedente", "t-lider", **extra)
    assert r.status_code == 200 and r.json()["status"] == "encerrado", r.text
    assert _livro(fluxo, pid) != linhas


def test_contestacao_de_cartao_e_pedido_nao_concluido(fluxo, monkeypatch):
    pid, caso = _com_relato(fluxo)
    linhas = _livro(fluxo, pid)
    monkeypatch.setattr(fluxo.ctx.contestacoes, "abertas_do_pedido", lambda _: ["x"])
    r = encerrar(fluxo.amb, caso.id, "procedente", solucao="reembolso_total")
    assert r.status_code == 409 and "cartão" in r.json()["detail"], r.text
    monkeypatch.undo()
    pedido = fluxo.ctx.pedidos.obter(pid)
    original = fluxo.ctx.pedidos.obter
    monkeypatch.setattr(
        fluxo.ctx.pedidos, "obter", lambda i: replace(original(i), estado=Estado.RETRABALHO)
    )
    assert encerrar(fluxo.amb, caso.id, "improcedente").status_code == 409
    assert pedido is not None and _livro(fluxo, pid) == linhas
