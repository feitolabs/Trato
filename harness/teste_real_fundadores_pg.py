"""Selo Fundador e destaque na busca contra Postgres LOCAL descartável (pgserver).

Nunca toca no Supabase nem lê .env. Rodar a partir de backend/:
    .venv\\Scripts\\python.exe -m pytest ..\\harness\\teste_real_fundadores_pg.py -v -s
"""

from __future__ import annotations

import sys
import threading
import time
import uuid
from datetime import UTC, datetime, timedelta
from pathlib import Path

import pytest

RAIZ = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(RAIZ / "backend"))

import os  # noqa: E402

import tests.conftest  # noqa: E402, F401  isola do .env da raiz e do shell; antes de criar o app

os.environ["TRATO_MEI_OBRIGATORIO"] = "true"  # o conftest desliga; aqui vale a regra do produto
from trato.config import obter_config  # noqa: E402

_cfg = obter_config()
assert not (_cfg.database_url or getattr(_cfg, "supabase_url", None)), "config real carregada"

from tests.integracao.test_admin_postgres import BASE, _novo_usuario, amb  # noqa: E402, F401

MIGRATION = RAIZ / "supabase" / "migrations" / "20261208020000_fundadores_e_destaque.sql"


@pytest.fixture(scope="module")
def banco(amb):  # noqa: F811
    with amb.local.admin() as con:
        con.execute(MIGRATION.read_text(encoding="utf-8"))
        con.execute(MIGRATION.read_text(encoding="utf-8"))  # idempotente
    return amb


def _pro(a, nome: str, aprovado: bool = True) -> str:
    chave = f"{nome}-{uuid.uuid4().hex[:6]}"
    with a.local.admin() as con:
        uid = _novo_usuario(con, a.ids, chave)
        con.execute("insert into public.perfis_profissional (usuario_id) values (%s)", (uid,))
        if aprovado:
            con.execute(
                "update public.perfis_profissional set status = 'aprovado', "
                "nivel_verificacao = 'verificado' where usuario_id = %s",
                (uid,),
            )
    return chave


def _fundador(a, chave: str, valor: bool = True, quem: str = "administrador"):
    return a.cliente.post(
        f"{BASE}/profissionais/{a.ids[chave]}/fundador",
        json={"fundador": valor, "motivo": "Teste local"},
        headers=a.h(quem),
    )


def _total(a) -> int:
    return a.sql("select count(*) from public.perfis_profissional where fundador")[0][0]


def test_1_limite_de_50_e_disputa_da_ultima_vaga(banco):
    a = banco
    for i in range(49):
        r = _fundador(a, _pro(a, f"f{i}"))
        assert r.status_code == 200, r.text
    assert _total(a) == 49

    for rodada in range(5):
        x, y = _pro(a, "x"), _pro(a, "y")
        saida: dict[str, object] = {}
        threads = [
            threading.Thread(target=lambda q=q: saida.__setitem__(q, _fundador(a, q)))
            for q in (x, y)
        ]
        # Segura a trava do limite até os DOIS pedidos estarem esperando nela: sobreposição real.
        with a.local.admin() as trava:
            trava.execute("select pg_advisory_lock(hashtext('fundadores_limite'))")
            for t in threads:
                t.start()
            esperando = 0
            for _ in range(200):
                esperando = trava.execute(
                    "select count(*) from pg_locks where locktype = 'advisory' and not granted"
                ).fetchone()[0]
                if esperando == 2:
                    break
                time.sleep(0.05)
            trava.execute("select pg_advisory_unlock(hashtext('fundadores_limite'))")
        for t in threads:
            t.join(30)
        codigos = sorted(r.status_code for r in saida.values())
        print(f"\n[1] rodada {rodada + 1}: esperando={esperando} codigos={codigos} total={_total(a)}")
        assert esperando == 2
        assert codigos == [200, 409], [r.text for r in saida.values()]
        assert _total(a) == 50
        vencedor = next(q for q, r in saida.items() if r.status_code == 200)
        if rodada < 4:
            assert _fundador(a, vencedor, False).status_code == 200
            assert _total(a) == 49

    extra = _fundador(a, _pro(a, "z"))
    print(f"[1] 51o sequencial: {extra.status_code} {extra.json()}")
    assert extra.status_code == 409
    resumo = a.cliente.get(f"{BASE}/profissionais/fundadores/resumo", headers=a.h("administrador"))
    print(f"[1] resumo: {resumo.json()}")
    assert resumo.json() == {"total": 50, "limite": 50}

    # Repetir a concessão em quem já é fundador, com a lista cheia.
    antes = a.sql(
        "select fundador_em from public.perfis_profissional where usuario_id = %s", a.ids[vencedor]
    )[0][0]
    repetida = _fundador(a, vencedor)
    depois = a.sql(
        "select fundador_em from public.perfis_profissional where usuario_id = %s", a.ids[vencedor]
    )[0][0]
    print(f"[1] repetida: {repetida.status_code} fundador_em mudou={antes != depois}")
    assert repetida.status_code == 200 and _total(a) == 50


