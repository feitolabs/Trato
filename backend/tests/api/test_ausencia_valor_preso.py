"""BE-VALOR-PRESO: chegada registrada, cliente responde no chat e não passa o Código de Início.
O caso vai para o analista; nada é cobrado, decidido ou marcado como falta sozinho."""

# ruff: noqa: F811 - o parâmetro com nome da fixture importada é do pytest

from __future__ import annotations

import threading
from datetime import timedelta

import pytest
from conftest import CLIENTE, PROFISSIONAL
from test_ausencia_cliente import (
    INICIO,
    LONGE,
    RETENCAO,
    ausente,
    cancelar_pelo,
    chegar,
    estado,
    justificar,
    painel,
    prova,
    remarcado_para_longe,
    ver,
)
from test_fluxo_pagamento_e2e import VALOR, Fluxo, fluxo  # noqa: F401 - fixtures
from test_termos_be2 import enviados, ouvir
from test_termos_m2_dinheiro import agendador, custodia, total_estornado

from trato.api import ausencia as regras
from trato.api import ausencia_base
from trato.financeiro.ledger import a_liberar
from trato.pedidos.estados import Acao, Estado

DIA = INICIO + LONGE  # fora dos 7 dias do arrependimento


def responde(f: Fluxo, pid: str, texto="Estou descendo."):
    conversa = f.ctx.conversas.abrir(pid, PROFISSIONAL.id)
    f.ctx.conversas.enviar(conversa, CLIENTE.id, texto)


def preso(f: Fluxo, atraso: timedelta = timedelta()) -> tuple[str, str]:
    """Chegada, resposta do cliente no chat e a espera de 20 minutos completa."""
    pid, cobranca = remarcado_para_longe(f)
    f.amb.relogio.agora = DIA + atraso
    assert chegar(f, pid).status_code == 200
    f.amb.relogio.avancar(minutes=5)
    responde(f, pid)
    f.amb.relogio.avancar(minutes=15)
    return pid, cobranca


def caso(f: Fluxo, pid: str):
    pedido = f.ctx.pedidos.obter(pid)
    return ausencia_base.do_pedido(f.ctx, pedido)


def nada_se_moveu(f: Fluxo, pid: str, lancamentos) -> None:
    pedido = f.ctx.pedidos.obter(pid)
    assert pedido.estado is Estado.AGENDADO and pedido.cliente_ausente_em is None
    assert f.ctx.ledger.lancamentos(pid) == lancamentos
    assert f.servico.ordens.do_pedido(pid) == []
    assert f.ctx.cancelamentos.do_pedido(pid) is None
    assert Acao.REGISTRAR_AUSENCIA not in [e.acao for e in f.ctx.pedidos.eventos(pid)]


def na_fila(f: Fluxo) -> list[dict]:
    r = f.chamar("GET", "/v1/admin/ausencias", "t-mediador")
    assert r.status_code == 200, r.text
    return r.json()


def test_resposta_sem_codigo_encaminha_para_analise_sem_mover_nada(fluxo):
    _, email = ouvir(fluxo.http.app, fluxo.ctx)
    pid, _ = preso(fluxo)
    antes = fluxo.ctx.ledger.lancamentos(pid)
    assert na_fila(fluxo) == []
    r = ausente(fluxo, pid)
    assert r.status_code == 409 and r.json()["detail"] == regras.ENCAMINHADO_PARA_ANALISE
    item = caso(fluxo, pid)
    assert (item.status, item.registrada_em, item.justificativa_ate) == ("em_analise", None, None)
    (na_lista,) = na_fila(fluxo)
    assert na_lista["pedido_id"] == pid and na_lista["status"] == "em_analise"
    assert na_lista["registrada_em"] is None and na_lista["chegada_em"]
    nada_se_moveu(fluxo, pid, antes)
    assert enviados(email, "Justifique a ausência") == []
    assert justificar(fluxo, pid).status_code == 409  # não há prazo de justificativa
    for _ in range(2):  # repetir não duplica nem muda o caso
        assert ausente(fluxo, pid).status_code == 409
    assert caso(fluxo, pid) == item and len(na_fila(fluxo)) == 1
    fluxo.amb.relogio.avancar(days=5)  # nenhuma rotina decide, cancela ou marca falta
    agendador(fluxo).rodar_uma_vez()
    nada_se_moveu(fluxo, pid, antes)


def test_oito_tentativas_juntas_um_so_caso(fluxo):
    pid, _ = preso(fluxo)
    antes = fluxo.ctx.ledger.lancamentos(pid)
    codigos, barreira = [], threading.Barrier(8)

    def tentar():
        barreira.wait()
        codigos.append(ausente(fluxo, pid).status_code)

    fios = [threading.Thread(target=tentar) for _ in range(8)]
    [x.start() for x in fios]
    [x.join(60) for x in fios]
    assert codigos == [409] * 8 and len(na_fila(fluxo)) == 1
    nada_se_moveu(fluxo, pid, antes)


