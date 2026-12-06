"""Relato do cliente na Garantia do Serviço, depois da conclusão (Termos 8.1, 8.3 e 8.4).

Vira um chamado para o Analista decidir. Nada aqui muda o pedido nem move dinheiro. Enquanto o
chamado estiver aberto, o que ainda não foi liberado fica retido (`liberacao.relato_de_garantia`).
O Analista encerra com a decisão (e, se procedente, a solução em dinheiro); o que restar volta à
liberação normal depois do prazo de contestação (8.7).
"""

from __future__ import annotations

from contextlib import nullcontext
from datetime import datetime, time, timedelta
from typing import Literal

from fastapi import APIRouter, Depends, HTTPException, Request, Response
from pydantic import BaseModel, ConfigDict, Field

from trato.api.auth import PapelUsuario, Usuario
from trato.api.avisos import avisar_partes
from trato.api.cautela import RELATO_RETIDO, contato_bloqueado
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
from trato.persistencia.conversas import mascarar_contatos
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


class ContestacaoOut(BaseModel):
    protocolo: str
    de: Literal["cliente", "profissional"]
    texto: str
    status: str
    resultado: str | None = Field(None, description="mantida | revista.")
    responder_ate: datetime
    minha: bool
    pode_manifestar: bool = Field(description="A outra parte pode responder enquanto aberta.")


class RelatoGarantiaOut(BaseModel):
    pode_abrir: bool
    prazo_ate: datetime | None = Field(description="Fim do prazo comum; null se não se aplica.")
    protocolo: str | None = Field(None, description="Do relato mais recente.")
    status: str | None = None
    responder_ate: datetime | None = None
    decisao: str | None = Field(None, description="procedente | improcedente.")
    contestar_ate: datetime | None = Field(None, description="8.7; só depois da decisão.")
    contestacoes: list[ContestacaoOut] = Field(default_factory=list)


PROCEDENTE, IMPROCEDENTE = "procedente", "improcedente"
MANTIDA, REVISTA = "mantida", "revista"  # resultado da contestação (8.7)
# Mensagem interna do sistema que grava a decisão do Analista no encerramento.
MARCA_DECISAO = "Garantia decidida: "


def decisao_do_relato(contexto: Contexto, chamado_id: str) -> str | None:
    for m in reversed(list(contexto.sac.mensagens(chamado_id, com_internas=True))):
        if m.autor_tipo == "sistema" and m.texto.startswith(MARCA_DECISAO):
            return m.texto[len(MARCA_DECISAO) :]
    return None


MARCA_SOLUCAO = "Garantia solução: "  # "<solucao>:<centavos devolvidos>"
CHAVE_CONTESTACAO = "garantia_contestacao_dias_uteis"
_CONTESTACAO_DIAS_UTEIS = 5  # Termos 8.7; a configuração só pode aumentar


def solucao_do_relato(contexto: Contexto, chamado_id: str) -> str | None:
    for m in reversed(list(contexto.sac.mensagens(chamado_id, com_internas=True))):
        if m.autor_tipo == "sistema" and m.texto.startswith(MARCA_SOLUCAO):
            return m.texto[len(MARCA_SOLUCAO) :]
    return None


def contestar_ate(contexto: Contexto, decidido_em: datetime) -> datetime:
    """8.7: fim do último dia útil para contestar, em São Paulo."""
    try:
        publicado = contexto.config.parametro_inteiro(CHAVE_CONTESTACAO)
    except Exception:  # noqa: BLE001 - sem a configuração, vale o texto dos Termos
        publicado = None
    ultimo = adicionar_dias_uteis(
        decidido_em.astimezone(periodo.BRASILIA),
        max(_CONTESTACAO_DIAS_UTEIS, publicado or 0),
        contexto.config.carregar().disputas.feriados,
    )
    return datetime.combine(ultimo.date(), time(23, 59, 59), periodo.BRASILIA)


def ainda_segura(contexto: Contexto, chamado: Chamado) -> bool:
    """Em aberto; ou procedente sem solução; ou decidido e ainda no prazo de contestação. A
    contestação (8.7) segura até a resposta; respondida, não há outro prazo."""
    if chamado.status != ENCERRADO or chamado.encerrado_em is None:
        return True
    chamado_id = str(chamado.id)
    decisao = decisao_do_relato(contexto, chamado_id)
    if eh_contestacao_de_garantia(chamado):
        return decisao not in (MANTIDA, REVISTA)
    if decisao != IMPROCEDENTE and (
        decisao != PROCEDENTE or solucao_do_relato(contexto, chamado_id) is None
    ):
        return True
    return contexto.agora() <= contestar_ate(contexto, chamado.encerrado_em)


