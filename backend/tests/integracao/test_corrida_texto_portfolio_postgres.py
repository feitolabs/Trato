"""BE-219-CORRIDA no Postgres local: a trava consultiva por profissional põe em fila quem salva o
perfil e quem remove um texto (21.9). Cada teste para um lado entre conferir e gravar."""

# ruff: noqa: F811 - o parâmetro com nome da fixture importada é do pytest

from __future__ import annotations

import threading
from dataclasses import replace

import pytest

from trato.api import medidas as regras
from trato.api import rotas_profissional_cadastro as rotas
from trato.persistencia.profissionais import CatalogoPostgres, ProfissionaisPostgres
from trato.profissional.config import obter_config_profissional
from trato.profissional.repositorio import ItemPortfolio, id_do_item

from .test_disputa_painel_postgres import equipe  # noqa: F401 - fixture
from .test_medidas_postgres import limpar
from .test_pagamento_postgres import linhas, migrations_novas, pg  # noqa: F401

pytestmark = pytest.mark.integracao

SAI = ItemPortfolio("Qqmosaico veneziano", "Obra exclusiva")
FICA = ItemPortfolio("Sala", "Pintura completa")
ALTERADO = ItemPortfolio("Sala nova", "Pintura completa")
ESPERA = 1.5


@pytest.fixture
def cena(pg, equipe):
    limpar(pg)
    http = pg.pagto[0]
    repo = ProfissionaisPostgres(pg.banco)
    anterior_modulo = getattr(http.app.state, "modulo_profissional", None)
    http.app.state.modulo_profissional = rotas.Modulo(
        repo, CatalogoPostgres(pg.banco), obter_config_profissional()
    )
    dono = pg.ids["profissional"]
    antes = repo.obter(dono)
    repo.salvar(replace(antes, status="aprovado", portfolio=(SAI, FICA)))
    pg.repo_perfis, pg.dono = repo, dono
    yield pg
    repo.salvar(antes)
    http.app.state.modulo_profissional = anterior_modulo
    limpar(pg)


def editar(c, *itens):
    corpo = {"portfolio": [{"titulo": i.titulo, "descricao": i.descricao} for i in itens]}
    return c.pagto[0].patch("/v1/profissional/perfil", json=corpo, headers=c.token("profissional"))


def remover(c, item=SAI):
    return c.pagto[0].post(
        f"/v1/admin/medidas/portfolio/{c.dono}/textos/{id_do_item(item)}/remover",
        json={"motivo": "O texto copia o trabalho de outra pessoa."},
        headers=c.token("med_a"),
    )


class Paralelo:
    def __init__(self, chamada) -> None:
        self.saida: list = []
        self._fio = threading.Thread(target=lambda: self.saida.append(chamada()))
        self._fio.start()
        self._fio.join(ESPERA)
        self.esperou = self._fio.is_alive()

    def fim(self):
        self._fio.join(90)
        assert not self._fio.is_alive() and self.saida, "a chamada não terminou"
        return self.saida[0]


def no_meio(monkeypatch, modulo, nome, chamada, antes=False) -> list[Paralelo]:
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


def vigentes(c) -> int:
    return len(c.pagto[1].medidas.remocoes_de_conteudo(c.dono, "portfolio_texto"))


def test_salvar_no_meio_da_remocao_espera_e_cai_na_trava(cena, monkeypatch):
    feitos = no_meio(
        monkeypatch, regras, "aplicar", lambda: editar(cena, SAI, ALTERADO), antes=True
    )
    r = remover(cena)
    assert r.status_code == 201, r.text
    (lado,) = feitos
    assert lado.esperou
    salvo = lado.fim()
    assert (salvo.status_code, salvo.json()["codigo"]) == (409, "texto_portfolio_travado")
    assert cena.repo_perfis.obter(cena.dono).portfolio == (SAI, FICA) and vigentes(cena) == 1


def test_remocao_no_meio_do_salvar_espera_e_ve_o_perfil_novo(cena, monkeypatch):
    # o profissional troca o item que ia ser removido: a remoção só lê depois de ele gravar
    feitos = no_meio(monkeypatch, rotas, "_exigir_texto_liberado", lambda: remover(cena, SAI))
    r = editar(cena, FICA, ALTERADO)
    assert r.status_code == 200, r.text
    (lado,) = feitos
    assert lado.esperou
    resposta = lado.fim()
    assert (resposta.status_code, resposta.json()["codigo"]) == (404, "texto_nao_encontrado")
    assert cena.repo_perfis.obter(cena.dono).portfolio == (FICA, ALTERADO) and vigentes(cena) == 0


def test_conta_de_recebimento_espera_e_nao_devolve_portfolio_antigo(cena, monkeypatch):
    feitos = no_meio(
        monkeypatch, rotas, "_normalizar_conta_recebimento", lambda: editar(cena, FICA)
    )
    r = cena.pagto[0].put(
        "/v1/profissional/conta-recebimento",
        json={"tipo_pix": "email", "chave_pix": "pro@exemplo.com"},
        headers=cena.token("profissional"),
    )
    assert r.status_code == 200, r.text
    (lado,) = feitos
    assert lado.esperou and lado.fim().status_code == 200
    perfil = cena.repo_perfis.obter(cena.dono)
    assert perfil.portfolio == (FICA,) and perfil.conta_recebimento is not None


def test_oito_salvando_e_removendo_juntos_sem_impasse(cena):
    chamadas = [lambda: remover(cena)] * 4 + [lambda: editar(cena, SAI, ALTERADO)] * 4
    barreira, codigos = threading.Barrier(len(chamadas)), []

    def rodar(chamada) -> None:
        barreira.wait()
        codigos.append(chamada().status_code)

    fios = [threading.Thread(target=rodar, args=(f,)) for f in chamadas]
    [f.start() for f in fios]
    [f.join(90) for f in fios]
    assert len(codigos) == 8 and not [x for x in codigos if x >= 500]
    perfil = cena.repo_perfis.obter(cena.dono)
    # ou a remoção chegou antes (todas as edições 409), ou depois (a edição entrou antes)
    assert codigos.count(201) == 1 and vigentes(cena) == 1
    assert perfil.portfolio in ((SAI, FICA), (SAI, ALTERADO))
    assert linhas(cena, "select 1 from pg_locks where locktype = 'advisory'") == []


def test_a_trava_e_por_profissional_e_nao_e_a_das_medidas(cena):
    dono, outro = cena.dono, cena.ids["cliente"]
    with cena.banco.transacao(), cena.repo_perfis.sob_trava(dono):

        def de_fora(semente, quem):
            with cena.local.admin() as con:
                return con.execute(
                    "select pg_try_advisory_xact_lock(hashtextextended(%s, %s))", (quem, semente)
                ).fetchone()[0]

        assert de_fora(219, dono) is False
        assert de_fora(11, dono) is True and de_fora(219, outro) is True
