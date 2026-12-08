"""Selo Fundador no Postgres local descartável: a data original não é reescrita."""

from __future__ import annotations

import uuid
from datetime import UTC, datetime, timedelta

import pytest

pytest.importorskip("pgserver", reason="pgserver não instalado")
pytest.importorskip("psycopg")

from trato.persistencia.conexao import Banco  # noqa: E402
from trato.persistencia.profissionais import ProfissionaisPostgres  # noqa: E402

from .pg_local import BancoLocal  # noqa: E402


def test_conceder_de_novo_preserva_a_data_original(tmp_path):
    try:
        local = BancoLocal(tmp_path)
    except Exception as erro:  # noqa: BLE001
        pytest.skip(f"Postgres local indisponível: {erro}")
    uid = str(uuid.uuid4())
    with local.admin() as con:
        con.execute("insert into auth.users (id) values (%s)", (uid,))
        con.execute("insert into public.usuarios (id, nome) values (%s, 'pro')", (uid,))
        con.execute("insert into public.perfis_profissional (usuario_id) values (%s)", (uid,))
    banco = Banco(local.uri, papel="service_role")
    try:
        repo = ProfissionaisPostgres(banco)
        antes = datetime(2026, 12, 8, 12, tzinfo=UTC)
        depois = antes + timedelta(days=5)
        assert repo.definir_fundador(uid, True, antes).fundador_em == antes
        assert repo.definir_fundador(uid, True, depois).fundador_em == antes
        assert repo.resumo_fundadores(50) == (1, 50)
        assert repo.definir_fundador(uid, False, depois).fundador_em is None
        assert repo.definir_fundador(uid, True, depois).fundador_em == depois
    finally:
        banco.fechar()
        local.fechar()
