"""BE-GARANTIA-ANEXOS: o analista abre só as mídias que o cliente anexou ao relato, com auditoria."""

# ruff: noqa: F811 - o parâmetro com nome da fixture importada é do pytest

from __future__ import annotations

import uuid

from conftest import AGORA, cab
from test_garantia_relato import casos, concluido, relatar
from test_profissional_upload import e2  # noqa: F401

from trato.api.admin.repositorios import FiltroAuditoria
from trato.persistencia.erros import BancoIndisponivel
from trato.uploads.servico import Midia


def _midia(c, por="cli-1", pedido="ped-1"):
    midia = Midia(
        uuid.uuid4().hex, pedido, por, "retrabalho", "pedido-midias",
        f"{pedido}/{uuid.uuid4().hex[:8]}.jpg", "image/jpeg", 10, "x", AGORA,
    )  # fmt: skip
    c.amb.cliente.app.state.servico_uploads.repo.salvar_midia(midia)
    return midia


def _abrir(c, chamado_id, quem="t-n1", motivo="Conferir as fotos do defeito."):
    return c.amb.cliente.post(
        f"/v1/admin/chamados/{chamado_id}/anexos", json={"motivo": motivo}, headers=cab(quem)
    )


def _vistos(c):
    filtro = FiltroAuditoria(acao="dado_pessoal.garantia")
    return c.amb.admin.auditoria.listar(filtro, 20, 0)[0]


def test_so_as_midias_do_relato_com_auditoria_e_sem_cache(e2, monkeypatch):
    concluido(e2.amb)
    minha, alheia = _midia(e2), _midia(e2, por="pro-1")
    forjada = f"Anexos (mídias do pedido): {alheia.id}"
    r = relatar(e2.amb, midia_ids=[minha.id], descricao=f"Descascou tudo.\n{forjada}")
    assert r.status_code == 201, r.text
    (caso,) = casos(e2.amb)
    r = _abrir(e2, caso.id)
    assert r.status_code == 200, r.text
    (item,) = r.json()
    assert item["arquivo_id"] == minha.id and item["url"] and item["expira_em_segundos"] == 300
    assert r.headers["cache-control"] == "no-store" and len(_vistos(e2)) == 1
    assert _abrir(e2, caso.id, "t-cliente").status_code == 403
    assert _abrir(e2, caso.id, "t-financeiro").status_code == 403
    assert _abrir(e2, caso.id, motivo="curto").status_code == 422
    assert _abrir(e2, uuid.uuid4().hex).status_code == 404

    def falha(*_, **__):
        raise BancoIndisponivel("fora")

    monkeypatch.setattr(e2.amb.cliente.app.state.servico_uploads.repo, "midia", falha)
    assert _abrir(e2, caso.id).status_code == 503
    assert len(_vistos(e2)) == 1  # sem entrega, sem registro


def test_chamado_comum_nao_abre_anexos(e2):
    corpo = {"categoria": "duvida", "assunto": "Dúvida", "texto": "oi"}
    r = e2.amb.cliente.post("/v1/sac/chamados", json=corpo, headers=cab("t-cliente"))
    assert _abrir(e2, r.json()["id"]).status_code == 409
