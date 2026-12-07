"""BE-REMOTO-1: chave `TRATO_REMOTO_LIGADO`, criação/perfil/busca e execução remota."""

# ruff: noqa: F811 - fixtures importadas pelo pytest

from __future__ import annotations

from dataclasses import replace
from datetime import timedelta

import pytest
from conftest import AGORA, cab
from test_profissional_upload import e2  # noqa: F401
from test_recorrencias import _propor, rec  # noqa: F401

from trato.pedidos import estados
from trato.pedidos.estados import (
    Acao,
    Ator,
    Estado,
    EstadoInvalido,
    ForaDoPrazo,
    Janela,
    Papel,
    Pedido,
    PrazosPedido,
)
from trato.profissional.repositorio import PerfilProfissional, Regiao
from trato.uploads.servico import Midia

ENDERECO = {"logradouro": "Rua A", "numero": "10", "bairro": "Centro", "cep": "30110-000"}


def _corpo_remoto(**extra):
    return {
        "categoria_id": "cat-aulas",
        "cidade_id": "cid-bh",
        "titulo": "Aula de violão online",
        "descricao": "Quero 1h de aula por vídeo.",
        "modalidade": "remoto",
        **extra,
    }


def _preparar_catalogo(e2):
    modulo = e2.modulo
    modulo.catalogo.cidades.update({"cid-bh", "cid-div"})
    modulo.catalogo.categorias["cat-aulas"] = "aulas"
    modulo.catalogo.categorias["cat-pintura"] = "pintura"
    e2.amb.contexto.pedidos.categorias_remotas = {"cat-aulas"}
    return modulo


def _salvar_perfil(modulo, usuario_id: str, *, atende_remoto: bool, atende_presencial: bool = True):
    modulo.repo.salvar(
        PerfilProfissional(
            usuario_id=usuario_id,
            status="aprovado",
            bio="Profissional.",
            categorias=("cat-aulas",),
            regioes=(Regiao("cid-bh"),),
            disponibilidade=(),
            portfolio=(),
            criado_em=AGORA,
            atende_presencial=atende_presencial,
            atende_remoto=atende_remoto,
        )
    )


def _pedido_remoto_agendado(e2, pid: str = "ped-rem-1") -> Pedido:
    # Janela propositalmente em outro dia para provar que Iniciar remoto não exige dia da visita.
    inicio = AGORA + timedelta(days=3)
    p = Pedido(
        id=pid,
        cliente_id="cli-1",
        aberto_em=AGORA - timedelta(days=1),
        estado=Estado.AGENDADO,
        profissional_id="pro-1",
        janela=Janela(inicio, inicio + timedelta(hours=2)),
        codigo_inicio="1234",
        remoto=True,
    )
    e2.amb.contexto.pedidos.salvar(p)
    return p


# --- Chave desligada (padrão) -----------------------------------------------------------------


def test_chave_desligada_por_padrao(e2, monkeypatch):
    monkeypatch.delenv("TRATO_REMOTO_LIGADO", raising=False)
    _preparar_catalogo(e2)

    cfg = e2.amb.cliente.get("/v1/config/publica")
    assert cfg.status_code == 200 and cfg.json()["remoto_ligado"] is False

    r = e2.amb.cliente.post("/v1/pedidos", json=_corpo_remoto(), headers=cab("t-cliente"))
    assert r.status_code == 422 and "3.7" in r.json()["detail"], r.text


# --- Chave ligada: config pública e abertura de pedido remoto ---------------------------------


def test_config_publica_expoe_remoto_ligado(e2, monkeypatch):
    monkeypatch.setenv("TRATO_REMOTO_LIGADO", "true")
    cfg = e2.amb.cliente.get("/v1/config/publica")
    assert cfg.status_code == 200 and cfg.json()["remoto_ligado"] is True


