"""BE-REMOTO-1 e BE-REMOTO-2: chave `TRATO_REMOTO_LIGADO`, entrega visível, aviso,
confirmação explícita, `codigo_validado=False`, legado e falha fechada."""

# ruff: noqa: F811 - fixtures importadas pelo pytest

from __future__ import annotations

from dataclasses import replace
from datetime import timedelta
from unittest.mock import MagicMock

import pytest
from conftest import AGORA, cab
from test_profissional_upload import e2  # noqa: F401
from test_recorrencias import _propor, rec  # noqa: F401

from trato.api.admin.memoria import PedidosAdminEmMemoria, UsuariosAdminEmMemoria
from trato.api.admin.repositorios import FiltroAuditoria
from trato.api.repositorios import DadosPedido
from trato.financeiro.ledger import registrar_cobranca
from trato.pedidos import estados
from trato.pedidos.estados import (
    Acao,
    Ator,
    Estado,
    EstadoInvalido,
    Evento,
    Janela,
    Papel,
    Pedido,
    PrazosPedido,
    ProvaCheckIn,
    ProvaCheckOut,
)
from trato.persistencia.pedidos import PedidosPostgres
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


def _pedido_remoto_agendado(
    e2, pid: str = "ped-rem-1", *, remoto_fluxo_novo: bool = True
) -> Pedido:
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
        remoto_fluxo_novo=remoto_fluxo_novo,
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
    assert salvo is not None and salvo.remoto is True and salvo.remoto_fluxo_novo is True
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

    recusado = e2.amb.cliente.post(
        "/v1/pedidos",
        json=_corpo_remoto(profissional_convidado_id="pro-1"),
        headers=cab("t-cliente"),
    )
    assert recusado.status_code == 422 and "remoto" in recusado.json()["detail"].lower()

    ok = e2.amb.cliente.post(
        "/v1/pedidos",
        json=_corpo_remoto(profissional_convidado_id="pro-2"),
        headers=cab("t-cliente"),
    )
    assert ok.status_code == 201, ok.text
    pid = ok.json()["id"]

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


# --- Item (4) BAIXA: falha fechada quando modulo_profissional não existe ----------------------


def test_abrir_pedido_remoto_falha_fechada_sem_modulo_profissional(amb, monkeypatch):
    monkeypatch.setenv("TRATO_REMOTO_LIGADO", "true")
    amb.contexto.pedidos.categorias_remotas = {"cat-aulas"}

    r = amb.cliente.post("/v1/pedidos", json=_corpo_remoto(), headers=cab("t-cliente"))
    assert r.status_code == 503, r.text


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


# --- Item (1) ALTA: entrega visível (cliente/equipe/disputa), aviso, sem conclusão por silêncio


