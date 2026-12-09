# ruff: noqa: S608
# Só fragmentos estáticos do código entram nas f-strings de SQL; todo valor vem por parâmetro.
"""Repositórios administrativos no Postgres (Supabase). Só o `service_role` do backend chega aqui.

Regras de ouro: nenhum `select *`; dados pessoais só saem por `dados_pessoais` (com motivo e
auditoria na MESMA transação); toda mudança grava a auditoria junto; versão de configuração
aprovada é imutável (o banco também garante).
"""

from __future__ import annotations

from collections.abc import Sequence
from datetime import datetime
from typing import Any

import psycopg

from trato.api.admin import config_regras as regras
from trato.api.admin.contexto import AdminContexto
from trato.api.admin.papeis import PapelEquipe
from trato.api.admin.repositorios import (
    CategoriaDoProfissional,
    ComplementoUsuarioAdmin,
    DadosPessoaisAdmin,
    DefinicaoConfig,
    DiagnosticoAdmin,
    DocumentoAdmin,
    EntradaAuditoria,
    EnvioAnteriorAdmin,
    EventoUsuarioAdmin,
    FiltroAuditoria,
    ItemDiagnostico,
    MembroEquipe,
    ParametroConfig,
    PedidoResumoAdmin,
    ResponsavelDisputa,
    UsuarioAdmin,
    VerificacaoAdmin,
    VersaoConfig,
)
from trato.persistencia.auditoria import registrar_na_transacao
from trato.persistencia.bloqueio_nivel import liberar_bloqueios_por_nivel
from trato.persistencia.comum import como_uuid, exigir_uuid
from trato.persistencia.conexao import Banco
from trato.persistencia.erros import ErroPersistencia, NaoEncontrado, RegraDoBanco, texto_seguro

# Nomes do domínio (API) <-> nomes do banco para o estado do pedido.
_ESTADO_PARA_BANCO = {"pago_e_retido": "pago_retido"}
_ESTADO_DO_BANCO = {v: k for k, v in _ESTADO_PARA_BANCO.items()}


def _txt(valor: object) -> str | None:
    return None if valor is None else str(valor)


def _like(termo: str) -> str:
    escapado = termo.replace("\\", "\\\\").replace("%", "\\%").replace("_", "\\_")
    return f"%{escapado}%"


def _auditar(con: psycopg.Connection[Any], ator_id: str, acao: str, **campos: Any) -> None:
    registrar_na_transacao(con, ator_id=ator_id, ator_tipo="equipe", acao=acao, **campos)


class EquipePostgres:
    def __init__(self, banco: Banco) -> None:
        self._banco = banco

    def obter(self, usuario_id: str) -> MembroEquipe | None:
        achado = como_uuid(usuario_id)
        if achado is None:
            return None
        with self._banco.transacao() as con:
            linha = con.execute(
                "select e.papel, e.ativo, e.revogado_em, e.alcada_centavos, a.teto_centavos "
                "from public.equipe e left join public.papeis_alcada a on a.papel = e.papel "
                "where e.usuario_id = %s",
                (achado,),
            ).fetchone()
        if linha is None:
            return None
        alcada = None if linha["alcada_centavos"] is None else int(linha["alcada_centavos"])
        # A alçada de cada pessoa nunca passa do teto do papel (RP-02).
        if alcada is not None and linha["teto_centavos"] is not None:
            alcada = min(alcada, int(linha["teto_centavos"]))
        return MembroEquipe(
            achado,
            PapelEquipe(linha["papel"]),
            bool(linha["ativo"]),
            linha["revogado_em"],
            alcada,
        )


class AuditoriaAdminPostgres:
    def __init__(self, banco: Banco) -> None:
        self._banco = banco

    def registrar(
        self,
        *,
        ator_id: str,
        acao: str,
        entidade: str | None = None,
        entidade_id: str | None = None,
        antes: Any = None,
        depois: Any = None,
        motivo: str | None = None,
    ) -> int:
        with self._banco.transacao() as con:
            return registrar_na_transacao(
                con,
                ator_id=ator_id,
                ator_tipo="equipe",
                acao=acao,
                entidade=entidade,
                entidade_id=entidade_id,
                antes=antes,
                depois=depois,
                motivo=motivo,
            )

    def listar(
        self, filtro: FiltroAuditoria, limite: int, deslocamento: int
    ) -> tuple[Sequence[EntradaAuditoria], int]:
        ator = como_uuid(filtro.ator_id) if filtro.ator_id else None
        entidade_id = como_uuid(filtro.entidade_id) if filtro.entidade_id else None
        if (filtro.ator_id and ator is None) or (filtro.entidade_id and entidade_id is None):
            return (), 0  # id que não é uuid não casa com nada
        onde = (
            "(%(acao)s::text is null or acao like %(acao_like)s escape '\\') "
            "and (%(ator)s::uuid is null or ator_id = %(ator)s::uuid) "
            "and (%(ator_busca)s::text is null or ator_id in "
            "     (select id from public.usuarios where nome ilike %(ator_like)s escape '')) "
            "and (%(entidade)s::text is null or entidade = %(entidade)s) "
            "and (%(entidade_id)s::uuid is null or entidade_id = %(entidade_id)s::uuid) "
            "and (%(desde)s::timestamptz is null or ocorrida_em >= %(desde)s::timestamptz) "
            "and (%(ate)s::timestamptz is null or ocorrida_em <= %(ate)s::timestamptz)"
        )
        params = {
            "acao": filtro.acao,
            "acao_like": (_like(filtro.acao)[1:-1] + "%" if filtro.acao else None),
            "ator": ator,
            "ator_busca": filtro.ator_busca,
            "ator_like": _like(filtro.ator_busca) if filtro.ator_busca else None,
            "entidade": filtro.entidade,
            "entidade_id": entidade_id,
            "desde": filtro.desde,
            "ate": filtro.ate,
            "limite": limite,
            "deslocamento": deslocamento,
        }
        with self._banco.transacao() as con:
            total = con.execute(
                f"select count(*) as n from public.auditoria where {onde}", params
            ).fetchone()["n"]
            linhas = con.execute(
                "select id, ocorrida_em, ator_id, ator_tipo, acao, entidade, entidade_id, "
                "motivo, antes, depois from public.auditoria "
                f"where {onde} order by id desc limit %(limite)s offset %(deslocamento)s",
                params,
            ).fetchall()
            atores, entidades = _nomes_da_auditoria(con, linhas)
        return (
            tuple(
                EntradaAuditoria(
                    l["id"],
                    l["ocorrida_em"],
                    _txt(l["ator_id"]),
                    l["ator_tipo"],
                    l["acao"],
                    l["entidade"],
                    _txt(l["entidade_id"]),
                    l["motivo"],
                    l["antes"],
                    l["depois"],
                    atores.get(_txt(l["ator_id"]) or ""),
                    entidades.get((l["entidade"], _txt(l["entidade_id"]))),
                )  # fmt: skip
                for l in linhas  # noqa: E741
            ),
            int(total),
        )

    def verificar_cadeia(self) -> int | None:
        with self._banco.transacao() as con:
            return con.execute(
                "select public.verificar_cadeia_auditoria() as primeira_falha"
            ).fetchone()["primeira_falha"]