def fase_da_garantia(contexto: Contexto, pedido_id: str) -> tuple[str, datetime | None] | None:
    """Por que a garantia ainda segura o valor, e até quando vai o prazo de contestação (só
    nessa fase). Olha só os chamados da garantia: não diz nada sobre outras retenções."""
    if not contexto.sac.disponivel():
        return None
    segurando = [
        c
        for c in chamados_do_pedido(contexto, pedido_id)
        if assunto_de_garantia(c) and ainda_segura(contexto, c)
    ]
    if not segurando:
        return None
    if any(eh_contestacao_de_garantia(c) for c in segurando):
        return "contestacao_em_analise", None
    if any(c.status != ENCERRADO or c.encerrado_em is None for c in segurando):
        return "em_analise", None
    fins = [contestar_ate(contexto, c.encerrado_em) for c in segurando if c.encerrado_em]
    ate = max(fins)
    if contexto.agora() > ate:  # encerrado sem decisão completa: continua com o Analista
        return "em_analise", None
    return "prazo_de_contestacao", ate


MARCA_MANIFESTACAO = "Manifestação do profissional: "
# Decisão acima da alçada à espera da segunda pessoa: "<decisao>|<solucao>|<valor>|<quem propôs>"
MARCA_PROPOSTA = "Garantia proposta: "


def proposta_do_relato(contexto: Contexto, chamado_id: str) -> tuple[str, str, str, str] | None:
    for m in reversed(list(contexto.sac.mensagens(chamado_id, com_internas=True))):
        if m.autor_tipo == "sistema" and m.texto.startswith(MARCA_PROPOSTA):
            partes = m.texto[len(MARCA_PROPOSTA) :].split("|")
            if len(partes) == 4:
                return partes[0], partes[1], partes[2], partes[3]
    return None


# 8.7: contestação da decisão, num chamado próprio. Assunto reservado: "<prefixo> (<protocolo>)"
PREFIXO_CONTESTACAO = "Contestação da decisão de garantia"
MARCA_DECIDIDO_POR = "Garantia decidida por: "
_RESPOSTA_CONTESTACAO_DIAS_UTEIS = 10  # Termos 8.7


def eh_contestacao_de_garantia(chamado: Chamado) -> bool:
    return chamado.assunto.startswith(PREFIXO_CONTESTACAO)


def assunto_de_garantia(chamado: Chamado) -> bool:
    """Chamado que decide dinheiro da garantia: o relato ou a contestação dele."""
    return chamado.assunto == ASSUNTO or eh_contestacao_de_garantia(chamado)


def decidido_por(contexto: Contexto, chamado_id: str) -> str | None:
    for m in contexto.sac.mensagens(chamado_id, com_internas=True):
        if m.autor_tipo == "sistema" and m.texto.startswith(MARCA_DECIDIDO_POR):
            return m.texto[len(MARCA_DECIDIDO_POR) :]
    return None


def relato_contestado(contexto: Contexto, contestacao: Chamado) -> Chamado | None:
    return next(
        (
            c
            for c in _casos(contexto, str(contestacao.pedido_id))
            if contestacao.assunto == f"{PREFIXO_CONTESTACAO} ({c.protocolo})"
        ),
        None,
    )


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


def chamados_do_pedido(contexto: Contexto, pedido_id: str) -> list[Chamado]:
    """Todos, sem teto: um relato antigo não pode deixar de segurar por haver muitos chamados."""
    todos: list[Chamado] = []
    while True:
        lote, total = contexto.sac.listar(Filtro(pedido_id=pedido_id), 100, len(todos))
        todos += lote
        if not lote or len(todos) >= total:
            return todos


def contestacoes_do_relato(contexto: Contexto, relato: Chamado) -> list[Chamado]:
    assunto = f"{PREFIXO_CONTESTACAO} ({relato.protocolo})"
    achados = chamados_do_pedido(contexto, str(relato.pedido_id))
    return sorted((c for c in achados if c.assunto == assunto), key=lambda c: c.criado_em)


