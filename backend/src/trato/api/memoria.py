"""Repositórios em memória, para testes e desenvolvimento. Não são o armazenamento real."""

from __future__ import annotations

import threading
import uuid
from collections.abc import Callable, Iterator, Mapping, Sequence
from contextlib import contextmanager
from dataclasses import replace
from datetime import UTC, datetime
from typing import Any

from trato.api.repositorios import (
    ConfigApi,
    Contrato,
    DadosPedido,
    EntregaRemota,
    EtapaProposta,
    EventoWebhook,
    ItemOrcamento,
    Orcamento,
    PerguntaCategoria,
    Repasse,
)
from trato.api.repositorios_app import (
    ItemDoOrcamento,
    OrcamentoDetalhe,
    OrcamentoDoPedido,
    OrcamentoDoProfissional,
    PedidoAberto,
    PrimeiroEnvio,
)
from trato.disputas import Disputa
from trato.financeiro.ledger import Conta, Lancamento, Livro, SaldoPedido
from trato.garantias import Garantia, Retrabalho
from trato.pagamentos.idempotencia import RegistroEventosEmMemoria
from trato.pedidos.estados import Acao, Estado, Evento, Pedido
from trato.persistencia.erros import (
    ConflitoDeEstado,
    DadosInvalidos,
    Duplicado,
    RegraDoBanco,
)


