"""Check-in capturado sem internet que o servidor não pode aceitar (Termos 5.5 e 22.3).

A hora do aparelho não é prova: o check-in continua recusado. Mas o envio vira um chamado para o
Analista, só se a captura informada for de um dia da visita e o envio chegar a tempo. Enquanto o
chamado estiver em aberto (por um prazo máximo) a falta automática daquela visita espera.
"""

from __future__ import annotations

import hmac
from collections.abc import Callable
from datetime import datetime, timedelta
from typing import Any

from fastapi.responses import JSONResponse

from trato.financeiro.periodo import BRASILIA
from trato.pedidos.estados import Estado, Pedido
from trato.persistencia.sac import ENCERRADO, Chamado, Filtro, MensagemChamado

# Assunto reservado: a pessoa não abre chamado com este começo (`rotas_sac`).
PREFIXO_ASSUNTO = "Check-in sem internet em análise"
CODIGO = "checkin_offline_em_analise"
SUPORTE = "suporte@tratofeitolabs.com.br"
_PRAZO_ANALISE = timedelta(days=1)
# Configuráveis na tabela de parâmetros; sem valor, o padrão.
CHAVE_ENVIO_MAX = "checkin_offline_envio_max_horas"  # depois do fim da visita
ENVIO_MAX_HORAS = 48
CHAVE_SUSPENSAO_MAX = "checkin_offline_suspensao_max_horas"  # desde a abertura do chamado
SUSPENSAO_MAX_HORAS = 72


def _horas(contexto: Any, chave: str, padrao: int) -> timedelta:
    try:
        publicado = contexto.config.parametro_inteiro(chave)
    except Exception:  # noqa: BLE001 - sem a configuração, vale o padrão
        publicado = None
    return timedelta(hours=publicado if publicado and publicado > 0 else padrao)


def _cabe_analise(contexto: Any, pedido: Pedido, capturada_em: datetime) -> bool:
    """A captura informada é de um dia da visita, o primeiro dia já chegou e o envio não passou
    do limite. A hora do aparelho só filtra: quem decide se vale é o Analista."""
    janela = pedido.janela
    if janela is None:
        return False
    dia = lambda quando: quando.astimezone(BRASILIA).date()  # noqa: E731
    agora = contexto.agora()
    return (
        dia(janela.inicio) <= dia(capturada_em) <= dia(janela.fim)
        and dia(agora) >= dia(janela.inicio)
        and agora <= janela.fim + _horas(contexto, CHAVE_ENVIO_MAX, ENVIO_MAX_HORAS)
    )


# Mensagem interna do sistema que grava o reconhecimento (a pessoa e a equipe só escrevem
# mensagens `usuario`/`equipe`).
MARCA_RECONHECIDO = "Check-in reconhecido pelo analista."


def eh_caso_de_checkin(chamado: Chamado) -> bool:
    return chamado.pedido_id is not None and chamado.assunto.startswith(PREFIXO_ASSUNTO)


def da_visita_atual(chamado: Chamado, pedido: Pedido) -> bool:
    return pedido.janela is not None and chamado.assunto == _assunto(pedido)


def reconhecido(contexto: Any, chamado_id: str) -> bool:
    return any(
        m.autor_tipo == "sistema" and m.texto.startswith(MARCA_RECONHECIDO)
        for m in contexto.sac.mensagens(chamado_id, com_internas=True)
    )


def falta_suspensa(contexto: Any, pedido: Pedido, agora: datetime) -> bool:
    """Reconhecido pelo Analista: sempre. Sem isso, só com o chamado desta visita em aberto e
    dentro do prazo máximo. Falha ao ler sobe."""
    caso = caso_da_visita(contexto, pedido)
    if caso is None:
        return False
    if reconhecido(contexto, str(caso.id)):
        return True
    if caso.status == ENCERRADO:
        return False
    return agora < caso.criado_em + _horas(contexto, CHAVE_SUSPENSAO_MAX, SUSPENSAO_MAX_HORAS)


