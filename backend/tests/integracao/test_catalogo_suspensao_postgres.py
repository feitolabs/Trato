"""CATALOGO-SUSPENSAO no Postgres local: serviço novo bloqueado e liberação só do nível."""

from __future__ import annotations

from collections.abc import Iterator
from dataclasses import replace
from pathlib import Path
from unittest.mock import MagicMock

import pytest

pytest.importorskip("pgserver", reason="pgserver não instalado")
pytest.importorskip("psycopg")

from trato.api.admin.rotas_catalogo import CriarCategoriaIn, criar_categoria  # noqa: E402
from trato.persistencia.bloqueio_nivel import liberar_bloqueios_por_nivel  # noqa: E402
from trato.persistencia.profissionais import ProfissionaisPostgres  # noqa: E402
from trato.profissional.config import obter_config_profissional  # noqa: E402

from .conftest import Cenario, montar_cenario  # noqa: E402
from .pg_local import RAIZ  # noqa: E402


@pytest.fixture(scope="module")
def cenario(tmp_path_factory) -> Iterator[Cenario]:
    yield from montar_cenario(Path(tmp_path_factory.mktemp("pgsusp")))


def _sql(c: Cenario, sql: str, *args):
    with c.local.admin() as con:
        cur = con.execute(sql, args)
        if cur.description is None:
            return []
        return [tuple(x.values()) if isinstance(x, dict) else tuple(x) for x in cur.fetchall()]


def _marcar_grupo(c: Cenario, pro: str, nivel: str) -> str:
    """Perfil com o grupo inteiro marcado; devolve o id do grupo."""
    ((grupo,),) = _sql(c, "select id from public.categoria_grupos order by nome limit 1")
    _sql(
        c,
        "insert into public.perfis_profissional (usuario_id, status, nivel_verificacao) "
        "values (%s, 'aprovado', %s) on conflict (usuario_id) "
        "do update set status = 'aprovado', nivel_verificacao = excluded.nivel_verificacao",
        pro,
        nivel,
    )
    _sql(
        c,
        "insert into public.profissional_grupos values (%s, %s) on conflict do nothing",
        pro,
        grupo,
    )
    _sql(
        c,
        "insert into public.profissional_categorias (profissional_id, categoria_id) "
        "select %s, id from public.categorias where grupo_id = %s and ativa on conflict do nothing",
        pro,
        grupo,
    )
    return str(grupo)


def _novo_servico(c: Cenario, grupo: str, slug: str) -> str:
    ((novo,),) = _sql(
        c,
        "insert into public.categorias (nome, slug, grupo_id, ativa) values (%s, %s, %s, true) "
        "returning id",
        slug,
        slug,
        grupo,
    )
    return str(novo)


def _vinculo(c: Cenario, pro: str, servico: str):
    ((suspensa, bloqueio),) = _sql(
        c,
        "select suspensa_em, bloqueio from public.profissional_categorias "
        "where profissional_id = %s and categoria_id = %s",
        pro,
        servico,
    )
    return suspensa is not None, bloqueio


def _liberar(c: Cenario, **filtro) -> int:
    with c.banco.transacao() as con:
        return liberar_bloqueios_por_nivel(con, **filtro)


def test_nivel_libera_sozinho_e_suspensao_nao(cenario, monkeypatch):
    c = cenario
    com_nivel, sem_nivel = c.ids["profissional"], c.ids["profissional2"]
    grupo = _marcar_grupo(c, com_nivel, "verificado")
    _marcar_grupo(c, sem_nivel, "verificado")
    monkeypatch.setattr(
        obter_config_profissional(),
        "verificacao_nivel_por_categoria",
        {"novo-plus": "verificado_plus"},
    )
    novo = _novo_servico(c, grupo, "novo-plus")
    assert _vinculo(c, com_nivel, novo) == (True, "nivel")  # nasce bloqueado
    assert _liberar(c, categoria_id=novo) == 0

    _sql(
        c,
        "update public.perfis_profissional set nivel_verificacao = 'verificado_plus' "
        "where usuario_id = %s",
        com_nivel,
    )
    assert _liberar(c, profissional_id=com_nivel) == 1
    assert _liberar(c, profissional_id=com_nivel) == 0  # repetir não muda
    assert _vinculo(c, com_nivel, novo) == (False, None)
    assert _vinculo(c, sem_nivel, novo) == (True, "nivel")

    # Suspensão por outro motivo no próprio serviço bloqueado: deixa de ser "só nível".
    _sql(
        c,
        "update public.profissional_categorias set suspensa_em = now() + interval '1 second' "
        "where profissional_id = %s and categoria_id = %s",
        sem_nivel,
        novo,
    )
    assert _vinculo(c, sem_nivel, novo) == (True, None)
    # E com suspensão na categoria, o próximo serviço entra bloqueado sem liberação.
    outro = _novo_servico(c, grupo, "novo-comum")
    assert _vinculo(c, sem_nivel, outro) == (True, None)
    _sql(
        c,
        "update public.perfis_profissional set nivel_verificacao = 'verificado_plus' "
        "where usuario_id = %s",
        sem_nivel,
    )
    assert _liberar(c) == 1  # só o de quem não tem suspensão
    assert _vinculo(c, com_nivel, outro) == (False, None)
    assert _vinculo(c, sem_nivel, outro) == (True, None)
    assert _vinculo(c, sem_nivel, novo) == (True, None)


