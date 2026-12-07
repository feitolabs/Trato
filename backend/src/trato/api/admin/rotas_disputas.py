"""Disputas: fila, detalhe (evidências e linha do tempo) e decisão com alçada e segunda pessoa.

Nenhuma regra de dinheiro mora aqui. Quem decide é `disputas/` (alçada, segunda pessoa, divisão
do valor) e quem efetiva é `api/decisao_disputa.py`, o mesmo caminho da rota do pedido: o
estorno ao cliente é pedido ao provedor (Termos 6.10). Não devolver de novo à mão no parceiro.
"""

from __future__ import annotations

from collections.abc import Sequence
from dataclasses import replace
from typing import Any

from fastapi import APIRouter, Depends, HTTPException, Query, Request, Response

from trato import disputas
from trato.api import decisao_disputa
from trato.api.admin.contexto import AdminContexto, Operador, exigir, obter_admin
from trato.api.admin.modelos import (
    AprovarDisputaIn,
    AssumirIn,
    ComMotivo,
    DecidirDisputaIn,
    DisputaDetalheOut,
    DisputaResumoOut,
    DivisaoOut,
    EventoLinhaDoTempoOut,
    EvidenciaOut,
    Pagina,
    PessoaOut,
)
from trato.api.admin.papeis import PapelEquipe, Permissao
from trato.api.admin.repositorios import ResponsavelDisputa
from trato.api.admin.rotas_pagamentos import lancamento_admin_out
from trato.api.contexto import Contexto, obter_contexto
from trato.api.indisponibilidade import disputa_vigente
from trato.api.modelos import AnexoEntregaOut
from trato.disputas import Ator, Decisao, Disputa, Estado, Resultado
from trato.financeiro.ledger import (
    Lancamento,
)
from trato.pedidos.estados import Ator as AtorPedido
from trato.pedidos.estados import Papel as PapelPedido
from trato.pedidos.estados import Pedido
from trato.persistencia.comum import para_json

router = APIRouter(prefix="/v1/admin/disputas", tags=["admin: disputas"])


def _todas(contexto: Contexto) -> list[tuple[str, Disputa]]:
    """Todas as disputas. O repositório de disputas ainda não tem listagem: a memória expõe o
    dicionário (em modo postgres elas também estão em memória até a F3.6 ser aplicada)."""
    repo = contexto.disputas
    if hasattr(repo, "listar"):
        return list(repo.listar())  # type: ignore[attr-defined]
    return list(getattr(repo, "_itens", {}).items())


def _resumo(
    pedido_id: str,
    d: Disputa,
    contexto: Contexto,
    rotulos: dict[str, tuple[int | None, str]] | None = None,
    partes: tuple[str | None, str | None] = (None, None),
    responsavel: ResponsavelDisputa | None = None,
) -> DisputaResumoOut:
    numero, titulo = (rotulos or {}).get(pedido_id, (None, None))
    caso = contexto.cancelamentos.do_pedido(pedido_id)
    return DisputaResumoOut(
        desistencia=caso is not None
        and caso.tipo == "desistencia_arrependimento"
        and caso.servico_iniciado,
        cliente_nome=partes[0],
        profissional_nome=partes[1],
        responsavel_id=responsavel.usuario_id if responsavel else None,
        responsavel_nome=responsavel.nome if responsavel else None,
        pedido_id=pedido_id,
        pedido_numero=numero,
        pedido_titulo=titulo,
        estado=d.estado.value,
        motivo=d.motivo.value,
        valor_congelado_centavos=d.valor_congelado,
        aberta_em=d.aberta_em,
        resposta_ate=disputa_vigente(contexto, d).prazos.resposta_ate,
        decisao_ate=d.prazos.decisao_ate,
        atrasada=d.atrasada(contexto.agora()),
        sem_resposta=d.sem_resposta,
        resultado_esperado=d.resultado_esperado,
    )


def _responsaveis(admin: AdminContexto, pedido_ids: list[str]) -> dict[str, ResponsavelDisputa]:
    repo = admin.responsaveis_disputa
    return repo.de_varios(pedido_ids) if repo is not None and pedido_ids else {}


