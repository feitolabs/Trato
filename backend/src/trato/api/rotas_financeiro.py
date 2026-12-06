"""Consulta de saldo e extrato. Tudo sai do ledger (nada é guardado); o app só mostra."""

from __future__ import annotations

import logging
from collections.abc import Sequence
from datetime import datetime
from typing import Literal

from fastapi import APIRouter, Depends, HTTPException, Query, Request, Response

from trato.api.admin.papeis import Permissao
from trato.api.auth import PapelUsuario, Usuario
from trato.api.contexto import Contexto, exigir_papel, obter_contexto, usuario_atual
from trato.api.garantia_relato import fase_da_garantia
from trato.api.liberacao import RELATO_DE_GARANTIA, fatos_da_liberacao, relato_de_garantia
from trato.api.modelos import (
    ContaOut,
    ExtratoOut,
    LancamentoOut,
    LiberacaoPrevistaOut,
    SaldoPedidoOut,
    SaldoProfissionalOut,
)
from trato.api.servicos import carregar_pedido
from trato.financeiro import extrato_profissional, periodo, recibo_pedido
from trato.financeiro.ledger import (
    CLIENTE,
    CUSTODIA,
    Conta,
    Lancamento,
    a_liberar,
    apresentar_reembolsos,
    liberado,
    pago_e_reembolsado,
)
from trato.pedidos.estados import Estado, Pedido
from trato.persistencia.cancelamentos import EM_ANALISE, PROPOSTA
from trato.persistencia.comum import como_uuid
from trato.rotinas.regras import ConfigRotinas, instante_liberacao, regra_de_liberacao

router = APIRouter(prefix="/v1", tags=["financeiro"])
log = logging.getLogger("trato.financeiro")

LIMITE_MAXIMO = 100


def _conta_out(conta: Conta) -> ContaOut:
    return ContaOut(tipo=conta.tipo.value, titular=conta.titular)


def _lancamento_out(item: Lancamento) -> LancamentoOut:
    return LancamentoOut(
        id=item.id,
        pedido_id=item.pedido_id,
        tipo=item.tipo.value,
        valor_centavos=item.valor,
        data=item.data,
        debito=_conta_out(item.debito),
        credito=_conta_out(item.credito),
        estorno_de=item.estorno_de,
    )


def _extrato(
    itens: Sequence[Lancamento],
    limite: int,
    deslocamento: int,
    reembolsos: dict[str, int] | None = None,
) -> ExtratoOut:
    """Mais novos primeiro (empate de data: o gravado por último vem antes)."""
    ordem = sorted(enumerate(itens), key=lambda par: (par[1].data, par[0]), reverse=True)
    pagina = [_lancamento_out(i) for _, i in ordem[deslocamento : deslocamento + limite]]
    for n, item in enumerate(pagina):
        valor = (reembolsos or {}).get(item.id)
        if valor is not None:  # apresentação: o estorno parcial aparece como o reembolso
            pagina[n] = item.model_copy(
                update={
                    "tipo": "reembolso",
                    "valor_centavos": valor,
                    "credito": _conta_out(CLIENTE),
                    "estorno_de": None,
                }
            )
    return ExtratoOut(itens=pagina, total=len(itens), limite=limite, deslocamento=deslocamento)


@router.get(
    "/pedidos/{pedido_id}/saldo",
    response_model=SaldoPedidoOut,
    summary="Saldo do pedido (retido, a liberar, liberado)",
)
def saldo_do_pedido(
    pedido_id: str,
    request: Request,
    usuario: Usuario = Depends(usuario_atual),
    contexto: Contexto = Depends(obter_contexto),
) -> SaldoPedidoOut:
    pedido = carregar_pedido(
        contexto,
        pedido_id,
        usuario,
        request=request,
        equipe=(Permissao.PAGAMENTOS_VER,),
        consulta="saldo",
    )
    saldo = contexto.ledger.saldos_pedido(pedido.id, pedido.profissional_id)
    contrato = contexto.contratos.obter_do_pedido(pedido.id)
    pago, reembolsado = pago_e_reembolsado(contexto.ledger.lancamentos(pedido.id), pedido.id)
    # Em disputa/retrabalho o dinheiro ainda está em custódia (retido, não "a liberar"): o rótulo
    # também vale aí, para os valores do pedido dizerem o mesmo que a carteira. Só rótulo.
    em_custodia_parada = pedido.estado in (Estado.EM_DISPUTA, Estado.RETRABALHO) and (
        saldo.retido > 0
    )
    retido_por = (
        _retido_por(contexto, pedido) if saldo.a_liberar > 0 or em_custodia_parada else None
    )
    previsto = liberacao_prevista(contexto, pedido)
    if retido_por is not None:
        previsto = None  # data presente ou ausente também denunciaria o motivo
    if usuario.id == pedido.cliente_id and retido_por != RELATO_DE_GARANTIA:
        retido_por = None
    return SaldoPedidoOut(
        pago_centavos=pago,
        **_campos_da_garantia(contexto, pedido, retido_por),
        valor_contratado_centavos=contrato.valor_centavos if contrato else None,
        reembolsado_centavos=reembolsado,
        liberacao_retida_por=retido_por,
        pedido_id=pedido.id,
        cliente_pagou_centavos=saldo.cliente_pagou,
        retido_centavos=saldo.retido,
        a_liberar_centavos=saldo.a_liberar,
        liberado_centavos=saldo.liberado,
        liberacao_prevista_em=previsto,
    )


