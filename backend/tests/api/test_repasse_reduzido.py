"""BE-67 (Termos 6.7): reembolso que reduz o 'a liberar' ajusta o repasse agendado."""

# ruff: noqa: F811 - o parâmetro com nome da fixture importada é do pytest

from __future__ import annotations

import threading
from dataclasses import replace
from datetime import timedelta

import pytest
from test_fluxo_pagamento_e2e import VALOR, Fluxo, fluxo  # noqa: F401 - fixtures

from trato.disputas import Disputa
from trato.disputas.maquina import Estado as EstadoDisputa
from trato.disputas.maquina import Motivo
from trato.financeiro.ledger import a_liberar, liberado, registrar_cobranca
from trato.pagamentos.provedor import TipoEvento

PARTE = VALOR // 4


def concluido(f: Fluxo) -> tuple[str, str]:
    pid = f.ate_em_confirmacao()
    cobranca = f.servico.cobrancas.do_pedido(pid)[0].id
    f.concluir(pid)
    return pid, cobranca


def reembolso(f: Fluxo, cobranca: str, total: int, evento: str):
    """`charge.refunded`: `total` é o acumulado já devolvido pelo provedor."""
    r = f.webhook(TipoEvento.ESTORNO_CONFIRMADO, cobranca, valor_centavos=total, evento_id=evento)
    assert r.status_code == 200, r.text


def repasses(f: Fluxo, pid: str) -> list[tuple[str, int]]:
    return [(r.status, r.valor_liquido_centavos) for r in f.ctx.repasses.do_pedido(pid)]


def prof(f: Fluxo, pid: str) -> str:
    return f.ctx.pedidos.obter(pid).profissional_id


def resta(f: Fluxo, pid: str) -> int:
    return f.ctx.ledger.saldo_da_conta(a_liberar(prof(f, pid)), pid)


def test_parcial_substitui_e_o_reenvio_nao_repete(fluxo):
    pid, cobranca = concluido(fluxo)
    assert repasses(fluxo, pid) == [("agendado", VALOR)]
    antes = fluxo.ctx.ledger.lancamentos(pid)
    for evento in ("evt_1", "evt_1", "evt_1_de_novo"):  # o mesmo e outro com o mesmo total
        reembolso(fluxo, cobranca, PARTE, evento)
    assert repasses(fluxo, pid) == [("estornado", VALOR), ("agendado", VALOR - PARTE)]
    assert resta(fluxo, pid) == VALOR - PARTE
    antigo, novo = fluxo.ctx.repasses.do_pedido(pid)
    assert novo.chave == f"reducao/{antigo.id}" and novo.taxa_centavos == 0
    assert novo.valor_bruto_centavos == novo.valor_liquido_centavos
    assert antigo.valor_liquido_centavos == VALOR  # o registro antigo não muda de valor
    assert fluxo.ctx.ledger.lancamentos(pid)[: len(antes)] == antes  # livro só acrescenta
    reembolso(fluxo, cobranca, 2 * PARTE, "evt_2")  # segundo parcial substitui o novo
    assert repasses(fluxo, pid) == [
        ("estornado", VALOR),
        ("estornado", VALOR - PARTE),
        ("agendado", VALOR - 2 * PARTE),
    ]


def test_total_nao_cria_repasse_novo(fluxo):
    pid, cobranca = concluido(fluxo)
    reembolso(fluxo, cobranca, VALOR, "evt_total")
    assert repasses(fluxo, pid) == [("estornado", VALOR)] and resta(fluxo, pid) == 0


def test_um_centavo_de_resto(fluxo):
    pid, cobranca = concluido(fluxo)
    reembolso(fluxo, cobranca, VALOR - 1, "evt_quase")
    assert repasses(fluxo, pid) == [("estornado", VALOR), ("agendado", 1)]


