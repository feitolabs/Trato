"""MEI: a rotina lê o formato REAL da BrasilAPI (/api/cnpj/v1/{cnpj}); nenhuma chamada de rede."""

from __future__ import annotations

import copy

import pytest

from trato.profissional.mei import ConfigMei, ConsultaCnpj, MeiEmMemoria, ServicoMei, StatusMei

CNPJ = "11222333000181"

# Resposta realista da BrasilAPI para um MEI ativo (campos como a API documenta; dados fictícios).
RESPOSTA_MEI_ATIVO = {
    "uf": "MG",
    "cep": "30130000",
    "cnpj": CNPJ,
    "pais": None,
    "email": None,
    "porte": "MICRO EMPRESA",
    "bairro": "CENTRO",
    "numero": "100",
    "municipio": "BELO HORIZONTE",
    "logradouro": "RUA EXEMPLO",
    "cnae_fiscal": 4330404,
    "codigo_pais": None,
    "complemento": "",
    "codigo_porte": 1,
    "razao_social": "JOAO DA SILVA 12345678900",
    "nome_fantasia": "JOAO PINTURAS",
    "capital_social": 0,
    "ddd_telefone_1": "3133334444",
    "natureza_juridica": "Empresário (Individual)",
    "opcao_pelo_simples": True,
    "situacao_cadastral": 2,
    "opcao_pelo_mei": True,
    "data_opcao_pelo_mei": "2020-01-10",
    "data_exclusao_do_mei": None,
    "data_inicio_atividade": "2020-01-10",
    "descricao_situacao_cadastral": "ATIVA",
    "data_situacao_cadastral": "2020-01-10",
    "cnaes_secundarios": [{"codigo": 4330499, "descricao": "Outras obras de acabamento"}],
    "qsa": [],
}


def _servico(resposta: dict | None, status: int = 200) -> ServicoMei:
    config = ConfigMei()
    consulta = ConsultaCnpj(buscador=lambda _url: (status, resposta), config=config)
    return ServicoMei(repo=MeiEmMemoria(), consulta=consulta, config=config)


def _variante(**mudancas):
    corpo = copy.deepcopy(RESPOSTA_MEI_ATIVO)
    corpo.update(mudancas)
    return corpo


def test_mei_ativo_no_formato_real_e_valido_e_guarda_o_tipo():
    r = _servico(RESPOSTA_MEI_ATIVO).informar("pro-1", "11.222.333/0001-81")
    assert r.mei_status is StatusMei.VALIDO and r.tipo_cnpj == "mei"
    assert r.cnpj == CNPJ and r.razao_social == "JOAO DA SILVA 12345678900"


@pytest.mark.parametrize(
    "mudancas",
    [
        {"situacao_cadastral": 8, "descricao_situacao_cadastral": "BAIXADA"},
        {"situacao_cadastral": 3, "descricao_situacao_cadastral": "SUSPENSA"},
        {"situacao_cadastral": 4, "descricao_situacao_cadastral": "INAPTA"},
        {"opcao_pelo_mei": False, "data_exclusao_do_mei": "2024-05-01"},
        {"opcao_pelo_mei": None},
    ],
)
def test_baixado_suspenso_inapto_ou_desenquadrado_nao_vale(mudancas):
    r = _servico(_variante(**mudancas)).informar("pro-1", CNPJ)
    assert r.mei_status is StatusMei.INVALIDO and r.cnpj is None


def test_cnpj_inexistente_404_e_invalido():
    r = _servico({"message": "CNPJ não encontrado", "type": "not_found"}, 404).informar(
        "pro-1", CNPJ
    )
    assert r.mei_status is StatusMei.INVALIDO


@pytest.mark.parametrize("status", [429, 500, 503])
def test_erro_do_servico_fica_pendente_e_nao_reprova(status):
    r = _servico({"message": "erro"}, status).informar("pro-1", CNPJ)
    assert r.mei_status is StatusMei.PENDENTE
