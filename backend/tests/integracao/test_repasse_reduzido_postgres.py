"""BE-67 no Postgres local: o repasse reduzido respeita as restrições do banco (valores
imutáveis, congelado com disputa) e grava junto com o lançamento."""

# ruff: noqa: F811 - o parâmetro com nome da fixture importada é do pytest

from __future__ import annotations

import threading
import uuid
from datetime import UTC, datetime, timedelta

import pytest

from trato.api.repositorios import Repasse
from trato.financeiro.ledger import Livro, a_liberar, repartir_custodia
from trato.pagamentos.provedor import TipoEvento

from .test_compensacao_postgres import concluido, zerar
from .test_disputa_painel_postgres import decidir, em_disputa, equipe  # noqa: F401 - fixture
from .test_pagamento_postgres import (  # noqa: F401 - `pg` e `migrations_novas` são fixtures
    VALOR_ORCAMENTO,
    linhas,
    migrations_novas,
    pg,
    webhook,
)

pytestmark = pytest.mark.integracao

PARTE = VALOR_ORCAMENTO // 4
SQL = (
    "select r.status, r.valor_liquido_centavos, r.congelado_por_disputa_id::text "
    "from public.repasses r join public.contratos c on c.id = r.contrato_id "
    "where c.pedido_id = %s order by r.criado_em, r.id"
)


def registros(c, pid):
    return [(s, int(v)) for s, v, _ in linhas(c, SQL, (pid,))]


def resta(c, pid):
    contexto = c.pagto[1]
    prof = contexto.pedidos.obter(pid).profissional_id
    return contexto.ledger.saldo_da_conta(a_liberar(prof), pid)


def reembolsar(c, cobranca, total):
    r = webhook(
        c,
        TipoEvento.ESTORNO_CONFIRMADO,
        cobranca,
        evento_id=f"evt_{uuid.uuid4().hex}",
        valor_centavos=total,
    )
    assert r.status_code == 200, r.text


@pytest.mark.parametrize("total", [PARTE, VALOR_ORCAMENTO])
def test_parcial_e_total_com_reenvio(pg, equipe, total):
    zerar(pg)
    pid = concluido(pg)
    (cobranca,) = pg.pagto[2].cobrancas.do_pedido(pid)
    assert registros(pg, pid) == [("agendado", VALOR_ORCAMENTO)]
    for _ in range(2):
        reembolsar(pg, cobranca.id, total)
    esperado = [("estornado", VALOR_ORCAMENTO)]
    if total < VALOR_ORCAMENTO:
        esperado.append(("agendado", VALOR_ORCAMENTO - total))
    assert registros(pg, pid) == esperado
    assert resta(pg, pid) == VALOR_ORCAMENTO - total


def test_falha_no_ajuste_desfaz_o_lancamento(pg, equipe, monkeypatch):
    zerar(pg)
    pid = concluido(pg)
    contexto = pg.pagto[1]
    (cobranca,) = pg.pagto[2].cobrancas.do_pedido(pid)
    antes = contexto.ledger.lancamentos(pid)

    def falha(*_):
        raise RuntimeError("falha no meio")

    with monkeypatch.context() as m:
        m.setattr(contexto.repasses, "reduzir", falha)
        with pytest.raises(RuntimeError):
            reembolsar(pg, cobranca.id, PARTE)
    assert contexto.ledger.lancamentos(pid) == antes
    assert registros(pg, pid) == [("agendado", VALOR_ORCAMENTO)]


def test_oito_reducoes_juntas_criam_um_so(pg, equipe):
    zerar(pg)
    pid = concluido(pg)
    barreira, erros = threading.Barrier(8), []

    def reduzir():
        barreira.wait()
        try:
            pg.pagto[1].repasses.reduzir(pid, VALOR_ORCAMENTO - PARTE)
        except Exception as erro:  # noqa: BLE001 - conferido abaixo
            erros.append(erro)

    fios = [threading.Thread(target=reduzir) for _ in range(8)]
    [x.start() for x in fios]
    [x.join(60) for x in fios]
    assert erros == []
    assert registros(pg, pid) == [
        ("estornado", VALOR_ORCAMENTO),
        ("agendado", VALOR_ORCAMENTO - PARTE),
    ]