def test_execucao_remota_entrega_visivel_aviso_confirmacao_explicita_e_terceiros(e2, monkeypatch):
    monkeypatch.setenv("TRATO_REMOTO_LIGADO", "true")
    _pedido_remoto_agendado(e2, "ped-rem-1")
    amb = e2.amb

    # 1. Iniciar sem código/GPS/foto e fora do dia da janela -> 200
    r_ini = amb.cliente.post(
        "/v1/pedidos/ped-rem-1/acoes/fazer_check_in", json={}, headers=cab("t-prof")
    )
    assert r_ini.status_code == 200 and r_ini.json()["estado"] == "em_andamento"
    eventos_apos_ini = len(amb.contexto.pedidos.eventos("ped-rem-1"))

    # 2. Repetição idempotente de Iniciar -> 200 sem duplicar evento
    r_ini2 = amb.cliente.post(
        "/v1/pedidos/ped-rem-1/acoes/fazer_check_in", json={}, headers=cab("t-prof")
    )
    assert r_ini2.status_code == 200 and r_ini2.json()["estado"] == "em_andamento"
    assert len(amb.contexto.pedidos.eventos("ped-rem-1")) == eventos_apos_ini

    # 3. Entregar sem anexo e sem texto -> 422; anexo inexistente -> 422
    assert (
        amb.cliente.post(
            "/v1/pedidos/ped-rem-1/acoes/fazer_check_out",
            json={"prova": {}},
            headers=cab("t-prof"),
        ).status_code
        == 422
    )
    assert (
        amb.cliente.post(
            "/v1/pedidos/ped-rem-1/acoes/fazer_check_out",
            json={"prova": {"anexos": ["midia-nao-existe"]}},
            headers=cab("t-prof"),
        ).status_code
        == 422
    )

    # 4. Registrar mídia válida e entregar com anexo + texto -> 200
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
        json={
            "prova": {
                "anexos": ["mid-entrega-1"],
                "registro_entrega": "PDF final enviado.",
            }
        },
        headers=cab("t-prof"),
    )
    assert r_ent.status_code == 200, r_ent.text
    assert r_ent.json()["estado"] == "em_confirmacao"
    # Termos 5.7: entrega remota exige confirmação explícita (não conclui por silêncio)
    assert r_ent.json()["check_out_sem_codigo"] is True
    entrega_em = amb.contexto.pedidos.obter("ped-rem-1").check_out_em
    eventos_apos_ent = len(amb.contexto.pedidos.eventos("ped-rem-1"))

    # 5. Repetição idempotente de Entregar -> 200 sem alterar check_out_em nem duplicar evento
    amb.relogio.avancar(hours=1)
    r_ent2 = amb.cliente.post(
        "/v1/pedidos/ped-rem-1/acoes/fazer_check_out",
        json={
            "prova": {
                "anexos": ["mid-entrega-1"],
                "registro_entrega": "PDF final enviado.",
            }
        },
        headers=cab("t-prof"),
    )
    assert r_ent2.status_code == 200 and r_ent2.json()["estado"] == "em_confirmacao"
    assert amb.contexto.pedidos.obter("ped-rem-1").check_out_em == entrega_em
    assert len(amb.contexto.pedidos.eventos("ped-rem-1")) == eventos_apos_ent

    # 6. Cliente foi avisado da entrega remota
    r_notifs = amb.cliente.get("/v1/notificacoes", headers=cab("t-cliente"))
    assert r_notifs.status_code == 200
    assert any("entrega do serviço remoto" in n["corpo"] for n in r_notifs.json())

    # 7. NÃO conclui sozinha por silêncio mesmo após 72h
    entregue = amb.contexto.pedidos.obter("ped-rem-1")
    with pytest.raises(EstadoInvalido, match="confirmação explícita"):
        estados.transicionar(
            entregue,
            Acao.CONCLUIR_POR_PRAZO,
            Ator(Papel.SISTEMA, "sis"),
            entrega_em + timedelta(hours=72),
            None,
            PrazosPedido(confirmacao_cliente=timedelta(hours=48)),
        )

    # 8. Cliente dono e profissional veem entrega com URL; equipe vê metadados com url=None;
    # terceiros levam 404.
    for token in ("t-cliente", "t-prof"):
        visto = amb.cliente.get("/v1/pedidos/ped-rem-1", headers=cab(token))
        assert visto.status_code == 200, (token, visto.text)
        ent = visto.json()["entrega_remota"]
        assert ent is not None
        assert ent["registro_entrega"] == "PDF final enviado."
        assert len(ent["anexos"]) == 1
        assert ent["anexos"][0]["id"] == "mid-entrega-1"
        assert ent["anexos"][0]["finalidade"] == "depois"
        assert ent["anexos"][0]["url"]

    visto_eq = amb.cliente.get("/v1/pedidos/ped-rem-1", headers=cab("t-n1"))
    assert visto_eq.status_code == 200
    assert visto_eq.json()["entrega_remota"]["registro_entrega"] == "PDF final enviado."
    assert visto_eq.json()["entrega_remota"]["anexos"][0]["id"] == "mid-entrega-1"
    assert visto_eq.json()["entrega_remota"]["anexos"][0]["url"] is None

    for terceiro in ("t-outro-cliente", "t-outro-prof"):
        r_terc = amb.cliente.get("/v1/pedidos/ped-rem-1", headers=cab(terceiro))
        assert r_terc.status_code in (403, 404), (terceiro, r_terc.status_code)

    # 9. Na disputa: cliente vê URL; equipe vê url=None nos GETs e revela via POST auditado com motivo
    registrar_cobranca(amb.contexto.ledger.livro, "ped-rem-1", 10_000, "cob-rem-1", AGORA)
    r_disp = amb.cliente.post(
        "/v1/pedidos/ped-rem-1/disputa",
        json={"motivo": "diferente_do_combinado", "descricao": "Arquivo incompleto."},
        headers=cab("t-cliente"),
    )
    assert r_disp.status_code == 201, r_disp.text

    d_cli = amb.cliente.get("/v1/pedidos/ped-rem-1/disputa", headers=cab("t-cliente"))
    assert d_cli.status_code == 200
    assert d_cli.json()["entrega_remota"]["registro_entrega"] == "PDF final enviado."
    assert d_cli.json()["entrega_remota"]["anexos"][0]["url"]

    d_eq = amb.cliente.get("/v1/pedidos/ped-rem-1/disputa", headers=cab("t-mediador"))
    assert d_eq.status_code == 200
    assert d_eq.json()["entrega_remota"]["registro_entrega"] == "PDF final enviado."
    assert d_eq.json()["entrega_remota"]["anexos"][0]["url"] is None

    assert amb.cliente.get(
        "/v1/pedidos/ped-rem-1/disputa", headers=cab("t-outro-cliente")
    ).status_code in (403, 404)

    amb.admin.usuarios = UsuariosAdminEmMemoria(amb.admin.auditoria)
    amb.admin.pedidos = PedidosAdminEmMemoria(amb.contexto, amb.admin.usuarios)
    d_admin = amb.cliente.get("/v1/admin/disputas/ped-rem-1", headers=cab("t-mediador"))
    assert d_admin.status_code == 200, d_admin.text
    assert d_admin.json()["entrega_remota"]["registro_entrega"] == "PDF final enviado."
    assert d_admin.json()["entrega_remota"]["anexos"][0]["url"] is None

    # Acesso auditado aos anexos da entrega remota pela equipe
    assert (
        amb.cliente.post(
            "/v1/admin/disputas/ped-rem-1/entrega-remota/anexos",
            json={"motivo": "curto"},
            headers=cab("t-mediador"),
        ).status_code
        == 422
    )
    assert (
        amb.cliente.post(
            "/v1/admin/disputas/ped-rem-1/entrega-remota/anexos",
            json={"motivo": "Análise da disputa aberta pelo cliente."},
            headers=cab("t-financeiro"),
        ).status_code
        == 403
    )
    r_anexos = amb.cliente.post(
        "/v1/admin/disputas/ped-rem-1/entrega-remota/anexos",
        json={"motivo": "Análise da disputa aberta pelo cliente."},
        headers=cab("t-mediador"),
    )
    assert r_anexos.status_code == 200, r_anexos.text
    assert r_anexos.headers.get("cache-control") == "no-store"
    assert r_anexos.json()[0]["id"] == "mid-entrega-1"
    assert r_anexos.json()[0]["url"]
    assert any(
        reg.acao == "entrega_remota.anexos_revelados"
        and reg.entidade_id == "ped-rem-1"
        and reg.motivo == "Análise da disputa aberta pelo cliente."
        for reg in amb.admin.auditoria.listar(FiltroAuditoria(), 50, 0)[0]
    )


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
    assert r_ent.status_code == 200 and r_ent.json()["check_out_sem_codigo"] is True

    r_conf = amb.cliente.post(
        "/v1/pedidos/ped-rem-2/acoes/confirmar_conclusao", json={}, headers=cab("t-cliente")
    )
    assert r_conf.status_code == 200 and r_conf.json()["estado"] == "concluido"


