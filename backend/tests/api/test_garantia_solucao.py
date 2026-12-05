"""BE-GARANTIA-SAIDA (8.6 e 8.7): o procedente tem saída em dinheiro, só sobre o não liberado."""

# ruff: noqa: F811 - o parâmetro com nome da fixture importada é do pytest

from __future__ import annotations

from dataclasses import replace
from datetime import timedelta

import pytest
from test_fixseg import com_equipe
from test_fluxo_pagamento_e2e import fluxo  # noqa: F401
from test_garantia_relato import encerrar

from trato.api.garantia_relato import PREFIXO_CONTESTACAO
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


def _contestar(fluxo, pid, quem="t-cliente"):
    url = f"/v1/pedidos/{pid}/garantia/relato/contestacao"
    return fluxo.chamar("POST", url, quem, {"texto": "A análise não viu as fotos da parede."})


def test_contestacao_segura_o_resto_e_outro_analista_responde(fluxo):
    from trato.api.liberacao import relato_de_garantia

    com_equipe(fluxo.amb)
    pid, caso = _com_relato(fluxo)
    assert _contestar(fluxo, pid).status_code == 409  # ainda sem decisão
    encerrar(fluxo.amb, caso.id, "improcedente")
    r = _contestar(fluxo, pid)
    assert r.status_code == 201, r.text
    de_novo = _contestar(fluxo, pid)
    assert (de_novo.status_code, de_novo.json()["protocolo"]) == (200, r.json()["protocolo"])
    fluxo.amb.relogio.agora += timedelta(days=30)
    assert relato_de_garantia(fluxo.ctx, pid)  # sem resposta, continua retido
    assert _contestar(fluxo, pid, "t-prof").status_code == 409  # prazo passou
    achados, _ = fluxo.ctx.sac.listar(Filtro(pedido_id=pid, categoria="contestacao"), 5, 0)
    (contest,) = achados
    extra = {"resultado": "revista", "solucao": "reembolso_total"}
    assert encerrar(fluxo.amb, contest.id, "procedente").status_code == 422
    r = encerrar(fluxo.amb, contest.id, None, **extra)
    assert r.status_code == 403 and "outro Analista" in r.json()["detail"], r.text
    r = encerrar(fluxo.amb, contest.id, None, "t-lider", **extra)
    assert r.status_code == 200 and r.json()["garantia_decisao"] == "revista", r.text
    saldo = fluxo.saldo(pid)
    assert saldo["a_liberar_centavos"] + saldo["retido_centavos"] == 0
    assert not relato_de_garantia(fluxo.ctx, pid)


def test_contestacao_fora_do_prazo_e_assunto_reservado(fluxo):
    pid, caso = _com_relato(fluxo)
    encerrar(fluxo.amb, caso.id, "improcedente")
    corpo = {"categoria": "contestacao", "assunto": PREFIXO_CONTESTACAO + " (x)", "texto": "oi"}
    assert fluxo.chamar("POST", "/v1/sac/chamados", "t-cliente", corpo).status_code == 422
    fluxo.amb.relogio.agora += timedelta(days=12)
    assert _contestar(fluxo, pid).status_code == 409
    assert _contestar(fluxo, pid, "t-outro-cliente").status_code == 404


def _contestacoes(fluxo, pid):
    achados, _ = fluxo.ctx.sac.listar(Filtro(pedido_id=pid, categoria="contestacao"), 10, 0)
    return {c.usuario_id: c for c in achados}


def test_profissional_nao_gera_reembolso_e_cada_parte_ve_e_responde(fluxo):
    com_equipe(fluxo.amb)
    pid, caso = _com_relato(fluxo)
    encerrar(fluxo.amb, caso.id, "improcedente")
    assert _contestar(fluxo, pid, "t-prof").status_code == 201
    url = f"/v1/pedidos/{pid}/garantia/relato"
    visto = fluxo.chamar("GET", url, "t-cliente").json()
    assert visto["decisao"] == "improcedente" and visto["contestar_ate"]
    (item,) = visto["contestacoes"]
    assert item["de"] == "profissional" and item["pode_manifestar"] and not item["minha"]
    resposta = {"texto": "Mantenho o que relatei, há fotos."}
    rota = url + "/contestacao/manifestacao"
    for _ in range(2):
        assert fluxo.chamar("POST", rota, "t-cliente", resposta).status_code == 200
    assert fluxo.chamar("POST", rota, "t-prof", resposta).status_code == 409
    contest = _contestacoes(fluxo, pid)["pro-1"]
    todas = fluxo.ctx.sac.mensagens(contest.id, com_internas=True)
    assert len([m for m in todas if "Mantenho" in m.texto]) == 1
    linhas = _livro(fluxo, pid)
    for extra in (
        {"solucao": "reembolso_total"},
        {"solucao": "reembolso_parcial", "valor_centavos": 100},
    ):
        r = encerrar(fluxo.amb, contest.id, None, "t-lider", resultado="revista", **extra)
        assert r.status_code == 422, r.text
    r = encerrar(fluxo.amb, contest.id, None, "t-lider", resultado="mantida")
    assert r.status_code == 200 and r.json()["contestacao_de"] == "profissional", r.text
    assert _livro(fluxo, pid) == linhas


