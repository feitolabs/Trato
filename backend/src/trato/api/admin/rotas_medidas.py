"""Medidas de conta no painel (Termos 20). Permissão `medidas_aplicar`: mediador, líder de
suporte, segurança e administrador."""

from __future__ import annotations

import logging
import uuid
from datetime import datetime, timedelta
from typing import Literal

from fastapi import APIRouter, Depends, Query, Request, Response
from fastapi.responses import JSONResponse
from pydantic import BaseModel, ConfigDict, Field, StrictBool, StrictInt

from trato.api import medidas as regras
from trato.api import medidas_anexos as provas
from trato.api import pedidos_conta, portfolio_removido
from trato.api.admin.contexto import (
    AdminContexto,
    Operador,
    exigir,
    obter_admin,
    proteger_conta_da_equipe,
)
from trato.api.admin.modelos import Pagina
from trato.api.admin.papeis import Permissao
from trato.api.contexto import Contexto, obter_contexto
from trato.persistencia.erros import ErroPersistencia
from trato.persistencia.medidas import ABERTAS, Medida
from trato.persistencia.retorno_conta import hmacs_de_identificadores
from trato.profissional.repositorio import ItemPortfolio, id_da_bio, id_do_item

router = APIRouter(prefix="/v1/admin/medidas", tags=["admin: medidas de conta"])
URL_SEGUNDOS = 300  # link assinado curto
log = logging.getLogger("trato.medidas")

Tipo = Literal[
    "aviso", "restricao", "suspensao", "encerramento", "bloqueio_preventivo", "trava_saque",
    "remocao_conteudo",
]  # fmt: skip


class AplicarIn(BaseModel):
    model_config = ConfigDict(extra="forbid")

    usuario_id: str = Field(max_length=64)
    tipo: Tipo
    motivo: str = Field(min_length=10, max_length=2000, description="O usuário lê (20.4).")
    clausulas: list[str] = Field(min_length=1, max_length=20)
    dias: int | None = Field(None, ge=1, le=3650, strict=True, description="null: sem data final.")
    efeito_pedidos_valores: str = Field(regras.EFEITO_PADRAO, min_length=10, max_length=2000)
    como_contestar: str = Field(regras.COMO_CONTESTAR, min_length=10, max_length=2000)
    detalhe_adiado: bool = False
    justificativa_adiamento: str | None = Field(None, max_length=1000)
    nota_interna: str | None = Field(None, max_length=2000)
    infracao_grave: bool = False
    impedir_nova_conta: bool = False
    sem_falta: StrictBool | None = Field(
        None,
        description="Só em encerramento (13.10): sem falta do usuário. Sem resposta, os "
        "Tratinhos são guardados.",
    )
    identificadores_impedimento: dict[Literal["cpf", "email", "telefone"], str] | None = None
    motivo_fraude: StrictBool = Field(
        False, description="Só em trava_saque: adia a liberação no livro (20.6)."
    )
    limite_retencao_centavos: StrictInt | None = Field(
        None, gt=0, le=10**12, description="Obrigatório com fraude: o prejuízo apurado."
    )


class RemoverFotoIn(BaseModel):
    model_config = ConfigDict(extra="forbid", str_strip_whitespace=True)

    motivo: str = Field(min_length=10, max_length=2000, description="O profissional lê.")
    nota_interna: str | None = Field(None, max_length=2000, description="Só no painel.")


class ReverterIn(BaseModel):
    model_config = ConfigDict(extra="forbid")

    motivo: str = Field(min_length=10, max_length=1000)


class ApagarProvasIn(BaseModel):
    model_config = ConfigDict(extra="forbid")

    motivo: str = Field(min_length=10, max_length=1000)


class ApagarProvasOut(BaseModel):
    resultado: str = Field(description="ok | ja_anonimizada")
    arquivos: int
    removidos: int
    pendentes: int = Field(description="Acima de zero: chame de novo para repetir a remoção.")


class ContestarPorSacIn(BaseModel):
    model_config = ConfigDict(extra="forbid")

    versao: str = Field(min_length=1, max_length=4000)
    anexos: list[str] = Field(default_factory=list, max_length=provas.MAXIMO_DE_ANEXOS)


class AbrirAnexosIn(BaseModel):
    model_config = ConfigDict(extra="forbid")

    motivo: str = Field(min_length=10, max_length=500, description="Vai para a auditoria.")


class AnexoAbertoOut(regras.AnexoDaContestacaoOut):
    url: str
    expira_em_segundos: int


class DecidirMedidaIn(BaseModel):
    model_config = ConfigDict(extra="forbid")

    resultado: Literal["mantida", "alterada", "revertida"]
    resposta: str = Field(min_length=10, max_length=4000)
    dias_a_partir_de_hoje: int | None = Field(
        None, ge=1, le=3650, strict=True, description="Só em `alterada`: novo fim, mais curto."
    )
    mesmo_analista_justificativa: str | None = Field(None, max_length=1000)


class MedidaAdminOut(regras.MedidaOut):
    usuario_id: str
    usuario_nome: str | None = None
    motivo_completo: str
    origem: str
    aplicada_por: str | None = None
    nota_interna: str | None = None
    justificativa_adiamento: str | None = None
    revertida_por: str | None = None
    contestacao_analista_id: str | None = None
    # Nomes só no painel.
    aplicada_por_nome: str | None = None
    contestacao_analista_nome: str | None = None
    infracao_grave: bool = False
    impedir_nova_conta: bool = False
    sem_falta: bool | None = None
    motivo_fraude: bool = False
    limite_retencao_centavos: int | None = None
    conteudo_tipo: str | None = Field(
        None,
        description="`portfolio_foto`, `portfolio_texto`, `foto_perfil` ou `bio` na remoção "
        "(21.9).",
    )
    conteudo_id: str | None = None
    # 20.6: só em suspensão ou encerramento já em vigor.
    pedidos_futuros_cancelados: int = 0
    pedidos_em_andamento: int = 0
    pedidos_em_andamento_ids: list[str] = Field(default_factory=list)
    pedidos_futuros_pendentes_ids: list[str] = Field(default_factory=list)


def campos_de_pedidos(contexto: Contexto, usuario_id: str, desde) -> dict:
    r = pedidos_conta.resumo(contexto, usuario_id, desde)
    return {
        "pedidos_futuros_cancelados": r.futuros_cancelados,
        "pedidos_em_andamento": len(r.em_andamento),
        "pedidos_em_andamento_ids": list(r.em_andamento),
        "pedidos_futuros_pendentes_ids": list(r.futuros_pendentes),
    }