def test_suspensao_posterior_segura_o_bloqueado_por_nivel(cenario):
    c = cenario
    pro = c.ids["cliente2"]
    grupo = _marcar_grupo(c, pro, "basico")
    preso = _novo_servico(c, grupo, "novo-basico")
    assert _liberar(c, profissional_id=pro) == 0  # "basico" não atinge o mínimo
    _sql(
        c,
        "update public.profissional_categorias set suspensa_em = now() where profissional_id = %s "
        "and categoria_id <> %s",
        pro,
        preso,
    )
    _sql(
        c,
        "update public.perfis_profissional set nivel_verificacao = 'verificado' "
        "where usuario_id = %s",
        pro,
    )
    assert _liberar(c, profissional_id=pro) == 0
    assert _vinculo(c, pro, preso) == (True, "nivel")


def test_servico_criado_no_painel_ja_sai_liberado_para_quem_tem_nivel(cenario):
    c = cenario
    pro = c.ids["cliente"]
    grupo = _marcar_grupo(c, pro, "verificado")
    corpo = CriarCategoriaIn(nome="Painel Novo", grupo_id=grupo, motivo="Serviço novo no painel")
    operador = MagicMock(id=c.ids["equipe1"])
    novo = criar_categoria(corpo, operador=operador, admin=MagicMock(), contexto=c.contexto)
    assert _vinculo(c, pro, novo.id) == (False, None)


@pytest.mark.parametrize("bloqueio", [None, "nivel"])
def test_tirar_e_remarcar_a_categoria_nao_limpa_a_suspensao(cenario, bloqueio):
    c = cenario
    pro = c.ids["profissional"]
    grupo = _marcar_grupo(c, pro, "basico")
    repo = ProfissionaisPostgres(c.banco)
    perfil = repo.obter(pro)
    alvo = perfil.categorias[0]
    _sql(
        c,
        "update public.profissional_categorias set suspensa_em = now(), bloqueio = null "
        "where profissional_id = %s and categoria_id = %s",
        pro,
        alvo,
    )
    _sql(
        c,
        "update public.profissional_categorias set bloqueio = %s "
        "where profissional_id = %s and categoria_id = %s",
        bloqueio,
        pro,
        alvo,
    )
    ((outra,),) = _sql(
        c,
        "select id from public.categorias where ativa and grupo_id <> %s order by nome limit 1",
        grupo,
    )
    repo.salvar(replace(perfil, categorias=(str(outra),), grupos=()))  # tirou
    assert _vinculo(c, pro, alvo) == (True, bloqueio)
    # o tirado não aparece no perfil nem conta para o nível, mas a suspensão fica no banco
    assert str(outra) in repo.obter(pro).categorias and alvo not in repo.obter(pro).categorias
    assert _liberar(c, profissional_id=pro) == 0  # desmarcada não volta sozinha
    repo.salvar(replace(perfil, grupos=(grupo,)))  # remarcou
    assert _vinculo(c, pro, alvo) == (True, bloqueio)
    assert alvo in repo.obter(pro).categorias


def test_removido_com_o_grupo_mantido_nao_volta_quando_o_nivel_sobe(cenario, monkeypatch):
    c = cenario
    pro = c.ids["profissional2"]
    grupo = _marcar_grupo(c, pro, "verificado")
    _sql(
        c,
        "update public.profissional_categorias set suspensa_em = null, bloqueio = null, "
        "removida_em = null where profissional_id = %s",
        pro,
    )
    monkeypatch.setattr(
        obter_config_profissional(),
        "verificacao_nivel_por_categoria",
        {"tirado-plus": "verificado_plus"},
    )
    alvo = _novo_servico(c, grupo, "tirado-plus")
    repo = ProfissionaisPostgres(c.banco)
    perfil = replace(repo.obter(pro), grupos=(grupo,))
    sem_alvo = tuple(x for x in perfil.categorias if x != alvo)
    repo.salvar(replace(perfil, categorias=sem_alvo))  # tirou o serviço, manteve o grupo
    _sql(
        c,
        "update public.perfis_profissional set nivel_verificacao = 'verificado_plus' "
        "where usuario_id = %s",
        pro,
    )
    assert _liberar(c, profissional_id=pro) == 0
    assert _liberar(c, categoria_id=alvo) == 0
    assert _vinculo(c, pro, alvo) == (True, "nivel")
    assert alvo not in repo.obter(pro).categorias
    repo.salvar(replace(perfil, categorias=(*sem_alvo, alvo)))  # remarcou: já tem o nível
    assert _vinculo(c, pro, alvo) == (False, None)
    assert alvo in repo.obter(pro).categorias


def test_rollback_volta_ao_gatilho_anterior(cenario):  # por último
    c = cenario
    sql = RAIZ / "supabase" / "rollback"
    arquivo = next(sql.glob("*_catalogo_suspensao_servico_novo_rollback.sql"))
    with c.local.admin() as con:
        con.execute(arquivo.read_text(encoding="utf-8"))
    assert _liberar(c) == 0  # sem a coluna, não faz nada
