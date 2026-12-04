"""BE-219 (Termos 21.9, 20.5, 17.10): remover foto de portfólio que viola direito autoral ou de
imagem, com aviso, contestação e volta se a medida for revertida."""

# ruff: noqa: F811 - o parâmetro com nome da fixture importada é do pytest

from __future__ import annotations

import threading
import uuid
from dataclasses import replace

import pytest
from conftest import cab
from test_medidas import PAINEL, decide, preparar
from test_profissional_upload import JPEG_COM_EXIF, URL_PUBLICA, _aprovar, e2  # noqa: F401
from test_termos_be2 import enviados, ouvir

from trato.api import rotas_profissional_cadastro as rotas_cadastro
from trato.api.admin.repositorios import FiltroAuditoria
from trato.persistencia.erros import BancoIndisponivel
from trato.persistencia.uploads import UploadsPostgres

MOTIVO = "A foto é de outro profissional, que comprovou a autoria."
MINHAS = "/v1/me/medidas"


def foto(e2) -> str:
    pedir, concluir = e2.enviar("t-prof", "portfolio", JPEG_COM_EXIF)
    assert concluir.status_code == 200, concluir.text
    return pedir.json()["upload_id"]


@pytest.fixture
def cena(e2):
    preparar(e2.amb)
    _aprovar(e2)  # depois: `preparar` grava o pro-1 como cliente
    return e2


def remover(e2, upload_id, quem="t-mediador", **extra):
    corpo = {"motivo": MOTIVO} | extra
    return e2.amb.cliente.post(
        f"{PAINEL}/portfolio/{upload_id}/remover", json=corpo, headers=cab(quem)
    )


def publicas(e2) -> list[str]:
    r = e2.amb.cliente.get(URL_PUBLICA.format("pro-1"))
    assert r.status_code == 200, r.text
    return r.json()["portfolio"]


def link(e2, upload_id):
    r = e2.amb.cliente.get(
        f"/v1/usuarios/pro-1/portfolio/{upload_id}/foto", headers=cab("t-cliente")
    )
    assert r.status_code == 200, r.text
    return r.json()["url"]


def avisos_de_remocao(email) -> list:
    return enviados(email, "Medida na sua conta")


def test_remove_avisa_audita_e_esconde_sem_apagar_o_arquivo(cena):
    _, email = ouvir(cena.amb.cliente.app, cena.amb.contexto)
    sai, fica = foto(cena), foto(cena)
    assert len(publicas(cena)) == 2 and link(cena, sai)
    arquivos = dict(cena.armazenamento.arquivos)
    r = remover(cena, sai, nota_interna="Denúncia pelo canal da seção 25.")
    assert r.status_code == 201, r.text
    m = r.json()
    assert (m["tipo"], m["conteudo_tipo"], m["clausulas"]) == (
        "remocao_conteudo", "portfolio_foto", ["21.9"],
    )  # fmt: skip
    assert m["motivo_completo"] == MOTIVO and "Conteste em até 30 dias" in m["como_contestar"]
    assert m["contestavel_ate"] and m["usuario_id"] == "pro-1"
    assert len(publicas(cena)) == 1 and link(cena, sai) is None and link(cena, fica)
    assert cena.armazenamento.arquivos == arquivos  # prova guardada para a contestação
    assert avisos_de_remocao(email) == ["pro-1"]
    (minha,) = cena.amb.cliente.get(MINHAS, headers=cab("t-prof")).json()
    assert minha["tipo"] == "remocao_conteudo" and minha["motivo"] == MOTIVO
    assert "nota_interna" not in minha
    linhas, _ = cena.amb.admin.auditoria.listar(
        FiltroAuditoria(acao="bloqueio.medida_aplicada"), 50, 0
    )
    assert len(linhas) == 1

    for motivo in (MOTIVO, "Outro texto para a mesma foto já removida."):
        de_novo = remover(cena, sai, motivo=motivo)
        assert de_novo.status_code == 200 and de_novo.json()["id"] == m["id"], de_novo.text
    assert avisos_de_remocao(email) == ["pro-1"]  # sem novo aviso


def test_o_mesmo_motivo_em_outra_foto_remove_tambem_a_outra(cena):
    uma, outra = foto(cena), foto(cena)
    a, b = remover(cena, uma), remover(cena, outra)
    assert (a.status_code, b.status_code) == (201, 201), b.text
    assert a.json()["id"] != b.json()["id"] and publicas(cena) == []


def test_oito_remocoes_juntas_uma_medida_so(cena):
    sai = foto(cena)
    codigos, barreira = [], threading.Barrier(8)

    def tentar():
        barreira.wait()
        codigos.append(remover(cena, sai).status_code)

    fios = [threading.Thread(target=tentar) for _ in range(8)]
    [x.start() for x in fios]
    [x.join(60) for x in fios]
    assert sorted(codigos) == [200] * 7 + [201]


