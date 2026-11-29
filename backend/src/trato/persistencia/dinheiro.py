"""Repositórios Postgres do resto do dinheiro: eventos de webhook, disputas, garantias e
retrabalhos, avaliações e repasses (tabelas da F3.5 e F3.6).

Todos usam `Banco.transacao()`, que é reentrante: dentro da transação de uma operação financeira
(`Contexto.transacao`) eles entram na MESMA transação do ledger e do pedido.
"""

from __future__ import annotations

from collections.abc import Iterator, Sequence
from contextlib import contextmanager
from datetime import datetime
from typing import Any
from uuid import uuid4

import psycopg
from psycopg.types.json import Jsonb

from trato.api.repositorios import EventoWebhook, Repasse
from trato.api.repositorios_app import Avaliacao
from trato.disputas import (
    Decisao,
    Disputa,
    Estado,
    Motivo,
    Prazos,
    Resultado,
    dividir_valor,
)
from trato.garantias import EstadoRetrabalho, Garantia, Retrabalho
from trato.persistencia.comum import como_uuid, exigir_uuid, para_json
from trato.persistencia.conexao import Banco
from trato.persistencia.erros import ConflitoDeEstado, RegraDoBanco


def _contrato(con: psycopg.Connection[Any], pedido_id: str, travar: bool = False):
    pid = como_uuid(pedido_id)
    if pid is None:
        return None
    consulta = (
        "select id, cliente_id, profissional_id from public.contratos "
        "where pedido_id = %s and status <> 'cancelado'"
    )
    if travar:
        consulta += " for update"
    return con.execute(consulta, (pid,)).fetchone()  # noqa: S608 - só texto fixo do código


def _exigir_contrato(con: psycopg.Connection[Any], pedido_id: str, travar: bool = False):
    linha = _contrato(con, pedido_id, travar)
    if linha is None:
        raise RegraDoBanco("Este pedido ainda não tem contrato.")
    return linha


# --- Eventos do webhook -------------------------------------------------------------------------


class EventosWebhookPostgres:
    """Idempotência (`unique(provedor, evento_id)`) + cópia do evento recebido.

    `iniciar` trava a chave até o fim da transação (`pg_advisory_xact_lock`): dois workers com o
    mesmo evento nunca processam juntos, e o segundo, ao destravar, vê o evento já processado.
    Se o processamento falha, a transação inteira desfaz (inclusive o registro do evento): o
    provedor reenvia e o evento roda de novo.
    """

    def __init__(self, banco: Banco) -> None:
        self._banco = banco

    @staticmethod
    def _separar(chave: str) -> tuple[str, str]:
        provedor, _, evento_id = chave.partition(":")
        return provedor, evento_id

    def iniciar(self, chave: str) -> bool:
        if not chave:
            raise ValueError("chave de idempotência vazia")
        provedor, evento_id = self._separar(chave)
        with self._banco.transacao() as con:
            con.execute("select pg_advisory_xact_lock(hashtextextended(%s, 0))", (chave,))
            linha = con.execute(
                "select processado_em from public.eventos_webhook "
                "where provedor = %s and evento_id = %s",
                (provedor, evento_id),
            ).fetchone()
        return not (linha is not None and linha["processado_em"] is not None)

    def concluir(self, chave: str) -> None:
        provedor, evento_id = self._separar(chave)
        with self._banco.transacao() as con:
            con.execute(
                "update public.eventos_webhook set processado_em = now() "
                "where provedor = %s and evento_id = %s and processado_em is null",
                (provedor, evento_id),
            )

    def liberar(self, chave: str) -> None:
        """Nada a desfazer: a transação que falhou já foi desfeita junto com o registro."""

    def registrar(self, evento: EventoWebhook) -> None:
        with self._banco.transacao() as con:
            con.execute(
                "insert into public.eventos_webhook (provedor, evento_id, tipo, assinatura_valida, "
                "payload, recebido_em) values (%s, %s, %s, true, %s, %s) "
                "on conflict (provedor, evento_id) do nothing",
                (
                    evento.provedor,
                    evento.evento_id,
                    evento.tipo,
                    Jsonb(para_json(evento.payload)),
                    evento.recebido_em,
                ),
            )

    def descartar(self, evento: EventoWebhook) -> None:
        """Nada: a transação que falhou já desfez o registro."""

    def marcar_revisao(self, evento: EventoWebhook, motivo: str) -> None:
        """Deixa o evento guardado com o motivo da divergência (o financeiro revisa)."""
        with self._banco.transacao() as con:
            con.execute(
                "update public.eventos_webhook set erro = %s "
                "where provedor = %s and evento_id = %s",
                (f"revisar: {motivo}"[:500], evento.provedor, evento.evento_id),
            )

    def em_revisao(self) -> Sequence[tuple[EventoWebhook, str]]:
        with self._banco.transacao() as con:
            linhas = con.execute(
                "select provedor, evento_id, tipo, payload, recebido_em, erro "
                "from public.eventos_webhook where erro like 'revisar:%' order by recebido_em"
            ).fetchall()
        return tuple(
            (
                EventoWebhook(
                    l["provedor"], l["evento_id"], l["tipo"], l["payload"], l["recebido_em"]
                ),
                l["erro"],
            )
            for l in linhas  # noqa: E741
        )

    def listar(self) -> Sequence[EventoWebhook]:
        with self._banco.transacao() as con:
            linhas = con.execute(
                "select provedor, evento_id, tipo, payload, recebido_em "
                "from public.eventos_webhook where processado_em is not null order by recebido_em"
            ).fetchall()
        return tuple(
            EventoWebhook(l["provedor"], l["evento_id"], l["tipo"], l["payload"], l["recebido_em"])
            for l in linhas  # noqa: E741
        )