def _destaque(a, chave: str):
    return a.sql(
        "select destaque_busca_ate from public.perfis_profissional where usuario_id = %s",
        a.ids[chave],
    )[0][0]


def _premios(a, chave: str) -> int:
    return a.sql(
        "select count(*) from public.destaques_indicacao_profissional "
        "where indicador_usuario_id = %s",
        a.ids[chave],
    )[0][0]


def _indicado(a, codigo: str, cnpj: str) -> str:
    """Conta nova aplica o código pela rota real e depois pede verificação (com MEI válido)."""
    chave = f"ind-{uuid.uuid4().hex[:6]}"
    with a.local.admin() as con:
        uid = _novo_usuario(con, a.ids, chave)
    r = a.cliente.post("/v1/indicacoes/aplicar", json={"codigo": codigo}, headers=a.h(chave))
    assert r.status_code == 201, r.text
    a.sql(
        "insert into public.perfis_profissional (usuario_id, cnpj, mei_status, tipo_cnpj) "
        "values (%s, %s, 'valido', 'mei')",
        uid,
        cnpj,
    )
    return chave


def _decidir(a, chave: str, aprovar: bool = True, nivel: str = "verificado"):
    with a.local.admin() as con:
        v = str(
            con.execute(
                "insert into public.verificacoes (profissional_id, nivel_solicitado, "
                "consentimento_lgpd_em) values (%s, %s, now()) returning id",
                (a.ids[chave], nivel),
            ).fetchone()[0]
        )
    url = f"{BASE}/verificacoes/{v}/decisao"
    corpo = {"aprovar": aprovar, "motivo": "Documentos conferidos"}
    r = a.cliente.post(url, json=corpo, headers=a.h("cadastro"))
    return r, a.cliente.post(url, json=corpo, headers=a.h("cadastro"))


def _perto(valor, dias: int) -> bool:
    return abs(valor - (datetime.now(UTC) + timedelta(days=dias))) < timedelta(minutes=5)