def _sem_codigos(valor: Any) -> Any:
    """Tira da prova qualquer campo `codigo*` (os códigos de check-in/out nunca saem)."""
    if isinstance(valor, dict):
        return {k: _sem_codigos(v) for k, v in valor.items() if "codigo" not in k}
    if isinstance(valor, list):
        return [_sem_codigos(v) for v in valor]
    return valor


def _detalhe(
    contexto: Contexto,
    admin: AdminContexto,
    pedido_id: str,
    d: Disputa,
    novos: Sequence[Lancamento] = (),
    request: Request | None = None,
) -> DisputaDetalheOut:
    pedido = contexto.pedidos.obter(pedido_id)
    eventos = contexto.pedidos.eventos(pedido_id)
    ids = [i for i in ((pedido.cliente_id, pedido.profissional_id) if pedido else ()) if i]
    nomes = admin.usuarios.nomes(ids)
    linha = [
        EventoLinhaDoTempoOut(
            em=e.em,
            tipo="pedido",
            acao=e.acao.value,
            de=e.de.value,
            para=e.para.value,
            ator_papel=e.ator.papel.value,
            ator_id=e.ator.id,
        )
        for e in eventos
    ]
    marcos = [
        (d.aberta_em, "disputa_aberta", None),
        (d.respondida_em, "disputa_respondida", None),
        (d.decidido_em, "decisao_registrada", d.decidido_por),
        (d.aprovado_em, "decisao_aprovada", d.aprovado_por),
    ]
    linha += [
        EventoLinhaDoTempoOut(em=em, tipo="disputa", acao=acao, ator_id=ator)
        for em, acao, ator in marcos
        if em is not None
    ]
    linha.sort(key=lambda e: e.em)
    evidencias = [
        EvidenciaOut(
            origem=e.acao.value,
            em=e.em,
            ator_papel=e.ator.papel.value,
            ator_id=e.ator.id,
            dados=_sem_codigos(para_json(e.prova)),
        )
        for e in eventos
        if e.prova is not None
    ]
    ler_evidencias = getattr(contexto.disputas, "evidencias", None)
    for ev in ler_evidencias(pedido_id) if ler_evidencias else []:
        evidencias.append(
            EvidenciaOut(
                origem=f"disputa.{ev['tipo']}",
                em=ev["em"],
                ator_papel=(
                    "profissional"
                    if pedido and ev["autor_id"] == pedido.profissional_id
                    else "cliente"
                    if pedido and ev["autor_id"] == pedido.cliente_id
                    else "equipe"
                ),
                ator_id=ev["autor_id"],
                dados={"texto": ev["texto"], "midia_id": ev["midia_id"]},
            )
        )
    evidencias.sort(key=lambda x: x.em)
    partes = (
        (nomes.get(pedido.cliente_id), nomes.get(pedido.profissional_id or ""))
        if pedido
        else (None, None)
    )
    resumo = _resumo(
        pedido_id,
        d,
        contexto,
        admin.pedidos.rotulos([pedido_id]),
        partes,
        _responsaveis(admin, [pedido_id]).get(pedido_id),
    )
    from trato.api.servicos import entrega_remota_out

    entrega_remota = (
        entrega_remota_out(contexto, request, pedido_id, incluir_urls=False)
        if pedido is not None and pedido.remoto
        else None
    )
    return DisputaDetalheOut(
        **resumo.model_dump(),
        entrega_remota=entrega_remota,
        estado_pedido=pedido.estado.value if pedido else None,
        cliente=PessoaOut(
            id=pedido.cliente_id if pedido else None,
            nome=nomes.get(pedido.cliente_id) if pedido else None,
        ),
        profissional=PessoaOut(
            id=pedido.profissional_id if pedido else None,
            nome=nomes.get(pedido.profissional_id or "") if pedido else None,
        ),
        respondida_em=d.respondida_em,
        decisao=d.decisao.resultado.value if d.decisao else None,
        percentual_cliente_bps=d.decisao.percentual_cliente_bps if d.decisao else None,
        decidido_por=d.decidido_por,
        decidido_em=d.decidido_em,
        aprovado_por=d.aprovado_por,
        aprovado_em=d.aprovado_em,
        aguardando_segunda_pessoa=d.estado is Estado.AGUARDANDO_APROVACAO,
        divisao=DivisaoOut(
            para_profissional_centavos=d.divisao.para_profissional,
            para_cliente_centavos=d.divisao.para_cliente,
            retido_centavos=d.divisao.retido,
        )
        if d.divisao
        else None,
        evidencias=evidencias,
        linha_do_tempo=linha,
        lancamentos_da_decisao=[lancamento_admin_out(n) for n in novos],
    )


