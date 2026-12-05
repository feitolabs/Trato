"""Atendimento no painel (Termos 25). Ver: `suporte_ver`; registrar e responder: `sac_responder`.

A contestação da retenção por cliente ausente também é um chamado, mas só se encerra pela
decisão de outro analista (`/v1/admin/ausencias/{pedido_id}/contestacao/decisao`).
"""

from __future__ import annotations

import threading
from contextlib import nullcontext
from datetime import datetime
from typing import Any, Literal

from fastapi import APIRouter, Depends, HTTPException, Query, Request, Response
from pydantic import AwareDatetime, BaseModel, ConfigDict, Field, StrictInt

from trato.api import checkin_offline
from trato.api.admin.contexto import AdminContexto, Operador, exigir, obter_admin
from trato.api.admin.modelos import Pagina
from trato.api.admin.papeis import PapelEquipe, Permissao, pode
from trato.api.avisos import avisar_partes
from trato.api.contexto import Contexto, obter_contexto
from trato.api.garantia_relato import ASSUNTO as ASSUNTO_GARANTIA
from trato.api.garantia_relato import (
    MARCA_DECIDIDO_POR,
    MARCA_DECISAO,
    MARCA_PROPOSTA,
    MARCA_SOLUCAO,
    PREFIXO_CONTESTACAO,
    PROCEDENTE,
    REVISTA,
    anexos_citados,
    assunto_de_garantia,
    contestacoes_do_relato,
    contestar_ate,
    decidido_por,
    decisao_do_relato,
    eh_contestacao_de_garantia,
    proposta_do_relato,
    relato_contestado,
    solucao_do_relato,
)
from trato.api.rotas_sac import (
    Categoria,
    confirmar_ao_usuario,
    eh_contestacao_de_retencao,
    exigir_tabelas,
    prazo_de_resposta,
)
from trato.financeiro import periodo
from trato.financeiro.ledger import reembolso_total_com_custo, taxa_descontada
from trato.notificacoes.eventos import Evento
from trato.pedidos.estados import Estado
from trato.persistencia.chamados import ASSUNTO as ASSUNTO_CONTESTACAO
from trato.persistencia.erros import ErroPersistencia
from trato.persistencia.sac import ENCERRADO, Chamado, Filtro, MensagemChamado

router = APIRouter(prefix="/v1/admin/chamados", tags=["admin: atendimento"])


class ContatoIn(BaseModel):
    model_config = ConfigDict(extra="forbid")

    canal: Literal["telefone", "email", "whatsapp", "painel"]
    categoria: Categoria
    assunto: str = Field(min_length=3, max_length=200)
    texto: str = Field(min_length=1, max_length=4000)
    usuario_id: str | None = Field(None, max_length=64)
    nome_contato: str | None = Field(None, max_length=200)
    contato: str | None = Field(None, max_length=320)
    pedido_id: str | None = Field(None, max_length=64)
    prioridade: Literal["baixa", "normal", "alta", "urgente"] = "normal"


class AssumirChamadoIn(BaseModel):
    model_config = ConfigDict(extra="forbid")

    substituir: bool = False


class RespostaIn(BaseModel):
    model_config = ConfigDict(extra="forbid")

    texto: str = Field(min_length=1, max_length=4000)
    interna: bool = False
    aguardar_usuario: bool = False


class PrazoIn(BaseModel):
    model_config = ConfigDict(extra="forbid")

    novo_prazo_ate: AwareDatetime
    motivo: str = Field(min_length=10, max_length=1000, description="O usuário lê este texto.")


class EncerrarIn(BaseModel):
    model_config = ConfigDict(extra="forbid")

    mensagem: str = Field(min_length=10, max_length=4000, description="Resposta final ao usuário.")
    decisao: Literal["procedente", "improcedente"] | None = Field(
        None,
        description="Obrigatória no relato de garantia (e só nele).",
    )
    solucao: Literal["reembolso_total", "reembolso_parcial", "liberar_restante"] | None = Field(
        None,
        description="Obrigatória se `procedente` (8.6). Só sobre o que ainda não foi liberado.",
    )
    valor_centavos: StrictInt | None = Field(None, gt=0, description="Só em reembolso_parcial.")
    resultado: Literal["mantida", "revista"] | None = Field(
        None,
        description="Só na contestação (8.7), no lugar de `decisao`. `revista` exige `solucao`; "
        "se quem contestou foi o profissional, só `liberar_restante`.",
    )


class ReconhecerCheckinIn(BaseModel):
    model_config = ConfigDict(extra="forbid")

    motivo: str = Field(min_length=10, max_length=4000, description="Nota interna e auditoria.")


_URL_SEGUNDOS = 300


class AbrirAnexosIn(BaseModel):
    model_config = ConfigDict(extra="forbid")

    motivo: str = Field(min_length=10, max_length=500, description="Vai para a auditoria.")