# --- Item (2) MÉDIA: presencas.codigo_validado=FALSE no início/entrega remotos ----------------


def test_postgres_presenca_grava_codigo_validado_false_no_remoto_simplificado():
    repo = PedidosPostgres.__new__(PedidosPostgres)
    repo._segredo = lambda: "segredo-teste"
    chamadas: list[tuple[str, bool]] = []

    def fake_presenca(con, pid, ag, tipo, ev, foto, local, *, codigo_validado=True):
        chamadas.append((tipo, codigo_validado))

    repo._presenca = fake_presenca

    con = MagicMock()
    j = Janela(AGORA, AGORA + timedelta(hours=2))
    con.execute.return_value.fetchone.side_effect = [
        {"id": "ctr-1"},
        {"id": "ag-1", "janela_inicio": j.inicio, "janela_fim": j.fim, "status": "confirmado"},
        {"id": "ctr-1"},
        {"id": "ag-1", "janela_inicio": j.inicio, "janela_fim": j.fim, "status": "confirmado"},
    ]

    p_in = Pedido(
        id="p1",
        cliente_id="cli-1",
        aberto_em=AGORA,
        estado=Estado.EM_ANDAMENTO,
        profissional_id="pro-1",
        janela=j,
        check_in_em=AGORA,
        remoto=True,
        remoto_fluxo_novo=True,
    )
    ev_in = Evento(
        "p1",
        Acao.FAZER_CHECK_IN,
        Estado.AGENDADO,
        Estado.EM_ANDAMENTO,
        Ator(Papel.PROFISSIONAL, "pro-1"),
        AGORA,
        ProvaCheckIn(remoto_simplificado=True),
    )
    repo._sincronizar_execucao(con, "p1", p_in, ev_in)

    p_out = replace(p_in, estado=Estado.EM_CONFIRMACAO, check_out_em=AGORA)
    ev_out = Evento(
        "p1",
        Acao.FAZER_CHECK_OUT,
        Estado.EM_ANDAMENTO,
        Estado.EM_CONFIRMACAO,
        Ator(Papel.PROFISSIONAL, "pro-1"),
        AGORA,
        ProvaCheckOut(registro_entrega="Entregue.", sem_codigo=True, remoto_simplificado=True),
    )
    repo._sincronizar_execucao(con, "p1", p_out, ev_out)

    assert chamadas == [("check_in", False), ("check_out", False)]


