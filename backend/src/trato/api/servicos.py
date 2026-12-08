"""Funções de apoio das rotas: acesso ao pedido e conversão para as saídas da API."""

from __future__ import annotations

import logging
from collections.abc import Mapping
from typing import Any

from fastapi import HTTPException, Request

from trato.api.acesso import auditar_consulta, operador_com
from trato.api.admin.papeis import Permissao
from trato.api.auth import PapelUsuario, Usuario
from trato.api.contexto import Contexto, papel_das_regras
from trato.api.modelos import AnexoEntregaOut, EntregaRemotaOut, JanelaOut, PedidoOut
from trato.config import remoto_ligado
from trato.pedidos.estados import Acao, Ator, Estado, Papel, Pedido, acoes_permitidas


def eh_participante(pedido: Pedido, usuario: Usuario) -> bool:
    """Só cliente e profissional do pedido. A equipe NÃO é parte: ela passa pela matriz de
    permissões (`carregar_pedido(..., request=, equipe=)`), nunca por aqui."""
    return usuario.id in (pedido.cliente_id, pedido.profissional_id) and (
        usuario.papel is not PapelUsuario.EQUIPE
    )


def carregar_pedido(
    contexto: Contexto,
    pedido_id: str,
    usuario: Usuario,
    *,
    request: Request | None = None,
    equipe: tuple[Permissao, ...] = (),
    consulta: str = "pedido",
) -> Pedido:
    """Pedido de quem pode vê-lo. Quem não é parte recebe 404 (não revela que existe).

    A equipe só entra se a rota declarar `equipe=(Permissao...)` e a pessoa tiver uma delas;
    a leitura vai para a auditoria."""
    if usuario.papel is PapelUsuario.EQUIPE:
        if request is None or not equipe:
            raise HTTPException(403, "Seu papel na equipe não permite isso.")
        operador = operador_com(request, contexto, usuario, *equipe)
        pedido = contexto.pedidos.obter(pedido_id)
        if pedido is None:
            raise HTTPException(404, "Pedido não encontrado.")
        auditar_consulta(request, contexto, operador, pedido.id, consulta)
        return pedido
    pedido = contexto.pedidos.obter(pedido_id)
    if pedido is None or not eh_participante(pedido, usuario):
        raise HTTPException(404, "Pedido não encontrado.")
    return pedido


def ator_de(usuario: Usuario, pedido: Pedido | None = None) -> Ator:
    if pedido is not None:
        if pedido.cliente_id == usuario.id:
            return Ator(Papel.CLIENTE, usuario.id)
        if pedido.profissional_id == usuario.id:
            return Ator(Papel.PROFISSIONAL, usuario.id)
    return Ator(papel_das_regras(usuario), usuario.id)


def nome_abreviado(nome: str | None) -> str | None:
    """'Gabriel Victor Lopes' -> 'Gabriel L.' (como o app mostra pessoas)."""
    partes = (nome or "").split()
    if not partes:
        return None
    return partes[0] if len(partes) == 1 else f"{partes[0]} {partes[-1][0]}."


_log = logging.getLogger(__name__)


def garantia_minima_do_pedido(request: Any, contexto: Any, pedido_id: str) -> int | None:
    """Dias mínimos de garantia (CDC) da categoria do pedido; None se não der para saber."""
    from trato.garantias.config import garantia_minima_do_slug
    from trato.profissional.repositorio import slugs_antigos

    dados = contexto.pedidos.dados_do_pedido(pedido_id)
    modulo = getattr(request.app.state, "modulo_profissional", None)
    if dados is None or modulo is None:
        _log.warning("Piso de garantia não aplicado: pedido ou catálogo indisponível.")
        return None
    for c in modulo.catalogo.categorias_publicas():
        if str(c.id) == str(dados.categoria_id):
            antigos = slugs_antigos(modulo.catalogo).get(str(c.id), ())
            return garantia_minima_do_slug(c.slug, antigos)
    # Pedido que ficou numa categoria desativada: o piso continua valendo.
    ler_slug = getattr(modulo.catalogo, "slug_de", None)
    slug = ler_slug(str(dados.categoria_id)) if ler_slug else None
    if slug is not None:
        antigos = slugs_antigos(modulo.catalogo).get(str(dados.categoria_id), ())
        return garantia_minima_do_slug(slug, antigos)
    _log.warning("Piso de garantia não aplicado: categoria do pedido não encontrada.")
    return None


