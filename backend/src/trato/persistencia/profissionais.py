"""Perfil do profissional e catálogo (categorias e cidades ativas) no Postgres.

Tabelas: `perfis_profissional`, `profissional_categorias`, `profissional_regioes`, `categorias`,
`cidades` (e `usuarios` para o nome). `status` e `nivel_verificacao` só mudam pela equipe: aqui o
`salvar` grava bio, disponibilidade, portfólio, categorias e regiões. A busca devolve só
profissionais APROVADOS (e usuário ativo) e nada de dado pessoal sensível.
"""

from __future__ import annotations

from collections.abc import Callable, Iterator
from contextlib import contextmanager
from datetime import UTC, datetime, timedelta
from typing import Any

from psycopg.types.json import Jsonb

from trato.persistencia.bloqueio_nivel import liberar_bloqueios_por_nivel
from trato.persistencia.comum import como_uuid, exigir_uuid, para_json
from trato.persistencia.conexao import Banco
from trato.profissional.nota import MINIMO_PADRAO, SQL_PUBLICADA, nota_visivel
from trato.profissional.ranking import pontuacao
from trato.profissional.relevancia import (
    DESTAQUE_MAXIMO_DIAS,
    FAIXA_RESTO,
    faixa,
    nome_casa,
    palavras_uteis,
)
from trato.profissional.repositorio import (
    ID_DA_BIO_SQL,
    ID_DO_ITEM_SQL,
    CategoriaPublica,
    CidadePublica,
    ContaRecebimento,
    FiltroBusca,
    GrupoCatalogo,
    ItemCatalogo,
    ItemPortfolio,
    JanelaSemanal,
    LimiteFundadoresErro,
    PerfilProfissional,
    Regiao,
    ResultadoBusca,
    ServicoCatalogo,
    TabelaIndisponivelErro,
    dia_semana_hoje,
    nome_publico_busca,
    normalizar_busca,
)

_ACENTOS_DE = "áàâãäéèêëíìîïóòôõöúùûüç"
_ACENTOS_PARA = "aaaaaeeeeiiiiooooouuuuc"


def _sem_acento_sql(expr: str) -> str:
    return (
        f"regexp_replace(translate(lower({expr}), '{_ACENTOS_DE}', '{_ACENTOS_PARA}'), "
        "'[^0-9a-z]+', ' ', 'g')"
    )


_NOME_PUBLICO_SQL = (
    "case "
    "when array_length(regexp_split_to_array(btrim(coalesce(u.nome, '')), '\\s+'), 1) > 1 then "
    "(regexp_split_to_array(btrim(u.nome), '\\s+'))[1] || ' ' || "
    "left((regexp_split_to_array(btrim(u.nome), '\\s+'))"
    "[array_length(regexp_split_to_array(btrim(u.nome), '\\s+'), 1)], 1) || '.' "
    "else btrim(coalesce(u.nome, '')) "
    "end"
)


# Avaliações publicadas de clientes sobre o profissional `p` (as que entram na nota).
_TOTAL_PUBLICADAS = (
    "(select count(*) from public.avaliacoes a where a.avaliado_id = p.usuario_id "  # noqa: S608
    f"and a.direcao = 'cliente_para_profissional' and {SQL_PUBLICADA})"
)


def _lista_textos(bruto: Any) -> tuple[str, ...]:
    if not isinstance(bruto, list | tuple):
        return ()
    return tuple(str(x) for x in bruto if x is not None)


# O nome da coluna de situação é do Banco: aceita `ativa` ou `ativo`.
_ATIVO = (
    "coalesce((to_jsonb({t}) ->> 'ativa')::boolean, (to_jsonb({t}) ->> 'ativo')::boolean, true)"
)


def _tem_tabela(con: Any, nome: str) -> bool:
    linha = con.execute("select to_regclass(%s) is not null as tem", (f"public.{nome}",)).fetchone()
    return bool(linha and linha.get("tem"))


def _tem_grupos(con: Any) -> bool:
    if not _tem_tabela(con, "categoria_grupos"):
        return False
    return (
        con.execute(
            "select 1 from pg_attribute where attrelid = to_regclass('public.categorias') "
            "and attname = 'grupo_id' and not attisdropped"
        ).fetchone()
        is not None
    )


