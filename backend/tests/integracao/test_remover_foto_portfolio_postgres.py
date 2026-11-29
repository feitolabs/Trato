"""BE-219 no Postgres local: `medidas_conta` guarda o conteúdo removido, repete sem duplicar e
a reversão libera a foto."""

# ruff: noqa: F811 - o parâmetro com nome da fixture importada é do pytest

from __future__ import annotations

import uuid

import pytest

from trato.api import medidas as regras
from trato.api.portfolio_removido import fotos_removidas
from trato.persistencia.erros import BancoIndisponivel
from trato.persistencia.medidas import Medida
from trato.persistencia.uploads import UploadsPostgres

from .test_disputa_painel_postgres import equipe  # noqa: F401 - fixture
from .test_medidas_postgres import limpar
from .test_pagamento_postgres import linhas, migrations_novas, pg  # noqa: F401


def nova(c, contexto, foto):
    return Medida(
        usuario_id=c.ids["profissional"],
        tipo="remocao_conteudo",
        motivo="A foto é de outro profissional.",
        clausulas=("21.9",),
        inicio_em=contexto.agora(),
        efeito="A foto saiu do seu portfólio.",
        como_contestar=regras.COMO_CONTESTAR,
        aplicada_por=c.ids["med_a"],
        conteudo_tipo="portfolio_foto",
        conteudo_id=foto,
    )


def test_remocao_por_foto_no_banco(pg, equipe):
    limpar(pg)
    contexto = pg.pagto[1]
    dono = pg.ids["profissional"]
    uma, outra = uuid.uuid4().hex, uuid.uuid4().hex
    primeira, criada = regras.aplicar(contexto, nova(pg, contexto, uma))
    assert criada and primeira.conteudo_tipo == "portfolio_foto"
    repetida, criada = regras.aplicar(contexto, nova(pg, contexto, uma))
    assert not criada and repetida.id == primeira.id
    segunda, criada = regras.aplicar(contexto, nova(pg, contexto, outra))
    assert criada and segunda.id != primeira.id  # mesmo motivo, outra foto
    assert fotos_removidas(contexto, dono) == {uma, outra}
    assert linhas(
        pg,
        "select count(*) from public.medidas_conta where usuario_id = %s "
        "and tipo = 'remocao_conteudo' and conteudo_tipo = 'portfolio_foto'",
        (dono,),
    ) == [(2,)]
    assert linhas(pg, "select status from public.usuarios where id = %s", (dono,)) == [("ativo",)]
    assert regras.reverter(contexto, primeira, pg.ids["adm_a"])
    assert fotos_removidas(contexto, dono) == {outra}
    vigentes = contexto.medidas.remocoes_de_conteudo(dono, "portfolio_foto")
    assert [m.id for m in vigentes] == [segunda.id]  # a revertida fica de fora na consulta
    assert contexto.medidas.remocoes_de_conteudo(dono, "outro_tipo") == []
    limpar(pg)


def test_lista_estrita_falha_quando_a_consulta_falha(pg):
    repo = UploadsPostgres(pg.pagto[1].medidas._banco)
    dono = pg.ids["profissional"]
    assert repo.portfolio_do_dono(dono, 10, estrito=True) == []  # sem fotos de verdade
    with pg.local.admin() as con:
        con.execute("alter table public.upload_solicitacoes rename to upload_solicitacoes_fora")
    try:
        assert repo.portfolio_do_dono(dono, 10) == []
        with pytest.raises(BancoIndisponivel):
            repo.portfolio_do_dono(dono, 10, estrito=True)
    finally:
        with pg.local.admin() as con:
            con.execute("alter table public.upload_solicitacoes_fora rename to upload_solicitacoes")
