"""BE-FOTO-MASCARA: a máscara de contato não pode estragar o `[Foto:id]` de uma foto de portfólio
do próprio profissional, e não pode virar brecha para passar telefone."""

# ruff: noqa: F811 - o parâmetro com nome da fixture importada é do pytest

from __future__ import annotations

import uuid
from dataclasses import replace
from types import SimpleNamespace

import pytest
from conftest import cab
from test_profissional_upload import JPEG_COM_EXIF, _aprovar, cadastrar, e2  # noqa: F401

from trato.api.rotas_profissional_cadastro import _texto
from trato.persistencia.erros import BancoIndisponivel
from trato.persistencia.uploads import UploadsPostgres
from trato.profissional.repositorio import ItemPortfolio

# id com um trecho que a máscara toma por telefone
ID = "0f0b40d7bb76484686f6ee7d35837f51"
OCULTO = "[contato oculto]"


def envio(e2, upload_id=ID, **mudancas) -> str:
    """Um envio concluído de verdade, regravado com o id escolhido (e o que mais mudar)."""
    pedir, concluir = e2.enviar("t-prof", "portfolio", JPEG_COM_EXIF)
    assert concluir.status_code == 200, concluir.text
    real = e2.repo.solicitacao(pedir.json()["upload_id"])
    e2.repo.salvar_solicitacao(replace(real, id=upload_id, **mudancas))
    return upload_id


def salvar(e2, descricao: str, titulo: str = "Trabalho 1") -> str:
    r = e2.amb.cliente.patch(
        "/v1/profissional/perfil",
        headers=cab("t-prof"),
        json={"portfolio": [{"titulo": titulo, "descricao": descricao}]},
    )
    assert r.status_code == 200, r.text
    return r.json()["portfolio"][0]["descricao"]


@pytest.fixture
def cena(e2):
    cadastrar(e2)
    return e2


def com_hifens(i: str) -> str:
    return str(uuid.UUID(i))


@pytest.mark.parametrize("forma", [str, com_hifens])
def test_referencia_do_proprio_envio_concluido_fica_inteira(cena, forma):
    ref = f"[Foto:{forma(envio(cena))}]"
    assert salvar(cena, ref) == ref
    assert salvar(cena, ref) == ref  # reenvio


def test_no_cadastro_tambem_fica_inteira(e2):
    ref = f"[Foto:{envio(e2)}]"
    r = e2.post(
        "/v1/profissional/cadastro",
        "t-prof",
        {
            "categorias": ["cat-pintura"],
            "regioes": [{"cidade_id": "cid-bh"}],
            "cnpj": "11222333000181",
            "portfolio": [{"titulo": "Trabalho 1", "descricao": ref}],
        },
    )
    assert r.status_code == 201, r.text
    assert r.json()["portfolio"][0]["descricao"] == ref


@pytest.mark.parametrize(
    "mudancas",
    [
        {"dono_id": "pro-2"},
        {"destino": "avatar"},
        {"destino": "chat"},
        {"status": "pendente"},
        {"status": "recusada"},
    ],
)
def test_envio_de_outro_ou_de_outra_categoria_ou_nao_concluido_e_mascarado(cena, mudancas):
    ref = f"[Foto:{envio(cena, **mudancas)}]"
    assert OCULTO in salvar(cena, ref)


def test_id_inventado_com_telefone_e_mascarado(cena):
    envio(cena)  # ter uma foto de verdade não libera outras referências
    for inventado in (
        "00000000000000000000031988887777",
        "abcdefab-cdef-abcd-efab-031988887777",
    ):
        salvo = salvar(cena, f"[Foto:{inventado}]")
        assert OCULTO in salvo and "988887777" not in salvo


@pytest.mark.parametrize(
    "molde",
    [
        "[Foto:{id}] ligue 31 99999-8888",
        "31 99999-8888 [Foto:{id}]",
        "[Foto:{id}][Foto:31999998888]",
        "[Foto:{id} 31999998888]",
        "[Foto:{id}]\n31999998888",
        "[foto:{id}]",
        "Foto:{id}",
        "[Foto:{{{id}}}]",
        "[Foto:0f0b-40d7bb76484686f6ee7d3583-7f51]",
        "[Foto:0F0B40D7BB76484686F6EE7D35837F51]",
    ],
)
def test_qualquer_coisa_alem_da_referencia_exata_continua_mascarada(cena, molde):
    texto = molde.format(id=envio(cena))
    salvo = salvar(cena, texto)
    assert salvo != texto and OCULTO in salvo and "99999-8888" not in salvo
    assert "31999998888" not in salvo