def nomes_de_categorias(request: Any) -> dict[str, str]:
    """id e slug da categoria -> nome, do catálogo. Vazio se o catálogo não está disponível."""
    try:
        modulo = getattr(request.app.state, "modulo_profissional", None)
        if modulo is None:
            return {}
        nomes: dict[str, str] = {}
        for c in modulo.catalogo.categorias_publicas():
            nomes[str(c.id)] = c.nome
            nomes.setdefault(str(c.slug), c.nome)
        return nomes
    except Exception:  # noqa: BLE001 - campo opcional: sem o catálogo, vai sem o nome
        return {}


def _ja_avaliou(contexto: Contexto, pedido: Pedido, usuario: Usuario) -> bool:
    direcao = (
        "cliente_para_profissional"
        if pedido.cliente_id == usuario.id
        else "profissional_para_cliente"
    )
    try:
        return contexto.avaliacoes.obter(pedido.id, direcao) is not None
    except Exception:  # noqa: BLE001 - campo opcional
        return False


def entrega_remota_out(
    contexto: Contexto,
    request: Request | None,
    pedido_id: str,
    *,
    incluir_urls: bool = True,
    reter_texto: bool = False,
) -> EntregaRemotaOut | None:
    """Monta a entrega remota (texto + anexos). Para equipe, `incluir_urls=False` nos GETs
    (URLs só saem via endpoint auditado com motivo). Em bloqueio 9.6, `reter_texto=True`."""
    ler = getattr(contexto.pedidos, "entrega_remota", None)
    entrega = ler(pedido_id) if ler else None
    if entrega is None:
        return None
    from trato.api.cautela import RELATO_RETIDO
    from trato.api.rotas_upload import URL_LEITURA_SEGUNDOS

    servico = getattr(request.app.state, "servico_uploads", None) if request else None
    anexos: list[AnexoEntregaOut] = []
    for arquivo_id in entrega.anexos:
        finalidade = None
        content_type = None
        tamanho_bytes = None
        url = None
        if servico is not None:
            midia = servico.repo.midia(arquivo_id)
            if midia is not None and midia.pedido_id == pedido_id:
                finalidade = midia.finalidade
                content_type = midia.mime
                tamanho_bytes = midia.tamanho_bytes
                if incluir_urls:
                    try:
                        url = servico.armazenamento.url_leitura(
                            midia.bucket, midia.storage_path, URL_LEITURA_SEGUNDOS
                        )
                    except Exception:  # noqa: BLE001 - storage fora do ar não derruba leitura
                        url = None
        anexos.append(
            AnexoEntregaOut(
                id=arquivo_id,
                finalidade=finalidade,
                content_type=content_type,
                tamanho_bytes=tamanho_bytes,
                url=url,
                expira_em_segundos=URL_LEITURA_SEGUNDOS,
            )
        )
    texto = RELATO_RETIDO if reter_texto and entrega.registro_entrega else entrega.registro_entrega
    return EntregaRemotaOut(
        entregue_em=entrega.entregue_em,
        registro_entrega=texto,
        anexos=anexos,
    )


