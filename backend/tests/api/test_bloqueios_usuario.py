"""BE-BLOQUEAR (Google Play): bloquear, desbloquear, listar bloqueados, efeitos neutros,
fallback sem tabela e redirect 302 em GET /privacidade."""

# ruff: noqa: F811 - fixtures importadas pelo pytest

from __future__ import annotations

from datetime import timedelta
from unittest.mock import MagicMock

from conftest import AGORA, cab
from test_profissional_upload import e2  # noqa: F401

from trato.api.repositorios import DadosPedido, EnderecoPedido
from trato.financeiro.ledger import registrar_cobranca
from trato.pedidos.estados import Estado, Pedido
from trato.persistencia.bloqueios_usuario import BloqueiosUsuarioEmMemoria, BloqueiosUsuarioPostgres
from trato.profissional.repositorio import PerfilProfissional, Regiao

ENDERECO = {"logradouro": "Rua A", "numero": "10", "bairro": "Centro", "cep": "30110-000"}


def _salvar_profissional(e2, usuario_id: str, nome: str = "Carlos Silva", status: str = "aprovado"):
    e2.modulo.catalogo.cidades.add("cid-bh")
    e2.modulo.catalogo.categorias["cat-pintura"] = "pintura"
    e2.modulo.repo.salvar(
        PerfilProfissional(
            usuario_id=usuario_id,
            status=status,
            bio="Pintor experiente.",
            categorias=("cat-pintura",),
            regioes=(Regiao("cid-bh"),),
            disponibilidade=(),
            portfolio=(),
            criado_em=AGORA,
            atende_presencial=True,
            atende_remoto=False,
        )
    )
    e2.amb.contexto.usuarios.garantir(usuario_id, nome)


def _criar_pedido_aberto(amb, pid: str = "ped-blq-1", cliente_id: str = "cli-1"):
    p = Pedido(id=pid, cliente_id=cliente_id, aberto_em=AGORA, estado=Estado.ABERTO)
    dados = DadosPedido(
        categoria_id="cat-pintura",
        cidade_id="cid-bh",
        titulo="Pintar sala",
        descricao="Sala pequena.",
        endereco=EnderecoPedido(**ENDERECO),
    )
    amb.contexto.pedidos.salvar(p, None, dados)
    return p


# --- Bloquear, desbloquear, listar (idempotente e regras de elegibilidade) --------------------


def test_bloquear_desbloquear_listar_idempotente_e_regras(e2):
    amb = e2.amb
    _salvar_profissional(e2, "pro-1", "Carlos Silva")

    # Não pode bloquear a si mesmo -> 422
    assert (
        amb.cliente.post(
            "/v1/bloqueios", json={"usuario_id": "cli-1"}, headers=cab("t-cliente")
        ).status_code
        == 422
    )

    # Não pode bloquear membro da equipe -> 422
    assert (
        amb.cliente.post(
            "/v1/bloqueios", json={"usuario_id": "eq-med"}, headers=cab("t-cliente")
        ).status_code
        == 422
    )

    # Sem contato prévio e sem perfil profissional visível -> 404
    assert (
        amb.cliente.post(
            "/v1/bloqueios", json={"usuario_id": "cli-2"}, headers=cab("t-cliente")
        ).status_code
        == 404
    )

    # Cliente pode bloquear profissional com perfil visível (aprovado) -> 200
    r1 = amb.cliente.post(
        "/v1/bloqueios",
        json={"usuario_id": "pro-1", "motivo": "Não quero contato."},
        headers=cab("t-cliente"),
    )
    assert r1.status_code == 200, r1.text
    assert r1.json()["usuario_id"] == "pro-1"
    assert r1.json()["nome"] == "Carlos S."

    # Repetir o bloqueio é idempotente -> 200 com mesmo criado_em
    amb.relogio.avancar(minutes=5)
    r2 = amb.cliente.post("/v1/bloqueios", json={"usuario_id": "pro-1"}, headers=cab("t-cliente"))
    assert r2.status_code == 200 and r2.json()["criado_em"] == r1.json()["criado_em"]

    # Listar bloqueados
    lista = amb.cliente.get("/v1/bloqueios", headers=cab("t-cliente"))
    assert lista.status_code == 200
    assert [i["usuario_id"] for i in lista.json()] == ["pro-1"]

    # Desbloquear (e repetir) é idempotente -> 204
    assert amb.cliente.delete("/v1/bloqueios/pro-1", headers=cab("t-cliente")).status_code == 204
    assert amb.cliente.delete("/v1/bloqueios/pro-1", headers=cab("t-cliente")).status_code == 204
    assert amb.cliente.get("/v1/bloqueios", headers=cab("t-cliente")).json() == []