def _chave(valor: str | None) -> str:
    return str(valor or "").replace("-", "")


def nomes_de(admin: AdminContexto, ids: list[str | None]) -> dict[str, str]:
    """Nomes por id (com ou sem hífen)."""
    procurados = list({i for i in ids if i})
    if admin.usuarios is None or not procurados:
        return {}
    return {_chave(k): v for k, v in admin.usuarios.nomes(procurados).items()}


def _erro(status: int, codigo: str, mensagem: str) -> JSONResponse:
    return JSONResponse(status_code=status, content={"detail": mensagem, "codigo": codigo})


def _indisponivel() -> JSONResponse:
    return _erro(503, "indisponivel", "A tabela de medidas ainda não está disponível.")


def _out(
    contexto: Contexto, admin: AdminContexto, m: Medida, nomes: dict[str, str] | None = None
) -> MedidaAdminOut:
    c = contexto.medidas.contestacao(m.id or "")
    if nomes is None:
        nomes = nomes_de(admin, [m.usuario_id, m.aplicada_por, c.analista_id if c else None])
    em_vigor = m.tipo in pedidos_conta.TIPOS_QUE_CANCELAM and m.vigente(contexto.agora())
    return MedidaAdminOut(
        **(campos_de_pedidos(contexto, m.usuario_id, m.inicio_em) if em_vigor else {}),
        **regras.saida(contexto, m).model_dump(),
        usuario_id=m.usuario_id,
        usuario_nome=nomes.get(_chave(m.usuario_id)),
        aplicada_por_nome=nomes.get(_chave(m.aplicada_por)),
        contestacao_analista_nome=nomes.get(_chave(c.analista_id)) if c else None,
        motivo_completo=m.motivo,
        origem=m.origem,
        aplicada_por=m.aplicada_por,
        nota_interna=m.nota_interna,
        justificativa_adiamento=m.justificativa_adiamento,
        revertida_por=m.revertida_por,
        contestacao_analista_id=c.analista_id if c else None,
        infracao_grave=m.infracao_grave,
        impedir_nova_conta=m.impedir_nova_conta,
        sem_falta=m.sem_falta,
        motivo_fraude=m.motivo_fraude,
        limite_retencao_centavos=m.limite_retencao_centavos,
        conteudo_tipo=m.conteudo_tipo,
        conteudo_id=m.conteudo_id,
    )


def _auditar(
    admin: AdminContexto, operador: Operador, acao: str, m: Medida, motivo: str, **depois
) -> None:
    admin.auditoria.registrar(
        ator_id=operador.id,
        acao=f"bloqueio.medida_{acao}",
        entidade="usuarios",
        entidade_id=m.usuario_id,
        antes={},
        depois={"medida": m.protocolo, "tipo": m.tipo} | depois,
        motivo=motivo,
    )


@router.post("", response_model=MedidaAdminOut, status_code=201, summary="Aplicar medida")
def aplicar(
    corpo: AplicarIn,
    operador: Operador = Depends(exigir(Permissao.MEDIDAS_APLICAR)),
    admin: AdminContexto = Depends(obter_admin),
    contexto: Contexto = Depends(obter_contexto),
):
    if not contexto.medidas.disponivel():
        return _indisponivel()
    clausulas = tuple(c.strip() for c in corpo.clausulas if c.strip())
    motivo = corpo.motivo.strip()
    justificativa = (corpo.justificativa_adiamento or "").strip() or None
    if not clausulas or len(motivo) < 10:
        return _erro(422, "dados_incompletos", "Informe o motivo e as cláusulas.")
    if corpo.detalhe_adiado and not justificativa:
        return _erro(422, "falta_justificativa", "Adiar o detalhe exige justificativa (20.4).")
    if corpo.tipo == "encerramento" and corpo.dias is not None:
        return _erro(422, "prazo_invalido", "Encerramento não tem prazo.")
    if corpo.infracao_grave and corpo.tipo != "encerramento":
        return _erro(422, "infracao_grave_invalida", "Infração grave só se aplica a encerramento.")
    if corpo.sem_falta is not None and corpo.tipo != "encerramento":
        return _erro(422, "sem_falta_invalida", "sem_falta só se aplica a encerramento.")
    if corpo.sem_falta and corpo.infracao_grave:
        return _erro(422, "sem_falta_invalida", "Infração grave não é encerramento sem falta.")
    if corpo.impedir_nova_conta and not corpo.infracao_grave:
        return _erro(422, "impedimento_exige_grave", "Impedir nova conta exige infração grave.")
    if corpo.impedir_nova_conta and not contexto.retorno_conta.disponivel():
        return _erro(503, "indisponivel", "Tabela de impedimentos indisponível.")
    if corpo.usuario_id.replace("-", "") == operador.id.replace("-", ""):
        return _erro(403, "propria_conta", "Ninguém aplica medida na própria conta.")
    proteger_conta_da_equipe(admin, operador, corpo.usuario_id)
    if contexto.usuarios.detalhe(corpo.usuario_id) is None:
        return _erro(404, "usuario_nao_encontrado", "Usuário não encontrado.")
    dias, erro = regras.prazo_da_trava(
        contexto, corpo.tipo, corpo.motivo_fraude, corpo.limite_retencao_centavos, corpo.dias
    )
    if erro:
        return _erro(422, "trava_fraude_invalida", erro)
    agora = contexto.agora()
    with contexto.transacao():
        medida, nova = regras.aplicar(
            contexto,
            Medida(
                usuario_id=corpo.usuario_id,
                tipo=corpo.tipo,
                motivo=motivo,
                clausulas=clausulas,
                inicio_em=agora,
                fim_em=agora + timedelta(days=dias) if dias else None,
                motivo_fraude=corpo.motivo_fraude,
                limite_retencao_centavos=corpo.limite_retencao_centavos,
                efeito=corpo.efeito_pedidos_valores.strip(),
                como_contestar=corpo.como_contestar.strip(),
                aplicada_por=operador.id,
                nota_interna=corpo.nota_interna,
                detalhe_adiado=corpo.detalhe_adiado,
                justificativa_adiamento=justificativa,
                infracao_grave=corpo.infracao_grave,
                impedir_nova_conta=corpo.impedir_nova_conta,
                sem_falta=corpo.sem_falta,
            ),
        )
        if nova:
            impedidos = 0
            if corpo.impedir_nova_conta and medida.id:
                det = contexto.usuarios.detalhe(corpo.usuario_id) or {}
                extra = corpo.identificadores_impedimento or {}
                try:
                    pares = hmacs_de_identificadores(
                        cpf=extra.get("cpf") or det.get("cpf"),
                        email=extra.get("email") or det.get("email"),
                        telefone=extra.get("telefone") or det.get("telefone"),
                        exigir_pepper=True,
                    )
                except RuntimeError:
                    return _erro(503, "pepper_ausente", "Segredo de impedimento não configurado.")
                for tipo_id, h in pares:
                    _, criou = contexto.retorno_conta.registrar_impedimento(
                        medida.id, tipo_id, h, operador.id, agora
                    )
                    if criou:
                        impedidos += 1
            _auditar(
                admin,
                operador,
                "aplicada",
                medida,
                motivo[:500],
                infracao_grave=corpo.infracao_grave,
                impedir_nova_conta=corpo.impedir_nova_conta,
                impedimentos_registrados=impedidos,
                sem_falta=corpo.sem_falta,
                motivo_fraude=medida.motivo_fraude,
                limite_retencao_centavos=medida.limite_retencao_centavos,
            )
    saida = _out(contexto, admin, medida)
    return saida if nova else JSONResponse(status_code=200, content=saida.model_dump(mode="json"))


