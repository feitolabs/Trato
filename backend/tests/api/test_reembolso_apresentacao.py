"""BE-FINAL: depois do reembolso parcial de garantia, recibo, saldo, extrato e carteira mostram o
reembolso e a retenção, sem lançar nada novo."""

# ruff: noqa: F811 - o parâmetro com nome da fixture importada é do pytest

from __future__ import annotations

import pytest
from test_fluxo_pagamento_e2e import fluxo  # noqa: F401
from test_garantia_relato import encerrar
from test_garantia_solucao import _com_relato

from trato.financeiro import recibo_pedido


def _ler(fluxo, url, quem):
    r = fluxo.chamar("GET", url, quem)
    assert r.status_code == 200, r.text
    return r.json()


def test_retencao_aparece_na_carteira_enquanto_o_relato_segura(fluxo):
    pid, _ = _com_relato(fluxo)
    carteira = _ler(fluxo, "/v1/profissionais/me/saldo", "t-prof")
    (item,) = carteira["liberacoes_previstas"]
    assert item["retido_por"] == "relato_de_garantia" and item["liberacao_prevista_em"] is None
    assert carteira["a_liberar_retido_centavos"] == carteira["a_liberar_centavos"] > 0
    saldo = _ler(fluxo, f"/v1/pedidos/{pid}/saldo", "t-cliente")
    assert saldo["liberacao_retida_por"] == "relato_de_garantia"


@pytest.mark.parametrize("devolver", [5_000, None])
def test_reembolso_aparece_como_reembolso_em_tudo(fluxo, monkeypatch, devolver):
    pid, caso = _com_relato(fluxo)
    total = _ler(fluxo, f"/v1/pedidos/{pid}/saldo", "t-cliente")["cliente_pagou_centavos"]
    extra = {"solucao": "reembolso_total"}
    if devolver:
        extra = {"solucao": "reembolso_parcial", "valor_centavos": devolver}
    assert encerrar(fluxo.amb, caso.id, "procedente", **extra).status_code == 200
    voltou = devolver or total
    livro = list(fluxo.ctx.ledger.lancamentos(pid))

    saldo = _ler(fluxo, f"/v1/pedidos/{pid}/saldo", "t-cliente")
    assert saldo["valor_contratado_centavos"] == total
    assert saldo["reembolsado_centavos"] == voltou
    assert saldo["cliente_pagou_centavos"] == total - voltou

    extrato = _ler(fluxo, "/v1/extrato?como=profissional", "t-prof")["itens"]
    tipos = sorted((i["tipo"], i["valor_centavos"]) for i in extrato)
    assert tipos == [("reembolso", voltou), ("retencao", total)]

    vistos = []
    original = recibo_pedido.pdf
    monkeypatch.setattr(
        recibo_pedido, "pdf", lambda d, q, em: vistos.append(d) or original(d, q, em)
    )
    if fluxo.ctx.pedidos.obter(pid).estado.value == "concluido":
        r = fluxo.chamar("GET", f"/v1/pedidos/{pid}/recibo.pdf", "t-cliente")
        assert r.status_code == 200
        (dados,) = vistos
        assert dados.desconto_centavos == 0
        assert (dados.cliente_pagou_centavos, dados.reembolsado_centavos) == (total, voltou)
        texto = r.content
        assert b"Desconto" not in texto and b"Reembolso" in texto
    assert list(fluxo.ctx.ledger.lancamentos(pid)) == livro  # nada novo


@pytest.mark.parametrize("motivo", ["abertas_do_pedido", "relato_de_seguranca"])
def test_outra_retencao_sai_com_rotulo_neutro_e_o_cliente_nao_recebe(fluxo, monkeypatch, motivo):
    from trato.api import liberacao

    pid = fluxo.ate_em_confirmacao()
    fluxo.concluir(pid)
    if motivo == "abertas_do_pedido":
        monkeypatch.setattr(fluxo.ctx.contestacoes, "abertas_do_pedido", lambda _: ["x"])
    else:
        monkeypatch.setattr(liberacao, "relato_de_seguranca", lambda *_: "denuncia_grave")
    carteira = _ler(fluxo, "/v1/profissionais/me/saldo", "t-prof")
    (item,) = carteira["liberacoes_previstas"]
    assert (item["retido_por"], item["liberacao_prevista_em"]) == ("em_analise", None)
    assert carteira["a_liberar_retido_centavos"] == item["valor_centavos"]
    prof = _ler(fluxo, f"/v1/pedidos/{pid}/saldo", "t-prof")
    assert (prof["liberacao_retida_por"], prof["liberacao_prevista_em"]) == ("em_analise", None)
    cliente = _ler(fluxo, f"/v1/pedidos/{pid}/saldo", "t-cliente")
    assert cliente["liberacao_retida_por"] is None
    assert cliente["liberacao_prevista_em"] is None  # com retenção, nem a data vai
    texto = str(carteira) + str(prof) + str(cliente)
    assert "denuncia" not in texto and "seguranca" not in texto


def test_depois_da_decisao_a_carteira_diz_que_e_o_prazo_de_contestacao(fluxo):
    pid, caso = _com_relato(fluxo)

    def vistos():
        carteira = _ler(fluxo, "/v1/profissionais/me/saldo", "t-prof")
        (item,) = carteira["liberacoes_previstas"]
        saldo = _ler(fluxo, f"/v1/pedidos/{pid}/saldo", "t-cliente")
        assert saldo["garantia_fase"] == item["garantia_fase"]
        return item, saldo

    item, _ = vistos()
    assert (item["garantia_fase"], item["garantia_contestar_ate"]) == ("em_analise", None)
    total = item["valor_centavos"]
    extra = {"solucao": "reembolso_parcial", "valor_centavos": 5_000}
    assert encerrar(fluxo.amb, caso.id, "procedente", **extra).status_code == 200
    item, saldo = vistos()
    assert item["retido_por"] == "relato_de_garantia"
    assert item["garantia_fase"] == "prazo_de_contestacao" and item["garantia_contestar_ate"]
    assert item["liberacao_prevista_em"] is None
    assert (saldo["pago_centavos"], saldo["cliente_pagou_centavos"]) == (total, total - 5_000)
    url = f"/v1/pedidos/{pid}/garantia/relato/contestacao"
    r = fluxo.chamar("POST", url, "t-prof", {"texto": "A análise não viu as minhas fotos."})
    assert r.status_code == 201, r.text
    item, _ = vistos()
    assert item["garantia_fase"] == "contestacao_em_analise"