class PedidosEmMemoria:
    def __init__(self) -> None:
        self._pedidos: dict[str, Pedido] = {}
        self._eventos: dict[str, list[Evento]] = {}
        self._dados: dict[str, DadosPedido] = {}
        # Quem tem a exclusividade ativa do pedido (ligado pelo Contexto).
        self._exclusivo_de = lambda _pedido_id: None
        # Dono (profissional da série) do pedido de visita recorrente, se for um (ligado pelo
        # Contexto).
        self._visita_de = lambda _pedido_id: None
        # Mesma garantia do Postgres (`for update` + estado esperado): duas ações do mesmo
        # pedido entram uma de cada vez e quem chega depois leva 409.
        self._trava = threading.RLock()

    def vincular_exclusividades(self, quem: Any) -> None:
        self._exclusivo_de = quem

    def vincular_visitas_recorrentes(self, quem: Any) -> None:
        self._visita_de = quem

    def ja_substituido(self, pedido_id: str) -> bool:
        with self._trava:
            return any(p.substitui_pedido_id == pedido_id for p in self._pedidos.values())

    def obter(self, pedido_id: str) -> Pedido | None:
        return self._pedidos.get(pedido_id)

    def salvar(
        self, pedido: Pedido, evento: Evento | None = None, dados: DadosPedido | None = None
    ) -> Pedido:
        with self._trava:
            atual = self._pedidos.get(pedido.id)
            if evento is not None and atual is not None and atual.estado is not evento.de:
                raise ConflitoDeEstado(
                    "O pedido mudou enquanto você agia. Atualize a tela e tente de novo."
                )
            self._pedidos[pedido.id] = pedido
            if dados is not None:
                self._dados.setdefault(pedido.id, dados)
            lista = self._eventos.setdefault(pedido.id, [])
            if evento is not None:
                lista.append(evento)
            return pedido

    def eventos(self, pedido_id: str) -> Sequence[Evento]:
        return tuple(self._eventos.get(pedido_id, ()))

    def entrega_remota(self, pedido_id: str) -> EntregaRemota | None:
        for ev in reversed(self._eventos.get(pedido_id, ())):
            if ev.acao is Acao.FAZER_CHECK_OUT and getattr(ev.prova, "remoto_simplificado", False):
                return EntregaRemota(
                    entregue_em=ev.em,
                    registro_entrega=getattr(ev.prova, "registro_entrega", None),
                    anexos=tuple(getattr(ev.prova, "anexos", ()) or ()),
                )
        return None

    def dados_do_pedido(self, pedido_id: str) -> DadosPedido | None:
        return self._dados.get(pedido_id)

    def atualizar_dados(self, pedido_id: str, ator_id: str, novos: DadosPedido) -> DadosPedido:
        if pedido_id not in self._pedidos:
            raise DadosInvalidos("Pedido não encontrado.")
        self._dados[pedido_id] = novos
        return novos

    def listar_do_usuario(
        self, usuario_id: str, como_cliente: bool, limite: int = 100, offset: int = 0
    ) -> Sequence[Pedido]:
        if como_cliente:
            achados = [p for p in self._pedidos.values() if p.cliente_id == usuario_id]
        else:
            achados = [
                p
                for p in self._pedidos.values()
                if p.profissional_id == usuario_id and p.cliente_id != usuario_id
            ]
        ordenados = sorted(achados, key=lambda p: p.aberto_em, reverse=True)
        return ordenados[offset : offset + limite]

    # Categorias em que o admin liberou o remoto (a memória não tem catálogo: os testes ligam aqui).
    categorias_remotas: set[str] = set()

    # Perguntas por categoria (os testes ligam aqui).
    perguntas: dict[str, list[PerguntaCategoria]] = {}

    def perguntas_da_categoria(self, categoria_id: str) -> list[PerguntaCategoria]:
        return list(self.perguntas.get(categoria_id, []))

    def respostas_do_pedido(self, pedido_id: str) -> list[tuple[str, Any]]:
        dados = self._dados.get(pedido_id)
        if dados is None:
            return []
        textos = {q.id: q.texto for q in self.perguntas.get(dados.categoria_id, [])}
        return [
            (textos[r.pergunta_id], r.resposta) for r in dados.respostas if r.pergunta_id in textos
        ]

    def categoria_aceita_remoto(self, categoria_id: str) -> bool:
        return categoria_id in self.categorias_remotas

    def listar_abertos(
        self, profissional_id: str, limite: int = 100, offset: int = 0
    ) -> Sequence[PedidoAberto]:
        abertos = [
            p
            for p in self._pedidos.values()
            if p.cliente_id != profissional_id
            and self._visita_de(p.id) in (None, profissional_id)  # visita recorrente: só a série
            and (
                p.estado is Estado.ABERTO
                or (p.estado is Estado.RESERVADO and self._exclusivo_de(p.id) == profissional_id)
            )
        ]
        abertos.sort(key=lambda p: p.aberto_em, reverse=True)
        saida = []
        for p in abertos[offset : offset + limite]:
            d = self._dados.get(p.id)
            saida.append(
                PedidoAberto(
                    id=p.id,
                    titulo=d.titulo if d else "Pedido",
                    descricao=d.descricao if d else "",
                    bairro=d.bairro if d else None,
                    categoria_id=d.categoria_id if d else None,
                    faixa_preco_min_centavos=d.faixa_preco_min_centavos if d else None,
                    faixa_preco_max_centavos=d.faixa_preco_max_centavos if d else None,
                    urgente=d.urgente if d else False,
                    prazo_desejado=d.prazo_desejado if d else None,
                    aberto_em=p.aberto_em,
                    local_aprox_lat=d.local_aprox_lat if d else None,
                    local_aprox_lng=d.local_aprox_lng if d else None,
                    cliente_id=p.cliente_id,
                    modalidade="remoto" if p.remoto else "presencial",
                )
            )
        return tuple(saida)


