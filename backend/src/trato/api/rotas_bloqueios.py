"""Rotas de bloqueio de usuários: bloquear, desbloquear e listar bloqueados.

Requisito da Google Play para apps com chat. Vale entre cliente e profissional (idempotente),
apenas entre pessoas que já tiveram contato (pedido, orçamento ou conversa) ou contra um perfil
de profissional visível (aprovado). Contrato em andamento, dinheiro, disputa, suporte e equipe
não são afetados.
"""

from __future__ import annotations

from datetime import datetime

from fastapi import APIRouter, Depends, HTTPException, Request, Response
from pydantic import BaseModel, ConfigDict, Field

from trato.api.auth import PapelUsuario, Usuario
from trato.api.contexto import Contexto, exigir_papel, obter_contexto
from trato.api.servicos import nome_abreviado
from trato.seguranca.config import obter_config_seguranca
from trato.seguranca.texto_livre import limpar_texto

router = APIRouter(prefix="/v1/bloqueios", tags=["bloqueios"])

MENSAGEM_BLOQUEIO_INDISPONIVEL = "O bloqueio de usuários ainda não está disponível neste ambiente."
MENSAGEM_CHAT_BLOQUEADO = "Não foi possível enviar a mensagem nesta conversa."
MENSAGEM_ACAO_BLOQUEADA = "Não foi possível concluir esta ação agora."
MENSAGEM_ERRO_VERIFICACAO = "Não foi possível verificar o bloqueio agora. Tente novamente."


def exigir_sem_bloqueio(
    contexto: Contexto,
    usuario_a: str,
    usuario_b: str,
    mensagem: str = MENSAGEM_ACAO_BLOQUEADA,
) -> None:
    """Helper único para pontos de envio e contratação antes do contrato.
    Bloqueio ativo -> 403 neutro. Tabela ausente -> liberado. Outro erro de consulta -> 503."""
    try:
        bloqueado = contexto.bloqueios_usuario.existe_bloqueio(usuario_a, usuario_b)
    except Exception as erro:
        raise HTTPException(503, MENSAGEM_ERRO_VERIFICACAO) from erro
    if bloqueado:
        raise HTTPException(403, mensagem)


class BloquearUsuarioIn(BaseModel):
    model_config = ConfigDict(extra="forbid")

    usuario_id: str = Field(min_length=1, max_length=64)
    motivo: str | None = Field(
        default=None,
        max_length=300,
        description="Opcional; nunca exibido ao usuário bloqueado.",
    )


class BloqueioOut(BaseModel):
    usuario_id: str
    nome: str | None = Field(None, description="Nome abreviado do usuário bloqueado.")
    criado_em: datetime


def _mesmo(a: str | None, b: str | None) -> bool:
    return bool(a and b) and a.replace("-", "") == b.replace("-", "")


def _exigir_disponivel(contexto: Contexto) -> None:
    if not contexto.bloqueios_usuario.disponivel():
        raise HTTPException(503, MENSAGEM_BLOQUEIO_INDISPONIVEL)


def _eh_equipe(request: Request, alvo_id: str) -> bool:
    admin = getattr(request.app.state, "admin", None)
    if admin is None or getattr(admin, "equipe", None) is None:
        return False
    try:
        return admin.equipe.obter(alvo_id) is not None
    except Exception:  # noqa: BLE001
        return False


def _perfil_profissional_visivel(request: Request, alvo_id: str) -> bool:
    modulo = getattr(request.app.state, "modulo_profissional", None)
    if modulo is None:
        return False
    try:
        perfil = modulo.repo.obter(alvo_id)
    except Exception:  # noqa: BLE001
        return False
    return perfil is not None and perfil.status == "aprovado"


