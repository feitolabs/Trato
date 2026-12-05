"""BE-EMU-1: check-in só no dia da visita (America/Sao_Paulo) e a lista diz quantos orçamentos há."""

from __future__ import annotations

from datetime import datetime, timedelta

import pytest
from conftest import AGORA, cab
from test_contraproposta import _pedido_com_orcamento
from test_recorrencias import _executor

from trato.agendador.executor import Adiada, ExecutorContexto
from trato.api.admin.repositorios import FiltroAuditoria
from trato.api.checkin_offline import PREFIXO_ASSUNTO
from trato.financeiro.periodo import BRASILIA
from trato.pedidos import estados
from trato.pedidos.estados import Acao, Ator, Estado, Janela, Papel, Pedido, PrazosPedido
from trato.persistencia.sac import Filtro
from trato.rotinas.regras import AcaoRotina, TipoAcaoRotina

VISITA = datetime(2026, 12, 7, 9, 0, tzinfo=BRASILIA)


def _check_in(agora: datetime):
    pedido = Pedido(
        "p", "c", agora - timedelta(days=9), estado=Estado.AGENDADO, profissional_id="pro",
        janela=Janela(VISITA, VISITA + timedelta(hours=2)), codigo_inicio="1234", remoto=True,
    )  # fmt: skip
    prova = estados.ProvaCheckIn(foto=None, localizacao=None, codigo_inicio="1234")
    return estados.transicionar(
        pedido, Acao.FAZER_CHECK_IN, Ator(Papel.PROFISSIONAL, "pro"), agora, prova, PrazosPedido()
    )


@pytest.mark.parametrize(
    "agora",
    [
        datetime(2026, 12, 5, 15, 38, tzinfo=BRASILIA),  # o caso do relatório
        datetime(2026, 12, 6, 23, 59, tzinfo=BRASILIA),
        datetime(2026, 12, 8, 0, 0, tzinfo=BRASILIA),
    ],
)
def test_check_in_fora_do_dia_e_recusado(agora):
    with pytest.raises(estados.ForaDoPrazo, match="07/12/2026"):
        _check_in(agora)


@pytest.mark.parametrize(
    "agora",
    [
        datetime(2026, 12, 7, 0, 0, tzinfo=BRASILIA),
        VISITA,
        datetime(2026, 12, 7, 23, 59, tzinfo=BRASILIA),
        datetime.fromisoformat("2026-12-08T02:00:00+00:00"),  # ainda 07/12 em São Paulo
    ],
)
def test_check_in_no_dia_da_visita(agora):
    assert _check_in(agora).pedido.estado is Estado.EM_ANDAMENTO


def test_lista_do_cliente_conta_os_orcamentos_recebidos(amb):
    _pedido_com_orcamento(amb)
    (item,) = amb.cliente.get("/v1/pedidos", headers=cab("t-cliente")).json()
    assert item["estado"] == "aberto" and item["orcamentos_recebidos"] == 1
    um = amb.cliente.get("/v1/pedidos/ped-1", headers=cab("t-cliente")).json()
    assert um["orcamentos_recebidos"] == 1


def test_pela_rota_o_check_in_antecipado_e_409_com_a_data(amb):
    inicio = datetime(2026, 12, 7, 9, 0, tzinfo=BRASILIA)
    amb.semear_pedido(
        Estado.AGENDADO,
        codigo_inicio="1234",
        remoto=True,
        janela=Janela(inicio, inicio + timedelta(hours=2)),
    )
    r = amb.cliente.post(
        "/v1/pedidos/ped-1/acoes/fazer_check_in",
        json={"prova": {"codigo_inicio": "1234"}},
        headers=cab("t-prof"),
    )
    assert r.status_code == 409, r.text
    assert "07/12/2026" in r.json()["detail"]
    assert amb.contexto.pedidos.obter("ped-1").estado is Estado.AGENDADO


# --- reenvio sem internet -----------------------------------------------------------------

INICIO_AGENDADO = datetime(2026, 10, 28, 9, 0, tzinfo=BRASILIA)  # ontem para o relógio do teste


def _visita_de_ontem(amb, **campos):
    return amb.semear_pedido(
        Estado.AGENDADO,
        codigo_inicio="1234",
        remoto=True,
        janela=Janela(INICIO_AGENDADO, INICIO_AGENDADO + timedelta(hours=2)),
        **campos,
    )