EFEITO_REMOCAO_FOTO = (
    "A foto saiu do seu portfólio e não aparece para ninguém. A conta, os pedidos e os valores "
    "não mudam. Se a medida for revertida, a foto volta."
)


@router.post(
    "/portfolio/{upload_id}/remover",
    response_model=MedidaAdminOut,
    status_code=201,
    summary="Remover foto de portfólio por direito autoral ou de imagem (21.9)",
    description="Repetir para a mesma foto ainda removida devolve 200 com a mesma medida, sem "
    "novo aviso. O profissional contesta pela medida (20.5); revertida, a foto volta.",
)
def remover_foto_do_portfolio(
    upload_id: str,
    corpo: RemoverFotoIn,
    request: Request,
    operador: Operador = Depends(exigir(Permissao.MEDIDAS_APLICAR)),
    admin: AdminContexto = Depends(obter_admin),
    contexto: Contexto = Depends(obter_contexto),
):
    if not contexto.medidas.disponivel():
        return _indisponivel()
    servico = getattr(request.app.state, "servico_uploads", None)
    if servico is None:
        return _erro(503, "indisponivel", "O serviço de arquivos não está disponível.")
    envio = servico.repo.solicitacao(upload_id)
    if envio is None or envio.destino != "portfolio" or envio.status != "concluida":
        return _erro(404, "foto_nao_encontrada", "Foto de portfólio não encontrada.")
    dono = str(envio.dono_id)
    detalhe = contexto.usuarios.detalhe(dono)
    if detalhe is None:  # o repositório de envios guarda o id sem hífen
        dono = str(uuid.UUID(dono)) if len(dono.replace("-", "")) == 32 else dono
        detalhe = contexto.usuarios.detalhe(dono)
    if detalhe is None:
        return _erro(404, "usuario_nao_encontrado", "Usuário não encontrado.")
    if _chave(dono) == _chave(operador.id):
        return _erro(403, "propria_conta", "Ninguém aplica medida na própria conta.")
    proteger_conta_da_equipe(admin, operador, dono)
    with contexto.transacao():
        medida, nova = regras.aplicar(
            contexto,
            Medida(
                usuario_id=dono,
                tipo=portfolio_removido.TIPO_MEDIDA,
                motivo=corpo.motivo,
                clausulas=("21.9",),
                inicio_em=contexto.agora(),
                efeito=EFEITO_REMOCAO_FOTO,
                como_contestar=regras.COMO_CONTESTAR,
                aplicada_por=operador.id,
                nota_interna=corpo.nota_interna,
                conteudo_tipo=portfolio_removido.CONTEUDO_FOTO,
                conteudo_id=envio.id,
            ),
        )
        if nova:
            _auditar(
                admin,
                operador,
                "aplicada",
                medida,
                corpo.motivo[:500],
                conteudo_tipo=medida.conteudo_tipo,
                conteudo_id=medida.conteudo_id,
            )
    saida = _out(contexto, admin, medida)
    return saida if nova else JSONResponse(status_code=200, content=saida.model_dump(mode="json"))


class FotoPortfolioAdminOut(BaseModel):
    upload_id: str
    estado: Literal["visivel", "removida"]
    url: str | None = Field(description="Link assinado curto; nulo se o arquivo não abriu agora.")
    content_type: str
    enviada_em: datetime
    medida_id: str | None = Field(None, description="Só na removida: a medida a reverter.")
    removida_em: datetime | None = None


class PortfolioAdminOut(BaseModel):
    profissional_id: str
    fotos: list[FotoPortfolioAdminOut]
    tem_mais: bool = Field(description="Há fotos mais antigas além do `limite`.")
    url_expira_em_segundos: int


@router.get(
    "/portfolio/{profissional_id}",
    response_model=PortfolioAdminOut,
    summary="Fotos de portfólio de um profissional, visíveis e removidas (21.9)",
)
def fotos_do_portfolio(
    profissional_id: str,
    request: Request,
    response: Response,
    limite: int = Query(100, ge=1, le=200),
    operador: Operador = Depends(exigir(Permissao.MEDIDAS_APLICAR)),
    admin: AdminContexto = Depends(obter_admin),
    contexto: Contexto = Depends(obter_contexto),
):
    if not contexto.medidas.disponivel():
        return _indisponivel()  # sem saber o que foi removido, não se diz o estado
    servico = getattr(request.app.state, "servico_uploads", None)
    if servico is None:
        return _erro(503, "indisponivel", "O serviço de arquivos não está disponível.")
    if _chave(profissional_id) == _chave(operador.id):
        return _erro(403, "propria_conta", "Ninguém aplica medida na própria conta.")
    proteger_conta_da_equipe(admin, operador, profissional_id)
    if contexto.usuarios.detalhe(profissional_id) is None:
        return _erro(404, "usuario_nao_encontrado", "Usuário não encontrado.")
    try:  # lista vazia diria que não há foto: falha de leitura é 503
        remocoes = portfolio_removido.remocoes_vigentes(contexto, profissional_id)
        envios = servico.repo.portfolio_do_dono(profissional_id, limite + 1, estrito=True)
    except ErroPersistencia:
        log.warning("portfólio não lido para o painel", exc_info=True)
        return _erro(503, "indisponivel", "Não foi possível ler o portfólio agora.")

    def url(envio) -> str | None:  # type: ignore[no-untyped-def]
        try:
            return servico.armazenamento.url_leitura(envio.bucket, envio.caminho, URL_SEGUNDOS)
        except Exception:  # noqa: BLE001 - sem o log do erro: pode citar o caminho
            log.warning("foto de portfólio sem link: %s", envio.id)
            return None

    fotos = []
    for envio in envios[:limite]:
        medida = remocoes.get(_chave(envio.id))
        fotos.append(
            FotoPortfolioAdminOut(
                upload_id=envio.id,
                estado="removida" if medida else "visivel",
                url=url(envio),
                content_type=envio.content_type,
                enviada_em=envio.criada_em,
                medida_id=medida.id if medida else None,
                removida_em=medida.inicio_em if medida else None,
            )
        )
    response.headers["Cache-Control"] = "no-store"
    return PortfolioAdminOut(
        profissional_id=profissional_id,
        fotos=fotos,
        tem_mais=len(envios) > limite,
        url_expira_em_segundos=URL_SEGUNDOS,
    )


