from dataclasses import replace
from datetime import timedelta

from conftest import AGORA, cab

from trato.pedidos.estados import Estado


def test_saldo_do_pedido_vem_do_ledger(amb):
    amb.semear_pedido(Estado.EM_CONFIRMACAO)
    amb.semear_dinheiro(100_000, taxa=7_500)

    r = amb.cliente.get("/v1/pedidos/ped-1/saldo", headers=cab("t-cliente"))

    assert r.status_code == 200
    assert r.json() == {
        "pedido_id": "ped-1",
        "cliente_pagou_centavos": 100_000,
        "retido_centavos": 0,
        "a_liberar_centavos": 92_500,
        "liberado_centavos": 0,
        "liberacao_prevista_em": None,  # B21: pedido ainda não concluído
        "valor_contratado_centavos": 100_000,
        "reembolsado_centavos": 0,
        "liberacao_retida_por": None,
        "pago_centavos": 100_000,
        "garantia_fase": None,
        "garantia_contestar_ate": None,
    }


def test_saldo_do_pedido_com_dinheiro_retido(amb):
    amb.semear_pedido(Estado.PAGO_E_RETIDO)
    amb.semear_dinheiro(30_000)

    corpo = amb.cliente.get("/v1/pedidos/ped-1/saldo", headers=cab("t-financeiro")).json()

    assert corpo["retido_centavos"] == 30_000


def test_saldo_do_pedido_nao_vaza_para_estranho(amb):
    amb.semear_pedido(Estado.PAGO_E_RETIDO)

    assert (
        amb.cliente.get("/v1/pedidos/ped-1/saldo", headers=cab("t-outro-cliente")).status_code
        == 404
    )
    assert amb.cliente.get("/v1/pedidos/ped-1/saldo").status_code == 401


def test_carteira_do_profissional(amb):
    amb.semear_pedido(Estado.EM_CONFIRMACAO)
    amb.semear_dinheiro(100_000, taxa=7_500)

    r = amb.cliente.get("/v1/profissionais/me/saldo", headers=cab("t-prof"))

    corpo = r.json()
    assert (corpo["a_liberar_centavos"], corpo["liberado_centavos"]) == (92_500, 0)
    outro = amb.cliente.get("/v1/profissionais/me/saldo", headers=cab("t-outro-prof")).json()
    assert (outro["a_liberar_centavos"], outro["liberado_centavos"]) == (0, 0)
    assert outro["liberacoes_previstas"] == [] and outro["proxima_liberacao_em"] is None


def test_carteira_traz_a_data_prevista_de_repasse_pelo_prazo_da_configuracao(amb):
    # Concluído em AGORA; a janela de congelamento da configuração de teste é 72 h.
    config = amb.contexto.config
    config._config = replace(config.carregar(), prazo_liberacao_dias=0)
    amb.semear_pedido(Estado.CONCLUIDO, concluido_em=AGORA)
    amb.semear_dinheiro(100_000, taxa=7_500)

    corpo = amb.cliente.get("/v1/profissionais/me/saldo", headers=cab("t-prof")).json()

    previsto = (AGORA + timedelta(hours=72)).isoformat().replace("+00:00", "Z")
    assert corpo["liberacoes_previstas"] == [
        {
            "pedido_id": "ped-1",
            "valor_centavos": 92_500,
            "liberacao_prevista_em": previsto,
            "retido_por": None,
            "garantia_fase": None,
            "garantia_contestar_ate": None,
        }
    ]
    assert corpo["proxima_liberacao_em"] == previsto


def test_carteira_so_para_profissional(amb):
    cli = amb.cliente.get("/v1/profissionais/me/saldo", headers=cab("t-cliente"))
    assert cli.status_code == 200
    assert (cli.json()["a_liberar_centavos"], cli.json()["liberado_centavos"]) == (0, 0)
    assert amb.cliente.get("/v1/profissionais/me/saldo", headers=cab("t-equipe")).status_code == 403


def test_extrato_do_profissional_e_do_cliente(amb):
    amb.semear_pedido(Estado.EM_CONFIRMACAO)
    amb.semear_dinheiro(100_000, taxa=7_500)

    prof = amb.cliente.get("/v1/extrato", headers=cab("t-prof")).json()
    cli = amb.cliente.get("/v1/extrato", headers=cab("t-cliente")).json()
    outro = amb.cliente.get("/v1/extrato", headers=cab("t-outro-cliente")).json()

    assert [i["tipo"] for i in prof["itens"]] == ["retencao"]
    assert prof["itens"][0]["valor_centavos"] == 92_500
    assert {i["tipo"] for i in cli["itens"]} == {"cobranca", "retencao", "taxa"}
    assert outro["total"] == 0


def test_extrato_pagina(amb):
    amb.semear_pedido(Estado.EM_CONFIRMACAO)
    amb.semear_dinheiro(100_000, taxa=7_500)

    r = amb.cliente.get("/v1/extrato?limite=1&deslocamento=1", headers=cab("t-cliente")).json()

    assert r["total"] == 3 and r["limite"] == 1 and len(r["itens"]) == 1
    assert amb.cliente.get("/v1/extrato?limite=0", headers=cab("t-cliente")).status_code == 422
    assert amb.cliente.get("/v1/extrato", headers=cab("t-equipe")).status_code == 403


def test_extrato_do_pedido(amb):
    amb.semear_pedido(Estado.PAGO_E_RETIDO)
    amb.semear_dinheiro(30_000)

    r = amb.cliente.get("/v1/pedidos/ped-1/extrato", headers=cab("t-prof")).json()

    assert r["total"] == 1
    assert r["itens"][0]["valor_centavos"] == 30_000
    assert isinstance(r["itens"][0]["valor_centavos"], int)


def test_pedido_em_disputa_devolve_o_rotulo_neutro_so_ao_profissional(amb):
    amb.semear_pedido(Estado.EM_DISPUTA)
    amb.semear_dinheiro(30_000)

    pro = amb.cliente.get("/v1/pedidos/ped-1/saldo", headers=cab("t-prof")).json()
    cli = amb.cliente.get("/v1/pedidos/ped-1/saldo", headers=cab("t-cliente")).json()

    assert pro["liberacao_retida_por"] == "em_analise" and pro["liberacao_prevista_em"] is None
    assert cli["liberacao_retida_por"] is None  # o cliente não recebe a causa
    assert pro["a_liberar_centavos"] == cli["a_liberar_centavos"]  # nenhum valor mudou