# --- Item (3) BAIXA: legado (substituir_pedido desligado e pedido remoto antigo com código) ---


def test_substituir_pedido_remoto_antigo_funciona_com_chave_desligada(e2, monkeypatch):
    monkeypatch.delenv("TRATO_REMOTO_LIGADO", raising=False)
    _preparar_catalogo(e2)  # o serviço do pedido continua ativo
    amb = e2.amb
    orig = Pedido(
        id="ped-antigo",
        cliente_id="cli-1",
        aberto_em=AGORA - timedelta(days=2),
        estado=Estado.CANCELADO,
        profissional_id="pro-1",
        remoto=True,
        remoto_fluxo_novo=False,
    )
    ev_cancel = Evento(
        "ped-antigo",
        Acao.CANCELAR,
        Estado.AGENDADO,
        Estado.CANCELADO,
        Ator(Papel.PROFISSIONAL, "pro-1"),
        AGORA - timedelta(days=1),
        None,
    )
    dados = DadosPedido(
        categoria_id="cat-aulas",
        cidade_id="cid-bh",
        titulo="Aula antiga",
        descricao="Pedido antigo.",
        modalidade="remoto",
    )
    amb.contexto.pedidos.salvar(orig, ev_cancel, dados)

    r = amb.cliente.post("/v1/pedidos/ped-antigo/substituir", headers=cab("t-cliente"))
    assert r.status_code == 201, r.text
    assert r.json()["modalidade"] == "remoto"
    novo = amb.contexto.pedidos.obter(r.json()["id"])
    assert novo is not None and novo.remoto is True and novo.remoto_fluxo_novo is False


def test_pedido_remoto_antigo_nao_dispensa_codigo_mesmo_com_chave_ligada(e2, monkeypatch):
    monkeypatch.setenv("TRATO_REMOTO_LIGADO", "true")
    _pedido_remoto_agendado(e2, "ped-rem-legado", remoto_fluxo_novo=False)

    # GET /v1/pedidos/{id} e lista sinalizam remoto_sem_codigo=False para pedido antigo
    visto = e2.amb.cliente.get("/v1/pedidos/ped-rem-legado", headers=cab("t-prof"))
    assert visto.status_code == 200 and visto.json()["remoto_sem_codigo"] is False

    # Sem código -> 422 (continua exigindo código porque é pedido antigo)
    r = e2.amb.cliente.post(
        "/v1/pedidos/ped-rem-legado/acoes/fazer_check_in", json={}, headers=cab("t-prof")
    )
    assert r.status_code == 422 and "código" in r.json()["detail"].lower(), r.text


def test_remoto_sem_codigo_no_pedido_out(e2, monkeypatch):
    _pedido_remoto_agendado(e2, "ped-novo", remoto_fluxo_novo=True)
    _pedido_remoto_agendado(e2, "ped-antigo", remoto_fluxo_novo=False)
    e2.amb.contexto.pedidos.salvar(
        Pedido(
            id="ped-pres",
            cliente_id="cli-1",
            aberto_em=AGORA - timedelta(days=1),
            estado=Estado.AGENDADO,
            profissional_id="pro-1",
            remoto=False,
        )
    )

    monkeypatch.setenv("TRATO_REMOTO_LIGADO", "true")
    assert (
        e2.amb.cliente.get("/v1/pedidos/ped-novo", headers=cab("t-prof")).json()[
            "remoto_sem_codigo"
        ]
        is True
    )
    assert (
        e2.amb.cliente.get("/v1/pedidos/ped-antigo", headers=cab("t-prof")).json()[
            "remoto_sem_codigo"
        ]
        is False
    )
    assert (
        e2.amb.cliente.get("/v1/pedidos/ped-pres", headers=cab("t-prof")).json()[
            "remoto_sem_codigo"
        ]
        is False
    )
    lista = {
        p["id"]: p["remoto_sem_codigo"]
        for p in e2.amb.cliente.get("/v1/pedidos", headers=cab("t-prof")).json()
    }
    assert lista["ped-novo"] is True
    assert lista["ped-antigo"] is False
    assert lista["ped-pres"] is False

    monkeypatch.delenv("TRATO_REMOTO_LIGADO", raising=False)
    assert (
        e2.amb.cliente.get("/v1/pedidos/ped-novo", headers=cab("t-prof")).json()[
            "remoto_sem_codigo"
        ]
        is False
    )


