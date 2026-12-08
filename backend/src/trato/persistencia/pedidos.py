"""Pedidos no Postgres: `pedidos`, `pedido_historico`, respostas, endereço, agendamento e presença.

O pedido do domínio (`trato.pedidos.estados.Pedido`) é a visão montada de várias tabelas:
  * estado, cliente, abertura        <- `pedidos`
  * profissional, orçamento, aceite  <- `contratos`
  * janela                           <- `agendamentos` (o mais recente que não foi remarcado)
  * check-in / check-out             <- `presencas` (hora do SERVIDOR, escrita pelo gatilho)
  * conclusão, estado antes da disputa e referência do pagamento <- `pedido_historico`
  * códigos de início/conclusão      <- recalculados do segredo (ver `codigos.py`)
Cada `salvar` é UMA transação: pedido + histórico + auditoria + agendamento + presença.
"""

from __future__ import annotations

import uuid
from collections.abc import Callable, Sequence
from typing import Any

import psycopg
from psycopg.types.json import Jsonb

from trato.api.repositorios import DadosPedido, EnderecoPedido, EntregaRemota, PerguntaCategoria
from trato.api.repositorios_app import PedidoAberto
from trato.pedidos.estados import (
    Acao,
    Ator,
    Estado,
    Evento,
    Janela,
    Papel,
    Pedido,
    ProvaCheckIn,
    ProvaCheckOut,
    ProvaClienteAusente,
)
from trato.persistencia.auditoria import registrar_na_transacao
from trato.persistencia.codigos import codigo_do_agendamento, hash_do_codigo
from trato.persistencia.comum import como_uuid, exigir_uuid, para_json
from trato.persistencia.conexao import Banco
from trato.persistencia.erros import ConflitoDeEstado, DadosInvalidos, RegraDoBanco

_PARA_BANCO = {Estado.PAGO_E_RETIDO: "pago_retido"}
_DO_BANCO = {"pago_retido": Estado.PAGO_E_RETIDO}
_SEGREDOS_DA_PROVA = ("codigo_inicio", "codigo_conclusao")
_TIPO_ATOR = {
    Papel.CLIENTE: "cliente",
    Papel.PROFISSIONAL: "profissional",
    Papel.MEDIADOR: "equipe",
    Papel.SISTEMA: "sistema",
}

# Colunas explícitas (agendamentos tem colunas de hash: nada de `select *`).
_SELECT_PEDIDO = """
select p.id, p.cliente_id, p.status, p.criado_em, p.modalidade,
       c.profissional_id, c.orcamento_id, c.aceito_em, c.id as contrato_id,
       ag.id as ag_id, ag.janela_inicio, ag.janela_fim,
       ci.registrada_em as check_in_em, co.registrada_em as check_out_em,
       ca.registrada_em as cliente_ausente_em,
       (select h.ocorrida_em from public.pedido_historico h
         where h.pedido_id = p.id and h.para_status = 'concluido'
         order by h.id desc limit 1) as concluido_em,
       (select h.de_status from public.pedido_historico h
         where h.pedido_id = p.id and h.para_status = 'em_disputa'
         order by h.id desc limit 1) as antes_da_disputa,
       (select h.prova -> 'dados' ->> 'referencia_pagamento' from public.pedido_historico h
         where h.pedido_id = p.id and h.para_status = 'pago_retido'
         order by h.id desc limit 1) as referencia_pagamento,
       coalesce((select (h.prova ->> 'acao') = 'resolver_retrabalho'
                        or (h.prova -> 'dados' ->> 'sem_codigo') = 'true'
                        or (h.prova -> 'dados' ->> 'remoto_simplificado') = 'true'
         from public.pedido_historico h
         where h.pedido_id = p.id
           and h.prova ->> 'acao' in ('fazer_check_out', 'resolver_retrabalho')
         order by h.id desc limit 1), false) as check_out_sem_codigo,
       to_jsonb(p) ->> 'substitui_pedido_id' as substitui_pedido_id,
       exists (select 1 from public.auditoria a
                where a.entidade = 'pedido' and a.entidade_id = p.id
                  and a.acao = 'pedido.aberto'
                  and (a.depois ->> 'remoto_fluxo_novo') = 'true') as remoto_fluxo_novo
  from public.pedidos p
  left join public.contratos c on c.pedido_id = p.id and c.status <> 'cancelado'
  left join lateral (
      select a.id, a.janela_inicio, a.janela_fim from public.agendamentos a
       where a.contrato_id = c.id and a.status <> 'remarcado'
       order by a.criado_em desc, a.id limit 1) ag on true
  left join public.presencas ci on ci.agendamento_id = ag.id and ci.tipo = 'check_in'
  left join public.presencas co on co.agendamento_id = ag.id and co.tipo = 'check_out'
  left join public.presencas ca on ca.agendamento_id = ag.id and ca.tipo = 'cliente_ausente'
"""