def test_a_excecao_nao_vale_para_o_titulo(cena):
    ref = f"[Foto:{envio(cena)}]"
    r = cena.amb.cliente.patch(
        "/v1/profissional/perfil",
        headers=cab("t-prof"),
        json={"portfolio": [{"titulo": ref, "descricao": None}]},
    )
    assert OCULTO in r.json()["portfolio"][0]["titulo"]


def nao_conferido(e2, descricao: str) -> None:
    """503: nem passa sem máscara, nem se grava a referência estragada. Nada muda."""
    antes = e2.modulo.repo.obter("pro-1")
    r = e2.amb.cliente.patch(
        "/v1/profissional/perfil",
        headers=cab("t-prof"),
        json={"bio": "Outra", "portfolio": [{"titulo": "Trabalho 1", "descricao": descricao}]},
    )
    assert (r.status_code, r.json()["codigo"]) == (503, "indisponivel"), r.text
    assert e2.modulo.repo.obter("pro-1") == antes


@pytest.mark.parametrize("erro", [BancoIndisponivel("fora"), RuntimeError("quebrou")])
def test_falha_ao_conferir_o_envio_responde_503(cena, monkeypatch, erro):
    ref = f"[Foto:{envio(cena)}]"

    def falha(*_):
        raise erro

    monkeypatch.setattr(cena.repo, "solicitacao", falha)
    nao_conferido(cena, ref)
    assert OCULTO in salvar(cena, "Ligue 31 99999-8888")  # o que não é referência segue igual
    monkeypatch.undo()
    assert salvar(cena, ref) == ref


def test_resposta_estranha_ou_sem_servico_de_envios_responde_503(cena, monkeypatch):
    ref = f"[Foto:{envio(cena)}]"
    monkeypatch.setattr(cena.repo, "solicitacao", lambda *_: SimpleNamespace(id=ID))
    nao_conferido(cena, ref)
    monkeypatch.undo()
    monkeypatch.setattr(cena.amb.cliente.app.state, "servico_uploads", None)
    nao_conferido(cena, ref)


def test_referencia_ja_gravada_nao_precisa_de_conferencia(cena, monkeypatch):
    ref = f"[Foto:{envio(cena)}]"
    assert salvar(cena, ref) == ref

    def falha(*_):
        raise BancoIndisponivel("fora")

    monkeypatch.setattr(cena.repo, "solicitacao", falha)
    assert salvar(cena, ref) == ref


class _BancoQuebrado:
    def transacao(self):
        raise BancoIndisponivel("fora")


def test_a_consulta_do_envio_no_banco_so_engole_a_falha_fora_do_modo_estrito():
    repo = UploadsPostgres(_BancoQuebrado())
    assert repo.solicitacao(uuid.uuid4().hex) is None
    with pytest.raises(BancoIndisponivel):
        repo.solicitacao(uuid.uuid4().hex, True)


def test_o_que_ja_estava_estragado_no_perfil_nao_e_consertado(cena):
    ref = f"[Foto:{envio(cena)}]"
    repo = cena.modulo.repo
    estragado = _texto(ref, "descrição", 600)
    assert OCULTO in estragado
    atual = repo.obter("pro-1")
    repo.salvar(replace(atual, portfolio=(ItemPortfolio("Trabalho 1", estragado),)))
    # reenviar o gravado ou a referência original mantém o que está lá (o id do item não muda)
    assert salvar(cena, estragado) == estragado
    assert salvar(cena, ref) == estragado


def test_a_foto_salva_abre_pela_rota_do_app(e2):
    _aprovar(e2)
    ref = f"[Foto:{envio(e2)}]"
    salvo = salvar(e2, ref)
    r = e2.get(f"/v1/usuarios/pro-1/portfolio/{salvo[6:-1]}/foto", "t-cliente")
    assert r.status_code == 200 and r.json()["url"], r.text