def _casos(contexto: Contexto, pedido_id: str) -> list[Chamado]:
    achados = chamados_do_pedido(contexto, pedido_id)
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
    caso = casos[-1] if casos else None
    saida = _saida(_prazo(request, contexto, pedido), caso, contexto.agora())
    if caso is not None:
        saida.decisao = decisao_do_relato(contexto, str(caso.id))
        if caso.status == ENCERRADO and caso.encerrado_em:
            saida.contestar_ate = contestar_ate(contexto, caso.encerrado_em)
        saida.contestacoes = _contestacoes_out(contexto, pedido, caso, usuario.id)
    return saida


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
                "ATENÇÃO: há valor ainda não liberado, retido até a decisão e o fim do prazo "
                "de contestação."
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
        "avaliar; o profissional pode dar a sua versão pelo pedido.",
    )
    return _saida(prazo, caso, agora)


class ManifestacaoIn(BaseModel):
    model_config = ConfigDict(extra="forbid", str_strip_whitespace=True)

    texto: str = Field(min_length=10, max_length=2000)


class ManifestacaoOut(BaseModel):
    protocolo: str
    relato: str = Field(description="O que o cliente relatou e espera.")
    pode_manifestar: bool
    decisao: str | None = None
    contestar_ate: datetime | None = None


def _do_profissional(
    contexto: Contexto, pedido_id: str, usuario: Usuario
) -> tuple[Pedido, Chamado]:
    pedido = contexto.pedidos.obter(pedido_id)
    if pedido is None or usuario.id not in (pedido.cliente_id, pedido.profissional_id):
        raise HTTPException(404, "Pedido não encontrado.")
    if pedido.profissional_id != usuario.id:
        raise HTTPException(403, "Só o profissional do pedido.")
    casos = _casos(contexto, pedido.id) if contexto.sac.disponivel() else []
    if not casos:
        raise HTTPException(404, "Não há relato de garantia neste pedido.")
    return pedido, casos[-1]


def _manifestacao_out(contexto: Contexto, pedido: Pedido, caso: Chamado) -> ManifestacaoOut:
    chamado_id = str(caso.id)
    primeira = next(
        m
        for m in contexto.sac.mensagens(chamado_id, com_internas=True)
        if m.autor_tipo == "usuario"
    )
    # sem anexos, prazo e alertas internos: só o que o cliente disse
    relato = primeira.texto.split("\nPrazo da garantia:")[0]
    return ManifestacaoOut(
        protocolo=str(caso.protocolo),
        relato=_para_a_outra_parte(contexto, pedido, relato),
        pode_manifestar=caso.status != ENCERRADO,
        decisao=decisao_do_relato(contexto, chamado_id),
        contestar_ate=contestar_ate(contexto, caso.encerrado_em) if caso.encerrado_em else None,
    )


@router.get(
    "/{pedido_id}/garantia/relato/manifestacao",
    response_model=ManifestacaoOut,
    summary="Profissional: o relato de garantia contra o seu serviço (8.5)",
)
def ver_manifestacao(
    pedido_id: str,
    usuario: Usuario = Depends(usuario_atual),
    contexto: Contexto = Depends(obter_contexto),
) -> ManifestacaoOut:
    pedido, caso = _do_profissional(contexto, pedido_id, usuario)
    return _manifestacao_out(contexto, pedido, caso)


@router.post(
    "/{pedido_id}/garantia/relato/manifestacao",
    response_model=ManifestacaoOut,
    summary="Profissional: dar a sua versão enquanto o caso está aberto (8.5)",
    description="Só a equipe lê. Repetir o mesmo texto não duplica.",
)
def manifestar(
    pedido_id: str,
    corpo: ManifestacaoIn,
    usuario: Usuario = Depends(usuario_atual),
    contexto: Contexto = Depends(obter_contexto),
) -> ManifestacaoOut:
    pedido, caso = _do_profissional(contexto, pedido_id, usuario)
    texto = limpar_texto(corpo.texto, "texto", 2000) or ""
    if len(texto.strip()) < 10:
        raise HTTPException(422, "Escreva a sua versão.")
    # `sistema` porque o banco não aceita mensagem interna de `usuario`; o prefixo é fixo, o
    # profissional não escreve mensagem de sistema por outro caminho, e o autor fica na auditoria
    mensagem = f"{MARCA_MANIFESTACAO}{texto}"
    chamado_id = str(caso.id)
    with contexto.transacao():
        repetida = any(
            m.autor_tipo == "sistema" and m.texto == mensagem
            for m in contexto.sac.mensagens(chamado_id, com_internas=True)
        )
        if not repetida:
            if not contexto.sac.mudar(
                chamado_id,
                {},
                MensagemChamado("sistema", mensagem, contexto.agora(), interna=True),
            ):
                raise HTTPException(409, "Este caso já foi decidido.")
            auditoria = contexto.extras.get("auditoria")
            if auditoria is not None:
                auditoria.registrar(
                    ator_id=usuario.id,
                    ator_tipo="profissional",
                    acao="suporte.garantia_manifestacao",
                    entidade="chamados",
                    entidade_id=chamado_id,
                    depois={"pedido_id": pedido_id},
                )
    return _manifestacao_out(contexto, pedido, caso)


