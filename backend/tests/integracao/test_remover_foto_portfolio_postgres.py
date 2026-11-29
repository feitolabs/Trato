"""BE-219 no Postgres local: `medidas_conta` guarda o conteúdo removido, repete sem duplicar e
a reversão libera a foto."""

# ruff: noqa: F811 - o parâmetro com nome da fixture importada é do pytest

from __future__ import annotations

import random
import uuid
from dataclasses import replace
from functools import partial

import pytest
from psycopg.types.json import Jsonb

from trato.api import medidas as regras
from trato.api.portfolio_removido import (
    fotos_removidas,
    ids_de_textos_removidos,
    textos_visiveis,
)
from trato.persistencia.erros import BancoIndisponivel
from trato.persistencia.medidas import Medida
from trato.persistencia.profissionais import ProfissionaisPostgres
from trato.persistencia.uploads import UploadsPostgres
from trato.profissional.repositorio import (
    ID_DO_ITEM_SQL,
    FiltroBusca,
    ItemPortfolio,
    id_do_item,
)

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


def test_texto_removido_sai_da_busca_no_banco(pg, equipe):
    limpar(pg)
    contexto = pg.pagto[1]
    dono = pg.ids["profissional"]
    repo = ProfissionaisPostgres(pg.banco)
    sai = ItemPortfolio('Zzmosaico "raro" çãé', "Linha 1\nlinha 2 \ barra")
    fica = ItemPortfolio("Zzsancaria", None)
    antes = repo.obter(dono)
    assert antes is not None
    repo.salvar(replace(antes, status="aprovado", portfolio=(sai, fica)))

    def acha(termo):
        esconder = partial(ids_de_textos_removidos, contexto)  # como a rota preenche
        achados, _ = repo.buscar(FiltroBusca(texto=termo, limite=50, itens_removidos=esconder))
        return any(x.usuario_id.replace("-", "") == dono.replace("-", "") for x in achados)

    try:
        assert acha("zzmosaico") and acha("zzsancaria")
        # o banco calcula o mesmo id que o Python, também com acento, aspas e quebra de linha
        ids = linhas(
            pg,
            "select (" + ID_DO_ITEM_SQL + ")::text from public.perfis_profissional p, "  # noqa: S608
            "jsonb_array_elements(p.portfolio) item where p.usuario_id = %s",
            (dono,),
        )
        assert sorted(x for (x,) in ids) == sorted([id_do_item(sai), id_do_item(fica)])
        medida, criada = regras.aplicar(
            contexto,
            replace(nova(pg, contexto, id_do_item(sai)), conteudo_tipo="portfolio_texto"),
        )
        assert criada
        assert not acha("zzmosaico") and acha("zzsancaria")
        assert textos_visiveis(contexto, dono, (sai, fica)) == [fica]
        assert regras.reverter(contexto, medida, pg.ids["adm_a"])
        assert acha("zzmosaico") and textos_visiveis(contexto, dono, (sai, fica)) == [sai, fica]
    finally:
        repo.salvar(antes)
        limpar(pg)


PEDACOS = (
    "a", "B", "z", "9", " ", "  ", "\t", "\n", ".", "!", "?", "-", "_", "%", "'", '"', "\\", "[",
    "]", "(", "ç", "Ã", "é", "É", "é", "ß", "ẞ", "ﬁ", "½", "²", "ª", "º", "×", "÷", "Ø",
    "ø", "Æ", "Œ", "Ł", "Đ", "İ", "ſ", "K", "Ａ", "１", "П", "п", "Σ", "ς", "漢", "ひ",
    "ا", "✨", "★", "→", "“", "”", "…", " ", "​", " ", "　", "️",
    "﻿", "\U0001f600", "[contato oculto]", "[Foto:", "Foto:",
)  # fmt: skip


def amostras() -> list[ItemPortfolio]:
    sorte = random.Random(219)  # noqa: S311 - só para repetir sempre as mesmas amostras

    def texto() -> str:
        return "".join(sorte.choice(PEDACOS) for _ in range(sorte.randint(0, 12)))

    itens = [ItemPortfolio(p, p) for p in PEDACOS]
    itens += [ItemPortfolio(texto(), texto() or None) for _ in range(1500)]
    itens += [ItemPortfolio(texto(), f"[Foto:{texto()}]") for _ in range(700)]
    itens += [
        ItemPortfolio("", None),
        ItemPortfolio("Trabalho 1", "[Foto:0f0b40d7bb[contato oculto]f6ee7d35837f51]"),
        ItemPortfolio("T", "[Foto:[contato oculto]]"),
        ItemPortfolio("T", "[Foto:abc]\n"),
        ItemPortfolio("T", "[foto:abc]"),
    ]
    return itens


def test_o_id_do_item_e_igual_no_python_e_no_banco(pg):
    itens = amostras()
    dados = Jsonb([{"titulo": i.titulo, "descricao": i.descricao} for i in itens])
    achados = linhas(
        pg,
        "select (" + ID_DO_ITEM_SQL + ")::text "  # noqa: S608
        "from jsonb_array_elements(%s) with ordinality as e(item, n) order by n",
        (dados,),
    )
    diferentes = [
        (i, no_banco)
        for i, (no_banco,) in zip(itens, achados, strict=True)
        if no_banco != id_do_item(i)
    ]
    assert diferentes[:5] == []


def test_busca_no_banco_ignora_o_removido_depois_de_renumerar(pg, equipe):
    limpar(pg)
    contexto = pg.pagto[1]
    dono = pg.ids["profissional"]
    repo = ProfissionaisPostgres(pg.banco)
    antes = repo.obter(dono)
    ref = "[Foto:zzrefabc[contato oculto]ff01]"
    repo.salvar(
        replace(antes, status="aprovado", portfolio=(ItemPortfolio("Trabalho 7 zzsete", ref),))
    )

    def acha(termo):
        esconder = partial(ids_de_textos_removidos, contexto)
        achados, _ = repo.buscar(FiltroBusca(texto=termo, limite=50, itens_removidos=esconder))
        return any(x.usuario_id.replace("-", "") == dono.replace("-", "") for x in achados)

    try:
        assert acha("zzsete")
        item = repo.obter(dono).portfolio[0]
        regras.aplicar(
            contexto,
            replace(nova(pg, contexto, id_do_item(item)), conteudo_tipo="portfolio_texto"),
        )
        repo.salvar(replace(repo.obter(dono), portfolio=(ItemPortfolio("Trabalho 1 zzum", ref),)))
        assert not acha("zzum") and not acha("zzrefabc")
    finally:
        repo.salvar(antes)
        limpar(pg)