# entidade da auditoria -> consulta que devolve (id, nome legível) dos ids pedidos.
_NOMES_DE_ENTIDADE = {
    "usuarios": "select id, nome from public.usuarios where id = any(%s)",
    "perfis_profissional": "select id, nome from public.usuarios where id = any(%s)",
    "equipe": "select id, nome from public.usuarios where id = any(%s)",
    "usuarios_privados": "select id, nome from public.usuarios where id = any(%s)",
    "categorias": "select id, nome from public.categorias where id = any(%s)",
    "cidades": "select id, nome || ' - ' || uf as nome from public.cidades where id = any(%s)",
    "cupons": "select id, codigo as nome from public.cupons where id = any(%s)",
    "pedidos": "select id, 'PED-' || numero || ' · ' || titulo as nome "
    "from public.pedidos where id = any(%s)",
    "verificacoes": "select v.id, u.nome from public.verificacoes v "
    "join public.usuarios u on u.id = v.profissional_id where v.id = any(%s)",
    "campanhas_notificacao": "select id, titulo as nome from public.campanhas_notificacao "
    "where id = any(%s)",
    "config_versoes": "select id, 'Versão ' || numero as nome from public.config_versoes "
    "where id = any(%s)",
}


def _nomes_da_auditoria(
    con: Any, linhas: Sequence[dict[str, Any]]
) -> tuple[dict[str, str], dict[tuple[str | None, str | None], str]]:
    """(nome de cada ator, nome de cada entidade) da página. Sem nome, a tela usa o código."""
    atores_ids = list({l["ator_id"] for l in linhas if l["ator_id"]})  # noqa: E741
    atores: dict[str, str] = {}
    if atores_ids:
        atores = {
            str(r["id"]): r["nome"]
            for r in con.execute(
                "select id, nome from public.usuarios where id = any(%s)", (atores_ids,)
            ).fetchall()
        }
    entidades: dict[tuple[str | None, str | None], str] = {}
    por_tipo: dict[str, list[Any]] = {}
    for l in linhas:  # noqa: E741
        if l["entidade"] in _NOMES_DE_ENTIDADE and l["entidade_id"]:
            por_tipo.setdefault(l["entidade"], []).append(l["entidade_id"])
    for tipo, ids in por_tipo.items():
        for r in con.execute(_NOMES_DE_ENTIDADE[tipo], (list(set(ids)),)).fetchall():
            entidades[(tipo, str(r["id"]))] = r["nome"]
    return atores, entidades


def _mascarar_cpf(cpf: str | None) -> str | None:
    if not cpf:
        return None
    digitos = "".join(c for c in cpf if c.isdigit())
    return "***.***.***-" + digitos[-2:] if len(digitos) >= 2 else "***"


