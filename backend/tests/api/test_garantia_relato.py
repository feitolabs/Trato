"""BE-POS-LIBERACAO (Termos 8.3 e 8.4): relato depois da conclusão vira caso para o Analista."""

from __future__ import annotations

import threading
from dataclasses import replace
from datetime import timedelta

import pytest
from conftest import AGORA, PROFISSIONAL, cab

from trato.agendador.executor import Adiada, ExecutorContexto
from trato.api.admin.repositorios import FiltroAuditoria
from trato.api.garantia_relato import ASSUNTO
from trato.pedidos.estados import Estado
from trato.persistencia.sac import Filtro
from trato.rotinas.regras import AcaoRotina, TipoAcaoRotina

URL = "/v1/pedidos/ped-1/garantia/relato"
CORPO = {"descricao": "A pintura descascou toda.", "resultado_esperado": "reembolso_parcial"}


def concluido(amb, ha=timedelta(days=10)):
    amb.semear_pedido(Estado.CONCLUIDO, concluido_em=AGORA - ha)


def relatar(amb, quem="t-cliente", **extra):
    return amb.cliente.post(URL, json=CORPO | extra, headers=cab(quem))


def encerrar(amb, chamado_id, decisao, quem="t-n1"):
    corpo = {"mensagem": "Analisamos as provas do pedido."}
    if decisao:
        corpo["decisao"] = decisao
    return amb.cliente.post(
        f"/v1/admin/chamados/{chamado_id}/encerrar", json=corpo, headers=cab(quem)
    )


def casos(amb):
    return amb.contexto.sac.listar(Filtro(pedido_id="ped-1"), 10, 0)[0]


def test_abre_um_caso_sem_mexer_em_pedido_nem_dinheiro(amb):
    concluido(amb)
    amb.semear_dinheiro(100_000, taxa=0)
    antes = list(amb.contexto.ledger.lancamentos())
    assert amb.cliente.get(URL, headers=cab("t-cliente")).json()["pode_abrir"] is True
    r = relatar(amb)
    assert r.status_code == 201, r.text
    de_novo = relatar(amb, resultado_esperado="retrabalho")
    assert (de_novo.status_code, de_novo.json()["protocolo"]) == (200, r.json()["protocolo"])
    (caso,) = casos(amb)
    assert caso.categoria == "reclamacao" and caso.assunto == ASSUNTO
    texto = amb.contexto.sac.mensagens(caso.id, com_internas=True)[0].texto
    assert "reembolso parcial" in texto and "descascou" in texto
    assert amb.contexto.pedidos.obter("ped-1").estado is Estado.CONCLUIDO
    assert list(amb.contexto.ledger.lancamentos()) == antes
    visto = amb.cliente.get(URL, headers=cab("t-cliente")).json()
    assert visto["pode_abrir"] is False and visto["status"] == "aberto"


def test_encerrado_permite_outro_dentro_do_prazo(amb):
    concluido(amb)
    primeiro = relatar(amb).json()["protocolo"]
    (caso,) = casos(amb)
    assert encerrar(amb, caso.id, "improcedente").status_code == 200
    r = relatar(amb)
    assert r.status_code == 201 and r.json()["protocolo"] != primeiro, r.text


def test_prazo_e_o_maior_e_o_vicio_oculto_vai_ao_analista(amb):
    # categoria fora do catálogo: na dúvida, 90 dias
    concluido(amb, timedelta(days=90))
    assert relatar(amb).status_code == 201
    amb.contexto.sac._itens.clear()
    concluido(amb, timedelta(days=92))
    r = relatar(amb)
    assert r.status_code == 409 and "prazo" in r.json()["detail"], r.text
    assert casos(amb) == []
    r = relatar(amb, vicio_oculto=True)
    assert r.status_code == 201, r.text


@pytest.mark.parametrize(
    ("quem", "status"), [("t-prof", 403), ("t-outro-cliente", 404), ("t-n1", 404)]
)
def test_so_o_cliente_do_pedido(amb, quem, status):
    concluido(amb)
    assert relatar(amb, quem).status_code == status


def test_antes_de_concluir_anexo_alheio_e_assunto_reservado(amb):
    amb.semear_pedido(Estado.AGENDADO)
    assert relatar(amb).status_code == 409
    concluido(amb)
    assert relatar(amb, midia_ids=["nao-existe"]).status_code == 422
    corpo = {"categoria": "reclamacao", "assunto": ASSUNTO.upper(), "texto": "oi"}
    r = amb.cliente.post("/v1/sac/chamados", json=corpo, headers=cab("t-cliente"))
    assert r.status_code == 422, r.text
    corpo |= {"canal": "telefone", "usuario_id": "cli-1"}
    r = amb.cliente.post("/v1/admin/chamados", json=corpo, headers=cab("t-n1"))
    assert r.status_code == 422, r.text
    assert casos(amb) == []