class AnexoDoRelatoOut(BaseModel):
    arquivo_id: str
    content_type: str
    tamanho_bytes: int
    enviado_em: datetime
    url: str | None = Field(description="Link assinado curto; nulo se o arquivo não abriu.")
    expira_em_segundos: int


class ChamadoAdminOut(BaseModel):
    id: str
    protocolo: str
    assunto: str
    solicitante: str = Field(description="Nome ou contato; id da conta se não houver nome.")
    status: str
    aberto_em: datetime
    categoria: str
    canal: str
    prioridade: str
    usuario_id: str | None = None
    nome_contato: str | None = None
    contato: str | None = None
    pedido_id: str | None = None
    responsavel_id: str | None = None
    responsavel_nome: str | None = None
    contestacao_retencao: bool = False
    checkin_offline: bool = Field(False, description="Caso de check-in sem internet (22.3).")
    responder_ate: datetime
    novo_prazo_ate: datetime | None = None
    motivo_extensao: str | None = None
    primeira_resposta_em: datetime | None = None
    encerrado_em: datetime | None = None
    atrasado: bool = False


class MensagemAdminOut(BaseModel):
    id: str
    autor: str
    autor_id: str | None = None
    texto: str
    interna: bool
    criada_em: datetime


class ChamadoAdminDetalheOut(ChamadoAdminOut):
    checkin_reconhecido: bool = False
    garantia_decisao: Literal["procedente", "improcedente", "mantida", "revista"] | None = None
    contestacao_de: Literal["cliente", "profissional"] | None = Field(
        None, description="Só na contestação da garantia: quem contestou."
    )
    garantia_solucao: str | None = Field(None, description="`<solucao>:<centavos devolvidos>`.")
    garantia_proposta: str | None = Field(
        None,
        description="Aguardando segunda pessoa: `<decisao>|<solucao>|<valor>|<quem propôs>`.",
    )
    garantia_nao_liberado_centavos: int | None = Field(
        None, description="Máximo que um reembolso ainda alcança."
    )
    mensagens: list[MensagemAdminOut]


def _nomes(admin: AdminContexto, chamados: list[Chamado]) -> dict[str, str]:
    ids = list({i for c in chamados for i in (c.usuario_id, c.responsavel_id) if i})
    if admin.usuarios is None or not ids:
        return {}
    achados = admin.usuarios.nomes(ids)
    return {str(k).replace("-", ""): v for k, v in achados.items()}  # com ou sem hífen


def _out(contexto: Contexto, c: Chamado, nomes: dict[str, str]) -> ChamadoAdminOut:
    campos = {
        n: getattr(c, n)
        for n in ChamadoAdminOut.model_fields
        if n
        not in (
            "solicitante",
            "aberto_em",
            "atrasado",
            "responsavel_nome",
            "contestacao_retencao",
            "checkin_offline",
        )
    }
    return ChamadoAdminOut(
        **campos,
        responsavel_nome=nomes.get((c.responsavel_id or "").replace("-", "")),
        contestacao_retencao=eh_contestacao_de_retencao(c),
        checkin_offline=checkin_offline.eh_caso_de_checkin(c),
        solicitante=nomes.get((c.usuario_id or "").replace("-", ""))
        or c.nome_contato
        or c.contato
        or c.usuario_id
        or "",
        aberto_em=c.criado_em,
        atrasado=c.status not in (ENCERRADO, "respondido") and c.prazo < contexto.agora(),
    )


def _obter(contexto: Contexto, chamado_id: str) -> Chamado:
    exigir_tabelas(contexto)
    chamado = contexto.sac.obter(chamado_id)
    if chamado is None:
        raise HTTPException(404, "Chamado não encontrado.")
    return chamado


def _detalhe(contexto: Contexto, admin: AdminContexto, chamado_id: str) -> ChamadoAdminDetalheOut:
    c = _obter(contexto, chamado_id)
    return ChamadoAdminDetalheOut(
        **_out(contexto, c, _nomes(admin, [c])).model_dump(),
        checkin_reconhecido=checkin_offline.eh_caso_de_checkin(c)
        and checkin_offline.reconhecido(contexto, chamado_id),
        garantia_decisao=decisao_do_relato(contexto, chamado_id)
        if assunto_de_garantia(c)
        else None,
        contestacao_de=_quem_contestou(contexto, c) if eh_contestacao_de_garantia(c) else None,
        garantia_solucao=solucao_do_relato(contexto, chamado_id)
        if assunto_de_garantia(c)
        else None,
        garantia_proposta="|".join(proposta_do_relato(contexto, chamado_id) or ()) or None
        if assunto_de_garantia(c) and c.status != ENCERRADO
        else None,
        garantia_nao_liberado_centavos=_nao_liberado(contexto, c.pedido_id)
        if assunto_de_garantia(c)
        else None,
        mensagens=[
            MensagemAdminOut(
                id=m.id or "",
                autor=m.autor_tipo,
                autor_id=m.autor_id,
                texto=m.texto,
                interna=m.interna,
                criada_em=m.criada_em,
            )
            for m in contexto.sac.mensagens(chamado_id, com_internas=True)
        ],
    )