def test_quem_propos_ou_respondeu_a_outra_contestacao_nao_julga(fluxo):
    com_equipe(fluxo.amb)
    pid, caso = _com_relato(fluxo)
    _alcada(fluxo.amb, "t-mediador", 1)
    encerrar(fluxo.amb, caso.id, "improcedente")  # t-mediador só propõe
    r = encerrar(fluxo.amb, caso.id, "improcedente", "t-lider")
    assert r.status_code == 200, r.text
    _alcada(fluxo.amb, "t-mediador", 10**9)
    assert _contestar(fluxo, pid).status_code == 201
    assert _contestar(fluxo, pid, "t-prof").status_code == 201
    chamados = _contestacoes(fluxo, pid)
    do_cliente, do_prof = chamados["cli-1"], chamados["pro-1"]
    for quem in ("t-mediador", "t-lider"):  # propôs e aprovou o relato
        r = encerrar(fluxo.amb, do_cliente.id, None, quem, resultado="mantida")
        assert r.status_code == 403, (quem, r.text)
    r = encerrar(fluxo.amb, do_cliente.id, None, "t-admin", resultado="mantida")
    assert r.status_code == 200, r.text
    r = encerrar(fluxo.amb, do_prof.id, None, "t-admin", resultado="mantida")
    assert r.status_code == 403, r.text


def test_relato_antigo_segura_mesmo_com_mais_de_cem_chamados(fluxo):
    from trato.api.liberacao import relato_de_garantia
    from trato.persistencia.sac import Chamado, MensagemChamado

    pid, _ = _com_relato(fluxo)
    depois = fluxo.amb.relogio.agora + timedelta(days=1)
    for i in range(120):
        fluxo.ctx.sac.abrir(
            Chamado("duvida", f"outro {i}", "app", depois, depois, pedido_id=pid),
            MensagemChamado("equipe", "x", depois),
        )
    assert relato_de_garantia(fluxo.ctx, pid)


def test_a_outra_parte_le_mascarado_e_nada_com_contato_bloqueado(fluxo, monkeypatch):
    from trato.api import garantia_relato

    com_equipe(fluxo.amb)
    pid, caso = _com_relato(fluxo)
    encerrar(fluxo.amb, caso.id, "improcedente")
    assert _contestar(fluxo, pid).status_code == 201
    contest = _contestacoes(fluxo, pid)["cli-1"]
    cru = "Meu telefone é 31 99999-8888, ligue."
    original = fluxo.ctx.sac.mensagens
    monkeypatch.setattr(
        fluxo.ctx.sac,
        "mensagens",
        lambda i, com_internas: [
            replace(m, texto=cru) if i == contest.id and m.autor_tipo == "usuario" else m
            for m in original(i, com_internas)
        ],
    )
    url = f"/v1/pedidos/{pid}/garantia/relato/contestacao"
    (lido,) = fluxo.chamar("GET", url, "t-prof").json()
    assert "99999" not in lido["texto"]
    monkeypatch.setattr(garantia_relato, "contato_bloqueado", lambda *_: True)
    (lido,) = fluxo.chamar("GET", url, "t-prof").json()
    assert lido["texto"] == garantia_relato.RELATO_RETIDO
    relato = fluxo.chamar("GET", f"/v1/pedidos/{pid}/garantia/relato/manifestacao", "t-prof")
    assert relato.json()["relato"] == garantia_relato.RELATO_RETIDO
    (meu,) = fluxo.chamar("GET", url, "t-cliente").json()
    assert meu["texto"] == cru  # o autor lê o próprio


def test_contestacao_de_quem_nao_e_parte_nao_e_decidida(fluxo):
    com_equipe(fluxo.amb)
    pid, caso = _com_relato(fluxo)
    encerrar(fluxo.amb, caso.id, "improcedente")
    _contestar(fluxo, pid)
    contest = _contestacoes(fluxo, pid)["cli-1"]
    fluxo.ctx.sac._itens[contest.id] = replace(contest, usuario_id="outra-pessoa")
    linhas = _livro(fluxo, pid)
    r = encerrar(
        fluxo.amb, contest.id, None, "t-lider", resultado="revista", solucao="reembolso_total"
    )
    assert r.status_code == 409 and _livro(fluxo, pid) == linhas, r.text
    url = f"/v1/pedidos/{pid}/garantia/relato/contestacao"
    assert fluxo.chamar("GET", url, "t-prof").json() == []