class OrcamentosEmMemoria:
    def __init__(self, orcamentos: Sequence[Orcamento] = ()) -> None:
        self._itens = {o.id: o for o in orcamentos}
        self._detalhes: dict[str, OrcamentoDetalhe] = {}
        for o in orcamentos:
            self._detalhes[o.id] = OrcamentoDetalhe(
                id=o.id,
                pedido_id=o.pedido_id,
                profissional_id=o.profissional_id,
                profissional_nome=None,
                versao=1,
                status="enviado",
                valor_centavos=o.valor_centavos,
                prazo_execucao_dias=None,
                validade_ate=None,
                garantia_dias=None,
                fora_do_escopo=None,
                sinal_material_centavos=None,
                observacoes=None,
                enviado_em=None,
                itens=(),
            )

    def adicionar(self, orcamento: Orcamento, detalhe: OrcamentoDetalhe | None = None) -> None:
        self._itens[orcamento.id] = orcamento
        if detalhe is not None:
            self._detalhes[orcamento.id] = detalhe
        elif orcamento.id not in self._detalhes:
            self._detalhes[orcamento.id] = OrcamentoDetalhe(
                id=orcamento.id,
                pedido_id=orcamento.pedido_id,
                profissional_id=orcamento.profissional_id,
                profissional_nome=None,
                versao=1,
                status="enviado",
                valor_centavos=orcamento.valor_centavos,
                prazo_execucao_dias=None,
                validade_ate=None,
                garantia_dias=None,
                fora_do_escopo=None,
                sinal_material_centavos=None,
                observacoes=None,
                enviado_em=None,
                itens=(),
            )

    def obter(self, orcamento_id: str) -> Orcamento | None:
        return self._itens.get(orcamento_id)

    def do_profissional(self, profissional_id: str) -> Sequence[OrcamentoDoProfissional]:
        ultimos: dict[str, OrcamentoDetalhe] = {}
        for d in self._detalhes.values():
            if d.profissional_id != profissional_id or d.status not in (
                "enviado",
                "aceito",
                "recusado",
            ):
                continue
            atual = ultimos.get(d.pedido_id)
            if atual is None or d.versao > atual.versao:
                ultimos[d.pedido_id] = d
        ordenados = sorted(ultimos.values(), key=lambda d: (d.enviado_em is None, d.id))
        return tuple(
            OrcamentoDoProfissional(
                d.id,
                d.pedido_id,
                d.versao,
                d.valor_centavos,
                d.status,
                d.enviado_em,
                d.prazo_execucao_dias,
            )
            for d in ordenados
        )

    def primeiros_envios(self, profissional_id: str, desde: datetime) -> Sequence[PrimeiroEnvio]:
        """Por pedido, o PRIMEIRO envio do profissional (qualquer versão), se for de `desde` em
        diante. Rascunho (sem `enviado_em`) não conta. A criação do pedido o chamador completa."""
        primeiros: dict[str, datetime] = {}
        for d in self._detalhes.values():
            if d.profissional_id != profissional_id or d.enviado_em is None:
                continue
            atual = primeiros.get(d.pedido_id)
            if atual is None or d.enviado_em < atual:
                primeiros[d.pedido_id] = d.enviado_em
        return tuple(
            PrimeiroEnvio(pedido_id, envio)
            for pedido_id, envio in sorted(primeiros.items())
            if envio >= desde
        )

    def do_pedido(self, pedido_id: str) -> Sequence[OrcamentoDoPedido]:
        if self._detalhes:
            achados_det = [
                d
                for d in self._detalhes.values()
                if d.pedido_id == pedido_id and d.status in ("enviado", "aceito")
            ]
            achados_det.sort(key=lambda d: (d.valor_centavos, d.id))
            return tuple(
                OrcamentoDoPedido(
                    d.id,
                    d.profissional_id,
                    d.profissional_nome,
                    d.versao,
                    d.valor_centavos,
                    d.prazo_execucao_dias,
                    d.garantia_dias,
                    d.observacoes,
                    d.enviado_em,
                )
                for d in achados_det
            )
        achados = [o for o in self._itens.values() if o.pedido_id == pedido_id]
        achados.sort(key=lambda o: (o.valor_centavos, o.id))
        return tuple(
            OrcamentoDoPedido(
                o.id, o.profissional_id, None, 1, o.valor_centavos, None, None, None, None
            )
            for o in achados
        )

    def detalhe(self, orcamento_id: str) -> OrcamentoDetalhe | None:
        det = self._detalhes.get(orcamento_id)
        if det is not None:
            if det.status == "rascunho":
                return None
            return det
        o = self._itens.get(orcamento_id)
        if o is None:
            return None
        return OrcamentoDetalhe(
            o.id,
            o.pedido_id,
            o.profissional_id,
            None,
            1,
            "enviado",
            o.valor_centavos,
            None,
            None,
            None,
            None,
            None,
            None,
            None,
        )

    def enviar(
        self,
        *,
        pedido_id: str,
        profissional_id: str,
        itens: Sequence[ItemOrcamento],
        agora: datetime,
        etapas: Sequence[EtapaProposta] = (),
        prazo_execucao_dias: int | None = None,
        validade_ate: datetime | None = None,
        garantia_dias: int | None = None,
        fora_do_escopo: str | None = None,
        sinal_material_centavos: int | None = None,
        observacoes: str | None = None,
    ) -> str:
        if not itens:
            raise DadosInvalidos("O orçamento precisa de ao menos um item.")
        novo_id = str(uuid.uuid4())
        total = sum(i.total_centavos for i in itens)

        versoes_anteriores = [
            d.versao
            for d in self._detalhes.values()
            if d.pedido_id == pedido_id and d.profissional_id == profissional_id
        ]
        versao = max(versoes_anteriores, default=0) + 1

        for o_id, det in list(self._detalhes.items()):
            if (
                det.pedido_id == pedido_id
                and det.profissional_id == profissional_id
                and det.status == "enviado"
            ):
                self._detalhes[o_id] = OrcamentoDetalhe(
                    id=det.id,
                    pedido_id=det.pedido_id,
                    profissional_id=det.profissional_id,
                    profissional_nome=det.profissional_nome,
                    versao=det.versao,
                    status="substituido",
                    valor_centavos=det.valor_centavos,
                    prazo_execucao_dias=det.prazo_execucao_dias,
                    validade_ate=det.validade_ate,
                    garantia_dias=det.garantia_dias,
                    fora_do_escopo=det.fora_do_escopo,
                    sinal_material_centavos=det.sinal_material_centavos,
                    observacoes=det.observacoes,
                    enviado_em=det.enviado_em,
                    itens=det.itens,
                )

        itens_tupla = tuple(
            ItemDoOrcamento(
                tipo=i.tipo,
                descricao=i.descricao,
                quantidade=str(i.quantidade),
                valor_unitario_centavos=i.valor_unitario_centavos,
                total_centavos=i.total_centavos,
            )
            for i in itens
        )

        detalhe = OrcamentoDetalhe(
            id=novo_id,
            pedido_id=pedido_id,
            profissional_id=profissional_id,
            profissional_nome=None,
            versao=versao,
            status="enviado",
            valor_centavos=total,
            prazo_execucao_dias=prazo_execucao_dias,
            validade_ate=validade_ate,
            garantia_dias=garantia_dias,
            fora_do_escopo=fora_do_escopo,
            sinal_material_centavos=sinal_material_centavos,
            observacoes=observacoes,
            enviado_em=agora,
            itens=itens_tupla,
        )
        self._detalhes[novo_id] = detalhe
        self._itens[novo_id] = Orcamento(
            id=novo_id,
            pedido_id=pedido_id,
            profissional_id=profissional_id,
            valor_centavos=total,
            categoria_id="cat_demo",
        )
        return novo_id

    def aceitar_e_recusar_outros(
        self, pedido_id: str, orcamento_aceito_id: str
    ) -> tuple[tuple[str, str], ...]:
        """Marca o orçamento aceito como `aceito` e os outros `enviado` do pedido como `recusado`.
        Devolve `(orcamento_id, profissional_id)` dos realmente recusados agora."""
        recusados: list[tuple[str, str]] = []
        for o_id, det in list(self._detalhes.items()):
            if det.pedido_id != pedido_id or det.status != "enviado":
                continue
            novo_status = "aceito" if o_id == orcamento_aceito_id else "recusado"
            self._detalhes[o_id] = replace(det, status=novo_status)
            if novo_status == "recusado":
                recusados.append((det.id, det.profissional_id))
        return tuple(recusados)

    def expirar_aceito(self, orcamento_id: str) -> None:
        det = self._detalhes.get(orcamento_id)
        if det is not None and det.status == "aceito":
            self._detalhes[orcamento_id] = replace(det, status="expirado")

    def recusar(self, pedido_id: str, orcamento_id: str) -> bool:
        det = self._detalhes.get(orcamento_id)
        if det is not None:
            if det.pedido_id != pedido_id or det.status != "enviado":
                return False
            self._detalhes[orcamento_id] = OrcamentoDetalhe(
                id=det.id,
                pedido_id=det.pedido_id,
                profissional_id=det.profissional_id,
                profissional_nome=det.profissional_nome,
                versao=det.versao,
                status="recusado",
                valor_centavos=det.valor_centavos,
                prazo_execucao_dias=det.prazo_execucao_dias,
                validade_ate=det.validade_ate,
                garantia_dias=det.garantia_dias,
                fora_do_escopo=det.fora_do_escopo,
                sinal_material_centavos=det.sinal_material_centavos,
                observacoes=det.observacoes,
                enviado_em=det.enviado_em,
                itens=det.itens,
            )
            return True
        o = self._itens.get(orcamento_id)
        if o is None or o.pedido_id != pedido_id:
            return False
        self._detalhes[orcamento_id] = OrcamentoDetalhe(
            id=o.id,
            pedido_id=o.pedido_id,
            profissional_id=o.profissional_id,
            profissional_nome=None,
            versao=1,
            status="recusado",
            valor_centavos=o.valor_centavos,
            prazo_execucao_dias=None,
            validade_ate=None,
            garantia_dias=None,
            fora_do_escopo=None,
            sinal_material_centavos=None,
            observacoes=None,
            enviado_em=None,
            itens=(),
        )
        return True


