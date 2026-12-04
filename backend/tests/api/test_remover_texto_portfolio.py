"""BE-219-TEXTOS (Termos 21.9, 20.5): remover item de texto do portfólio, com os cuidados da foto."""

# ruff: noqa: F811 - o parâmetro com nome da fixture importada é do pytest

from __future__ import annotations

import threading
from dataclasses import replace

import pytest
from conftest import cab
from test_mascara_foto_portfolio import envio
from test_medidas import PAINEL, decide, preparar
from test_profissional_upload import _aprovar, e2  # noqa: F401
from test_termos_be2 import enviados, ouvir

from trato.api.admin.repositorios import FiltroAuditoria
from trato.persistencia.erros import BancoIndisponivel
from trato.profissional.repositorio import ItemPortfolio, id_do_item

MOTIVO = "O texto copia o trabalho de outra pessoa, que comprovou a autoria."
SAI = ItemPortfolio("Mosaico veneziano", 'Obra exclusiva "Azulejaria".')
FICA = ItemPortfolio("Sala", None)


@pytest.fixture
def cena(e2):
    preparar(e2.amb)
    _aprovar(e2)
    gravar(e2, SAI, FICA)
    return e2


def gravar(e2, *itens):
    repo = e2.modulo.repo
    repo.salvar(replace(repo.obter("pro-1"), portfolio=itens))


def remover(e2, item=SAI, quem="t-mediador", dono="pro-1", **extra):
    url = f"{PAINEL}/portfolio/{dono}/textos/{id_do_item(item)}/remover"
    return e2.amb.cliente.post(url, json={"motivo": MOTIVO} | extra, headers=cab(quem))


def listar(e2, quem="t-mediador", dono="pro-1"):
    return e2.amb.cliente.get(f"{PAINEL}/portfolio/{dono}/textos", headers=cab(quem))


def sem_bio(e2):
    repo = e2.modulo.repo
    repo.salvar(replace(repo.obter("pro-1"), bio=None))


def para_os_outros(e2) -> list[str]:
    r = e2.amb.cliente.get("/v1/profissionais/pro-1", headers=cab("t-cliente"))
    assert r.status_code == 200, r.text
    return [i["titulo"] for i in r.json()["portfolio"]]


def achado_na_busca(e2, termo: str) -> bool:
    r = e2.amb.cliente.get("/v1/profissionais", params={"q": termo}, headers=cab("t-cliente"))
    assert r.status_code == 200, r.text
    corpo = r.json()
    itens = corpo["itens"] if isinstance(corpo, dict) else corpo
    return any(i["id"] == "pro-1" for i in itens)


def test_remove_avisa_com_o_texto_audita_esconde_e_sai_da_busca(cena):
    _, email = ouvir(cena.amb.cliente.app, cena.amb.contexto)
    assert para_os_outros(cena) == [SAI.titulo, FICA.titulo] and achado_na_busca(cena, "veneziano")
    r = remover(cena, nota_interna="Denúncia pela seção 25.")
    assert r.status_code == 201, r.text
    m = r.json()
    assert (m["tipo"], m["conteudo_tipo"], m["clausulas"]) == (
        "remocao_conteudo", "portfolio_texto", ["21.9"],
    )  # fmt: skip
    assert m["conteudo_id"].replace("-", "") == id_do_item(SAI).replace("-", "")
    assert para_os_outros(cena) == [FICA.titulo]
    assert not achado_na_busca(cena, "veneziano") and achado_na_busca(cena, "sala")
    assert enviados(email, "Medida na sua conta") == ["pro-1"]
    corpo = email.enviados[0].corpo
    assert SAI.titulo in corpo and SAI.descricao in corpo and "Conteste" in corpo
    (minha,) = cena.amb.cliente.get("/v1/me/medidas", headers=cab("t-prof")).json()
    assert minha["motivo"] == MOTIVO and "nota_interna" not in minha
    proprio = cena.get("/v1/profissional/perfil").json()["portfolio"]
    assert [i["titulo"] for i in proprio] == [SAI.titulo, FICA.titulo]  # nada se apaga
    linhas, _ = cena.amb.admin.auditoria.listar(
        FiltroAuditoria(acao="bloqueio.medida_aplicada"), 50, 0
    )
    assert len(linhas) == 1
    de_novo = remover(cena, motivo="Outro motivo para o mesmo texto.")
    assert de_novo.status_code == 200 and de_novo.json()["id"] == m["id"]
    assert enviados(email, "Medida na sua conta") == ["pro-1"]


