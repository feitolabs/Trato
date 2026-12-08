"""BE-FUNDADORES-DESTAQUE: Selo Fundador (limite 50), ordenação com destaque ativo,
+7 dias cumulativos/idempotentes na aprovação de verificação e rota pública sem login."""

# ruff: noqa: F811 - fixtures importadas pelo pytest

from __future__ import annotations

from dataclasses import replace
from datetime import timedelta
from unittest.mock import MagicMock

from conftest import AGORA, cab
from test_profissional_upload import e2  # noqa: F401

from trato.api.admin.memoria import VerificacoesAdminEmMemoria
from trato.api.admin.repositorios import FiltroAuditoria, VerificacaoAdmin
from trato.api.auth import PapelUsuario
from trato.persistencia.profissionais import ProfissionaisPostgres
from trato.profissional.repositorio import ItemPortfolio, PerfilProfissional, Regiao


def _salvar_pro(
    e2,
    uid: str,
    nome: str,
    *,
    status: str = "aprovado",
    nota: float | None = 4.5,
    avaliacoes: int = 10,
    concluidos: int = 10,
    fundador: bool = False,
    destaque_ate=None,
    bio: str = "Profissional de confiança.",
    conta_status: str = "ativo",
    papel: PapelUsuario = PapelUsuario.PROFISSIONAL,
):
    e2.modulo.catalogo.cidades.add("cid-bh")
    e2.modulo.catalogo.nomes["cid-bh"] = "Belo Horizonte"
    e2.modulo.catalogo.ufs["cid-bh"] = "MG"
    e2.modulo.catalogo.categorias["cat-pintura"] = "pintura"
    e2.modulo.catalogo.nomes["cat-pintura"] = "Pintura"
    e2.modulo.repo.salvar(
        PerfilProfissional(
            usuario_id=uid,
            status=status,
            bio=bio,
            categorias=("cat-pintura",),
            regioes=(Regiao("cid-bh", "Savassi"),),
            disponibilidade=(),
            portfolio=(ItemPortfolio("Sala pintada", "Acabamento fosco"),),
            criado_em=AGORA - timedelta(days=30),
            nivel_verificacao="verificado",
            fundador=fundador,
            fundador_em=AGORA if fundador else None,
            destaque_busca_ate=destaque_ate,
        )
    )
    det = e2.amb.contexto.usuarios.garantir(uid, nome)
    e2.amb.contexto.usuarios.adicionar(
        replace(
            det,
            papel=papel,
            status=conta_status,
            nota_publica=nota,
            avaliacoes_total=avaliacoes,
            servicos_concluidos=concluidos,
        )
    )


# --- 1. Admin: Selo Fundador (limite 50, 409 e auditoria) -------------------------------------


def test_admin_fundadores_resumo_limite_50_e_auditoria(e2):
    amb = e2.amb
    # Semear 50 profissionais fundadores e o 51º sem selo
    for i in range(50):
        _salvar_pro(e2, f"fund-{i}", f"Fundador {i}", fundador=True)
    _salvar_pro(e2, "pro-51", "Profissional Extra", fundador=False)

    r_res = amb.cliente.get("/v1/admin/profissionais/fundadores/resumo", headers=cab("t-cadastro"))
    assert r_res.status_code == 200, r_res.text
    assert r_res.json() == {"total": 50, "limite": 50}

    # Motivo curto (< 3 chars) -> 422
    assert (
        amb.cliente.post(
            "/v1/admin/profissionais/pro-51/fundador",
            json={"fundador": True, "motivo": "ok"},
            headers=cab("t-cadastro"),
        ).status_code
        == 422
    )

    # 51º fundador -> 409
    r_409 = amb.cliente.post(
        "/v1/admin/profissionais/pro-51/fundador",
        json={"fundador": True, "motivo": "Primeira turma de BH"},
        headers=cab("t-cadastro"),
    )
    assert r_409.status_code == 409 and "50" in r_409.json()["detail"], r_409.text

    # Remover 1 fundador libera vaga -> 200 + auditoria
    r_rem = amb.cliente.post(
        "/v1/admin/profissionais/fund-0/fundador",
        json={"fundador": False, "motivo": "Troca de turma piloto"},
        headers=cab("t-cadastro"),
    )
    assert r_rem.status_code == 200 and r_rem.json()["total"] == 49
    assert r_rem.json()["fundador"] is False

    # Agora o 51º consegue entrar -> 200 + auditoria
    r_ok = amb.cliente.post(
        "/v1/admin/profissionais/pro-51/fundador",
        json={"fundador": True, "motivo": "Vaga liberada no piloto"},
        headers=cab("t-cadastro"),
    )
    assert r_ok.status_code == 200 and r_ok.json()["total"] == 50
    assert r_ok.json()["fundador"] is True and r_ok.json()["fundador_em"] is not None

    regs = amb.admin.auditoria.listar(FiltroAuditoria(), 50, 0)[0]
    assert any(
        r.acao == "profissional.fundador_alterado"
        and r.entidade_id == "pro-51"
        and r.depois == {"fundador": True}
        and r.motivo == "Vaga liberada no piloto"
        for r in regs
    )


