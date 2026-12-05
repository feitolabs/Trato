"""Relato do cliente na Garantia do Serviço, depois da conclusão (Termos 8.1, 8.3 e 8.4).

Vira um chamado para o Analista decidir. Nada aqui muda o pedido nem move dinheiro. Enquanto o
chamado estiver aberto, o que ainda não foi liberado fica retido (`liberacao.relato_de_garantia`);
a liberação normal só volta se o Analista encerrar como improcedente.
"""

from __future__ import annotations

from contextlib import nullcontext
from datetime import datetime, time, timedelta
from typing import Literal

from fastapi import APIRouter, Depends, HTTPException, Request, Response
from pydantic import BaseModel, ConfigDict, Field

from trato.api.auth import PapelUsuario, Usuario
from trato.api.avisos import avisar_partes
from trato.api.contexto import Contexto, obter_contexto, usuario_atual
from trato.disputas.prazos import adicionar_dias_uteis
from trato.financeiro import periodo
from trato.garantias.config import (
    GARANTIA_MINIMA_DURAVEL_DIAS,
    GARANTIA_MINIMA_NAO_DURAVEL_DIAS,
    SLUGS_NAO_DURAVEIS,
)
from trato.notificacoes.eventos import Evento
from trato.pedidos.estados import Estado, Pedido
from trato.persistencia.sac import ENCERRADO, Chamado, Filtro, MensagemChamado
from trato.seguranca.texto_livre import limpar_texto

router = APIRouter(prefix="/v1/pedidos", tags=["garantia"])
# Assunto reservado: nem a pessoa nem o painel abrem chamado com ele pelas rotas do SAC.
ASSUNTO = "Garantia do serviço: problema relatado pelo cliente"
_DECISAO_DIAS_UTEIS = 5  # Termos 8.5

_ESPERADO = {
    "retrabalho": "correção ou retrabalho",
    "reembolso_parcial": "reembolso parcial",
    "reembolso_total": "reembolso total",
}


class RelatoGarantiaIn(BaseModel):
    model_config = ConfigDict(extra="forbid", str_strip_whitespace=True)

    descricao: str = Field(min_length=10, max_length=2000)
    resultado_esperado: Literal["retrabalho", "reembolso_parcial", "reembolso_total"]
    midia_ids: list[str] = Field(default_factory=list, max_length=10)
    vicio_oculto: bool = Field(
        False, description="O defeito só apareceu depois: o Analista confere a data (CDC 26)."
    )


class RelatoGarantiaOut(BaseModel):
    pode_abrir: bool
    prazo_ate: datetime | None = Field(description="Fim do prazo comum; null se não se aplica.")
    protocolo: str | None = Field(None, description="Do relato mais recente.")
    status: str | None = None
    responder_ate: datetime | None = None


PROCEDENTE, IMPROCEDENTE = "procedente", "improcedente"
# Mensagem interna do sistema que grava a decisão do Analista no encerramento.
MARCA_DECISAO = "Garantia decidida: "


def decisao_do_relato(contexto: Contexto, chamado_id: str) -> str | None:
    for m in reversed(list(contexto.sac.mensagens(chamado_id, com_internas=True))):
        if m.autor_tipo == "sistema" and m.texto.startswith(MARCA_DECISAO):
            return m.texto[len(MARCA_DECISAO) :]
    return None


_LINHA_ANEXOS = "Anexos (mídias do pedido): "


def anexos_citados(texto: str) -> list[str]:
    """Os ids da linha de anexos que o backend escreveu (a última: a descrição vem antes)."""
    linhas = [x for x in texto.splitlines() if x.startswith(_LINHA_ANEXOS)]
    if not linhas:
        return []
    return list(dict.fromkeys(i.strip() for i in linhas[-1][len(_LINHA_ANEXOS) :].split(",")))[:10]