def test_lista_reversao_e_nova_remocao(cena):
    mid = remover(cena).json()["id"]
    r = listar(cena)
    assert r.status_code == 200 and r.headers["cache-control"] == "no-store", r.text
    sai, fica = r.json()["itens"]
    assert (sai["texto_id"], sai["estado"], sai["no_perfil"]) == (id_do_item(SAI), "removido", True)
    assert sai["medida_id"] == mid and sai["removido_em"] and SAI.titulo in sai["aviso"]
    assert (fica["estado"], fica["medida_id"], fica["aviso"]) == ("visivel", None, None)
    r = cena.amb.cliente.post(
        f"{PAINEL}/{mid}/reverter",
        json={"motivo": "Autoria comprovada pelo profissional."},
        headers=cab("t-mediador"),
    )
    assert r.status_code == 200, r.text
    assert para_os_outros(cena) == [SAI.titulo, FICA.titulo] and achado_na_busca(cena, "veneziano")
    assert {i["estado"] for i in listar(cena).json()["itens"]} == {"visivel"}
    outra = remover(cena)
    assert outra.status_code == 201 and outra.json()["id"] != mid


def test_contestacao_aceita_devolve_o_texto(cena):
    mid = remover(cena).json()["id"]
    r = cena.amb.cliente.post(
        f"/v1/me/medidas/{mid}/contestacao",
        json={"versao": "O texto é meu, tenho o original."},
        headers=cab("t-prof"),
    )
    assert r.status_code in (200, 201), r.text
    assert para_os_outros(cena) == [FICA.titulo]
    assert decide(cena.amb, mid).status_code == 200
    assert para_os_outros(cena) == [SAI.titulo, FICA.titulo]


def test_apagar_e_regravar_o_mesmo_texto_nao_o_traz_de_volta(cena):
    mid = remover(cena).json()["id"]
    gravar(cena, FICA)  # o profissional apaga o item
    itens = listar(cena).json()["itens"]
    (fora,) = [i for i in itens if i["estado"] == "removido"]
    assert (fora["no_perfil"], fora["titulo"], fora["medida_id"]) == (False, None, mid)
    assert SAI.titulo in fora["aviso"]  # a prova continua
    assert remover(cena).status_code == 200  # repetição depois de apagado: a mesma medida
    gravar(cena, FICA, SAI)
    assert para_os_outros(cena) == [FICA.titulo]
    gravar(cena, FICA, ItemPortfolio(SAI.titulo, "Outra descrição."))  # texto diferente
    assert para_os_outros(cena) == [FICA.titulo, SAI.titulo]


def test_oito_remocoes_juntas_uma_medida_so(cena):
    codigos, barreira = [], threading.Barrier(8)

    def tentar():
        barreira.wait()
        codigos.append(remover(cena).status_code)

    fios = [threading.Thread(target=tentar) for _ in range(8)]
    [x.start() for x in fios]
    [x.join(60) for x in fios]
    assert sorted(codigos) == [200] * 7 + [201]


@pytest.mark.parametrize("quem", ["t-financeiro", "t-cliente", "t-prof"])
def test_sem_permissao_nada_muda(cena, quem):
    assert remover(cena, quem=quem).status_code == 403
    assert listar(cena, quem=quem).status_code == 403
    assert para_os_outros(cena) == [SAI.titulo, FICA.titulo]


@pytest.mark.parametrize("dono", ["eq-med", "eq-fin"])  # a própria conta e a de um colega
def test_travas_de_conta_da_equipe(cena, dono):
    assert listar(cena, dono=dono).status_code == 403
    assert remover(cena, dono=dono).status_code == 403


def test_texto_ou_usuario_inexistente_e_entrada_invalida(cena):
    r = remover(cena, item=ItemPortfolio("Nunca existiu"))
    assert (r.status_code, r.json()["codigo"]) == (404, "texto_nao_encontrado"), r.text
    assert listar(cena, dono="nao-existe").json()["codigo"] == "usuario_nao_encontrado"
    assert remover(cena, motivo="  curto ").status_code == 422
    assert remover(cena, titulo="x").status_code == 422
    assert para_os_outros(cena) == [SAI.titulo, FICA.titulo]


def test_sem_conseguir_ler_as_remocoes(cena, monkeypatch):
    def falha(*_):
        raise BancoIndisponivel("fora do ar")

    monkeypatch.setattr(cena.amb.contexto.medidas, "remocoes_de_conteudo", falha)
    assert para_os_outros(cena) == []  # na dúvida, nenhum texto sai
    r = listar(cena)
    assert (r.status_code, r.json()["codigo"]) == (503, "indisponivel"), r.text


# --- a chave não muda quando o app renumera, reordena ou reenvia (BE-219-CHAVE) -----------------

# o app manda o título pela posição; a 1ª referência tem um trecho que a máscara toma por telefone
REF_MASCARADA = "[Foto:0f0b40d7bb76484686f6ee7d35837f51]"
REF_LIMPA = "[Foto:abcdefab-cdef-abcd-efab-cdefabcdefab]"
REF_OUTRA = "[Foto:fedcbafe-dcba-fedc-bafe-dcbafedcbafe]"