def _obter(contexto: Contexto, pedido_id: str) -> Disputa:
    disputa = contexto.disputas.obter(pedido_id)
    if disputa is None:
        raise HTTPException(404, "Este pedido não tem disputa.")
    return disputa


def _na_situacao(d: Disputa, estado: Estado | None, situacao: str) -> bool:
    if estado is not None:
        return d.estado is estado
    if situacao == "todas":
        return True
    return d.encerrada if situacao == "decididas" else not d.encerrada


@router.get("", response_model=Pagina[DisputaResumoOut], summary="Fila de disputas")
def fila(
    estado: Estado | None = Query(
        None, description="Um estado só. Tem prioridade sobre `situacao`."
    ),
    situacao: str = Query(
        "abertas", pattern="^(abertas|decididas|todas)$", description="Padrão: não decididas."
    ),
    limite: int = Query(20, ge=1, le=100),
    deslocamento: int = Query(0, ge=0),
    _: Operador = Depends(exigir(Permissao.DISPUTAS_VER)),
    contexto: Contexto = Depends(obter_contexto),
    admin: AdminContexto = Depends(obter_admin),
) -> Pagina[DisputaResumoOut]:
    achadas = [(pid, d) for pid, d in _todas(contexto) if _na_situacao(d, estado, situacao)]
    # O prazo mais curto primeiro; empate pelo pedido, para a paginação não pular nem repetir.
    achadas.sort(key=lambda par: (par[1].prazos.decisao_ate, par[0]))
    pagina = achadas[deslocamento : deslocamento + limite]
    rotulos = admin.pedidos.rotulos([pid for pid, _ in pagina])
    pedidos = {pid: contexto.pedidos.obter(pid) for pid, _ in pagina}
    ids = {i for p in pedidos.values() if p for i in (p.cliente_id, p.profissional_id) if i}
    nomes = admin.usuarios.nomes(list(ids))
    donos = _responsaveis(admin, [pid for pid, _ in pagina])

    def partes(pid: str) -> tuple[str | None, str | None]:
        p = pedidos.get(pid)
        if p is None:
            return (None, None)
        return (nomes.get(p.cliente_id), nomes.get(p.profissional_id or ""))

    return Pagina(
        itens=[
            _resumo(pid, d, contexto, rotulos, partes(pid), donos.get(pid)) for pid, d in pagina
        ],
        total=len(achadas),
        limite=limite,
        deslocamento=deslocamento,
    )


@router.get("/contagem", summary="Quantas disputas estão abertas e quantas já foram decididas")
def contagem(
    _: Operador = Depends(exigir(Permissao.DISPUTAS_VER)),
    contexto: Contexto = Depends(obter_contexto),
) -> dict[str, int]:
    todas = _todas(contexto)
    decididas = sum(1 for _, d in todas if d.encerrada)
    return {"abertas": len(todas) - decididas, "decididas": decididas, "todas": len(todas)}


@router.post(
    "/{pedido_id}/assumir",
    response_model=DisputaDetalheOut,
    summary="Assumir a análise da disputa",
    description=(
        "Só quem assumiu decide. Se outra pessoa já assumiu, responde 409; com "
        "`substituir=true` a análise passa para você e a troca fica na auditoria."
    ),
)
def assumir(
    pedido_id: str,
    corpo: AssumirIn,
    operador: Operador = Depends(exigir(Permissao.DISPUTAS_DECIDIR)),
    admin: AdminContexto = Depends(obter_admin),
    contexto: Contexto = Depends(obter_contexto),
) -> DisputaDetalheOut:
    disputa = _obter(contexto, pedido_id)
    if disputa.encerrada:
        raise HTTPException(409, "Essa disputa já foi decidida ou encerrada por acordo.")
    if admin.responsaveis_disputa is None:
        raise HTTPException(503, "Assumir disputa ainda não está configurado neste ambiente.")
    admin.responsaveis_disputa.assumir(pedido_id, operador.id, corpo.motivo, corpo.substituir)
    return _detalhe(contexto, admin, pedido_id, disputa)