# --- 2. Busca e perfil: fundador, destaque_ativo e ordenação prioritária ----------------------


def test_busca_prioriza_destaque_ativo_e_expoe_fundador_e_destaque(e2):
    amb = e2.amb
    _salvar_pro(e2, "pro-top", "Ana Top", nota=5.0, avaliacoes=50, concluidos=80, fundador=True)
    _salvar_pro(
        e2,
        "pro-dest-1",
        "Bruno Destaque",
        nota=4.2,
        avaliacoes=5,
        concluidos=3,
        destaque_ate=AGORA + timedelta(days=5),
    )
    _salvar_pro(
        e2,
        "pro-dest-2",
        "Carla Destaque Melhor",
        nota=4.9,
        avaliacoes=20,
        concluidos=25,
        destaque_ate=AGORA + timedelta(days=2),
    )
    _salvar_pro(
        e2,
        "pro-expirado",
        "Diego Expirado",
        nota=4.0,
        avaliacoes=3,
        concluidos=1,
        destaque_ate=AGORA - timedelta(minutes=1),
    )

    r = amb.cliente.get("/v1/profissionais", headers=cab("t-cliente"))
    assert r.status_code == 200, r.text
    itens = r.json()["itens"]
    ids = [i["id"] for i in itens]
    # Destacados vêm primeiro (ordenados entre si pelo ranking: Carla antes de Bruno), depois Ana Top
    assert ids[:3] == ["pro-dest-2", "pro-dest-1", "pro-top"], ids
    por_id = {i["id"]: i for i in itens}
    assert por_id["pro-top"]["fundador"] is True
    # O destaque só muda a ordem; a busca não expõe o campo
    assert all("destaque_ativo" not in i for i in itens)

    # Perfil autenticado também expõe fundador e destaque_ativo
    perf = amb.cliente.get("/v1/profissionais/pro-top", headers=cab("t-cliente"))
    assert perf.status_code == 200
    assert perf.json()["fundador"] is True and perf.json()["destaque_ativo"] is False


# --- 3. Aprovação de verificação concede +7 dias cumulativos e idempotentes -------------------


def test_aprovacao_verificacao_concede_7_dias_cumulativos_e_idempotentes(e2):
    from admin_ambiente import semear_mei_valido

    amb = e2.amb
    _salvar_pro(e2, "pro-1", "Carlos Indicador")
    _salvar_pro(e2, "pro-2", "Pedro Indicado 1", status="em_analise")
    _salvar_pro(e2, "pro-3", "Lucas Indicado 2", status="em_analise")
    semear_mei_valido("pro-2", "11222333000181")
    semear_mei_valido("pro-3", "22333444000192")

    amb.admin.verificacoes = VerificacoesAdminEmMemoria(amb.admin.auditoria)
    amb.admin.verificacoes.adicionar(
        VerificacaoAdmin(
            id="ver-2",
            profissional_id="pro-2",
            profissional_nome="Pedro Indicado 1",
            nivel_solicitado="basico",
            status="em_analise",
            enviada_em=AGORA,
        )
    )
    amb.admin.verificacoes.adicionar(
        VerificacaoAdmin(
            id="ver-3",
            profissional_id="pro-3",
            profissional_nome="Lucas Indicado 2",
            nivel_solicitado="basico",
            status="em_analise",
            enviada_em=AGORA,
        )
    )

    # Registrar indicações de pro-1 -> pro-2 e pro-1 -> pro-3
    amb.contexto.indicacoes.criar(
        "pro-1", "pro-2", "COD1", "profissional_profissional", 0, 0, AGORA
    )
    amb.contexto.indicacoes.criar(
        "pro-1", "pro-3", "COD1", "profissional_profissional", 0, 0, AGORA
    )

    # Aprovar pro-2 -> pro-1 ganha +7 dias
    r1 = amb.cliente.post(
        "/v1/admin/verificacoes/ver-2/decisao",
        json={"aprovar": True, "motivo": "Documentos conferidos e válidos."},
        headers=cab("t-cadastro"),
    )
    assert r1.status_code == 200, r1.text
    p1 = e2.modulo.repo.obter("pro-1")
    assert p1.destaque_busca_ate == AGORA + timedelta(days=7)

    # Idempotência: chamar de novo para o mesmo indicado pro-2 não soma mais 7 dias
    repetido = e2.modulo.repo.conceder_destaque_indicacao("pro-1", "pro-2", AGORA, dias=7)
    assert repetido is None
    assert e2.modulo.repo.obter("pro-1").destaque_busca_ate == AGORA + timedelta(days=7)

    # Aprovar pro-3 -> cumulativo: +7 dias (total 14 dias a partir de AGORA)
    r2 = amb.cliente.post(
        "/v1/admin/verificacoes/ver-3/decisao",
        json={"aprovar": True, "motivo": "Documentos conferidos e válidos."},
        headers=cab("t-cadastro"),
    )
    assert r2.status_code == 200, r2.text
    assert e2.modulo.repo.obter("pro-1").destaque_busca_ate == AGORA + timedelta(days=14)