def test_congelado_continua_congelado_com_a_mesma_disputa(pg, equipe):
    zerar(pg)
    contexto = pg.pagto[1]
    pid, _ = em_disputa(pg)
    prof = contexto.pedidos.obter(pid).profissional_id
    livro = Livro()
    livro.lancar_varios(list(contexto.ledger.lancamentos(pid)))
    antes = len(livro.lancamentos)
    repartir_custodia(livro, pid, prof, 0, f"teste:{pid}:rep", datetime.now(UTC))
    contexto.ledger.lancar_varios(list(livro.lancamentos[antes:]))
    antigo = contexto.repasses.criar(
        Repasse(
            pedido_id=pid,
            profissional_id=prof,
            valor_bruto_centavos=VALOR_ORCAMENTO,
            taxa_centavos=0,
            valor_liquido_centavos=VALOR_ORCAMENTO,
            gatilho="decisao_disputa",
            chave=f"teste:{pid}:repasse",
        )
    )
    ((disputa,),) = linhas(
        pg,
        "select d.id::text from public.disputas d join public.contratos c "
        "on c.id = d.contrato_id where c.pedido_id = %s",
        (pid,),
    )
    contexto.repasses.congelar(antigo.id, disputa)
    novo = contexto.repasses.reduzir(pid, VALOR_ORCAMENTO - PARTE)
    assert novo is not None and novo.status == "congelado"
    assert [tuple(x) for x in linhas(pg, SQL, (pid,))] == [
        ("estornado", VALOR_ORCAMENTO, disputa),
        ("congelado", VALOR_ORCAMENTO - PARTE, disputa),
    ]
    assert contexto.repasses.reduzir(pid, VALOR_ORCAMENTO - PARTE) is None


def test_com_transferencia_pedida_nao_e_tocado(pg, equipe):
    zerar(pg)
    pid = concluido(pg)
    contexto = pg.pagto[1]
    (antigo,) = contexto.repasses.do_pedido(pid)
    contexto.repasses.vincular_transferencia(antigo.id, f"tr_{uuid.uuid4().hex}")
    assert contexto.repasses.reduzir(pid, 1) is None
    assert registros(pg, pid) == [("agendado", VALOR_ORCAMENTO)]


def liquidar(c, cobranca, repasse_id, valor):
    ref = f"po_{uuid.uuid4().hex}"
    r = webhook(
        c,
        TipoEvento.LIQUIDACAO,
        cobranca,
        evento_id=f"evt_{ref}",
        repasse_id=repasse_id,
        objeto_id=ref,
        valor_centavos=valor,
    )
    assert r.status_code == 200, r.text


def test_reducao_concorrente_espera_a_liquidacao_confirmar(pg, equipe, monkeypatch):
    zerar(pg)
    pid = concluido(pg)
    contexto = pg.pagto[1]
    (cobranca,) = pg.pagto[2].cobrancas.do_pedido(pid)
    (antigo,) = contexto.repasses.do_pedido(pid)
    original = contexto.repasses.vincular_transferencia
    fios, esperando, criados, erros = [], [], [], []

    def reduzir():
        try:
            criados.append(contexto.repasses.reduzir(pid, 0))
        except Exception as erro:  # noqa: BLE001 - conferido abaixo
            erros.append(erro)

    def com_reducao_ao_lado(repasse_id, ref):
        fio = threading.Thread(target=reduzir)
        fio.start()
        fio.join(1)
        esperando.append(fio.is_alive())
        fios.append(fio)
        original(repasse_id, ref)

    with monkeypatch.context() as m:
        m.setattr(contexto.repasses, "vincular_transferencia", com_reducao_ao_lado)
        liquidar(pg, cobranca.id, antigo.id, VALOR_ORCAMENTO)
    fios[0].join(60)
    assert esperando == [True] and criados == [None] and erros == []
    assert registros(pg, pid) == [("liberado", VALOR_ORCAMENTO)]
    assert resta(pg, pid) == 0