class VarianteTextoOut(BaseModel):
    titulo: str
    descricao: str | None = None


class TextoPortfolioAdminOut(BaseModel):
    texto_id: str
    estado: Literal["visivel", "removido"]
    no_perfil: bool = Field(description="False: o profissional já apagou ou mudou o item.")
    titulo: str | None = None
    descricao: str | None = None
    medida_id: str | None = Field(None, description="Só no removido: a medida a reverter.")
    removido_em: datetime | None = None
    aviso: str | None = Field(None, description="Só no removido: o aviso, com o texto removido.")
    variantes: list[VarianteTextoOut] = Field(
        default_factory=list,
        description="TODOS os títulos e descrições do perfil com este `texto_id` (a remoção vale "
        "para todos; mostrar todos). O primeiro repete `titulo`/`descricao`. Vazio se saiu.",
    )


class TextosPortfolioAdminOut(BaseModel):
    profissional_id: str
    itens: list[TextoPortfolioAdminOut]


def _agrupar_por_id(itens) -> dict[str, list[ItemPortfolio]]:
    """Itens diferentes podem ter o mesmo id (ex.: a mesma foto com outro título): quem remove
    precisa ver todos, e o aviso citar o mesmo conjunto."""
    grupos: dict[str, list[ItemPortfolio]] = {}
    for item in itens:
        grupo = grupos.setdefault(id_do_item(item), [])
        if item not in grupo:
            grupo.append(item)
    return grupos


def _efeito_texto(itens: list[ItemPortfolio]) -> str:
    """Diz ao profissional O QUE saiu e guarda o texto como prova (o item não tem id)."""
    citados = " ".join(
        f'Título: "{i.titulo}".' + (f' Descrição: "{i.descricao}".' if i.descricao else "")
        for i in itens
    )
    return (
        f"Item de texto removido do seu portfólio. {citados} Não aparece para outras pessoas. A "
        "conta, os pedidos e os valores não mudam. Se a medida for revertida, volta a aparecer o "
        "que continuar no seu portfólio. Enquanto a remoção valer, você pode apagar, reordenar e "
        "adicionar fotos ao portfólio, mas não criar nem alterar textos."
    )


def _alvo_do_portfolio(
    profissional_id: str,
    request: Request,
    operador: Operador,
    admin: AdminContexto,
    contexto: Contexto,
):
    """As travas das rotas de texto. Devolve (resposta de erro, módulo de profissionais)."""
    if not contexto.medidas.disponivel():
        return _indisponivel(), None
    modulo = getattr(request.app.state, "modulo_profissional", None)
    if modulo is None:
        return _erro(503, "indisponivel", "O cadastro de profissionais não está disponível."), None
    if _chave(profissional_id) == _chave(operador.id):
        return _erro(403, "propria_conta", "Ninguém aplica medida na própria conta."), None
    proteger_conta_da_equipe(admin, operador, profissional_id)
    if contexto.usuarios.detalhe(profissional_id) is None:
        return _erro(404, "usuario_nao_encontrado", "Usuário não encontrado."), None
    return None, modulo


@router.get(
    "/portfolio/{profissional_id}/textos",
    response_model=TextosPortfolioAdminOut,
    summary="Itens de texto do portfólio, visíveis e removidos (21.9)",
)
def textos_do_portfolio(
    profissional_id: str,
    request: Request,
    response: Response,
    operador: Operador = Depends(exigir(Permissao.MEDIDAS_APLICAR)),
    admin: AdminContexto = Depends(obter_admin),
    contexto: Contexto = Depends(obter_contexto),
):
    erro, modulo = _alvo_do_portfolio(profissional_id, request, operador, admin, contexto)
    if erro is not None:
        return erro
    try:  # lista vazia diria que não há texto: falha de leitura é 503
        perfil = modulo.repo.obter(profissional_id)
        remocoes = portfolio_removido.remocoes_vigentes(
            contexto, profissional_id, portfolio_removido.CONTEUDO_TEXTO
        )
    except ErroPersistencia:
        log.warning("textos do portfólio não lidos para o painel", exc_info=True)
        return _erro(503, "indisponivel", "Não foi possível ler o portfólio agora.")
    atuais = _agrupar_por_id(perfil.portfolio if perfil else ())
    itens = []
    for texto_id, grupo in atuais.items():
        medida = remocoes.pop(_chave(texto_id), None)
        itens.append(
            TextoPortfolioAdminOut(
                texto_id=texto_id,
                estado="removido" if medida else "visivel",
                no_perfil=True,
                titulo=grupo[0].titulo,
                descricao=grupo[0].descricao,
                variantes=[VarianteTextoOut(titulo=i.titulo, descricao=i.descricao) for i in grupo],
                medida_id=medida.id if medida else None,
                removido_em=medida.inicio_em if medida else None,
                aviso=medida.efeito if medida else None,
            )
        )
    for chave, medida in remocoes.items():  # removidos que já saíram do perfil
        itens.append(
            TextoPortfolioAdminOut(
                texto_id=str(uuid.UUID(chave)),
                estado="removido",
                no_perfil=False,
                medida_id=medida.id,
                removido_em=medida.inicio_em,
                aviso=medida.efeito,
            )
        )
    response.headers["Cache-Control"] = "no-store"
    return TextosPortfolioAdminOut(profissional_id=profissional_id, itens=itens)