def test_conceder_de_novo_preserva_a_data_original(e2):
    _salvar_pro(e2, "pro-data", "Data Original")
    repo = e2.modulo.repo
    assert repo.definir_fundador("pro-data", True, AGORA).fundador_em == AGORA
    depois = AGORA + timedelta(days=5)
    assert repo.definir_fundador("pro-data", True, depois).fundador_em == AGORA
    # Retirar limpa; nova concessão vale a partir de agora
    assert repo.definir_fundador("pro-data", False, depois).fundador_em is None
    assert repo.definir_fundador("pro-data", True, depois).fundador_em == depois


def test_postgres_degrada_com_seguranca_sem_colunas_ou_tabela():
    banco = MagicMock()
    con = MagicMock()
    con.execute.return_value.fetchone.return_value = {"tem": False}
    banco.transacao.return_value.__enter__.return_value = con
    repo = ProfissionaisPostgres(banco)

    assert repo.resumo_fundadores(50) == (0, 50)
    assert (
        repo.conceder_destaque_indicacao(
            "11111111-1111-1111-1111-111111111111",
            "22222222-2222-2222-2222-222222222222",
            AGORA,
            dias=7,
        )
        is None
    )


# --- 4. Rota pública sem login: apenas dados públicos, sem vazamento, 404 se inativo ----------


def test_rota_publica_sem_login_retorna_so_dados_publicos_e_404_se_inativo(e2):
    amb = e2.amb
    _salvar_pro(
        e2,
        "pro-pub",
        "Mariana Costa Silva",
        nota=4.8,
        avaliacoes=15,
        concluidos=20,
        fundador=True,
        destaque_ate=AGORA + timedelta(days=3),
    )
    _salvar_pro(e2, "pro-inativo", "João Em Análise", status="em_analise")
    _salvar_pro(
        e2, "pro-suspenso", "Paulo Conta Suspensa", status="aprovado", conta_status="suspenso"
    )

    # Sem header Authorization -> 200 (servido por perfil_publico_site em router_publico)
    r = amb.cliente.get("/v1/publico/profissionais/pro-pub")
    assert r.status_code == 200, r.text
    dados = r.json()
    assert dados["nome"] == "Mariana S."
    assert dados["cidades"] == ["Belo Horizonte/MG"]
    assert dados["categorias"] == ["Pintura"]
    assert dados["fundador"] is True and dados["identidade_verificada"] is True
    for interno in ("bairros", "nivel_verificacao", "destaque_ativo"):
        assert interno not in dados
    assert dados["nota_media"] == 4.8 and dados["avaliacoes_total"] == 15
    assert isinstance(dados["portfolio"], list)
    # Garantia de que nenhum campo privado existe
    for proibido in ("cpf", "cnpj", "telefone", "email", "endereco", "documentos"):
        assert proibido not in dados

    # Em análise, conta suspensa ou inexistente -> 404
    assert amb.cliente.get("/v1/publico/profissionais/pro-inativo").status_code == 404
    assert amb.cliente.get("/v1/publico/profissionais/pro-suspenso").status_code == 404
    assert amb.cliente.get("/v1/publico/profissionais/nao-existe").status_code == 404