class ContestarIn(BaseModel):
    model_config = ConfigDict(extra="forbid", str_strip_whitespace=True)

    texto: str = Field(
        min_length=10, max_length=2000, description="O que a análise não considerou (8.7)."
    )


_MARCA_RESPOSTA = "Manifestação sobre a contestação: "


def _para_a_outra_parte(contexto: Contexto, pedido: Pedido, texto: str) -> str:
    """O que uma parte lê do que a outra escreveu: retido com contato bloqueado (9.6) e sempre
    com a máscara de contato do chat. Sem conseguir conferir o bloqueio, a falha sobe."""
    if contato_bloqueado(contexto, pedido.cliente_id, str(pedido.profissional_id)):
        return RELATO_RETIDO
    return mascarar_contatos(texto)


def _contestacoes_out(
    contexto: Contexto, pedido: Pedido, relato: Chamado, usuario_id: str
) -> list[ContestacaoOut]:
    saida = []
    for c in contestacoes_do_relato(contexto, relato):
        if c.usuario_id not in (pedido.cliente_id, pedido.profissional_id):
            continue  # não é de nenhuma das partes: não se atribui a ninguém
        mensagens = contexto.sac.mensagens(str(c.id), com_internas=True)
        texto = next((m.texto for m in mensagens if m.autor_tipo == "usuario"), "")
        minha = c.usuario_id == usuario_id
        saida.append(
            ContestacaoOut(
                protocolo=str(c.protocolo),
                de="profissional" if c.usuario_id == pedido.profissional_id else "cliente",
                texto=texto if minha else _para_a_outra_parte(contexto, pedido, texto),
                status=c.status,
                resultado=decisao_do_relato(contexto, str(c.id)),
                responder_ate=c.prazo,
                minha=minha,
                pode_manifestar=not minha and c.status != ENCERRADO,
            )
        )
    return saida


def _parte(contexto: Contexto, pedido_id: str, usuario: Usuario) -> tuple[Pedido, Chamado]:
    pedido = contexto.pedidos.obter(pedido_id)
    if (
        pedido is None
        or usuario.papel is PapelUsuario.EQUIPE
        or usuario.id not in (pedido.cliente_id, pedido.profissional_id)
    ):
        raise HTTPException(404, "Pedido não encontrado.")
    casos = _casos(contexto, pedido.id) if contexto.sac.disponivel() else []
    if not casos:
        raise HTTPException(404, "Não há relato de garantia neste pedido.")
    return pedido, casos[-1]


@router.get(
    "/{pedido_id}/garantia/relato/contestacao",
    response_model=list[ContestacaoOut],
    summary="Contestações da decisão (8.7), para as duas partes",
)
def ver_contestacoes(
    pedido_id: str,
    usuario: Usuario = Depends(usuario_atual),
    contexto: Contexto = Depends(obter_contexto),
) -> list[ContestacaoOut]:
    pedido, relato = _parte(contexto, pedido_id, usuario)
    return _contestacoes_out(contexto, pedido, relato, usuario.id)


@router.post(
    "/{pedido_id}/garantia/relato/contestacao/manifestacao",
    response_model=list[ContestacaoOut],
    summary="A outra parte responde à contestação enquanto aberta (8.5 e 8.7)",
    description="Só a equipe lê. Repetir o mesmo texto não duplica.",
)
def responder_contestacao(
    pedido_id: str,
    corpo: ContestarIn,
    usuario: Usuario = Depends(usuario_atual),
    contexto: Contexto = Depends(obter_contexto),
) -> list[ContestacaoOut]:
    pedido, relato = _parte(contexto, pedido_id, usuario)
    texto = limpar_texto(corpo.texto, "texto", 2000) or ""
    if len(texto.strip()) < 10:
        raise HTTPException(422, "Escreva a sua versão.")
    alvo = next(
        (
            c
            for c in contestacoes_do_relato(contexto, relato)
            if c.usuario_id != usuario.id and c.status != ENCERRADO
        ),
        None,
    )
    if alvo is None:
        raise HTTPException(409, "Não há contestação aberta da outra parte.")
    chamado_id = str(alvo.id)
    mensagem = _MARCA_RESPOSTA + texto
    with contexto.transacao():  # `sistema`: o banco não aceita mensagem interna de `usuario`
        if not any(
            m.autor_tipo == "sistema" and m.texto == mensagem
            for m in contexto.sac.mensagens(chamado_id, com_internas=True)
        ):
            if not contexto.sac.mudar(
                chamado_id,
                {},
                MensagemChamado("sistema", mensagem, contexto.agora(), interna=True),
            ):
                raise HTTPException(409, "Esta contestação já foi respondida.")
            auditoria = contexto.extras.get("auditoria")
            if auditoria is not None:
                auditoria.registrar(
                    ator_id=usuario.id,
                    ator_tipo="profissional" if usuario.id == pedido.profissional_id else "cliente",
                    acao="suporte.garantia_manifestacao",
                    entidade="chamados",
                    entidade_id=chamado_id,
                    depois={"pedido_id": pedido.id},
                )
    return _contestacoes_out(contexto, pedido, relato, usuario.id)