@router.post(
    "/portfolio/{profissional_id}/textos/{texto_id}/remover",
    response_model=MedidaAdminOut,
    status_code=201,
    summary="Remover item de texto do portfólio por violação de direito (21.9)",
    description="Repetir para o mesmo texto ainda removido devolve 200 com a mesma medida, sem "
    "novo aviso. Vale para todos os itens com este id (`variantes`); o aviso cita todos. "
    "Enquanto valer, o profissional não cria nem altera textos do portfólio (409 "
    "`texto_portfolio_travado`). Ele contesta pela medida (20.5); revertida, o texto volta.",
)
def remover_texto_do_portfolio(
    profissional_id: str,
    texto_id: str,
    corpo: RemoverFotoIn,
    request: Request,
    operador: Operador = Depends(exigir(Permissao.MEDIDAS_APLICAR)),
    admin: AdminContexto = Depends(obter_admin),
    contexto: Contexto = Depends(obter_contexto),
):
    erro, modulo = _alvo_do_portfolio(profissional_id, request, operador, admin, contexto)
    if erro is not None:
        return erro
    with contexto.transacao(), modulo.repo.sob_trava(profissional_id):
        # na fila do perfil: o profissional não salva entre esta leitura e a gravação
        perfil = modulo.repo.obter(profissional_id)
        grupo = next(
            (
                g
                for achado, g in _agrupar_por_id(perfil.portfolio if perfil else ()).items()
                if _chave(achado) == _chave(texto_id)
            ),
            None,
        )
        if grupo is None:
            # repetição depois de o profissional apagar o item: a remoção já feita responde
            anterior = portfolio_removido.remocoes_vigentes(
                contexto, profissional_id, portfolio_removido.CONTEUDO_TEXTO
            ).get(_chave(texto_id))
            if anterior is None:
                return _erro(404, "texto_nao_encontrado", "Item de texto não encontrado.")
            medida, nova = anterior, False
        else:
            medida, nova = regras.aplicar(
                contexto,
                Medida(
                    usuario_id=profissional_id,
                    tipo=portfolio_removido.TIPO_MEDIDA,
                    motivo=corpo.motivo,
                    clausulas=("21.9",),
                    inicio_em=contexto.agora(),
                    efeito=_efeito_texto(grupo),
                    como_contestar=regras.COMO_CONTESTAR,
                    aplicada_por=operador.id,
                    nota_interna=corpo.nota_interna,
                    conteudo_tipo=portfolio_removido.CONTEUDO_TEXTO,
                    conteudo_id=id_do_item(grupo[0]),
                ),
            )
        if nova:
            _auditar(
                admin,
                operador,
                "aplicada",
                medida,
                corpo.motivo[:500],
                conteudo_tipo=medida.conteudo_tipo,
                conteudo_id=medida.conteudo_id,
            )
    saida = _out(contexto, admin, medida)
    return saida if nova else JSONResponse(status_code=200, content=saida.model_dump(mode="json"))


class FotoPerfilAdminOut(BaseModel):
    upload_id: str | None = Field(description="Nulo: foto sem envio registrado (não removível).")
    estado: Literal["visivel", "removida"]
    url: str | None = Field(description="Link assinado curto; nulo se o arquivo não abriu agora.")
    medida_id: str | None = None
    removida_em: datetime | None = None


class BioAdminOut(BaseModel):
    bio_id: str
    texto: str
    estado: Literal["visivel", "removida"]
    medida_id: str | None = None
    removida_em: datetime | None = None


class PerfilConteudoAdminOut(BaseModel):
    usuario_id: str
    foto: FotoPerfilAdminOut | None = Field(description="A foto de perfil atual.")
    bio: BioAdminOut | None = Field(description="A biografia atual (profissional).")
    medidas_foto: list[str] = Field(description="Remoções de foto em vigor (para reverter).")
    medidas_bio: list[str] = Field(description="Remoções de biografia em vigor.")


def _alvo_do_perfil(usuario_id: str, operador, admin: AdminContexto, contexto: Contexto):
    if not contexto.medidas.disponivel():
        return _indisponivel()
    if _chave(usuario_id) == _chave(operador.id):
        return _erro(403, "propria_conta", "Ninguém aplica medida na própria conta.")
    proteger_conta_da_equipe(admin, operador, usuario_id)
    if contexto.usuarios.detalhe(usuario_id) is None:
        return _erro(404, "usuario_nao_encontrado", "Usuário não encontrado.")
    return None


@router.get(
    "/perfil/{usuario_id}",
    response_model=PerfilConteudoAdminOut,
    summary="Foto de perfil e biografia, visíveis ou removidas (21.9)",
)
def conteudo_do_perfil(
    usuario_id: str,
    request: Request,
    response: Response,
    operador: Operador = Depends(exigir(Permissao.MEDIDAS_APLICAR)),
    admin: AdminContexto = Depends(obter_admin),
    contexto: Contexto = Depends(obter_contexto),
):
    erro = _alvo_do_perfil(usuario_id, operador, admin, contexto)
    if erro is not None:
        return erro
    servico = getattr(request.app.state, "servico_uploads", None)
    modulo = getattr(request.app.state, "modulo_profissional", None)
    if servico is None or modulo is None:
        return _erro(503, "indisponivel", "Não foi possível ler o perfil agora.")
    try:  # "sem foto" ou "sem bio" por falha enganaria o analista: 503
        fotos = portfolio_removido.remocoes_vigentes(
            contexto, usuario_id, portfolio_removido.CONTEUDO_AVATAR
        )
        bios = portfolio_removido.remocoes_vigentes(
            contexto, usuario_id, portfolio_removido.CONTEUDO_BIO
        )
        caminho = servico.repo.foto_perfil(usuario_id)
        envio = servico.repo.avatar_do_caminho(usuario_id, caminho) if caminho else None
        perfil = modulo.repo.obter(usuario_id)
    except ErroPersistencia:
        log.warning("perfil não lido para o painel", exc_info=True)
        return _erro(503, "indisponivel", "Não foi possível ler o perfil agora.")
    foto = None
    if caminho:
        medida = fotos.get(_chave(envio.id)) if envio else None
        try:
            url = servico.armazenamento.url_leitura("avatar", caminho, URL_SEGUNDOS)
        except Exception:  # noqa: BLE001 - sem o log do erro: pode citar o caminho
            url = None
        foto = FotoPerfilAdminOut(
            upload_id=envio.id if envio else None,
            estado="removida" if medida else "visivel",
            url=url,
            medida_id=medida.id if medida else None,
            removida_em=medida.inicio_em if medida else None,
        )
    bio = None
    if perfil is not None and perfil.bio:
        bio_id = id_da_bio(perfil.bio)
        medida = bios.get(_chave(bio_id))
        bio = BioAdminOut(
            bio_id=bio_id,
            texto=perfil.bio,
            estado="removida" if medida else "visivel",
            medida_id=medida.id if medida else None,
            removida_em=medida.inicio_em if medida else None,
        )
    response.headers["Cache-Control"] = "no-store"
    return PerfilConteudoAdminOut(
        usuario_id=usuario_id,
        foto=foto,
        bio=bio,
        medidas_foto=[m.id for m in fotos.values()],
        medidas_bio=[m.id for m in bios.values()],
    )