def pedido_out_completo(
    contexto: Contexto,
    pedido: Pedido,
    usuario: Usuario,
    ja_avaliou: bool = False,
    categorias: Mapping[str, str] | None = None,
) -> PedidoOut:
    """`pedido_out` mais o título do serviço, o nome da categoria e, para o profissional, o nome
    do cliente. `ja_avaliou` vale para quem consulta (lista e detalhe)."""
    if not ja_avaliou and pedido.estado is Estado.CONCLUIDO:
        ja_avaliou = _ja_avaliou(contexto, pedido, usuario)
    saida = pedido_out(pedido, usuario, ja_avaliou)
    try:
        dados = contexto.pedidos.dados_do_pedido(pedido.id)
    except Exception:  # noqa: BLE001 - sem os dados, o app mostra o número do pedido
        dados = None
    titulo = (dados.titulo or "").strip() if dados is not None else ""
    categoria_nome = (categorias or {}).get(str(dados.categoria_id)) if dados is not None else None
    cliente_nome = None
    profissional_nome = None
    if pedido.profissional_id == usuario.id and pedido.cliente_id != usuario.id:
        quem = contexto.usuarios.detalhe(pedido.cliente_id)
        cliente_nome = nome_abreviado(quem.nome) if quem is not None else None
    elif pedido.profissional_id is not None and pedido.cliente_id == usuario.id:
        quem = contexto.usuarios.detalhe(pedido.profissional_id)
        profissional_nome = nome_abreviado(quem.nome) if quem is not None else None
    contratado_em = None
    if pedido.profissional_id is not None:
        try:
            contrato = contexto.contratos.obter_do_pedido(pedido.id)
        except Exception:  # noqa: BLE001 - sem o contrato, a data só não aparece
            contrato = None
        contratado_em = contrato.aceito_em if contrato is not None else None
    orcamentos_recebidos = None
    if pedido.cliente_id == usuario.id and pedido.estado in (Estado.ABERTO, Estado.RESERVADO):
        try:
            orcamentos_recebidos = len(contexto.orcamentos.do_pedido(pedido.id))
        except Exception:  # noqa: BLE001 - sem a contagem, a lista sai como antes
            orcamentos_recebidos = None
    return saida.model_copy(
        update={
            "orcamentos_recebidos": orcamentos_recebidos,
            "titulo": titulo or None,
            "categoria_nome": categoria_nome,
            "urgente": bool(dados.urgente) if dados is not None else False,
            "cliente_nome": cliente_nome,
            "profissional_nome": profissional_nome,
            "contratado_em": contratado_em,
        }
    )


_ACOES_DO_BLOQUEADO = (Acao.CONFIRMAR_CONCLUSAO, Acao.ABRIR_DISPUTA)


def pedido_out(pedido: Pedido, usuario: Usuario, ja_avaliou: bool = False) -> PedidoOut:
    eh_cliente = pedido.cliente_id == usuario.id
    papel_no_pedido = (
        Papel.CLIENTE
        if eh_cliente
        else (
            Papel.PROFISSIONAL
            if pedido.profissional_id == usuario.id
            else papel_das_regras(usuario)
        )
    )
    return PedidoOut(
        id=pedido.id,
        estado=pedido.estado.value,
        estado_nome=pedido.estado.nome,
        cliente_id=pedido.cliente_id,
        profissional_id=pedido.profissional_id,
        aberto_em=pedido.aberto_em,
        janela=JanelaOut(inicio=pedido.janela.inicio, fim=pedido.janela.fim)
        if pedido.janela
        else None,
        cliente_ausente_em=pedido.cliente_ausente_em,
        concluido_em=pedido.concluido_em,
        acoes_permitidas=sorted(
            a.value
            for a in acoes_permitidas(pedido, papel_no_pedido)
            if not usuario.bloqueado or a in _ACOES_DO_BLOQUEADO
        ),
        pagamento_confirmado=pedido.referencia_pagamento is not None,
        codigo_inicio=pedido.codigo_inicio if eh_cliente else None,
        codigo_conclusao=pedido.codigo_conclusao if eh_cliente else None,
        modalidade="remoto" if pedido.remoto else "presencial",
        remoto_sem_codigo=bool(pedido.remoto and pedido.remoto_fluxo_novo and remoto_ligado()),
        ja_avaliou=ja_avaliou,
        check_out_sem_codigo=pedido.check_out_sem_codigo,
        substitui_pedido_id=pedido.substitui_pedido_id,
    )