# --- Recorrência remota continua recusada mesmo com a chave ligada ----------------------------


def test_recorrencia_remota_continua_recusada_com_chave_ligada(rec, monkeypatch):
    monkeypatch.setenv("TRATO_REMOTO_LIGADO", "true")
    rec.contexto.pedidos.salvar(replace(rec.contexto.pedidos.obter("ped-1"), remoto=True))
    r = _propor(rec)
    assert r.status_code == 422 and "3.7" in r.json()["detail"], r.text


# --- BE-REMOTO-3: _registrar_evento, limpar_texto e bloqueio 9.6 no registro_entrega ----------


def test_registrar_evento_nao_marca_codigo_validado_no_remoto_ou_sem_codigo():
    repo = PedidosPostgres.__new__(PedidosPostgres)
    pid = "11111111-1111-1111-1111-111111111111"
    ator = Ator(Papel.PROFISSIONAL, "22222222-2222-2222-2222-222222222222")

    def capturar_envelope(ev: Evento) -> dict:
        con = MagicMock()
        repo._registrar_evento(con, pid, ev)
        # Primeiro execute é o insert em pedido_historico; params[5] é Jsonb(envelope)
        return con.execute.call_args_list[0].args[1][5].obj

    env_rem_in = capturar_envelope(
        Evento(
            pid,
            Acao.FAZER_CHECK_IN,
            Estado.AGENDADO,
            Estado.EM_ANDAMENTO,
            ator,
            AGORA,
            ProvaCheckIn(remoto_simplificado=True),
        )
    )
    assert "codigo_validado" not in env_rem_in["dados"]
    assert "codigo_inicio" not in env_rem_in["dados"]

    env_rem_out = capturar_envelope(
        Evento(
            pid,
            Acao.FAZER_CHECK_OUT,
            Estado.EM_ANDAMENTO,
            Estado.EM_CONFIRMACAO,
            ator,
            AGORA,
            ProvaCheckOut(registro_entrega="Entregue.", sem_codigo=True, remoto_simplificado=True),
        )
    )
    assert "codigo_validado" not in env_rem_out["dados"]
    assert "codigo_conclusao" not in env_rem_out["dados"]

    env_sem_cod = capturar_envelope(
        Evento(
            pid,
            Acao.FAZER_CHECK_OUT,
            Estado.EM_ANDAMENTO,
            Estado.EM_CONFIRMACAO,
            ator,
            AGORA,
            ProvaCheckOut(sem_codigo=True, justificativa="Cliente sem celular."),
        )
    )
    assert "codigo_validado" not in env_sem_cod["dados"]

    env_presencial = capturar_envelope(
        Evento(
            pid,
            Acao.FAZER_CHECK_IN,
            Estado.AGENDADO,
            Estado.EM_ANDAMENTO,
            ator,
            AGORA,
            ProvaCheckIn(codigo_inicio="1234"),
        )
    )
    assert env_presencial["dados"]["codigo_validado"] is True
    assert "codigo_inicio" not in env_presencial["dados"]


