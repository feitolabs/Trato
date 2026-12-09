"""BUSCA-DESTAQUE-B no Postgres local descartável: faixa, região, teto e a resposta."""

from __future__ import annotations

from collections.abc import Iterator
from datetime import UTC, datetime, timedelta
from pathlib import Path

import pytest

pytest.importorskip("pgserver", reason="pgserver não instalado")
pytest.importorskip("psycopg")

from trato.persistencia.profissionais import ProfissionaisPostgres  # noqa: E402
from trato.profissional.repositorio import FiltroBusca  # noqa: E402

from .conftest import Cenario, montar_cenario  # noqa: E402


@pytest.fixture(scope="module")
def cenario(tmp_path_factory) -> Iterator[Cenario]:
    yield from montar_cenario(Path(tmp_path_factory.mktemp("pgdest")))


def test_destaque_so_vale_para_relevante_na_regiao_e_tem_teto(cenario):
    c = cenario
    repo = ProfissionaisPostgres(c.banco)
    pro, indicado = c.ids["profissional"], c.ids["cliente"]
    agora = datetime.now(UTC)
    ate = repo.conceder_destaque_indicacao(pro, indicado, agora, dias=30, maximo_dias=14)
    assert ate == agora + timedelta(days=14)

    def achar(**filtro):
        achados, total = repo.buscar(FiltroBusca(**filtro))
        assert total == len(achados)
        return {r.usuario_id: r.destaque_indicacao for r in achados}

    assert achar()[pro] is True
    with c.local.admin() as con:
        con.execute(
            "insert into public.profissional_regioes (profissional_id, cidade_id, bairro) "
            "values (%s, %s, 'Savassi') on conflict do nothing",
            (pro, c.cidade_id),
        )
        con.execute(
            "insert into public.profissional_categorias (profissional_id, categoria_id) "
            "values (%s, %s) on conflict do nothing",
            (pro, c.categoria_id),
        )
    assert achar(cidade_id=c.cidade_id, bairro="Savassi")[pro] is True
    with c.local.admin() as con:
        nome = con.execute("select nome from public.usuarios where id = %s", (pro,)).fetchone()
        con.execute(
            "update public.perfis_profissional set bio = 'zzqx' where usuario_id = %s", (pro,)
        )
    primeiro = (nome["nome"] if isinstance(nome, dict) else nome[0]).split()[0]
    assert achar(texto=primeiro)[pro] is True  # nome digitado: faixa 0
    assert achar(texto="troca de zzqx")[pro] is False  # só a bio casa: sem destaque
    assert achar(texto="zzqx", categorias_proximas=frozenset({c.categoria_id}))[pro] is True

    with c.local.admin() as con:
        con.execute("delete from public.profissional_regioes where profissional_id = %s", (pro,))
    assert achar(cidade_id=c.cidade_id, bairro="Savassi")[pro] is False  # continua na lista