@router.get(
    "/pedidos/{pedido_id}/extrato", response_model=ExtratoOut, summary="Lançamentos do pedido"
)
def extrato_do_pedido(
    pedido_id: str,
    request: Request,
    limite: int = Query(20, ge=1, le=LIMITE_MAXIMO),
    deslocamento: int = Query(0, ge=0),
    usuario: Usuario = Depends(usuario_atual),
    contexto: Contexto = Depends(obter_contexto),
) -> ExtratoOut:
    pedido = carregar_pedido(
        contexto,
        pedido_id,
        usuario,
        request=request,
        equipe=(Permissao.PAGAMENTOS_VER,),
        consulta="extrato",
    )
    return _extrato(contexto.ledger.lancamentos(pedido.id), limite, deslocamento)


@router.get(
    "/profissionais/me/saldo",
    response_model=SaldoProfissionalOut,
    summary="Carteira do profissional (a liberar e liberado)",
)
def saldo_do_profissional(
    usuario: Usuario = Depends(exigir_papel(PapelUsuario.CLIENTE, PapelUsuario.PROFISSIONAL)),
    contexto: Contexto = Depends(obter_contexto),
) -> SaldoProfissionalOut:
    previstas = _liberacoes_previstas(contexto, usuario.id)
    datas = [p.liberacao_prevista_em for p in previstas if p.liberacao_prevista_em is not None]
    return SaldoProfissionalOut(
        a_liberar_retido_centavos=sum(p.valor_centavos for p in previstas if p.retido_por),
        a_liberar_centavos=contexto.ledger.saldo_da_conta(a_liberar(usuario.id)),
        liberado_centavos=contexto.ledger.saldo_da_conta(liberado(usuario.id)),
        retido_centavos=_retido_do_profissional(contexto, usuario.id),
        proxima_liberacao_em=min(datas) if datas else None,
        liberacoes_previstas=previstas,
    )


def _retido_do_profissional(contexto: Contexto, profissional_id: str) -> int:
    """Dinheiro pago e retido (custódia) dos pedidos deste profissional, até ser liberado.
    Só leitura: nunca falha a carteira."""
    try:
        por_pedido: dict[str, int] = {}
        for item in contexto.ledger.lancamentos():
            if item.credito == CUSTODIA:
                por_pedido[item.pedido_id] = por_pedido.get(item.pedido_id, 0) + item.valor
            if item.debito == CUSTODIA:
                por_pedido[item.pedido_id] = por_pedido.get(item.pedido_id, 0) - item.valor
        total = 0
        for pedido_id, valor in por_pedido.items():
            if valor <= 0:
                continue
            pedido = contexto.pedidos.obter(pedido_id)
            if pedido is not None and pedido.profissional_id == profissional_id:
                total += valor
        return total
    except Exception:  # noqa: BLE001 - campo opcional
        return 0


def _regra_liberacao(contexto: Contexto) -> ConfigRotinas:
    cfg = contexto.config.carregar()
    prazo, congelamento = regra_de_liberacao(
        cfg.prazo_liberacao_dias, cfg.disputas.prazo_congelar_repasse_horas
    )
    return ConfigRotinas(
        prazo_liberacao=prazo,
        janela_congelamento_repasse=congelamento,
        liberacao_espera_congelamento=True,
    )