def _remover_do_perfil(
    usuario_id: str,
    corpo: RemoverFotoIn,
    operador,
    admin: AdminContexto,
    contexto: Contexto,
    conteudo_tipo: str,
    conteudo_id: str,
    efeito: str,
):
    """Chamar dentro de `contexto.transacao()`."""
    medida, nova = regras.aplicar(
        contexto,
        Medida(
            usuario_id=usuario_id,
            tipo=portfolio_removido.TIPO_MEDIDA,
            motivo=corpo.motivo,
            clausulas=("21.9",),
            inicio_em=contexto.agora(),
            efeito=efeito,
            como_contestar=regras.COMO_CONTESTAR,
            aplicada_por=operador.id,
            nota_interna=corpo.nota_interna,
            conteudo_tipo=conteudo_tipo,
            conteudo_id=conteudo_id,
        ),
    )
    if nova:
        _auditar(
            admin,
            operador,
            "aplicada",
            medida,
            corpo.motivo[:500],
            conteudo_tipo=medida.conteudo_tipo,
            conteudo_id=medida.conteudo_id,
        )
    return medida, nova


EFEITO_REMOCAO_AVATAR = (
    "Sua foto de perfil foi removida e não aparece para ninguém. Você pode enviar outra foto. A "
    "conta, os pedidos e os valores não mudam. Se a medida for revertida e você não tiver "
    "trocado a foto, ela volta."
)


@router.post(
    "/perfil/{usuario_id}/foto/{upload_id}/remover",
    response_model=MedidaAdminOut,
    status_code=201,
    summary="Remover foto de perfil por direito autoral ou de imagem (21.9)",
)
def remover_foto_de_perfil(
    usuario_id: str,
    upload_id: str,
    corpo: RemoverFotoIn,
    request: Request,
    operador: Operador = Depends(exigir(Permissao.MEDIDAS_APLICAR)),
    admin: AdminContexto = Depends(obter_admin),
    contexto: Contexto = Depends(obter_contexto),
):
    erro = _alvo_do_perfil(usuario_id, operador, admin, contexto)
    if erro is not None:
        return erro
    servico = getattr(request.app.state, "servico_uploads", None)
    if servico is None:
        return _erro(503, "indisponivel", "O serviço de arquivos não está disponível.")
    try:
        # na fila da foto: o usuário não troca entre a conferência e a gravação
        with contexto.transacao(), servico.repo.trava_avatar(usuario_id):
            envio = servico.repo.solicitacao(upload_id, estrito=True)
            if (
                envio is None
                or envio.destino != "avatar"
                or envio.status != "concluida"
                or _chave(envio.dono_id) != _chave(usuario_id)
            ):
                return _erro(404, "foto_nao_encontrada", "Foto de perfil não encontrada.")
            anterior = portfolio_removido.remocoes_vigentes(
                contexto, usuario_id, portfolio_removido.CONTEUDO_AVATAR
            ).get(_chave(envio.id))
            if anterior is not None:  # repetição, mesmo que a foto já tenha sido trocada
                medida, nova = anterior, False
            elif servico.repo.foto_perfil(usuario_id) != envio.caminho:
                return _erro(
                    409, "foto_substituida", "Esta não é mais a foto de perfil. Atualize a tela."
                )
            else:
                medida, nova = _remover_do_perfil(
                    usuario_id, corpo, operador, admin, contexto,
                    portfolio_removido.CONTEUDO_AVATAR, envio.id, EFEITO_REMOCAO_AVATAR,
                )  # fmt: skip
    except ErroPersistencia:
        log.warning("foto de perfil não removida", exc_info=True)
        return _erro(503, "indisponivel", "Não foi possível remover a foto agora.")
    saida = _out(contexto, admin, medida)
    return saida if nova else JSONResponse(status_code=200, content=saida.model_dump(mode="json"))


@router.post(
    "/perfil/{usuario_id}/bio/{bio_id}/remover",
    response_model=MedidaAdminOut,
    status_code=201,
    summary="Remover biografia por violação de direito (21.9)",
)
def remover_bio(
    usuario_id: str,
    bio_id: str,
    corpo: RemoverFotoIn,
    request: Request,
    operador: Operador = Depends(exigir(Permissao.MEDIDAS_APLICAR)),
    admin: AdminContexto = Depends(obter_admin),
    contexto: Contexto = Depends(obter_contexto),
):
    erro, modulo = _alvo_do_portfolio(usuario_id, request, operador, admin, contexto)
    if erro is not None:
        return erro
    with contexto.transacao(), modulo.repo.sob_trava(usuario_id):
        perfil = modulo.repo.obter(usuario_id)
        texto = perfil.bio if perfil else None
        if texto and _chave(id_da_bio(texto)) == _chave(bio_id):
            medida, nova = _remover_do_perfil(
                usuario_id, corpo, operador, admin, contexto,
                portfolio_removido.CONTEUDO_BIO, id_da_bio(texto),
                f'Sua biografia foi removida. Texto: "{texto}". Não aparece para outras '
                "pessoas. A conta, os pedidos e os valores não mudam. Enquanto a remoção valer, "
                "você pode apagar a biografia, mas não escrever outra. Se a medida for "
                "revertida, volta a aparecer o que continuar no perfil.",
            )  # fmt: skip
        else:  # repetição depois de o profissional apagar: a remoção já feita responde
            anterior = portfolio_removido.remocoes_vigentes(
                contexto, usuario_id, portfolio_removido.CONTEUDO_BIO
            ).get(_chave(bio_id))
            if anterior is None:
                return _erro(404, "bio_nao_encontrada", "Biografia não encontrada.")
            medida, nova = anterior, False
    saida = _out(contexto, admin, medida)
    return saida if nova else JSONResponse(status_code=200, content=saida.model_dump(mode="json"))