def _auditar(
    admin: AdminContexto, operador: Operador, acao: str, chamado_id: str, motivo: str, **depois
) -> None:
    admin.auditoria.registrar(
        ator_id=operador.id,
        acao=f"suporte.chamado_{acao}",
        entidade="chamados",
        entidade_id=chamado_id,
        antes={},
        depois=depois,
        motivo=motivo,
    )


def _avisar(contexto: Contexto, c: Chamado, evento: Evento, chave: str, corpo: str) -> None:
    avisar_partes(
        contexto,
        evento,
        (c.usuario_id,),
        pedido_id=c.pedido_id,
        chave=f"sac:{c.id}:{chave}",
        corpo=f"Protocolo {c.protocolo}: {corpo}",
        dados={"chamado_id": c.id},
    )


@router.get("", response_model=Pagina[ChamadoAdminOut], summary="Fila de chamados")
def fila(
    status: str | None = Query(
        None, pattern="^(aberto|em_atendimento|aguardando_usuario|respondido|encerrado)$"
    ),
    categoria: Categoria | None = None,
    prioridade: str | None = Query(None, pattern="^(baixa|normal|alta|urgente)$"),
    responsavel_id: str | None = None,
    pedido_id: str | None = None,
    protocolo: str | None = Query(None, max_length=40),
    atrasados: bool = False,
    limite: int = Query(20, ge=1, le=100),
    deslocamento: int = Query(0, ge=0),
    _: Operador = Depends(exigir(Permissao.SUPORTE_VER)),
    admin: AdminContexto = Depends(obter_admin),
    contexto: Contexto = Depends(obter_contexto),
) -> Pagina[ChamadoAdminOut]:
    exigir_tabelas(contexto)
    filtro = Filtro(
        status=status,
        categoria=categoria,
        prioridade=prioridade,
        responsavel_id=responsavel_id,
        pedido_id=pedido_id,
        protocolo=protocolo,
        atrasados_em=contexto.agora() if atrasados else None,
    )
    itens, total = contexto.sac.listar(filtro, limite, deslocamento)
    nomes = _nomes(admin, itens)
    return Pagina(
        itens=[_out(contexto, c, nomes) for c in itens],
        total=total,
        limite=limite,
        deslocamento=deslocamento,
    )


@router.get("/{chamado_id}", response_model=ChamadoAdminDetalheOut, summary="Chamado completo")
def ver(
    chamado_id: str,
    _: Operador = Depends(exigir(Permissao.SUPORTE_VER)),
    admin: AdminContexto = Depends(obter_admin),
    contexto: Contexto = Depends(obter_contexto),
) -> ChamadoAdminDetalheOut:
    return _detalhe(contexto, admin, chamado_id)


@router.post(
    "",
    response_model=ChamadoAdminDetalheOut,
    status_code=201,
    summary="Registrar contato recebido por telefone, e-mail ou WhatsApp",
)
def registrar_contato(
    corpo: ContatoIn,
    operador: Operador = Depends(exigir(Permissao.SAC_RESPONDER)),
    admin: AdminContexto = Depends(obter_admin),
    contexto: Contexto = Depends(obter_contexto),
) -> ChamadoAdminDetalheOut:
    exigir_tabelas(contexto)
    contato = (corpo.contato or "").strip() or None
    if not corpo.usuario_id and not contato:
        raise HTTPException(422, "Informe a conta do usuário ou um contato.")
    if corpo.assunto.strip().casefold().startswith(checkin_offline.PREFIXO_ASSUNTO.casefold()):
        raise HTTPException(422, "Este assunto é reservado ao check-in enviado pelo aplicativo.")
    if corpo.assunto.strip().casefold().startswith(PREFIXO_CONTESTACAO.casefold()):
        raise HTTPException(422, "Este assunto é reservado à contestação feita no pedido.")
    if corpo.assunto.strip().casefold() == ASSUNTO_GARANTIA.casefold():
        raise HTTPException(422, "Este assunto é reservado ao relato feito pelo cliente.")
    if corpo.assunto.strip().casefold() == ASSUNTO_CONTESTACAO.casefold():
        raise HTTPException(422, "Este assunto é reservado à contestação feita no pedido.")
    if corpo.usuario_id and contexto.usuarios.detalhe(corpo.usuario_id) is None:
        raise HTTPException(404, "Usuário não encontrado.")
    if corpo.pedido_id and contexto.pedidos.obter(corpo.pedido_id) is None:
        raise HTTPException(404, "Pedido não encontrado.")
    agora = contexto.agora()
    with contexto.transacao():
        chamado, novo = contexto.sac.abrir(
            Chamado(
                categoria=corpo.categoria,
                assunto=corpo.assunto.strip(),
                canal=corpo.canal,
                criado_em=agora,
                responder_ate=prazo_de_resposta(contexto, corpo.categoria, agora),
                usuario_id=corpo.usuario_id,
                nome_contato=corpo.nome_contato,
                contato=contato,
                pedido_id=corpo.pedido_id,
                prioridade=corpo.prioridade,
            ),
            MensagemChamado("equipe", corpo.texto.strip(), agora, autor_id=operador.id),
        )
        if novo:
            _auditar(admin, operador, "registrado", chamado.id or "", "Contato registrado.")
            confirmar_ao_usuario(contexto, chamado)
    return _detalhe(contexto, admin, chamado.id or "")