class ContestarOut(BaseModel):
    protocolo: str
    status: str
    responder_ate: datetime


@router.post(
    "/{pedido_id}/garantia/relato/contestacao",
    response_model=ContestarOut,
    status_code=201,
    summary="Contestar a decisão da garantia (8.7): cliente ou profissional",
    description="Até 5 dias úteis da decisão; outro Analista responde em até 10. Enquanto não "
    "responder, o que não foi liberado fica retido. Uma por pessoa: repetir devolve 200.",
)
def contestar(
    pedido_id: str,
    corpo: ContestarIn,
    response: Response,
    usuario: Usuario = Depends(usuario_atual),
    contexto: Contexto = Depends(obter_contexto),
) -> ContestarOut:
    from trato.agendador.executor import _TRAVA_DA_LIBERACAO  # tardio: evita ciclo

    texto = limpar_texto(corpo.texto, "texto", 2000) or ""
    if len(texto.strip()) < 10:
        raise HTTPException(422, "Diga o que a análise não considerou.")
    travar = getattr(contexto.pedidos, "travar", None)
    with _TRAVA_DA_LIBERACAO if travar is None else nullcontext(), contexto.transacao():
        if travar is not None:
            travar(pedido_id)
        pedido = contexto.pedidos.obter(pedido_id)
        if (
            pedido is None
            or usuario.papel is PapelUsuario.EQUIPE
            or usuario.id not in (pedido.cliente_id, pedido.profissional_id)
        ):
            raise HTTPException(404, "Pedido não encontrado.")
        casos = _casos(contexto, pedido.id) if contexto.sac.disponivel() else []
        decididos = [c for c in casos if c.status == ENCERRADO and c.encerrado_em]
        if not decididos:
            raise HTTPException(409, "Não há decisão de garantia para contestar.")
        relato = decididos[-1]
        assunto = f"{PREFIXO_CONTESTACAO} ({relato.protocolo})"
        minha = next(
            (c for c in contestacoes_do_relato(contexto, relato) if c.usuario_id == usuario.id),
            None,
        )
        nova = minha is None
        agora = contexto.agora()
        if minha is None:
            if agora > contestar_ate(contexto, relato.encerrado_em):
                raise HTTPException(409, "O prazo de 5 dias úteis para contestar terminou.")
            minha, _ = contexto.sac.abrir(
                Chamado(
                    categoria="contestacao",
                    assunto=assunto,
                    canal="app",
                    criado_em=agora,
                    responder_ate=adicionar_dias_uteis(
                        agora.astimezone(periodo.BRASILIA),
                        _RESPOSTA_CONTESTACAO_DIAS_UTEIS,
                        contexto.config.carregar().disputas.feriados,
                    ),
                    usuario_id=usuario.id,
                    pedido_id=pedido.id,
                    prioridade="alta",
                ),
                MensagemChamado("usuario", texto, agora, autor_id=usuario.id),
            )
        else:
            response.status_code = 200
    if nova:  # a outra parte fica sabendo e pode se manifestar
        outra = pedido.profissional_id if usuario.id == pedido.cliente_id else pedido.cliente_id
        avisar_partes(
            contexto,
            Evento.GARANTIA_RELATO,
            (outra,),
            pedido_id=pedido.id,
            chave=f"garantia-contestacao:{minha.id}",
            corpo=f"A outra parte contestou a decisão da garantia (protocolo {minha.protocolo}). "
            "Você pode dar a sua versão pelo pedido, no aplicativo.",
        )
    return ContestarOut(
        protocolo=str(minha.protocolo), status=minha.status, responder_ate=minha.prazo
    )
