"""BE-SEG-14 no Postgres local: a trava consultiva por usuário põe em fila quem troca e quem
remove a foto de perfil (21.9); a prova fica."""

# ruff: noqa: F811 - o parâmetro com nome da fixture importada é do pytest

from __future__ import annotations

import threading

import pytest

from trato.api import rotas_upload
from trato.persistencia.uploads import UploadsPostgres
from trato.uploads.armazenamento import ArmazenamentoFake

from .test_disputa_painel_postgres import equipe  # noqa: F401 - fixture
from .test_medidas_postgres import limpar
from .test_pagamento_postgres import linhas, migrations_novas, pg  # noqa: F401

pytestmark = pytest.mark.integracao

JPEG = b"\xff\xd8\xff\xe0\x00\x10JFIF\x00\x01\x01\x00\x00\x01\x00\x01\x00\x00\xff\xd9"
OUTRO = JPEG.replace(b"\x00\x01\x00\x01", b"\x00\x02\x00\x02")


@pytest.fixture
def cena(pg, equipe):
    limpar(pg)
    app = pg.pagto[0].app
    antes = getattr(app.state, "servico_uploads", None)
    rotas_upload.registrar_rotas(app, ArmazenamentoFake(), UploadsPostgres(pg.banco))
    pg.uploads = app.state.servico_uploads
    yield pg
    app.state.servico_uploads = antes
    with pg.local.admin() as con:
        con.execute(
            "update public.usuarios set foto_path = null where id = %s", (pg.ids["profissional"],)
        )
    limpar(pg)


def pendente(c, dados):
    corpo = {
        "destino": "avatar",
        "nome_arquivo": "eu.jpg",
        "content_type": "image/jpeg",
        "tamanho_bytes": len(dados),
    }
    r = c.pagto[0].post("/v1/uploads", json=corpo, headers=c.token("profissional"))
    assert r.status_code == 201, r.text
    sol = c.uploads.repo.solicitacao(r.json()["upload_id"], estrito=True)
    c.uploads.armazenamento.simular_envio(sol.bucket, sol.caminho, dados)
    return sol


def concluir(c, sol):
    return c.pagto[0].post(f"/v1/uploads/{sol.id}/concluir", headers=c.token("profissional"))


def remover(c, sol):
    return c.pagto[0].post(
        f"/v1/admin/medidas/perfil/{c.ids['profissional']}/foto/{sol.id}/remover",
        json={"motivo": "A imagem é de outra pessoa e não foi autorizada."},
        headers=c.token("med_a"),
    )


class Paralelo:
    def __init__(self, chamada) -> None:
        self.saida: list = []
        self._fio = threading.Thread(target=lambda: self.saida.append(chamada()))
        self._fio.start()
        self._fio.join(1.5)
        self.esperou = self._fio.is_alive()

    def fim(self):
        self._fio.join(90)
        assert not self._fio.is_alive() and self.saida, "a chamada não terminou"
        return self.saida[0]


def no_meio(monkeypatch, alvo, nome, chamada, antes=False) -> list[Paralelo]:
    original, feitos = getattr(alvo, nome), []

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

    monkeypatch.setattr(alvo, nome, pausado)
    return feitos


def existe(c, sol) -> bool:
    return (sol.bucket, sol.caminho) in c.uploads.armazenamento.arquivos


def foto_atual(c) -> str:
    return c.uploads.repo.foto_perfil(c.ids["profissional"])


def test_troca_no_meio_da_remocao_espera_e_a_prova_fica(cena, monkeypatch):
    atual = pendente(cena, JPEG)
    assert concluir(cena, atual).status_code == 200
    nova = pendente(cena, OUTRO)
    medidas = cena.pagto[1].medidas
    feitos = no_meio(monkeypatch, medidas, "criar", lambda: concluir(cena, nova), antes=True)
    r = remover(cena, atual)
    assert r.status_code == 201, r.text
    (lado,) = feitos
    assert lado.esperou
    assert lado.fim().status_code == 200
    assert existe(cena, atual) and foto_atual(cena) == nova.caminho


def test_remocao_no_meio_da_troca_espera_e_ve_que_foi_substituida(cena, monkeypatch):
    atual = pendente(cena, JPEG)
    assert concluir(cena, atual).status_code == 200
    nova = pendente(cena, OUTRO)
    feitos = no_meio(
        monkeypatch, cena.uploads.repo, "definir_foto_perfil", lambda: remover(cena, atual)
    )
    assert concluir(cena, nova).status_code == 200
    (lado,) = feitos
    assert lado.esperou
    r = lado.fim()
    assert (r.status_code, r.json()["codigo"]) == (409, "foto_substituida"), r.text
    assert not existe(cena, atual) and foto_atual(cena) == nova.caminho
    assert linhas(cena, "select 1 from pg_locks where locktype = 'advisory'") == []


def test_falha_ao_gravar_o_envio_nao_responde_sucesso_sem_trocar_a_foto(cena):
    atual = pendente(cena, JPEG)
    assert concluir(cena, atual).status_code == 200
    nova = pendente(cena, OUTRO)
    with cena.local.admin() as con:
        con.execute(
            "create function public.recusa_envio() returns trigger language plpgsql as "
            "$$ begin raise exception 'falha de teste'; end $$"
        )
        con.execute(
            "create trigger recusa_envio before insert or update on public.upload_solicitacoes "
            "for each row when (new.status = 'concluida') execute function public.recusa_envio()"
        )
    try:
        r = concluir(cena, nova)
    finally:
        with cena.local.admin() as con:
            con.execute("drop trigger recusa_envio on public.upload_solicitacoes")
            con.execute("drop function public.recusa_envio()")
    assert r.status_code == 503, r.text
    assert foto_atual(cena) == atual.caminho and existe(cena, atual)
    assert concluir(cena, nova).status_code == 200  # passada a falha, repetir conclui
    assert foto_atual(cena) == nova.caminho