@router.get("/{pedido_id}", response_model=DisputaDetalheOut, summary="Detalhe da disputa")
def detalhe(
    pedido_id: str,
    request: Request,
    _: Operador = Depends(exigir(Permissao.DISPUTAS_VER)),
    admin: AdminContexto = Depends(obter_admin),
    contexto: Contexto = Depends(obter_contexto),
) -> DisputaDetalheOut:
    return _detalhe(contexto, admin, pedido_id, _obter(contexto, pedido_id), request=request)


@router.post(
    "/{pedido_id}/entrega-remota/anexos",
    response_model=list[AnexoEntregaOut],
    summary="URLs assinadas curtas dos anexos da entrega remota (acesso auditado)",
)
def revelar_anexos_entrega_remota(
    pedido_id: str,
    corpo: ComMotivo,
    request: Request,
    response: Response,
    operador: Operador = Depends(exigir(Permissao.DISPUTAS_VER)),
    admin: AdminContexto = Depends(obter_admin),
    contexto: Contexto = Depends(obter_contexto),
) -> list[AnexoEntregaOut]:
    from trato.api.servicos import entrega_remota_out

    pedido = contexto.pedidos.obter(pedido_id)
    if pedido is None or not pedido.remoto:
        raise HTTPException(404, "Pedido remoto não encontrado.")
    entrega = entrega_remota_out(contexto, request, pedido_id, incluir_urls=True)
    if entrega is None:
        raise HTTPException(404, "Este pedido não tem entrega remota registrada.")
    admin.auditoria.registrar(
        ator_id=operador.id,
        acao="entrega_remota.anexos_revelados",
        entidade="pedidos",
        entidade_id=pedido_id,
        antes={},
        depois={
            "anexos": [a.id for a in entrega.anexos],
            "expira_em_segundos": (entrega.anexos[0].expira_em_segundos if entrega.anexos else 0),
        },
        motivo=corpo.motivo,
    )
    response.headers["Cache-Control"] = "no-store"
    return entrega.anexos


def _efetivar(
    request: Request,
    contexto: Contexto,
    admin: AdminContexto,
    operador: Operador,
    pedido_id: str,
    lida: Disputa,
    decidida: Disputa,
    justificativa: str,
) -> DisputaDetalheOut:
    """Efetiva pelo caminho único (`api/decisao_disputa.py`) e grava a auditoria do painel na
    mesma transação."""

    def auditar(pedido: Pedido, gravado: Pedido, novos: list[Lancamento]) -> None:
        div = decidida.divisao
        assert decidida.decisao is not None  # noqa: S101 - DECIDIDA sempre tem decisão
        admin.auditoria.registrar(
            ator_id=operador.id,
            acao="financeiro.disputa_decidida",
            entidade="pedidos",
            entidade_id=pedido_id,
            antes={"estado_pedido": pedido.estado.value},
            depois={
                "resultado": decidida.decisao.resultado.value,
                "estado_pedido": gravado.estado.value,
                "decidido_por": decidida.decidido_por,
                "aprovado_por": decidida.aprovado_por,
                "para_profissional_centavos": div.para_profissional if div else None,
                "para_cliente_centavos": div.para_cliente if div else None,
                "retido_centavos": div.retido if div else None,
                "lancamentos": [n.id for n in novos],
            },
            motivo=justificativa,
        )

    _, novos = decisao_disputa.efetivar(
        contexto,
        getattr(request.app.state, "servico_pagamento", None),
        pedido_id,
        lida,
        decidida,
        AtorPedido(PapelPedido.MEDIADOR, decidida.decidido_por or operador.id),
        justificativa,
        auditar,
    )
    return _detalhe(contexto, admin, pedido_id, decidida, novos)


