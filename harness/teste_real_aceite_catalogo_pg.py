"""Aceite com catálogo de 3 níveis, ponta a ponta por API, em Postgres LOCAL descartável.

Pagamento só com ProvedorFake. Nunca toca no Supabase nem lê .env. Rodar a partir de backend/:
    .venv\\Scripts\\python.exe -m pytest ..\\harness\\teste_real_aceite_catalogo_pg.py -v -s
"""

from __future__ import annotations

import secrets
import sys
from datetime import UTC, datetime, timedelta
from pathlib import Path

import pytest
from fastapi.testclient import TestClient
from pydantic import SecretStr

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "backend"))

import os  # noqa: E402

import tests.conftest  # noqa: E402, F401  isola do .env da raiz e do shell; antes de criar o app

os.environ["TRATO_MEI_OBRIGATORIO"] = "true"  # o conftest desliga; aqui vale a regra do produto
from trato.config import obter_config  # noqa: E402

_cfg = obter_config()
assert not (_cfg.database_url or getattr(_cfg, "supabase_url", None)), "config real carregada"

from trato.api import criar_app  # noqa: E402
from trato.api.fabrica import (  # noqa: E402
    criar_contexto_postgres,
    montar_servico_pagamento,
)
from trato.config import Config  # noqa: E402
from trato.pagamentos.provedor import ProvedorFake, TipoEvento  # noqa: E402
from trato.persistencia.profissionais import CatalogoPostgres  # noqa: E402

from tests.integracao.conftest import montar_cenario  # noqa: E402
from tests.integracao.test_fluxo_postgres import corpo_pedido, foto  # noqa: E402
from tests.integracao.test_pagamento_postgres import CPF_SINTETICO, _aplicar  # noqa: E402


@pytest.fixture(scope="module")
def cenario(tmp_path_factory):
    yield from montar_cenario(tmp_path_factory.mktemp("pg_aceite"))