def _teve_contato_previo(contexto: Contexto, usuario_id: str, alvo_id: str) -> bool:
    """Verdadeiro se os dois já compartilharam pedido, orçamento ou conversa."""
    pedidos_como_cli = contexto.pedidos.listar_do_usuario(usuario_id, True, limite=200)
    pedidos_como_pro = contexto.pedidos.listar_do_usuario(usuario_id, False, limite=200)
    for p in (*pedidos_como_cli, *pedidos_como_pro):
        if _mesmo(p.cliente_id, alvo_id) or _mesmo(p.profissional_id, alvo_id):
            return True
        dados = contexto.pedidos.dados_do_pedido(p.id)
        if dados is not None and _mesmo(dados.profissional_convidado_id, alvo_id):
            return True
        if _mesmo(p.cliente_id, usuario_id):
            for orc in contexto.orcamentos.do_pedido(p.id):
                if _mesmo(orc.profissional_id, alvo_id):
                    return True
            if any(_mesmo(prof_id, alvo_id) for _, prof_id in contexto.conversas.do_pedido(p.id)):
                return True
    # Caso o usuário seja profissional que enviou orçamento ou abriu conversa em pedido do alvo
    for p in contexto.pedidos.listar_do_usuario(alvo_id, True, limite=200):
        if _mesmo(p.profissional_id, usuario_id):
            return True
        dados = contexto.pedidos.dados_do_pedido(p.id)
        if dados is not None and _mesmo(dados.profissional_convidado_id, usuario_id):
            return True
        for orc in contexto.orcamentos.do_pedido(p.id):
            if _mesmo(orc.profissional_id, usuario_id):
                return True
        if any(_mesmo(prof_id, usuario_id) for _, prof_id in contexto.conversas.do_pedido(p.id)):
            return True
    return False


def _nome_do_usuario(contexto: Contexto, usuario_id: str) -> str | None:
    try:
        detalhe = contexto.usuarios.detalhe(usuario_id)
    except Exception:  # noqa: BLE001
        return None
    return nome_abreviado(detalhe.nome) if detalhe is not None else None


@router.post(
    "",
    response_model=BloqueioOut,
    summary="Bloquear um usuário (idempotente)",
    description=(
        "Bloqueia outro usuário (cliente <-> profissional) com quem já houve contato "
        "(pedido, orçamento ou conversa) ou um profissional com perfil visível. "
        "Repetir a chamada devolve o bloqueio existente sem erro."
    ),
)
def bloquear_usuario(
    corpo: BloquearUsuarioIn,
    request: Request,
    usuario: Usuario = Depends(exigir_papel(PapelUsuario.CLIENTE, PapelUsuario.PROFISSIONAL)),
    contexto: Contexto = Depends(obter_contexto),
) -> BloqueioOut:
    _exigir_disponivel(contexto)
    alvo_id = corpo.usuario_id.strip()
    if _mesmo(alvo_id, usuario.id):
        raise HTTPException(422, "Você não pode bloquear a si mesmo.")
    if _eh_equipe(request, alvo_id):
        raise HTTPException(422, "Não é possível bloquear este usuário.")
    ja_bloqueado = contexto.bloqueios_usuario.bloqueado_por(usuario.id, alvo_id)
    if not ja_bloqueado and not (
        _perfil_profissional_visivel(request, alvo_id)
        or _teve_contato_previo(contexto, usuario.id, alvo_id)
    ):
        raise HTTPException(404, "Usuário não encontrado para bloqueio.")
    motivo = (
        limpar_texto(corpo.motivo, "motivo", 300, obter_config_seguranca()) or None
        if corpo.motivo and corpo.motivo.strip()
        else None
    )
    reg = contexto.bloqueios_usuario.bloquear(usuario.id, alvo_id, contexto.agora(), motivo)
    return BloqueioOut(
        usuario_id=reg.bloqueado_id,
        nome=_nome_do_usuario(contexto, reg.bloqueado_id),
        criado_em=reg.criado_em,
    )


@router.delete(
    "/{usuario_id}",
    status_code=204,
    summary="Desbloquear um usuário (idempotente)",
)
def desbloquear_usuario(
    usuario_id: str,
    usuario: Usuario = Depends(exigir_papel(PapelUsuario.CLIENTE, PapelUsuario.PROFISSIONAL)),
    contexto: Contexto = Depends(obter_contexto),
) -> Response:
    _exigir_disponivel(contexto)
    contexto.bloqueios_usuario.desbloquear(usuario.id, usuario_id.strip())
    return Response(status_code=204)


@router.get(
    "",
    response_model=list[BloqueioOut],
    summary="Listar usuários bloqueados por mim",
)
def listar_bloqueados(
    usuario: Usuario = Depends(exigir_papel(PapelUsuario.CLIENTE, PapelUsuario.PROFISSIONAL)),
    contexto: Contexto = Depends(obter_contexto),
) -> list[BloqueioOut]:
    _exigir_disponivel(contexto)
    return [
        BloqueioOut(
            usuario_id=reg.bloqueado_id,
            nome=_nome_do_usuario(contexto, reg.bloqueado_id),
            criado_em=reg.criado_em,
        )
        for reg in contexto.bloqueios_usuario.listar(usuario.id)
    ]