@router.post(
    "/{chamado_id}/assumir", response_model=ChamadoAdminDetalheOut, summary="Assumir o chamado"
)
def assumir(
    chamado_id: str,
    corpo: AssumirChamadoIn | None = None,
    operador: Operador = Depends(exigir(Permissao.SAC_RESPONDER)),
    admin: AdminContexto = Depends(obter_admin),
    contexto: Contexto = Depends(obter_contexto),
) -> ChamadoAdminDetalheOut:
    chamado = _obter(contexto, chamado_id)
    substituir = bool(corpo and corpo.substituir)
    with contexto.transacao():
        if not contexto.sac.mudar(
            chamado_id,
            {"responsavel_id": operador.id, "status": "em_atendimento"},
            so_responsavel=None if substituir else (None, operador.id),
        ):
            raise HTTPException(
                409, "O chamado está encerrado ou outra pessoa já assumiu (use substituir)."
            )
        if chamado.responsavel_id != operador.id:
            _auditar(
                admin, operador, "assumido", chamado_id, "Atendimento assumido.",
                responsavel_anterior=chamado.responsavel_id,
            )  # fmt: skip
    return _detalhe(contexto, admin, chamado_id)


@router.post(
    "/{chamado_id}/mensagens",
    response_model=ChamadoAdminDetalheOut,
    summary="Responder (ao usuário ou nota interna)",
)
def responder(
    chamado_id: str,
    corpo: RespostaIn,
    operador: Operador = Depends(exigir(Permissao.SAC_RESPONDER)),
    admin: AdminContexto = Depends(obter_admin),
    contexto: Contexto = Depends(obter_contexto),
) -> ChamadoAdminDetalheOut:
    chamado = _obter(contexto, chamado_id)
    texto = corpo.texto.strip()
    if not texto:
        raise HTTPException(422, "Escreva a mensagem.")
    anteriores = contexto.sac.mensagens(chamado_id, com_internas=True)
    ultima = anteriores[-1] if anteriores else None
    repetida = ultima is not None and (ultima.autor_id, ultima.texto, ultima.interna) == (
        operador.id,
        texto,
        corpo.interna,
    )
    if not repetida:
        agora = contexto.agora()
        campos = {}
        if not corpo.interna:
            campos = {
                "status": "aguardando_usuario" if corpo.aguardar_usuario else "respondido",
                "primeira_resposta_em": chamado.primeira_resposta_em or agora,
            }
        mensagem = MensagemChamado(
            "equipe", texto, agora, autor_id=operador.id, interna=corpo.interna
        )
        if not contexto.sac.mudar(chamado_id, campos, mensagem):
            raise HTTPException(409, "Este chamado está encerrado.")
        if not corpo.interna:
            _avisar(
                contexto,
                chamado,
                Evento.SAC_RESPOSTA,
                f"resposta:{len(anteriores)}",
                "há uma resposta do atendimento. Veja no aplicativo.",
            )
    elif chamado.status == ENCERRADO:
        raise HTTPException(409, "Este chamado está encerrado.")
    return _detalhe(contexto, admin, chamado_id)


@router.post(
    "/{chamado_id}/prazo",
    response_model=ChamadoAdminDetalheOut,
    summary="Informar novo prazo e o motivo (25.4)",
)
def novo_prazo(
    chamado_id: str,
    corpo: PrazoIn,
    operador: Operador = Depends(exigir(Permissao.SAC_RESPONDER)),
    admin: AdminContexto = Depends(obter_admin),
    contexto: Contexto = Depends(obter_contexto),
) -> ChamadoAdminDetalheOut:
    chamado = _obter(contexto, chamado_id)
    motivo = corpo.motivo.strip()
    if len(motivo) < 10:
        raise HTTPException(422, "Explique o motivo ao usuário.")
    ate = corpo.novo_prazo_ate
    if chamado.novo_prazo_ate == ate and chamado.motivo_extensao == motivo:
        return _detalhe(contexto, admin, chamado_id)
    agora = contexto.agora()
    if ate <= max(chamado.prazo, agora):
        raise HTTPException(422, "O novo prazo precisa ser depois do atual.")
    texto = f"Novo prazo de resposta: {ate.astimezone(periodo.BRASILIA):%d/%m/%Y}. {motivo}"
    with contexto.transacao():
        if not contexto.sac.mudar(
            chamado_id,
            {"novo_prazo_ate": ate, "motivo_extensao": motivo},
            MensagemChamado("sistema", texto, agora),
        ):
            raise HTTPException(409, "Este chamado está encerrado.")
        _auditar(admin, operador, "prazo", chamado_id, motivo, novo_prazo_ate=ate.isoformat())
        _avisar(contexto, chamado, Evento.SAC_PRAZO, f"prazo:{int(ate.timestamp())}", texto)
    return _detalhe(contexto, admin, chamado_id)


