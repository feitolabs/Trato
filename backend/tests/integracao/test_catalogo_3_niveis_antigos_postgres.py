"""Pedido que fica na categoria antiga (desativada) depois da migration: orçar, aceitar, concluir
e relatar garantia continuam; o piso de garantia de contrato existente não muda."""

from __future__ import annotations

from collections.abc import Iterator
from datetime import timedelta
from pathlib import Path

import pytest

pytest.importorskip("pgserver", reason="pgserver não instalado")
pytest.importorskip("psycopg")

from trato.persistencia.profissionais import CatalogoPostgres  # noqa: E402

from .conftest import Cenario, montar_cenario  # noqa: E402
from .pg_local import RAIZ, BancoLocal  # noqa: E402
from .test_fluxo_postgres import abrir_pedido, acao, agora, enviar_orcamento, foto  # noqa: E402
from .test_rotas_pedido_contrato_postgres import _em_andamento  # noqa: E402


@pytest.fixture(scope="module")
def cenario(tmp_path_factory) -> Iterator[Cenario]:
    with pytest.MonkeyPatch.context() as mp:
        pular = ("*catalogo_3_niveis.sql", "*catalogo_suspensao_servico_novo.sql")
        mp.setattr(BancoLocal, "pular", pular)
        mp.setenv("TRATO_MEI_OBRIGATORIO", "false")
        yield from montar_cenario(Path(tmp_path_factory.mktemp("pg3n-antigos")))


def _pisos(c: Cenario) -> dict[str, int]:
    return dict(c.contexto.config.carregar().garantias.minimo_dias_por_categoria)


def test_pedido_na_categoria_antiga_segue_funcionando(cenario):
    c = cenario
    with c.local.admin() as con:
        # Categoria real da planilha antiga (durável), que vira "pintor".
        con.execute(
            "update public.categorias set slug = 'pintura-interna' where id = %s",
            (c.categoria_id,),
        )
        for quem in ("profissional", "profissional2"):
            con.execute(
                "insert into public.profissional_categorias (profissional_id, categoria_id) "
                "values (%s, %s)",
                (c.ids[quem], c.categoria_id),
            )
            con.execute(
                "insert into public.profissional_regioes (profissional_id, cidade_id) "
                "values (%s, %s)",
                (c.ids[quem], c.cidade_id),
            )
    contratado = _em_andamento(c)
    orcado = abrir_pedido(c)
    enviar_orcamento(c, orcado)
    pisos_antes = _pisos(c)

    sql = next((RAIZ / "supabase" / "migrations").glob("*_catalogo_3_niveis.sql"))
    with c.local.admin() as con:
        con.execute(sql.read_text(encoding="utf-8"))
        for pid in (contratado, orcado):
            linha = con.execute(
                "select p.categoria_id::text, g.ativa from public.pedidos p "
                "join public.categorias g on g.id = p.categoria_id where p.id = %s",
                (pid,),
            ).fetchone()
            assert linha == (c.categoria_id, False)

    # Nenhuma categoria que já existia mudou de piso: contrato existente não é alterado.
    depois = _pisos(c)
    assert {k: depois[k] for k in pisos_antes} == pisos_antes
    assert CatalogoPostgres(c.banco).slug_de(c.categoria_id) == "pintura-interna"

    # Orçar (rota) num pedido antigo: o piso de 90 dias continua valendo.
    corpo = {
        "itens": [
            {
                "tipo": "horas",
                "descricao": "Mão de obra",
                "quantidade": 1,
                "valor_unitario_centavos": 10_000,
            }
        ],
        "prazo_execucao_dias": 5,
        "fora_do_escopo": "Material não incluído.",
        "validade_ate": (agora() + timedelta(days=7)).isoformat(),
    }
    url = f"/v1/pedidos/{orcado}/orcamentos"
    pro2 = c.token("profissional2")
    curto = c.cliente.post(url, json={**corpo, "garantia_dias": 30}, headers=pro2)
    assert curto.status_code == 422 and "90 dias" in curto.text, curto.text
    novo = c.cliente.post(url, json={**corpo, "garantia_dias": 90}, headers=pro2)
    assert novo.status_code == 201, novo.text

    # Aceitar
    aceite = acao(c, "cliente", orcado, "aceitar_orcamento", {"orcamento_id": novo.json()["id"]})
    assert aceite.status_code == 200, aceite.text

    # Concluir o contrato antigo e abrir a garantia
    codigo = c.cliente.get(f"/v1/pedidos/{contratado}", headers=c.token("cliente")).json()[
        "codigo_conclusao"
    ]
    saida = acao(
        c,
        "profissional",
        contratado,
        "fazer_check_out",
        {"foto_final": foto("fim"), "codigo_conclusao": codigo},
    )
    assert saida.status_code == 200, saida.text
    assert acao(c, "cliente", contratado, "confirmar_conclusao").status_code == 200
    base = f"/v1/contratos/{contratado}/garantia"
    garantia = c.cliente.get(base, headers=c.token("cliente")).json()
    assert garantia["ativa"] and garantia["dias"] == 90
    relato = c.cliente.post(
        f"/v1/pedidos/{contratado}/garantia/relato",
        json={"descricao": "A tinta descascou na parede.", "resultado_esperado": "retrabalho"},
        headers=c.token("cliente"),
    )
    assert relato.status_code in (200, 201), relato.text