class ContratosEmMemoria:
    def __init__(self, orcamentos: OrcamentosEmMemoria | None = None) -> None:
        self._itens: dict[str, Contrato] = {}  # só o vigente de cada pedido
        self._cancelados: list[Contrato] = []
        self._orcamentos = orcamentos
        # O contexto liga: retrato das regras no aceite (o Postgres grava `regras_aplicadas`).
        self.regras_no_aceite: Callable[[], Mapping[str, Any]] | None = None

    def obter_do_pedido(self, pedido_id: str) -> Contrato | None:
        return self._itens.get(pedido_id)

    def pode_encerrar_por_pagamento_expirado(self, pedido_id: str) -> bool:
        return pedido_id in self._itens

    def encerrar_por_pagamento_expirado(self, pedido_id: str) -> bool:
        """Quem chama garante que não há dinheiro no contrato (o banco confere de novo)."""
        atual = self._itens.pop(pedido_id, None)
        if atual is None:
            return False
        self._cancelados.append(atual)
        if self._orcamentos is not None:
            self._orcamentos.expirar_aceito(atual.orcamento_id)
        return True

    def salvar(self, contrato: Contrato) -> tuple[tuple[str, str], ...]:
        """Como no banco: um contrato vigente por pedido, e só de orçamento enviado."""
        existente = self._itens.get(contrato.pedido_id)
        if existente is not None:
            if existente.orcamento_id != contrato.orcamento_id:
                raise Duplicado("Este pedido já tem contrato com outro orçamento.")
            self._itens[contrato.pedido_id] = replace(contrato, regras=existente.regras)
            return ()
        if self._orcamentos is not None:
            detalhe = self._orcamentos.detalhe(contrato.orcamento_id)
            # (os testes reaproveitam um id entre pedidos: só vale o detalhe deste pedido)
            if (
                detalhe is not None
                and detalhe.pedido_id == contrato.pedido_id
                and detalhe.status != "enviado"
            ):
                raise RegraDoBanco("Só um orçamento enviado pode ser aceito.")
        if contrato.regras is None and self.regras_no_aceite is not None:
            contrato = replace(contrato, regras=self.regras_no_aceite())
        self._itens[contrato.pedido_id] = contrato
        if self._orcamentos is None:
            return ()
        return self._orcamentos.aceitar_e_recusar_outros(contrato.pedido_id, contrato.orcamento_id)