class VerificacoesAdminPostgres:
    def __init__(self, banco: Banco) -> None:
        self._banco = banco

    # O id curto mostrado no painel (PRO-XXXX) sai dos 4 primeiros dígitos do id do profissional.
    _SELECT = (
        "select v.id, v.profissional_id, u.nome, v.nivel_solicitado, v.status, "
        "v.enviada_em, v.decidida_em, v.motivo_recusa, p.cpf, v.analista_id, "
        "a.nome as analista_nome "
        "from public.verificacoes v join public.usuarios u on u.id = v.profissional_id "
        "left join public.usuarios_privados p on p.usuario_id = v.profissional_id "
        "left join public.usuarios a on a.id = v.analista_id "
    )
    _ONDE = (
        "where v.status = any(%(status)s) "
        "and (%(termo)s::text is null or u.nome ilike %(like)s escape '\\' "
        "     or ('PRO-' || upper(left(replace(v.profissional_id::text, '-', ''), 4))) "
        "        ilike %(like)s escape '\\') "
    )

    def listar(
        self,
        status: Sequence[str],
        limite: int,
        deslocamento: int,
        busca: str | None = None,
    ) -> tuple[Sequence[VerificacaoAdmin], int]:
        termo = (busca or "").strip() or None
        params = {
            "status": list(status),
            "termo": termo,
            "like": _like(termo) if termo else None,
            "limite": limite,
            "deslocamento": deslocamento,
        }
        with self._banco.transacao() as con:
            total = con.execute(
                "select count(*) as n from public.verificacoes v "
                "join public.usuarios u on u.id = v.profissional_id " + self._ONDE,
                params,
            ).fetchone()["n"]
            linhas = con.execute(
                self._SELECT + self._ONDE + "order by v.enviada_em, v.id "
                "limit %(limite)s offset %(deslocamento)s",
                params,
            ).fetchall()
            complementos = self._complementos(con, linhas)
        return (
            tuple(
                self._de_linha(
                    l, cpf_mascarado=_mascarar_cpf(l["cpf"]), **complementos[str(l["id"])]
                )  # noqa: E741
                for l in linhas  # noqa: E741
            ),
            int(total),
        )

    @staticmethod
    def _complementos(con: Any, linhas: Sequence[dict[str, Any]]) -> dict[str, dict[str, Any]]:
        """Documentos, categorias, cidade e envios anteriores de várias verificações de uma vez."""
        if not linhas:
            return {}
        v_ids = [l["id"] for l in linhas]  # noqa: E741
        p_ids = list({l["profissional_id"] for l in linhas})  # noqa: E741
        docs = con.execute(
            "select verificacao_id, id, tipo, validade_em from public.verificacao_documentos "
            "where verificacao_id = any(%s) order by criado_em, id",
            (v_ids,),
        ).fetchall()
        cats = con.execute(
            "select pc.profissional_id, c.nome from public.profissional_categorias pc "
            "join public.categorias c on c.id = pc.categoria_id "
            "where pc.profissional_id = any(%s) order by c.nome",
            (p_ids,),
        ).fetchall()
        cidades = con.execute(
            "select r.profissional_id, min(ci.nome || ' - ' || ci.uf) as cidade "
            "from public.profissional_regioes r join public.cidades ci on ci.id = r.cidade_id "
            "where r.profissional_id = any(%s) group by r.profissional_id",
            (p_ids,),
        ).fetchall()
        anteriores = con.execute(
            "select profissional_id, id, enviada_em, status, motivo_recusa "
            "from public.verificacoes where profissional_id = any(%s) order by enviada_em desc",
            (p_ids,),
        ).fetchall()
        saida: dict[str, dict[str, Any]] = {}
        for l in linhas:  # noqa: E741
            pid = l["profissional_id"]
            saida[str(l["id"])] = {
                "publico_id": "PRO-" + str(pid).replace("-", "")[:4].upper(),
                "documentos": tuple(
                    DocumentoAdmin(str(d["id"]), d["tipo"], _txt(d["validade_em"]))
                    for d in docs
                    if d["verificacao_id"] == l["id"]
                ),
                "categorias": tuple(c["nome"] for c in cats if c["profissional_id"] == pid),
                "cidade": next((c["cidade"] for c in cidades if c["profissional_id"] == pid), None),
                "envios_anteriores": tuple(
                    EnvioAnteriorAdmin(a["enviada_em"], a["status"], a["motivo_recusa"])
                    for a in anteriores
                    if a["profissional_id"] == pid
                    and a["id"] != l["id"]
                    and a["status"] in ("aprovada", "recusada")
                ),
            }
        return saida

    @staticmethod
    def _de_linha(l: dict[str, Any], **extra: Any) -> VerificacaoAdmin:  # noqa: E741
        return VerificacaoAdmin(
            id=str(l["id"]),
            profissional_id=str(l["profissional_id"]),
            profissional_nome=l["nome"],
            nivel_solicitado=l["nivel_solicitado"],
            status=l["status"],
            enviada_em=l["enviada_em"],
            decidida_em=l["decidida_em"],
            motivo_recusa=l["motivo_recusa"],
            analista_id=None if l.get("analista_id") is None else str(l["analista_id"]),
            analista_nome=l.get("analista_nome"),
            **extra,
        )

    def contar(self) -> dict[str, int]:
        with self._banco.transacao() as con:
            linhas = con.execute(
                "select status, count(*) as n from public.verificacoes group by status"
            ).fetchall()
        saida = dict.fromkeys(("enviada", "em_analise", "aprovada", "recusada"), 0)
        saida.update({l["status"]: int(l["n"]) for l in linhas})  # noqa: E741
        return saida

    def obter(self, verificacao_id: str) -> VerificacaoAdmin | None:
        achado = como_uuid(verificacao_id)
        if achado is None:
            return None
        with self._banco.transacao() as con:
            linha = con.execute(self._SELECT + "where v.id = %s", (achado,)).fetchone()
            if linha is None:
                return None
            complemento = self._complementos(con, [linha])[str(linha["id"])]
        return self._de_linha(linha, cpf_mascarado=_mascarar_cpf(linha["cpf"]), **complemento)

    def caminho_do_documento(self, verificacao_id: str, documento_id: str) -> str | None:
        v, d = como_uuid(verificacao_id), como_uuid(documento_id)
        if v is None or d is None:
            return None
        with self._banco.transacao() as con:
            linha = con.execute(
                "select storage_path from public.verificacao_documentos "
                "where id = %s and verificacao_id = %s",
                (d, v),
            ).fetchone()
        return None if linha is None else str(linha["storage_path"])

    def decidir(self, verificacao_id: str, analista_id: str, aprovar: bool, motivo: str) -> None:
        achado = exigir_uuid(verificacao_id, "id da verificação")
        novo = "aprovada" if aprovar else "recusada"
        with self._banco.transacao() as con:
            linha = con.execute(
                "select v.status, v.profissional_id, v.nivel_solicitado, v.analista_id, "
                "a.nome as analista_nome from public.verificacoes v "
                "left join public.usuarios a on a.id = v.analista_id "
                "where v.id = %s for update of v",
                (achado,),
            ).fetchone()
            if linha is None:
                raise NaoEncontrado("Verificação não encontrada.")
            if linha["status"] not in ("enviada", "em_analise"):
                raise RegraDoBanco("Essa verificação já foi decidida.")
            dono = linha["analista_id"]
            if linha["status"] == "em_analise" and dono is not None and str(dono) != analista_id:
                raise RegraDoBanco(
                    f"{linha['analista_nome'] or 'Outra pessoa'} está analisando este cadastro. "
                    "Assuma a análise antes de decidir."
                )
            con.execute(
                "update public.verificacoes set status = %s, analista_id = %s, "
                "motivo_recusa = %s, decidida_em = now() where id = %s",
                (novo, analista_id, None if aprovar else motivo, achado),
            )
            if aprovar:
                con.execute(
                    "update public.perfis_profissional set status = 'aprovado', "
                    "nivel_verificacao = %s where usuario_id = %s",
                    (linha["nivel_solicitado"], linha["profissional_id"]),
                )
                liberar_bloqueios_por_nivel(con, profissional_id=str(linha["profissional_id"]))
            else:
                con.execute(
                    "update public.perfis_profissional set status = 'recusado' "
                    "where usuario_id = %s and status = 'em_analise'",
                    (linha["profissional_id"],),
                )
            _auditar(
                con,
                analista_id,
                f"verificacao.{novo}",
                entidade="verificacoes",
                entidade_id=achado,
                antes={"status": linha["status"]},
                depois={"status": novo, "nivel": linha["nivel_solicitado"]},
                motivo=motivo,
            )

    def assumir(
        self, verificacao_id: str, analista_id: str, motivo: str, substituir: bool = False
    ) -> None:
        achado = exigir_uuid(verificacao_id, "id da verificação")
        with self._banco.transacao() as con:
            linha = con.execute(
                "select v.status, v.analista_id, a.nome as analista_nome "
                "from public.verificacoes v left join public.usuarios a on a.id = v.analista_id "
                "where v.id = %s for update of v",
                (achado,),
            ).fetchone()
            if linha is None:
                raise NaoEncontrado("Verificação não encontrada.")
            if linha["status"] not in ("enviada", "em_analise"):
                raise RegraDoBanco("Essa verificação já foi decidida.")
            dono = None if linha["analista_id"] is None else str(linha["analista_id"])
            outro = linha["status"] == "em_analise" and dono not in (None, analista_id)
            if outro and not substituir:
                raise RegraDoBanco(
                    f"{linha['analista_nome'] or 'Outra pessoa'} já está analisando este cadastro."
                )
            con.execute(
                "update public.verificacoes set status = 'em_analise', analista_id = %s "
                "where id = %s",
                (analista_id, achado),
            )
            _auditar(
                con,
                analista_id,
                "verificacao.assumida",
                entidade="verificacoes",
                entidade_id=achado,
                antes={"status": linha["status"], "analista_id": dono},
                depois={"status": "em_analise", "analista_id": analista_id},
                motivo=motivo,
            )