def test_oito_reducoes_juntas_criam_um_so(fluxo):
    pid, _ = concluido(fluxo)
    barreira = threading.Barrier(8)

    def reduzir():
        barreira.wait()
        fluxo.ctx.repasses.reduzir(pid, VALOR - PARTE)

    fios = [threading.Thread(target=reduzir) for _ in range(8)]
    [x.start() for x in fios]
    [x.join(30) for x in fios]
    assert repasses(fluxo, pid) == [("estornado", VALOR), ("agendado", VALOR - PARTE)]


def test_congelado_continua_congelado(fluxo):
    pid, cobranca = concluido(fluxo)
    (antigo,) = fluxo.ctx.repasses.do_pedido(pid)
    fluxo.ctx.repasses.congelar(antigo.id, "disputa-1")
    reembolso(fluxo, cobranca, PARTE, "evt_congelado")
    assert repasses(fluxo, pid) == [("estornado", VALOR), ("congelado", VALOR - PARTE)]


@pytest.mark.parametrize("situacao", ["liberado", "com_transferencia"])
def test_o_que_ja_foi_liberado_ou_transferido_nao_e_tocado(fluxo, situacao):
    pid, _ = concluido(fluxo)
    (antigo,) = fluxo.ctx.repasses.do_pedido(pid)
    if situacao == "liberado":
        fluxo.ctx.repasses.marcar_liberado(antigo.id, "lanc-1", fluxo.ctx.agora())
    else:
        fluxo.ctx.repasses.vincular_transferencia(antigo.id, "tr_1")
    antes = fluxo.ctx.repasses.do_pedido(pid)
    assert fluxo.ctx.repasses.reduzir(pid, VALOR - PARTE) is None
    assert fluxo.ctx.repasses.do_pedido(pid) == antes


def test_o_valor_ja_pedido_ao_parceiro_fica_reservado(fluxo):
    pid, _ = concluido(fluxo)
    (original,) = fluxo.ctx.repasses.do_pedido(pid)
    fluxo.ctx.repasses.vincular_transferencia(original.id, "tr_1")
    outro = replace(
        original, id="rep-2", chave="outro", provedor_transferencia_id=None,
        valor_bruto_centavos=PARTE, valor_liquido_centavos=PARTE,
    )  # fmt: skip
    fluxo.ctx.repasses.criar(outro)
    fluxo.ctx.repasses.reduzir(pid, VALOR + 100)  # além do já pedido, só restam 100
    assert repasses(fluxo, pid) == [("agendado", VALOR), ("estornado", PARTE), ("agendado", 100)]


def test_divisao_nova_nao_soma_com_o_repasse_antigo(fluxo):
    """O caminho do painel cria um repasse com o valor mantido: o antigo não pode seguir
    agendado, ou os dois somariam mais que o 'a liberar'."""
    pid, _ = concluido(fluxo)
    pedido = fluxo.ctx.pedidos.obter(pid)
    for _ in range(2):
        with fluxo.ctx.transacao():
            fluxo.servico.aplicar_dinheiro(
                fluxo.ctx, pedido, operacao="teste_parcial", devolver_ao_cliente=PARTE,
                repartir=True, gatilho="decisao_disputa",
            )  # fmt: skip
    vivos = [r for r in fluxo.ctx.repasses.do_pedido(pid) if r.status == "agendado"]
    assert sum(r.valor_liquido_centavos for r in vivos) == resta(fluxo, pid) == VALOR - PARTE
    assert len(vivos) == 1