def _assunto(pedido: Pedido) -> str:
    assert pedido.janela is not None  # noqa: S101 - só há caso com visita marcada
    return f"{PREFIXO_ASSUNTO} (visita de {pedido.janela.inicio.isoformat()})"


def caso_da_visita(contexto: Any, pedido: Pedido) -> Chamado | None:
    """O chamado desta janela (remarcou, é outra visita). Falha ao ler sobe."""
    if pedido.janela is None or not contexto.sac.disponivel():
        return None
    assunto = _assunto(pedido)
    achados, _ = contexto.sac.listar(Filtro(pedido_id=pedido.id), 100, 0)
    return next((c for c in achados if c.assunto == assunto), None)


def cancelado_por_falta(contexto: Any, pedido: Pedido) -> bool:
    """O pedido já foi cancelado pela falta automática do profissional?"""
    if pedido.estado is not Estado.CANCELADO:
        return False
    caso = contexto.cancelamentos.do_pedido(pedido.id)
    return caso is not None and caso.tipo == "cancelamento_profissional"


def codigo_confere(informado: str, pedido: Pedido) -> bool:
    return pedido.codigo_inicio is None or hmac.compare_digest(
        informado.encode(), pedido.codigo_inicio.encode()
    )


def encaminhar(
    contexto: Any,
    usuario_id: str,
    pedido_id: str,
    capturada_em: datetime,
    avisar_cliente: Callable[[str, str], None],
) -> JSONResponse | None:
    """Abre (uma vez) o chamado e responde 409; sem onde guardar o caso, 503 para tentar de
    novo; `None` se o envio não cabe em análise (vale a recusa comum). O app só pode tirar a ação
    da fila com o código `checkin_offline_em_analise`. `avisar_cliente(cliente_id, caso_id)`."""
    agora = contexto.agora()
    with contexto.transacao():
        travar = getattr(contexto.pedidos, "travar", None)
        if travar is not None:  # a falta automática usa a mesma trava
            travar(pedido_id)
        pedido = contexto.pedidos.obter(pedido_id)
        if pedido is None or pedido.janela is None or not contexto.sac.disponivel():
            return JSONResponse(
                status_code=503,
                content={
                    "detail": "Não foi possível registrar o seu check-in para análise. Tente de "
                    f"novo; se continuar, fale com o suporte ({SUPORTE}).",
                    "codigo": "indisponivel",
                },
            )
        caso = caso_da_visita(contexto, pedido)
        if caso is None:
            if not _cabe_analise(contexto, pedido, capturada_em):
                return None
            situacao = (
                "O pedido já estava cancelado por falta do profissional."
                if pedido.estado is Estado.CANCELADO
                else "A falta automática desta visita espera a decisão, por prazo limitado: "
                'para impedir a falta, use "Reconhecer check-in" no chamado. Encerrar sem '
                "reconhecer, ou o fim do prazo, libera a falta."
            )
            caso, _ = contexto.sac.abrir(
                Chamado(
                    categoria="contestacao",
                    assunto=_assunto(pedido),
                    canal="app",
                    criado_em=agora,
                    responder_ate=agora + _PRAZO_ANALISE,
                    usuario_id=usuario_id,
                    pedido_id=pedido.id,
                    prioridade="alta",
                ),
                MensagemChamado(
                    "sistema",
                    "Check-in enviado depois, recusado pelo servidor. Hora informada pelo "
                    f"aparelho (não é prova): {capturada_em.isoformat()}. Recebido em: "
                    f"{agora.isoformat()}. {situacao} Termos 5.5 e 22.3.",
                    agora,
                ),
            )
    avisar_cliente(pedido.cliente_id, str(caso.id))  # só depois de gravado; uma vez por caso
    return JSONResponse(
        status_code=409,
        content={
            "detail": "O check-in enviado depois não pôde ser aceito. Abrimos o chamado "
            f"{caso.protocolo} para um analista decidir com as provas (Termos 22.3). Se quiser "
            f"acrescentar algo, fale com o suporte (SAC): {SUPORTE}.",
            "codigo": CODIGO,
            "protocolo": caso.protocolo,
        },
    )