def _prazo(request: Request, contexto: Contexto, pedido: Pedido) -> datetime | None:
    """8.3: o maior entre o prazo legal (30 dias não durável; 90 durável ou na dúvida) e a
    garantia do orçamento, contado do fim do serviço, até o fim do dia em São Paulo."""
    if pedido.estado is not Estado.CONCLUIDO or pedido.concluido_em is None:
        return None
    dados = contexto.pedidos.dados_do_pedido(pedido.id)
    modulo = getattr(request.app.state, "modulo_profissional", None)
    slug = None
    if dados is not None and modulo is not None:
        slug = next(
            (
                c.slug
                for c in modulo.catalogo.categorias_publicas()
                if str(c.id) == str(dados.categoria_id)
            ),
            None,
        )
    dias = (
        GARANTIA_MINIMA_NAO_DURAVEL_DIAS
        if slug in SLUGS_NAO_DURAVEIS
        else GARANTIA_MINIMA_DURAVEL_DIAS
    )
    garantia = contexto.garantias.obter_garantia(pedido.id)
    contrato = contexto.contratos.obter_do_pedido(pedido.id)
    dias = max(
        dias,
        garantia.dias if garantia is not None else 0,
        (contrato.garantia_dias or 0) if contrato is not None else 0,
    )
    ultimo = pedido.concluido_em.astimezone(periodo.BRASILIA).date() + timedelta(days=dias)
    return datetime.combine(ultimo, time(23, 59, 59), periodo.BRASILIA)


def _do_cliente(contexto: Contexto, pedido_id: str, usuario: Usuario) -> Pedido:
    pedido = contexto.pedidos.obter(pedido_id)
    if pedido is None or usuario.id not in (pedido.cliente_id, pedido.profissional_id):
        raise HTTPException(404, "Pedido não encontrado.")
    if usuario.papel is PapelUsuario.EQUIPE or pedido.cliente_id != usuario.id:
        raise HTTPException(403, "Só o cliente do pedido pode relatar o problema.")
    if not contexto.sac.disponivel():
        raise HTTPException(
            503, "O atendimento pelo app está indisponível. Escreva para o suporte por e-mail."
        )
    return pedido


def _casos(contexto: Contexto, pedido_id: str) -> list[Chamado]:
    achados, _ = contexto.sac.listar(Filtro(pedido_id=pedido_id), 100, 0)
    return sorted((c for c in achados if c.assunto == ASSUNTO), key=lambda c: c.criado_em)


def _saida(prazo: datetime | None, caso: Chamado | None, agora: datetime) -> RelatoGarantiaOut:
    aberto = caso is not None and caso.status != ENCERRADO
    return RelatoGarantiaOut(
        pode_abrir=not aberto and prazo is not None and agora <= prazo,
        prazo_ate=prazo,
        protocolo=caso.protocolo if caso else None,
        status=caso.status if caso else None,
        responder_ate=caso.prazo if caso else None,
    )


def _exigir_midias(request: Request, pedido: Pedido, ids: list[str]) -> None:
    servico = getattr(request.app.state, "servico_uploads", None)
    for midia_id in ids:
        midia = servico.repo.midia(midia_id) if servico is not None else None
        if (
            midia is None
            or str(midia.pedido_id) != pedido.id
            or str(midia.enviada_por).replace("-", "") != pedido.cliente_id.replace("-", "")
        ):
            raise HTTPException(422, "Um dos anexos não é um envio seu neste pedido.")


@router.get(
    "/{pedido_id}/garantia/relato",
    response_model=RelatoGarantiaOut,
    summary="Posso relatar um problema na garantia? E o relato que já fiz",
)
def ver_relato(
    pedido_id: str,
    request: Request,
    usuario: Usuario = Depends(usuario_atual),
    contexto: Contexto = Depends(obter_contexto),
) -> RelatoGarantiaOut:
    pedido = _do_cliente(contexto, pedido_id, usuario)
    casos = _casos(contexto, pedido.id)
    return _saida(_prazo(request, contexto, pedido), casos[-1] if casos else None, contexto.agora())