@router.post(
    "/{chamado_id}/anexos",
    response_model=list[AnexoDoRelatoOut],
    summary="Anexos do relato de garantia, com link curto (acesso auditado)",
    description="É POST para o motivo ir no corpo (não fica em log de URL).",
)
def anexos_do_relato(
    chamado_id: str,
    corpo: AbrirAnexosIn,
    request: Request,
    response: Response,
    operador: Operador = Depends(exigir(Permissao.SAC_RESPONDER)),
    admin: AdminContexto = Depends(obter_admin),
    contexto: Contexto = Depends(obter_contexto),
) -> list[AnexoDoRelatoOut]:
    motivo = corpo.motivo.strip()
    if len(motivo) < 10:
        raise HTTPException(422, "Explique o motivo do acesso.")
    chamado = _obter(contexto, chamado_id)
    if chamado.assunto != ASSUNTO_GARANTIA or not chamado.pedido_id:
        raise HTTPException(409, "Este chamado não é um relato de garantia.")
    pedido = contexto.pedidos.obter(chamado.pedido_id)
    if pedido is None:
        raise HTTPException(404, "Pedido não encontrado.")
    if operador.id in (pedido.cliente_id, pedido.profissional_id, chamado.usuario_id):
        raise HTTPException(403, "Ninguém acessa o próprio caso.")
    servico = getattr(request.app.state, "servico_uploads", None)
    if servico is None:
        raise HTTPException(503, "O envio de arquivos não está disponível.")
    primeira = next(
        (
            m
            for m in contexto.sac.mensagens(chamado_id, com_internas=True)
            if m.autor_tipo == "usuario"
        ),
        None,
    )

    def sem_hifen(valor: object) -> str:
        return str(valor).replace("-", "")

    achados = []
    try:  # lista curta por falha de leitura enganaria o analista: 503
        for midia_id in anexos_citados(primeira.texto if primeira else ""):
            midia = servico.repo.midia(midia_id, estrito=True)
            if (
                midia is not None
                and sem_hifen(midia.pedido_id) == sem_hifen(pedido.id)
                and sem_hifen(midia.enviada_por) == sem_hifen(pedido.cliente_id)
            ):
                achados.append(midia)
    except ErroPersistencia:
        raise HTTPException(503, "Não foi possível ler os anexos agora.") from None
    with contexto.transacao():  # os links só saem depois de a auditoria gravar quais foram
        admin.auditoria.registrar(
            ator_id=operador.id,
            acao="dado_pessoal.garantia_anexos_vistos",
            entidade="pedidos",
            entidade_id=pedido.id,
            antes={},
            depois={"protocolo": chamado.protocolo, "arquivos": [m.id for m in achados]},
            motivo=motivo,
        )

    def url(midia) -> str | None:  # type: ignore[no-untyped-def]
        try:
            return servico.armazenamento.url_leitura(
                midia.bucket, midia.storage_path, _URL_SEGUNDOS
            )
        except Exception:  # noqa: BLE001 - sem o log do erro: pode citar o caminho
            return None

    response.headers["Cache-Control"] = "no-store"
    return [
        AnexoDoRelatoOut(
            arquivo_id=m.id,
            content_type=m.mime,
            tamanho_bytes=m.tamanho_bytes,
            enviado_em=m.criada_em,
            url=url(m),
            expira_em_segundos=_URL_SEGUNDOS,
        )
        for m in achados
    ]


_TRAVA_RECONHECIMENTO = threading.Lock()  # em memória não há trava de linha


