"""`admin_cli seed-fundadores` no Postgres local descartável: nunca reativa acesso revogado."""

from __future__ import annotations

import uuid

import pytest

pytest.importorskip("pgserver", reason="pgserver não instalado")
pytest.importorskip("psycopg")

from trato.admin_cli import aplicar_seed_fundadores  # noqa: E402
from trato.persistencia.conexao import Banco  # noqa: E402

from .pg_local import BancoLocal  # noqa: E402

PESSOAS = ("novo", "revogado", "inativo", "ativo", "bloqueado")


def _email(nome: str) -> str:
    return f"{nome}@exemplo.invalid"


def _retrato(con) -> list[tuple]:
    return con.execute(
        "select u.nome, u.status, e.papel, e.ativo, e.alcada_centavos, e.revogado_em "
        "from public.usuarios u left join public.equipe e on e.usuario_id = u.id order by u.nome"
    ).fetchall()


def test_so_inclui_quem_nunca_esteve_na_equipe(tmp_path, capsys):
    try:
        local = BancoLocal(tmp_path)
    except Exception as erro:  # noqa: BLE001
        pytest.skip(f"Postgres local indisponível: {erro}")
    ids = {n: str(uuid.uuid4()) for n in PESSOAS}
    with local.admin() as con:
        for nome, uid in ids.items():
            con.execute("insert into auth.users (id, email) values (%s, %s)", (uid, _email(nome)))
        for nome in ("revogado", "inativo", "ativo", "bloqueado"):
            status = "bloqueado" if nome == "bloqueado" else "ativo"
            con.execute(
                "insert into public.usuarios (id, nome, status) values (%s, %s, %s)",
                (ids[nome], nome, status),
            )
        for nome, ativo, revogado in (
            ("revogado", False, "2026-01-01"),
            ("inativo", False, None),
            ("ativo", True, None),
        ):
            con.execute(
                "insert into public.equipe (usuario_id, papel, ativo, alcada_centavos, "
                "revogado_em) values (%s, 'financeiro', %s, 0, %s)",
                (ids[nome], ativo, revogado),
            )
        antes = _retrato(con)
        teto = con.execute(
            "select teto_centavos from public.papeis_alcada where papel = 'administrador'"
        ).fetchone()[0]

    membros = [(_email(n).upper(), n) for n in (*PESSOAS, "sem-conta")]
    banco = Banco(local.uri, papel="")
    try:
        aplicar_seed_fundadores(banco, membros)
        saida = capsys.readouterr().out
        assert "Incluídos como administrador: 1" in saida and "Pulados: 5" in saida
        assert f"{_email('revogado')}: acesso revogado; NÃO reativado" in saida
        assert f"{_email('inativo')}: membro inativo; NÃO reativado" in saida
        assert f"{_email('ativo')}: já está na equipe; nada alterado" in saida
        assert f"{_email('bloqueado')}: usuário com status 'bloqueado'" in saida
        assert f"{_email('sem-conta')}: conta não existe" in saida
        with local.admin() as con:
            depois = _retrato(con)
            contas = con.execute("select count(*) from auth.users").fetchone()[0]
        novo = ("novo", "ativo", "administrador", True, teto, None)
        assert sorted(depois, key=str) == sorted([*antes, novo], key=str)
        assert contas == len(PESSOAS)  # não cria conta de acesso

        aplicar_seed_fundadores(banco, membros)  # repetir não muda nada
        assert "Incluídos como administrador: 0" in capsys.readouterr().out
        with local.admin() as con:
            assert _retrato(con) == depois
    finally:
        banco.fechar()
        local.fechar()
