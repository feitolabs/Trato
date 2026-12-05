"""BE-MIDIA-ERRO no Postgres local: foto de prova que o banco não gravou não responde sucesso, e
mídia e envio entram juntos ou nenhum."""

# ruff: noqa: F811 - o parâmetro com nome da fixture importada é do pytest

from __future__ import annotations

import pytest

from trato.api import rotas_upload
from trato.persistencia.uploads import UploadsPostgres
from trato.uploads.armazenamento import ArmazenamentoFake

from .test_corrida_foto_perfil_postgres import JPEG
from .test_pagamento_postgres import linhas, migrations_novas, pedido_aceito, pg  # noqa: F401

pytestmark = pytest.mark.integracao


@pytest.fixture
def cena(pg):
    app = pg.pagto[0].app
    antes = getattr(app.state, "servico_uploads", None)
    rotas_upload.registrar_rotas(app, ArmazenamentoFake(), UploadsPostgres(pg.banco))
    pg.uploads = app.state.servico_uploads
    yield pg
    app.state.servico_uploads = antes


def pedir(c, pedido_id):
    corpo = {
        "destino": "checkin",
        "nome_arquivo": "chegada.jpg",
        "content_type": "image/jpeg",
        "tamanho_bytes": len(JPEG),
        "pedido_id": pedido_id,
    }
    return c.pagto[0].post("/v1/uploads", json=corpo, headers=c.token("profissional"))


def recusar(c, tabela, condicao="true"):
    with c.local.admin() as con:
        con.execute(
            "create or replace function public.recusa_teste() returns trigger language plpgsql "
            "as $$ begin raise exception 'falha de teste'; end $$"
        )
        con.execute(
            f"create trigger recusa_teste before insert on public.{tabela} "  # noqa: S608
            f"for each row when ({condicao}) execute function public.recusa_teste()"
        )


def liberar(c, tabela):
    with c.local.admin() as con:
        con.execute(f"drop trigger recusa_teste on public.{tabela}")


# o gatilho de `before insert` também roda no `insert ... on conflict` que conclui o envio
@pytest.mark.parametrize(
    ("tabela", "condicao"),
    [("midias", "true"), ("upload_solicitacoes", "new.status = 'concluida'")],
)
def test_falha_ao_gravar_a_prova_e_503_e_nada_fica_pela_metade(cena, tabela, condicao):
    pedido_id = pedido_aceito(cena)
    r = pedir(cena, pedido_id)
    assert r.status_code == 201, r.text
    sol = cena.uploads.repo.solicitacao(r.json()["upload_id"], estrito=True)
    cena.uploads.armazenamento.simular_envio(sol.bucket, sol.caminho, JPEG)

    def concluir():
        return cena.pagto[0].post(
            f"/v1/uploads/{sol.id}/concluir", headers=cena.token("profissional")
        )

    def gravado():
        return linhas(
            cena,
            "select (select count(*) from public.midias where pedido_id = %s), "
            "(select status from public.upload_solicitacoes where id = %s)",
            (pedido_id, sol.id),
        )

    recusar(cena, tabela, condicao)
    try:
        r = concluir()
    finally:
        liberar(cena, tabela)
    assert r.status_code == 503, r.text
    assert gravado() == [(0, "pendente")]
    assert concluir().status_code == 200  # passada a falha, repetir conclui
    assert gravado() == [(1, "concluida")]


def test_falha_ao_registrar_o_pedido_de_envio_e_503(cena):
    pedido_id = pedido_aceito(cena)
    recusar(cena, "upload_solicitacoes")
    try:
        r = pedir(cena, pedido_id)
    finally:
        liberar(cena, "upload_solicitacoes")
    assert r.status_code == 503, r.text