# --- Efeitos: chat, orçamento, convite, busca (mensagem neutra; contrato/disputa intactos) ----


def test_efeitos_chat_orcamento_convite_busca_e_contrato_intacto(e2):
    amb = e2.amb
    _salvar_profissional(e2, "pro-1", "Carlos Silva")
    _salvar_profissional(e2, "pro-2", "Maria Souza")

    # Pedido aberto e pedido em andamento (contratado) entre cli-1 e pro-1
    _criar_pedido_aberto(amb, "ped-aberto", "cli-1")
    em_andamento = Pedido(
        id="ped-ativo",
        cliente_id="cli-1",
        aberto_em=AGORA - timedelta(days=1),
        estado=Estado.EM_CONFIRMACAO,
        profissional_id="pro-1",
        check_out_em=AGORA - timedelta(hours=1),
    )
    amb.contexto.pedidos.salvar(em_andamento)

    # Cliente bloqueia pro-1
    assert (
        amb.cliente.post(
            "/v1/bloqueios", json={"usuario_id": "pro-1"}, headers=cab("t-cliente")
        ).status_code
        == 200
    )

    # 1. Busca de profissionais do cliente não mostra pro-1, mas mostra pro-2
    busca = amb.cliente.get("/v1/profissionais", headers=cab("t-cliente"))
    assert busca.status_code == 200, busca.text
    ids_busca = [i["id"] for i in busca.json()["itens"]]
    assert "pro-1" not in ids_busca and "pro-2" in ids_busca

    # 2. Busca de pedidos abertos de pro-1 não mostra ped-aberto; detalhe -> 404
    abertos = amb.cliente.get("/v1/profissional/pedidos-abertos", headers=cab("t-prof"))
    assert abertos.status_code == 200 and all(p["id"] != "ped-aberto" for p in abertos.json())
    assert (
        amb.cliente.get(
            "/v1/profissional/pedidos-abertos/ped-aberto", headers=cab("t-prof")
        ).status_code
        == 404
    )

    # 3. Novo orçamento de pro-1 no pedido de cli-1 -> bloqueado (403, mensagem neutra)
    r_orc = amb.cliente.post(
        "/v1/pedidos/ped-aberto/orcamentos",
        json={
            "itens": [
                {
                    "tipo": "horas",
                    "descricao": "Pintura",
                    "quantidade": 1,
                    "valor_unitario_centavos": 10000,
                }
            ],
            "validade_ate": (AGORA + timedelta(days=2)).isoformat(),
            "prazo_execucao_dias": 2,
            "garantia_dias": 90,
            "fora_do_escopo": "Tintas não incluídas.",
        },
        headers=cab("t-prof"),
    )
    assert r_orc.status_code in (403, 404), r_orc.text
    assert "bloque" not in r_orc.json()["detail"].lower()

    # 4. Convite / pedido direcionado entre os dois -> 403 com mensagem neutra
    r_conv = amb.cliente.post(
        "/v1/pedidos",
        json={
            "categoria_id": "cat-pintura",
            "cidade_id": "cid-bh",
            "titulo": "Pintar muro",
            "descricao": "Muro externo.",
            "endereco": ENDERECO,
            "profissional_convidado_id": "pro-1",
        },
        headers=cab("t-cliente"),
    )
    assert r_conv.status_code == 403, r_conv.text
    assert "bloque" not in r_conv.json()["detail"].lower()

    # 5. Chat: pro-1 não consegue mandar mensagem para cli-1 (403, mensagem neutra)
    r_msg = amb.cliente.post(
        "/v1/pedidos/ped-ativo/mensagens",
        json={"texto": "Oi, tudo bem?"},
        headers=cab("t-prof"),
    )
    assert r_msg.status_code == 403, r_msg.text
    assert "bloque" not in r_msg.json()["detail"].lower()

    # 6. Contrato em andamento NÃO é cancelado e disputa continua funcionando
    assert amb.contexto.pedidos.obter("ped-ativo").estado is Estado.EM_CONFIRMACAO
    registrar_cobranca(amb.contexto.ledger.livro, "ped-ativo", 10_000, "cob-ativo", AGORA)
    r_disp = amb.cliente.post(
        "/v1/pedidos/ped-ativo/disputa",
        json={"motivo": "diferente_do_combinado", "descricao": "Faltou acabamento."},
        headers=cab("t-cliente"),
    )
    assert r_disp.status_code == 201, r_disp.text

    # Equipe continua conseguindo ver a disputa normalmente
    assert (
        amb.cliente.get("/v1/pedidos/ped-ativo/disputa", headers=cab("t-mediador")).status_code
        == 200
    )

    # 7. Profissional pode bloquear cliente com quem já teve pedido (contato prévio)
    r_p_blq = amb.cliente.post("/v1/bloqueios", json={"usuario_id": "cli-1"}, headers=cab("t-prof"))
    assert r_p_blq.status_code == 200, r_p_blq.text


