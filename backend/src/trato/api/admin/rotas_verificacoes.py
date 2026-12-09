"""Verificação de profissionais: fila, detalhe (documentos mascarados), URL assinada e decisão."""

from __future__ import annotations

from fastapi import APIRouter, Depends, HTTPException, Query, Request
from fastapi.responses import JSONResponse

from trato.api.admin.contexto import AdminContexto, Operador, exigir, obter_admin
from trato.api.admin.modelos import (
    AssumirIn,
    ComMotivo,
    DecisaoVerificacaoIn,
    DocumentoOut,
    EnvioAnteriorOut,
    Pagina,
    UrlDocumentoOut,
    VerificacaoOut,
)
from trato.api.admin.papeis import Permissao
from trato.api.admin.repositorios import VerificacaoAdmin
from trato.api.contexto import Contexto, obter_contexto
from trato.api.rotas_mei import servico_mei
from trato.api.selo import APROVACAO_BLOQUEADA, SeloRetiradoErro, selo_retirado
from trato.profissional.mei import RegistroMei, StatusMei
from trato.profissional.relevancia import maximo_de_destaque

router = APIRouter(prefix="/v1/admin/verificacoes", tags=["admin: verificação"])

STATUS_DA_FILA = ("enviada", "em_analise")
STATUS_VALIDOS = ("enviada", "em_analise", "aprovada", "recusada")


MEI_OBRIGATORIO = "Aprovação bloqueada: o profissional precisa de um MEI válido (CNPJ validado)."


class MeiObrigatorioErro(HTTPException):
    codigo = "mei_obrigatorio"

    def __init__(self) -> None:
        super().__init__(409, MEI_OBRIGATORIO)


async def tratar_mei_obrigatorio(_: Request, erro: MeiObrigatorioErro) -> JSONResponse:
    return JSONResponse(
        status_code=erro.status_code, content={"detail": erro.detail, "codigo": erro.codigo}
    )


def _registro_mei(request: Request, profissional_id: str) -> RegistroMei:
    try:
        return servico_mei(request).status(profissional_id)
    except Exception:  # noqa: BLE001 - leitura do detalhe nunca derruba a fila
        return RegistroMei(profissional_id)


def _mascarar_cnpj(cnpj: str | None) -> str | None:
    if not cnpj:
        return None
    return "*" * (len(cnpj) - 4) + cnpj[-4:]


def _saida(v: VerificacaoAdmin, mei: RegistroMei | None = None) -> VerificacaoOut:
    mei = mei or RegistroMei(v.profissional_id)
    return VerificacaoOut(
        mei_status=mei.mei_status.value,
        cnpj_mascarado=_mascarar_cnpj(mei.cnpj),
        id=v.id,
        profissional_id=v.profissional_id,
        profissional_nome=v.profissional_nome,
        nivel_solicitado=v.nivel_solicitado,
        status=v.status,
        enviada_em=v.enviada_em,
        decidida_em=v.decidida_em,
        motivo_recusa=v.motivo_recusa,
        cpf_mascarado=v.cpf_mascarado,
        documentos=[
            DocumentoOut(id=d.id, tipo=d.tipo, validade_em=d.validade_em) for d in v.documentos
        ],
        publico_id=v.publico_id,
        categorias=list(v.categorias),
        cidade=v.cidade,
        envios_anteriores=[
            EnvioAnteriorOut(enviado_em=e.enviado_em, status=e.status, motivo=e.motivo)
            for e in v.envios_anteriores
        ],
        analista_id=v.analista_id,
        analista_nome=v.analista_nome,
    )


@router.get("", response_model=Pagina[VerificacaoOut], summary="Fila de verificações")
def listar(
    request: Request,
    status: list[str] | None = Query(None, description="Padrão: enviada e em_analise."),
    busca: str | None = Query(None, max_length=80, description="Nome ou id curto (PRO-XXXX)."),
    limite: int = Query(20, ge=1, le=100),
    deslocamento: int = Query(0, ge=0),
    _: Operador = Depends(exigir(Permissao.VERIFICACOES_VER)),
    admin: AdminContexto = Depends(obter_admin),
) -> Pagina[VerificacaoOut]:
    escolhidos = tuple(status) if status else STATUS_DA_FILA
    if any(s not in STATUS_VALIDOS for s in escolhidos):
        raise HTTPException(422, f"status deve ser um de: {', '.join(STATUS_VALIDOS)}.")
    itens, total = admin.verificacoes.listar(escolhidos, limite, deslocamento, busca)
    return Pagina(
        itens=[_saida(v, _registro_mei(request, v.profissional_id)) for v in itens],
        total=total,
        limite=limite,
        deslocamento=deslocamento,
    )


@router.get("/contagem", summary="Quantas verificações há em cada status")
def contagem(
    _: Operador = Depends(exigir(Permissao.VERIFICACOES_VER)),
    admin: AdminContexto = Depends(obter_admin),
) -> dict[str, int]:
    return admin.verificacoes.contar()


@router.get("/{verificacao_id}", response_model=VerificacaoOut, summary="Detalhe (sem arquivos)")
def detalhe(
    verificacao_id: str,
    request: Request,
    _: Operador = Depends(exigir(Permissao.VERIFICACOES_VER)),
    admin: AdminContexto = Depends(obter_admin),
) -> VerificacaoOut:
    achada = admin.verificacoes.obter(verificacao_id)
    if achada is None:
        raise HTTPException(404, "Verificação não encontrada.")
    return _saida(achada, _registro_mei(request, achada.profissional_id))