def _quando_libera(contexto: Contexto, pedido: Pedido, regra: ConfigRotinas) -> datetime | None:
    """Sem data enquanto a decisão está contestada (ou sem prazo conhecido)."""
    cancelado = pedido.estado is Estado.CANCELADO
    if pedido.concluido_em is None and not cancelado:
        return None
    fatos = fatos_da_liberacao(contexto, pedido)
    base = fatos.retencao_em if cancelado else pedido.concluido_em
    if base is None or fatos.relato or fatos.contestacao_pendente or fatos.prazo_desconhecido:
        return None
    return instante_liberacao(base, regra, fatos.confirmado, fatos.contestar_ate)


RETIDO_NEUTRO = "em_analise"


def _campos_da_garantia(contexto: Contexto, pedido: Pedido, retido_por: str | None) -> dict:
    if retido_por != RELATO_DE_GARANTIA:
        return {}
    try:
        fase = fase_da_garantia(contexto, pedido.id)
    except Exception:  # noqa: BLE001 - campo informativo
        log.warning("fase da garantia não lida", exc_info=True)
        return {}
    return {} if fase is None else {"garantia_fase": fase[0], "garantia_contestar_ate": fase[1]}


def _retido_por(contexto: Contexto, pedido: Pedido) -> str | None:
    """`relato_de_garantia`, o rótulo neutro para QUALQUER outra retenção (para não revelar a
    causa a quem consulta) ou `None`. Nunca levanta."""
    try:
        if relato_de_garantia(contexto, pedido.id):  # a outra parte já sabe deste relato
            return RELATO_DE_GARANTIA
        return RETIDO_NEUTRO if _retido_por_outro_motivo(contexto, pedido) else None
    except Exception:  # noqa: BLE001 - campo informativo: a carteira não quebra por ele
        log.warning("motivo da retenção não lido", exc_info=True)
        return None


def _retido_por_outro_motivo(contexto: Contexto, pedido: Pedido) -> bool:
    """Os mesmos impedimentos que a rotina de liberação respeita."""
    if pedido.estado in (Estado.EM_DISPUTA, Estado.RETRABALHO):
        return True
    if pedido.estado not in (Estado.CONCLUIDO, Estado.CANCELADO):
        return False
    fatos = fatos_da_liberacao(contexto, pedido)
    if (
        fatos.relato
        or fatos.disputa_aberta
        or fatos.contestacao_pendente
        or fatos.prazo_desconhecido
        or contexto.contestacoes.abertas_do_pedido(pedido.id)
    ):
        return True
    caso = contexto.cancelamentos.do_pedido(pedido.id)
    if caso is not None and caso.status in (EM_ANALISE, PROPOSTA):
        return True
    limite = contexto.medidas.retencao_por_fraude(pedido.profissional_id or "", contexto.agora())
    return limite is not None  # `None`: sem trava (o banco exige limite maior que zero)


def liberacao_prevista(contexto: Contexto, pedido: Pedido) -> datetime | None:
    """Quando o valor do pedido concluído é liberado (mesma regra da rotina). Nunca levanta."""
    try:
        return _quando_libera(contexto, pedido, _regra_liberacao(contexto))
    except Exception:  # noqa: BLE001 - texto de aviso: sem data, o aviso sai sem ela
        return None


def _liberacoes_previstas(contexto: Contexto, profissional_id: str) -> list[LiberacaoPrevistaOut]:
    """Um item por pedido com valor 'a liberar'. Só leitura: nunca falha a carteira.

    Data = `instante_liberacao` (a mesma regra da rotina de liberação). Pedido ainda não
    concluído, decisão contestada ou prazo não publicado: data `None`.
    """
    try:
        regra = _regra_liberacao(contexto)
        conta = a_liberar(profissional_id)
        por_pedido: dict[str, int] = {}
        for item in contexto.ledger.lancamentos():
            if item.credito == conta:
                por_pedido[item.pedido_id] = por_pedido.get(item.pedido_id, 0) + item.valor
            if item.debito == conta:
                por_pedido[item.pedido_id] = por_pedido.get(item.pedido_id, 0) - item.valor
        saida = []
        for pedido_id, valor in por_pedido.items():
            if valor <= 0:
                continue
            pedido = contexto.pedidos.obter(pedido_id)
            quando = None if pedido is None else _quando_libera(contexto, pedido, regra)
            retido_por = None if pedido is None else _retido_por(contexto, pedido)
            saida.append(
                LiberacaoPrevistaOut(
                    pedido_id=pedido_id,
                    valor_centavos=valor,
                    liberacao_prevista_em=None if retido_por else quando,
                    retido_por=retido_por,
                    **({} if pedido is None else _campos_da_garantia(contexto, pedido, retido_por)),
                )
            )
        com_data = sorted(
            (p for p in saida if p.liberacao_prevista_em is not None),
            key=lambda p: p.liberacao_prevista_em,  # type: ignore[arg-type,return-value]
        )
        return com_data + [p for p in saida if p.liberacao_prevista_em is None]
    except Exception:  # noqa: BLE001 - campo opcional: a carteira não pode quebrar por ele
        return []