def test_contestacao_aceita_reverte_e_a_foto_volta(cena):
    sai = foto(cena)
    mid = remover(cena, sai).json()["id"]
    r = cena.amb.cliente.post(
        f"{MINHAS}/{mid}/contestacao",
        json={"versao": "A foto é minha, tenho o original."},
        headers=cab("t-prof"),
    )
    assert r.status_code in (200, 201), r.text
    assert link(cena, sai) is None  # contestar não devolve sozinho
    r = decide(cena.amb, mid)
    assert r.status_code == 200, r.text
    assert link(cena, sai) and len(publicas(cena)) == 1
    outra_vez = remover(cena, sai)  # revertida, pode haver nova remoção
    assert outra_vez.status_code == 201 and outra_vez.json()["id"] != mid


@pytest.mark.parametrize("quem", ["t-financeiro", "t-cliente", "t-prof"])
def test_sem_papel_autorizado_nada_acontece(cena, quem):
    sai = foto(cena)
    assert remover(cena, sai, quem=quem).status_code in (401, 403)
    assert link(cena, sai) and len(publicas(cena)) == 1


def test_entrada_invalida_e_foto_que_nao_e_do_portfolio(cena):
    sai = foto(cena)
    for corpo in ({"motivo": "   curto  "}, {"motivo": MOTIVO, "usuario_id": "x"}):
        r = cena.amb.cliente.post(
            f"{PAINEL}/portfolio/{sai}/remover", json=corpo, headers=cab("t-mediador")
        )
        assert r.status_code == 422, r.text
    pedir, _ = cena.enviar("t-prof", "avatar", JPEG_COM_EXIF)
    for alvo in ("nao-existe", pedir.json()["upload_id"]):
        r = remover(cena, alvo)
        assert r.status_code == 404 and r.json()["codigo"] == "foto_nao_encontrada", r.text
    assert link(cena, sai)


def test_falha_ao_ler_as_remocoes_nao_mostra_foto_no_perfil_publico(cena, monkeypatch):
    foto(cena)

    def falha(*_args, **_kwargs):
        raise RuntimeError("banco fora")

    monkeypatch.setattr(cena.amb.contexto.medidas, "remocoes_de_conteudo", falha)
    assert publicas(cena) == []


# --- lista para o painel -----------------------------------------------------------------------


def listar(e2, quem="t-mediador", dono="pro-1", **params):
    return e2.amb.cliente.get(f"{PAINEL}/portfolio/{dono}", params=params, headers=cab(quem))


def test_lista_mostra_visivel_e_removida_e_a_reversao_volta(cena):
    sai, fica = foto(cena), foto(cena)
    medida = remover(cena, sai).json()
    r = listar(cena)
    assert r.status_code == 200, r.text
    assert r.headers["cache-control"] == "no-store"
    corpo = r.json()
    assert (corpo["profissional_id"], corpo["tem_mais"]) == ("pro-1", False)
    assert corpo["url_expira_em_segundos"] == 300
    fotos = {f["upload_id"]: f for f in corpo["fotos"]}
    assert set(fotos) == {sai, fica}
    assert (fotos[sai]["estado"], fotos[sai]["medida_id"]) == ("removida", medida["id"])
    assert fotos[sai]["removida_em"] and fotos[sai]["url"]  # a prova continua visível à equipe
    assert (fotos[fica]["estado"], fotos[fica]["medida_id"]) == ("visivel", None)
    assert all("expira=300" in f["url"] and f["content_type"] for f in fotos.values())
    assert not {"caminho", "bucket", "dono_id"} & set(fotos[sai])
    r = cena.amb.cliente.post(
        f"{PAINEL}/{medida['id']}/reverter",
        json={"motivo": "Autoria comprovada pelo profissional."},
        headers=cab("t-mediador"),
    )
    assert r.status_code == 200, r.text
    assert {f["estado"] for f in listar(cena).json()["fotos"]} == {"visivel"}


def test_lista_respeita_o_limite_e_o_storage_fora_do_ar(cena, monkeypatch):
    foto(cena), foto(cena)
    um = listar(cena, limite=1).json()
    assert len(um["fotos"]) == 1 and um["tem_mais"] is True
    assert listar(cena, limite=2).json()["tem_mais"] is False
    for ruim in (0, 201):
        assert listar(cena, limite=ruim).status_code == 422

    def fora(*_):
        raise RuntimeError("storage fora")

    monkeypatch.setattr(cena.armazenamento, "url_leitura", fora)
    assert [f["url"] for f in listar(cena).json()["fotos"]] == [None, None]


@pytest.mark.parametrize("quem", ["t-financeiro", "t-prof", "t-cliente"])
def test_lista_recusa_quem_nao_e_da_equipe(cena, quem):
    foto(cena)
    r = listar(cena, quem=quem)
    assert r.status_code == 403, r.text
    assert "expira=" not in r.text
    assert cena.amb.cliente.get(f"{PAINEL}/portfolio/pro-1").status_code == 401


