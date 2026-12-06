"""Isola a suíte do ambiente da máquina: o resultado é o mesmo com ou sem `.env` real na raiz.

Sem isto, um `.env` com `TRATO_PERSISTENCIA=postgres`, chave do Stripe e segredos faz os testes em
memória falharem (achado 6 de `docs/teste-real-banco.md`). Roda na importação, antes de qualquer
`Config()` ser criado; os testes que precisam de valores os passam por `Config(...)` ou `monkeypatch`.
"""

from __future__ import annotations

import os

import pytest

from trato.config import Config, obter_config

Config.model_config["env_file"] = None  # nunca ler o `.env` da raiz nos testes
for _campo in Config.model_fields:
    os.environ.pop(_campo.upper(), None)  # nem variáveis já exportadas no shell
obter_config.cache_clear()

# MEI é obrigatório por padrão no produto. Os testes que não são sobre MEI usam profissionais sem
# CNPJ: desligam aqui, antes de importar `trato`. Os testes de MEI ligam de forma explícita.
os.environ.setdefault("TRATO_MEI_OBRIGATORIO", "false")


_MEI_ATIVO = {"descricao_situacao_cadastral": "ATIVA", "opcao_pelo_mei": True, "razao_social": "X"}


@pytest.fixture(autouse=True)
def _sem_receita_real(monkeypatch):
    """O cadastro do profissional consulta a Receita (BrasilAPI): nos testes é sempre simulada
    (MEI ativo) e o serviço padrão começa vazio. Testes de MEI passam o próprio buscador."""
    from trato.api import rotas_mei
    from trato.profissional import mei

    monkeypatch.setattr(mei, "_buscar_httpx_com", lambda _t: lambda _u: (200, dict(_MEI_ATIVO)))
    monkeypatch.setattr(rotas_mei._PADRAO.consulta, "_buscador", lambda _u: (200, dict(_MEI_ATIVO)))
    monkeypatch.setattr(rotas_mei._PADRAO, "repo", mei.MeiEmMemoria())
    rotas_mei._PADRAO.consulta._cache.clear()


@pytest.fixture(autouse=True)
def _check_in_em_qualquer_dia(request, monkeypatch):
    """Os testes que não são sobre o dia do check-in marcam a visita para dias à frente e iniciam
    o serviço "agora". A regra é ligada só em `test_checkin_no_dia.py`."""
    if request.path.name != "test_checkin_no_dia.py":
        monkeypatch.setattr("trato.pedidos.estados._exigir_dia_da_visita", lambda *_: None)