@pytest.mark.parametrize("cidade_id", ["cid-bh", "cid-div"])
def test_abrir_pedido_remoto_aceito_sem_endereco_nas_cidades_piloto(e2, monkeypatch, cidade_id):
    monkeypatch.setenv("TRATO_REMOTO_LIGADO", "true")
    _preparar_catalogo(e2)

    r = e2.amb.cliente.post(
        "/v1/pedidos", json=_corpo_remoto(cidade_id=cidade_id), headers=cab("t-cliente")
    )
    assert r.status_code == 201, r.text
    corpo = r.json()
    assert corpo["modalidade"] == "remoto"
    salvo = e2.amb.contexto.pedidos.obter(corpo["id"])
    assert salvo is not None and salvo.remoto is True
    dados = e2.amb.contexto.pedidos.dados_do_pedido(corpo["id"])
    assert dados is not None and dados.endereco is None


def test_abrir_pedido_remoto_categoria_nao_remota_da_422(e2, monkeypatch):
    monkeypatch.setenv("TRATO_REMOTO_LIGADO", "true")
    _preparar_catalogo(e2)

    r = e2.amb.cliente.post(
        "/v1/pedidos",
        json=_corpo_remoto(categoria_id="cat-pintura"),
        headers=cab("t-cliente"),
    )
    assert r.status_code == 422 and "remoto" in r.json()["detail"].lower(), r.text


def test_abrir_pedido_remoto_cidade_fora_do_piloto_da_422(e2, monkeypatch):
    monkeypatch.setenv("TRATO_REMOTO_LIGADO", "true")
    _preparar_catalogo(e2)

    r = e2.amb.cliente.post(
        "/v1/pedidos",
        json=_corpo_remoto(cidade_id="cid-sp"),
        headers=cab("t-cliente"),
    )
    assert r.status_code == 422 and "piloto" in r.json()["detail"].lower(), r.text


def test_convite_e_busca_so_para_quem_atende_remoto(e2, monkeypatch):
    monkeypatch.setenv("TRATO_REMOTO_LIGADO", "true")
    modulo = _preparar_catalogo(e2)
    _salvar_perfil(modulo, "pro-1", atende_remoto=False)
    _salvar_perfil(modulo, "pro-2", atende_remoto=True)

    # Convite a quem NÃO atende remoto -> 422
    recusado = e2.amb.cliente.post(
        "/v1/pedidos",
        json=_corpo_remoto(profissional_convidado_id="pro-1"),
        headers=cab("t-cliente"),
    )
    assert recusado.status_code == 422 and "remoto" in recusado.json()["detail"].lower()

    # Convite a quem ATENDE remoto -> 201
    ok = e2.amb.cliente.post(
        "/v1/pedidos",
        json=_corpo_remoto(profissional_convidado_id="pro-2"),
        headers=cab("t-cliente"),
    )
    assert ok.status_code == 201, ok.text
    pid = ok.json()["id"]

    # Busca de pedidos abertos: pro-1 (não remoto) não vê; pro-2 (remoto) vê
    lista_p1 = e2.amb.cliente.get("/v1/profissional/pedidos-abertos", headers=cab("t-prof"))
    assert lista_p1.status_code == 200 and all(p["id"] != pid for p in lista_p1.json())
    det_p1 = e2.amb.cliente.get(f"/v1/profissional/pedidos-abertos/{pid}", headers=cab("t-prof"))
    assert det_p1.status_code == 404

    lista_p2 = e2.amb.cliente.get("/v1/profissional/pedidos-abertos", headers=cab("t-outro-prof"))
    assert lista_p2.status_code == 200 and any(p["id"] == pid for p in lista_p2.json())
    det_p2 = e2.amb.cliente.get(
        f"/v1/profissional/pedidos-abertos/{pid}", headers=cab("t-outro-prof")
    )
    assert det_p2.status_code == 200 and det_p2.json()["modalidade"] == "remoto"


# --- Profissional: cadastro e edição de atende_remoto -----------------------------------------


