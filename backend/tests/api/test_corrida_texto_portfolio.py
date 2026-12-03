"""BE-219-CORRIDA: salvar o perfil e remover um texto (21.9) acontecem um de cada vez. Cada teste
para um lado ENTRE conferir e gravar e mostra que o outro espera."""

# ruff: noqa: F811 - o parâmetro com nome da fixture importada é do pytest

from __future__ import annotations

import threading

import pytest
from conftest import cab
from test_mascara_foto_portfolio import envio
from test_profissional_upload import e2  # noqa: F401
from test_remover_texto_portfolio import gravar, listar, para_os_outros, remover
from test_trava_texto_portfolio import FICA, FOTO, SAI, cena, editar, gravados  # noqa: F401

from trato.api import medidas as regras
from trato.api import rotas_profissional_cadastro as rotas
from trato.profissional.repositorio import ItemPortfolio

ESPERA = 0.7


class Paralelo:
    """Roda uma chamada em outra thread e diz se ela ficou esperando."""

    def __init__(self, chamada) -> None:
        self.saida: list = []
        self._fio = threading.Thread(target=lambda: self.saida.append(chamada()))
        self._fio.start()
        self._fio.join(ESPERA)
        self.esperou = self._fio.is_alive()

    def fim(self):
        self._fio.join(60)
        assert not self._fio.is_alive() and self.saida, "a chamada não terminou"
        return self.saida[0]


def no_meio(monkeypatch, modulo, nome, chamada, antes=False) -> list[Paralelo]:
    """Na primeira vez que `modulo.nome` roda, dispara `chamada` ao lado, antes ou depois."""
    original, feitos = getattr(modulo, nome), []

    def pausado(*args, **kwargs):
        if feitos:
            return original(*args, **kwargs)
        feitos.append(None)
        if antes:
            feitos[0] = Paralelo(chamada)
            return original(*args, **kwargs)
        saida = original(*args, **kwargs)
        feitos[0] = Paralelo(chamada)
        return saida

    monkeypatch.setattr(modulo, nome, pausado)
    return feitos


ALTERADO = ItemPortfolio("Sala nova com texto", "Pintura completa")


def test_remocao_no_meio_espera_o_perfil_salvar_e_ve_o_que_ficou(cena, monkeypatch):
    ofensa = ItemPortfolio("Frase ofensiva no título", FOTO.descricao)
    feitos = no_meio(monkeypatch, rotas, "_exigir_texto_liberado", lambda: remover(cena, FOTO))
    r = editar(cena, SAI, FOTO, ofensa)  # já conferido, ainda não gravado
    assert r.status_code == 200, r.text
    (lado,) = feitos
    assert lado.esperou
    medida = lado.fim()
    assert medida.status_code == 201, medida.text
    (item,) = [i for i in listar(cena).json()["itens"] if i["estado"] == "removido"]
    assert [v["titulo"] for v in item["variantes"]] == [FOTO.titulo, ofensa.titulo]
    assert ofensa.titulo in item["aviso"]  # o aviso viu o que acabou de ser salvo


def test_salvar_no_meio_da_remocao_espera_e_cai_na_trava(cena, monkeypatch):
    antes = gravados(cena)
    feitos = no_meio(
        monkeypatch, regras, "aplicar", lambda: editar(cena, SAI, ALTERADO, FOTO), antes=True
    )  # a remoção já leu o perfil e ainda não gravou
    assert remover(cena, SAI).status_code == 201
    (lado,) = feitos
    assert lado.esperou
    r = lado.fim()
    assert (r.status_code, r.json()["codigo"]) == (409, "texto_portfolio_travado"), r.text
    assert gravados(cena) == antes and SAI.titulo not in para_os_outros(cena)


def test_conta_de_recebimento_nao_devolve_um_portfolio_antigo(cena, monkeypatch):
    def apagar():
        return editar(cena, FICA)

    feitos = no_meio(monkeypatch, rotas, "_normalizar_conta_recebimento", apagar)
    r = cena.amb.cliente.put(
        "/v1/profissional/conta-recebimento",
        headers=cab("t-prof"),
        json={"tipo_pix": "email", "chave_pix": "pro@exemplo.com"},
    )
    assert r.status_code == 200, r.text
    (lado,) = feitos
    assert lado.esperou and lado.fim().status_code == 200
    perfil = cena.modulo.repo.obter("pro-1")
    assert perfil.portfolio == (FICA,) and perfil.conta_recebimento is not None


def test_a_fila_e_por_profissional(cena):
    repo = cena.modulo.repo
    with repo.sob_trava("pro-1"):
        outro = Paralelo(lambda: repo.sob_trava("pro-2").__enter__() or True)
        assert not outro.esperou


def test_perfil_que_mudou_entre_a_conferencia_e_a_fila_responde_503(cena, monkeypatch):
    """A referência estava no perfil (não foi conferida) e sumiu antes da fila."""
    ref = ItemPortfolio("Trabalho 1", f"[Foto:{envio(cena)}]")
    gravar(cena, ref)
    original = rotas._fotos_proprias

    def depois_de_conferir(*args):
        saida = original(*args)
        gravar(cena, FICA)
        return saida

    assert remover(cena, ref).status_code == 201
    monkeypatch.setattr(rotas, "_fotos_proprias", depois_de_conferir)
    r = editar(cena, ref)
    assert (r.status_code, r.json()["codigo"]) == (503, "indisponivel"), r.text
    assert gravados(cena) == (FICA,)


@pytest.mark.parametrize("travado", [False, True])
def test_falha_ao_ler_o_envio_e_503_com_ou_sem_trava(cena, monkeypatch, travado):
    if travado:
        assert remover(cena, SAI).status_code == 201
    ref = ItemPortfolio("Trabalho 4", f"[Foto:{envio(cena)}]")

    def falha(*_):
        raise RuntimeError("banco fora")

    monkeypatch.setattr(cena.repo, "solicitacao", falha)
    antes = gravados(cena)
    r = editar(cena, SAI, FICA, FOTO, ref)
    assert (r.status_code, r.json()["codigo"]) == (503, "indisponivel"), r.text
    assert gravados(cena) == antes