@router.get("", response_model=Pagina[MedidaAdminOut], summary="Medidas aplicadas")
def listar(
    usuario_id: str | None = None,
    tipo: Tipo | None = None,
    vigentes: bool = False,
    contestacao_aberta: bool = False,
    limite: int = Query(20, ge=1, le=100),
    deslocamento: int = Query(0, ge=0),
    _: Operador = Depends(exigir(Permissao.MEDIDAS_APLICAR)),
    admin: AdminContexto = Depends(obter_admin),
    contexto: Contexto = Depends(obter_contexto),
):
    if not contexto.medidas.disponivel():
        return _indisponivel()
    itens, total = contexto.medidas.listar(
        usuario_id=usuario_id,
        tipo=tipo,
        vigentes_em=contexto.agora() if vigentes else None,
        contestacao_aberta=contestacao_aberta,
        limite=limite,
        deslocamento=deslocamento,
    )
    contestacoes = [contexto.medidas.contestacao(m.id or "") for m in itens]
    nomes = nomes_de(
        admin,
        [m.usuario_id for m in itens]
        + [m.aplicada_por for m in itens]
        + [c.analista_id for c in contestacoes if c],
    )
    return Pagina(
        itens=[_out(contexto, admin, m, nomes) for m in itens],
        total=total,
        limite=limite,
        deslocamento=deslocamento,
    )


class TravaFraudeConfigOut(BaseModel):
    prazo_maximo_dias: int = Field(
        description="Máximo de `dias` da trava por fraude (configuração; sem valor, 30)."
    )


@router.get(
    "/trava-fraude",
    response_model=TravaFraudeConfigOut,
    summary="Prazo máximo configurado da trava de saque por fraude",
)
def configuracao_da_trava_por_fraude(
    _: Operador = Depends(exigir(Permissao.MEDIDAS_APLICAR)),
    contexto: Contexto = Depends(obter_contexto),
) -> TravaFraudeConfigOut:
    return TravaFraudeConfigOut(prazo_maximo_dias=contexto.medidas.prazo_maximo_trava_fraude_dias())


@router.get("/{medida_id}", response_model=MedidaAdminOut, summary="Medida")
def ver(
    medida_id: str,
    _: Operador = Depends(exigir(Permissao.MEDIDAS_APLICAR)),
    admin: AdminContexto = Depends(obter_admin),
    contexto: Contexto = Depends(obter_contexto),
):
    if not contexto.medidas.disponivel():
        return _indisponivel()
    medida = contexto.medidas.obter(medida_id)
    if medida is None:
        return _erro(404, "nao_encontrada", "Medida não encontrada.")
    return _out(contexto, admin, medida)


@router.post("/{medida_id}/reverter", response_model=MedidaAdminOut, summary="Reverter a medida")
def reverter(
    medida_id: str,
    corpo: ReverterIn,
    operador: Operador = Depends(exigir(Permissao.MEDIDAS_APLICAR)),
    admin: AdminContexto = Depends(obter_admin),
    contexto: Contexto = Depends(obter_contexto),
):
    if not contexto.medidas.disponivel():
        return _indisponivel()
    medida = contexto.medidas.obter(medida_id)
    if medida is None:
        return _erro(404, "nao_encontrada", "Medida não encontrada.")
    proteger_conta_da_equipe(admin, operador, medida.usuario_id)
    with contexto.transacao():
        if not regras.reverter(contexto, medida, operador.id):
            return _erro(409, "ja_revertida", "Esta medida já foi revertida.")
        _auditar(admin, operador, "revertida", medida, corpo.motivo)
    return _out(contexto, admin, contexto.medidas.obter(medida_id))


@router.post(
    "/{medida_id}/contestacao",
    response_model=MedidaAdminOut,
    summary="Registrar contestação recebida pelo atendimento",
)
def contestar_por_sac(
    medida_id: str,
    corpo: ContestarPorSacIn,
    request: Request,
    operador: Operador = Depends(exigir(Permissao.MEDIDAS_APLICAR)),
    admin: AdminContexto = Depends(obter_admin),
    contexto: Contexto = Depends(obter_contexto),
):
    if not contexto.medidas.disponivel():
        return _indisponivel()
    medida = contexto.medidas.obter(medida_id)
    if medida is None:
        return _erro(404, "nao_encontrada", "Medida não encontrada.")
    versao = corpo.versao.strip()
    try:
        with contexto.transacao():
            _, nova = provas.contestar(
                contexto,
                getattr(request.app.state, "servico_uploads", None),
                medida,
                versao,
                "sac",
                corpo.anexos,
            )
            if nova:
                _auditar(admin, operador, "contestada", medida, "Contestação recebida no SAC.")
    except provas.ErroDeContestacao as erro:
        return _erro(erro.status, erro.codigo, erro.mensagem)
    return _out(contexto, admin, medida)


@router.post(
    "/{medida_id}/contestacao/decisao",
    response_model=MedidaAdminOut,
    summary="Responder a contestação (outro analista quando possível)",
)
def decidir(
    medida_id: str,
    corpo: DecidirMedidaIn,
    operador: Operador = Depends(exigir(Permissao.MEDIDAS_APLICAR)),
    admin: AdminContexto = Depends(obter_admin),
    contexto: Contexto = Depends(obter_contexto),
):
    from dataclasses import replace

    if not contexto.medidas.disponivel():
        return _indisponivel()
    medida = contexto.medidas.obter(medida_id)
    contestacao = contexto.medidas.contestacao(medida_id) if medida else None
    if medida is None or contestacao is None:
        return _erro(404, "nao_encontrada", "Não há contestação desta medida.")
    proteger_conta_da_equipe(admin, operador, medida.usuario_id)  # decidir pode reverter
    if contestacao.status not in ABERTAS:
        return _erro(409, "ja_decidida", "A contestação já foi decidida.")
    mesmo = str(medida.aplicada_por).replace("-", "") == operador.id.replace("-", "")
    justificativa = (corpo.mesmo_analista_justificativa or "").strip()
    if mesmo and len(justificativa) < 10:
        return _erro(
            422,
            "mesmo_analista",
            "Você aplicou a medida: passe a outro analista ou justifique por que não é possível.",
        )
    resposta = corpo.resposta.strip()
    if len(resposta) < 10:
        return _erro(422, "resposta_curta", "Escreva a resposta ao usuário.")
    if (corpo.resultado == "alterada") != (corpo.dias_a_partir_de_hoje is not None):
        return _erro(422, "prazo_invalido", "Informe o novo prazo só quando alterar a medida.")
    agora = contexto.agora()
    novo_fim = None
    if corpo.resultado == "alterada":
        novo_fim = agora + timedelta(days=corpo.dias_a_partir_de_hoje or 0)
        if medida.tipo == "encerramento" or (medida.fim_em and novo_fim >= medida.fim_em):
            return _erro(422, "prazo_invalido", "A alteração precisa encurtar a medida.")
    with contexto.transacao():
        decidida = replace(
            contestacao,
            status=corpo.resultado,
            analista_id=operador.id,
            resposta=resposta,
            mesmo_analista_justificativa=justificativa if mesmo else None,
            decidida_em=agora,
        )
        if not contexto.medidas.decidir_contestacao(decidida):
            return _erro(409, "ja_decidida", "A contestação já foi decidida.")
        if corpo.resultado == "revertida":
            regras.reverter(contexto, medida, operador.id)
        elif novo_fim is not None:
            contexto.medidas.mudar(medida_id, {"fim_em": novo_fim})
        _auditar(
            admin, operador, "contestacao_decidida", medida, resposta[:500],
            resultado=corpo.resultado,
        )  # fmt: skip
        regras.avisar_resposta(contexto, medida, corpo.resultado, resposta)
    return _out(contexto, admin, contexto.medidas.obter(medida_id))