@router.get(
    "/extrato",
    response_model=ExtratoOut,
    summary="Meu extrato",
    description=(
        "Profissional: lançamentos nas contas dele. Cliente: lançamentos dos pedidos dele."
    ),
)
def meu_extrato(
    limite: int = Query(20, ge=1, le=LIMITE_MAXIMO),
    deslocamento: int = Query(0, ge=0),
    como: Literal["cliente", "profissional"] | None = Query(
        None, description="Papel do extrato (cliente ou profissional)."
    ),
    usuario: Usuario = Depends(exigir_papel(PapelUsuario.CLIENTE, PapelUsuario.PROFISSIONAL)),
    contexto: Contexto = Depends(obter_contexto),
) -> ExtratoOut:
    reembolsos: dict[str, int] = {}
    modo_profissional = como == "profissional" or (
        como is None and usuario.papel is PapelUsuario.PROFISSIONAL
    )
    if modo_profissional:
        minhas = {a_liberar(usuario.id), liberado(usuario.id)}
        itens, reembolsos = apresentar_reembolsos(
            [i for i in contexto.ledger.lancamentos() if i.debito in minhas or i.credito in minhas],
            usuario.id,
        )
    else:
        pedidos = {p.id for p in contexto.pedidos.listar_do_usuario(usuario.id, True)}
        itens = [i for i in contexto.ledger.lancamentos() if i.pedido_id in pedidos]
    return _extrato(itens, limite, deslocamento, reembolsos)


def _numeros_dos_pedidos(contexto: Contexto, ids: Sequence[str]) -> dict[str, int]:
    """Número curto do pedido (o mesmo `PED-<número>` do painel). Só leitura; sem banco, vazio."""
    banco = contexto.extras.get("banco")
    if banco is None or not ids:
        return {}
    try:
        validos = [u for u in (como_uuid(i) for i in ids) if u is not None]
        with banco.transacao() as con:
            linhas = con.execute(
                "select id, numero from public.pedidos where id = any(%s)", (validos,)
            ).fetchall()
        return {str(linha["id"]): int(linha["numero"]) for linha in linhas if linha["numero"]}
    except Exception:  # noqa: BLE001 - sem o número, o PDF usa o início do id
        return {}


def _nomes_das_categorias(request: Request) -> dict[str, str]:
    modulo = getattr(request.app.state, "modulo_profissional", None)
    if modulo is None:
        return {}
    try:
        return {c.id: c.nome for c in modulo.catalogo.categorias_publicas()}
    except Exception:  # noqa: BLE001 - sem catálogo, a coluna fica vazia
        return {}