def test_2_indicacao_da_7_dias_uma_unica_vez(banco):
    a = banco
    indicador = _pro(a, "indicador")
    r = a.cliente.get("/v1/indicacoes/meu-codigo", headers=a.h(indicador))
    assert r.status_code == 200, r.text
    codigo = r.json()["codigo"]

    primeiro = _indicado(a, codigo, "11222333000424")
    assert _destaque(a, indicador) is None
    r, repetido = _decidir(a, primeiro)
    um = _destaque(a, indicador)
    print(f"\n[2] aprovar: {r.status_code}, repetir: {repetido.status_code}, ate={um}")
    assert r.status_code == 200, r.text
    assert repetido.status_code == 409
    assert um is not None and _perto(um, 7) and _premios(a, indicador) == 1

    r, _ = _decidir(a, primeiro, nivel="verificado_plus")
    print(f"[2] 2a verificacao do mesmo indicado: {r.status_code}, premios={_premios(a, indicador)}")
    assert r.status_code == 200, r.text
    assert _destaque(a, indicador) == um and _premios(a, indicador) == 1

    recusado = _indicado(a, codigo, "11222333000505")
    r, _ = _decidir(a, recusado, aprovar=False)
    print(f"[2] recusa: {r.status_code}, premios={_premios(a, indicador)}")
    assert r.status_code == 200 and _destaque(a, indicador) == um

    segundo = _indicado(a, codigo, "11222333000696")
    r, _ = _decidir(a, segundo)
    dois = _destaque(a, indicador)
    print(f"[2] 2o indicado: {r.status_code}, soma={dois - um}, premios={_premios(a, indicador)}")
    assert dois - um == timedelta(days=7) and _premios(a, indicador) == 2

    a.sql(
        "update public.perfis_profissional set destaque_busca_ate = now() - interval '3 days' "
        "where usuario_id = %s",
        a.ids[indicador],
    )
    terceiro = _indicado(a, codigo, "11222333000777")
    r, _ = _decidir(a, terceiro)
    print(f"[2] apos vencido: {r.status_code}, ate={_destaque(a, indicador)}")
    assert _perto(_destaque(a, indicador), 7)


def test_3_busca_prioriza_ativo_e_ignora_vencido(banco):
    a = banco
    with a.local.admin() as con:
        cat = str(
            con.execute(
                "insert into public.categorias (nome, slug) values ('Gesso', 'gesso') returning id"
            ).fetchone()[0]
        )
    pros = {n: _pro(a, n) for n in ("forte", "medio", "fraco")}
    for nome, concluidos in (("forte", 200), ("medio", 50), ("fraco", 0)):
        a.sql(
            "update public.perfis_profissional set servicos_concluidos = %s where usuario_id = %s",
            concluidos,
            a.ids[pros[nome]],
        )
        a.sql(
            "insert into public.profissional_categorias (profissional_id, categoria_id) "
            "values (%s, %s)",
            a.ids[pros[nome]],
            cat,
        )
    nomes = {a.ids[chave]: nome for nome, chave in pros.items()}

    def destacar(nome: str, intervalo: str | None) -> None:
        a.sql(
            "update public.perfis_profissional set destaque_busca_ate = now() + %s::interval "
            "where usuario_id = %s",
            intervalo,
            a.ids[pros[nome]],
        )

    def buscar(extra: str = "") -> list[str]:
        r = a.cliente.get(
            f"/v1/profissionais?categoria_id={cat}{extra}", headers=a.h("Maria Cliente")
        )
        assert r.status_code == 200, r.text
        # Só o booleano é público; datas e dias internos do destaque continuam proibidos.
        for item in r.json()["itens"]:
            assert isinstance(item["destaque_indicacao"], bool)
            assert not {"dias", "concedido_em"} & item.keys()
        assert "destaque" not in r.text.replace('"destaque_indicacao":', "")
        return [nomes[i["id"]] for i in r.json()["itens"]]

    base = buscar()
    print(f"\n[3] sem destaque: {base}")
    assert base == ["forte", "medio", "fraco"]

    destacar("fraco", "1 day")
    ativo = buscar()
    print(f"[3] fraco com destaque ativo: {ativo}")
    assert ativo == ["fraco", "forte", "medio"]
    paginas = [buscar(f"&limite=1&pagina={p}") for p in (1, 2, 3)]
    print(f"[3] paginas de 1: {paginas}")
    assert paginas == [["fraco"], ["forte"], ["medio"]]

    destacar("fraco", "-1 second")
    vencido = buscar()
    print(f"[3] fraco com destaque vencido: {vencido}")
    assert vencido == base

    destacar("medio", "1 day")
    misto = buscar()
    print(f"[3] medio ativo, fraco vencido: {misto}")
    assert misto == ["medio", "forte", "fraco"]