# --- Disputas -----------------------------------------------------------------------------------

_MOTIVO_PARA_BANCO = {Motivo.DIFERENTE_DO_COMBINADO: "diferente_combinado"}
_MOTIVO_DO_BANCO = {v: k for k, v in _MOTIVO_PARA_BANCO.items()}
_SELECT_DISPUTA = (
    "select id, motivo, status, valor_congelado_centavos, resposta_ate, decisao_ate, decisao, "
    "valor_reembolso_centavos, decidida_por, aprovada_por, aberta_em, decidida_em, "
    # via jsonb: a leitura funciona antes da coluna existir (20261127223100)
    "to_jsonb(disputas) ->> 'resultado_esperado' as resultado_esperado "
    "from public.disputas where pedido_id = %s order by aberta_em desc, id limit 1"
)


def _historico(con: psycopg.Connection[Any], pid: str, acao: str, campo: str) -> str | None:
    linha = con.execute(
        "select prova -> 'dados' ->> %s as valor from public.pedido_historico "
        "where pedido_id = %s and prova ->> 'acao' = %s order by id desc limit 1",
        (campo, pid, acao),
    ).fetchone()
    valor = linha["valor"] if linha else None
    return valor if valor and valor.strip() else None


class DisputasPostgres:
    """`disputas` (F3.6). O estado `aguardando_aprovacao` do domínio é `em_analise` com a decisão
    já proposta; o banco só aceita `decidida` com mediador ativo e alçada conferida (gatilho).

    A descrição vem do histórico do pedido (`abrir_disputa`) e a justificativa da decisão do
    histórico (`decidir_disputa`): grave o pedido ANTES da disputa na mesma transação.
    """

    def __init__(self, banco: Banco) -> None:
        self._banco = banco

    def descricao(self, pedido_id: str) -> str | None:
        """O relato que o cliente escreveu ao abrir a disputa."""
        pid = como_uuid(pedido_id)
        if pid is None:
            return None
        with self._banco.transacao() as con:
            linha = con.execute(
                "select descricao from public.disputas where pedido_id = %s "
                "order by aberta_em desc limit 1",
                (pid,),
            ).fetchone()
        return linha["descricao"] if linha else None

    def obter(self, pedido_id: str) -> Disputa | None:
        pid = como_uuid(pedido_id)
        if pid is None:
            return None
        with self._banco.transacao() as con:
            linha = con.execute(_SELECT_DISPUTA, (pid,)).fetchone()
            if linha is None:
                return None
            respondeu = con.execute(
                "select min(criado_em) as em from public.disputa_evidencias "
                "where disputa_id = %s and tipo = 'resposta'",
                (linha["id"],),
            ).fetchone()["em"]
        return self._montar(linha, respondeu)

    @staticmethod
    def _montar(linha: dict[str, Any], respondeu_em: datetime | None) -> Disputa:
        status = linha["status"]
        decisao = None
        if linha["decisao"]:
            decisao = Decisao(
                Resultado(linha["decisao"]),
                valor_cliente_centavos=(
                    linha["valor_reembolso_centavos"]
                    if linha["decisao"] == "reembolso_parcial"
                    else None
                ),
            )
        congelado = int(linha["valor_congelado_centavos"])
        if status == "decidida":
            estado = Estado.DECIDIDA
        elif status == "acordo":
            estado = Estado.ACORDO
        elif status == "em_analise" and decisao is not None:
            estado = Estado.AGUARDANDO_APROVACAO
        elif status == "em_analise":
            estado = Estado.EM_ANALISE
        else:
            estado = Estado.ABERTA
        prazos = Prazos(linha["resposta_ate"], linha["decisao_ate"])
        sem_resposta = (
            estado is Estado.EM_ANALISE and respondeu_em is None and linha["decidida_por"] is None
        )
        return Disputa(
            valor_congelado=congelado,
            motivo=_MOTIVO_DO_BANCO.get(linha["motivo"]) or Motivo(linha["motivo"]),
            aberta_em=linha["aberta_em"],
            prazos=prazos,
            estado=estado,
            respondida_em=respondeu_em,
            sem_resposta=sem_resposta,
            decisao=decisao,
            decidido_por=str(linha["decidida_por"]) if linha["decidida_por"] else None,
            decidido_em=linha["decidida_em"],
            aprovado_por=str(linha["aprovada_por"]) if linha["aprovada_por"] else None,
            resultado_esperado=linha.get("resultado_esperado"),
            # O banco não guarda a hora da aprovação à parte: vale a da decisão registrada.
            aprovado_em=linha["decidida_em"] if linha["aprovada_por"] else None,
            divisao=dividir_valor(congelado, decisao)
            if estado in (Estado.DECIDIDA, Estado.ACORDO) and decisao
            else None,
        )

    def registrar_evidencias(
        self, pedido_id: str, autor_id: str, itens: list[tuple[str, str | None, str | None]]
    ) -> None:
        """Acrescenta provas à disputa do pedido (tabela imutável): (tipo, texto, midia)."""
        pid = exigir_uuid(pedido_id, "pedido")
        autor = exigir_uuid(autor_id, "autor")
        with self._banco.transacao() as con:
            disputa = con.execute(_SELECT_DISPUTA, (pid,)).fetchone()
            if disputa is None:
                raise RegraDoBanco("Este pedido não tem disputa.")
            for tipo, texto, midia in itens:
                con.execute(
                    "insert into public.disputa_evidencias (disputa_id, autor_id, tipo, texto, "
                    "midia_id) values (%s, %s, %s, %s, %s)",
                    (
                        disputa["id"],
                        autor,
                        tipo,
                        texto,
                        exigir_uuid(midia, "mídia") if midia else None,
                    ),
                )

    def propostas(self, pedido_id: str) -> list[str]:
        """Textos de `proposta_retorno` da disputa atual, do mais antigo para o mais novo."""
        pid = como_uuid(pedido_id)
        if pid is None:
            return []
        with self._banco.transacao() as con:
            disputa = con.execute(_SELECT_DISPUTA, (pid,)).fetchone()
            if disputa is None:
                return []
            linhas = con.execute(
                "select texto from public.disputa_evidencias where disputa_id = %s "
                "and tipo = 'proposta_retorno' order by criado_em, id",
                (disputa["id"],),
            ).fetchall()
        return [r["texto"] for r in linhas]

    def evidencias(self, pedido_id: str) -> list[dict[str, Any]]:
        """As provas da disputa, da mais antiga para a mais nova (sem notas internas)."""
        pid = como_uuid(pedido_id)
        if pid is None:
            return []
        with self._banco.transacao() as con:
            linhas = con.execute(
                "select e.tipo, e.texto, e.midia_id, e.autor_id, e.criado_em "
                "from public.disputa_evidencias e join public.disputas d on d.id = e.disputa_id "
                "where d.pedido_id = %s and e.tipo <> 'nota_interna' order by e.criado_em",
                (pid,),
            ).fetchall()
        return [
            {
                "tipo": r["tipo"],
                "texto": r["texto"],
                "midia_id": str(r["midia_id"]) if r["midia_id"] else None,
                "autor_id": str(r["autor_id"]),
                "em": r["criado_em"],
            }
            for r in linhas
        ]

    def listar(self) -> list[tuple[str, Disputa]]:
        with self._banco.transacao() as con:
            linhas = con.execute(
                "select d.id, d.pedido_id, d.motivo, d.status, d.valor_congelado_centavos, "
                "d.resposta_ate, d.decisao_ate, d.decisao, d.valor_reembolso_centavos, "
                "d.decidida_por, d.aprovada_por, d.aberta_em, d.decidida_em, "
                "to_jsonb(d) ->> 'resultado_esperado' as resultado_esperado, "
                "min(e.criado_em) as respondeu_em "
                "from public.disputas d "
                "left join public.disputa_evidencias e "
                "  on e.disputa_id = d.id and e.tipo = 'resposta' "
                "group by d.id, d.pedido_id, d.motivo, d.status, d.valor_congelado_centavos, "
                "d.resposta_ate, d.decisao_ate, d.decisao, d.valor_reembolso_centavos, "
                "d.decidida_por, d.aprovada_por, d.aberta_em, d.decidida_em, "
                "to_jsonb(d) ->> 'resultado_esperado' "
                "order by d.aberta_em desc"
            ).fetchall()
            return [
                (str(linha["pedido_id"]), self._montar(linha, linha["respondeu_em"]))
                for linha in linhas
            ]

    def salvar(self, pedido_id: str, disputa: Disputa) -> None:
        pid = exigir_uuid(pedido_id, "pedido")
        with self._banco.transacao() as con:
            contrato = _exigir_contrato(con, pid, travar=True)
            atual = con.execute(_SELECT_DISPUTA, (pid,)).fetchone()
            status = {
                Estado.ABERTA: "aberta",
                Estado.EM_ANALISE: "em_analise",
                Estado.AGUARDANDO_APROVACAO: "em_analise",
                Estado.DECIDIDA: "decidida",
                Estado.ACORDO: "acordo",
            }[disputa.estado]
            decisao = disputa.decisao
            reembolso = None
            if decisao is not None:
                reembolso = dividir_valor(disputa.valor_congelado, decisao).para_cliente
            justificativa = None
            if disputa.estado is Estado.DECIDIDA:
                justificativa = (
                    _historico(con, pid, "decidir_disputa", "justificativa")
                    or "Decisão registrada pela equipe."
                )
            campos = (
                status,
                decisao.resultado.value if decisao else None,
                reembolso if decisao else None,
                disputa.decidido_por,
                disputa.aprovado_por,
                justificativa,
                disputa.decidido_em,
                disputa.prazos.resposta_ate,
                disputa.prazos.decisao_ate,
            )
            mesma = atual is not None and atual["aberta_em"] == disputa.aberta_em
            if mesma:
                con.execute(
                    "update public.disputas set status = %s, decisao = %s, "
                    "valor_reembolso_centavos = %s, decidida_por = %s, aprovada_por = %s, "
                    "justificativa = %s, decidida_em = %s, resposta_ate = %s, decisao_ate = %s "
                    "where id = %s",
                    (*campos, atual["id"]),
                )
                return
            descricao = (
                _historico(con, pid, "abrir_disputa", "descricao") or "Disputa aberta pelo cliente."
            )
            extra_coluna, extra_marca, extra_valor = "", "", ()
            # 8.4: só na abertura, e só se a coluna existir (consultar antes: um erro no INSERT
            # abortaria a abertura inteira).
            if (
                disputa.resultado_esperado is not None
                and con.execute(
                    "select exists (select 1 from information_schema.columns where "
                    "table_schema = 'public' and table_name = 'disputas' "
                    "and column_name = 'resultado_esperado') as tem"
                ).fetchone()["tem"]
            ):
                extra_coluna, extra_marca = ", resultado_esperado", ", %s"
                extra_valor = (disputa.resultado_esperado,)
            con.execute(  # só o nome fixo da coluna opcional entra no SQL
                "insert into public.disputas "  # noqa: S608
                "(contrato_id, pedido_id, aberta_por, motivo, "
                "descricao, valor_congelado_centavos, aberta_em, status, decisao, "
                "valor_reembolso_centavos, decidida_por, aprovada_por, justificativa, "
                "decidida_em, resposta_ate, decisao_ate"
                f"{extra_coluna}) "
                "values (%s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s"
                f"{extra_marca})",
                (
                    contrato["id"],
                    pid,
                    contrato["cliente_id"],
                    _MOTIVO_PARA_BANCO.get(disputa.motivo, disputa.motivo.value),
                    descricao,
                    disputa.valor_congelado,
                    disputa.aberta_em,
                    *campos,
                    *extra_valor,
                ),
            )