class CatalogoPostgres:
    def __init__(self, banco: Banco) -> None:
        self._banco = banco

    def categorias_publicas(self) -> list[CategoriaPublica]:
        sql = (
            "select c.id, c.nome, c.slug, c.icone, c.pai_id, c.aceita_remoto, "
            "to_jsonb(c) -> 'incluido' as incluido, "
            "to_jsonb(c) -> 'nao_incluido' as nao_incluido "
            "from public.categorias c "  # noqa: S608
            "where c.ativa order by " + _sem_acento_sql("c.nome") + ", lower(c.nome), c.id"
        )
        with self._banco.transacao() as con:
            linhas = con.execute(sql).fetchall()
        return [
            CategoriaPublica(
                str(l["id"]),
                l["nome"],
                l["slug"],
                l["icone"],
                str(l["pai_id"]) if l["pai_id"] else None,
                bool(l["aceita_remoto"]),
                incluido=_lista_textos(l.get("incluido")),
                nao_incluido=_lista_textos(l.get("nao_incluido")),
            )  # fmt: skip
            for l in linhas  # noqa: E741
        ]

    def categorias_ativas(self) -> dict[str, str]:
        return {c.id: c.slug for c in self.categorias_publicas()}

    def mapa_antigas(self) -> dict[str, str]:
        with self._banco.transacao() as con:
            if not _tem_tabela(con, "categoria_mapeamento"):
                return {}
            linhas = con.execute(
                "select antiga_id, nova_id from public.categoria_mapeamento"
            ).fetchall()
        return {str(l["antiga_id"]): str(l["nova_id"]) for l in linhas}  # noqa: E741

    def slugs_antigos(self) -> dict[str, tuple[str, ...]]:
        with self._banco.transacao() as con:
            if not _tem_tabela(con, "categoria_mapeamento"):
                return {}
            linhas = con.execute(
                "select m.nova_id, c.slug from public.categoria_mapeamento m "
                "join public.categorias c on c.id = m.antiga_id order by c.slug"
            ).fetchall()
        saida: dict[str, tuple[str, ...]] = {}
        for l in linhas:  # noqa: E741
            saida[str(l["nova_id"])] = (*saida.get(str(l["nova_id"]), ()), l["slug"])
        return saida

    def slug_de(self, categoria_id: str) -> str | None:
        """Slug de qualquer categoria, ativa ou não (pedido antigo continua nela)."""
        achado = como_uuid(categoria_id)
        if achado is None:
            return None
        with self._banco.transacao() as con:
            linha = con.execute(
                "select slug from public.categorias where id = %s", (achado,)
            ).fetchone()
        return linha["slug"] if linha else None

    def grupos_publicos(self) -> list[GrupoCatalogo]:
        """Só ativos, e só grupo com serviço. Sem a migration, lista vazia."""
        with self._banco.transacao() as con:
            if not _tem_grupos(con):
                return []
            servicos = con.execute(
                "select g.id as grupo_id, g.nome as grupo_nome, g.slug as grupo_slug, "  # noqa: S608
                "coalesce((to_jsonb(g) ->> 'ordem')::int, 0) as grupo_ordem, "
                "c.id, c.nome, c.slug, c.aceita_remoto, "
                "coalesce((to_jsonb(c) ->> 'aceita_presencial')::boolean, true) as presencial, "
                "coalesce((to_jsonb(c) ->> 'exige_registro')::boolean, false) as exige_registro "
                "from public.categoria_grupos g "
                "join public.categorias c on c.grupo_id = g.id and c.ativa "
                f"where {_ATIVO.format(t='g')} "
                "order by grupo_ordem, g.nome, g.id, "
                "coalesce((to_jsonb(c) ->> 'ordem')::int, 0), c.nome, c.id"
            ).fetchall()
            itens: dict[str, list[ItemCatalogo]] = {}
            if _tem_tabela(con, "categoria_itens"):
                for i in con.execute(
                    "select i.id, i.categoria_id, i.nome, "  # noqa: S608
                    "coalesce((to_jsonb(i) ->> 'exige_registro')::boolean, false) "
                    "as exige_registro from public.categoria_itens i "
                    f"where {_ATIVO.format(t='i')} "
                    "order by coalesce((to_jsonb(i) ->> 'ordem')::int, 0), i.nome, i.id"
                ).fetchall():
                    itens.setdefault(str(i["categoria_id"]), []).append(
                        ItemCatalogo(str(i["id"]), i["nome"], bool(i["exige_registro"]))
                    )
        grupos: dict[str, tuple[dict[str, Any], list[ServicoCatalogo]]] = {}
        for s in servicos:
            _, lista = grupos.setdefault(str(s["grupo_id"]), (s, []))
            lista.append(
                ServicoCatalogo(
                    str(s["id"]),
                    s["nome"],
                    s["slug"],
                    remoto=bool(s["aceita_remoto"]),
                    presencial=bool(s["presencial"]),
                    exige_registro=bool(s["exige_registro"]),
                    itens=tuple(itens.get(str(s["id"]), ())),
                )
            )
        return [
            GrupoCatalogo(
                gid, g["grupo_nome"], g["grupo_slug"], int(g["grupo_ordem"]), tuple(lista)
            )
            for gid, (g, lista) in grupos.items()
        ]

    def cidades_publicas(self) -> list[CidadePublica]:
        with self._banco.transacao() as con:
            linhas = con.execute(
                "select id, nome, uf from public.cidades where ativa order by nome, uf, id"
            ).fetchall()
        return [CidadePublica(str(l["id"]), l["nome"], l["uf"]) for l in linhas]  # noqa: E741

    def cidades_ativas(self) -> set[str]:
        return {c.id for c in self.cidades_publicas()}


def _conta_do_json(bruto: Any) -> ContaRecebimento | None:
    if not isinstance(bruto, dict) or not bruto.get("tipo_pix") or not bruto.get("chave_pix"):
        return None
    atualizada_raw = bruto.get("atualizada_em")
    atualizada = (
        datetime.fromisoformat(atualizada_raw.replace("Z", "+00:00"))
        if isinstance(atualizada_raw, str) and atualizada_raw
        else None
    )
    return ContaRecebimento(
        tipo_pix=str(bruto["tipo_pix"]),
        chave_pix=str(bruto["chave_pix"]),
        banco_codigo=bruto.get("banco_codigo"),
        banco_nome=bruto.get("banco_nome"),
        agencia=bruto.get("agencia"),
        conta=bruto.get("conta"),
        tipo_conta=bruto.get("tipo_conta"),
        atualizada_em=atualizada,
    )


