"""BE-219-TRAVA (Termos 21.9): com um texto removido em vigor, o profissional apaga, reordena e
adiciona fotos, mas não cria nem altera textos."""

# ruff: noqa: F811 - o parâmetro com nome da fixture importada é do pytest

from __future__ import annotations

import pytest
from conftest import cab
from test_mascara_foto_portfolio import com_hifens, envio
from test_medidas import PAINEL, preparar
from test_profissional_upload import _aprovar, e2  # noqa: F401
from test_remover_texto_portfolio import gravar, listar, para_os_outros, remover
from test_termos_be2 import enviados, ouvir

from trato.persistencia.erros import BancoIndisponivel
from trato.profissional.repositorio import ItemPortfolio, id_do_item

SAI = ItemPortfolio("Mosaico veneziano", 'Obra exclusiva "Azulejaria".')
FICA = ItemPortfolio("Sala", "Pintura completa")
# o que o app grava: título pela posição e a referência da foto
FOTO = ItemPortfolio("Trabalho 3", "[Foto:abcdefabcdefabcdefabcdefabcdefab]")
INICIO = (SAI, FICA, FOTO)
NOVA_A = "1111aaaa2222bbbb3333cccc4444dddd"


@pytest.fixture
def cena(e2):
    preparar(e2.amb)
    _aprovar(e2)
    gravar(e2, *INICIO)
    return e2


@pytest.fixture
def travado(cena):
    r = remover(cena, SAI)
    assert r.status_code == 201, r.text
    cena.medida = r.json()["id"]
    return cena


def editar(e2, *itens, **extra):
    corpo = {"portfolio": [{"titulo": i.titulo, "descricao": i.descricao} for i in itens]}
    return e2.amb.cliente.patch(
        "/v1/profissional/perfil", headers=cab("t-prof"), json=corpo | extra
    )


def gravados(e2) -> tuple[ItemPortfolio, ...]:
    return e2.modulo.repo.obter("pro-1").portfolio


def recusado(e2, *itens) -> None:
    antes = e2.modulo.repo.obter("pro-1")
    r = editar(e2, *itens, bio="Bio que não pode ser salva junto.")
    assert (r.status_code, r.json()["codigo"]) == (409, "texto_portfolio_travado"), r.text
    assert "apagar, reordenar e adicionar fotos" in r.json()["detail"]
    assert e2.modulo.repo.obter("pro-1") == antes  # nada foi salvo


def aceito(e2, *itens) -> None:
    r = editar(e2, *itens)
    assert r.status_code == 200, r.text


@pytest.mark.parametrize(
    "itens",
    [
        (SAI, ItemPortfolio("Sala", "Pintura completo"), FOTO),  # uma letra
        (SAI, ItemPortfolio("Salas", "Pintura completa"), FOTO),  # uma letra no título
        (SAI, ItemPortfolio("SALA", "Pintura completa"), FOTO),  # só caixa: mesmo id
        (SAI, ItemPortfolio("Sala", "Pintura, completa!"), FOTO),  # só pontuação
        (ItemPortfolio(SAI.titulo + "s", SAI.descricao), FICA, FOTO),  # o próprio removido
        (SAI, FICA, FOTO, ItemPortfolio("Novo", "Texto novo")),
        (SAI, FICA, FOTO, ItemPortfolio("Trabalho 4", "Texto novo")),
        (SAI, FICA, FOTO, ItemPortfolio("Novo título", None)),
        # texto no título de uma foto que já existia (o título não entra no id dela)
        (SAI, FICA, ItemPortfolio(SAI.titulo, FOTO.descricao)),
        (SAI, FICA, ItemPortfolio("Trabalho 3 mosaico", FOTO.descricao)),
        (SAI, FICA, ItemPortfolio("trabalho 3", FOTO.descricao)),
        (SAI, FICA, ItemPortfolio("Trabalho 1000", FOTO.descricao)),
        (SAI, FICA, ItemPortfolio("Trabalho 3", "[Foto:abcd-efab cdefabcdefabcdefabcdefab]")),
        # misturar o título de um com a descrição de outro
        (SAI, ItemPortfolio("Sala", SAI.descricao), FOTO),
        # renumerar item sem foto mudaria o id: o removido voltaria
        (ItemPortfolio("Trabalho 1", SAI.descricao), FICA, FOTO),
    ],
)
def test_criar_ou_alterar_texto_e_recusado(travado, itens):
    recusado(travado, *itens)
    assert SAI.titulo not in para_os_outros(travado)