def _banco(estado: Estado) -> str:
    return _PARA_BANCO.get(estado, estado.value)


def _estado(status: str) -> Estado:
    return _DO_BANCO.get(status) or Estado(status)


class PedidosPostgres:
    def __init__(self, banco: Banco, segredo_codigos: Callable[[], str]) -> None:
        self._banco = banco
        self._segredo = segredo_codigos

    # --- leitura -----------------------------------------------------------------------
    def ja_substituido(self, pedido_id: str) -> bool:
        pid = como_uuid(pedido_id)
        if pid is None:
            return False
        with self._banco.transacao() as con:
            if not con.execute(
                "select exists (select 1 from information_schema.columns where "
                "table_schema = 'public' and table_name = 'pedidos' "
                "and column_name = 'substitui_pedido_id') as tem"
            ).fetchone()["tem"]:
                return False
            return bool(
                con.execute(
                    "select exists (select 1 from public.pedidos "
                    "where substitui_pedido_id = %s) as tem",
                    (pid,),
                ).fetchone()["tem"]
            )

    def obter(self, pedido_id: str) -> Pedido | None:
        achado = como_uuid(pedido_id)
        if achado is None:
            return None
        with self._banco.transacao() as con:
            return self._carregar(con, achado)

    def travar(self, pedido_id: str) -> None:
        """Trava a linha do pedido até o fim da transação em curso (a mesma trava de `salvar`).
        Só serve dentro de `contexto.transacao()`: quem for gravar o pedido espera."""
        achado = como_uuid(pedido_id)
        if achado is None:
            return
        with self._banco.transacao() as con:
            con.execute("select 1 from public.pedidos where id = %s for update", (achado,))

    def eventos(self, pedido_id: str) -> Sequence[Evento]:
        achado = como_uuid(pedido_id)
        if achado is None:
            return ()
        with self._banco.transacao() as con:
            linhas = con.execute(
                "select pedido_id, de_status, para_status, ator_id, prova, ocorrida_em "
                "from public.pedido_historico where pedido_id = %s order by id",
                (achado,),
            ).fetchall()
        eventos = []
        for linha in linhas:
            envelope = linha["prova"] or {}
            eventos.append(
                Evento(
                    pedido_id=str(linha["pedido_id"]),
                    acao=Acao(envelope["acao"]),
                    de=_estado(linha["de_status"]),
                    para=_estado(linha["para_status"]),
                    ator=Ator(
                        Papel(envelope.get("papel", "sistema")),
                        str(linha["ator_id"]) if linha["ator_id"] else "sistema",
                    ),
                    em=linha["ocorrida_em"],
                    prova=None,  # a prova tipada não é reconstruída; o JSON fica no banco
                )
            )
        return tuple(eventos)

    def entrega_remota(self, pedido_id: str) -> EntregaRemota | None:
        achado = como_uuid(pedido_id)
        if achado is None:
            return None
        with self._banco.transacao() as con:
            linha = con.execute(
                "select ocorrida_em, prova from public.pedido_historico "
                "where pedido_id = %s and prova ->> 'acao' = 'fazer_check_out' "
                "order by id desc limit 1",
                (achado,),
            ).fetchone()
        if linha is None:
            return None
        dados = (linha["prova"] or {}).get("dados") or {}
        if not dados.get("remoto_simplificado"):
            return None
        return EntregaRemota(
            entregue_em=linha["ocorrida_em"],
            registro_entrega=dados.get("registro_entrega"),
            anexos=tuple(dados.get("anexos") or ()),
        )

    def listar_do_usuario(
        self, usuario_id: str, como_cliente: bool, limite: int = 100, offset: int = 0
    ) -> Sequence[Pedido]:
        achado = como_uuid(usuario_id)
        if achado is None:
            return ()
        limite_efetivo = max(1, min(limite, 200))
        offset_efetivo = max(0, offset)
        if como_cliente:
            filtro = "p.cliente_id = %s"
            params: tuple[Any, ...] = (achado, limite_efetivo, offset_efetivo)
        else:
            filtro = "c.profissional_id = %s and p.cliente_id <> %s"
            params = (achado, achado, limite_efetivo, offset_efetivo)
        with self._banco.transacao() as con:
            linhas = con.execute(
                f"{_SELECT_PEDIDO} where {filtro} order by p.criado_em desc limit %s offset %s",  # noqa: S608
                params,
            ).fetchall()
        return tuple(self._montar(linha) for linha in linhas)

    def categoria_aceita_remoto(self, categoria_id: str) -> bool:
        achado = como_uuid(categoria_id)
        if achado is None:
            return False
        with self._banco.transacao() as con:
            linha = con.execute(
                "select aceita_remoto from public.categorias where id = %s and ativa", (achado,)
            ).fetchone()
        return bool(linha and linha["aceita_remoto"])

    def listar_abertos(
        self, profissional_id: str, limite: int = 100, offset: int = 0
    ) -> Sequence[PedidoAberto]:
        """Pedidos abertos na categoria e na região (cidade, e bairro se o profissional fixou)
        em que o profissional atua. Sem endereço: ele só aparece depois da contratação."""
        achado = como_uuid(profissional_id)
        if achado is None:
            return ()
        limite_efetivo = max(1, min(limite, 200))
        offset_efetivo = max(0, offset)
        with self._banco.transacao() as con:
            linhas = con.execute(
                "select p.id, p.titulo, p.descricao, p.bairro, p.categoria_id, "
                "p.faixa_preco_min_centavos, p.faixa_preco_max_centavos, p.urgente, "
                "p.prazo_desejado, p.criado_em, p.local_aprox_lat, p.local_aprox_lng, "
                "p.cliente_id, p.modalidade from public.pedidos p "
                "where (p.status = 'aberto' or (p.status = 'reservado' and exists "
                "       (select 1 from public.exclusividades e where e.pedido_id = p.id "
                "          and e.profissional_id = %s and e.status = 'ativa'))) "
                "and p.cliente_id <> %s "
                # Pedido de visita recorrente: só o profissional da série vê (e orça).
                "and (not exists (select 1 from public.recorrencia_visitas rv "
                "                 where rv.pedido_id = p.id) "
                "     or exists (select 1 from public.recorrencia_visitas rv "
                "                join public.recorrencias rc on rc.id = rv.recorrencia_id "
                "                where rv.pedido_id = p.id and rc.profissional_id = %s)) "
                "and exists (select 1 from public.profissional_categorias pc "
                "            where pc.profissional_id = %s and pc.categoria_id = p.categoria_id "
                "              and pc.suspensa_em is null) "
                # Presencial: precisa atender presencial E a região. Remoto: precisa atender remoto
                # e vale de qualquer cidade.
                "and ((p.modalidade = 'presencial' "
                "      and exists (select 1 from public.perfis_profissional pf "
                "                  where pf.usuario_id = %s and pf.atende_presencial) "
                "      and exists (select 1 from public.profissional_regioes pr "
                "                  where pr.profissional_id = %s and pr.cidade_id = p.cidade_id "
                "                    and (pr.bairro is null or pr.bairro = p.bairro))) "
                "  or (p.modalidade = 'remoto' "
                "      and exists (select 1 from public.perfis_profissional pf "
                "                  where pf.usuario_id = %s and pf.atende_remoto))) "
                "order by p.criado_em desc limit %s offset %s",
                (
                    achado,
                    achado,
                    achado,
                    achado,
                    achado,
                    achado,
                    achado,
                    limite_efetivo,
                    offset_efetivo,
                ),
            ).fetchall()
        return tuple(
            PedidoAberto(
                str(l["id"]),
                l["titulo"],
                l["descricao"],
                l["bairro"],
                str(l["categoria_id"]),
                l["faixa_preco_min_centavos"],
                l["faixa_preco_max_centavos"],
                l["urgente"],
                l["prazo_desejado"],
                l["criado_em"],
                l["local_aprox_lat"],
                l["local_aprox_lng"],
                str(l["cliente_id"]),
                l["modalidade"],
            )  # fmt: skip
            for l in linhas  # noqa: E741
        )

    # --- escrita -----------------------------------------------------------------------
    def salvar(
        self, pedido: Pedido, evento: Evento | None = None, dados: DadosPedido | None = None
    ) -> Pedido:
        pid = exigir_uuid(pedido.id, "pedido")
        try:
            return self._salvar(pid, pedido, evento, dados)
        except RegraDoBanco as erro:
            if pedido.estado is Estado.AGUARDANDO_CONFIRMACAO:
                raise RegraDoBanco(
                    "O estado 'aguardando confirmação' ainda não existe no banco "
                    "(falta migration que o inclua em pedidos.status)."
                ) from erro
            raise

    def _salvar(
        self, pid: str, pedido: Pedido, evento: Evento | None, dados: DadosPedido | None
    ) -> Pedido:
        with self._banco.transacao() as con:
            # Trava a linha do pedido: duas requisições do mesmo pedido entram uma de cada vez.
            existe = con.execute(
                "select status from public.pedidos where id = %s for update", (pid,)
            ).fetchone()
            if existe is None:
                if dados is None:
                    raise DadosInvalidos(
                        "Descreva o pedido: categoria, cidade, título e descrição."
                    )
                self._inserir(con, pid, pedido, dados)
            else:
                # Compare-and-set: o estado de origem da transição tem de ser o que está gravado.
                # Se outra requisição mudou o pedido no meio, esta perde (409) em vez de gravar
                # por cima (A6).
                if evento is not None and existe["status"] != _banco(evento.de):
                    raise ConflitoDeEstado(
                        "O pedido mudou enquanto você agia. Atualize a tela e tente de novo."
                    )
                alterou = con.execute(
                    "update public.pedidos set status = %s where id = %s and status = %s",
                    (_banco(pedido.estado), pid, existe["status"]),
                ).rowcount
                if not alterou:  # pragma: no cover - a linha está travada acima
                    raise ConflitoDeEstado("O pedido mudou enquanto você agia.")
            if evento is not None:
                self._registrar_evento(con, pid, evento)
            self._sincronizar_execucao(con, pid, pedido, evento)
            salvo = self._carregar(con, pid)
        if salvo is None:  # pragma: no cover - acabou de ser gravado
            raise RegraDoBanco("O pedido não foi encontrado depois de gravar.")
        return salvo

    # --- internos ----------------------------------------------------------------------
    # --- dados descritos pelo cliente (editáveis enquanto o pedido aguarda orçamentos) --------
    def perguntas_da_categoria(self, categoria_id: str) -> list[PerguntaCategoria]:
        """Perguntas ativas da categoria, na ordem que o admin definiu."""
        cid = como_uuid(categoria_id)
        if cid is None:
            return []
        with self._banco.transacao() as con:
            linhas = con.execute(
                "select id, texto, tipo, opcoes, obrigatoria from public.categoria_perguntas "
                "where categoria_id = %s and ativa order by ordem, criado_em",
                (cid,),
            ).fetchall()
        return [
            PerguntaCategoria(
                id=str(x["id"]),
                texto=x["texto"],
                tipo=x["tipo"],
                opcoes=tuple(str(o) for o in (x["opcoes"] or []) if str(o).strip()),
                obrigatoria=bool(x["obrigatoria"]),
            )
            for x in linhas
        ]

    def respostas_do_pedido(self, pedido_id: str) -> list[tuple[str, Any]]:
        """(texto da pergunta, resposta) do que o cliente respondeu ao abrir o pedido."""
        pid = como_uuid(pedido_id)
        if pid is None:
            return []
        with self._banco.transacao() as con:
            linhas = con.execute(
                "select r.pergunta_texto, r.resposta from public.pedido_respostas r "
                "left join public.categoria_perguntas q on q.id = r.pergunta_id "
                "where r.pedido_id = %s order by q.ordem nulls last, r.pergunta_texto",
                (pid,),
            ).fetchall()
        return [(x["pergunta_texto"], x["resposta"]) for x in linhas]

    def dados_do_pedido(self, pedido_id: str) -> DadosPedido | None:
        achado = como_uuid(pedido_id)
        if achado is None:
            return None
        with self._banco.transacao() as con:
            return self._ler_dados(con, achado)

    @staticmethod
    def _tem_itens(con: psycopg.Connection[Any]) -> bool:
        linha = con.execute(
            "select to_regclass('public.pedido_itens') is not null as tem"
        ).fetchone()
        return bool(linha and linha["tem"])

    def _ler_dados(self, con: psycopg.Connection[Any], pid: str) -> DadosPedido | None:
        p = con.execute(
            "select categoria_id, cidade_id, titulo, descricao, bairro, local_aprox_lat, "
            "local_aprox_lng, prazo_desejado, faixa_preco_min_centavos, "
            "faixa_preco_max_centavos, urgente, modalidade from public.pedidos where id = %s",
            (pid,),
        ).fetchone()
        if p is None:
            return None
        e = con.execute(
            "select cep, logradouro, numero, complemento, bairro, referencia, lat, lng "
            "from public.pedidos_endereco where pedido_id = %s",
            (pid,),
        ).fetchone()
        itens: list[Any] = []
        if self._tem_itens(con):
            itens = con.execute(
                "select i.id, i.nome from public.pedido_itens pi "
                "join public.categoria_itens i on i.id = pi.item_id "
                "where pi.pedido_id = %s order by i.nome, i.id",
                (pid,),
            ).fetchall()
        return DadosPedido(
            itens=tuple((str(i["id"]), i["nome"]) for i in itens),
            categoria_id=str(p["categoria_id"]),
            cidade_id=str(p["cidade_id"]),
            titulo=p["titulo"],
            descricao=p["descricao"],
            bairro=p["bairro"],
            local_aprox_lat=p["local_aprox_lat"],
            local_aprox_lng=p["local_aprox_lng"],
            prazo_desejado=p["prazo_desejado"],
            faixa_preco_min_centavos=p["faixa_preco_min_centavos"],
            faixa_preco_max_centavos=p["faixa_preco_max_centavos"],
            urgente=p["urgente"],
            modalidade=p["modalidade"],
            endereco=None
            if e is None
            else EnderecoPedido(
                logradouro=e["logradouro"],
                numero=e["numero"],
                complemento=e["complemento"],
                bairro=e["bairro"],
                cep=e["cep"],
                referencia=e["referencia"],
                lat=e["lat"],
                lng=e["lng"],
            ),
        )

    def atualizar_dados(self, pedido_id: str, ator_id: str, novos: DadosPedido) -> DadosPedido:
        """Troca descrição, faixa de preço, prazo, urgência e endereço, com auditoria."""
        pid = exigir_uuid(pedido_id, "pedido")
        with self._banco.transacao() as con:
            antes = self._ler_dados(con, pid)
            if antes is None:
                raise DadosInvalidos("Pedido não encontrado.")
            con.execute(
                "update public.pedidos set titulo = %s, descricao = %s, bairro = %s, "
                "prazo_desejado = %s, faixa_preco_min_centavos = %s, "
                "faixa_preco_max_centavos = %s, urgente = %s where id = %s",
                (
                    novos.titulo,
                    novos.descricao,
                    novos.bairro,
                    novos.prazo_desejado,
                    novos.faixa_preco_min_centavos,
                    novos.faixa_preco_max_centavos,
                    novos.urgente,
                    pid,
                ),
            )
            e = novos.endereco
            if e is not None:
                # Sem DELETE (o papel do backend não tem): atualiza e, se não havia, insere.
                feito = con.execute(
                    "update public.pedidos_endereco set cep = %s, logradouro = %s, numero = %s, "
                    "complemento = %s, bairro = %s, referencia = %s, lat = %s, lng = %s "
                    "where pedido_id = %s",
                    (e.cep, e.logradouro, e.numero, e.complemento, e.bairro, e.referencia,
                     e.lat, e.lng, pid),
                )  # fmt: skip
                if feito.rowcount == 0:
                    con.execute(
                        "insert into public.pedidos_endereco (pedido_id, cep, logradouro, "
                        "numero, complemento, bairro, referencia, lat, lng) "
                        "values (%s, %s, %s, %s, %s, %s, %s, %s, %s)",
                        (pid, e.cep, e.logradouro, e.numero, e.complemento, e.bairro,
                         e.referencia, e.lat, e.lng),
                    )  # fmt: skip
            registrar_na_transacao(
                con,
                ator_id=ator_id,
                ator_tipo="cliente",
                acao="pedido.editado",
                entidade="pedido",
                entidade_id=pid,
                antes={"faixa_max": antes.faixa_preco_max_centavos},
                depois={"faixa_max": novos.faixa_preco_max_centavos},
            )
            return self._ler_dados(con, pid) or novos

    def _carregar(self, con: psycopg.Connection[Any], pedido_id: str) -> Pedido | None:
        linha = con.execute(
            f"{_SELECT_PEDIDO} where p.id = %s",  # noqa: S608
            (pedido_id,),
        ).fetchone()
        return self._montar(linha) if linha else None

    def _montar(self, linha: dict[str, Any]) -> Pedido:
        estado = _estado(linha["status"])
        contratado = estado is not Estado.ABERTO and linha["contrato_id"] is not None
        codigo_inicio = codigo_conclusao = None
        if linha["ag_id"] is not None:
            ag = str(linha["ag_id"])
            codigo_inicio = codigo_do_agendamento(self._segredo(), ag, "inicio")
            if linha["check_in_em"] is not None:
                codigo_conclusao = codigo_do_agendamento(self._segredo(), ag, "conclusao")
        janela = (
            Janela(linha["janela_inicio"], linha["janela_fim"])
            if linha["janela_inicio"] is not None
            else None
        )
        em_disputa = estado is Estado.EM_DISPUTA and linha["antes_da_disputa"]
        return Pedido(
            id=str(linha["id"]),
            cliente_id=str(linha["cliente_id"]),
            aberto_em=linha["criado_em"],
            estado=estado,
            profissional_id=str(linha["profissional_id"]) if contratado else None,
            orcamento_id=str(linha["orcamento_id"]) if contratado else None,
            aceito_em=linha["aceito_em"] if contratado else None,
            referencia_pagamento=linha["referencia_pagamento"],
            janela=janela,
            codigo_inicio=codigo_inicio,
            codigo_conclusao=codigo_conclusao,
            check_in_em=linha["check_in_em"],
            cliente_ausente_em=linha["cliente_ausente_em"],
            check_out_em=linha["check_out_em"],
            concluido_em=linha["concluido_em"],
            estado_antes_da_disputa=_estado(linha["antes_da_disputa"]) if em_disputa else None,
            remoto=linha["modalidade"] == "remoto",
            check_out_sem_codigo=bool(linha.get("check_out_sem_codigo")),
            substitui_pedido_id=(
                str(linha["substitui_pedido_id"]) if linha.get("substitui_pedido_id") else None
            ),
            remoto_fluxo_novo=bool(linha.get("remoto_fluxo_novo")),
        )

    def _inserir(
        self, con: psycopg.Connection[Any], pid: str, pedido: Pedido, d: DadosPedido
    ) -> None:
        # Resolve categoria: se não for UUID direto, busca por slug/nome ou primeira ativa
        cat_uuid = como_uuid(d.categoria_id)
        if (
            cat_uuid
            and con.execute("select 1 from public.categorias where id = %s", (cat_uuid,)).fetchone()
        ):
            categoria = cat_uuid
        else:
            cat_slug = str(d.categoria_id or "").strip().lower()
            cat_row = con.execute(
                "select id from public.categorias where lower(slug) = %s "
                "or lower(replace(nome, ' ', '-')) = %s or lower(nome) = %s limit 1",
                (cat_slug, cat_slug, cat_slug),
            ).fetchone()
            if cat_row:
                categoria = str(cat_row["id"])
            else:
                cat_padrao = con.execute(
                    "select id from public.categorias where ativa order by ordem, nome limit 1"
                ).fetchone()
                categoria = (
                    str(cat_padrao["id"])
                    if cat_padrao
                    else exigir_uuid(d.categoria_id, "categoria")
                )

        # Resolve cidade: se não for UUID direto, busca por slug/nome ou primeira ativa
        cid_uuid = como_uuid(d.cidade_id)
        if (
            cid_uuid
            and con.execute("select 1 from public.cidades where id = %s", (cid_uuid,)).fetchone()
        ):
            cidade = cid_uuid
        else:
            cid_slug = str(d.cidade_id or "").strip().lower()
            cid_row = con.execute(
                "select id from public.cidades where lower(replace(nome, ' ', '-')) = %s "
                "or lower(nome) = %s or lower(replace(nome, ' ', '')) = %s limit 1",
                (cid_slug, cid_slug, cid_slug),
            ).fetchone()
            if cid_row:
                cidade = str(cid_row["id"])
            else:
                cid_padrao = con.execute(
                    "select id from public.cidades where ativa order by nome limit 1"
                ).fetchone()
                cidade = str(cid_padrao["id"]) if cid_padrao else exigir_uuid(d.cidade_id, "cidade")

        extra_col, extra_ph, extra_val = "", "", ()
        if (
            pedido.substitui_pedido_id is not None
            and con.execute(
                "select exists (select 1 from information_schema.columns where "
                "table_schema = 'public' and table_name = 'pedidos' "
                "and column_name = 'substitui_pedido_id') as tem"
            ).fetchone()["tem"]
        ):
            extra_col, extra_ph = ", substitui_pedido_id", ", %s"
            extra_val = (exigir_uuid(pedido.substitui_pedido_id, "pedido substituído"),)
        con.execute(
            "insert into public.pedidos (id, cliente_id, categoria_id, cidade_id, bairro, "  # noqa: S608
            "local_aprox_lat, local_aprox_lng, titulo, descricao, prazo_desejado, "
            "faixa_preco_min_centavos, faixa_preco_max_centavos, urgente, status, criado_em, "
            f"modalidade{extra_col}) "
            f"values (%s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s{extra_ph})",
            (
                pid,
                exigir_uuid(pedido.cliente_id, "cliente"),
                categoria,
                cidade,
                d.bairro,
                d.local_aprox_lat,
                d.local_aprox_lng,
                d.titulo,
                d.descricao,
                d.prazo_desejado,
                d.faixa_preco_min_centavos,
                d.faixa_preco_max_centavos,
                d.urgente,
                _banco(pedido.estado),
                pedido.aberto_em,
                "remoto" if d.modalidade == "remoto" else "presencial",
                *extra_val,
            ),
        )
        for resposta in d.respostas:
            p_uuid = como_uuid(resposta.pergunta_id)
            if not p_uuid:
                continue
            pergunta = con.execute(
                "select texto from public.categoria_perguntas "
                "where id = %s and categoria_id = %s and ativa",
                (p_uuid, categoria),
            ).fetchone()
            if pergunta is None:
                raise DadosInvalidos("Uma das perguntas não existe nesta categoria.")
            con.execute(
                "insert into public.pedido_respostas (pedido_id, pergunta_id, pergunta_texto, "
                "resposta) values (%s, %s, %s, %s)",
                (pid, p_uuid, pergunta["texto"], Jsonb(resposta.resposta)),
            )
        if d.itens:
            if not self._tem_itens(con):
                raise DadosInvalidos("A escolha de itens ainda não está disponível.")
            try:
                for item_id, _ in d.itens:
                    con.execute(
                        "insert into public.pedido_itens (pedido_id, item_id) values (%s, %s)",
                        (pid, exigir_uuid(item_id, "item")),
                    )
            except psycopg.errors.CheckViolation as erro:
                # Gatilho do banco: o catálogo mudou entre a conferência e a gravação.
                if not any(c in str(erro) for c in ("item_de_outro_servico", "item_inativo")):
                    raise
                raise DadosInvalidos("Um dos itens não está disponível neste serviço.") from erro
        e = d.endereco
        if e is not None:
            con.execute(
                "insert into public.pedidos_endereco (pedido_id, cep, logradouro, numero, "
                "complemento, bairro, referencia, lat, lng) "
                "values (%s, %s, %s, %s, %s, %s, %s, %s, %s)",
                (pid, e.cep, e.logradouro, e.numero, e.complemento, e.bairro, e.referencia,
                 e.lat, e.lng),
            )  # fmt: skip
        registrar_na_transacao(
            con,
            ator_id=pedido.cliente_id,
            ator_tipo="cliente",
            acao="pedido.aberto",
            entidade="pedido",
            entidade_id=pid,
            depois={
                "status": _banco(pedido.estado),
                "categoria_id": categoria,
                **({"remoto_fluxo_novo": True} if pedido.remoto_fluxo_novo else {}),
            },
        )

    def _registrar_evento(self, con: psycopg.Connection[Any], pid: str, ev: Evento) -> None:
        sistema = ev.ator.papel is Papel.SISTEMA
        ator_id = None if sistema else exigir_uuid(ev.ator.id, "ator")
        dados = para_json(ev.prova)
        if isinstance(dados, dict):
            if (
                any(k in dados for k in _SEGREDOS_DA_PROVA)
                and not dados.get("remoto_simplificado")
                and not dados.get("sem_codigo")
            ):
                dados["codigo_validado"] = True
            for chave in _SEGREDOS_DA_PROVA:  # o código nunca é gravado em claro
                dados.pop(chave, None)
        envelope = {"acao": ev.acao.value, "papel": ev.ator.papel.value, "dados": dados}
        con.execute(
            "insert into public.pedido_historico (pedido_id, de_status, para_status, ator_id, "
            "motivo, prova, ocorrida_em) values (%s, %s, %s, %s, %s, %s, %s)",
            (
                pid,
                _banco(ev.de),
                _banco(ev.para),
                ator_id,
                dados.get("motivo") if isinstance(dados, dict) else None,
                Jsonb(envelope),
                ev.em,
            ),
        )
        registrar_na_transacao(
            con,
            ator_id=ator_id,
            ator_tipo=_TIPO_ATOR[ev.ator.papel],
            acao=f"pedido.{ev.acao.value}",
            entidade="pedido",
            entidade_id=pid,
            antes={"status": _banco(ev.de)},
            depois={"status": _banco(ev.para)},
        )

    def _sincronizar_execucao(
        self, con: psycopg.Connection[Any], pid: str, pedido: Pedido, ev: Evento | None
    ) -> None:
        """Agendamento (janela e códigos) e presenças (check-in/out) do pedido."""
        if pedido.janela is None:
            return
        contrato = con.execute(
            "select id from public.contratos where pedido_id = %s and status <> 'cancelado'",
            (pid,),
        ).fetchone()
        if contrato is None:
            raise RegraDoBanco("O pedido ainda não tem contrato para agendar.")
        segredo = self._segredo()
        atual = con.execute(
            "select id, janela_inicio, janela_fim, status from public.agendamentos "
            "where contrato_id = %s and status <> 'remarcado' "
            "order by criado_em desc, id limit 1",
            (contrato["id"],),
        ).fetchone()
        j = pedido.janela
        if atual is None or (atual["janela_inicio"], atual["janela_fim"]) != (j.inicio, j.fim):
            novo = str(uuid.uuid4())
            codigo = codigo_do_agendamento(segredo, novo, "inicio")
            con.execute(
                "insert into public.agendamentos (id, contrato_id, data, janela_inicio, "
                "janela_fim, status, remarcado_de, codigo_inicio_hash) "
                "values (%s, %s, %s, %s, %s, 'confirmado', %s, %s)",
                (
                    novo,
                    contrato["id"],
                    j.inicio.date(),
                    j.inicio,
                    j.fim,
                    atual["id"] if atual else None,
                    hash_do_codigo(segredo, novo, "inicio", codigo),
                ),
            )
            if atual is not None:
                con.execute(
                    "update public.agendamentos set status = 'remarcado' where id = %s",
                    (atual["id"],),
                )
            atual = {"id": novo, "status": "confirmado"}
        ag = str(atual["id"])

        if ev is not None and pedido.check_in_em and isinstance(ev.prova, ProvaCheckIn):
            self._presenca(
                con,
                pid,
                ag,
                "check_in",
                ev,
                ev.prova.foto,
                ev.prova.localizacao,
                codigo_validado=not ev.prova.remoto_simplificado,
            )
            conclusao = codigo_do_agendamento(segredo, ag, "conclusao")
            con.execute(
                "update public.agendamentos set codigo_conclusao_hash = %s where id = %s",
                (hash_do_codigo(segredo, ag, "conclusao", conclusao), ag),
            )
        if (
            ev is not None
            and ev.acao is Acao.REGISTRAR_CLIENTE_AUSENTE
            and pedido.cliente_ausente_em
            and isinstance(ev.prova, ProvaClienteAusente)
        ):
            self._presenca(
                con,
                pid,
                ag,
                "cliente_ausente",
                ev,
                ev.prova.foto,
                ev.prova.localizacao,
                codigo_validado=False,
            )
        if ev is not None and pedido.check_out_em and isinstance(ev.prova, ProvaCheckOut):
            self._presenca(
                con,
                pid,
                ag,
                "check_out",
                ev,
                ev.prova.foto_final,
                None,
                codigo_validado=not ev.prova.remoto_simplificado,
            )

        if ev is not None and ev.acao is Acao.REGISTRAR_AUSENCIA:
            alvo = "nao_compareceu"
        elif pedido.estado is Estado.CANCELADO:
            alvo = "cancelado"
        elif pedido.check_out_em:
            alvo = "realizado"
        else:
            alvo = "confirmado"
        if str(atual["status"]) != alvo:
            con.execute("update public.agendamentos set status = %s where id = %s", (alvo, ag))

    def _presenca(
        self,
        con: psycopg.Connection[Any],
        pid: str,
        ag: str,
        tipo: str,
        ev: Evento,
        foto: Any,
        local: Any,
        *,
        codigo_validado: bool = True,
    ) -> None:
        # A hora da presença é a do servidor (gatilho); a do aparelho fica só como referência.
        ator = exigir_uuid(ev.ator.id, "ator")
        lat = local.latitude if local else None
        lng = local.longitude if local else None
        midia_id: Any = None
        if foto is not None:
            midia_uuid = como_uuid(foto.arquivo_id)
            if midia_uuid is not None:
                existente = con.execute(
                    "select id from public.midias where id = %s and pedido_id = %s",
                    (midia_uuid, pid),
                ).fetchone()
                if existente is not None:
                    midia_id = existente["id"]
            if midia_id is None:
                midia = con.execute(
                    "insert into public.midias (pedido_id, enviada_por, finalidade, storage_path, "
                    "capturada_em, lat, lng) values (%s, %s, %s, %s, %s, %s, %s) returning id",
                    (
                        pid,
                        ator,
                        "checkout" if tipo == "check_out" else "checkin",
                        foto.arquivo_id,
                        foto.tirada_em,
                        lat,
                        lng,
                    ),
                ).fetchone()
                midia_id = midia["id"]
        con.execute(
            "insert into public.presencas (agendamento_id, tipo, registrada_por, lat, lng, "
            "foto_midia_id, codigo_validado) values (%s, %s, %s, %s, %s, %s, %s)",
            (ag, tipo, ator, lat, lng, midia_id, codigo_validado),
        )