# --- Garantias e retrabalhos ---------------------------------------------------------------------


class GarantiasPostgres:
    """`garantias` e `retrabalhos` (F3.6). A garantia é uma por contrato e não muda depois de
    aberta (colunas protegidas); o retrabalho muda de estado."""

    def __init__(self, banco: Banco) -> None:
        self._banco = banco

    def obter_garantia(self, pedido_id: str) -> Garantia | None:
        pid = como_uuid(pedido_id)
        if pid is None:
            return None
        with self._banco.transacao() as con:
            linha = con.execute(
                "select g.inicio_em, g.dias from public.garantias g "
                "join public.contratos c on c.id = g.contrato_id where c.pedido_id = %s "
                "and c.status <> 'cancelado'",
                (pid,),
            ).fetchone()
        return Garantia(linha["inicio_em"], int(linha["dias"])) if linha else None

    def salvar_garantia(self, pedido_id: str, garantia: Garantia) -> None:
        with self._banco.transacao() as con:
            contrato = _exigir_contrato(con, pedido_id)
            con.execute(
                "insert into public.garantias (contrato_id, inicio_em, fim_em, dias) "
                "values (%s, %s, %s, %s) on conflict (contrato_id) do nothing",
                (contrato["id"], garantia.inicio_em, garantia.fim_em, garantia.dias),
            )

    def retrabalhos(self, pedido_id: str) -> Sequence[Retrabalho]:
        pid = como_uuid(pedido_id)
        if pid is None:
            return ()
        with self._banco.transacao() as con:
            linhas = con.execute(
                "select r.aberto_em, r.atender_ate, r.descricao, r.status, r.atendido_em, "
                "r.outro_profissional_id from public.retrabalhos r "
                "join public.garantias g on g.id = r.garantia_id "
                "join public.contratos c on c.id = g.contrato_id "
                "where c.pedido_id = %s and c.status <> 'cancelado' order by r.aberto_em, r.id",
                (pid,),
            ).fetchall()
        return tuple(
            Retrabalho(
                aberto_em=l["aberto_em"],
                atender_ate=l["atender_ate"],
                descricao=l["descricao"],
                estado=EstadoRetrabalho(l["status"]),
                atendido_em=l["atendido_em"],
                outro_profissional_id=(
                    str(l["outro_profissional_id"]) if l["outro_profissional_id"] else None
                ),
            )
            for l in linhas  # noqa: E741
        )

    def salvar_retrabalho(self, pedido_id: str, retrabalho: Retrabalho) -> None:
        """Abre o retrabalho ou, se já existe (mesma hora de abertura), grava a nova situação."""
        with self._banco.transacao() as con:
            contrato = _exigir_contrato(con, pedido_id)
            garantia = con.execute(
                "select id from public.garantias where contrato_id = %s", (contrato["id"],)
            ).fetchone()
            if garantia is None:
                raise RegraDoBanco("O pedido não tem garantia aberta.")
            existente = con.execute(
                "select id from public.retrabalhos where garantia_id = %s and aberto_em = %s",
                (garantia["id"], retrabalho.aberto_em),
            ).fetchone()
            if existente is not None:
                con.execute(
                    "update public.retrabalhos set status = %s, atender_ate = %s, "
                    "atendido_em = %s, outro_profissional_id = %s where id = %s",
                    (
                        retrabalho.estado.value,
                        retrabalho.atender_ate,
                        retrabalho.atendido_em,
                        retrabalho.outro_profissional_id,
                        existente["id"],
                    ),
                )
                return
            con.execute(
                "insert into public.retrabalhos (garantia_id, aberto_por, descricao, status, "
                "atender_ate, atendido_em, outro_profissional_id, aberto_em) "
                "values (%s, %s, %s, %s, %s, %s, %s, %s)",
                (
                    garantia["id"],
                    contrato["cliente_id"],
                    retrabalho.descricao,
                    retrabalho.estado.value,
                    retrabalho.atender_ate,
                    retrabalho.atendido_em,
                    retrabalho.outro_profissional_id,
                    retrabalho.aberto_em,
                ),
            )