def test_fluxo(cenario):
    from trato.api.rotas_pagamento import instalar_pagamento

    c = cenario
    with c.local.admin() as con:
        _aplicar(
            con,
            "20261030120000_ordens_estorno.sql",
            "ordens_estorno_rollback.sql",
            "select to_regclass('public.ordens_estorno') is not null",
        )
        _aplicar(
            con,
            "20261031000000_pagamentos_instrucao.sql",
            "pagamentos_instrucao_rollback.sql",
            "select exists (select 1 from information_schema.columns where "
            "table_name = 'pagamentos' and column_name = 'instrucao')",
        )
        for nome, cnpj in (("profissional", "11222333000181"), ("profissional2", "11222333000262")):
            con.execute(
                "update public.perfis_profissional set cnpj = %s, mei_status = 'valido', "
                "tipo_cnpj = 'mei' where usuario_id = %s",
                (cnpj, c.ids[nome]),
            )
    config = Config(
        _env_file=None,
        trato_codigo_segredo=SecretStr(secrets.token_hex(16)),
        supabase_jwt_secret=SecretStr(c.segredo_jwt),
    )
    contexto = criar_contexto_postgres(c.banco, config)
    app = criar_app(contexto)
    servico = montar_servico_pagamento(c.banco, config)
    assert isinstance(servico.provedor, ProvedorFake), "pagamento precisa ser o falso"
    instalar_pagamento(app, contexto, servico)
    http = TestClient(app)

    def req(metodo, url, quem, corpo=None):
        kw = {"headers": c.token(quem)}
        if corpo is not None:
            kw["json"] = corpo
        return getattr(http, metodo)(url, **kw)

    def sql(comando, *p):
        with c.local.admin() as con:
            return con.execute(comando, p).fetchall()

    def log(passo, texto):
        print(f"\n[{passo}] {texto}", end="")

    # 1) profissional marca a categoria (grupo) pela rota real
    grupos = CatalogoPostgres(c.banco).grupos_publicos()
    grupo = next(g for g in grupos if any(len(s.itens) >= 2 for s in g.servicos))
    servico_cat = next(s for s in grupo.servicos if len(s.itens) >= 2 and not s.exige_registro)
    itens = [i for i in servico_cat.itens if not i.exige_registro][:2]
    outro_grupo = next(g for g in grupos if g.id != grupo.id)
    regiao = [{"cidade_id": c.cidade_id}]
    for quem, g in (("profissional", grupo), ("profissional2", outro_grupo)):
        # Verificado não troca categoria (409): volta a em_analise, marca e reaprova no banco local.
        status = "update public.perfis_profissional set status = %s, nivel_verificacao = %s "
        status += "where usuario_id = %s"
        with c.local.admin() as con:
            con.execute(status, ("em_analise", "basico", c.ids[quem]))
        r = req("patch", "/v1/profissional/perfil", quem, {"grupo_ids": [g.id], "regioes": regiao})
        with c.local.admin() as con:
            con.execute(status, ("aprovado", "verificado", c.ids[quem]))
        assert r.status_code == 200, r.text
        assert r.json()["grupo_ids"] == [g.id]
    log(1, f"grupo '{grupo.nome}', servico '{servico_cat.nome}', itens {[i.nome for i in itens]}")

    # 2) cliente abre o pedido com itens
    perguntas = contexto.pedidos.perguntas_da_categoria(servico_cat.id)
    corpo = corpo_pedido(
        c,
        categoria_id=servico_cat.id,
        item_ids=[i.id for i in itens],
        respostas=[
            {"pergunta_id": q.id, "resposta": q.opcoes[0] if q.opcoes else "1"}
            for q in perguntas
            if q.obrigatoria
        ],
    )
    r = req("post", "/v1/pedidos", "cliente", corpo)
    assert r.status_code == 201, r.text
    pid = r.json()["id"]
    esperado = sorted((i.id, i.nome) for i in itens)

    def itens_do_pedido(quem="cliente"):
        r = req("get", f"/v1/pedidos/{pid}/dados", quem)
        assert r.status_code == 200, r.text
        return sorted((i["id"], i["nome"]) for i in r.json()["itens"])

    assert itens_do_pedido() == esperado
    log(2, f"pedido 201, {len(esperado)} itens no detalhe")

    # 3) orçamento: só quem marcou a categoria
    def orcamento(unitario=4_001):
        return {
            "itens": [
                {"tipo": "horas", "descricao": "Mao de obra", "quantidade": 8,
                 "valor_unitario_centavos": 10_000},
                {"tipo": "material", "descricao": "Material", "quantidade": "2.5",
                 "valor_unitario_centavos": unitario},
            ],
            "prazo_execucao_dias": 5,
            "validade_ate": (datetime.now(UTC) + timedelta(days=5)).isoformat(),
            "garantia_dias": 90,
            "fora_do_escopo": "Nao inclui moveis.",
        }  # fmt: skip

    url_orc = f"/v1/pedidos/{pid}/orcamentos"
    fora = req("post", url_orc, "profissional2", orcamento())
    assert fora.status_code in (403, 404), fora.text
    quebrado = req("post", url_orc, "profissional", orcamento(4000.5))
    zero = orcamento()
    for i in zero["itens"]:
        i["valor_unitario_centavos"] = 0
    nulo = req("post", url_orc, "profissional", zero)
    negativo = req("post", url_orc, "profissional", orcamento(-1))
    assert (quebrado.status_code, nulo.status_code, negativo.status_code) == (422, 422, 422)
    r = req("post", url_orc, "profissional", orcamento())
    assert r.status_code == 201, r.text
    oid, total = r.json()["id"], r.json()["valor_total_centavos"]
    assert isinstance(total, int)
    log(3, f"sem a categoria: {fora.status_code}; centavo quebrado/zero/negativo: 422; "
           f"envio 201, total={total} (8x10000 + 2,5x4001 = 90002,5)")

    # 4) aceite, repetido
    url_aceite = f"/v1/pedidos/{pid}/acoes/aceitar_orcamento"
    prova = {"prova": {"orcamento_id": oid}}
    a1 = req("post", url_aceite, "cliente", prova)
    assert a1.status_code == 200, a1.text
    a2 = req("post", url_aceite, "cliente", prova)
    contratos = sql(
        "select valor_total_centavos, taxa_trato_centavos, liquido_profissional_centavos, "
        "adiantamento_centavos from public.contratos where pedido_id = %s", pid
    )  # fmt: skip
    eventos = sql(
        "select count(*) from public.pedido_historico where pedido_id = %s "
        "and prova::text like %s", pid, f"%{oid}%"
    )  # fmt: skip
    log(4, f"aceite {a1.status_code}, repetido {a2.status_code} {a2.text[:160]}; "
           f"contratos={contratos}; eventos do aceite={eventos[0][0]}")
    assert len(contratos) == 1
    valor, taxa, liquido, adiant = contratos[0]
    assert all(isinstance(v, int) for v in contratos[0])
    assert valor == total and taxa + liquido == valor and 0 <= adiant <= valor
    assert itens_do_pedido() == esperado and itens_do_pedido("profissional") == esperado
    log(4, "itens continuam no pedido para cliente e profissional")

    # 5) cobrança falsa e webhook, repetidos
    contexto.usuarios.registrar_dados_privados(c.ids["cliente"], CPF_SINTETICO, None)
    url_cob = f"/v1/pedidos/{pid}/cobranca"
    k1 = req("post", url_cob, "cliente", {"meio": "pix"})
    k2 = req("post", url_cob, "cliente", {"meio": "pix"})
    assert k1.status_code == 201, k1.text
    cobs = req("get", f"/v1/pedidos/{pid}/cobrancas", "cliente").json()
    log(5, f"cobranca {k1.status_code}/{k2.status_code}, mesma={k1.json() == k2.json()}, "
           f"cobrancas listadas={len(cobs)}")
    assert k2.status_code == 201 and len(cobs) == 1
    de_onde = (
        "from public.pagamentos p join public.contratos ct on ct.id = p.contrato_id "
        "where ct.pedido_id = %s"
    )
    linha = sql("select count(*), min(p.valor_centavos), max(p.valor_centavos) " + de_onde, pid)
    assert linha == [(1, valor, valor)], linha
    difere = {k: (v, k2.json()[k]) for k, v in k1.json().items() if k2.json()[k] != v}
    log(5, f"linhas em pagamentos={linha}; campos diferentes na repetição={difere}")
    cid = sql("select p.stripe_payment_intent_id " + de_onde, pid)[0][0]
    instante = int(datetime.now(UTC).timestamp())
    ev, cab = servico.provedor.evento_assinado(
        TipoEvento.PAGAMENTO_CONFIRMADO, cid, instante=instante
    )
    w1 = http.post("/v1/webhooks/stripe", content=ev, headers=cab)
    w2 = http.post("/v1/webhooks/stripe", content=ev, headers=cab)
    ev2, cab2 = servico.provedor.evento_assinado(
        TipoEvento.PAGAMENTO_CONFIRMADO, cid, instante=instante + 1
    )
    w3 = http.post("/v1/webhooks/stripe", content=ev2, headers=cab2)
    k3 = req("post", url_cob, "cliente", {"meio": "pix"})
    estado = req("get", f"/v1/pedidos/{pid}", "cliente").json()["estado"]
    from trato.persistencia.ledger import LedgerPostgres

    razao = LedgerPostgres(c.banco)
    cobrancas_razao = [(x.tipo.value, x.valor) for x in razao.lancamentos(pid)]
    retido = razao.saldos_pedido(pid, None).retido
    log(5, f"webhook {w1.status_code} {w1.json()} | mesmo evento {w2.status_code} {w2.json()} | "
           f"outro evento {w3.status_code} {w3.json()} | cobrar de novo {k3.status_code}")
    log(5, f"estado={estado}; lancamentos={cobrancas_razao}; retido={retido}")
    assert (w1.status_code, w2.status_code, w3.status_code) == (200, 200, 200)
    assert estado == "pago_e_retido"
    assert cobrancas_razao == [("cobranca", valor)] and retido == valor
    assert k3.status_code >= 400
    assert itens_do_pedido() == esperado

    # 6) agenda, check-in, check-out e confirmação (repetida)
    def acao(quem, nome, prova=None):
        return req("post", f"/v1/pedidos/{pid}/acoes/{nome}", quem,
                   {"prova": prova} if prova is not None else None)  # fmt: skip

    inicio = datetime.now(UTC) + timedelta(minutes=5)  # check-in só vale no dia da visita
    janela = {"inicio": inicio.isoformat(), "fim": (inicio + timedelta(hours=3)).isoformat()}
    r = acao("profissional", "confirmar_agenda", {"janela": janela})
    assert r.status_code == 200, r.text
    codigo = req("get", f"/v1/pedidos/{pid}", "cliente").json()["codigo_inicio"]
    r = acao("profissional", "fazer_check_in", {
        "foto": foto(), "localizacao": {"latitude": -19.9, "longitude": -43.9},
        "codigo_inicio": codigo})  # fmt: skip
    assert r.status_code == 200, r.text
    saida = req("get", f"/v1/pedidos/{pid}", "cliente").json()["codigo_conclusao"]
    r = acao("profissional", "fazer_check_out",
             {"foto_final": foto("fim"), "codigo_conclusao": saida})  # fmt: skip
    assert r.status_code == 200, r.text
    f1 = acao("cliente", "confirmar_conclusao")
    antes = [(x.tipo.value, x.valor) for x in razao.lancamentos(pid)]
    f2 = acao("cliente", "confirmar_conclusao")
    depois = [(x.tipo.value, x.valor) for x in razao.lancamentos(pid)]
    assert f1.status_code == 200 and f1.json()["estado"] == "concluido", f1.text
    log(6, f"conclusao {f1.status_code}, repetida {f2.status_code}; lancamentos={depois}; "
           f"retido={razao.saldos_pedido(pid, None).retido}")
    assert f2.status_code == 200 and antes == depois
    assert all(isinstance(v, int) for _, v in depois)
    assert itens_do_pedido() == esperado and itens_do_pedido("profissional") == esperado
    log(6, "itens continuam no pedido concluido")