class ResponsaveisDisputaPostgres:
    """Quem assumiu a disputa ATIVA de cada pedido (`disputas.responsavel_id`)."""

    _ATIVAS = "('aberta', 'aguardando_profissional', 'em_analise')"

    def __init__(self, banco: Banco) -> None:
        self._banco = banco

    def de_varios(self, pedido_ids: Sequence[str]) -> dict[str, ResponsavelDisputa]:
        validos = [u for u in (como_uuid(p) for p in pedido_ids) if u is not None]
        if not validos:
            return {}
        with self._banco.transacao() as con:
            linhas = con.execute(
                "select d.pedido_id, d.responsavel_id, d.assumida_em, u.nome "
                "from public.disputas d join public.usuarios u on u.id = d.responsavel_id "
                f"where d.pedido_id = any(%s::uuid[]) and d.status in {self._ATIVAS}",
                (validos,),
            ).fetchall()
        return {
            str(l["pedido_id"]): ResponsavelDisputa(  # noqa: E741
                str(l["responsavel_id"]), l["nome"], l["assumida_em"]
            )
            for l in linhas  # noqa: E741
        }

    def assumir(
        self, pedido_id: str, membro_id: str, motivo: str, substituir: bool = False
    ) -> ResponsavelDisputa:
        pid = exigir_uuid(pedido_id, "pedido")
        with self._banco.transacao() as con:
            linha = con.execute(
                "select d.id, d.status, d.responsavel_id, u.nome as responsavel_nome "
                "from public.disputas d left join public.usuarios u on u.id = d.responsavel_id "
                "where d.pedido_id = %s order by d.aberta_em desc limit 1 for update of d",
                (pid,),
            ).fetchone()
            if linha is None:
                raise NaoEncontrado("Este pedido não tem disputa.")
            if linha["status"] not in ("aberta", "aguardando_profissional", "em_analise"):
                raise RegraDoBanco("Essa disputa já foi decidida.")
            dono = None if linha["responsavel_id"] is None else str(linha["responsavel_id"])
            if dono not in (None, membro_id) and not substituir:
                quem = linha["responsavel_nome"] or "Outra pessoa"
                raise RegraDoBanco(f"{quem} já está analisando esta disputa.")
            novo = con.execute(
                "update public.disputas set responsavel_id = %s, assumida_em = now() "
                "where id = %s returning assumida_em",
                (membro_id, linha["id"]),
            ).fetchone()
            nome = con.execute(
                "select nome from public.usuarios where id = %s", (membro_id,)
            ).fetchone()
            _auditar(
                con,
                membro_id,
                "disputa.assumida",
                entidade="pedidos",
                entidade_id=pid,
                antes={"responsavel_id": dono},
                depois={"responsavel_id": membro_id},
                motivo=motivo,
            )
        return ResponsavelDisputa(membro_id, nome["nome"] if nome else None, novo["assumida_em"])