def test_profissional_pode_marcar_e_editar_atende_remoto_com_chave_ligada(e2, monkeypatch):
    monkeypatch.setenv("TRATO_REMOTO_LIGADO", "true")
    r = e2.post(
        "/v1/profissional/cadastro",
        "t-cliente",
        {
            "categorias": ["cat-pintura"],
            "regioes": [{"cidade_id": "cid-bh"}],
            "cnpj": "11222333000181",
            "atende_presencial": False,
            "atende_remoto": True,
        },
    )
    assert r.status_code == 201, r.text
    assert (r.json()["atende_presencial"], r.json()["atende_remoto"]) == (False, True)

    r2 = e2.amb.cliente.patch(
        "/v1/profissional/perfil",
        json={"atende_presencial": True, "atende_remoto": False},
        headers=cab("t-cliente"),
    )
    assert r2.status_code == 200
    assert (r2.json()["atende_presencial"], r2.json()["atende_remoto"]) == (True, False)

    r3 = e2.amb.cliente.patch(
        "/v1/profissional/perfil",
        json={"atende_remoto": True},
        headers=cab("t-cliente"),
    )
    assert r3.status_code == 200
    assert r3.json()["atende_remoto"] is True


# --- Execução remota: Iniciar, Entregar, idempotência e janela de 48h -------------------------


def test_execucao_remota_iniciar_entregar_com_anexo_idempotencia_e_48h(e2, monkeypatch):
    monkeypatch.setenv("TRATO_REMOTO_LIGADO", "true")
    _pedido_remoto_agendado(e2, "ped-rem-1")
    amb = e2.amb

    # 1. Iniciar sem código, sem GPS, sem foto e fora do dia da janela -> 200
    r_ini = amb.cliente.post(
        "/v1/pedidos/ped-rem-1/acoes/fazer_check_in", json={}, headers=cab("t-prof")
    )
    assert r_ini.status_code == 200, r_ini.text
    assert r_ini.json()["estado"] == "em_andamento"
    eventos_apos_ini = len(amb.contexto.pedidos.eventos("ped-rem-1"))

    # 2. Repetição idempotente de Iniciar -> 200 sem duplicar evento
    r_ini2 = amb.cliente.post(
        "/v1/pedidos/ped-rem-1/acoes/fazer_check_in", json={}, headers=cab("t-prof")
    )
    assert r_ini2.status_code == 200 and r_ini2.json()["estado"] == "em_andamento"
    assert len(amb.contexto.pedidos.eventos("ped-rem-1")) == eventos_apos_ini

    # 3. Sem entrega não há confirmação automática nem liberação
    em_andamento = amb.contexto.pedidos.obter("ped-rem-1")
    with pytest.raises(EstadoInvalido):
        estados.transicionar(
            em_andamento,
            Acao.CONCLUIR_POR_PRAZO,
            Ator(Papel.SISTEMA, "sis"),
            AGORA + timedelta(hours=72),
            None,
            PrazosPedido(confirmacao_cliente=timedelta(hours=48)),
        )

    # 4. Entregar sem anexo e sem texto -> 422
    r_vazio = amb.cliente.post(
        "/v1/pedidos/ped-rem-1/acoes/fazer_check_out", json={"prova": {}}, headers=cab("t-prof")
    )
    assert r_vazio.status_code == 422, r_vazio.text

    # 5. Entregar com anexo inexistente no serviço de uploads -> 422
    r_invalido = amb.cliente.post(
        "/v1/pedidos/ped-rem-1/acoes/fazer_check_out",
        json={"prova": {"anexos": ["midia-nao-existe"]}},
        headers=cab("t-prof"),
    )
    assert r_invalido.status_code == 422, r_invalido.text

    # 6. Registrar mídia válida de entrega (finalidade "depois") e Entregar -> 200
    amb.cliente.app.state.servico_uploads.repo.salvar_midia(
        Midia(
            id="mid-entrega-1",
            pedido_id="ped-rem-1",
            enviada_por="pro-1",
            finalidade="depois",
            bucket="pedido-midias",
            storage_path="ped-rem-1/entrega.pdf",
            mime="application/pdf",
            tamanho_bytes=1024,
            sha256="a" * 64,
            criada_em=AGORA,
        )
    )
    amb.relogio.avancar(hours=2)
    r_ent = amb.cliente.post(
        "/v1/pedidos/ped-rem-1/acoes/fazer_check_out",
        json={"prova": {"anexos": ["mid-entrega-1"]}},
        headers=cab("t-prof"),
    )
    assert r_ent.status_code == 200, r_ent.text
    assert r_ent.json()["estado"] == "em_confirmacao"
    assert r_ent.json()["check_out_sem_codigo"] is False
    entrega_em = amb.contexto.pedidos.obter("ped-rem-1").check_out_em
    eventos_apos_ent = len(amb.contexto.pedidos.eventos("ped-rem-1"))

    # 7. Repetição idempotente de Entregar -> 200 sem alterar check_out_em nem duplicar evento
    amb.relogio.avancar(hours=1)
    r_ent2 = amb.cliente.post(
        "/v1/pedidos/ped-rem-1/acoes/fazer_check_out",
        json={"prova": {"anexos": ["mid-entrega-1"]}},
        headers=cab("t-prof"),
    )
    assert r_ent2.status_code == 200 and r_ent2.json()["estado"] == "em_confirmacao"
    assert amb.contexto.pedidos.obter("ped-rem-1").check_out_em == entrega_em
    assert len(amb.contexto.pedidos.eventos("ped-rem-1")) == eventos_apos_ent

    # 8. Janela de 48h conta exatamente da entrega (entrega_em)
    entregue = amb.contexto.pedidos.obter("ped-rem-1")
    with pytest.raises(ForaDoPrazo):
        estados.transicionar(
            entregue,
            Acao.CONCLUIR_POR_PRAZO,
            Ator(Papel.SISTEMA, "sis"),
            entrega_em + timedelta(hours=47, minutes=59),
            None,
            PrazosPedido(confirmacao_cliente=timedelta(hours=48)),
        )
    concluido = estados.transicionar(
        entregue,
        Acao.CONCLUIR_POR_PRAZO,
        Ator(Papel.SISTEMA, "sis"),
        entrega_em + timedelta(hours=48),
        None,
        PrazosPedido(confirmacao_cliente=timedelta(hours=48)),
    )
    assert concluido.pedido.estado is Estado.CONCLUIDO