@router.post(
    "/{pedido_id}/garantia/relato",
    response_model=RelatoGarantiaOut,
    status_code=201,
    summary="Relatar problema depois da conclusão (Termos 8.3 e 8.4)",
    description="Vai para um Analista. Não muda o pedido nem move dinheiro. Com um relato em "
    "aberto, repetir devolve 200 com o mesmo protocolo.",
)
def relatar(
    pedido_id: str,
    corpo: RelatoGarantiaIn,
    request: Request,
    response: Response,
    usuario: Usuario = Depends(usuario_atual),
    contexto: Contexto = Depends(obter_contexto),
) -> RelatoGarantiaOut:
    _do_cliente(contexto, pedido_id, usuario)
    descricao = limpar_texto(corpo.descricao, "descricao", 2000) or ""
    if len(descricao.strip()) < 10:
        raise HTTPException(422, "Descreva o problema.")
    from trato.agendador.executor import _TRAVA_DA_LIBERACAO  # tardio: evita ciclo

    travar = getattr(contexto.pedidos, "travar", None)
    # a mesma trava da liberação automática: ou o relato entra antes e segura, ou o valor já saiu
    with _TRAVA_DA_LIBERACAO if travar is None else nullcontext(), contexto.transacao():
        if travar is not None:
            travar(pedido_id)
        pedido = _do_cliente(contexto, pedido_id, usuario)
        agora = contexto.agora()
        prazo = _prazo(request, contexto, pedido)
        casos = _casos(contexto, pedido.id)
        if casos and casos[-1].status != ENCERRADO:
            response.status_code = 200
            return _saida(prazo, casos[-1], agora)
        if prazo is None:
            raise HTTPException(
                409,
                "Este relato vale para serviço concluído. Antes disso, abra um problema no pedido.",
            )
        if agora > prazo and not corpo.vicio_oculto:
            raise HTTPException(
                409,
                f"O prazo da garantia terminou em {prazo:%d/%m/%Y}. Se o defeito só apareceu "
                "depois, marque essa opção; ou fale com o suporte.",
            )
        _exigir_midias(request, pedido, corpo.midia_ids)
        saldo = contexto.ledger.saldos_pedido(pedido.id, pedido.profissional_id)
        linhas = [
            f"O cliente espera: {_ESPERADO[corpo.resultado_esperado]}.",
            descricao,
            f"Prazo da garantia: {prazo:%d/%m/%Y}."
            + (" FORA do prazo; cliente declara vício oculto." if agora > prazo else ""),
        ]
        if corpo.midia_ids:
            linhas.append(_LINHA_ANEXOS + ", ".join(corpo.midia_ids))
        if saldo.retido + saldo.a_liberar > 0:
            linhas.append(
                "ATENÇÃO: há valor ainda não liberado, retido. Só encerrar como improcedente "
                "libera; procedente mantém retido para o financeiro resolver."
            )
        caso, _ = contexto.sac.abrir(
            Chamado(
                categoria="reclamacao",
                assunto=ASSUNTO,
                canal="app",
                criado_em=agora,
                responder_ate=adicionar_dias_uteis(
                    agora.astimezone(periodo.BRASILIA),
                    _DECISAO_DIAS_UTEIS,
                    contexto.config.carregar().disputas.feriados,
                ),
                usuario_id=usuario.id,
                pedido_id=pedido.id,
                prioridade="alta",
            ),
            MensagemChamado("usuario", "\n".join(linhas), agora, autor_id=usuario.id),
        )
    avisar_partes(
        contexto,
        Evento.GARANTIA_RELATO,
        (pedido.cliente_id, pedido.profissional_id),
        pedido_id=pedido.id,
        chave=f"garantia-relato:{caso.id}",
        corpo=f"Problema relatado na garantia, protocolo {caso.protocolo}. Um analista vai "
        "avaliar.",
    )
    return _saida(prazo, caso, agora)