class UsuariosAdminPostgres:
    def __init__(self, banco: Banco) -> None:
        self._banco = banco

    _BASE = (
        "select u.id, u.nome, u.status, u.criado_em, "
        "exists (select 1 from public.equipe e where e.usuario_id = u.id "
        "        and e.ativo and e.revogado_em is null) as eh_equipe, "
        "p.status as status_profissional, p.nivel_verificacao "
        "from public.usuarios u left join public.perfis_profissional p on p.usuario_id = u.id "
    )

    @staticmethod
    def _de_linha(l: dict[str, Any]) -> UsuarioAdmin:  # noqa: E741
        if l["eh_equipe"]:
            tipo = "equipe"
        elif l["status_profissional"] == "aprovado":
            tipo = "profissional"
        else:
            tipo = "cliente"
        return UsuarioAdmin(
            str(l["id"]), l["nome"], l["status"], tipo, l["criado_em"],
            l["nivel_verificacao"], l["status_profissional"],
        )  # fmt: skip

    def buscar(
        self, termo: str | None, status: str | None, limite: int, deslocamento: int
    ) -> tuple[Sequence[UsuarioAdmin], int]:
        onde = (
            "where (%(status)s::text is null or u.status = %(status)s) "
            "and (%(termo)s::text is null or u.nome ilike %(like)s escape '\\' "
            "     or u.id::text = %(termo)s)"
        )
        params = {
            "status": status,
            "termo": termo,
            "like": _like(termo) if termo else None,
            "limite": limite,
            "deslocamento": deslocamento,
        }
        with self._banco.transacao() as con:
            total = con.execute(
                f"select count(*) as n from public.usuarios u {onde}", params
            ).fetchone()["n"]
            linhas = con.execute(
                f"{self._BASE}{onde} order by u.nome, u.id limit %(limite)s "
                "offset %(deslocamento)s",
                params,
            ).fetchall()
        return tuple(self._de_linha(l) for l in linhas), int(total)  # noqa: E741

    def obter(self, usuario_id: str) -> UsuarioAdmin | None:
        achado = como_uuid(usuario_id)
        if achado is None:
            return None
        with self._banco.transacao() as con:
            linha = con.execute(f"{self._BASE}where u.id = %s", (achado,)).fetchone()
        return None if linha is None else self._de_linha(linha)

    def nomes(self, ids: Sequence[str]) -> dict[str, str]:
        validos = [i for i in (como_uuid(x) for x in ids) if i]
        if not validos:
            return {}
        with self._banco.transacao() as con:
            linhas = con.execute(
                "select id, nome from public.usuarios where id = any(%s::uuid[])", (validos,)
            ).fetchall()
        return {str(l["id"]): l["nome"] for l in linhas}  # noqa: E741

    def complementos(self, usuarios: Sequence[UsuarioAdmin]) -> dict[str, ComplementoUsuarioAdmin]:
        ids = [i for i in (como_uuid(u.id) for u in usuarios) if i is not None]
        if not ids:
            return {}
        with self._banco.transacao() as con:
            linhas = con.execute(
                "select u.id, au.email, p.telefone, "
                "(select min(ci.nome) from public.profissional_regioes r "
                " join public.cidades ci on ci.id = r.cidade_id where r.profissional_id = u.id) "
                "as cidade "
                "from public.usuarios u "
                "left join privado.contas_auth(%s) au on au.id = u.id "
                "left join public.usuarios_privados p on p.usuario_id = u.id "
                "where u.id = any(%s)",
                (ids, ids),
            ).fetchall()
        por_id = {str(l["id"]): l for l in linhas}  # noqa: E741
        prefixo = {"profissional": "PRO", "cliente": "CLI", "equipe": "EQP"}
        return {
            u.id: ComplementoUsuarioAdmin(
                publico_id=f"{prefixo.get(u.tipo, 'USR')}-{u.id.replace('-', '')[:4].upper()}",
                email_mascarado=_mascarar_email((por_id.get(u.id) or {}).get("email")),
                telefone_mascarado=_mascarar_telefone((por_id.get(u.id) or {}).get("telefone")),
                cidade=(por_id.get(u.id) or {}).get("cidade"),
            )
            for u in usuarios
        }

    def categorias(self, usuario_id: str) -> Sequence[CategoriaDoProfissional]:
        achado = como_uuid(usuario_id)
        if achado is None:
            return ()
        with self._banco.transacao() as con:
            linhas = con.execute(
                "select c.id, c.nome, pc.suspensa_em is null as no_perfil, c.ativa "
                "from public.profissional_categorias pc "
                "join public.categorias c on c.id = pc.categoria_id "
                "where pc.profissional_id = %s order by c.nome",
                (achado,),
            ).fetchall()
        return tuple(
            CategoriaDoProfissional(str(l["id"]), l["nome"], bool(l["no_perfil"]), bool(l["ativa"]))
            for l in linhas  # noqa: E741
        )

    def historico(self, usuario_id: str, limite: int) -> Sequence[EventoUsuarioAdmin]:
        achado = como_uuid(usuario_id)
        if achado is None:
            return ()
        with self._banco.transacao() as con:
            linhas = con.execute(
                "select a.ocorrida_em, a.acao, a.depois, coalesce(u.nome, 'Sistema') as ator "
                "from public.auditoria a left join public.usuarios u on u.id = a.ator_id "
                "where a.entidade_id = %s or a.depois->>'profissional_id' = %s::text "
                "order by a.ocorrida_em desc limit %s",
                (achado, str(achado), limite),
            ).fetchall()
            concluidos = con.execute(
                "select h.ocorrida_em, p.numero from public.pedido_historico h "
                "join public.pedidos p on p.id = h.pedido_id "
                "join public.contratos c on c.pedido_id = p.id and c.status <> 'cancelado' "
                "where h.para_status = 'concluido' and c.profissional_id = %s "
                "order by h.ocorrida_em desc limit %s",
                (achado, limite),
            ).fetchall()
        eventos = [
            EventoUsuarioAdmin(l["ocorrida_em"], f"{_frase_da_acao(l['acao'])} por {l['ator']}")
            for l in linhas  # noqa: E741
        ]
        eventos += [
            EventoUsuarioAdmin(c["ocorrida_em"], f"Pedido PED-{c['numero']} concluído")
            for c in concluidos
        ]
        eventos.sort(key=lambda e: e.em, reverse=True)
        return tuple(eventos[:limite])

    def diagnosticar(self, usuario_id: str, pedido: str) -> DiagnosticoAdmin | None:
        prof = como_uuid(usuario_id)
        if prof is None:
            return None
        numero = _numero_do_pedido(pedido)
        ref = como_uuid(pedido)
        with self._banco.transacao() as con:
            ped = con.execute(
                "select p.id, p.numero, p.titulo, p.categoria_id, c.nome as categoria, c.ativa "
                "from public.pedidos p join public.categorias c on c.id = p.categoria_id "
                "where (%s::bigint is not null and p.numero = %s::bigint) "
                "   or (%s::uuid is not null and p.id = %s::uuid)",
                (numero, numero, ref, ref),
            ).fetchone()
            if ped is None:
                return None
            cadastro = con.execute(
                "select suspensa_em from public.profissional_categorias "
                "where profissional_id = %s and categoria_id = %s",
                (prof, ped["categoria_id"]),
            ).fetchone()
            perfil = con.execute(
                "select p.status, v.decidida_em from public.perfis_profissional p "
                "left join lateral (select decidida_em from public.verificacoes "
                "   where profissional_id = p.usuario_id and status = 'aprovada' "
                "   order by decidida_em desc limit 1) v on true "
                "where p.usuario_id = %s",
                (prof,),
            ).fetchone()
            conta = con.execute(
                "select status from public.usuarios where id = %s", (prof,)
            ).fetchone()
        nome = ped["categoria"]
        itens: list[ItemDiagnostico] = []
        if cadastro is None:
            itens.append(ItemDiagnostico(
                False, "Não tem a categoria.",
                f"O pedido é de {nome}, e essa categoria não está cadastrada no perfil dele.",
            ))  # fmt: skip
        elif cadastro["suspensa_em"] is not None:
            itens.append(ItemDiagnostico(
                False, "Não tem a categoria ativa.",
                f"O pedido é de {nome}, e essa categoria está inativa no perfil dele.",
            ))  # fmt: skip
        else:
            itens.append(ItemDiagnostico(
                True, "Categoria ativa no perfil.",
                f"{nome} está cadastrada e ativa no perfil dele.",
            ))  # fmt: skip
        if ped["ativa"]:
            itens.append(ItemDiagnostico(
                True, "Categoria ativa na plataforma.",
                f"{nome} não foi desativada em Categorias.",
            ))  # fmt: skip
        else:
            itens.append(ItemDiagnostico(
                False, "Categoria desativada pela plataforma.",
                f"{nome} foi desativada em Categorias: não gera pedidos novos.",
            ))  # fmt: skip
        if perfil is not None and perfil["status"] == "aprovado":
            quando = perfil["decidida_em"]
            itens.append(ItemDiagnostico(
                True, "Profissional verificado.",
                "Aprovado" + (f" em {quando:%d/%m/%Y}." if quando else "."),
            ))  # fmt: skip
        else:
            itens.append(ItemDiagnostico(
                False, "Profissional ainda não verificado.",
                "O pedido só aparece depois que a verificação for aprovada.",
            ))  # fmt: skip
        if conta is not None and conta["status"] == "ativo":
            itens.append(ItemDiagnostico(
                True, "Sem bloqueio na conta.", "Nenhum bloqueio preventivo ativo.",
            ))  # fmt: skip
        else:
            estado = conta["status"] if conta else "desconhecido"
            itens.append(ItemDiagnostico(
                False, "Conta com bloqueio.", f"A conta está com status \"{estado}\".",
            ))  # fmt: skip
        return DiagnosticoAdmin(
            pedido_id=str(ped["id"]),
            pedido_numero=ped["numero"],
            pedido_titulo=ped["titulo"],
            categoria=nome,
            aparece=all(i.ok for i in itens),
            itens=tuple(itens),
        )

    def dados_pessoais(
        self, usuario_id: str, ator_id: str, motivo: str
    ) -> DadosPessoaisAdmin | None:
        achado = como_uuid(usuario_id)
        if achado is None:
            return None
        with self._banco.transacao() as con:
            existe = con.execute(
                "select 1 from public.usuarios where id = %s", (achado,)
            ).fetchone()
            if existe is None:
                return None
            linha = con.execute(
                "select cpf, telefone, data_nascimento, telefone_confirmado_em, "
                "email_confirmado_em from public.usuarios_privados where usuario_id = %s",
                (achado,),
            ).fetchone()
            # Registra os CAMPOS revelados, nunca os valores.
            _auditar(
                con,
                ator_id,
                "dado_pessoal.revelado",
                entidade="usuarios_privados",
                entidade_id=achado,
                depois={"campos": ["cpf", "telefone", "data_nascimento"]},
                motivo=motivo,
            )
        if linha is None:
            return DadosPessoaisAdmin(None, None, None, None, None)
        return DadosPessoaisAdmin(
            linha["cpf"], linha["telefone"], _txt(linha["data_nascimento"]),
            linha["telefone_confirmado_em"], linha["email_confirmado_em"],
        )  # fmt: skip