class LedgerEmMemoria:
    """Usa o `Livro` das regras puras (só inclusão, partidas dobradas, idempotente)."""

    def __init__(self, livro: Livro | None = None) -> None:
        self._livro = livro or Livro()
        self._trava = threading.Lock()

    @property
    def livro(self) -> Livro:
        return self._livro

    def lancar_varios(self, lancamentos: Sequence[Lancamento]) -> Sequence[Lancamento]:
        with self._trava:
            return self._livro.lancar_varios(lancamentos)

    def lancamentos(self, pedido_id: str | None = None) -> Sequence[Lancamento]:
        todos = self._livro.lancamentos
        return todos if pedido_id is None else tuple(i for i in todos if i.pedido_id == pedido_id)

    def saldo_da_conta(self, conta: Conta, pedido_id: str | None = None) -> int:
        return self._livro.saldo(conta, pedido_id)

    def saldos_pedido(self, pedido_id: str, profissional_id: str | None) -> SaldoPedido:
        return self._livro.saldos_pedido(pedido_id, profissional_id)


class DisputasEmMemoria:
    def __init__(self) -> None:
        self._itens: dict[str, Disputa] = {}
        self._evidencias: dict[str, list[dict[str, Any]]] = {}

    def obter(self, pedido_id: str) -> Disputa | None:
        return self._itens.get(pedido_id)

    def salvar(self, pedido_id: str, disputa: Disputa) -> None:
        self._itens[pedido_id] = disputa

    def listar(self) -> list[tuple[str, Disputa]]:
        return list(self._itens.items())

    def registrar_evidencias(
        self, pedido_id: str, autor_id: str, itens: list[tuple[str, str | None, str | None]]
    ) -> None:
        atual = self._itens.get(pedido_id)
        for tipo, texto, midia in itens:
            self._evidencias.setdefault(pedido_id, []).append(
                {
                    "disputa_aberta_em": atual.aberta_em if atual else None,
                    "tipo": tipo,
                    "texto": texto,
                    "midia_id": midia,
                    "autor_id": autor_id,
                    "em": datetime.now(UTC),
                }
            )

    def evidencias(self, pedido_id: str) -> list[dict[str, Any]]:
        return list(self._evidencias.get(pedido_id, []))

    def propostas(self, pedido_id: str) -> list[str]:
        """Textos de `proposta_retorno` da disputa atual, do mais antigo para o mais novo."""
        atual = self._itens.get(pedido_id)
        return [
            e["texto"]
            for e in self._evidencias.get(pedido_id, [])
            if e["tipo"] == "proposta_retorno"
            and atual is not None
            and e["disputa_aberta_em"] == atual.aberta_em
        ]