def test_execucao_remota_entregar_com_texto_e_cliente_confirma(e2, monkeypatch):
    monkeypatch.setenv("TRATO_REMOTO_LIGADO", "true")
    _pedido_remoto_agendado(e2, "ped-rem-2")
    amb = e2.amb

    assert (
        amb.cliente.post(
            "/v1/pedidos/ped-rem-2/acoes/fazer_check_in", json={}, headers=cab("t-prof")
        ).status_code
        == 200
    )
    r_ent = amb.cliente.post(
        "/v1/pedidos/ped-rem-2/acoes/fazer_check_out",
        json={"prova": {"registro_entrega": "Aula concluída e material enviado no chat."}},
        headers=cab("t-prof"),
    )
    assert r_ent.status_code == 200, r_ent.text
    assert r_ent.json()["estado"] == "em_confirmacao"

    r_conf = amb.cliente.post(
        "/v1/pedidos/ped-rem-2/acoes/confirmar_conclusao", json={}, headers=cab("t-cliente")
    )
    assert r_conf.status_code == 200 and r_conf.json()["estado"] == "concluido"


# --- Recorrência remota continua recusada mesmo com a chave ligada ----------------------------


def test_recorrencia_remota_continua_recusada_com_chave_ligada(rec, monkeypatch):
    monkeypatch.setenv("TRATO_REMOTO_LIGADO", "true")
    rec.contexto.pedidos.salvar(replace(rec.contexto.pedidos.obter("ped-1"), remoto=True))
    r = _propor(rec)
    assert r.status_code == 422 and "3.7" in r.json()["detail"], r.text