def _conta_para_json(conta: ContaRecebimento | None) -> Jsonb | None:
    if conta is None:
        return None
    return Jsonb(
        para_json(
            {
                "tipo_pix": conta.tipo_pix,
                "chave_pix": conta.chave_pix,
                "banco_codigo": conta.banco_codigo,
                "banco_nome": conta.banco_nome,
                "agencia": conta.agencia,
                "conta": conta.conta,
                "tipo_conta": conta.tipo_conta,
                "atualizada_em": conta.atualizada_em,
            }
        )
    )


class ProfissionaisPostgres:
    def __init__(self, banco: Banco) -> None:
        self._banco = banco

    def obter(self, usuario_id: str) -> PerfilProfissional | None:
        achado = como_uuid(usuario_id)
        if achado is None:
            return None
        with self._banco.transacao() as con:
            p = con.execute(
                "select usuario_id, status, nivel_verificacao, bio, disponibilidade, portfolio, "
                "criado_em, atende_presencial, atende_remoto, disponivel_agora, conta_recebimento, "
                "coalesce((to_jsonb(perfis_profissional) ->> 'fundador')::boolean, false) "
                "as fundador, "
                "nullif(to_jsonb(perfis_profissional) ->> 'fundador_em', '')::timestamptz "
                "as fundador_em, "
                "nullif(to_jsonb(perfis_profissional) ->> 'destaque_busca_ate', '')::timestamptz "
                "as destaque_busca_ate "
                "from public.perfis_profissional where usuario_id = %s",
                (achado,),
            ).fetchone()
            if p is None:
                return None
            categorias = con.execute(
                # suspenso que a pessoa tirou do perfil não é listado nem conta para o nível
                "select categoria_id from public.profissional_categorias pc "
                "where profissional_id = %s and to_jsonb(pc) ->> 'removida_em' is null "
                "order by criado_em, categoria_id",
                (achado,),
            ).fetchall()
            grupos = (
                con.execute(
                    "select grupo_id from public.profissional_grupos "
                    "where profissional_id = %s order by grupo_id",
                    (achado,),
                ).fetchall()
                if _tem_tabela(con, "profissional_grupos")
                else []
            )
            regioes = con.execute(
                "select cidade_id, bairro from public.profissional_regioes "
                "where profissional_id = %s order by criado_em, id",
                (achado,),
            ).fetchall()
        return PerfilProfissional(
            usuario_id=str(p["usuario_id"]),
            status=p["status"],
            bio=p["bio"],
            categorias=tuple(str(c["categoria_id"]) for c in categorias),
            regioes=tuple(Regiao(str(r["cidade_id"]), r["bairro"]) for r in regioes),
            disponibilidade=tuple(
                JanelaSemanal(int(j["dia_semana"]), j["inicio"], j["fim"])
                for j in p["disponibilidade"] or []
            ),
            portfolio=tuple(
                ItemPortfolio(i.get("titulo", ""), i.get("descricao")) for i in p["portfolio"] or []
            ),
            criado_em=p["criado_em"],
            nivel_verificacao=p["nivel_verificacao"],
            atende_presencial=bool(p["atende_presencial"]),
            atende_remoto=bool(p["atende_remoto"]),
            disponivel_agora=bool(p["disponivel_agora"]),
            conta_recebimento=_conta_do_json(p["conta_recebimento"]),
            fundador=bool(p.get("fundador")),
            fundador_em=p.get("fundador_em"),
            destaque_busca_ate=p.get("destaque_busca_ate"),
            grupos=tuple(str(g["grupo_id"]) for g in grupos),
        )

    def listar_disponiveis_agora(self) -> list[PerfilProfissional]:
        with self._banco.transacao() as con:
            linhas = con.execute(
                "select usuario_id from public.perfis_profissional "
                "where status = 'aprovado' and disponivel_agora = true"
            ).fetchall()
        saida: list[PerfilProfissional] = []
        for l in linhas:  # noqa: E741
            perfil = self.obter(str(l["usuario_id"]))
            if perfil is not None:
                saida.append(perfil)
        return saida

    def listar_elegiveis_para_pedido(
        self,
        categoria_id: str,
        cidade_id: str | None,
        *,
        remoto: bool = False,
        excluir_usuario_ids: tuple[str, ...] = (),
        limite: int = 20,
        detalhe: Callable[[str], Any] | None = None,
        nota_minimo_avaliacoes: int = MINIMO_PADRAO,
    ) -> list[str]:
        """Profissionais aprovados e ativos da categoria/cidade (ou remoto), por nota desc."""
        del detalhe  # no Postgres a nota e o status vêm direto do banco
        if limite <= 0:
            return []
        with self._banco.transacao() as con:
            cat_uuid = como_uuid(categoria_id)
            if cat_uuid is None:
                slug = str(categoria_id or "").strip().lower()
                row = con.execute(
                    "select id from public.categorias where lower(slug) = %s "
                    "or lower(replace(nome, ' ', '-')) = %s or lower(nome) = %s limit 1",
                    (slug, slug, slug),
                ).fetchone()
                if row is None:
                    return []
                cat_uuid = str(row["id"])
            onde = [
                "p.status = 'aprovado'",
                "u.status = 'ativo'",
                "exists (select 1 from public.profissional_categorias pc "
                "where pc.profissional_id = p.usuario_id and pc.suspensa_em is null "
                "and pc.categoria_id = %s)",
            ]
            params: list[Any] = [cat_uuid]
            if remoto:
                onde.append("p.atende_remoto = true")
            else:
                cid_uuid = como_uuid(cidade_id) if cidade_id else None
                if cid_uuid is None:
                    return []
                onde.append(
                    "exists (select 1 from public.profissional_regioes r "
                    "where r.profissional_id = p.usuario_id and r.cidade_id = %s)"
                )
                params.append(cid_uuid)
            excluidos = [u for u in map(como_uuid, excluir_usuario_ids) if u]
            if excluidos:
                onde.append("not (p.usuario_id = any(%s::uuid[]))")
                params.append(excluidos)
            ordem = "p.nota_publica"
            if nota_minimo_avaliacoes > MINIMO_PADRAO:  # 12.3: nota oculta não ordena
                ordem = f"case when {_TOTAL_PUBLICADAS} >= %s then p.nota_publica end"
                params.append(nota_minimo_avaliacoes)
            params.append(limite)
            linhas = con.execute(
                "select p.usuario_id from public.perfis_profissional p "  # noqa: S608
                "join public.usuarios u on u.id = p.usuario_id "
                "where " + " and ".join(onde) + " "
                f"order by {ordem} desc nulls last, p.usuario_id asc "
                "limit %s",
                params,
            ).fetchall()
        return [str(l["usuario_id"]) for l in linhas]  # noqa: E741

    @contextmanager
    def sob_trava(self, usuario_id: str) -> Iterator[None]:
        """Trava consultiva até o fim da transação. Semente 219, própria: a 11 é a de
        `medidas.criar`, que a remoção toma DEPOIS desta; com a mesma, haveria impasse."""
        usuario = exigir_uuid(usuario_id, "profissional")
        with self._banco.transacao() as con:
            con.execute("select pg_advisory_xact_lock(hashtextextended(%s, 219))", (usuario,))
            yield

    def salvar(self, perfil: PerfilProfissional) -> None:
        usuario = exigir_uuid(perfil.usuario_id, "profissional")
        disponibilidade = [
            {"dia_semana": j.dia_semana, "inicio": j.inicio, "fim": j.fim}
            for j in perfil.disponibilidade
        ]
        portfolio = [{"titulo": i.titulo, "descricao": i.descricao} for i in perfil.portfolio]
        with self._banco.transacao() as con:
            # Resolve categorias: se não for UUID, busca por slug/nome
            categorias: list[str] = []
            for c in dict.fromkeys(perfil.categorias):
                c_uuid = como_uuid(c)
                if c_uuid:
                    categorias.append(c_uuid)
                else:
                    c_slug = str(c or "").strip().lower()
                    row = con.execute(
                        "select id from public.categorias where lower(slug) = %s "
                        "or lower(replace(nome, ' ', '-')) = %s or lower(nome) = %s limit 1",
                        (c_slug, c_slug, c_slug),
                    ).fetchone()
                    if row:
                        categorias.append(str(row["id"]))
            if not categorias:
                padrao_cat = con.execute(
                    "select id from public.categorias where ativa order by ordem, nome limit 1"
                ).fetchone()
                if padrao_cat:
                    categorias.append(str(padrao_cat["id"]))

            # Status e nível só a equipe muda: o conflito não os toca.
            con.execute(
                "insert into public.perfis_profissional (usuario_id, status, nivel_verificacao, "
                "bio, disponibilidade, portfolio, atende_presencial, atende_remoto, "
                "disponivel_agora, conta_recebimento) "
                "values (%s, %s, %s, %s, %s, %s, %s, %s, %s, %s) "
                "on conflict (usuario_id) do update set bio = excluded.bio, "
                "disponibilidade = excluded.disponibilidade, portfolio = excluded.portfolio, "
                "atende_presencial = excluded.atende_presencial, "
                "atende_remoto = excluded.atende_remoto, "
                "disponivel_agora = excluded.disponivel_agora, "
                "conta_recebimento = excluded.conta_recebimento",
                (usuario, perfil.status, perfil.nivel_verificacao, perfil.bio,
                 Jsonb(para_json(disponibilidade)), Jsonb(para_json(portfolio)),
                 perfil.atende_presencial, perfil.atende_remoto,
                 perfil.disponivel_agora, _conta_para_json(perfil.conta_recebimento)),
            )  # fmt: skip
            # Vínculo suspenso ou bloqueado não é apagado: senão, tirar e remarcar a
            # categoria o recriaria limpo.
            con.execute(
                "delete from public.profissional_categorias where profissional_id = %s "
                "and suspensa_em is null and not (categoria_id = any(%s::uuid[]))",
                (usuario, categorias),
            )
            for categoria in categorias:
                con.execute(
                    "insert into public.profissional_categorias (profissional_id, categoria_id) "
                    "values (%s, %s) on conflict do nothing",
                    (usuario, categoria),
                )
            if self._tem_coluna(con, "removida_em", "profissional_categorias"):
                con.execute(  # o que sobrou fora da lista está suspenso: fica só a suspensão
                    "update public.profissional_categorias set removida_em = "
                    "case when categoria_id = any(%s::uuid[]) then null "
                    "else coalesce(removida_em, now()) end where profissional_id = %s",
                    (categorias, usuario),
                )
            if _tem_tabela(con, "profissional_grupos"):
                con.execute(
                    "delete from public.profissional_grupos where profissional_id = %s",
                    (usuario,),
                )
                for grupo in dict.fromkeys(perfil.grupos):
                    con.execute(
                        "insert into public.profissional_grupos (profissional_id, grupo_id) "
                        "values (%s, %s)",
                        (usuario, exigir_uuid(grupo, "categoria")),
                    )
                if perfil.grupos:  # remarcou: o bloqueado só por nível sai se já tiver o nível
                    liberar_bloqueios_por_nivel(con, profissional_id=usuario)
            con.execute(
                "delete from public.profissional_regioes where profissional_id = %s", (usuario,)
            )
            for r in dict.fromkeys(perfil.regioes):
                r_cidade_uuid = como_uuid(r.cidade_id)
                if not r_cidade_uuid:
                    r_slug = str(r.cidade_id or "").strip().lower()
                    cid_row = con.execute(
                        "select id from public.cidades where lower(replace(nome, ' ', '-')) = %s "
                        "or lower(nome) = %s limit 1",
                        (r_slug, r_slug),
                    ).fetchone()
                    if cid_row:
                        r_cidade_uuid = str(cid_row["id"])
                    else:
                        cid_padrao = con.execute(
                            "select id from public.cidades where ativa order by nome limit 1"
                        ).fetchone()
                        r_cidade_uuid = (
                            str(cid_padrao["id"])
                            if cid_padrao
                            else exigir_uuid(r.cidade_id, "cidade")
                        )
                con.execute(
                    "insert into public.profissional_regioes (profissional_id, cidade_id, bairro) "
                    "values (%s, %s, %s) on conflict do nothing",
                    (usuario, r_cidade_uuid, r.bairro),
                )

    def _bio_visivel(self, coluna: str) -> str:
        """21.9: a biografia removida não faz o perfil aparecer."""
        with self._banco.transacao() as con:
            linha = con.execute(
                "select to_regclass('public.medidas_conta') is not null as tem"
            ).fetchone()
        if not (linha and linha.get("tem")):
            return coluna
        return (
            "(case when exists (select 1 from public.medidas_conta mb "  # noqa: S608
            "where mb.usuario_id = p.usuario_id and mb.tipo = 'remocao_conteudo' "
            "and mb.revertida_em is null and mb.conteudo_tipo = 'bio' "
            f"and mb.conteudo_id = {ID_DA_BIO_SQL}) then '' else {coluna} end)"
        )

    def _sem_textos_removidos(self) -> str:
        """21.9: texto removido não faz o perfil aparecer. Sem a tabela, nada foi removido."""
        with self._banco.transacao() as con:
            linha = con.execute(
                "select to_regclass('public.medidas_conta') is not null as tem"
            ).fetchone()
        if not (linha and linha.get("tem")):
            return ""
        return (
            " and not exists (select 1 from public.medidas_conta m "  # noqa: S608
            "where m.usuario_id = p.usuario_id and m.tipo = 'remocao_conteudo' "
            "and m.revertida_em is null and m.conteudo_tipo = 'portfolio_texto' "
            "and m.conteudo_id = " + ID_DO_ITEM_SQL + ")"
        )

    def buscar(
        self, filtro: FiltroBusca, detalhe: Callable[[str], Any] | None = None
    ) -> tuple[list[ResultadoBusca], int]:
        onde = ["p.status = 'aprovado'", "u.status = 'ativo'"]
        params: list[Any] = []
        if filtro.excluir_usuario_id:
            excluir_uuid = como_uuid(filtro.excluir_usuario_id)
            if excluir_uuid is not None:
                onde.append("p.usuario_id <> %s")
                params.append(excluir_uuid)
        if filtro.excluir_usuario_ids:
            bloqueados_uuids = [u for u in map(como_uuid, filtro.excluir_usuario_ids) if u]
            if bloqueados_uuids:
                onde.append("not (p.usuario_id = any(%s::uuid[]))")
                params.append(bloqueados_uuids)
        if filtro.categoria_ids is not None:
            ids = [i for i in map(como_uuid, filtro.categoria_ids) if i]
            onde.append(
                "exists (select 1 from public.profissional_categorias pc "
                "where pc.profissional_id = p.usuario_id and pc.suspensa_em is null "
                "and pc.categoria_id = any(%s::uuid[]))"
            )
            params.append(ids)
        if filtro.atende_remoto is not None:
            onde.append("p.atende_remoto = %s")
            params.append(filtro.atende_remoto)
        if filtro.disponivel_agora:
            onde.append("p.disponivel_agora = true")
        tokens = palavras_uteis(normalizar_busca(filtro.texto or ""))
        coluna_bio = "coalesce(p.bio, '')"
        if tokens and filtro.itens_removidos:
            coluna_bio = self._bio_visivel(coluna_bio)
        sem_bio = _sem_acento_sql(coluna_bio)
        sem_cat_nome = _sem_acento_sql("cat.nome")
        sem_cat_slug = _sem_acento_sql("cat.slug")
        sem_item_titulo = _sem_acento_sql("coalesce(item->>'titulo', '')")
        sem_item_desc = _sem_acento_sql("coalesce(item->>'descricao', '')")
        sem_bairro_co = _sem_acento_sql("coalesce(r.bairro, '')")
        sem_nome_pub = _sem_acento_sql(_NOME_PUBLICO_SQL)
        sem_bairro = _sem_acento_sql("r.bairro")
        sel_regiao, params_regiao = "0", []
        if filtro.cidade_id is not None or filtro.bairro is not None:
            cidade = como_uuid(filtro.cidade_id) if filtro.cidade_id else None
            if filtro.cidade_id is not None and cidade is None:
                return [], 0
            bairro_norm = normalizar_busca(filtro.bairro or "") or None
            clausula_regiao = (
                "exists (select 1 from public.profissional_regioes r "  # noqa: S608
                "where r.profissional_id = p.usuario_id "
                "and (%s::uuid is null or r.cidade_id = %s::uuid) "
                "and (%s::text is null or r.bairro is null or btrim("
                + sem_bairro
                + ") = %s::text))"
            )
            # Quem não tem região cadastrada não é excluído, só fica atrás de quem atende.
            onde.append(
                "(" + clausula_regiao + " or not exists (select 1 from "  # noqa: S608
                "public.profissional_regioes sr where sr.profissional_id = p.usuario_id))"
            )
            params += [cidade, cidade, bairro_norm, bairro_norm]
            sel_regiao = "case when " + clausula_regiao + " then 0 else 1 end"
            params_regiao = [cidade, cidade, bairro_norm, bairro_norm]
        sem_cid_nome = _sem_acento_sql("cid.nome")
        # a rota pede com `itens_removidos`; aqui o filtro é em SQL, sem chamar a função
        sem_removidos = self._sem_textos_removidos() if tokens and filtro.itens_removidos else ""
        extras: list[str] = []  # catálogo em 3 níveis: nome da categoria (grupo) e do item
        if tokens:
            do_servico = (
                "exists (select 1 from public.profissional_categorias pc "
                "join public.categorias cat on cat.id = pc.categoria_id and cat.ativa "
                "{juncao} where pc.profissional_id = p.usuario_id and pc.suspensa_em is null "
                "and {ativo} and {nome} like %s)"
            )
            with self._banco.transacao() as con:
                if _tem_grupos(con):
                    extras.append(
                        do_servico.format(
                            juncao="join public.categoria_grupos g on g.id = cat.grupo_id",
                            ativo=_ATIVO.format(t="g"),
                            nome=_sem_acento_sql("g.nome"),
                        )
                    )
                if _tem_tabela(con, "categoria_itens"):
                    extras.append(
                        do_servico.format(
                            juncao="join public.categoria_itens i on i.categoria_id = cat.id",
                            ativo=_ATIVO.format(t="i"),
                            nome=_sem_acento_sql("i.nome"),
                        )
                    )
        for tok in tokens:
            like = f"%{tok}%"
            clausula_tok = (
                "("  # noqa: S608
                + sem_nome_pub
                + " like %s or "
                + sem_bio
                + " like %s "
                + "or exists (select 1 from public.profissional_categorias pc "
                "join public.categorias cat on cat.id = pc.categoria_id and cat.ativa "
                "where pc.profissional_id = p.usuario_id and pc.suspensa_em is null "
                "and (" + sem_cat_nome + " like %s or " + sem_cat_slug + " like %s)) "
                "or exists (select 1 from jsonb_array_elements("
                "coalesce(p.portfolio, '[]'::jsonb)) item "
                "where ("
                + sem_item_titulo
                + " like %s or "
                + sem_item_desc
                + " like %s)"
                + sem_removidos
                + ") "
                "or exists (select 1 from public.profissional_regioes r "
                "join public.cidades cid on cid.id = r.cidade_id and cid.ativa "
                "where r.profissional_id = p.usuario_id "
                "and ("
                + sem_cid_nome
                + " like %s or "
                + sem_bairro_co
                + " like %s))"
                + "".join(f" or {e}" for e in extras)
                + ")"
            )
            onde.append(clausula_tok)
            params += [like] * (8 + len(extras))
        if filtro.nota_minima is not None:
            onde.append("p.nota_publica is not null and p.nota_publica >= %s")
            params.append(filtro.nota_minima)
            if filtro.nota_minimo_avaliacoes > MINIMO_PADRAO:  # 12.3: nota oculta não filtra
                onde.append(f"{_TOTAL_PUBLICADAS} >= %s")
                params.append(filtro.nota_minimo_avaliacoes)
        if filtro.atende_hoje:
            onde.append(
                "exists (select 1 from jsonb_array_elements(coalesce(p.disponibilidade, "
                "'[]'::jsonb)) j where (j->>'dia_semana')::int = %s)"
            )
            params.append(dia_semana_hoje())
        base = (
            "from public.perfis_profissional p join public.usuarios u on u.id = p.usuario_id "
            "where " + " and ".join(onde)
        )
        ordem_params: list[Any] = []
        ordem_desempate: list[str] = []
        bairro_ord = normalizar_busca(filtro.bairro or "")
        if bairro_ord:
            sql_ordem_bairro = (
                "case when exists (select 1 from public.profissional_regioes r "  # noqa: S608
                "where r.profissional_id = p.usuario_id "
                "and r.bairro is not null and btrim(" + sem_bairro + ") = %s) "
                "then 0 else 1 end"
            )
            ordem_desempate.append(sql_ordem_bairro)
            ordem_params.append(bairro_ord)
        # Fase 1: só o que o ranking precisa, para TODOS os que casam com os filtros. A nota
        # composta é calculada em Python (`profissional/ranking.py`): uma única fonte da regra.
        # Os parâmetros do SELECT (ordem_params) vêm antes dos do WHERE.
        sel_bairro = ordem_desempate[0] if ordem_desempate else "1"
        with self._banco.transacao() as con:
            candidatos = con.execute(
                "select p.usuario_id, p.nota_publica, p.servicos_concluidos, "  # noqa: S608
                "p.nivel_verificacao, p.disponivel_agora, u.nome, "
                "nullif(to_jsonb(p) ->> 'destaque_busca_ate', '')::timestamptz "
                "as destaque_busca_ate, "
                "coalesce((select array_agg(pc.categoria_id::text) "
                "from public.profissional_categorias pc where pc.profissional_id = p.usuario_id "
                "and pc.suspensa_em is null), '{}') as categorias, "
                f"{_TOTAL_PUBLICADAS} as n_avaliacoes, "
                "case when btrim(coalesce(p.bio, '')) <> '' then 0 else 1 end as sem_bio, "
                f"{sel_regiao} as sem_regiao, {sel_bairro} as ordem_bairro "
                f"{base}",
                [*params_regiao, *ordem_params, *params],
            ).fetchall()
        peso_nivel = {"verificado_plus": 0, "verificado": 1}
        ordenados: list[tuple[tuple[Any, ...], str]] = []
        destacados: set[str] = set()
        agora = filtro.agora or datetime.now(UTC)
        for c in candidatos:
            nota = nota_visivel(
                float(c["nota_publica"]) if c["nota_publica"] is not None else None,
                int(c["n_avaliacoes"]),
                filtro.nota_minimo_avaliacoes,
            )
            concluidos = int(c["servicos_concluidos"])
            nota_composta = pontuacao(
                nota=nota,
                avaliacoes=int(c["n_avaliacoes"]),
                concluidos=concluidos,
                nivel_verificacao=c["nivel_verificacao"],
                disponivel_agora=bool(c["disponivel_agora"]),
                cfg=filtro.ranking,
            )
            uid = str(c["usuario_id"])
            nome_pub = normalizar_busca(nome_publico_busca(c["nome"]))
            relevancia = faixa(
                tokens,
                nome_pub,
                c["categorias"],
                filtro.categorias_diretas,
                filtro.categorias_proximas,
            )
            sem_regiao = int(c["sem_regiao"])
            ate = c["destaque_busca_ate"]
            if ate is not None and ate > agora and relevancia < FAIXA_RESTO and not sem_regiao:
                destacados.add(uid)
            chave = (
                relevancia,
                sem_regiao,
                uid not in destacados,
                not nome_casa(tokens, nome_pub),
                -nota_composta,
                -concluidos,
                int(c["ordem_bairro"]),
                peso_nivel.get(c["nivel_verificacao"], 2),
                int(c["sem_bio"]),
                uid,
            )
            ordenados.append((chave, uid))
        ordenados.sort(key=lambda par: par[0])
        total = len(ordenados)
        pagina = [
            uid for _, uid in ordenados[filtro.deslocamento : filtro.deslocamento + filtro.limite]
        ]
        if not pagina:
            return [], total
        # Fase 2: os detalhes só de quem aparece nesta página.
        cidade_label = "case when c.uf <> '' then c.nome || '/' || c.uf else c.nome end"
        with self._banco.transacao() as con:
            linhas = con.execute(
                "select p.usuario_id, u.nome, p.bio, p.nivel_verificacao, p.nota_publica, "  # noqa: S608
                "p.servicos_concluidos, p.atende_remoto, p.disponivel_agora, "
                "coalesce((to_jsonb(p) ->> 'fundador')::boolean, false) as fundador, "
                f"{_TOTAL_PUBLICADAS} as n_avaliacoes, "
                "coalesce((select array_agg(pc.categoria_id::text "
                "order by pc.categoria_id) from public.profissional_categorias pc "
                "where pc.profissional_id = p.usuario_id and pc.suspensa_em is null), '{}') "
                "as categorias, "
                f"coalesce((select array_agg(distinct {cidade_label} order by {cidade_label}) "
                "from public.profissional_regioes r "
                "join public.cidades c on c.id = r.cidade_id and c.ativa "
                "where r.profissional_id = p.usuario_id), '{}') as cidades, "
                "coalesce((select array_agg(distinct btrim(r.bairro) order by btrim(r.bairro)) "
                "from public.profissional_regioes r "
                "where r.profissional_id = p.usuario_id and r.bairro is not null "
                "and btrim(r.bairro) <> ''), '{}') as bairros "
                "from public.perfis_profissional p join public.usuarios u on u.id = p.usuario_id "
                "where p.usuario_id = any(%s::uuid[])",
                [pagina],
            ).fetchall()
        por_id = {str(linha["usuario_id"]): linha for linha in linhas}
        return [
            ResultadoBusca(
                uid,
                por_id[uid]["nome"],
                por_id[uid]["bio"],
                por_id[uid]["nivel_verificacao"],
                nota_visivel(
                    float(por_id[uid]["nota_publica"])
                    if por_id[uid]["nota_publica"] is not None
                    else None,
                    int(por_id[uid]["n_avaliacoes"]),
                    filtro.nota_minimo_avaliacoes,
                ),
                int(por_id[uid]["servicos_concluidos"]),
                tuple(por_id[uid]["categorias"]),
                cidades=tuple(por_id[uid]["cidades"]),
                bairros=tuple(por_id[uid]["bairros"]),
                atende_remoto=bool(por_id[uid]["atende_remoto"]),
                disponivel_agora=bool(por_id[uid]["disponivel_agora"]),
                fundador=bool(por_id[uid].get("fundador")),
                destaque_indicacao=uid in destacados,
                avaliacoes_total=int(por_id[uid]["n_avaliacoes"]),
            )
            for uid in pagina
            if uid in por_id
        ], total

    @staticmethod
    def _tem_coluna(con: Any, coluna: str, tabela: str = "perfis_profissional") -> bool:
        return bool(
            con.execute(
                "select exists (select 1 from information_schema.columns "
                "where table_schema = 'public' and table_name = %s "
                "and column_name = %s) as tem",
                (tabela, coluna),
            ).fetchone()["tem"]
        )

    @staticmethod
    def _tem_tabela_destaques(con: Any) -> bool:
        return bool(
            con.execute(
                "select to_regclass('public.destaques_indicacao_profissional') is not null as tem"
            ).fetchone()["tem"]
        )

    def resumo_fundadores(self, limite: int = 50) -> tuple[int, int]:
        with self._banco.transacao() as con:
            if not self._tem_coluna(con, "fundador"):
                return 0, limite
            linha = con.execute(
                "select count(*) as total from public.perfis_profissional where fundador = true"
            ).fetchone()
        return int(linha["total"]), limite

    def definir_fundador(
        self, usuario_id: str, fundador: bool, agora: datetime, *, limite: int = 50
    ) -> PerfilProfissional:
        achado = como_uuid(usuario_id)
        if achado is None:
            raise LookupError("Profissional não encontrado.")
        with self._banco.transacao() as con:
            if not self._tem_coluna(con, "fundador"):
                raise TabelaIndisponivelErro(
                    "Coluna de Selo Fundador ainda não existe neste ambiente."
                )
            con.execute("select pg_advisory_xact_lock(hashtext('fundadores_limite'))")
            atual = con.execute(
                "select fundador from public.perfis_profissional where usuario_id = %s for update",
                (achado,),
            ).fetchone()
            if atual is None:
                raise LookupError("Profissional não encontrado.")
            if fundador and not bool(atual["fundador"]):
                outros = con.execute(
                    "select count(*) as total from public.perfis_profissional "
                    "where fundador = true and usuario_id <> %s",
                    (achado,),
                ).fetchone()["total"]
                if int(outros) >= limite:
                    raise LimiteFundadoresErro(f"Limite de {limite} fundadores atingido.")
            con.execute(
                # Conceder de novo preserva a data original; retirar o selo limpa.
                "update public.perfis_profissional set fundador = %s, "
                "fundador_em = case when %s then coalesce(fundador_em, %s) end "
                "where usuario_id = %s",
                (fundador, fundador, agora, achado),
            )
        perfil = self.obter(usuario_id)
        if perfil is None:
            raise LookupError("Profissional não encontrado.")
        return perfil

    def conceder_destaque_indicacao(
        self,
        indicador_usuario_id: str,
        indicado_usuario_id: str,
        agora: datetime,
        *,
        dias: int = 7,
        maximo_dias: int = DESTAQUE_MAXIMO_DIAS,
    ) -> datetime | None:
        ind_a = como_uuid(indicador_usuario_id)
        ind_b = como_uuid(indicado_usuario_id)
        if ind_a is None or ind_b is None:
            return None
        with self._banco.transacao() as con:
            if not self._tem_tabela_destaques(con) or not self._tem_coluna(
                con, "destaque_busca_ate"
            ):
                return None
            atual = con.execute(
                "select destaque_busca_ate from public.perfis_profissional "
                "where usuario_id = %s for update",
                (ind_a,),
            ).fetchone()
            if atual is None:
                return None
            prev = atual["destaque_busca_ate"]
            base_dt = prev if prev is not None and prev > agora else agora
            novo_ate = min(base_dt + timedelta(days=dias), agora + timedelta(days=maximo_dias))
            inserido = con.execute(
                "insert into public.destaques_indicacao_profissional "
                "(indicador_usuario_id, indicado_usuario_id, dias, concedido_em, destaque_ate) "
                "values (%s, %s, %s, %s, %s) "
                "on conflict (indicado_usuario_id) do nothing returning id",
                (ind_a, ind_b, dias, agora, novo_ate),
            ).fetchone()
            if inserido is None:
                return None
            con.execute(
                "update public.perfis_profissional set destaque_busca_ate = %s "
                "where usuario_id = %s",
                (novo_ate, ind_a),
            )
            return novo_ate