@pytest.mark.parametrize("atraso", [timedelta(), timedelta(minutes=30, seconds=1)])
def test_analista_so_encerra_sem_retencao_e_o_valor_volta_inteiro(fluxo, atraso):
    pid, cobranca = preso(fluxo, atraso)
    assert ausente(fluxo, pid).status_code == 409
    antes = fluxo.ctx.ledger.lancamentos(pid)
    for corpo in (
        RETENCAO,
        RETENCAO | {"retencao_centavos": 1},
        {"aceitar_justificativa": True},
    ):
        r = painel(fluxo, pid, **corpo)
        assert r.status_code == 409 and "sem retenção" in r.json()["detail"], r.text
    assert painel(fluxo, pid, quem="t-financeiro").status_code == 403
    nada_se_moveu(fluxo, pid, antes)
    r = painel(fluxo, pid)
    assert r.status_code == 200, r.text
    assert estado(fluxo, pid) is Estado.CANCELADO and custodia(fluxo, pid) == 0
    assert total_estornado(fluxo, cobranca) == VALOR
    assert fluxo.ctx.ledger.saldo_da_conta(a_liberar(PROFISSIONAL.id), pid) == 0
    assert Acao.REGISTRAR_AUSENCIA not in [e.acao for e in fluxo.ctx.pedidos.eventos(pid)]
    assert painel(fluxo, pid).status_code == 409 and na_fila(fluxo) == []
    assert total_estornado(fluxo, cobranca) == VALOR


@pytest.mark.parametrize("caminho", ["acao_cancelar", "desistir"])
@pytest.mark.parametrize("atraso", [timedelta(), timedelta(minutes=30, seconds=1)])
def test_o_cliente_continua_podendo_cancelar_com_o_caso_encaminhado(fluxo, caminho, atraso):
    pid, cobranca = preso(fluxo, atraso)
    assert ausente(fluxo, pid).status_code == 409
    r = cancelar_pelo(fluxo, pid, caminho)
    assert r.status_code == 200, r.text
    assert total_estornado(fluxo, cobranca) == VALOR and custodia(fluxo, pid) == 0
    assert painel(fluxo, pid).status_code == 409 and na_fila(fluxo) == []
    assert total_estornado(fluxo, cobranca) == VALOR


def test_com_o_codigo_o_check_in_segue_valendo(fluxo):
    pid, _ = preso(fluxo)
    assert ausente(fluxo, pid).status_code == 409
    codigo = fluxo.ctx.pedidos.obter(pid).codigo_inicio
    r = fluxo.acao(pid, "fazer_check_in", "t-prof", prova(fluxo) | {"codigo_inicio": codigo})
    assert r.status_code == 200, r.text
    assert estado(fluxo, pid) is Estado.EM_ANDAMENTO and na_fila(fluxo) == []
    assert painel(fluxo, pid).status_code == 409


def test_antes_da_espera_nao_encaminha(fluxo):
    pid, _ = remarcado_para_longe(fluxo)
    fluxo.amb.relogio.agora = DIA
    assert chegar(fluxo, pid).status_code == 200
    responde(fluxo, pid)
    fluxo.amb.relogio.agora = DIA + timedelta(minutes=19, seconds=59)
    r = ausente(fluxo, pid)
    assert r.status_code == 409 and "Espere" in r.json()["detail"]
    assert caso(fluxo, pid).status == "aguardando_espera" and na_fila(fluxo) == []
    fluxo.amb.relogio.agora = DIA + timedelta(minutes=20)
    assert ausente(fluxo, pid).json()["detail"] == regras.ENCAMINHADO_PARA_ANALISE


def test_sem_resposta_depois_da_chegada_o_fluxo_de_ausencia_e_o_de_antes(fluxo):
    pid, _ = remarcado_para_longe(fluxo)
    fluxo.amb.relogio.agora = DIA
    assert chegar(fluxo, pid).status_code == 200
    fluxo.amb.relogio.avancar(minutes=20)
    assert ausente(fluxo, pid).status_code == 200
    assert ver(fluxo, pid).json()["status"] == "aguardando_justificativa"
    assert cancelar_pelo(fluxo, pid, "desistir").status_code == 409  # ausência registrada


def test_o_cancelamento_do_cliente_confere_a_ausencia_com_a_trava(fluxo, monkeypatch):
    pid, _ = preso(fluxo)
    vistos = []
    original = regras.barrar_cancelamento

    def conferir(*args):
        vistos.append(ausencia_base._TRAVA_EM_MEMORIA._is_owned())
        return original(*args)

    monkeypatch.setattr(regras, "barrar_cancelamento", conferir)
    assert cancelar_pelo(fluxo, pid, "acao_cancelar").status_code == 200
    assert vistos == [True]