def test_apagar_reordenar_renumerar_foto_e_duplicar_pode(travado):
    aceito(travado, *INICIO)  # reenvio igual
    aceito(travado, FOTO, SAI, FICA)
    aceito(travado, ItemPortfolio("Trabalho 1", FOTO.descricao), FICA)  # apagou e renumerou
    assert para_os_outros(travado) == ["Trabalho 1", FICA.titulo]
    aceito(travado, FICA, FICA)
    aceito(travado)  # apagou tudo
    assert gravados(travado) == ()


def test_apagar_e_recolocar_o_texto_e_criar(travado):
    aceito(travado, FICA)
    recusado(travado, FICA, SAI)
    recusado(travado, FICA, FOTO)  # referência que não é um envio dele


@pytest.mark.parametrize("forma", [str, com_hifens])
def test_foto_nova_do_proprio_com_o_titulo_do_app_entra(travado, forma):
    ref = f"[Foto:{forma(envio(travado, NOVA_A))}]"
    for titulo in ("Mosaico veneziano", "Foto", "Trabalho", "Trabalho 0", "Trabalho 4 bis"):
        recusado(travado, *INICIO, ItemPortfolio(titulo, ref))
    aceito(travado, *INICIO, ItemPortfolio("Trabalho 4", ref))
    assert gravados(travado)[-1] == ItemPortfolio("Trabalho 4", ref)


@pytest.mark.parametrize(
    "mudancas", [{"dono_id": "pro-2"}, {"destino": "chat"}, {"status": "pendente"}]
)
def test_foto_que_nao_e_um_envio_de_portfolio_concluido_do_dono_nao_entra(travado, mudancas):
    ref = f"[Foto:{envio(travado, NOVA_A, **mudancas)}]"
    recusado(travado, *INICIO, ItemPortfolio("Trabalho 4", ref))


def test_foto_nova_com_texto_junto_nao_entra(travado):
    ref = f"[Foto:{envio(travado, NOVA_A)}]"
    recusado(travado, *INICIO, ItemPortfolio("Trabalho 4", f"{ref} mosaico veneziano"))


def test_reversao_libera(travado):
    novo = ItemPortfolio("Novo", "Texto novo")
    recusado(travado, *INICIO, novo)
    r = travado.amb.cliente.post(
        f"{PAINEL}/{travado.medida}/reverter",
        json={"motivo": "Autoria comprovada pelo profissional."},
        headers=cab("t-mediador"),
    )
    assert r.status_code == 200, r.text
    aceito(travado, *INICIO, novo)


def test_sem_remocao_de_texto_nada_e_travado(cena):
    aceito(cena, *INICIO, ItemPortfolio("Novo", "Texto novo"))
    url = f"{PAINEL}/portfolio/{envio(cena, NOVA_A)}/remover"
    motivo = {"motivo": "Foto de outra pessoa, comprovado."}
    r = cena.amb.cliente.post(url, json=motivo, headers=cab("t-mediador"))
    assert r.status_code == 201 and r.json()["conteudo_tipo"] == "portfolio_foto", r.text
    aceito(cena, ItemPortfolio("Outro", "Mais um"))  # foto removida não trava textos