# --- Fallback sem tabela: 503 nas rotas de bloqueio, nada mais muda ---------------------------


def test_sem_tabela_rotas_respondem_503_e_demais_fluxos_seguem(e2):
    amb = e2.amb
    _salvar_profissional(e2, "pro-1", "Carlos Silva")
    amb.contexto.bloqueios_usuario = BloqueiosUsuarioEmMemoria(disponivel=False)

    assert (
        amb.cliente.post(
            "/v1/bloqueios", json={"usuario_id": "pro-1"}, headers=cab("t-cliente")
        ).status_code
        == 503
    )
    assert amb.cliente.get("/v1/bloqueios", headers=cab("t-cliente")).status_code == 503
    assert amb.cliente.delete("/v1/bloqueios/pro-1", headers=cab("t-cliente")).status_code == 503

    # Busca de profissionais continua funcionando sem quebrar
    busca = amb.cliente.get("/v1/profissionais", headers=cab("t-cliente"))
    assert busca.status_code == 200 and any(i["id"] == "pro-1" for i in busca.json()["itens"])


def test_postgres_sem_tabela_cai_no_padrao_sem_quebrar():
    banco = MagicMock()
    con = MagicMock()
    con.execute.return_value.fetchone.return_value = {"tem": False}
    banco.transacao.return_value.__enter__.return_value = con
    repo = BloqueiosUsuarioPostgres(banco)

    uid_a = "11111111-1111-1111-1111-111111111111"
    uid_b = "22222222-2222-2222-2222-222222222222"
    assert repo.disponivel() is False
    assert repo.bloqueados_por(uid_a) == set()
    assert repo.bloqueado_por(uid_a, uid_b) is False
    assert repo.existe_bloqueio(uid_a, uid_b) is False
    assert repo.listar(uid_a) == []


# --- GET /privacidade redireciona 302 para https://trato-legal.vercel.app/privacidade ---------


def test_privacidade_redireciona_302_para_site_legal(amb):
    r = amb.cliente.get("/privacidade", follow_redirects=False)
    assert r.status_code == 302, r.text
    assert r.headers["location"] == "https://trato-legal.vercel.app/privacidade"


# --- BE-BLOQUEAR-2: contraproposta, aceite de orçamento antigo e erro de consulta -> 503 ------