# --- Avaliações ----------------------------------------------------------------------------------


class AvaliacoesPostgres:
    """`avaliacoes` (F3.6): uma por contrato e direção; nota e comentário não se editam."""

    _COLS_COM_CRITERIOS = (
        "a.id, c.pedido_id, a.direcao, a.avaliador_id, a.avaliado_id, "
        "a.nota_geral, a.nota_decimal, a.criterios, a.comentario, a.etiquetas, "
        "a.criada_em, a.resposta, a.status"
    )
    _COLS_SEM_CRITERIOS = (
        "a.id, c.pedido_id, a.direcao, a.avaliador_id, a.avaliado_id, "
        "a.nota_geral, a.nota_decimal, a.comentario, a.etiquetas, a.criada_em, a.resposta, "
        "a.status"
    )

    def __init__(self, banco: Banco) -> None:
        self._banco = banco

    @staticmethod
    def _de_linha(l: Any) -> Avaliacao:  # noqa: E741
        nota_dec = l.get("nota_decimal") if isinstance(l, dict) else None
        bruto_crit = l.get("criterios") if isinstance(l, dict) else None
        criterios = (
            {str(k): int(v) for k, v in bruto_crit.items()}
            if isinstance(bruto_crit, dict) and bruto_crit
            else None
        )
        return Avaliacao(
            id=str(l["id"]),
            pedido_id=str(l["pedido_id"]),
            direcao=l["direcao"],
            avaliador_id=str(l["avaliador_id"]),
            avaliado_id=str(l["avaliado_id"]),
            nota_geral=int(l["nota_geral"]),
            nota_decimal=float(nota_dec) if nota_dec is not None else None,
            criterios=criterios,
            comentario=l["comentario"],
            etiquetas=tuple(l["etiquetas"] or ()),
            criada_em=l["criada_em"],
            resposta=l["resposta"],
            status=l.get("status") or "publicada",
        )

    @staticmethod
    def _executar_com_fallback_criterios(
        con: psycopg.Connection[Any],
        sql_com: str,
        params_com: tuple[Any, ...],
        sql_sem: str,
        params_sem: tuple[Any, ...],
    ) -> Any:
        try:
            with con.transaction():
                return con.execute(sql_com, params_com)
        except psycopg.errors.UndefinedColumn:
            return con.execute(sql_sem, params_sem)

    def obter(self, pedido_id: str, direcao: str) -> Avaliacao | None:
        pid = como_uuid(pedido_id)
        if pid is None:
            return None
        where = (
            "from public.avaliacoes a "
            "join public.contratos c on c.id = a.contrato_id "
            "where c.pedido_id = %s and c.status <> 'cancelado' and a.direcao = %s"
        )
        with self._banco.transacao() as con:
            l = self._executar_com_fallback_criterios(  # noqa: E741
                con,
                f"select {self._COLS_COM_CRITERIOS} {where}",  # noqa: S608
                (pid, direcao),
                f"select {self._COLS_SEM_CRITERIOS} {where}",  # noqa: S608
                (pid, direcao),
            ).fetchone()
        return self._de_linha(l) if l is not None else None

    def obter_por_id(self, avaliacao_id: str) -> Avaliacao | None:
        aid = como_uuid(avaliacao_id)
        if aid is None:
            return None
        where = (
            "from public.avaliacoes a "
            "join public.contratos c on c.id = a.contrato_id "
            "where a.id = %s"
        )
        with self._banco.transacao() as con:
            l = self._executar_com_fallback_criterios(  # noqa: E741
                con,
                f"select {self._COLS_COM_CRITERIOS} {where}",  # noqa: S608
                (aid,),
                f"select {self._COLS_SEM_CRITERIOS} {where}",  # noqa: S608
                (aid,),
            ).fetchone()
        return self._de_linha(l) if l is not None else None

    def responder(self, avaliacao_id: str, resposta: str) -> Avaliacao | None:
        aid = como_uuid(avaliacao_id)
        if aid is None:
            return None
        with self._banco.transacao() as con:
            atualizada = con.execute(
                "update public.avaliacoes set resposta = %s "
                "where id = %s and resposta is null returning id",
                (resposta, aid),
            ).fetchone()
        if atualizada is None:
            return None
        return self.obter_por_id(aid)

    def recebidas(self, avaliado_id: str) -> list[Avaliacao]:
        """Avaliações PUBLICADAS recebidas por uma pessoa, da mais recente à mais antiga (perfil).
        Descartada ou em revisão não aparece nem entra na contagem de elogios."""
        uid = como_uuid(avaliado_id)
        if uid is None:
            return []
        where = (
            "from public.avaliacoes a "
            "join public.contratos c on c.id = a.contrato_id "
            "where a.avaliado_id = %s and a.status = 'publicada' order by a.criada_em desc"
        )
        with self._banco.transacao() as con:
            linhas = self._executar_com_fallback_criterios(
                con,
                f"select {self._COLS_COM_CRITERIOS} {where}",  # noqa: S608
                (uid,),
                f"select {self._COLS_SEM_CRITERIOS} {where}",  # noqa: S608
                (uid,),
            ).fetchall()
        return [self._de_linha(l) for l in linhas]  # noqa: E741

    def media_recebida(self, avaliado_id: str) -> float | None:
        """Nota pública (12.3): usa `nota_publica_profissional` (061100); cai na média simples
        se a função ainda não existir no banco."""
        uid = como_uuid(avaliado_id)
        if uid is None:
            return None
        with self._banco.transacao() as con:
            try:
                with con.transaction():
                    l = con.execute(  # noqa: E741
                        "select public.nota_publica_profissional(%s) as media",
                        (uid,),
                    ).fetchone()
            except psycopg.errors.UndefinedFunction:
                l = con.execute(  # noqa: E741
                    "select round(avg(coalesce(nota_decimal, nota_geral::numeric)), 2) as media "
                    "from public.avaliacoes "
                    "where avaliado_id = %s and direcao = 'cliente_para_profissional' "
                    "and status = 'publicada'",
                    (uid,),
                ).fetchone()
        return float(l["media"]) if l and l["media"] is not None else None

    def salvar(self, avaliacao: Avaliacao) -> None:
        with self._banco.transacao() as con:
            contrato = _exigir_contrato(con, avaliacao.pedido_id)
            base = (
                contrato["id"],
                avaliacao.direcao,
                exigir_uuid(avaliacao.avaliador_id, "avaliador"),
                exigir_uuid(avaliacao.avaliado_id, "avaliado"),
                avaliacao.nota_geral,
                avaliacao.nota_decimal,
            )
            fim = (
                avaliacao.comentario,
                list(avaliacao.etiquetas),
                avaliacao.criada_em,
            )
            self._executar_com_fallback_criterios(
                con,
                "insert into public.avaliacoes (contrato_id, direcao, avaliador_id, avaliado_id, "
                "nota_geral, nota_decimal, criterios, comentario, etiquetas, criada_em) "
                "values (%s, %s, %s, %s, %s, %s, %s, %s, %s, %s)",
                (*base, Jsonb(avaliacao.criterios) if avaliacao.criterios else None, *fim),
                "insert into public.avaliacoes (contrato_id, direcao, avaliador_id, avaliado_id, "
                "nota_geral, nota_decimal, comentario, etiquetas, criada_em) "
                "values (%s, %s, %s, %s, %s, %s, %s, %s, %s)",
                (*base, *fim),
            )