@pytest.mark.parametrize("onde", ["remocoes_de_conteudo", "disponivel"])
@pytest.mark.parametrize("erro", [BancoIndisponivel("fora"), RuntimeError("quebrou")])
def test_falha_ao_ler_as_remocoes_nao_libera_texto(cena, monkeypatch, onde, erro):
    def falha(*_):
        raise erro

    monkeypatch.setattr(cena.amb.contexto.medidas, onde, falha)
    antes = cena.modulo.repo.obter("pro-1")
    r = editar(cena, *INICIO, ItemPortfolio("Novo", "Texto novo"))
    assert (r.status_code, r.json()["codigo"]) == (503, "indisponivel"), r.text
    assert cena.modulo.repo.obter("pro-1") == antes
    aceito(cena, FICA, SAI)  # apagar e reordenar não precisam da conferência

    def patch(corpo):
        return cena.amb.cliente.patch("/v1/profissional/perfil", headers=cab("t-prof"), json=corpo)

    assert patch({"bio": "Bio nova"}).status_code == 503  # 21.9 também vale para a biografia
    r = patch({"disponivel_agora": False})
    assert r.status_code == 200, r.text


def test_o_cadastro_tambem_respeita_a_trava(travado):
    del travado.modulo.repo._itens["pro-1"]
    base = {
        "categorias": ["cat-pintura"],
        "regioes": [{"cidade_id": "cid-bh"}],
        "cnpj": "11222333000181",
    }
    com_texto = base | {"portfolio": [{"titulo": "Novo", "descricao": "Texto novo"}]}
    r = travado.post("/v1/profissional/cadastro", "t-prof", com_texto)
    assert (r.status_code, r.json()["codigo"]) == (409, "texto_portfolio_travado"), r.text
    assert travado.modulo.repo.obter("pro-1") is None
    ref = f"[Foto:{envio_sem_perfil(travado)}]"
    com_foto = base | {"portfolio": [{"titulo": "Trabalho 1", "descricao": ref}]}
    r = travado.post("/v1/profissional/cadastro", "t-prof", com_foto)
    assert r.status_code == 201, r.text


def envio_sem_perfil(e2) -> str:
    return envio(e2, NOVA_A)


def test_o_aviso_explica_a_trava(cena):
    _, email = ouvir(cena.amb.cliente.app, cena.amb.contexto)
    assert remover(cena, SAI).status_code == 201
    assert enviados(email, "Medida na sua conta") == ["pro-1"]
    assert "apagar, reordenar e adicionar fotos" in email.enviados[0].corpo
    assert "não criar nem alterar textos" in email.enviados[0].corpo


# --- itens distintos com o mesmo id: quem remove vê todos, e o aviso cita todos -----------------


@pytest.mark.parametrize(
    "grupo",
    [
        (FOTO, ItemPortfolio("Frase ofensiva no título", FOTO.descricao)),
        (ItemPortfolio("Sala nova", "Pintura"), ItemPortfolio("SALA NOVA ✨", "pintura!!!")),
    ],
)
def test_itens_com_o_mesmo_id_aparecem_todos_e_o_aviso_cita_todos(cena, grupo):
    um, outro = grupo
    assert id_do_item(um) == id_do_item(outro) and um != outro
    gravar(cena, um, FICA, outro, um)  # `um` repetido igual conta uma vez

    def do_grupo() -> dict:
        (achado,) = [i for i in listar(cena).json()["itens"] if i["texto_id"] == id_do_item(um)]
        return achado

    esperado = [{"titulo": i.titulo, "descricao": i.descricao} for i in grupo]
    assert do_grupo()["variantes"] == esperado
    assert (do_grupo()["titulo"], do_grupo()["descricao"]) == (um.titulo, um.descricao)
    r = remover(cena, outro)
    assert r.status_code == 201, r.text
    aviso = do_grupo()["aviso"]
    assert do_grupo()["variantes"] == esperado
    for item in grupo:
        assert f'"{item.titulo}"' in aviso and f'"{item.descricao}"' in aviso
    assert para_os_outros(cena) == [FICA.titulo]
    gravar(cena, FICA)
    assert do_grupo()["variantes"] == [] and do_grupo()["aviso"] == aviso