def test_devolucao_com_custodia_nova_nao_deixa_o_repasse_antigo_somando(fluxo):
    """A mesma operação devolve uma parte e reparte custódia que ainda não tinha ido para o
    profissional: o saldo 'a liberar' sobe, mas o antigo não pode somar com o novo."""
    pid, _ = concluido(fluxo)
    pedido = fluxo.ctx.pedidos.obter(pid)
    extra = VALOR // 2
    registrar_cobranca(fluxo.ctx.ledger.livro, pid, extra, "extra", fluxo.ctx.agora())
    with fluxo.ctx.transacao():
        fluxo.servico.aplicar_dinheiro(
            fluxo.ctx, pedido, operacao="teste_com_custodia", devolver_ao_cliente=PARTE,
            repartir=True, gatilho="decisao_disputa",
        )  # fmt: skip
    assert resta(fluxo, pid) == VALOR + extra - PARTE > VALOR  # o saldo subiu
    vivos = [r for r in fluxo.ctx.repasses.do_pedido(pid) if r.status == "agendado"]
    assert sum(r.valor_liquido_centavos for r in vivos) == resta(fluxo, pid)


def test_liquidacao_do_antigo_vai_para_revisao_e_a_do_novo_libera(fluxo):
    pid, cobranca = concluido(fluxo)
    reembolso(fluxo, cobranca, PARTE, "evt_r")
    antigo, novo = fluxo.ctx.repasses.do_pedido(pid)
    antes = fluxo.ctx.ledger.lancamentos(pid)
    r = fluxo.webhook(
        TipoEvento.LIQUIDACAO, cobranca, repasse_id=antigo.id, objeto_id="po_antigo",
        valor_centavos=VALOR, evento_id="evt_antigo",
    )  # fmt: skip
    assert r.status_code == 200, r.text
    assert fluxo.ctx.ledger.lancamentos(pid) == antes
    assert any("substituído" in m for _, m in fluxo.ctx.eventos_webhook.em_revisao())
    r = fluxo.webhook(
        TipoEvento.LIQUIDACAO, cobranca, repasse_id=novo.id, objeto_id="po_novo",
        valor_centavos=VALOR - PARTE, evento_id="evt_novo",
    )  # fmt: skip
    assert r.status_code == 200, r.text
    assert resta(fluxo, pid) == 0
    assert fluxo.ctx.ledger.saldo_da_conta(liberado(prof(fluxo, pid)), pid) == VALOR - PARTE
    assert repasses(fluxo, pid) == [("estornado", VALOR), ("liberado", VALOR - PARTE)]


# --- liquidação e redução ao mesmo tempo -------------------------------------------------------


def liquidar(f: Fluxo, cobranca: str, repasse_id: str, valor: int, ref: str):
    r = f.webhook(
        TipoEvento.LIQUIDACAO, cobranca, repasse_id=repasse_id, objeto_id=ref,
        valor_centavos=valor, evento_id=f"evt_{ref}",
    )  # fmt: skip
    assert r.status_code == 200, r.text


def revisoes(f: Fluxo) -> str:
    return " | ".join(m for _, m in f.ctx.eventos_webhook.em_revisao())


def test_substituido_entre_a_primeira_leitura_e_a_trava_nao_lanca(fluxo, monkeypatch):
    pid, cobranca = concluido(fluxo)
    (antigo,) = fluxo.ctx.repasses.do_pedido(pid)
    original, feito, depois = fluxo.ctx.repasses.sob_trava, [], []

    def com_reembolso_no_meio(pedido_id):
        if not feito:  # um reembolso confirma depois de a liquidação já ter achado o repasse
            feito.append(True)
            reembolso(fluxo, cobranca, PARTE, "evt_no_meio")
            depois.append(fluxo.ctx.ledger.lancamentos(pid))
        return original(pedido_id)

    monkeypatch.setattr(fluxo.ctx.repasses, "sob_trava", com_reembolso_no_meio)
    liquidar(fluxo, cobranca, antigo.id, VALOR, "po_corrida")
    assert fluxo.ctx.ledger.lancamentos(pid) == depois[0]  # a liquidação não lançou nada
    assert "substituído" in revisoes(fluxo)
    assert repasses(fluxo, pid) == [("estornado", VALOR), ("agendado", VALOR - PARTE)]
    assert fluxo.ctx.repasses.obter(antigo.id).provedor_transferencia_id is None