def test_substituido_antes_da_trava_nao_lanca(pg, equipe, monkeypatch):
    zerar(pg)
    pid = concluido(pg)
    contexto = pg.pagto[1]
    (cobranca,) = pg.pagto[2].cobrancas.do_pedido(pid)
    (antigo,) = contexto.repasses.do_pedido(pid)
    original, feito = contexto.repasses.obter, []

    def releitura_depois_da_reducao(repasse_id):
        if not feito:  # a primeira releitura (já sob a trava) vê o que mudou
            feito.append(True)
            contexto.repasses.reduzir(pid, VALOR_ORCAMENTO - PARTE)
        return original(repasse_id)

    antes = contexto.ledger.lancamentos(pid)
    with monkeypatch.context() as m:
        m.setattr(contexto.repasses, "obter", releitura_depois_da_reducao)
        liquidar(pg, cobranca.id, antigo.id, VALOR_ORCAMENTO)
    assert contexto.ledger.lancamentos(pid) == antes
    assert registros(pg, pid)[0] == ("estornado", VALOR_ORCAMENTO)
    assert contexto.repasses.obter(antigo.id).provedor_transferencia_id is None


def congelado_pela_disputa(c) -> tuple[str, str, str]:
    """Disputa aberta de verdade e um repasse do valor inteiro congelado por ela."""
    contexto = c.pagto[1]
    pid, cobranca = em_disputa(c)
    prof = contexto.pedidos.obter(pid).profissional_id
    livro = Livro()
    livro.lancar_varios(list(contexto.ledger.lancamentos(pid)))
    antes = len(livro.lancamentos)
    repartir_custodia(livro, pid, prof, 0, f"teste:{pid}:rep", datetime.now(UTC))
    contexto.ledger.lancar_varios(list(livro.lancamentos[antes:]))
    antigo = contexto.repasses.criar(
        Repasse(
            pedido_id=pid,
            profissional_id=prof,
            valor_bruto_centavos=VALOR_ORCAMENTO,
            taxa_centavos=0,
            valor_liquido_centavos=VALOR_ORCAMENTO,
            gatilho="decisao_disputa",
            chave=f"teste:{pid}:repasse",
        )
    )
    ((disputa,),) = linhas(
        c,
        "select d.id::text from public.disputas d join public.contratos c "
        "on c.id = d.contrato_id where c.pedido_id = %s",
        (pid,),
    )
    contexto.repasses.congelar(antigo.id, disputa)
    return pid, cobranca, disputa


@pytest.mark.parametrize(("esta", "esperado"), [(True, "agendado"), (False, "congelado")])
def test_so_a_decisao_da_propria_disputa_solta(pg, equipe, esta, esperado):
    zerar(pg)
    contexto = pg.pagto[1]
    pid, _, disputa = congelado_pela_disputa(pg)
    aberta_em = contexto.disputas.obter(pid).aberta_em
    encerrando = aberta_em if esta else aberta_em - timedelta(days=9)
    novo = contexto.repasses.reduzir(pid, VALOR_ORCAMENTO - PARTE, encerrando)
    assert novo is not None and novo.status == esperado
    assert [tuple(x) for x in linhas(pg, SQL, (pid,))][-1] == (
        esperado,
        VALOR_ORCAMENTO - PARTE,
        disputa if esperado == "congelado" else None,
    )


def test_decisao_pela_rota_nao_deixa_o_repasse_preso(pg, equipe):
    zerar(pg)
    pid, _, _ = congelado_pela_disputa(pg)
    r = decidir(pg, pid, "med_a", "reembolso_parcial", valor_cliente_centavos=PARTE)
    assert r.status_code == 200, r.text
    vivos = [(s, v) for s, v in registros(pg, pid) if s != "estornado"]
    assert vivos == [("agendado", VALOR_ORCAMENTO - PARTE)]
    assert resta(pg, pid) == VALOR_ORCAMENTO - PARTE