def test_bloqueio_barra_contraproposta_nova_condicao_e_aceite_orcamento_antigo(e2, monkeypatch):
    monkeypatch.setenv("TRATO_MEI_OBRIGATORIO", "false")
    amb = e2.amb
    _salvar_profissional(e2, "pro-1", "Carlos Silva")
    _criar_pedido_aberto(amb, "ped-neg", "cli-1")

    # Orçamento enviado ANTES do bloqueio pela rota real
    r_orc = amb.cliente.post(
        "/v1/pedidos/ped-neg/orcamentos",
        json={
            "itens": [
                {
                    "tipo": "horas",
                    "descricao": "Pintura",
                    "quantidade": 2,
                    "valor_unitario_centavos": 10_000,
                }
            ],
            "validade_ate": (AGORA + timedelta(days=5)).isoformat(),
            "prazo_execucao_dias": 3,
            "garantia_dias": 90,
            "fora_do_escopo": "Tintas não incluídas.",
        },
        headers=cab("t-prof"),
    )
    assert r_orc.status_code == 201, r_orc.text
    orc_id = r_orc.json()["id"]

    # Cliente bloqueia pro-1 depois do orçamento
    assert (
        amb.cliente.post(
            "/v1/bloqueios", json={"usuario_id": "pro-1"}, headers=cab("t-cliente")
        ).status_code
        == 200
    )

    # 1. Contraproposta do cliente -> 403 neutro
    r_cp = amb.cliente.post(
        f"/v1/pedidos/ped-neg/orcamentos/{orc_id}/contraproposta",
        json={"valor_centavos": 15_000, "mensagem": "Faz por 150?"},
        headers=cab("t-cliente"),
    )
    assert r_cp.status_code == 403 and "bloque" not in r_cp.json()["detail"].lower(), r_cp.text

    # 2. Aceitar contraproposta (profissional) -> 403 neutro
    r_acp = amb.cliente.post(
        f"/v1/pedidos/ped-neg/orcamentos/{orc_id}/contraproposta/aceitar",
        json={"valor_centavos": 15_000},
        headers=cab("t-prof"),
    )
    assert r_acp.status_code == 403 and "bloque" not in r_acp.json()["detail"].lower(), r_acp.text

    # 3. Propor nova condição (profissional) -> 403 neutro
    r_prop = amb.cliente.post(
        f"/v1/pedidos/ped-neg/orcamentos/{orc_id}/propor",
        json={"valor_centavos": 18_000, "mensagem": "Posso fazer por 180."},
        headers=cab("t-prof"),
    )
    assert r_prop.status_code == 403 and "bloque" not in r_prop.json()["detail"].lower(), (
        r_prop.text
    )

    # 4. Aceite de orçamento antigo antes do contrato -> 403 neutro
    r_ac = amb.cliente.post(
        "/v1/pedidos/ped-neg/acoes/aceitar_orcamento",
        json={"prova": {"orcamento_id": orc_id}},
        headers=cab("t-cliente"),
    )
    assert r_ac.status_code == 403 and "bloque" not in r_ac.json()["detail"].lower(), r_ac.text


def test_erro_de_consulta_no_bloqueio_propaga_no_postgres_e_vira_503_nos_envios(e2):
    import pytest

    # 1. BloqueiosUsuarioPostgres: erro de banco (não tabela ausente) NÃO cai no padrão
    banco = MagicMock()
    con = MagicMock()
    con.execute.side_effect = [
        MagicMock(fetchone=MagicMock(return_value={"tem": True})),
        RuntimeError("timeout no banco"),
    ]
    banco.transacao.return_value.__enter__.return_value = con
    repo_pg = BloqueiosUsuarioPostgres(banco)
    uid_a = "11111111-1111-1111-1111-111111111111"
    uid_b = "22222222-2222-2222-2222-222222222222"
    with pytest.raises(RuntimeError, match="timeout"):
        repo_pg.existe_bloqueio(uid_a, uid_b)

    # 2. Na API, erro de consulta em existe_bloqueio vira 503 nos pontos de envio/contratação
    amb = e2.amb
    _salvar_profissional(e2, "pro-1", "Carlos Silva")
    amb.contexto.pedidos.salvar(
        Pedido(
            id="ped-503",
            cliente_id="cli-1",
            aberto_em=AGORA,
            estado=Estado.EM_ANDAMENTO,
            profissional_id="pro-1",
        )
    )

    class _RepoQuebrado:
        def existe_bloqueio(self, a: str, b: str) -> bool:
            raise RuntimeError("falha de conexão")

        def bloqueados_por(self, a: str) -> set[str]:
            return set()

    amb.contexto.bloqueios_usuario = _RepoQuebrado()

    r_msg = amb.cliente.post(
        "/v1/pedidos/ped-503/mensagens",
        json={"texto": "Oi"},
        headers=cab("t-prof"),
    )
    assert r_msg.status_code == 503, r_msg.text

    r_conv = amb.cliente.post(
        "/v1/pedidos",
        json={
            "categoria_id": "cat-pintura",
            "cidade_id": "cid-bh",
            "titulo": "Pintar parede",
            "descricao": "Parede da sala.",
            "endereco": ENDERECO,
            "profissional_convidado_id": "pro-1",
        },
        headers=cab("t-cliente"),
    )
    assert r_conv.status_code == 503, r_conv.text
