"""MeiPostgres.obter_varios: uma consulta para a lista do painel (Postgres local descartável)."""

from __future__ import annotations

import uuid

import pytest

pytest.importorskip("pgserver", reason="pgserver não instalado")
pytest.importorskip("psycopg")

from trato.persistencia.conexao import Banco  # noqa: E402
from trato.persistencia.mei import MeiPostgres  # noqa: E402
from trato.profissional.mei import ServicoMei, StatusMei  # noqa: E402

from .pg_local import BancoLocal  # noqa: E402


def test_obter_varios_traz_so_os_perfis_pedidos(tmp_path):
    try:
        local = BancoLocal(tmp_path)
    except Exception as erro:  # noqa: BLE001
        pytest.skip(f"Postgres local indisponível: {erro}")
    a, b, c = (str(uuid.uuid4()) for _ in range(3))
    with local.admin() as con:
        for uid, nome in ((a, "a"), (b, "b"), (c, "cliente")):
            con.execute("insert into auth.users (id) values (%s)", (uid,))
            con.execute("insert into public.usuarios (id, nome) values (%s, %s)", (uid, nome))
        con.execute(
            "insert into public.perfis_profissional (usuario_id, cnpj, mei_status, tipo_cnpj) "
            "values (%s, '11222333000181', 'valido', 'mei')",
            (a,),
        )
        con.execute("insert into public.perfis_profissional (usuario_id) values (%s)", (b,))
    banco = Banco(local.uri, papel="service_role")
    try:
        servico = ServicoMei(repo=MeiPostgres(banco))
        r = servico.status_varios([a, b, c, "nao-uuid"])
        assert r[a].mei_status is StatusMei.VALIDO and r[a].cnpj == "11222333000181"
        assert r[b].mei_status is StatusMei.NAO_INFORMADO and r[b].cnpj is None
        assert r[c].mei_status is StatusMei.NAO_INFORMADO  # sem perfil
        assert r["nao-uuid"].mei_status is StatusMei.NAO_INFORMADO
    finally:
        banco.fechar()
        local.fechar()
