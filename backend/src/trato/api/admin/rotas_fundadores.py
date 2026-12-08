"""Rotas administrativas do Selo Fundador (limite de 50 profissionais)."""

from __future__ import annotations

from datetime import datetime

from fastapi import APIRouter, Depends, HTTPException, Request
from pydantic import BaseModel, ConfigDict, Field

from trato.api.admin.contexto import AdminContexto, Operador, exigir, obter_admin
from trato.api.admin.papeis import Permissao
from trato.api.contexto import Contexto, obter_contexto
from trato.profissional.repositorio import LimiteFundadoresErro, TabelaIndisponivelErro

LIMITE_FUNDADORES = 50

router = APIRouter(prefix="/v1/admin/profissionais", tags=["admin-profissionais"])


class FundadoresResumoOut(BaseModel):
    total: int
    limite: int = LIMITE_FUNDADORES


class DefinirFundadorIn(BaseModel):
    model_config = ConfigDict(extra="forbid", str_strip_whitespace=True)

    fundador: bool
    motivo: str = Field(min_length=3, max_length=1000)


class DefinirFundadorOut(BaseModel):
    usuario_id: str
    fundador: bool
    fundador_em: datetime | None = None
    total: int
    limite: int = LIMITE_FUNDADORES


def _modulo(request: Request):  # type: ignore[no-untyped-def]
    modulo = getattr(request.app.state, "modulo_profissional", None)
    if modulo is None:
        raise HTTPException(503, "Módulo de profissionais não está disponível.")
    return modulo


@router.get(
    "/fundadores/resumo",
    response_model=FundadoresResumoOut,
    summary="Resumo do Selo Fundador (total atual e limite de 50)",
)
def resumo_fundadores(
    request: Request,
    _: Operador = Depends(exigir(Permissao.VERIFICACOES_VER, Permissao.USUARIOS_BUSCAR)),
) -> FundadoresResumoOut:
    total, limite = _modulo(request).repo.resumo_fundadores(LIMITE_FUNDADORES)
    return FundadoresResumoOut(total=total, limite=limite)


@router.post(
    "/{usuario_id}/fundador",
    response_model=DefinirFundadorOut,
    summary="Conceder ou remover Selo Fundador de um profissional (limite 50, auditado)",
)
def definir_fundador(
    usuario_id: str,
    corpo: DefinirFundadorIn,
    request: Request,
    operador: Operador = Depends(exigir(Permissao.VERIFICACOES_DECIDIR, Permissao.USUARIOS_STATUS)),
    admin: AdminContexto = Depends(obter_admin),
    contexto: Contexto = Depends(obter_contexto),
) -> DefinirFundadorOut:
    repo = _modulo(request).repo
    antes_perfil = repo.obter(usuario_id)
    if antes_perfil is None:
        raise HTTPException(404, "Profissional não encontrado.")
    antes_flag = bool(antes_perfil.fundador)
    try:
        atualizado = repo.definir_fundador(
            usuario_id, corpo.fundador, contexto.agora(), limite=LIMITE_FUNDADORES
        )
    except LookupError as erro:
        raise HTTPException(404, "Profissional não encontrado.") from erro
    except LimiteFundadoresErro as erro:
        raise HTTPException(409, str(erro)) from erro
    except TabelaIndisponivelErro as erro:
        raise HTTPException(503, str(erro)) from erro

    admin.auditoria.registrar(
        ator_id=operador.id,
        acao="profissional.fundador_alterado",
        entidade="perfis_profissional",
        entidade_id=usuario_id,
        antes={"fundador": antes_flag},
        depois={"fundador": atualizado.fundador},
        motivo=corpo.motivo,
    )
    total, limite = repo.resumo_fundadores(LIMITE_FUNDADORES)
    return DefinirFundadorOut(
        usuario_id=atualizado.usuario_id,
        fundador=atualizado.fundador,
        fundador_em=atualizado.fundador_em,
        total=total,
        limite=limite,
    )