def test_lista_de_usuario_inexistente(cena):
    r = listar(cena, dono="nao-existe")
    assert (r.status_code, r.json()["codigo"]) == (404, "usuario_nao_encontrado"), r.text


@pytest.mark.parametrize("dono", ["eq-med", "eq-fin"])  # a própria conta e a de um colega
def test_lista_tem_as_mesmas_travas_de_conta_da_remocao(cena, dono):
    r = listar(cena, dono=dono)
    assert r.status_code == 403, r.text


# --- ressalvas da Segurança --------------------------------------------------------------------


def test_banco_fora_do_ar_na_lista_e_503_e_o_perfil_publico_nao_muda(cena, monkeypatch):
    foto(cena)
    repo = cena.amb.cliente.app.state.servico_uploads.repo
    original = repo.portfolio_do_dono

    def so_o_estrito_falha(dono, limite, estrito=False):
        if estrito:
            raise BancoIndisponivel("fora do ar")
        return original(dono, limite)

    monkeypatch.setattr(repo, "portfolio_do_dono", so_o_estrito_falha)
    r = listar(cena)
    assert (r.status_code, r.json()["codigo"]) == (503, "indisponivel"), r.text
    assert "fotos" not in r.json() and len(publicas(cena)) == 1


def test_falha_ao_ler_as_remocoes_na_lista_e_503(cena, monkeypatch):
    foto(cena)

    def falha(*_):
        raise BancoIndisponivel("fora do ar")

    monkeypatch.setattr(cena.amb.contexto.medidas, "remocoes_de_conteudo", falha)
    r = listar(cena)
    assert (r.status_code, r.json()["codigo"]) == (503, "indisponivel"), r.text


class _BancoQuebrado:
    def transacao(self):
        raise BancoIndisponivel("fora do ar")


def test_repositorio_estrito_nao_troca_falha_por_lista_vazia():
    repo = UploadsPostgres(_BancoQuebrado())
    dono = str(uuid.uuid4())
    assert repo.portfolio_do_dono(dono, 10) == []  # o perfil público segue como antes
    with pytest.raises(BancoIndisponivel):
        repo.portfolio_do_dono(dono, 10, estrito=True)


def pedir_link(e2, upload_id):
    return e2.amb.cliente.get(
        f"/v1/usuarios/pro-1/portfolio/{upload_id}/foto", headers=cab("t-cliente")
    )


def test_quem_entrega_url_assinada_nao_deixa_guardar_em_cache(cena):
    repo = cena.modulo.repo  # sem biografia: ela sozinha já impede o cache (21.9)
    repo.salvar(replace(repo.obter("pro-1"), bio=None))
    sem_foto = cena.amb.cliente.get(URL_PUBLICA.format("pro-1"))
    assert sem_foto.json()["portfolio"] == [] and sem_foto.json()["foto_url"] is None
    assert sem_foto.headers["cache-control"] == "public, max-age=60"  # sem URL, como antes
    uma = foto(cena)
    perfil = cena.amb.cliente.get(URL_PUBLICA.format("pro-1"))
    assert perfil.json()["portfolio"] and perfil.headers["cache-control"] == "no-store"
    assert pedir_link(cena, uma).headers["cache-control"] == "no-store"
    assert remover(cena, uma).status_code == 201
    sumiu = pedir_link(cena, uma)  # a resposta sem URL também não fica guardada
    assert sumiu.json()["url"] is None and sumiu.headers["cache-control"] == "no-store"


def test_so_a_foto_de_perfil_assinada_ja_impede_o_cache(cena, monkeypatch):
    monkeypatch.setattr(rotas_cadastro, "_foto_publica", lambda *_: "https://assinada.invalid/x")
    r = cena.amb.cliente.get(URL_PUBLICA.format("pro-1"))
    assert r.json()["portfolio"] == [] and r.headers["cache-control"] == "no-store"


def test_remocao_antiga_nao_reaparece_depois_de_muitas_revertidas(cena):
    antiga = foto(cena)
    assert remover(cena, antiga).status_code == 201
    medidas = cena.amb.contexto.medidas
    (base,), _ = medidas.listar(usuario_id="pro-1", tipo="remocao_conteudo")
    for _ in range(501):  # mais que o antigo limite de 500, todas mais novas e revertidas
        nova, criada = medidas.criar(replace(base, id=None, conteudo_id=uuid.uuid4().hex))
        assert criada and medidas.mudar(nova.id, {"revertida_em": cena.amb.contexto.agora()})
    assert publicas(cena) == [] and link(cena, antiga) is None
    assert [f["estado"] for f in listar(cena).json()["fotos"]] == ["removida"]
    assert [m.conteudo_id for m in medidas.remocoes_de_conteudo("pro-1", "portfolio_foto")] == [
        antiga
    ]