def enviar_como_o_app(e2, *descricoes) -> list[str]:
    """PATCH como `servicos_api.dart`: 'Trabalho {posição}'. Devolve as descrições gravadas."""
    portfolio = [{"titulo": f"Trabalho {n}", "descricao": d} for n, d in enumerate(descricoes, 1)]
    r = e2.amb.cliente.patch(
        "/v1/profissional/perfil", headers=cab("t-prof"), json={"portfolio": portfolio}
    )
    assert r.status_code == 200, r.text
    return [i["descricao"] for i in r.json()["portfolio"]]


def descricoes_para_os_outros(e2) -> list[str]:
    r = e2.amb.cliente.get("/v1/profissionais/pro-1", headers=cab("t-cliente"))
    return [i["descricao"] for i in r.json()["portfolio"]]


@pytest.mark.parametrize("ref", [REF_LIMPA, REF_MASCARADA])
def test_apagar_reordenar_e_reenviar_nao_traz_o_removido_de_volta(cena, ref):
    # com a trava, recolocar uma foto apagada exige que ela seja um envio de verdade do dono
    envio(cena, REF_OUTRA[6:-1].replace("-", ""))
    gravado, *_ = enviar_como_o_app(cena, REF_OUTRA, ref)
    gravado = enviar_como_o_app(cena, REF_OUTRA, ref)[1]
    assert (gravado != ref) is (ref == REF_MASCARADA)  # a máscara mexe mesmo nesta referência
    assert remover(cena, ItemPortfolio("Trabalho 2", gravado)).status_code == 201
    assert descricoes_para_os_outros(cena) == [REF_OUTRA]
    enviar_como_o_app(cena, ref)  # apagou o primeiro: o removido vira "Trabalho 1"
    assert descricoes_para_os_outros(cena) == []
    enviar_como_o_app(cena, REF_OUTRA, ref)  # reordenou, com o valor original do aparelho
    assert descricoes_para_os_outros(cena) == [REF_OUTRA]
    enviar_como_o_app(cena, gravado, REF_OUTRA)  # reenvio do que o servidor devolveu (mascarado)
    assert descricoes_para_os_outros(cena) == [REF_OUTRA]
    (removido,) = [i for i in listar(cena).json()["itens"] if i["estado"] == "removido"]
    assert removido["no_perfil"] is True and removido["titulo"] == "Trabalho 1"


def test_so_o_que_ja_estava_gravado_escapa_de_nova_mascara(cena):
    enviar_como_o_app(cena, "Pintura de sala")
    for novo in ("Ligue 31 99999-8888", "Pintura de sala 31 99999-8888"):
        assert "99999" not in enviar_como_o_app(cena, "Pintura de sala", novo)[1]


def test_texto_com_contato_mascarado_continua_removido_no_reenvio(cena):
    original = "Pintura fina. Ligue 31 99999-8888 hoje."
    gravado = enviar_como_o_app(cena, original)[0]
    assert "99999" not in gravado
    assert remover(cena, ItemPortfolio("Trabalho 1", gravado)).status_code == 201
    for reenvio in (original, gravado):
        enviar_como_o_app(cena, reenvio)
        assert descricoes_para_os_outros(cena) == []


@pytest.mark.parametrize(
    ("a", "b"),
    [
        (("Mosaico Veneziano", "Obra única!"), ("MOSAICO  veneziano", "obra unica")),
        (("Straße", "ﬁna ½"), ("STRASSE", "fina 1⁄2")),
        (("Reforma ✨", None), ("reforma", "")),
        (("Trabalho 1", "[Foto:ABCDEF-12]"), ("qualquer outro", "[Foto:abcdef12]")),
    ],
)
def test_mesma_chave_para_o_mesmo_conteudo(a, b):
    assert id_do_item(ItemPortfolio(*a)) == id_do_item(ItemPortfolio(*b))


def test_itens_diferentes_nao_viram_um_so_quando_sobra_pouco():
    diferentes = [
        ("!!!", None), ("???", None), ("✨", None), ("", None), ("", "!!!"), ("!!!", "!!!"),
        ("Привет", None), ("Мир", None), ("★", "abc"), ("", "abc"), ("abc", ""),
        ("T", "[Foto:abc1]"), ("T", "[Foto:abc2]"), ("T1", "[Foto:---]"), ("T2", "[Foto:---]"),
        ("T1", "[Foto:[contato oculto]]"), ("T2", "[Foto:[contato oculto]]"),
        ("ab", "c"), ("a", "bc"), ("Trabalho 1", "abc.jpg"), ("Trabalho 2", "abc.jpg"),
    ]  # fmt: skip
    assert len({id_do_item(ItemPortfolio(*i)) for i in diferentes}) == len(diferentes)


def test_perfil_com_textos_nao_vai_para_cache(cena):
    def perfil():
        return cena.amb.cliente.get("/v1/profissionais/pro-1", headers=cab("t-cliente"))

    assert perfil().headers["cache-control"] == "no-store"
    sem_bio(cena)  # a biografia também é texto removível (21.9)
    gravar(cena)
    assert perfil().json()["portfolio"] == []
    assert perfil().headers.get("cache-control") != "no-store"