def test_oito_toques_juntos_abrem_um_so(amb):
    concluido(amb)
    barreira, codigos = threading.Barrier(8), []

    def tocar():
        barreira.wait()
        codigos.append(relatar(amb).status_code)

    fios = [threading.Thread(target=tocar) for _ in range(8)]
    [f.start() for f in fios]
    [f.join(30) for f in fios]
    assert sorted(codigos) == [200] * 7 + [201] and len(casos(amb)) == 1


# --- retenção do que ainda não foi liberado ------------------------------------------------

VALOR = 92_500


def _acao_liberar():
    return AcaoRotina(
        TipoAcaoRotina.LIBERAR_SALDO,
        "ped-1",
        "liberacao:ped-1",
        valor_centavos=VALOR,
        profissional_id=PROFISSIONAL.id,
    )


def _saldo(amb):
    s = amb.contexto.ledger.saldos_pedido("ped-1", PROFISSIONAL.id)
    return s.a_liberar, s.liberado


def _com_valor_a_liberar(amb):
    config = amb.contexto.config
    config._config = replace(config.carregar(), prazo_liberacao_dias=7)
    concluido(amb)
    amb.semear_dinheiro(taxa=7_500)


def test_relato_segura_o_nao_liberado_e_encerrar_devolve_o_fluxo(amb):
    _com_valor_a_liberar(amb)
    assert relatar(amb).status_code == 201
    executor = ExecutorContexto(amb.contexto)
    for _ in range(2):
        with pytest.raises(Adiada, match="relato_de_garantia"):
            executor.executar(_acao_liberar(), AGORA)
    assert _saldo(amb) == (VALOR, 0)
    carteira = amb.cliente.get("/v1/profissionais/me/saldo", headers=cab("t-prof")).json()
    assert carteira["proxima_liberacao_em"] is None  # a tela não promete data
    (caso,) = casos(amb)
    assert encerrar(amb, caso.id, "improcedente").status_code == 200
    executor.executar(_acao_liberar(), AGORA)
    executor.executar(_acao_liberar(), AGORA)
    assert _saldo(amb) == (0, VALOR)


def test_relato_e_liberacao_ao_mesmo_tempo_nunca_os_dois(amb):
    _com_valor_a_liberar(amb)
    executor = ExecutorContexto(amb.contexto)
    barreira, saidas = threading.Barrier(2), {}

    def liberar():
        barreira.wait()
        try:
            executor.executar(_acao_liberar(), AGORA)
            saidas["liberou"] = True
        except Adiada:
            saidas["liberou"] = False

    def abrir():
        barreira.wait()
        saidas["relato"] = relatar(amb).status_code

    fios = [threading.Thread(target=f) for f in (liberar, abrir)]
    [f.start() for f in fios]
    [f.join(30) for f in fios]
    assert saidas["relato"] == 201
    (caso,) = casos(amb)
    avisado = "retido enquanto" in amb.contexto.sac.mensagens(caso.id, com_internas=True)[0].texto
    # ou saiu antes do relato (e o texto não fala em valor retido), ou ficou retido
    assert (_saldo(amb), avisado) == (
        ((0, VALOR), False) if saidas["liberou"] else ((VALOR, 0), True)
    )


def test_procedente_mantem_retido_e_o_encerramento_exige_decisao(amb):
    _com_valor_a_liberar(amb)
    relatar(amb)
    (caso,) = casos(amb)
    antes = list(amb.contexto.ledger.lancamentos())
    assert encerrar(amb, caso.id, None).status_code == 422
    assert encerrar(amb, caso.id, "procedente", "t-cliente").status_code == 403
    r = encerrar(amb, caso.id, "procedente")
    assert r.status_code == 200 and r.json()["garantia_decisao"] == "procedente", r.text
    assert encerrar(amb, caso.id, "procedente").status_code == 200  # repetir não duplica
    assert encerrar(amb, caso.id, "improcedente").status_code == 409
    filtro = FiltroAuditoria(acao="suporte.chamado_garantia")
    assert len(amb.admin.auditoria.listar(filtro, 20, 0)[0]) == 1
    with pytest.raises(Adiada, match="relato_de_garantia"):
        ExecutorContexto(amb.contexto).executar(_acao_liberar(), AGORA + timedelta(days=60))
    assert _saldo(amb) == (VALOR, 0) and list(amb.contexto.ledger.lancamentos()) == antes
