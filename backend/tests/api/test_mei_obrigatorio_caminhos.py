"""BE-MEI (Termos 4.6 e 19.1): sem MEI válido não nasce orçamento nem contrato, por nenhum caminho."""

# ruff: noqa: F811 - o parâmetro com nome da fixture importada é do pytest

from __future__ import annotations

from datetime import timedelta

from conftest import AGORA, cab
from test_api_pedidos import acao
from test_contraproposta import ORCAMENTO, _contra, _pedido_com_orcamento
from test_mei_profissional import CNPJ_OK, _corpo, _liga, _servico
from test_recorrencias import _ativa, _executor, rec  # noqa: F401 - fixture

from trato.pedidos.estados import Estado


def _validar(amb):
    r = amb.cliente.put("/v1/profissional/mei", json={"cnpj": CNPJ_OK}, headers=cab("t-prof"))
    assert r.status_code == 200, r.text


def test_nova_versao_do_orcamento_exige_mei(amb):
    orc = _pedido_com_orcamento(amb)  # enviado antes de a exigência ligar
    assert _contra(amb, orc, 25_000).status_code == 201
    _liga(amb, (200, _corpo()))

    def aceitar():
        return amb.cliente.post(
            f"/v1/pedidos/ped-1/orcamentos/{orc}/contraproposta/aceitar",
            json={"valor_centavos": 25_000},
            headers=cab("t-prof"),
        )

    r = aceitar()
    assert r.status_code == 422 and "MEI" in r.json()["detail"], r.text
    _validar(amb)
    assert aceitar().status_code == 201


def test_cliente_nao_aceita_orcamento_de_quem_nao_tem_mei(amb):
    amb.semear_pedido(Estado.ABERTO, orcamento_id=None, profissional_id=None)
    r = amb.cliente.post("/v1/pedidos/ped-1/orcamentos", json=ORCAMENTO, headers=cab("t-prof"))
    orc = r.json()["id"]
    _liga(amb, (200, _corpo()))
    r = acao(amb, "t-cliente", "aceitar_orcamento", {"orcamento_id": orc})
    assert r.status_code == 409, r.text
    assert "MEI" not in r.text and "CNPJ" not in r.text  # não revela o cadastro do outro
    assert amb.contexto.pedidos.obter("ped-1").estado is Estado.ABERTO
    _validar(amb)
    r = acao(amb, "t-cliente", "aceitar_orcamento", {"orcamento_id": orc})
    assert r.status_code == 200, r.text


def test_visita_recorrente_so_nasce_com_mei_e_a_serie_segue_ativa(rec):
    rid = _ativa(rec, em=timedelta(days=1))
    executor, _ = _executor(rec)
    servico, _ = _servico((200, _corpo()))
    rec.contexto.extras["servico_mei"] = servico
    assert executor.gerar_visitas_recorrentes(AGORA) == 0
    assert rec.contexto.recorrencias.visitas(rid) == []
    assert rec.contexto.recorrencias.obter(rid).status == "ativa"
    servico.informar("pro-1", CNPJ_OK)
    assert executor.gerar_visitas_recorrentes(AGORA) == 1
