"""BE-SEG-14 (21.9): remover e trocar a foto de perfil acontecem um de cada vez, e a prova fica."""

# ruff: noqa: F811 - o parâmetro com nome da fixture importada é do pytest

from __future__ import annotations

from conftest import cab
from test_corrida_texto_portfolio import Paralelo, no_meio
from test_profissional_upload import e2  # noqa: F401
from test_remover_foto_perfil_e_bio import (
    JPEG,
    MOTIVO,
    OUTRO,
    admin,
    enviar,
    foto_vista,
    reverter,
)
from test_trava_texto_portfolio import cena  # noqa: F401

from trato.persistencia.erros import BancoIndisponivel

TERCEIRO = JPEG.replace(b"\x00\x01\x00\x01", b"\x00\x03\x00\x03")


def pendente(c, dados=OUTRO):
    """Envio de avatar já no Storage, ainda não concluído."""
    servico = c.amb.cliente.app.state.servico_uploads
    corpo = {
        "destino": "avatar",
        "nome_arquivo": "nova.jpg",
        "content_type": "image/jpeg",
        "tamanho_bytes": len(dados),
    }
    r = c.amb.cliente.post("/v1/uploads", headers=cab("t-prof"), json=corpo)
    assert r.status_code == 201, r.text
    sol = servico.repo.solicitacao(r.json()["upload_id"])
    servico.armazenamento.simular_envio(sol.bucket, sol.caminho, dados)
    return sol


def concluir(c, sol):
    return c.amb.cliente.post(f"/v1/uploads/{sol.id}/concluir", headers=cab("t-prof"))


def remover(c, sol):
    return admin(c, "POST", f"/perfil/pro-1/foto/{sol.id}/remover", json=MOTIVO)


def servico_de(c):
    return c.amb.cliente.app.state.servico_uploads


def existe(c, sol) -> bool:
    return (sol.bucket, sol.caminho) in servico_de(c).armazenamento.arquivos


def test_foto_ja_substituida_nao_e_removida(cena):
    velha, _ = enviar(cena)
    assert enviar(cena, OUTRO)[1].status_code == 200
    r = remover(cena, velha)
    assert (r.status_code, r.json()["codigo"]) == (409, "foto_substituida"), r.text
    assert enviar(cena, TERCEIRO)[1].status_code == 200  # a troca continua funcionando


def test_troca_no_meio_da_remocao_espera_e_a_prova_fica(cena, monkeypatch):
    atual, _ = enviar(cena)
    nova = pendente(cena)
    medidas = cena.amb.contexto.medidas
    feitos = no_meio(
        monkeypatch, medidas, "criar", lambda: concluir(cena, nova), antes=True
    )  # a remoção já conferiu e ainda não gravou
    assert remover(cena, atual).status_code == 201
    (lado,) = feitos
    assert lado.esperou and lado.fim().status_code == 200
    assert existe(cena, atual) and foto_vista(cena) is not None
    assert enviar(cena, JPEG)[1].status_code == 409  # a removida não volta


def test_remocao_no_meio_da_troca_espera_e_ve_que_foi_substituida(cena, monkeypatch):
    atual, _ = enviar(cena)
    nova = pendente(cena)
    repo = servico_de(cena).repo
    feitos = no_meio(monkeypatch, repo, "definir_foto_perfil", lambda: remover(cena, atual))
    assert concluir(cena, nova).status_code == 200
    (lado,) = feitos
    assert lado.esperou
    r = lado.fim()
    assert (r.status_code, r.json()["codigo"]) == (409, "foto_substituida"), r.text


def test_repetir_a_remocao_depois_da_troca_e_idempotente_e_reverter_nao_quebra(cena):
    atual, _ = enviar(cena)
    mid = remover(cena, atual).json()["id"]
    assert enviar(cena, OUTRO)[1].status_code == 200
    r = remover(cena, atual)
    assert (r.status_code, r.json()["id"]) == (200, mid), r.text
    assert existe(cena, atual)
    reverter(cena, mid)
    assert foto_vista(cena) is not None


def test_prova_perdida_nao_trava_o_usuario(cena):
    atual, _ = enviar(cena)
    assert remover(cena, atual).status_code == 201
    servico_de(cena).armazenamento.remover(atual.bucket, atual.caminho)
    assert enviar(cena, OUTRO)[1].status_code == 200
    assert foto_vista(cena) is not None


def test_falha_ao_ler_o_envio_e_503_e_a_foto_nao_e_guardada_em_cache(cena, monkeypatch):
    atual, _ = enviar(cena)
    nova = pendente(cena)
    r = cena.amb.cliente.get("/v1/usuarios/pro-1/foto", headers=cab("t-cliente"))
    assert r.headers["cache-control"] == "no-store"

    def falha(*_, **__):
        raise BancoIndisponivel("fora")

    monkeypatch.setattr(servico_de(cena).repo, "solicitacao", falha)
    assert concluir(cena, nova).status_code == 503
    r = remover(cena, atual)
    assert (r.status_code, r.json()["codigo"]) == (503, "indisponivel"), r.text
    assert existe(cena, atual)


def test_a_fila_e_por_usuario(cena):
    repo = servico_de(cena).repo
    with repo.trava_avatar("pro-1"):
        outro = Paralelo(lambda: repo.trava_avatar("pro-2").__enter__() or True)
        assert not outro.esperou