def _mascarar_email(email: str | None) -> str | None:
    if not email or "@" not in email:
        return None
    local, _, dominio = email.partition("@")
    return f"{local[:1]}•••••@{dominio}" if local else None


def _mascarar_telefone(telefone: str | None) -> str | None:
    digitos = "".join(c for c in (telefone or "") if c.isdigit())
    if len(digitos) < 10:
        return None
    nacional = digitos[-11:] if len(digitos) > 11 else digitos
    return f"({nacional[:2]}) •••••-{nacional[-4:]}"


_FRASES_DA_ACAO = {
    "verificacao.aprovada": "Verificação aprovada",
    "verificacao.recusada": "Verificação recusada",
    "usuario.status_alterado": "Status da conta alterado",
    "dado_pessoal.revelado": "Dados pessoais revelados",
    "risco.saque_travado": "Trava de saques registrada",
    "risco.bloqueio_preventivo": "Bloqueio preventivo aplicado",
}


def _frase_da_acao(acao: str) -> str:
    return _FRASES_DA_ACAO.get(acao, acao.replace(".", " ").replace("_", " ").capitalize())


def _numero_do_pedido(termo: str) -> str | None:
    """ "PED-10482", "ped 10482" ou "10482" -> "10482"; qualquer outra coisa não é número."""
    limpo = termo.strip().upper().removeprefix("PED").lstrip("- ")
    return limpo if limpo.isdigit() else None


class PedidosAdminPostgres:
    def __init__(self, banco: Banco) -> None:
        self._banco = banco

    def buscar(
        self,
        termo: str | None,
        estado: str | None,
        cliente_id: str | None,
        profissional_id: str | None,
        limite: int,
        deslocamento: int,
    ) -> tuple[Sequence[PedidoResumoAdmin], int]:
        cliente = como_uuid(cliente_id) if cliente_id else None
        profissional = como_uuid(profissional_id) if profissional_id else None
        if (cliente_id and cliente is None) or (profissional_id and profissional is None):
            return (), 0
        onde = (
            "where (%(estado)s::text is null or p.status = %(estado)s) "
            "and (%(cliente)s::uuid is null or p.cliente_id = %(cliente)s::uuid) "
            "and (%(profissional)s::uuid is null or c.profissional_id = %(profissional)s::uuid) "
            "and (%(termo)s::text is null or p.titulo ilike %(like)s escape '\\' "
            "     or p.id::text = %(termo)s)"
        )
        juncao = (
            "from public.pedidos p left join public.contratos c on c.pedido_id = p.id "
            "and c.status <> 'cancelado' "
        )
        params = {
            "estado": _ESTADO_PARA_BANCO.get(estado, estado) if estado else None,
            "cliente": cliente,
            "profissional": profissional,
            "termo": termo,
            "numero": _numero_do_pedido(termo) if termo else None,
            "like": _like(termo) if termo else None,
            "limite": limite,
            "deslocamento": deslocamento,
        }
        with self._banco.transacao() as con:
            total = con.execute(f"select count(*) as n {juncao}{onde}", params).fetchone()["n"]
            linhas = con.execute(
                "select p.id, p.titulo, p.status, p.cliente_id, u.nome as cliente_nome, "
                "c.profissional_id, c.valor_total_centavos, p.criado_em, p.numero, "
                "cat.nome as categoria, ci.nome as cidade, up.nome as profissional_nome, "
                "coalesce((to_jsonb(cat) ->> 'exige_registro')::boolean, false) "
                "as exige_registro "
                f"{juncao}join public.usuarios u on u.id = p.cliente_id "
                "left join public.categorias cat on cat.id = p.categoria_id "
                "left join public.cidades ci on ci.id = p.cidade_id "
                f"left join public.usuarios up on up.id = c.profissional_id {onde} "
                "order by p.criado_em desc, p.id limit %(limite)s offset %(deslocamento)s",
                params,
            ).fetchall()
            itens: dict[str, list[dict[str, str]]] = {}
            com_registro: set[str] = set()
            tem = con.execute(
                "select to_regclass('public.pedido_itens') is not null as tem"
            ).fetchone()
            if linhas and tem["tem"]:  # uma consulta para a página inteira
                for i in con.execute(
                    "select pi.pedido_id, i.id, i.nome, "
                    "coalesce((to_jsonb(i) ->> 'exige_registro')::boolean, false) "
                    "as exige_registro from public.pedido_itens pi "
                    "join public.categoria_itens i on i.id = pi.item_id "
                    "where pi.pedido_id = any(%s) order by i.nome, i.id",
                    ([l["id"] for l in linhas],),  # noqa: E741
                ).fetchall():
                    pedido = str(i["pedido_id"])
                    itens.setdefault(pedido, []).append({"id": str(i["id"]), "nome": i["nome"]})
                    if i["exige_registro"]:
                        com_registro.add(pedido)
        return (
            tuple(
                PedidoResumoAdmin(
                    str(l["id"]),
                    l["titulo"],
                    _ESTADO_DO_BANCO.get(l["status"], l["status"]),
                    str(l["cliente_id"]),
                    l["cliente_nome"],
                    _txt(l["profissional_id"]),
                    None if l["valor_total_centavos"] is None else int(l["valor_total_centavos"]),
                    l["criado_em"],
                    l["numero"],
                    l["categoria"],
                    l["cidade"],
                    l["profissional_nome"],
                    tuple(itens.get(str(l["id"]), ())),
                    bool(l["exige_registro"]) or str(l["id"]) in com_registro,
                )  # fmt: skip
                for l in linhas  # noqa: E741
            ),
            int(total),
        )

    def rotulos(self, pedido_ids: Sequence[str]) -> dict[str, tuple[int | None, str]]:
        ids = [i for i in (como_uuid(p) for p in pedido_ids) if i is not None]
        if not ids:
            return {}
        with self._banco.transacao() as con:
            linhas = con.execute(
                "select id, numero, titulo from public.pedidos where id = any(%s)", (ids,)
            ).fetchall()
        return {str(l["id"]): (l["numero"], l["titulo"]) for l in linhas}  # noqa: E741

    def dados_de_pagamento(self, pedido_ids: Sequence[str]) -> dict[str, tuple[str | None, bool]]:
        ids = list({i for i in (como_uuid(p) for p in pedido_ids) if i is not None})
        if not ids:
            return {}
        # A referência é a mesma que `PedidosPostgres` lê: a prova da transição para pago_retido.
        with self._banco.transacao() as con:
            linhas = con.execute(
                "select p.id, "
                "(select h.prova -> 'dados' ->> 'referencia_pagamento' "
                "   from public.pedido_historico h "
                "  where h.pedido_id = p.id and h.para_status = 'pago_retido' "
                "  order by h.id desc limit 1) as referencia, "
                "exists (select 1 from public.contratos c where c.pedido_id = p.id "
                " and c.status <> 'cancelado') as contrato "
                "from public.pedidos p where p.id = any(%s)",
                (ids,),
            ).fetchall()
        return {str(l["id"]): (l["referencia"], bool(l["contrato"])) for l in linhas}  # noqa: E741


