"""CADASTRO-DUPLICADO na API em memória: mesma regra e mensagem clara."""

from __future__ import annotations

import pytest

from trato.api.memoria_app import UsuariosEmMemoria
from trato.persistencia.erros import Duplicado

CPF, TEL = "52998224725", "+5531900000001"


def test_cadastro_corrigido_toma_os_dados_da_conta_que_nunca_entrou():
    repo = UsuariosEmMemoria()
    repo.vincular_cadastro("errada", "errado@x.com", "Ana", CPF, TEL)
    assert repo.cpf_disponivel(CPF)
    for _ in range(2):  # "Tentar de novo" é idempotente
        repo.vincular_cadastro("certa", "certo@x.com", "Ana", CPF, TEL)
    assert repo.cpf_do_usuario("certa") == CPF and repo.cpf_do_usuario("errada") is None


def test_dado_de_conta_em_uso_recusa_sem_dizer_de_quem():
    repo = UsuariosEmMemoria()
    repo.vincular_cadastro("dona", "dona@x.com", "Dona", CPF, TEL)
    repo.acessos.add("dona")
    assert not repo.cpf_disponivel(CPF)
    for cpf, tel, texto in ((CPF, None, "CPF"), (None, TEL, "celular")):
        with pytest.raises(Duplicado, match=texto) as erro:
            repo.vincular_cadastro("outra", "outra@x.com", "Outra", cpf, tel)
        assert "dona" not in str(erro.value).lower()


def test_confirmou_o_email_e_nunca_entrou_nao_perde_o_dado():
    repo = UsuariosEmMemoria()
    repo.vincular_cadastro("dona", "dona@x.com", "Dona", CPF, TEL)
    repo.confirmados.add("dona")
    assert not repo.cpf_disponivel(CPF)
    with pytest.raises(Duplicado):
        repo.vincular_cadastro("outra", "outra@x.com", "Outra", None, TEL)


def test_sem_login_nao_conta_que_o_dado_e_de_outra_conta(amb):
    repo = amb.contexto.usuarios
    dona, nova = "00000000-0000-0000-0000-0000000000aa", "00000000-0000-0000-0000-0000000000bb"
    repo.vincular_cadastro(dona, "d@x.com", "Dona", CPF, TEL)
    repo.acessos.add(dona)
    corpo = {"usuario_id": nova, "email": "n@x.com", "nome": "Nova", "telefone": TEL}
    for extra in ({}, {"cpf": CPF}):
        r = amb.cliente.post("/v1/cadastro/vincular", json={**corpo, **extra})
        assert r.status_code == 204, r.text
    assert repo.cpf_do_usuario(nova) is None and repo.cpf_do_usuario(dona) == CPF
