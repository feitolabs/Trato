"""BE-CHECKIN-OFF no Postgres local: o check-in sem internet recusado pelo dia vira chamado no
banco, e a falta automática daquela visita não é registrada."""

from __future__ import annotations

import uuid
from datetime import timedelta

import pytest

from trato.agendador.executor import Adiada, ExecutorContexto
from trato.api import checkin_offline
from trato.pedidos import estados
from trato.pedidos.estados import Acao, Ator, Estado, Papel, ProvaPagamento
from trato.pedidos.estados import _exigir_dia_da_visita as REGRA_DO_DIA
from trato.persistencia.sac import Filtro, MensagemChamado
from trato.rotinas.regras import AcaoRotina, TipoAcaoRotina

from .test_fluxo_postgres import abrir_pedido, acao, agora, enviar_orcamento
from .test_rotas_app_postgres import get

pytestmark = pytest.mark.integracao


def _agendado(c) -> str:
    pedido_id = abrir_pedido(c)
    orcamento_id = enviar_orcamento(c, pedido_id)
    r = acao(c, "cliente", pedido_id, "aceitar_orcamento", {"orcamento_id": orcamento_id})
    assert r.status_code == 200, r.text
    t = estados.transicionar(
        c.contexto.pedidos.obter(pedido_id),
        Acao.CONFIRMAR_PAGAMENTO,
        Ator(Papel.SISTEMA, "sistema"),
        agora(),
        ProvaPagamento(f"pi_{uuid.uuid4().hex[:8]}"),
    )
    c.contexto.pedidos.salvar(t.pedido, t.evento)
    inicio = agora() + timedelta(minutes=2)
    janela = {"inicio": inicio.isoformat(), "fim": (inicio + timedelta(hours=3)).isoformat()}
    r = acao(c, "profissional", pedido_id, "confirmar_agenda", {"janela": janela})
    assert r.status_code == 200, r.text
    return pedido_id


def test_reenvio_recusado_pelo_dia_abre_chamado_e_segura_a_falta(cenario, monkeypatch):
    # o conftest desliga a regra do dia nos outros testes; aqui ela vale
    monkeypatch.setattr(estados, "_exigir_dia_da_visita", REGRA_DO_DIA)
    c = cenario
    pedido_id = _agendado(c)
    inicio = c.contexto.pedidos.obter(pedido_id).janela.inicio
    depois = inicio + timedelta(days=1, hours=1)  # o envio chega no dia seguinte
    monkeypatch.setattr(c.contexto, "agora", lambda: depois)
    codigo = get(c, f"/v1/pedidos/{pedido_id}", "cliente").json()["codigo_inicio"]
    prova = {
        "foto": {"arquivo_id": "f-off", "tirada_em": inicio.isoformat()},
        "localizacao": {"latitude": -19.9, "longitude": -43.9},
        "codigo_inicio": codigo,
        "offline_capturada_em": inicio.isoformat(),
    }
    r = acao(c, "profissional", pedido_id, "fazer_check_in", prova)
    assert (r.status_code, r.json()["codigo"]) == (409, "checkin_offline_em_analise"), r.text
    de_novo = acao(c, "profissional", pedido_id, "fazer_check_in", prova)
    assert de_novo.json()["protocolo"] == r.json()["protocolo"]
    (chamado,), total = c.contexto.sac.listar(Filtro(pedido_id=pedido_id), 10, 0)
    assert total == 1 and chamado.protocolo == r.json()["protocolo"]

    falta = AcaoRotina(
        TipoAcaoRotina.TRANSICIONAR, pedido_id, f"falta:{pedido_id}", Acao.REGISTRAR_AUSENCIA
    )
    with pytest.raises(Adiada):
        ExecutorContexto(c.contexto, None).executar(falta, depois)
    assert c.contexto.pedidos.obter(pedido_id).estado is Estado.AGENDADO

    # o analista reconhece: fica gravado no banco, sem prazo e sem mexer no pedido
    caso = checkin_offline.caso_da_visita(c.contexto, c.contexto.pedidos.obter(pedido_id))
    marca = MensagemChamado(
        "sistema", f"{checkin_offline.MARCA_RECONHECIDO} teste", depois, interna=True
    )
    assert c.contexto.sac.mudar(str(caso.id), {}, marca)
    assert checkin_offline.falta_suspensa(
        c.contexto, c.contexto.pedidos.obter(pedido_id), depois + timedelta(days=60)
    )