@router.post(
    "/{chamado_id}/reconhecer-checkin",
    response_model=ChamadoAdminDetalheOut,
    summary="Reconhecer o check-in sem internet: a falta desta visita não é registrada (22.3)",
    description="Não muda o pedido nem move dinheiro. Repetir devolve 200 sem nova auditoria.",
)
def reconhecer_checkin(
    chamado_id: str,
    corpo: ReconhecerCheckinIn,
    operador: Operador = Depends(exigir(Permissao.DISPUTAS_DECIDIR)),
    admin: AdminContexto = Depends(obter_admin),
    contexto: Contexto = Depends(obter_contexto),
) -> ChamadoAdminDetalheOut:
    chamado = _obter(contexto, chamado_id)
    motivo = corpo.motivo.strip()
    if len(motivo) < 10:
        raise HTTPException(422, "Explique por que o check-in foi reconhecido.")
    if not checkin_offline.eh_caso_de_checkin(chamado):
        raise HTTPException(409, "Este chamado não é de check-in sem internet.")
    pedido_id = str(chamado.pedido_id)
    travar = getattr(contexto.pedidos, "travar", None)
    novo = False
    with _TRAVA_RECONHECIMENTO if travar is None else nullcontext(), contexto.transacao():
        if travar is not None:  # a falta automática usa a mesma trava
            travar(pedido_id)
        pedido = contexto.pedidos.obter(pedido_id)
        if pedido is None:
            raise HTTPException(404, "Pedido não encontrado.")
        if operador.id in (pedido.cliente_id, pedido.profissional_id, chamado.usuario_id):
            raise HTTPException(403, "Ninguém decide o próprio caso.")
        if not checkin_offline.reconhecido(contexto, chamado_id):
            if pedido.estado is not Estado.AGENDADO:
                raise HTTPException(
                    409,
                    "O pedido já não está agendado (a falta ou outra mudança já foi registrada). "
                    "Nada foi alterado nem devolvido.",
                )
            if not checkin_offline.da_visita_atual(chamado, pedido):
                raise HTTPException(409, "A visita foi remarcada: este chamado é da data antiga.")
            agora = contexto.agora()
            mensagem = MensagemChamado(
                "sistema",
                f"{checkin_offline.MARCA_RECONHECIDO} {motivo}",
                agora,
                interna=True,
            )
            if not contexto.sac.mudar(chamado_id, {}, mensagem):
                raise HTTPException(409, "Este chamado está encerrado: a falta já ficou liberada.")
            _auditar(
                admin, operador, "checkin_reconhecido", chamado_id, motivo[:500],
                pedido_id=pedido_id,
            )  # fmt: skip
            novo = True
    if novo:
        avisar_partes(  # o cliente, uma vez por chamado
            contexto,
            Evento.CHECKIN_RECONHECIDO,
            (pedido.cliente_id,),
            pedido_id=pedido_id,
            chave=f"checkin-reconhecido:{chamado_id}",
        )
        _avisar(
            contexto,
            chamado,
            Evento.SAC_RESPOSTA,
            "checkin-reconhecido",
            "o seu check-in foi reconhecido; a falta desta visita não será registrada.",
        )
    return _detalhe(contexto, admin, chamado_id)


@router.post(
    "/{chamado_id}/encerrar", response_model=ChamadoAdminDetalheOut, summary="Encerrar o chamado"
)
def encerrar(
    chamado_id: str,
    corpo: EncerrarIn,
    request: Request,
    operador: Operador = Depends(exigir(Permissao.SAC_RESPONDER, Permissao.DISPUTAS_DECIDIR)),
    admin: AdminContexto = Depends(obter_admin),
    contexto: Contexto = Depends(obter_contexto),
) -> ChamadoAdminDetalheOut:
    chamado = _obter(contexto, chamado_id)
    # relato de garantia decide dinheiro: permissão das disputas; os demais, a do atendimento
    exigida = (
        Permissao.DISPUTAS_DECIDIR if assunto_de_garantia(chamado) else Permissao.SAC_RESPONDER
    )
    if not pode(operador.membro.papel, exigida):
        raise HTTPException(403, "Seu papel na equipe não permite isso.")
    if chamado.categoria == "contestacao" and chamado.assunto == ASSUNTO_CONTESTACAO:
        raise HTTPException(
            409, "Esta contestação se encerra pela decisão de outro analista, no caso de ausência."
        )
    mensagem = corpo.mensagem.strip()
    if len(mensagem) < 10:
        raise HTTPException(422, "Escreva a resposta final ao usuário.")
    if assunto_de_garantia(chamado):
        servico = getattr(request.app.state, "servico_pagamento", None)
        return _encerrar_garantia(contexto, admin, operador, chamado, corpo, mensagem, servico)
    if corpo.decisao is not None or corpo.solucao or corpo.valor_centavos or corpo.resultado:
        raise HTTPException(422, "Decisão só existe no relato de garantia.")
    agora = contexto.agora()
    with contexto.transacao():
        if not contexto.sac.mudar(
            chamado_id,
            {
                "status": ENCERRADO,
                "encerrado_em": agora,
                "primeira_resposta_em": chamado.primeira_resposta_em or agora,
            },
            MensagemChamado("equipe", mensagem, agora, autor_id=operador.id),
        ):
            raise HTTPException(409, "Este chamado já está encerrado.")
        _auditar(admin, operador, "encerrado", chamado_id, mensagem[:500])
        _avisar(contexto, chamado, Evento.SAC_RESPOSTA, "encerrado", "o atendimento foi encerrado.")
    return _detalhe(contexto, admin, chamado_id)