def _reenviar(amb, codigo="1234", offline=True):
    prova = {"codigo_inicio": codigo}
    if offline:
        prova["offline_capturada_em"] = (AGORA - timedelta(hours=20)).isoformat()
    return amb.cliente.post(
        "/v1/pedidos/ped-1/acoes/fazer_check_in", json={"prova": prova}, headers=cab("t-prof")
    )


def _chamados(amb):
    return amb.contexto.sac.listar(Filtro(pedido_id="ped-1"), 10, 0)[0]


def _falta_automatica(amb, agora=AGORA):
    falta = AcaoRotina(TipoAcaoRotina.TRANSICIONAR, "ped-1", "falta:ped-1", Acao.REGISTRAR_AUSENCIA)
    try:
        ExecutorContexto(amb.contexto, None).executar(falta, agora)
    except Adiada:
        pass
    return amb.contexto.pedidos.obter("ped-1").estado


def test_reenvio_depois_do_dia_vira_caso_e_segura_a_falta_automatica(amb):
    _visita_de_ontem(amb)
    r = _reenviar(amb)
    assert (r.status_code, r.json()["codigo"]) == (409, "checkin_offline_em_analise"), r.text
    assert "SAC" in r.json()["detail"] and "22.3" in r.json()["detail"]
    assert _reenviar(amb).json()["protocolo"] == r.json()["protocolo"]  # repetir não duplica
    (chamado,) = _chamados(amb)
    assert chamado.prioridade == "alta" and chamado.protocolo == r.json()["protocolo"]
    assert amb.contexto.extras["evidencias_offline"][0]["pedido_id"] == "ped-1"
    assert _falta_automatica(amb) is Estado.AGENDADO


def test_sem_caso_a_falta_automatica_segue(amb):
    _visita_de_ontem(amb)
    r = _reenviar(amb, offline=False)  # online: recusado, sem caso
    assert r.status_code == 409 and "SAC" in r.json()["detail"], r.text
    assert _reenviar(amb, codigo="9999").status_code == 422  # código errado não abre caso
    assert _chamados(amb) == []
    assert _falta_automatica(amb) is Estado.CANCELADO


def test_reenvio_depois_da_falta_ja_registrada_tambem_vai_ao_analista(amb):
    _visita_de_ontem(amb)
    assert _falta_automatica(amb) is Estado.CANCELADO
    r = _reenviar(amb)
    assert (r.status_code, r.json()["codigo"]) == (409, "checkin_offline_em_analise"), r.text
    assert len(_chamados(amb)) == 1


def test_ninguem_abre_chamado_com_o_assunto_reservado(amb):
    corpo = {"categoria": "contestacao", "assunto": PREFIXO_ASSUNTO + " (x)", "texto": "oi"}
    r = amb.cliente.post("/v1/sac/chamados", json=corpo, headers=cab("t-prof"))
    assert r.status_code == 422, r.text


@pytest.mark.parametrize(
    ("inicio", "capturada"),
    [
        (AGORA + timedelta(days=2), AGORA - timedelta(hours=1)),  # antes do dia da visita
        (INICIO_AGENDADO, AGORA - timedelta(hours=1)),  # captura fora do dia
        (AGORA - timedelta(days=4), AGORA - timedelta(days=4)),  # tarde demais
    ],
)
def test_envio_que_nao_cabe_em_analise_nao_abre_caso(amb, inicio, capturada):
    amb.semear_pedido(
        Estado.AGENDADO,
        codigo_inicio="1234",
        remoto=True,
        janela=Janela(inicio, inicio + timedelta(hours=2)),
    )
    prova = {"codigo_inicio": "1234", "offline_capturada_em": capturada.isoformat()}
    r = amb.cliente.post(
        "/v1/pedidos/ped-1/acoes/fazer_check_in", json={"prova": prova}, headers=cab("t-prof")
    )
    assert r.status_code in (409, 422) and "em_analise" not in r.text, r.text
    assert _chamados(amb) == []


def test_chamado_encerrado_ou_vencido_libera_a_falta(amb):
    _visita_de_ontem(amb)
    assert _reenviar(amb).status_code == 409
    (chamado,) = _chamados(amb)
    assert _falta_automatica(amb) is Estado.AGENDADO
    amb.contexto.sac.mudar(chamado.id, {"status": "encerrado", "encerrado_em": AGORA})
    assert _falta_automatica(amb) is Estado.CANCELADO


def test_a_suspensao_tem_prazo_maximo(amb):
    _visita_de_ontem(amb)
    assert _reenviar(amb).status_code == 409
    assert _falta_automatica(amb, AGORA + timedelta(hours=71)) is Estado.AGENDADO
    assert _falta_automatica(amb, AGORA + timedelta(hours=73)) is Estado.CANCELADO