def test_reducao_espera_a_liquidacao_terminar(fluxo, monkeypatch):
    pid, cobranca = concluido(fluxo)
    (antigo,) = fluxo.ctx.repasses.do_pedido(pid)
    original = fluxo.ctx.repasses.vincular_transferencia
    fios, esperando, criados = [], [], []

    def com_reducao_ao_lado(repasse_id, ref):
        fio = threading.Thread(target=lambda: criados.append(fluxo.ctx.repasses.reduzir(pid, 0)))
        fio.start()
        fio.join(0.5)
        esperando.append(fio.is_alive())
        fios.append(fio)
        original(repasse_id, ref)

    monkeypatch.setattr(fluxo.ctx.repasses, "vincular_transferencia", com_reducao_ao_lado)
    liquidar(fluxo, cobranca, antigo.id, VALOR, "po_lado")
    fios[0].join(30)
    assert esperando == [True] and criados == [None]
    assert repasses(fluxo, pid) == [("liberado", VALOR)]
    assert fluxo.ctx.ledger.saldo_da_conta(liberado(prof(fluxo, pid)), pid) == VALOR


def test_repasse_congelado_nao_e_liquidado(fluxo):
    pid, cobranca = concluido(fluxo)
    (antigo,) = fluxo.ctx.repasses.do_pedido(pid)
    fluxo.ctx.repasses.congelar(antigo.id, "disputa-1")
    antes = fluxo.ctx.ledger.lancamentos(pid)
    liquidar(fluxo, cobranca, antigo.id, VALOR, "po_frio")
    assert fluxo.ctx.ledger.lancamentos(pid) == antes
    assert "com status congelado" in revisoes(fluxo)
    assert repasses(fluxo, pid) == [("congelado", VALOR)]
    assert fluxo.ctx.repasses.obter(antigo.id).provedor_transferencia_id is None


@pytest.mark.parametrize("status", ["congelado", "estornado"])
def test_so_o_agendado_recebe_transferencia(fluxo, status):
    pid, _ = concluido(fluxo)
    (antigo,) = fluxo.ctx.repasses.do_pedido(pid)
    if status == "congelado":
        fluxo.ctx.repasses.congelar(antigo.id, "disputa-1")
    else:
        fluxo.ctx.repasses.reduzir(pid, 0)
    fluxo.ctx.repasses.vincular_transferencia(antigo.id, "tr_x")
    assert fluxo.ctx.repasses.obter(antigo.id).provedor_transferencia_id is None


# --- congelamento herdado ----------------------------------------------------------------------


@pytest.mark.parametrize(
    ("estado", "decidindo", "esperado"),
    [
        (EstadoDisputa.EM_ANALISE, "esta", "agendado"),  # a disputa sendo decidida solta
        (EstadoDisputa.DECIDIDA, None, "agendado"),  # já encerrada
        (EstadoDisputa.EM_ANALISE, None, "congelado"),  # reembolso comum com disputa aberta
        (EstadoDisputa.EM_ANALISE, "outra", "congelado"),  # decisão de outra não solta esta
    ],
)
def test_congelamento_so_passa_adiante_com_a_disputa_aberta(fluxo, estado, decidindo, esperado):
    pid, _ = concluido(fluxo)
    (antigo,) = fluxo.ctx.repasses.do_pedido(pid)
    aberta_em = fluxo.ctx.agora()
    fluxo.ctx.disputas.salvar(
        pid,
        Disputa(
            valor_congelado=VALOR,
            motivo=next(iter(Motivo)),
            aberta_em=aberta_em,
            prazos=None,
            estado=estado,
        ),  # fmt: skip
    )
    fluxo.ctx.repasses.congelar(antigo.id, "disputa-1")
    encerrando = {"esta": aberta_em, "outra": aberta_em - timedelta(days=9), None: None}[decidindo]
    novo = fluxo.ctx.repasses.reduzir(pid, VALOR - PARTE, encerrando)
    assert novo is not None and novo.status == esperado