def _quem_contestou(contexto: Contexto, chamado: Chamado) -> str | None:
    """`None`: o autor não é nenhuma das duas partes (não se trata como cliente)."""
    pedido = contexto.pedidos.obter(str(chamado.pedido_id))
    if pedido is None or chamado.usuario_id is None:
        return None
    if chamado.usuario_id == pedido.profissional_id:
        return "profissional"
    return "cliente" if chamado.usuario_id == pedido.cliente_id else None


def _impedidos(contexto: Contexto, contestacao: Chamado) -> set[str]:
    """Quem não julga esta contestação: quem decidiu ou propôs a decisão contestada, e quem
    respondeu (ou propôs a resposta de) outra contestação da mesma decisão."""
    relato = relato_contestado(contexto, contestacao)
    if relato is None:
        return set()
    outras = [c for c in contestacoes_do_relato(contexto, relato) if c.id != contestacao.id]
    quem: set[str] = set()
    for c in (relato, *outras):
        decisor = decidido_por(contexto, str(c.id))
        proposta = proposta_do_relato(contexto, str(c.id))
        quem |= {x for x in (decisor, proposta[3] if proposta else None) if x}
    return quem


def _nao_liberado(contexto: Contexto, pedido_id: str | None) -> int:
    pedido = contexto.pedidos.obter(pedido_id or "")
    if pedido is None:
        return 0
    saldo = contexto.ledger.saldos_pedido(pedido.id, pedido.profissional_id)
    return max(saldo.retido, 0) + max(saldo.a_liberar, 0)