class GarantiasEmMemoria:
    def __init__(self) -> None:
        self._garantias: dict[str, Garantia] = {}
        self._retrabalhos: dict[str, list[Retrabalho]] = {}

    def obter_garantia(self, pedido_id: str) -> Garantia | None:
        return self._garantias.get(pedido_id)

    def salvar_garantia(self, pedido_id: str, garantia: Garantia) -> None:
        self._garantias[pedido_id] = garantia

    def retrabalhos(self, pedido_id: str) -> Sequence[Retrabalho]:
        return tuple(self._retrabalhos.get(pedido_id, ()))

    def salvar_retrabalho(self, pedido_id: str, retrabalho: Retrabalho) -> None:
        """Abre o retrabalho ou, se já existe (mesma hora de abertura), grava a nova situação."""
        lista = self._retrabalhos.setdefault(pedido_id, [])
        for i, atual in enumerate(lista):
            if atual.aberto_em == retrabalho.aberto_em:
                lista[i] = retrabalho
                return
        lista.append(retrabalho)


class EventosWebhookEmMemoria(RegistroEventosEmMemoria):
    def __init__(self) -> None:
        super().__init__()
        self._eventos: list[EventoWebhook] = []
        self._revisao: list[tuple[EventoWebhook, str]] = []

    def registrar(self, evento: EventoWebhook) -> None:
        self._eventos.append(evento)

    def descartar(self, evento: EventoWebhook) -> None:
        self._eventos = [e for e in self._eventos if e is not evento]

    def marcar_revisao(self, evento: EventoWebhook, motivo: str) -> None:
        self._revisao.append((evento, motivo))

    def em_revisao(self) -> Sequence[tuple[EventoWebhook, str]]:
        return tuple(self._revisao)

    def listar(self) -> Sequence[EventoWebhook]:
        return tuple(self._eventos)