@router.get(
    "/profissionais/me/extrato.pdf",
    summary="Baixar extrato mensal do profissional em PDF",
    responses={200: {"content": {"application/pdf": {}}}},
)
def baixar_meu_extrato_pdf(
    request: Request,
    mes: str | None = Query(
        None, description="Mês no formato AAAA-MM (horário de Brasília). Padrão: mês atual."
    ),
    usuario: Usuario = Depends(exigir_papel(PapelUsuario.CLIENTE, PapelUsuario.PROFISSIONAL)),
    contexto: Contexto = Depends(obter_contexto),
) -> Response:
    agora = contexto.agora()
    if mes is not None:
        try:
            ano, numero = periodo.ler_mes(mes.strip())
        except ValueError as erro:
            raise HTTPException(422, str(erro)) from None
    else:
        ano, numero = periodo.mes_de(agora)
    desde, ate = periodo.mes(ano, numero)
    extrato = extrato_profissional.montar(contexto.ledger.lancamentos(), usuario.id, desde, ate)
    ids = list(dict.fromkeys(lin.pedido_id for lin in extrato.linhas))
    numeros = _numeros_dos_pedidos(contexto, ids)
    nomes_categorias = _nomes_das_categorias(request)
    rotulos: dict[str, tuple[int | None, str]] = {}
    categorias: dict[str, str] = {}
    for pedido_id in ids:
        dados = contexto.pedidos.dados_do_pedido(pedido_id)
        rotulos[pedido_id] = (numeros.get(pedido_id), dados.titulo if dados is not None else "")
        if dados is not None and dados.categoria_id in nomes_categorias:
            categorias[pedido_id] = nomes_categorias[dados.categoria_id]
    detalhe = contexto.usuarios.detalhe(usuario.id)
    nome = detalhe.nome if detalhe is not None and detalhe.nome else "Profissional"
    # Documento do PRÓPRIO profissional (comprovante de ganhos); sem cadastro, sem a linha.
    buscar_cpf = getattr(contexto.usuarios, "cpf_do_usuario", None)
    conteudo = extrato_profissional.pdf(
        extrato,
        nome,
        rotulos,
        agora,
        documento=buscar_cpf(usuario.id) if buscar_cpf else None,
        categorias=categorias,
    )
    arquivo = f"trato_extrato_{ano:04d}_{numero:02d}.pdf"
    return Response(
        content=conteudo,
        media_type="application/pdf",
        headers={"Content-Disposition": f'attachment; filename="{arquivo}"'},
    )


@router.get(
    "/pedidos/{pedido_id}/recibo.pdf",
    summary="Baixar o comprovante de serviço do pedido concluído em PDF",
    responses={200: {"content": {"application/pdf": {}}}},
)
def baixar_recibo_do_pedido(
    pedido_id: str,
    request: Request,
    usuario: Usuario = Depends(exigir_papel(PapelUsuario.CLIENTE, PapelUsuario.PROFISSIONAL)),
    contexto: Contexto = Depends(obter_contexto),
) -> Response:
    from trato.api.rotas_profissional_cadastro import _nome_abreviado

    pedido = carregar_pedido(contexto, pedido_id, usuario)  # quem não é parte recebe 404
    if pedido.estado is not Estado.CONCLUIDO:
        raise HTTPException(409, "O comprovante fica disponível após a conclusão do serviço.")
    contrato = contexto.contratos.obter_do_pedido(pedido.id)
    dados_pedido = contexto.pedidos.dados_do_pedido(pedido.id)

    def nome(uid: str | None) -> str:
        detalhe = contexto.usuarios.detalhe(uid) if uid else None
        return (_nome_abreviado(detalhe.nome) if detalhe is not None else None) or ""

    categoria_id = (dados_pedido.categoria_id if dados_pedido else None) or (
        contrato.categoria_id if contrato else None
    )
    categoria = _nomes_das_categorias(request).get(str(categoria_id), "") if categoria_id else ""
    saldo = contexto.ledger.saldos_pedido(pedido.id, pedido.profissional_id)
    pago, reembolsado = pago_e_reembolsado(contexto.ledger.lancamentos(pedido.id), pedido.id)
    numero = _numeros_dos_pedidos(contexto, [pedido.id]).get(pedido.id)
    codigo = f"PED-{numero}" if numero is not None else pedido.id[:8]
    dados = recibo_pedido.DadosRecibo(
        codigo=codigo,
        titulo=dados_pedido.titulo if dados_pedido else "",
        categoria=categoria,
        concluido_em=pedido.concluido_em,
        cliente_nome=nome(pedido.cliente_id),
        profissional_nome=nome(pedido.profissional_id),
        valor_servico_centavos=contrato.valor_centavos if contrato else 0,
        cliente_pagou_centavos=pago,
        reembolsado_centavos=reembolsado,
        taxa_trato_centavos=saldo.taxa_trato,
        liquido_profissional_centavos=saldo.a_liberar + saldo.liberado,
    )
    quem = "cliente" if usuario.id == pedido.cliente_id else "profissional"
    conteudo = recibo_pedido.pdf(dados, quem, contexto.agora())
    return Response(
        content=conteudo,
        media_type="application/pdf",
        headers={
            "Content-Disposition": f'attachment; filename="recibo-trato-{codigo}.pdf"',
            "Cache-Control": "no-store",
        },
    )
