"""BE-219-CONTA-CPF no Postgres local: se a leitura do CPF da conta falhar, o PUT da conta de
recebimento não dá 500 (transação abortada) nem aceita a chave sem conferir o titular."""

# ruff: noqa: F811 - o parâmetro com nome da fixture importada é do pytest

from __future__ import annotations

import pytest

from .test_corrida_texto_portfolio_postgres import cena  # noqa: F401 - fixture
from .test_disputa_painel_postgres import equipe  # noqa: F401 - fixture
from .test_pagamento_postgres import migrations_novas, pg  # noqa: F401

pytestmark = pytest.mark.integracao


def test_falha_ao_ler_o_cpf_responde_503_e_nao_salva(cena, monkeypatch):
    def leitura_quebrada(_usuario_id):
        with cena.banco.transacao() as con:  # erro SQL de verdade
            con.execute("select 1 from public.tabela_que_nao_existe")

    monkeypatch.setattr(cena.pagto[1].conta, "dados", leitura_quebrada)
    antes = cena.repo_perfis.obter(cena.dono)
    r = cena.pagto[0].put(
        "/v1/profissional/conta-recebimento",
        json={"tipo_pix": "cpf", "chave_pix": "52998224725"},
        headers=cena.token("profissional"),
    )
    assert (r.status_code, r.json()["codigo"]) == (503, "indisponivel"), r.text
    assert cena.repo_perfis.obter(cena.dono) == antes