def test_registro_entrega_passa_por_limpar_texto_e_respeita_bloqueio_96(e2, monkeypatch):
    from trato.api.cautela import RELATO_RETIDO

    monkeypatch.setenv("TRATO_REMOTO_LIGADO", "true")
    _pedido_remoto_agendado(e2, "ped-rem-96")
    amb = e2.amb

    assert (
        amb.cliente.post(
            "/v1/pedidos/ped-rem-96/acoes/fazer_check_in", json={}, headers=cab("t-prof")
        ).status_code
        == 200
    )
    r_ent = amb.cliente.post(
        "/v1/pedidos/ped-rem-96/acoes/fazer_check_out",
        json={
            "prova": {
                "registro_entrega": "Concluído! Me chame em 31 99999-8888 ou teste@exemplo.com."
            }
        },
        headers=cab("t-prof"),
    )
    assert r_ent.status_code == 200, r_ent.text

    # 1. Contato mascarado na gravação pelo limpar_texto
    visto = amb.cliente.get("/v1/pedidos/ped-rem-96", headers=cab("t-cliente")).json()
    texto_salvo = visto["entrega_remota"]["registro_entrega"]
    assert "99999-8888" not in texto_salvo and "teste@exemplo.com" not in texto_salvo

    # 2. Bloqueio de contato 9.6: cliente vê RELATO_RETIDO; profissional e equipe veem o texto
    monkeypatch.setattr(
        amb.contexto.incidentes,
        "pedidos_sob_medida",
        lambda medida: ["ped-rem-96"] if medida == "bloquear_contato" else [],
    )
    visto_cli = amb.cliente.get("/v1/pedidos/ped-rem-96", headers=cab("t-cliente")).json()
    assert visto_cli["entrega_remota"]["registro_entrega"] == RELATO_RETIDO

    visto_pro = amb.cliente.get("/v1/pedidos/ped-rem-96", headers=cab("t-prof")).json()
    assert visto_pro["entrega_remota"]["registro_entrega"] == texto_salvo

    visto_eq = amb.cliente.get("/v1/pedidos/ped-rem-96", headers=cab("t-n1")).json()
    assert visto_eq["entrega_remota"]["registro_entrega"] == texto_salvo

    # Também retido na leitura da disputa pelo cliente, mas visível à equipe
    registrar_cobranca(amb.contexto.ledger.livro, "ped-rem-96", 10_000, "cob-rem-96", AGORA)
    assert (
        amb.cliente.post(
            "/v1/pedidos/ped-rem-96/disputa",
            json={"motivo": "diferente_do_combinado", "descricao": "Problema."},
            headers=cab("t-cliente"),
        ).status_code
        == 201
    )
    d_cli = amb.cliente.get("/v1/pedidos/ped-rem-96/disputa", headers=cab("t-cliente")).json()
    assert d_cli["entrega_remota"]["registro_entrega"] == RELATO_RETIDO
    d_eq = amb.cliente.get("/v1/pedidos/ped-rem-96/disputa", headers=cab("t-mediador")).json()
    assert d_eq["entrega_remota"]["registro_entrega"] == texto_salvo


# --- BE-REMOTO-ARQUIVO: PDF, JPG e PNG (<= 10 MB, <= 10 anexos, magic bytes, no-store) --------


def test_entrega_remota_aceita_pdf_valida_conteudo_e_cache_no_store(e2, monkeypatch):
    monkeypatch.setenv("TRATO_REMOTO_LIGADO", "true")
    _pedido_remoto_agendado(e2, "ped-rem-pdf")
    amb = e2.amb
    uploads = amb.cliente.app.state.servico_uploads

    assert (
        amb.cliente.post(
            "/v1/pedidos/ped-rem-pdf/acoes/fazer_check_in", json={}, headers=cab("t-prof")
        ).status_code
        == 200
    )

    # 1. Arquivo com extensão .pdf mas conteúdo falso (não começa com %PDF-) -> 422 no concluir
    falso = b"MZ\x90\x00nao-eh-pdf"
    r_ped_falso = amb.cliente.post(
        "/v1/uploads",
        json={
            "destino": "depois",
            "pedido_id": "ped-rem-pdf",
            "content_type": "application/pdf",
            "tamanho_bytes": len(falso),
            "nome_arquivo": "falso.pdf",
        },
        headers=cab("t-prof"),
    )
    assert r_ped_falso.status_code == 201, r_ped_falso.text
    sol_falso = uploads.repo.solicitacao(r_ped_falso.json()["upload_id"])
    uploads.armazenamento.gravar(sol_falso.bucket, sol_falso.caminho, falso, "application/pdf")
    r_conc_falso = amb.cliente.post(
        f"/v1/uploads/{sol_falso.id}/concluir", json={}, headers=cab("t-prof")
    )
    assert r_conc_falso.status_code == 422, r_conc_falso.text

    # 2. PDF válido via /v1/uploads + /concluir -> 200 na entrega + content_type/tamanho + no-store
    pdf_valido = b"%PDF-1.4\n%conteudo de entrega\n%%EOF\n"
    r_ped_ok = amb.cliente.post(
        "/v1/uploads",
        json={
            "destino": "depois",
            "pedido_id": "ped-rem-pdf",
            "content_type": "application/pdf",
            "tamanho_bytes": len(pdf_valido),
            "nome_arquivo": "relatorio.pdf",
        },
        headers=cab("t-prof"),
    )
    assert r_ped_ok.status_code == 201, r_ped_ok.text
    sol_ok = uploads.repo.solicitacao(r_ped_ok.json()["upload_id"])
    uploads.armazenamento.gravar(sol_ok.bucket, sol_ok.caminho, pdf_valido, "application/pdf")
    r_conc_ok = amb.cliente.post(
        f"/v1/uploads/{sol_ok.id}/concluir", json={}, headers=cab("t-prof")
    )
    assert r_conc_ok.status_code == 200, r_conc_ok.text
    midia_pdf_id = r_conc_ok.json()["midia_id"]

    r_ent = amb.cliente.post(
        "/v1/pedidos/ped-rem-pdf/acoes/fazer_check_out",
        json={"prova": {"anexos": [midia_pdf_id]}},
        headers=cab("t-prof"),
    )
    assert r_ent.status_code == 200, r_ent.text
    assert r_ent.json()["estado"] == "em_confirmacao"

    visto = amb.cliente.get("/v1/pedidos/ped-rem-pdf", headers=cab("t-cliente"))
    assert visto.status_code == 200
    assert visto.headers.get("cache-control") == "no-store"
    anexo = visto.json()["entrega_remota"]["anexos"][0]
    assert anexo["id"] == midia_pdf_id
    assert anexo["content_type"] == "application/pdf"
    assert anexo["tamanho_bytes"] == len(pdf_valido)
    assert anexo["url"]

    # Na disputa também retorna Cache-Control: no-store para o cliente
    registrar_cobranca(amb.contexto.ledger.livro, "ped-rem-pdf", 10_000, "cob-rem-pdf", AGORA)
    assert (
        amb.cliente.post(
            "/v1/pedidos/ped-rem-pdf/disputa",
            json={"motivo": "diferente_do_combinado", "descricao": "Faltou página."},
            headers=cab("t-cliente"),
        ).status_code
        == 201
    )
    r_disp = amb.cliente.get("/v1/pedidos/ped-rem-pdf/disputa", headers=cab("t-cliente"))
    assert r_disp.status_code == 200
    assert r_disp.headers.get("cache-control") == "no-store"