@router.post(
    "/{medida_id}/contestacao/anexos",
    response_model=provas.AnexoParaEnvioOut,
    status_code=201,
    summary="Pedir o envio de uma prova recebida pelo atendimento",
)
def pedir_anexo_por_sac(
    medida_id: str,
    corpo: provas.PedirAnexoIn,
    request: Request,
    operador: Operador = Depends(exigir(Permissao.MEDIDAS_APLICAR)),
    admin: AdminContexto = Depends(obter_admin),
    contexto: Contexto = Depends(obter_contexto),
):
    if not contexto.medidas.disponivel():
        return _indisponivel()
    medida = contexto.medidas.obter(medida_id)
    if medida is None:
        return _erro(404, "nao_encontrada", "Medida não encontrada.")
    try:
        envio = provas.pedir_envio(
            contexto, getattr(request.app.state, "servico_uploads", None), medida, corpo
        )
    except provas.ErroDeContestacao as erro:
        return _erro(erro.status, erro.codigo, erro.mensagem)
    _auditar(admin, operador, "prova_pedida", medida, "Envio de prova pelo atendimento.")
    return envio


@router.post(
    "/{medida_id}/contestacao/anexos/abrir",
    response_model=list[AnexoAbertoOut],
    summary="Abrir as provas da contestação com link curto (acesso auditado)",
)
def abrir_anexos(
    medida_id: str,
    corpo: AbrirAnexosIn,
    request: Request,
    operador: Operador = Depends(exigir(Permissao.MEDIDAS_APLICAR)),
    admin: AdminContexto = Depends(obter_admin),
    contexto: Contexto = Depends(obter_contexto),
):
    motivo = corpo.motivo.strip()
    if len(motivo) < 10:
        return _erro(422, "motivo_invalido", "Explique o motivo do acesso.")
    if not contexto.medidas.disponivel():
        return _indisponivel()
    medida = contexto.medidas.obter(medida_id)
    contestacao = contexto.medidas.contestacao(medida_id) if medida else None
    if medida is None or contestacao is None:
        return _erro(404, "nao_encontrada", "Não há contestação desta medida.")
    servico = getattr(request.app.state, "servico_uploads", None)
    if servico is None:
        return _erro(503, "indisponivel", "O envio de arquivos não está disponível.")
    with contexto.transacao():  # a auditoria vem antes dos links
        admin.auditoria.registrar(
            ator_id=operador.id,
            acao="dado_pessoal.medida_anexos_vistos",
            entidade="usuarios",
            entidade_id=medida.usuario_id,
            antes={},
            depois={"medida": medida.protocolo},
            motivo=motivo,
        )
    return [
        AnexoAbertoOut(
            anexo_id=a["anexo_id"],
            content_type=a["content_type"],
            tamanho_bytes=a["tamanho_bytes"],
            url=servico.armazenamento.url_leitura(a["bucket"], a["caminho"], URL_SEGUNDOS),
            expira_em_segundos=URL_SEGUNDOS,
        )
        for a in contestacao.anexos
    ]


_ANONIMIZAR_ERROS = {
    "nao_encontrada": (404, "Contestação não encontrada."),
    "nao_decidida": (409, "A contestação ainda não foi respondida."),
    "analista_invalido": (403, "Só o encarregado de dados ou o administrador."),
    "indisponivel": (503, "A anonimização ainda não está disponível."),
}


@router.post(
    "/contestacoes/{contestacao_id}/anonimizacao",
    response_model=ApagarProvasOut,
    summary="LGPD: apagar texto e arquivos de uma contestação decidida",
    description=(
        "Nada sai por prazo: é um pedido expresso do encarregado ou do administrador. Se o "
        "armazenamento falhar, repetir a chamada apaga o que faltou (caminhos na auditoria)."
    ),
)
def apagar_provas(
    contestacao_id: str,
    corpo: ApagarProvasIn,
    request: Request,
    operador: Operador = Depends(exigir(Permissao.LGPD_APAGAR_PROVAS)),
    admin: AdminContexto = Depends(obter_admin),
    contexto: Contexto = Depends(obter_contexto),
):
    motivo = corpo.motivo.strip()
    if len(motivo) < 10:
        return _erro(422, "motivo_invalido", "Explique o motivo.")
    if not contexto.medidas.disponivel():
        return _indisponivel()
    servico = getattr(request.app.state, "servico_uploads", None)
    if servico is None:  # sem armazenamento não apaga nem o texto: faz tudo junto
        return _erro(503, "indisponivel", "O armazenamento de arquivos não está disponível.")
    with contexto.transacao():  # o banco audita junto, com os caminhos
        resultado, devolvidos = contexto.medidas.anonimizar_contestacao(
            contestacao_id, operador.id, motivo
        )
        if resultado in _ANONIMIZAR_ERROS:
            status, mensagem = _ANONIMIZAR_ERROS[resultado]
            return _erro(status, resultado, mensagem)
    guardados = contexto.medidas.arquivos_anonimizados(contestacao_id)
    arquivos = list(dict.fromkeys([*devolvidos, *guardados]))
    removidos = 0
    for bucket, caminho in arquivos:
        try:
            servico.armazenamento.remover(bucket, caminho)
            removidos += 1
        except Exception:  # noqa: BLE001 - fica pendente; a repetição tenta de novo
            log.exception("Não consegui apagar uma prova anonimizada")
    admin.auditoria.registrar(
        ator_id=operador.id,
        acao="dado_pessoal.provas_contestacao_removidas",
        entidade="medida_contestacao",
        entidade_id=contestacao_id,
        depois={"arquivos": len(arquivos), "removidos": removidos},
        motivo=motivo,
    )
    return ApagarProvasOut(
        resultado=resultado,
        arquivos=len(arquivos),
        removidos=removidos,
        pendentes=len(arquivos) - removidos,
    )