@router.post(
    "/{verificacao_id}/documentos/{documento_id}/url",
    response_model=UrlDocumentoOut,
    summary="URL assinada curta de um documento (só o papel cadastro)",
    description=(
        "Revelar documento é acesso a dado pessoal: exige motivo e grava `dado_pessoal."
        "documento_revelado` na auditoria ANTES de gerar a URL. O caminho no storage nunca sai."
    ),
)
def url_do_documento(
    verificacao_id: str,
    documento_id: str,
    corpo: ComMotivo,
    operador: Operador = Depends(exigir(Permissao.DOCUMENTOS_REVELAR)),
    admin: AdminContexto = Depends(obter_admin),
) -> UrlDocumentoOut:
    caminho = admin.verificacoes.caminho_do_documento(verificacao_id, documento_id)
    if caminho is None:
        raise HTTPException(404, "Documento não encontrado.")
    if admin.assinador is None:
        raise HTTPException(503, "A assinatura de URL do storage ainda não está configurada.")
    admin.auditoria.registrar(
        ator_id=operador.id,
        acao="dado_pessoal.documento_revelado",
        entidade="verificacoes",
        entidade_id=verificacao_id,
        depois={"documento_id": documento_id, "expira_em_segundos": admin.segundos_url},
        motivo=corpo.motivo,
    )
    url = admin.assinador.assinar(caminho, admin.segundos_url)
    return UrlDocumentoOut(url=url, expira_em_segundos=admin.segundos_url)


@router.post(
    "/{verificacao_id}/assumir",
    response_model=VerificacaoOut,
    summary="Assumir a análise (vai para em_analise com você como responsável)",
    description=(
        "Se outra pessoa já assumiu, responde 409; com `substituir=true` a análise passa para "
        "você e a troca fica na auditoria. Cadastro já decidido responde 409."
    ),
)
def assumir(
    verificacao_id: str,
    corpo: AssumirIn,
    request: Request,
    operador: Operador = Depends(exigir(Permissao.VERIFICACOES_DECIDIR)),
    admin: AdminContexto = Depends(obter_admin),
) -> VerificacaoOut:
    if admin.verificacoes.obter(verificacao_id) is None:
        raise HTTPException(404, "Verificação não encontrada.")
    admin.verificacoes.assumir(verificacao_id, operador.id, corpo.motivo, corpo.substituir)
    nova = admin.verificacoes.obter(verificacao_id)
    return _saida(nova, _registro_mei(request, nova.profissional_id))  # type: ignore[union-attr]


@router.post(
    "/{verificacao_id}/decisao",
    response_model=VerificacaoOut,
    summary="Aprovar ou recusar, sempre com motivo",
)
def decidir(
    verificacao_id: str,
    corpo: DecisaoVerificacaoIn,
    request: Request,
    operador: Operador = Depends(exigir(Permissao.VERIFICACOES_DECIDIR)),
    admin: AdminContexto = Depends(obter_admin),
    contexto: Contexto = Depends(obter_contexto),
) -> VerificacaoOut:
    atual = admin.verificacoes.obter(verificacao_id)
    if atual is None:
        raise HTTPException(404, "Verificação não encontrada.")
    # 10.3: aprovar não devolve selo retirado; regularizar é ação à parte. O banco também
    # recusa (a decisão inteira volta atrás).
    if corpo.aprovar and selo_retirado(contexto, atual.profissional_id):
        raise SeloRetiradoErro(APROVACAO_BLOQUEADA)
    # MEI é obrigatório ANTES da aprovação (recusar é livre). Quem já está aprovado não é
    # afetado: pedido de nível maior de quem já é profissional não exige MEI de novo.
    if (
        corpo.aprovar
        and contexto.usuarios.status_perfil_profissional(atual.profissional_id) != "aprovado"
    ):
        mei = _registro_mei(request, atual.profissional_id)
        if mei.mei_status is not StatusMei.VALIDO or mei.tipo_cnpj != "mei":
            raise MeiObrigatorioErro
    admin.verificacoes.decidir(verificacao_id, operador.id, corpo.aprovar, corpo.motivo)
    if corpo.aprovar:
        _conceder_destaque_indicador(request, contexto, atual.profissional_id)
    nova = admin.verificacoes.obter(verificacao_id)
    return _saida(nova, _registro_mei(request, nova.profissional_id))  # type: ignore[union-attr]


def _conceder_destaque_indicador(
    request: Request, contexto: Contexto, indicado_usuario_id: str
) -> None:
    """Se o profissional aprovado foi indicado por outro profissional, concede +7 dias de
    destaque na busca (cumulativo e idempotente). Degrada com segurança sem a tabela."""
    try:
        modulo = getattr(request.app.state, "modulo_profissional", None)
        if modulo is None:
            return
        ind = contexto.indicacoes.do_indicado(indicado_usuario_id)
        if ind is None or ind.status in ("bloqueada", "cancelada"):
            return
        if ind.indicador_id == indicado_usuario_id:
            return
        if modulo.repo.obter(ind.indicador_id) is None:
            return
        modulo.repo.conceder_destaque_indicacao(
            ind.indicador_id,
            indicado_usuario_id,
            contexto.agora(),
            dias=7,
            maximo_dias=maximo_de_destaque(contexto.config),
        )
    except Exception:  # noqa: BLE001 - ausência de tabela/coluna não derruba a aprovação
        import logging

        logging.getLogger(__name__).warning("Destaque de indicação não concedido", exc_info=True)