def test_o_cliente_e_avisado_uma_vez(amb):
    _, repo = _executor(amb)  # liga o serviço de avisos do app
    _visita_de_ontem(amb)
    _reenviar(amb)
    _reenviar(amb)
    tipos = [n.tipo for n in repo.listar("cli-1", False, 10)]
    assert tipos.count("pedido.checkin_em_analise") == 1


# --- o analista reconhece -----------------------------------------------------------------


def _reconhecer(amb, chamado_id, quem="t-mediador"):
    return amb.cliente.post(
        f"/v1/admin/chamados/{chamado_id}/reconhecer-checkin",
        json={"motivo": "As fotos e a conversa mostram que ele estava lá."},
        headers=cab(quem),
    )


def _auditorias(amb):
    itens, _ = amb.admin.auditoria.listar(FiltroAuditoria(acao="suporte."), 20, 0)
    return [a for a in itens if a.acao == "suporte.chamado_checkin_reconhecido"]


def test_reconhecido_nao_vira_falta_nem_depois_de_encerrar_ou_do_prazo(amb):
    _visita_de_ontem(amb)
    _reenviar(amb)
    (chamado,) = _chamados(amb)
    lancamentos = list(amb.contexto.ledger.lancamentos())
    r = _reconhecer(amb, chamado.id)
    assert r.status_code == 200, r.text
    assert r.json()["checkin_offline"] and r.json()["checkin_reconhecido"]
    assert _reconhecer(amb, chamado.id).status_code == 200
    assert len(_auditorias(amb)) == 1  # repetir não duplica
    amb.contexto.sac.mudar(chamado.id, {"status": "encerrado", "encerrado_em": AGORA})
    assert _reconhecer(amb, chamado.id).status_code == 200
    assert _falta_automatica(amb, AGORA + timedelta(days=30)) is Estado.AGENDADO
    assert list(amb.contexto.ledger.lancamentos()) == lancamentos


def test_reconhecer_tem_limites(amb):
    _visita_de_ontem(amb)
    _reenviar(amb)
    (chamado,) = _chamados(amb)
    for quem in ("t-prof", "t-cliente", "t-financeiro", "t-n1"):
        assert _reconhecer(amb, chamado.id, quem).status_code == 403, quem
    amb.contexto.sac.mudar(chamado.id, {"status": "encerrado", "encerrado_em": AGORA})
    assert _reconhecer(amb, chamado.id).status_code == 409  # encerrado sem reconhecer
    assert _falta_automatica(amb) is Estado.CANCELADO
    assert _reconhecer(amb, chamado.id).status_code == 409  # falta já registrada
    assert _auditorias(amb) == []


def test_o_cliente_e_avisado_do_reconhecimento_uma_vez_e_pode_abrir_problema(amb):
    _, repo = _executor(amb)
    _visita_de_ontem(amb)
    amb.semear_dinheiro()  # agendado é pedido pago
    _reenviar(amb)
    (chamado,) = _chamados(amb)
    assert _reconhecer(amb, chamado.id).status_code == 200
    assert _reconhecer(amb, chamado.id).status_code == 200
    (aviso,) = [
        n for n in repo.listar("cli-1", False, 20) if n.tipo == "pedido.checkin_reconhecido"
    ]
    assert "abra um problema" in aviso.corpo
    # o que o aviso promete existe com o pedido ainda agendado
    r = amb.cliente.get("/v1/pedidos/ped-1", headers=cab("t-cliente")).json()
    assert r["estado"] == "agendado" and "abrir_disputa" in r["acoes_permitidas"]
    r = amb.cliente.post(
        "/v1/pedidos/ped-1/disputa",
        json={"motivo": "nao_compareceu", "descricao": "Ninguém apareceu no endereço."},
        headers=cab("t-cliente"),
    )
    assert r.status_code == 201, r.text


@pytest.mark.parametrize(
    "assunto", [PREFIXO_ASSUNTO + " (visita de x)", "  " + PREFIXO_ASSUNTO.upper()]
)
def test_o_painel_tambem_nao_registra_o_assunto_reservado(amb, assunto):
    corpo = {
        "canal": "telefone",
        "categoria": "contestacao",
        "assunto": assunto,
        "texto": "Ligou sobre a visita.",
        "usuario_id": "pro-1",
    }
    r = amb.cliente.post("/v1/admin/chamados", json=corpo, headers=cab("t-n1"))
    assert r.status_code == 422, r.text
    assert amb.contexto.sac.listar(Filtro(), 10, 0)[1] == 0
