"""BE-219-PERFIL (Termos 21.9): remoção de foto de perfil e de biografia, trava e reversão."""

# ruff: noqa: F811 - o parâmetro com nome da fixture importada é do pytest

from __future__ import annotations

from conftest import cab
from test_profissional_upload import e2  # noqa: F401
from test_remover_texto_portfolio import para_os_outros
from test_trava_texto_portfolio import cena  # noqa: F401

from trato.profissional.repositorio import id_da_bio

MOTIVO = {"motivo": "A imagem é de outra pessoa e não foi autorizada."}
QUEM = "t-mediador"
JPEG = b"\xff\xd8\xff\xe0\x00\x10JFIF\x00\x01\x01\x00\x00\x01\x00\x01\x00\x00\xff\xd9"
OUTRO = JPEG.replace(b"\x00\x01\x00\x01", b"\x00\x02\x00\x02")


def enviar(c, dados=JPEG):
    amb = c.amb
    servico = amb.cliente.app.state.servico_uploads
    r = amb.cliente.post(
        "/v1/uploads",
        headers=cab("t-prof"),
        json={
            "destino": "avatar",
            "nome_arquivo": "eu.jpg",
            "content_type": "image/jpeg",
            "tamanho_bytes": len(dados),
        },
    )
    assert r.status_code == 201, r.text
    sol = servico.repo.solicitacao(r.json()["upload_id"])
    servico.armazenamento.simular_envio(sol.bucket, sol.caminho, dados)
    return sol, amb.cliente.post(f"/v1/uploads/{sol.id}/concluir", headers=cab("t-prof"))


def admin(c, metodo, resto, **kw):
    return c.amb.cliente.request(metodo, f"/v1/admin/medidas{resto}", headers=cab(QUEM), **kw)


def foto_vista(c):
    r = c.amb.cliente.get("/v1/usuarios/pro-1/foto", headers=cab("t-cliente"))
    assert r.status_code == 200, r.text
    return r.json()["url"]


def reverter(c, medida_id):
    r = admin(
        c,
        "POST",
        f"/{medida_id}/reverter",
        json={"motivo": "Autoria comprovada pelo profissional."},
    )
    assert r.status_code == 200, r.text


def test_foto_removida_some_nao_volta_por_reenvio_e_a_reversao_devolve(cena):
    sol, r = enviar(cena)
    assert r.status_code == 200, r.text
    servico = cena.amb.cliente.app.state.servico_uploads
    estado = admin(cena, "GET", "/perfil/pro-1").json()
    assert estado["foto"]["estado"] == "visivel" and estado["foto"]["upload_id"] == sol.id
    url = f"/perfil/pro-1/foto/{sol.id}/remover"
    r = admin(cena, "POST", url, json=MOTIVO)
    assert r.status_code == 201, r.text
    mid = r.json()["id"]
    assert admin(cena, "POST", url, json=MOTIVO).status_code == 200  # repetir não duplica
    assert foto_vista(cena) is None
    assert cena.amb.cliente.get("/v1/publico/profissionais/pro-1").json().get("foto_url") is None

    _, mesmo = enviar(cena)
    assert mesmo.status_code == 409, mesmo.text
    assert foto_vista(cena) is None

    reverter(cena, mid)
    assert foto_vista(cena) is not None

    # removida de novo e trocada: a nova aparece e o arquivo removido fica guardado
    assert admin(cena, "POST", url, json=MOTIVO).status_code == 201
    _, nova = enviar(cena, OUTRO)
    assert nova.status_code == 200, nova.text
    assert foto_vista(cena) is not None
    assert servico.armazenamento.ler(sol.bucket, sol.caminho)


def test_falha_ao_ler_remocoes_nao_entrega_foto_nem_biografia(cena, monkeypatch):
    assert enviar(cena)[1].status_code == 200

    def falha(*_):
        raise RuntimeError("banco fora")

    monkeypatch.setattr(cena.amb.contexto.medidas, "remocoes_de_conteudo", falha)
    assert foto_vista(cena) is None
    assert enviar(cena, OUTRO)[1].status_code == 503
    r = cena.amb.cliente.get("/v1/profissionais/pro-1", headers=cab("t-cliente"))
    assert r.status_code == 200 and r.json()["bio"] is None


def bio_de_fora(c):
    return c.amb.cliente.get("/v1/profissionais/pro-1", headers=cab("t-cliente")).json()["bio"]


def editar_bio(c, texto):
    return c.amb.cliente.patch(
        "/v1/profissional/perfil", headers=cab("t-prof"), json={"bio": texto}
    )


def buscar(c, termo):
    r = c.amb.cliente.get("/v1/profissionais", params={"q": termo}, headers=cab("t-cliente"))
    assert r.status_code == 200, r.text
    return [i["id"] for i in r.json()["itens"]]


def test_biografia_removida_trava_some_da_busca_e_reverte(cena):
    texto = "Pintor de afrescos zzmonumentais"
    assert editar_bio(cena, texto).status_code == 200
    assert "pro-1" in buscar(cena, "zzmonumentais")
    bio_id = admin(cena, "GET", "/perfil/pro-1").json()["bio"]["bio_id"]
    assert bio_id == id_da_bio(texto)
    url = f"/perfil/pro-1/bio/{bio_id}/remover"
    r = admin(cena, "POST", url, json=MOTIVO)
    assert r.status_code == 201, r.text
    mid = r.json()["id"]
    assert bio_de_fora(cena) is None and "pro-1" not in buscar(cena, "zzmonumentais")
    para_os_outros(cena)

    r = editar_bio(cena, texto + "s")
    assert (r.status_code, r.json()["codigo"]) == (409, "bio_travada"), r.text
    assert editar_bio(cena, texto).status_code == 200  # reenviar igual não muda nada
    assert editar_bio(cena, "").status_code == 200
    assert editar_bio(cena, texto).status_code == 409  # apagar e regravar não traz de volta
    assert admin(cena, "POST", url, json=MOTIVO).status_code == 200

    reverter(cena, mid)
    assert editar_bio(cena, texto).status_code == 200
    assert bio_de_fora(cena) == texto


def test_sem_permissao_e_alvo_errado(cena):
    sol, _ = enviar(cena)
    for quem in ("t-prof", "t-cliente", "t-n1"):
        r = cena.amb.cliente.get("/v1/admin/medidas/perfil/pro-1", headers=cab(quem))
        assert r.status_code == 403, quem
    r = admin(cena, "POST", f"/perfil/cli-1/foto/{sol.id}/remover", json=MOTIVO)
    assert r.status_code == 404, r.text
    r = admin(cena, "POST", f"/perfil/pro-1/bio/{id_da_bio('outra')}/remover", json=MOTIVO)
    assert r.status_code == 404, r.text