# --- Repasses ------------------------------------------------------------------------------------


class RepassesPostgres:
    """`repasses` (F3.5): a ORDEM de liberar ao parceiro (D15). Não é saldo nem saque."""

    def __init__(self, banco: Banco) -> None:
        self._banco = banco

    _COLUNAS = (
        "r.id, c.pedido_id, r.profissional_id, r.etapa_id, r.valor_bruto_centavos, "
        "r.taxa_centavos, r.valor_liquido_centavos, r.gatilho, r.status, r.liberar_em, "
        "r.provedor_transferencia_id, r.chave_idempotencia, r.lancamento_id, r.liberado_em"
    )

    def _de(self, l: dict[str, Any]) -> Repasse:  # noqa: E741
        return Repasse(
            id=str(l["id"]),
            pedido_id=str(l["pedido_id"]),
            profissional_id=str(l["profissional_id"]),
            valor_bruto_centavos=int(l["valor_bruto_centavos"]),
            taxa_centavos=int(l["taxa_centavos"]),
            valor_liquido_centavos=int(l["valor_liquido_centavos"]),
            gatilho=l["gatilho"],
            chave=l["chave_idempotencia"],
            status=l["status"],
            liberar_em=l["liberar_em"],
            provedor_transferencia_id=l["provedor_transferencia_id"],
            lancamento_id=str(l["lancamento_id"]) if l["lancamento_id"] else None,
            liberado_em=l["liberado_em"],
        )

    def criar(self, repasse: Repasse) -> Repasse:
        """Cria a ordem; a mesma chave devolve a que já existe (idempotente)."""
        with self._banco.transacao() as con:
            contrato = _exigir_contrato(con, repasse.pedido_id)
            con.execute(
                "insert into public.repasses (id, contrato_id, profissional_id, "
                "valor_bruto_centavos, taxa_centavos, valor_liquido_centavos, gatilho, status, "
                "liberar_em, chave_idempotencia) values (%s, %s, %s, %s, %s, %s, %s, %s, %s, %s) "
                "on conflict (chave_idempotencia) do nothing",
                (
                    _uuid_ou_novo(repasse.id),
                    contrato["id"],
                    contrato["profissional_id"],
                    repasse.valor_bruto_centavos,
                    repasse.taxa_centavos,
                    repasse.valor_liquido_centavos,
                    repasse.gatilho,
                    repasse.status,
                    repasse.liberar_em,
                    repasse.chave,
                ),
            )
        achado = self.por_chave(repasse.chave)
        assert achado is not None  # noqa: S101 - acabou de ser gravado
        return achado

    def por_chave(self, chave: str) -> Repasse | None:
        return self._um("r.chave_idempotencia = %s", (chave,))

    def obter(self, repasse_id: str) -> Repasse | None:
        rid = como_uuid(repasse_id)
        return self._um("r.id = %s", (rid,)) if rid else None

    def por_transferencia(self, provedor_transferencia_id: str) -> Repasse | None:
        return self._um("r.provedor_transferencia_id = %s", (provedor_transferencia_id,))

    def do_pedido(self, pedido_id: str) -> Sequence[Repasse]:
        pid = como_uuid(pedido_id)
        if pid is None:
            return ()
        with self._banco.transacao() as con:
            linhas = con.execute(
                f"select {self._COLUNAS} from public.repasses r "  # noqa: S608
                "join public.contratos c on c.id = r.contrato_id where c.pedido_id = %s "
                "order by r.criado_em, r.id",
                (pid,),
            ).fetchall()
        return tuple(self._de(l) for l in linhas)  # noqa: E741

    def _um(self, filtro: str, parametros: tuple) -> Repasse | None:
        with self._banco.transacao() as con:
            linha = con.execute(
                f"select {self._COLUNAS} from public.repasses r "  # noqa: S608
                f"join public.contratos c on c.id = r.contrato_id where {filtro}",
                parametros,
            ).fetchone()
        return self._de(linha) if linha else None

    def vincular_transferencia(self, repasse_id: str, provedor_transferencia_id: str) -> None:
        with self._banco.transacao() as con:
            con.execute(
                "update public.repasses set provedor_transferencia_id = %s "
                "where id = %s and provedor_transferencia_id is null and status = 'agendado'",
                (provedor_transferencia_id, repasse_id),
            )

    def marcar_liberado(self, repasse_id: str, lancamento_id: str, em: datetime) -> None:
        """`agendado` -> `liberado` (uma vez só): quem chega depois leva `ConflitoDeEstado`."""
        with self._banco.transacao() as con:
            alterou = con.execute(
                "update public.repasses set status = 'liberado', lancamento_id = %s, "
                "liberado_em = %s where id = %s and status = 'agendado'",
                (_uuid_ou_novo(lancamento_id), em, repasse_id),
            ).rowcount
        if not alterou:
            raise ConflitoDeEstado("Este repasse não está mais agendado.")

    @contextmanager
    def sob_trava(self, pedido_id: str) -> Iterator[None]:
        """Transação com o contrato travado (a mesma trava do livro): quem lê o repasse aqui
        dentro não o vê ser substituído no meio, e vice-versa."""
        pid = como_uuid(pedido_id)
        with self._banco.transacao() as con:
            if pid is not None:
                con.execute(
                    "select id from public.contratos where pedido_id = %s order by id for update",
                    (pid,),
                )
            yield

    def reduzir(
        self, pedido_id: str, a_liberar_centavos: int, encerrando: datetime | None = None
    ) -> Repasse | None:
        """Termos 6.7: os repasses ainda não transferidos passam a somar no máximo o que o
        livro ainda tem 'a liberar'. Se somam mais, viram `estornado` e nasce um só com o
        restante (zero: nenhum). Os valores são imutáveis no banco. Chamar na transação do
        lançamento. Devolve o novo, se nasceu; repetir não faz nada.

        O novo só continua congelado se a disputa que congelou segue aberta. `encerrando`
        (`aberta_em` da disputa sendo decidida, que o banco ainda mostra aberta) não conta."""
        pid = como_uuid(pedido_id)
        if pid is None:
            return None
        with self._banco.transacao() as con:
            # A trava do contrato (a mesma do livro) enfileira duas reduções: a segunda já lê
            # o repasse novo.
            con.execute(
                "select id from public.contratos where pedido_id = %s order by id for update",
                (pid,),
            )
            linhas = con.execute(
                "select r.id, r.contrato_id, r.etapa_id, r.profissional_id, "
                "r.valor_liquido_centavos, r.gatilho, r.status, r.liberar_em, "
                "r.provedor_transferencia_id, r.congelado_por_disputa_id, "
                "exists (select 1 from public.disputas d where d.id = r.congelado_por_disputa_id "
                "and (d.status in ('acordo', 'decidida', 'cancelada') "
                "or d.aberta_em = %s::timestamptz)) as disputa_encerrada "
                "from public.repasses r join public.contratos c on c.id = r.contrato_id "
                "where c.pedido_id = %s and r.status in ('agendado', 'congelado') "
                "order by r.criado_em, r.id for update of r",
                (encerrando, pid),
            ).fetchall()
            # Com transferência pedida ao parceiro: não se toca, e o valor dele já está tomado.
            abertos = [x for x in linhas if x["provedor_transferencia_id"] is None]
            tomado = sum(
                int(x["valor_liquido_centavos"])
                for x in linhas
                if x["provedor_transferencia_id"] is not None
            )
            resta = max(0, a_liberar_centavos - tomado)
            if sum(int(x["valor_liquido_centavos"]) for x in abertos) <= resta:
                return None
            con.execute(
                "update public.repasses set status = 'estornado' where id = any(%s)",
                ([x["id"] for x in abertos],),
            )
            if resta == 0:
                return None
            ultimo = abertos[-1]
            congelado = next(
                (
                    x
                    for x in reversed(abertos)
                    if x["status"] == "congelado" and not x["disputa_encerrada"]
                ),
                None,
            )
            novo = str(uuid4())
            con.execute(
                "insert into public.repasses (id, contrato_id, etapa_id, profissional_id, "
                "valor_bruto_centavos, taxa_centavos, valor_liquido_centavos, gatilho, status, "
                "liberar_em, congelado_por_disputa_id, chave_idempotencia) "
                "values (%s, %s, %s, %s, %s, 0, %s, %s, %s, %s, %s, %s)",
                (
                    novo,
                    ultimo["contrato_id"],
                    ultimo["etapa_id"],
                    ultimo["profissional_id"],
                    resta,
                    resta,
                    ultimo["gatilho"],
                    "congelado" if congelado else "agendado",
                    ultimo["liberar_em"],
                    congelado["congelado_por_disputa_id"] if congelado else None,
                    f"reducao/{ultimo['id']}",
                ),
            )
        return self.obter(novo)

    def congelar(self, repasse_id: str, disputa_id: str) -> None:
        with self._banco.transacao() as con:
            con.execute(
                "update public.repasses set status = 'congelado', congelado_por_disputa_id = %s "
                "where id = %s and status = 'agendado'",
                (disputa_id, repasse_id),
            )


def _uuid_ou_novo(valor: str | None) -> str:
    import uuid

    return str(uuid.UUID(valor)) if valor else str(uuid.uuid4())
