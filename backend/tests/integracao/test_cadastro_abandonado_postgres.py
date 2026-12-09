"""CADASTRO-DUPLICADO: e-mail digitado errado não pode prender CPF nem celular para sempre."""

from __future__ import annotations

import uuid
from collections.abc import Iterator
from datetime import UTC, datetime
from pathlib import Path

import pytest

pytest.importorskip("pgserver", reason="pgserver não instalado")
pytest.importorskip("psycopg")

from trato.persistencia.erros import Duplicado  # noqa: E402
from trato.persistencia.usuarios import CELULAR_EM_USO, CPF_EM_USO, UsuariosPostgres  # noqa: E402

from .conftest import Cenario, montar_cenario  # noqa: E402


@pytest.fixture(scope="module")
def cenario(tmp_path_factory) -> Iterator[Cenario]:
    yield from montar_cenario(Path(tmp_path_factory.mktemp("pgcad")))


def _conta(c: Cenario) -> str:
    novo = str(uuid.uuid4())
    with c.local.admin() as con:
        con.execute(
            "insert into auth.users (id, email) values (%s, %s)", (novo, f"{novo}@teste.local")
        )
    return novo


def _dados(c: Cenario, usuario: str):
    with c.local.admin() as con:
        linha = con.execute(
            "select cpf, telefone from public.usuarios_privados where usuario_id = %s", (usuario,)
        ).fetchone()
    if linha is None:
        return None
    return tuple(linha.values()) if isinstance(linha, dict) else tuple(linha)


def _gravar(repo: UsuariosPostgres, usuario: str, cpf=None, telefone=None) -> None:
    repo.garantir(usuario, "Pessoa Teste")
    repo.registrar_dados_privados(usuario, cpf, telefone)


def test_conta_que_nunca_entrou_libera_e_conta_em_uso_nao(cenario):
    c = cenario
    repo = UsuariosPostgres(c.banco)
    cpf, tel = "52998224725", "+5531900000001"
    errada, certa = _conta(c), _conta(c)
    _gravar(repo, errada, cpf, tel)  # e-mail errado: nunca vai entrar

    assert repo.cpf_disponivel(cpf)
    _gravar(repo, certa, cpf, tel)
    _gravar(repo, certa, cpf, tel)  # "Tentar de novo": nada muda
    assert _dados(c, certa) == (cpf, tel) and _dados(c, errada) == (None, None)

    with c.local.admin() as con:
        con.execute(
            "update auth.users set last_sign_in_at = %s where id = %s", (datetime.now(UTC), certa)
        )
    assert not repo.cpf_disponivel(cpf)
    outra = _conta(c)
    repo.garantir(outra, "Outra Pessoa")
    with pytest.raises(Duplicado, match=CELULAR_EM_USO):
        repo.registrar_dados_privados(outra, None, tel)
    with pytest.raises(Duplicado, match=CPF_EM_USO):
        repo.registrar_dados_privados(outra, cpf, None)
    assert _dados(c, certa) == (cpf, tel) and _dados(c, outra) is None


def test_falha_no_segundo_campo_nao_retira_o_primeiro(cenario):
    c = cenario
    repo = UsuariosPostgres(c.banco)
    cpf, tel = "11144477735", "+5531900000002"
    abandonada, em_uso, nova = _conta(c), _conta(c), _conta(c)
    _gravar(repo, abandonada, cpf, None)
    _gravar(repo, em_uso, None, tel)
    with c.local.admin() as con:
        con.execute(
            "update auth.users set last_sign_in_at = %s where id = %s", (datetime.now(UTC), em_uso)
        )
    repo.garantir(nova, "Nova")
    with pytest.raises(Duplicado):
        repo.registrar_dados_privados(nova, cpf, tel)
    assert _dados(c, abandonada) == (cpf, None) and _dados(c, nova) is None


@pytest.mark.parametrize("coluna", ["email_confirmed_at", "phone_confirmed_at"])
def test_confirmou_e_nunca_entrou_nao_perde_o_dado(cenario, coluna):
    c = cenario
    repo = UsuariosPostgres(c.banco)
    tel = f"+55319{uuid.uuid4().int % 10**8:08d}"
    confirmada, nova = _conta(c), _conta(c)
    _gravar(repo, confirmada, None, tel)
    with c.local.admin() as con:
        sql = f"update auth.users set {coluna} = now() where id = %s"  # noqa: S608 - fixa
        con.execute(sql, (confirmada,))
    repo.garantir(nova, "Nova")
    with pytest.raises(Duplicado, match=CELULAR_EM_USO):
        repo.registrar_dados_privados(nova, None, tel)
    assert _dados(c, confirmada) == (None, tel) and _trilha(c, confirmada) == []


def test_retirada_fica_na_auditoria_sem_o_valor(cenario):
    c = cenario
    repo = UsuariosPostgres(c.banco)
    tel = "+5531900000009"
    antiga, nova = _conta(c), _conta(c)
    _gravar(repo, antiga, None, tel)
    _gravar(repo, nova, None, tel)
    (registro,) = _trilha(c, antiga)
    assert "telefone" in registro and nova in registro and tel[3:] not in registro


def test_sem_a_funcao_nada_e_retirado(cenario):  # por último: apaga a função
    c = cenario
    repo = UsuariosPostgres(c.banco)
    cpf = "39053344705"
    antiga, nova = _conta(c), _conta(c)
    _gravar(repo, antiga, cpf)
    with c.local.admin() as con:
        con.execute("drop function privado.confirmacao_auth(uuid)")
    assert not repo.cpf_disponivel(cpf)
    repo.garantir(nova, "Nova")
    with pytest.raises(Duplicado, match=CPF_EM_USO):
        repo.registrar_dados_privados(nova, cpf, None)
    assert _dados(c, antiga) == (cpf, None)


def _trilha(c: Cenario, usuario: str) -> list[str]:
    with c.local.admin() as con:
        linhas = con.execute(
            "select to_jsonb(a)::text as t from public.auditoria a where a.entidade_id = %s "
            "and a.acao = 'cadastro.dado_retirado_de_conta_abandonada'",
            (usuario,),
        ).fetchall()
    return [linha["t"] if isinstance(linha, dict) else linha[0] for linha in linhas]