def test_entrega_remota_recusa_formatos_invalidos_acima_10mb_mais_de_10_e_posse(e2, monkeypatch):
    monkeypatch.setenv("TRATO_REMOTO_LIGADO", "true")
    _pedido_remoto_agendado(e2, "ped-rem-arq")
    amb = e2.amb
    repo = amb.cliente.app.state.servico_uploads.repo

    assert (
        amb.cliente.post(
            "/v1/pedidos/ped-rem-arq/acoes/fazer_check_in", json={}, headers=cab("t-prof")
        ).status_code
        == 200
    )

    def _add(mid: str, mime: str, tamanho: int, *, pid="ped-rem-arq", quem="pro-1"):
        repo.salvar_midia(
            Midia(
                id=mid,
                pedido_id=pid,
                enviada_por=quem,
                finalidade="depois",
                bucket="pedido-midias",
                storage_path=f"{pid}/{mid}",
                mime=mime,
                tamanho_bytes=tamanho,
                sha256="b" * 64,
                criada_em=AGORA,
            )
        )

    # Formatos proibidos (WEBP e MP4) -> 422
    _add("mid-webp", "image/webp", 500)
    _add("mid-mp4", "video/mp4", 500)
    for mid in ("mid-webp", "mid-mp4"):
        r = amb.cliente.post(
            "/v1/pedidos/ped-rem-arq/acoes/fazer_check_out",
            json={"prova": {"anexos": [mid]}},
            headers=cab("t-prof"),
        )
        assert r.status_code == 422 and "pdf, jpg ou png" in r.json()["detail"].lower(), r.text

    # Acima de 10 MB -> 422
    _add("mid-grande", "application/pdf", 10 * 1024 * 1024 + 1)
    r_g = amb.cliente.post(
        "/v1/pedidos/ped-rem-arq/acoes/fazer_check_out",
        json={"prova": {"anexos": ["mid-grande"]}},
        headers=cab("t-prof"),
    )
    assert r_g.status_code == 422 and "10 mb" in r_g.json()["detail"].lower(), r_g.text

    # Posse: outro pedido ou outro usuário -> 422
    _add("mid-outro-ped", "application/pdf", 1024, pid="outro-pedido")
    _add("mid-outro-usr", "application/pdf", 1024, quem="pro-2")
    for mid in ("mid-outro-ped", "mid-outro-usr"):
        r_p = amb.cliente.post(
            "/v1/pedidos/ped-rem-arq/acoes/fazer_check_out",
            json={"prova": {"anexos": [mid]}},
            headers=cab("t-prof"),
        )
        assert r_p.status_code == 422, r_p.text

    # 11 anexos -> 422 (limite máximo de 10)
    ids_11 = []
    for i in range(11):
        mid = f"mid-ok-{i}"
        _add(mid, "image/png" if i % 2 == 0 else "image/jpeg", 2048)
        ids_11.append(mid)
    r_11 = amb.cliente.post(
        "/v1/pedidos/ped-rem-arq/acoes/fazer_check_out",
        json={"prova": {"anexos": ids_11}},
        headers=cab("t-prof"),
    )
    assert r_11.status_code == 422, r_11.text

    # 10 anexos válidos (JPG + PNG + PDF até 10 MB) -> 200
    _add("mid-pdf-10mb", "application/pdf", 10 * 1024 * 1024)
    r_10 = amb.cliente.post(
        "/v1/pedidos/ped-rem-arq/acoes/fazer_check_out",
        json={"prova": {"anexos": [*ids_11[:9], "mid-pdf-10mb"]}},
        headers=cab("t-prof"),
    )
    assert r_10.status_code == 200 and r_10.json()["estado"] == "em_confirmacao", r_10.text