def _encerrar_garantia(
    contexto: Contexto,
    admin: AdminContexto,
    operador: Operador,
    chamado: Chamado,
    corpo: EncerrarIn,
    mensagem: str,
    servico: Any,
) -> ChamadoAdminDetalheOut:
    """Decisão, solução em dinheiro (8.6) e encerramento: tudo junto, na trava da liberação."""
    from trato.agendador.executor import _TRAVA_DA_LIBERACAO  # tardio: evita ciclo

    decisao, solucao, valor = corpo.decisao, corpo.solucao, corpo.valor_centavos
    contestacao = eh_contestacao_de_garantia(chamado)
    if contestacao:  # 8.7: resultado próprio, no lugar da decisão
        if decisao is not None or corpo.resultado is None:
            raise HTTPException(422, "Na contestação, informe o resultado: mantida ou revista.")
        decisao, com_solucao = corpo.resultado, REVISTA
        autor = _quem_contestou(contexto, chamado)
        if autor is None:
            raise HTTPException(
                409, "Esta contestação não é de nenhuma das partes do pedido: confira o chamado."
            )
        if autor == "profissional" and solucao not in (
            None,
            "liberar_restante",
        ):
            raise HTTPException(
                422, "Contestação do profissional não gera novo reembolso: manter ou liberar."
            )
    else:
        if decisao is None or corpo.resultado is not None:
            raise HTTPException(422, "Informe a decisão: procedente ou improcedente.")
        com_solucao = PROCEDENTE
    if (decisao == com_solucao) != (solucao is not None):
        raise HTTPException(422, f"A solução é obrigatória, e só vale, em `{com_solucao}`.")
    if (solucao == "reembolso_parcial") != (valor is not None):
        raise HTTPException(422, "O valor é obrigatório, e só vale, no reembolso parcial.")
    chamado_id, pedido_id = str(chamado.id), str(chamado.pedido_id)
    travar = getattr(contexto.pedidos, "travar", None)
    with _TRAVA_DA_LIBERACAO if travar is None else nullcontext(), contexto.transacao():
        if travar is not None:
            travar(pedido_id)
        pedido = contexto.pedidos.obter(pedido_id)
        if pedido is None:
            raise HTTPException(404, "Pedido não encontrado.")
        if operador.id in (pedido.cliente_id, pedido.profissional_id, chamado.usuario_id):
            raise HTTPException(403, "Ninguém decide o próprio caso.")
        atual = _obter(contexto, chamado_id)
        if contestacao and operador.id in _impedidos(contexto, chamado):
            raise HTTPException(403, "A contestação é examinada por outro Analista (8.7).")
        if pedido.estado is not Estado.CONCLUIDO:
            raise HTTPException(409, "O relato de garantia se decide com o pedido concluído.")
        if atual.status == ENCERRADO:
            gravada = solucao_do_relato(contexto, chamado_id)
            mesma = decisao_do_relato(contexto, chamado_id) == decisao and (
                gravada is None
                if solucao is None
                else gravada is not None
                and gravada.split(":")[0] == solucao
                and (valor is None or gravada.split(":")[1] == str(valor))
            )
            if not mesma:
                raise HTTPException(409, "Este chamado já foi encerrado com outra decisão.")
            return _detalhe(contexto, admin, chamado_id)
        agora = contexto.agora()
        nao_liberado = _nao_liberado(contexto, pedido_id)
        devolver, com_custo = 0, None
        if solucao in ("reembolso_total", "reembolso_parcial") and (
            contexto.contestacoes.abertas_do_pedido(pedido_id)
        ):
            raise HTTPException(
                409, "Há contestação de cartão aberta neste pedido: o reembolso espera o banco."
            )
        if solucao == "reembolso_parcial":
            if valor is None or valor >= nao_liberado:
                raise HTTPException(
                    422, "O reembolso parcial precisa ser menor que o valor ainda não liberado."
                )
            devolver = valor
        elif solucao == "reembolso_total":
            if nao_liberado <= 0:
                raise HTTPException(
                    409, "Não há valor retido: o que já foi liberado não se devolve por aqui."
                )
            lancamentos = contexto.ledger.lancamentos(pedido_id)
            com_custo = reembolso_total_com_custo(
                lancamentos, pedido_id, pedido.profissional_id
            )  # 6.10: devolve o valor pago
            devolver = com_custo or nao_liberado + taxa_descontada(lancamentos, pedido_id)
        pedida = (decisao, solucao or "", str(valor or ""))
        proposta = proposta_do_relato(contexto, chamado_id)
        alcada = operador.membro.alcada_centavos or 0
        if operador.membro.papel is PapelEquipe.ADMINISTRADOR:
            alcada = alcada or 100_000_000_00
        aprovador = None
        if proposta is not None:
            segunda = (
                pode(operador.membro.papel, Permissao.DISPUTAS_SEGUNDA_PESSOA)
                and operador.id != proposta[3]
                and alcada >= nao_liberado
            )
            if not segunda:
                if operador.id == proposta[3] and pedida == proposta[:3]:
                    return _detalhe(contexto, admin, chamado_id)
                raise HTTPException(
                    403,
                    "Há uma decisão aguardando a segunda pessoa (líder de suporte ou "
                    "administrador, com alçada, diferente de quem propôs).",
                )
            aprovador = operador.id
        elif nao_liberado > alcada:
            texto = MARCA_PROPOSTA + "|".join((*pedida, operador.id))
            if not contexto.sac.mudar(
                chamado_id, {}, MensagemChamado("sistema", texto, agora, interna=True)
            ):
                raise HTTPException(409, "Este chamado já está encerrado.")
            _auditar(
                admin, operador, "garantia_proposta", chamado_id, mensagem[:500],
                pedido_id=pedido_id, decisao=decisao, solucao=solucao, valor_centavos=valor,
                nao_liberado_centavos=nao_liberado, alcada_centavos=alcada,
            )  # fmt: skip
            return _detalhe(contexto, admin, chamado_id)
        if devolver > 0:  # dinheiro primeiro: se o livro recusar, nada é gravado
            if servico is None:
                raise HTTPException(503, "O serviço de pagamento não está ligado.")
            servico.aplicar_dinheiro(
                contexto,
                pedido,
                operacao=f"garantia/{chamado_id}",
                devolver_ao_cliente=devolver,
                repartir=False,
                gatilho="decisao_disputa",
                incluir_custo=com_custo is not None,
            )
        marcas = [f"{MARCA_DECISAO}{decisao}", f"{MARCA_DECIDIDO_POR}{operador.id}"]
        if solucao is not None:
            marcas.append(f"{MARCA_SOLUCAO}{solucao}:{devolver}")
        fechou = all(
            contexto.sac.mudar(chamado_id, {}, MensagemChamado("sistema", t, agora, interna=True))
            for t in marcas
        ) and contexto.sac.mudar(
            chamado_id,
            {
                "status": ENCERRADO,
                "encerrado_em": agora,
                "primeira_resposta_em": atual.primeira_resposta_em or agora,
            },
            MensagemChamado("equipe", mensagem, agora, autor_id=operador.id),
        )
        if not fechou:
            raise HTTPException(409, "Este chamado já está encerrado.")
        _auditar(
            admin, operador, f"garantia_{decisao}", chamado_id, mensagem[:500],
            pedido_id=pedido_id, solucao=solucao, devolvido_centavos=devolver,
            nao_liberado_antes_centavos=nao_liberado,
            proposto_por=proposta[3] if proposta else None, aprovado_por=aprovador,
        )  # fmt: skip
        ate = contestar_ate(contexto, agora)
    devolucao = f", com devolução de {devolver / 100:.2f} reais ao cliente" if devolver else ""
    if contestacao:
        texto_aviso = f"contestação da garantia respondida: decisão {decisao}{devolucao}."
    else:
        texto_aviso = (
            f"relato de garantia julgado {decisao}{devolucao}. Para contestar, use o pedido no "
            f"aplicativo até {ate:%d/%m/%Y}."
        )
    avisar_partes(  # 8.5 e 8.7: as duas partes
        contexto,
        Evento.SAC_RESPOSTA,
        (pedido.cliente_id, pedido.profissional_id),
        pedido_id=pedido_id,
        chave=f"garantia-decisao:{chamado_id}",
        corpo=f"Protocolo {chamado.protocolo}: {texto_aviso}",
        dados={"chamado_id": chamado_id},
    )
    return _detalhe(contexto, admin, chamado_id)