class ConfigEmMemoria:
    def __init__(self, config: ConfigApi) -> None:
        self._config = config
        self.parametros: dict[str, int] = {}  # publicados que não estão em `ConfigApi`

    def carregar(self) -> ConfigApi:
        return self._config

    def parametro_inteiro(self, chave: str) -> int | None:
        return self.parametros.get(chave)


class RepassesEmMemoria:
    def __init__(self) -> None:
        self._itens: dict[str, Repasse] = {}
        self._trava = threading.RLock()
        # O contexto liga: para saber se a disputa que congelou ainda está aberta.
        self.disputas: Any = None

    @contextmanager
    def sob_trava(self, pedido_id: str) -> Iterator[None]:
        """Como a trava do contrato no banco."""
        with self._trava:
            yield

    def criar(self, repasse: Repasse) -> Repasse:
        with self._trava:
            existente = self.por_chave(repasse.chave)
            if existente is not None:
                return existente
            self._itens[repasse.id] = repasse
            return repasse

    def obter(self, repasse_id: str) -> Repasse | None:
        return self._itens.get(repasse_id)

    def por_chave(self, chave: str) -> Repasse | None:
        return next((r for r in self._itens.values() if r.chave == chave), None)

    def por_transferencia(self, provedor_transferencia_id: str) -> Repasse | None:
        return next(
            (
                r
                for r in self._itens.values()
                if r.provedor_transferencia_id == provedor_transferencia_id
            ),
            None,
        )

    def do_pedido(self, pedido_id: str) -> Sequence[Repasse]:
        return tuple(r for r in self._itens.values() if r.pedido_id == pedido_id)

    def vincular_transferencia(self, repasse_id: str, provedor_transferencia_id: str) -> None:
        with self._trava:
            r = self._itens[repasse_id]
            if r.provedor_transferencia_id is None and r.status == "agendado":
                self._itens[repasse_id] = replace(
                    r, provedor_transferencia_id=provedor_transferencia_id
                )

    def marcar_liberado(self, repasse_id: str, lancamento_id: str, em: datetime) -> None:
        from trato.persistencia.erros import ConflitoDeEstado

        with self._trava:
            r = self._itens[repasse_id]
            if r.status != "agendado":
                raise ConflitoDeEstado("Este repasse não está mais agendado.")
            self._itens[repasse_id] = replace(
                r, status="liberado", lancamento_id=lancamento_id, liberado_em=em
            )

    def reduzir(
        self, pedido_id: str, a_liberar_centavos: int, encerrando: datetime | None = None
    ) -> Repasse | None:
        """Como no banco (`RepassesPostgres.reduzir`)."""
        with self._trava:
            vivos = [
                r
                for r in self._itens.values()
                if r.pedido_id == pedido_id and r.status in ("agendado", "congelado")
            ]
            abertos = [r for r in vivos if r.provedor_transferencia_id is None]
            tomado = sum(
                r.valor_liquido_centavos for r in vivos if r.provedor_transferencia_id is not None
            )
            resta = max(0, a_liberar_centavos - tomado)
            if sum(r.valor_liquido_centavos for r in abertos) <= resta:
                return None
            for r in abertos:
                self._itens[r.id] = replace(r, status="estornado")
            if resta == 0:
                return None
            ultimo = abertos[-1]
            disputa = self.disputas.obter(pedido_id) if self.disputas is not None else None
            # só solta quando se SABE que a disputa acabou (ou é a que está sendo decidida)
            solta = disputa is not None and (disputa.encerrada or disputa.aberta_em == encerrando)
            novo = Repasse(
                pedido_id=pedido_id,
                profissional_id=ultimo.profissional_id,
                valor_bruto_centavos=resta,
                taxa_centavos=0,
                valor_liquido_centavos=resta,
                gatilho=ultimo.gatilho,
                chave=f"reducao/{ultimo.id}",
                status="congelado"
                if not solta and any(r.status == "congelado" for r in abertos)
                else "agendado",
                liberar_em=ultimo.liberar_em,
            )
            self._itens[novo.id] = novo
            return novo

    def congelar(self, repasse_id: str, disputa_id: str) -> None:
        with self._trava:
            r = self._itens[repasse_id]
            if r.status == "agendado":
                self._itens[repasse_id] = replace(r, status="congelado")