_COLUNAS_VERSAO = (
    "id, numero, status, motivo, criada_por, aprovada_por, vigente_desde, revertida_de, criado_em"
)


def _recusa_do_banco(erro: ErroPersistencia) -> ErroPersistencia:
    """Gatilhos da configuração fazem `raise exception` com texto nosso; mostramos esse texto."""
    causa = erro.__cause__
    if isinstance(causa, psycopg.errors.RaiseException) and causa.diag.message_primary:
        return RegraDoBanco(texto_seguro(causa.diag.message_primary, "O banco recusou a gravação."))
    return erro


class ConfigAdminPostgres:
    def __init__(self, banco: Banco) -> None:
        self._banco = banco

    # --- leitura --------------------------------------------------------------------------

    def definicoes(self) -> Sequence[DefinicaoConfig]:
        with self._banco.transacao() as con:
            return self._definicoes(con)

    @staticmethod
    def _definicoes(con: psycopg.Connection[Any]) -> tuple[DefinicaoConfig, ...]:
        linhas = con.execute(
            "select chave, descricao, unidade, minimo, maximo, escopos_permitidos, "
            "exige_dupla_aprovacao from public.config_definicoes "
            "where left(chave, 5) <> 'taxa_' order by chave"
        ).fetchall()
        return tuple(
            DefinicaoConfig(
                l["chave"],
                l["descricao"],
                l["unidade"],
                None if l["minimo"] is None else int(l["minimo"]),
                None if l["maximo"] is None else int(l["maximo"]),
                tuple(l["escopos_permitidos"]),
                bool(l["exige_dupla_aprovacao"]),
            )  # fmt: skip
            for l in linhas  # noqa: E741
        )

    @staticmethod
    def _versao_de_linha(l: dict[str, Any], con=None, completa: bool = False) -> VersaoConfig:  # noqa: E741
        parametros: tuple[ParametroConfig, ...] = ()
        if completa and con is not None:
            parametros = tuple(
                ParametroConfig(
                    p["chave"],
                    int(p["valor"]),
                    p["escopo_tipo"],
                    _txt(p["escopo_id"]),
                    p["escopo_texto"],
                )  # fmt: skip
                for p in con.execute(
                    "select chave, valor, escopo_tipo, escopo_id, escopo_texto "
                    "from public.config_parametros where versao_id = %s "
                    "and left(chave, 5) <> 'taxa_' "
                    "order by chave, escopo_tipo, escopo_id, escopo_texto",
                    (l["id"],),
                ).fetchall()
            )
        return VersaoConfig(
            id=str(l["id"]),
            numero=int(l["numero"]),
            status=l["status"],
            motivo=l["motivo"],
            criada_por=str(l["criada_por"]),
            aprovada_por=_txt(l["aprovada_por"]),
            vigente_desde=l["vigente_desde"],
            revertida_de=_txt(l["revertida_de"]),
            criado_em=l["criado_em"],
            parametros=parametros,
        )

    def versoes(self) -> Sequence[VersaoConfig]:
        with self._banco.transacao() as con:
            linhas = con.execute(
                f"select {_COLUNAS_VERSAO} from public.config_versoes order by numero desc"
            ).fetchall()
        return tuple(self._versao_de_linha(l) for l in linhas)  # noqa: E741

    def versao(self, versao_id: str) -> VersaoConfig | None:
        achado = como_uuid(versao_id)
        if achado is None:
            return None
        with self._banco.transacao() as con:
            return self._ler(con, achado)

    def _ler(self, con: psycopg.Connection[Any], versao_id: str, travar: bool = False):
        linha = con.execute(
            f"select {_COLUNAS_VERSAO} from public.config_versoes where id = %s"
            + (" for update" if travar else ""),
            (versao_id,),
        ).fetchone()
        return None if linha is None else self._versao_de_linha(linha, con, completa=True)

    def _exigir(self, con: psycopg.Connection[Any], versao_id: str, travar: bool = True):
        versao = self._ler(con, exigir_uuid(versao_id, "id da versão"), travar)
        if versao is None:
            raise NaoEncontrado("Versão de configuração não encontrada.")
        return versao

    def vigente(self) -> VersaoConfig | None:
        with self._banco.transacao() as con:
            linha = con.execute(
                f"select {_COLUNAS_VERSAO} from public.config_versoes where status = 'vigente'"
            ).fetchone()
            return None if linha is None else self._versao_de_linha(linha, con, completa=True)

    # --- escrita --------------------------------------------------------------------------

    def _inserir(
        self,
        con: psycopg.Connection[Any],
        autor_id: str,
        motivo: str,
        parametros: Sequence[ParametroConfig],
        vigente_desde: datetime | None,
        revertida_de: str | None,
        status: str,
    ) -> VersaoConfig:
        regras.validar_itens(self._definicoes(con), parametros)
        linha = con.execute(
            "insert into public.config_versoes (status, criada_por, motivo, vigente_desde, "
            f"revertida_de) values (%s, %s, %s, %s, %s) returning {_COLUNAS_VERSAO}",
            (status, autor_id, motivo, vigente_desde, revertida_de),
        ).fetchone()
        for p in parametros:
            con.execute(
                "insert into public.config_parametros (versao_id, chave, valor, escopo_tipo, "
                "escopo_id, escopo_texto) values (%s, %s, %s, %s, %s, %s)",
                (linha["id"], p.chave, p.valor, p.escopo_tipo, p.escopo_id, p.escopo_texto),
            )
        return self._versao_de_linha(linha, con, completa=True)

    @staticmethod
    def _auditar(con, ator, acao, antes, versao: VersaoConfig, motivo: str) -> None:
        _auditar(
            con,
            ator,
            acao,
            entidade="config_versoes",
            entidade_id=versao.id,
            antes={"status": antes} if antes else None,
            depois={"status": versao.status, "numero": versao.numero},
            motivo=motivo,
        )

    def criar_rascunho(
        self, autor_id, motivo, parametros, vigente_desde, partir_da_vigente
    ) -> VersaoConfig:
        try:
            with self._banco.transacao() as con:
                if partir_da_vigente:
                    linha = con.execute(
                        "select id from public.config_versoes where status = 'vigente'"
                    ).fetchone()
                    if linha is not None:
                        base = self._ler(con, str(linha["id"]))
                        parametros = regras.mesclar(base.parametros, parametros)
                versao = self._inserir(
                    con, autor_id, motivo, parametros, vigente_desde, None, "rascunho"
                )
                self._auditar(con, autor_id, "config.rascunho_criado", None, versao, motivo)
                return versao
        except ErroPersistencia as erro:
            raise _recusa_do_banco(erro) from erro

    def enviar_para_aprovacao(self, versao_id, autor_id, motivo) -> VersaoConfig:
        try:
            with self._banco.transacao() as con:
                versao = self._exigir(con, versao_id)
                regras.exigir_status(versao, "rascunho")
                regras.validar_publicavel(versao)
                con.execute(
                    "update public.config_versoes set status = 'aguardando_aprovacao' "
                    "where id = %s",
                    (versao.id,),
                )
                novo = self._exigir(con, versao.id, travar=False)
                self._auditar(
                    con, autor_id, "config.enviada_para_aprovacao", versao.status, novo, motivo
                )
                return novo
        except ErroPersistencia as erro:
            raise _recusa_do_banco(erro) from erro

    def aprovar(self, versao_id, aprovador_id, motivo) -> VersaoConfig:
        try:
            with self._banco.transacao() as con:
                versao = self._exigir(con, versao_id)
                regras.exigir_status(versao, "aguardando_aprovacao")
                regras.exigir_outra_pessoa(versao, aprovador_id)
                con.execute(
                    "update public.config_versoes set status = 'aprovada', aprovada_por = %s, "
                    "vigente_desde = coalesce(vigente_desde, now()) where id = %s",
                    (aprovador_id, versao.id),
                )
                novo = self._exigir(con, versao.id, travar=False)
                self._auditar(con, aprovador_id, "config.aprovada", versao.status, novo, motivo)
                return novo
        except ErroPersistencia as erro:
            raise _recusa_do_banco(erro) from erro

    def publicar(self, versao_id, autor_id, motivo, agora) -> VersaoConfig:
        try:
            with self._banco.transacao() as con:
                versao = self._exigir(con, versao_id)
                regras.exigir_status(versao, "aprovada")
                regras.exigir_vigencia_chegou(versao, agora)
                regras.validar_publicavel(versao)
                fim = "revertida" if versao.revertida_de else "substituida"
                # A antiga sai antes: o banco só aceita uma versão vigente por vez.
                con.execute(
                    "update public.config_versoes set status = %s where status = 'vigente'",
                    (fim,),
                )
                con.execute(
                    "update public.config_versoes set status = 'vigente' where id = %s",
                    (versao.id,),
                )
                novo = self._exigir(con, versao.id, travar=False)
                self._auditar(con, autor_id, "config.publicada", versao.status, novo, motivo)
                return novo
        except ErroPersistencia as erro:
            raise _recusa_do_banco(erro) from erro

    def reverter(self, versao_alvo_id, autor_id, motivo) -> VersaoConfig:
        try:
            with self._banco.transacao() as con:
                alvo = self._exigir(con, versao_alvo_id, travar=False)
                if alvo.status not in ("vigente", "substituida", "revertida"):
                    raise RegraDoBanco("Só dá para reverter para uma versão que já valeu.")
                versao = self._inserir(
                    con, autor_id, motivo, alvo.parametros, None, alvo.id,
                    "aguardando_aprovacao",
                )  # fmt: skip
                self._auditar(con, autor_id, "config.reversao_proposta", None, versao, motivo)
                return versao
        except ErroPersistencia as erro:
            raise _recusa_do_banco(erro) from erro

    def descartar_rascunho(self, versao_id, autor_id, motivo) -> None:
        try:
            with self._banco.transacao() as con:
                versao = self._exigir(con, versao_id)
                regras.exigir_status(versao, "rascunho", "aguardando_aprovacao")
                con.execute(
                    "delete from public.config_parametros where versao_id = %s", (versao.id,)
                )
                con.execute("delete from public.config_versoes where id = %s", (versao.id,))
                self._auditar(
                    con, autor_id, "config.rascunho_descartado", versao.status, versao, motivo
                )
        except ErroPersistencia as erro:
            raise _recusa_do_banco(erro) from erro


def criar_admin_postgres(banco: Banco, assinador=None) -> AdminContexto:
    return AdminContexto(
        equipe=EquipePostgres(banco),
        verificacoes=VerificacoesAdminPostgres(banco),
        usuarios=UsuariosAdminPostgres(banco),
        pedidos=PedidosAdminPostgres(banco),
        config=ConfigAdminPostgres(banco),
        auditoria=AuditoriaAdminPostgres(banco),
        responsaveis_disputa=ResponsaveisDisputaPostgres(banco),
        assinador=assinador,
    )