@router.post(
    "/{pedido_id}/decisao",
    response_model=DisputaDetalheOut,
    summary="Decidir a disputa",
    description=(
        "Acima da alçada do decisor (`equipe.alcada_centavos`; vazia = 0) a decisão fica "
        "`aguardando_aprovacao` e outra pessoa precisa aprová-la em `/aprovacao`. Dentro da "
        "alçada, vale na hora: muda o pedido e move o espelho do ledger. Refazer a chamada "
        "depois de decidida responde 409 e não duplica lançamentos."
    ),
)
def decidir(
    pedido_id: str,
    corpo: DecidirDisputaIn,
    request: Request,
    operador: Operador = Depends(exigir(Permissao.DISPUTAS_DECIDIR)),
    admin: AdminContexto = Depends(obter_admin),
    contexto: Contexto = Depends(obter_contexto),
) -> DisputaDetalheOut:
    disputa = lida = _obter(contexto, pedido_id)
    if corpo.estado_esperado is not None and corpo.estado_esperado != disputa.estado.value:
        raise HTTPException(
            409,
            "A disputa mudou desde que você abriu (nova resposta ou decisão de outra pessoa). "
            "Atualize e confira antes de decidir.",
        )
    dono = _responsaveis(admin, [pedido_id]).get(pedido_id)
    if dono is not None and dono.usuario_id != operador.id:
        raise HTTPException(
            409,
            f"{dono.nome or 'Outra pessoa'} está analisando esta disputa. "
            "Assuma a análise antes de decidir.",
        )
    agora = contexto.agora()
    vigente = disputa_vigente(contexto, disputa)  # 22.3
    if disputa.estado is Estado.ABERTA and agora > vigente.prazos.resposta_ate:
        sem = vigente.encerrar_sem_resposta(Ator.SISTEMA, agora)  # profissional não respondeu
        disputa = replace(sem, prazos=disputa.prazos)  # grava o prazo original
    decisao = Decisao(
        Resultado(corpo.resultado.value), corpo.percentual_cliente_bps, corpo.valor_cliente_centavos
    )
    alcada = operador.membro.alcada_centavos
    if operador.membro.papel == PapelEquipe.ADMINISTRADOR:
        alcada = alcada or 100_000_000_00  # Administrador tem autonomia total e alçada irrestrita
    else:
        alcada = alcada or 0
    nova = disputa.decidir(Ator.ANALISTA, operador.id, decisao, agora, alcada)
    if nova.estado is Estado.DECIDIDA:
        return _efetivar(
            request, contexto, admin, operador, pedido_id, lida, nova, corpo.justificativa
        )
    decisao_disputa.guardar_proposta(contexto, pedido_id, lida, nova)
    admin.auditoria.registrar(
        ator_id=operador.id,
        acao="financeiro.disputa_decisao_proposta",
        entidade="pedidos",
        entidade_id=pedido_id,
        depois={
            "resultado": decisao.resultado.value,
            "valor_congelado_centavos": nova.valor_congelado,
            "alcada_centavos": alcada,
        },
        motivo=corpo.justificativa,
    )
    return _detalhe(contexto, admin, pedido_id, nova)


@router.post(
    "/{pedido_id}/aprovacao",
    response_model=DisputaDetalheOut,
    summary="Segunda pessoa aprova a decisão acima da alçada",
    description=(
        "Precisa ser outra pessoa, com papel de segunda pessoa (líder de suporte ou "
        "administrador). Só o administrador aprova acima da própria alçada."
    ),
)
def aprovar(
    pedido_id: str,
    corpo: AprovarDisputaIn,
    request: Request,
    operador: Operador = Depends(exigir(Permissao.DISPUTAS_SEGUNDA_PESSOA)),
    admin: AdminContexto = Depends(obter_admin),
    contexto: Contexto = Depends(obter_contexto),
) -> DisputaDetalheOut:
    disputa = _obter(contexto, pedido_id)
    aprovada = disputa.aprovar(Ator.ANALISTA, operador.id, contexto.agora())
    alcada = operador.membro.alcada_centavos
    if operador.membro.papel == PapelEquipe.ADMINISTRADOR:
        alcada = alcada or 100_000_000_00  # Administrador tem autonomia total e alçada irrestrita
    else:
        alcada = alcada or 0
    if operador.membro.papel is not PapelEquipe.ADMINISTRADOR and alcada < aprovada.valor_congelado:
        raise disputas.AlcadaInvalida("O valor da disputa está acima da alçada de quem aprova.")
    return _efetivar(
        request, contexto, admin, operador, pedido_id, disputa, aprovada, corpo.justificativa
    )