# --- BE-PERGUNTAS-REMOTO: dispensar tipo de imóvel e obra/gás no remoto -----------------------


def test_perguntas_imovel_e_obra_gas_dispensadas_no_remoto_mas_exigidas_no_presencial(
    e2, monkeypatch
):
    from trato.api.repositorios import PerguntaCategoria

    monkeypatch.setenv("TRATO_REMOTO_LIGADO", "true")
    _preparar_catalogo(e2)
    e2.amb.contexto.pedidos.perguntas["cat-aulas"] = [
        PerguntaCategoria("q-obj", "Qual é o objetivo da aula?", "texto", (), True),
        PerguntaCategoria(
            "q-imovel",
            "Qual é o tipo de imóvel?",
            "escolha_unica",
            ("Apartamento", "Casa", "Comércio pequeno"),
            True,
        ),
        PerguntaCategoria(
            "q-obra",
            "O serviço envolve obra estrutural ou instalação de gás?",
            "sim_nao",
            (),
            True,
        ),
    ]

    # 1. Remoto respondendo só a pergunta geral (sem imóvel nem obra/gás) -> 201
    r_rem_ok = e2.amb.cliente.post(
        "/v1/pedidos",
        json=_corpo_remoto(respostas=[{"pergunta_id": "q-obj", "resposta": "Aprender acordes"}]),
        headers=cab("t-cliente"),
    )
    assert r_rem_ok.status_code == 201, r_rem_ok.text

    # 2. Remoto sem responder a outra pergunta obrigatória -> 422
    r_rem_falta = e2.amb.cliente.post(
        "/v1/pedidos",
        json=_corpo_remoto(respostas=[]),
        headers=cab("t-cliente"),
    )
    assert r_rem_falta.status_code == 422 and "objetivo" in r_rem_falta.json()["detail"].lower()

    # 3. Presencial sem tipo de imóvel -> 422
    r_pres_sem_imovel = e2.amb.cliente.post(
        "/v1/pedidos",
        json=_corpo_remoto(
            modalidade="presencial",
            endereco=ENDERECO,
            respostas=[
                {"pergunta_id": "q-obj", "resposta": "Aula em casa"},
                {"pergunta_id": "q-obra", "resposta": "nao"},
            ],
        ),
        headers=cab("t-cliente"),
    )
    assert (
        r_pres_sem_imovel.status_code == 422
        and "imóvel" in r_pres_sem_imovel.json()["detail"].lower()
    )

    # 4. Presencial sem obra/gás -> 422
    r_pres_sem_obra = e2.amb.cliente.post(
        "/v1/pedidos",
        json=_corpo_remoto(
            modalidade="presencial",
            endereco=ENDERECO,
            respostas=[
                {"pergunta_id": "q-obj", "resposta": "Aula em casa"},
                {"pergunta_id": "q-imovel", "resposta": "Casa"},
            ],
        ),
        headers=cab("t-cliente"),
    )
    assert r_pres_sem_obra.status_code == 422 and "obra" in r_pres_sem_obra.json()["detail"].lower()

    # 5. Presencial respondendo todas -> 201
    r_pres_ok = e2.amb.cliente.post(
        "/v1/pedidos",
        json=_corpo_remoto(
            modalidade="presencial",
            endereco=ENDERECO,
            respostas=[
                {"pergunta_id": "q-obj", "resposta": "Aula em casa"},
                {"pergunta_id": "q-imovel", "resposta": "Casa"},
                {"pergunta_id": "q-obra", "resposta": "nao"},
            ],
        ),
        headers=cab("t-cliente"),
    )
    assert r_pres_ok.status_code == 201, r_pres_ok.text
