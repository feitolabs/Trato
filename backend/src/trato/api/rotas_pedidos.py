"""Rotas do pedido: criar, consultar, mudar de estado, disputa e retrabalho.

Nenhuma regra mora aqui: `pedidos/estados.py`, `disputas/` e `garantias/` decidem; a rota
identifica quem pede, monta a prova, chama a regra e grava o resultado.
"""

from __future__ import annotations

import contextlib
import threading
import unicodedata
import uuid
from dataclasses import asdict, replace
from datetime import timedelta
from typing import Any

from fastapi import APIRouter, Depends, HTTPException, Request, Response
from fastapi.exceptions import RequestValidationError
from pydantic import BaseModel, ValidationError

from trato import disputas
from trato.api import acordo_disputa, checkin_offline, offline
from trato.api.admin.papeis import Permissao
from trato.api.auth import PapelUsuario, Usuario
from trato.api.avisos import (
    avisar_evento,
    avisar_exclusividade_encerrada,
    avisar_orcamentos_nao_escolhidos,
    avisar_partes,
    avisar_pedido_direcionado,
    avisar_pedido_novo,
    avisar_pedido_urgente,
)
from trato.api.cautela import RELATO_RETIDO, contato_bloqueado, exigir_contato_livre
from trato.api.checkout_sem_codigo import RELATOU
from trato.api.contexto import (
    Contexto,
    bloqueado_pode_no_pedido,
    exigir_papel,
    obter_contexto,
    usuario_atual,
    usuario_do_pedido_contratado,
)
from trato.api.exclusividades import (
    encerrar_exclusividade_do_pedido,
    encerrar_na_contratacao,
)
from trato.api.indisponibilidade import disputa_vigente, fim_do_congelamento
from trato.api.maioridade import exigir_maioridade
from trato.api.modelos import (
    AbrirDisputaIn,
    AbrirPedidoIn,
    AcaoPedidoIn,
    AceitarOrcamentoIn,
    AceitarPropostaIn,
    AcordoDisputaOut,
    AtenderRetrabalhoIn,
    CancelarIn,
    CheckInIn,
    CheckOutIn,
    ClienteAusenteIn,
    ConfirmarAgendaIn,
    DadosPedidoOut,
    DisputaOut,
    EditarPedidoIn,
    EnderecoIn,
    EventoOut,
    ItemPedidoOut,
    PedidoOut,
    PedirRetrabalhoIn,
    PropostaDisputaOut,
    RespostaDisputaIn,
    RespostaPedidoOut,
    RetrabalhoOut,
)
from trato.api.recorrencias import SEM_REMOTO
from trato.api.regra_contratada import dias_de_garantia
from trato.api.repositorios import Contrato, DadosPedido, EnderecoPedido
from trato.api.rotas_mei import servico_mei
from trato.api.rotas_upload import urls_fotos_do_pedido
from trato.api.servicos import (
    ator_de,
    carregar_pedido,
    entrega_remota_out,
    nomes_de_categorias,
    pedido_out,
    pedido_out_completo,
)
from trato.api.validade import OrcamentoVencido, orcamento_vencido
from trato.config import remoto_ligado
from trato.financeiro.ledger import taxa_descontada
from trato.garantias import (
    ErroRetrabalho,
    EstadoRetrabalho,
    abrir_garantia,
    abrir_retrabalho,
    deve_virar_nao_atendido,
    transicionar,
)
from trato.garantias.retrabalho import EM_CURSO
from trato.notificacoes.eventos import Evento as EventoAviso
from trato.pedidos import estados
from trato.pedidos.estados import (
    Acao,
    Ator,
    CodigoNaoConfere,
    Estado,
    Papel,
    Pedido,
    Prova,
    ProvaDisputa,
    ProvaRetrabalho,
)
from trato.persistencia.cancelamentos import Cancelamento
from trato.persistencia.erros import ConflitoDeEstado
from trato.profissional.repositorio import (
    grupos_do_catalogo,
    pedido_exige_registro,
    servico_atual,
)
from trato.seguranca.cliente import dispositivo_do_cliente, ip_do_cliente
from trato.seguranca.config import obter_config_seguranca
from trato.seguranca.tentativas_codigo import CodigoBloqueado
from trato.seguranca.texto_livre import limpar_texto
from trato.uploads.config import obter_config_uploads
from trato.uploads.provas import validar_prova_midia

router = APIRouter(prefix="/v1/pedidos", tags=["pedidos"])

_ROTA_DEDICADA = {
    Acao.ABRIR_DISPUTA: "POST /v1/pedidos/{id}/disputa",
    Acao.PEDIR_RETRABALHO: "POST /v1/pedidos/{id}/retrabalho",
    Acao.RESOLVER_RETRABALHO: "POST /v1/pedidos/{id}/retrabalho/atender (etapa resolver)",
    Acao.RESERVAR_EXCLUSIVIDADE: "POST /v1/pedidos/{id}/exclusividade/{eid}/responder",
}
# Pontos de extensão: dependem de fluxos que ainda não existem (ver README da API).
_NAO_DISPONIVEIS = {
    Acao.DECIDIR_DISPUTA: "A decisão da disputa depende de definir como ela move o dinheiro "
    "(P4/P8).",
}


MENSAGEM_SO_POR_PROPOSTA = (
    "Para mudar a data, envie uma proposta de reagendamento; a outra parte precisa aceitar."
)
_ACOES_COM_CODIGO = frozenset({Acao.FAZER_CHECK_IN, Acao.FAZER_CHECK_OUT})


def _so_sistema(acao: Acao) -> bool:
    return set(estados.REGRAS[acao].quem) == {Papel.SISTEMA}


def _validar(modelo: type[BaseModel], bruto: dict[str, Any] | None) -> Any:
    try:
        return modelo.model_validate(bruto or {})
    except ValidationError as erro:
        raise RequestValidationError(
            erro.errors(include_url=False, include_context=False)
        ) from erro


def _montar_prova(
    contexto: Contexto,
    acao: Acao,
    bruto: dict[str, Any] | None,
    pedido: Pedido,
    usuario: Usuario,
) -> Prova | None:
    if acao is Acao.ACEITAR_ORCAMENTO:
        entrada: AceitarOrcamentoIn = _validar(AceitarOrcamentoIn, bruto)
        orcamento = contexto.orcamentos.obter(entrada.orcamento_id)
        if orcamento is None or orcamento.pedido_id != pedido.id:
            raise estados.ProvaInvalida("Esse orçamento não existe neste pedido.")
        if orcamento_vencido(contexto, orcamento.id, contexto.agora()):
            raise OrcamentoVencido
        return entrada.para_regra(orcamento.profissional_id)
    por_acao = {
        Acao.CONFIRMAR_AGENDA: ConfirmarAgendaIn,
        Acao.FAZER_CHECK_IN: CheckInIn,
        Acao.REGISTRAR_CLIENTE_AUSENTE: ClienteAusenteIn,
        Acao.FAZER_CHECK_OUT: CheckOutIn,
        Acao.CANCELAR: CancelarIn,
    }
    modelo = por_acao.get(acao)
    if modelo is None:
        if bruto:
            raise estados.ProvaInvalida(f"Para {estados.REGRAS[acao].rotulo} não se envia prova.")
        return None
    prova = _validar(modelo, bruto).para_regra()
    if (
        pedido.remoto
        and pedido.remoto_fluxo_novo
        and remoto_ligado()
        and acao in (Acao.FAZER_CHECK_IN, Acao.FAZER_CHECK_OUT)
    ):
        if acao is Acao.FAZER_CHECK_OUT:
            return replace(prova, remoto_simplificado=True, sem_codigo=True)
        return replace(prova, remoto_simplificado=True)
    return prova


def _concluir_efeitos(contexto: Contexto, pedido: Pedido) -> None:
    """Ao concluir pela primeira vez, abre a garantia (dias congelados pela configuração)."""
    if pedido.estado is not Estado.CONCLUIDO or pedido.concluido_em is None:
        return
    if contexto.garantias.obter_garantia(pedido.id) is not None:
        return
    contrato = contexto.contratos.obter_do_pedido(pedido.id)
    categoria = contrato.categoria_id if contrato else None
    garantia = abrir_garantia(
        pedido.concluido_em,
        categoria,
        contexto.config.carregar().garantias,
        dias_contrato=dias_de_garantia(contexto, contrato),  # 23.6
    )
    contexto.garantias.salvar_garantia(pedido.id, garantia)


def _exigir_dentro_do_teto(dados: Any, contexto: Contexto) -> None:
    """RN-07: o valor do pedido é validado na criação contra o teto das Configurações."""
    teto = contexto.config.carregar().valor_maximo_servico_centavos
    maior = max(
        (v for v in (dados.faixa_preco_min_centavos, dados.faixa_preco_max_centavos) if v),
        default=0,
    )
    if teto is not None and maior > teto:
        reais = f"{teto // 100:,}".replace(",", ".") + f",{teto % 100:02d}"
        raise HTTPException(
            422, f"O valor do pedido passa do teto permitido (R$ {reais}). Informe um valor menor."
        )


def itens_out(contexto: Contexto, pedido_id: str) -> list[ItemPedidoOut]:
    dados = contexto.pedidos.dados_do_pedido(pedido_id)
    return [ItemPedidoOut(id=i, nome=n) for i, n in (dados.itens if dados else ())]


def exige_registro_do_pedido(contexto: Contexto, request: Request, pedido_id: str) -> bool:
    modulo = getattr(request.app.state, "modulo_profissional", None)
    dados = contexto.pedidos.dados_do_pedido(pedido_id)
    if modulo is None or dados is None:
        return False
    return pedido_exige_registro(modulo.catalogo, dados.categoria_id, [i for i, _ in dados.itens])


def respostas_out(contexto: Contexto, pedido_id: str) -> list[RespostaPedidoOut]:
    ler = getattr(contexto.pedidos, "respostas_do_pedido", None)
    return [RespostaPedidoOut(pergunta=p, resposta=r) for p, r in (ler(pedido_id) if ler else [])]


def _vazia(resposta: Any) -> bool:
    if resposta is None:
        return True
    if isinstance(resposta, str):
        return not resposta.strip()
    if isinstance(resposta, list | tuple | set | dict):
        return len(resposta) == 0
    return False


def _normalizar_pergunta(texto: str) -> str:
    sem_acento = "".join(
        c for c in unicodedata.normalize("NFD", texto or "") if unicodedata.category(c) != "Mn"
    )
    return " ".join(sem_acento.casefold().split())


def pergunta_so_presencial(texto: str) -> bool:
    """Perguntas da migration 20261206130000 que só fazem sentido no presencial:
    'Qual é o tipo de imóvel?' e 'O serviço envolve obra estrutural ou instalação de gás?'."""
    norm = _normalizar_pergunta(texto)
    return "tipo de imovel" in norm or "obra estrutural" in norm or "instalacao de gas" in norm


def _exigir_respostas(dados: Any, contexto: Contexto) -> None:
    """Perguntas obrigatórias da categoria respondidas, e escolhas dentro das opções."""
    ler = getattr(contexto.pedidos, "perguntas_da_categoria", None)
    perguntas = ler(dados.categoria_id) if ler else []
    if not perguntas:
        return
    remoto = getattr(dados, "modalidade", "presencial") == "remoto"
    respostas = {r.pergunta_id: r.resposta for r in dados.respostas}
    for q in perguntas:
        r = respostas.get(q.id)
        if _vazia(r):
            if q.obrigatoria and not (remoto and pergunta_so_presencial(q.texto)):
                raise HTTPException(422, f"Responda: {q.texto}")
            continue
        if q.tipo == "escolha_unica" and q.opcoes and r not in q.opcoes:
            raise HTTPException(422, f"Escolha uma das opções em: {q.texto}")
        if q.tipo == "multipla" and q.opcoes:
            if not isinstance(r, list) or any(x not in q.opcoes for x in r):
                raise HTTPException(422, f"Escolha entre as opções em: {q.texto}")


def _com_servico_atual(dados: Any, request: Request | None) -> Any:
    """App antigo com categoria desativada: o pedido vai para o serviço novo."""
    modulo = getattr(request.app.state, "modulo_profissional", None) if request else None
    if modulo is None:
        return dados
    atual = servico_atual(modulo.catalogo, dados.categoria_id)
    return dados if atual == dados.categoria_id else replace(dados, categoria_id=atual)


def _com_itens(dados: Any, request: Request | None) -> Any:
    """Os itens escolhidos precisam ser do serviço do pedido (422); grava junto o nome."""
    if not dados.itens:
        return dados
    modulo = getattr(request.app.state, "modulo_profissional", None) if request else None
    if modulo is None:
        raise HTTPException(503, "Catálogo indisponível no momento. Tente novamente.")
    nomes = {
        i.id: i.nome
        for g in grupos_do_catalogo(modulo.catalogo)
        for s in g.servicos
        if dados.categoria_id in (s.id, s.slug)
        for i in s.itens
    }
    if any(i not in nomes for i, _ in dados.itens):
        raise HTTPException(422, "Um dos itens não pertence ao serviço escolhido.")
    return replace(dados, itens=tuple((i, nomes[i]) for i, _ in dados.itens))


def _exigir_modalidade_e_endereco(
    dados: Any, contexto: Contexto, request: Request | None = None
) -> None:
    """Valida modalidade e endereço. Presencial exige endereço completo.
    Remoto só é aceito com `TRATO_REMOTO_LIGADO`, em categoria `aceita_remoto=true`,
    em cidade ativa do piloto e (se houver convite) para profissional que atende remoto."""
    if dados.modalidade == "remoto":
        if not remoto_ligado():
            raise HTTPException(422, SEM_REMOTO)
        if not contexto.pedidos.categoria_aceita_remoto(dados.categoria_id):
            raise HTTPException(422, "Esta categoria não aceita atendimento remoto.")
        modulo = getattr(request.app.state, "modulo_profissional", None) if request else None
        if modulo is None:
            raise HTTPException(
                503,
                "Validação de atendimento remoto indisponível no momento. Tente novamente.",
            )
        cidades = modulo.catalogo.cidades_ativas()
        if dados.cidade_id not in cidades:
            raise HTTPException(
                422,
                "O atendimento remoto está disponível apenas nas cidades ativas do piloto.",
            )
        if dados.profissional_convidado_id:
            perfil = modulo.repo.obter(dados.profissional_convidado_id)
            if perfil is None or not perfil.atende_remoto:
                raise HTTPException(422, "Este profissional não atende serviços remotos.")
        return
    e = dados.endereco
    faltam = [
        nome
        for nome, valor in (
            ("rua", e.logradouro if e else None),
            ("número", e.numero if e else None),
            ("bairro", e.bairro if e else None),
            ("CEP", e.cep if e else None),
        )
        if not (valor or "").strip()
    ]
    if faltam:
        raise HTTPException(
            422,
            "Para serviço presencial, informe o endereço completo (falta: "
            + ", ".join(faltam)
            + "). O profissional só o vê depois de contratado.",
        )


@router.post(
    "",
    response_model=PedidoOut,
    status_code=201,
    summary="Abrir pedido",
    dependencies=[Depends(exigir_maioridade)],
)
def abrir_pedido(
    request: Request,
    corpo: AbrirPedidoIn | None = None,
    usuario: Usuario = Depends(exigir_papel(PapelUsuario.CLIENTE, PapelUsuario.PROFISSIONAL)),
    contexto: Contexto = Depends(obter_contexto),
) -> PedidoOut:
    # Quem abre o pedido é o cliente dele, mesmo que também seja profissional aprovado.
    pedido = estados.abrir_pedido(
        uuid.uuid4().hex, Ator(Papel.CLIENTE, usuario.id), contexto.agora()
    )
    dados = corpo.para_dados() if corpo else None
    if dados is not None:
        if dados.profissional_convidado_id == usuario.id:
            raise HTTPException(422, "Você não pode direcionar um pedido para si mesmo.")
        if dados.profissional_convidado_id:
            from trato.api.rotas_bloqueios import exigir_sem_bloqueio

            exigir_sem_bloqueio(contexto, usuario.id, dados.profissional_convidado_id)
        dados = _com_servico_atual(dados, request)
        _exigir_modalidade_e_endereco(dados, contexto, request)
        if dados.modalidade == "remoto":
            dados = replace(dados, endereco=None, local_aprox_lat=None, local_aprox_lng=None)
            pedido = replace(pedido, remoto=True, remoto_fluxo_novo=True)
        _exigir_respostas(dados, contexto)
        dados = _com_itens(dados, request)
        _exigir_dentro_do_teto(dados, contexto)
    if dados is not None:  # M9: limite e mascaramento de contato no texto livre
        cfg = obter_config_seguranca()
        dados = replace(
            dados,
            titulo=limpar_texto(dados.titulo, "título", cfg.titulo_max_chars, cfg),
            descricao=limpar_texto(dados.descricao, "descrição", cfg.descricao_max_chars, cfg),
            respostas=tuple(
                replace(
                    r, resposta=limpar_texto(r.resposta, "resposta", cfg.resposta_max_chars, cfg)
                )
                if isinstance(r.resposta, str)
                else r
                for r in dados.respostas
            ),
        )
    if dados is not None and not dados.bairro and dados.endereco and dados.endereco.bairro:
        dados = replace(dados, bairro=dados.endereco.bairro)  # o profissional vê o bairro
    gravado = contexto.pedidos.salvar(pedido, None, dados)
    if dados is not None and dados.profissional_convidado_id:
        convidado_id = dados.profissional_convidado_id
        contexto.extras.setdefault("pedidos_convidados", {})[gravado.id] = convidado_id
        with contextlib.suppress(Exception):  # abertura da conversa é secundária ao pedido
            contexto.conversas.abrir(gravado.id, convidado_id)
        avisar_pedido_direcionado(
            request,
            contexto,
            pedido_id=gravado.id,
            profissional_id=convidado_id,
            titulo_pedido=dados.titulo,
        )
    if dados is not None and dados.urgente:
        avisar_pedido_urgente(
            request,
            contexto,
            pedido_id=gravado.id,
            categoria_id=dados.categoria_id,
            cliente_id=usuario.id,
            titulo_pedido=dados.titulo,
        )
    if dados is not None and not dados.profissional_convidado_id and not dados.urgente:
        avisar_pedido_novo(
            request,
            contexto,
            pedido_id=gravado.id,
            categoria_id=dados.categoria_id,
            cidade_id=dados.cidade_id,
            bairro=dados.bairro,
            cliente_id=usuario.id,
            remoto=dados.modalidade == "remoto",
        )
    return pedido_out_completo(contexto, gravado, usuario)


@router.get("", response_model=list[PedidoOut], summary="Meus pedidos")
def listar_pedidos(
    request: Request,
    como: str | None = None,
    usuario: Usuario = Depends(usuario_do_pedido_contratado),
    contexto: Contexto = Depends(obter_contexto),
) -> list[PedidoOut]:
    if usuario.papel is PapelUsuario.EQUIPE:
        raise HTTPException(403, "Seu perfil não pode fazer isso.")
    como_cliente = (como == "cliente") if como else (usuario.papel is PapelUsuario.CLIENTE)
    if usuario.bloqueado:  # só os pedidos contratados em que é o cliente
        como_cliente = True
    achados = contexto.pedidos.listar_do_usuario(usuario.id, como_cliente)
    if usuario.bloqueado:
        achados = [p for p in achados if bloqueado_pode_no_pedido(p, usuario.id)]
    categorias = nomes_de_categorias(request)
    return [pedido_out_completo(contexto, p, usuario, categorias=categorias) for p in achados]


@router.get("/{pedido_id}", response_model=PedidoOut, summary="Ver pedido")
def ver_pedido(
    pedido_id: str,
    request: Request,
    response: Response,
    usuario: Usuario = Depends(usuario_do_pedido_contratado),
    contexto: Contexto = Depends(obter_contexto),
) -> PedidoOut:
    pedido = carregar_pedido(
        contexto, pedido_id, usuario, request=request, equipe=(Permissao.PEDIDOS_BUSCAR,)
    )
    ja_avaliou = False
    if pedido.estado is Estado.CONCLUIDO:
        direcao = (
            "cliente_para_profissional"
            if pedido.cliente_id == usuario.id
            else "profissional_para_cliente"
        )
        ja_avaliou = contexto.avaliacoes.obter(pedido.id, direcao) is not None
    saida = pedido_out_completo(
        contexto, pedido, usuario, ja_avaliou, categorias=nomes_de_categorias(request)
    )
    reter_texto = bool(
        pedido.profissional_id
        and usuario.id == pedido.cliente_id
        and contato_bloqueado(contexto, pedido.cliente_id, pedido.profissional_id)
    )
    entrega = (
        entrega_remota_out(
            contexto,
            request,
            pedido.id,
            incluir_urls=usuario.papel is not PapelUsuario.EQUIPE,
            reter_texto=reter_texto,
        )
        if pedido.remoto
        else None
    )
    if entrega is not None and any(a.url for a in entrega.anexos):
        response.headers["Cache-Control"] = "no-store"
    return saida.model_copy(update={"entrega_remota": entrega}) if entrega else saida


def _dados_out(
    d: DadosPedido,
    *,
    fotos_urls: list[str] | None = None,
    convidado_id: str | None = None,
    mostrar_endereco: bool = True,
) -> DadosPedidoOut:
    return DadosPedidoOut(
        titulo=d.titulo,
        descricao=d.descricao,
        bairro=d.bairro,
        prazo_desejado=d.prazo_desejado,
        faixa_preco_min_centavos=d.faixa_preco_min_centavos,
        faixa_preco_max_centavos=d.faixa_preco_max_centavos,
        urgente=d.urgente,
        endereco=EnderecoIn(**asdict(d.endereco)) if d.endereco and mostrar_endereco else None,
        modalidade=d.modalidade,
        itens=[ItemPedidoOut(id=i, nome=n) for i, n in d.itens],
        fotos_urls=list(fotos_urls or ()),
        profissional_convidado_id=d.profissional_convidado_id or convidado_id,
    )


@router.get(
    "/{pedido_id}/dados", response_model=DadosPedidoOut, summary="O que o cliente descreveu"
)
def ver_dados_do_pedido(
    pedido_id: str,
    request: Request,
    usuario: Usuario = Depends(usuario_atual),
    contexto: Contexto = Depends(obter_contexto),
) -> DadosPedidoOut:
    pedido = carregar_pedido(contexto, pedido_id, usuario, request=request)
    dados = contexto.pedidos.dados_do_pedido(pedido.id)
    if dados is None:
        raise HTTPException(404, "Este pedido não tem descrição gravada.")
    convidado_id = contexto.extras.get("pedidos_convidados", {}).get(pedido.id)
    # 9.6: com contato bloqueado, o endereço completo do cliente fica oculto ao profissional.
    ocultar_endereco = (
        usuario.id == pedido.profissional_id
        and usuario.id != pedido.cliente_id
        and contato_bloqueado(contexto, pedido.cliente_id, usuario.id)
    )
    return _dados_out(
        dados,
        fotos_urls=urls_fotos_do_pedido(request, pedido.id),
        convidado_id=convidado_id,
        mostrar_endereco=not ocultar_endereco,
    ).model_copy(
        update={
            "respostas": respostas_out(contexto, pedido.id),
            "exige_registro": exige_registro_do_pedido(contexto, request, pedido.id),
        }
    )


@router.patch(
    "/{pedido_id}",
    response_model=DadosPedidoOut,
    summary="Editar o pedido (cliente, antes do aceite)",
)
def editar_pedido(
    pedido_id: str,
    corpo: EditarPedidoIn,
    request: Request,
    usuario: Usuario = Depends(usuario_atual),
    contexto: Contexto = Depends(obter_contexto),
) -> DadosPedidoOut:
    pedido = carregar_pedido(contexto, pedido_id, usuario, request=request)
    if pedido.cliente_id != usuario.id:
        raise HTTPException(403, "Só quem abriu o pedido pode editá-lo.")
    if pedido.estado is not Estado.ABERTO:
        raise HTTPException(409, "Depois de aceitar um orçamento o pedido não pode mais mudar.")
    atual = contexto.pedidos.dados_do_pedido(pedido.id)
    if atual is None:
        raise HTTPException(404, "Este pedido não tem descrição gravada.")
    cfg = obter_config_seguranca()
    mudancas: dict[str, Any] = {}
    if corpo.descricao is not None:
        mudancas["descricao"] = limpar_texto(
            corpo.descricao, "descrição", cfg.descricao_max_chars, cfg
        )
    # 0 = "sem limite": limpa a faixa. Ausente = mantém.
    for campo in ("faixa_preco_min_centavos", "faixa_preco_max_centavos"):
        valor = getattr(corpo, campo)
        if valor is not None:
            mudancas[campo] = valor or None
    if corpo.prazo_desejado is not None:
        mudancas["prazo_desejado"] = corpo.prazo_desejado
    if corpo.urgente is not None:
        mudancas["urgente"] = corpo.urgente
    if corpo.endereco is not None:
        dados_end = corpo.endereco.model_dump()
        if atual.endereco is not None:
            for opcional in ("cep", "complemento", "referencia", "lat", "lng"):
                if dados_end.get(opcional) is None:
                    dados_end[opcional] = getattr(atual.endereco, opcional)
        mudancas["endereco"] = EnderecoPedido(**dados_end)
        mudancas["bairro"] = corpo.endereco.bairro or atual.bairro
    novos = replace(atual, **mudancas)
    minimo, maximo = novos.faixa_preco_min_centavos, novos.faixa_preco_max_centavos
    if minimo is not None and maximo is not None and minimo > maximo:
        raise HTTPException(422, "O valor mínimo não pode passar do máximo.")
    convidado_id = contexto.extras.get("pedidos_convidados", {}).get(pedido.id)
    return _dados_out(
        contexto.pedidos.atualizar_dados(pedido.id, usuario.id, novos),
        fotos_urls=urls_fotos_do_pedido(request, pedido.id),
        convidado_id=convidado_id,
    )


@router.get("/{pedido_id}/eventos", response_model=list[EventoOut], summary="Histórico do pedido")
def ver_eventos(
    pedido_id: str,
    request: Request,
    usuario: Usuario = Depends(usuario_atual),
    contexto: Contexto = Depends(obter_contexto),
) -> list[EventoOut]:
    carregar_pedido(
        contexto,
        pedido_id,
        usuario,
        request=request,
        equipe=(Permissao.PEDIDOS_BUSCAR,),
        consulta="historico",
    )
    return [
        EventoOut(
            acao=e.acao.value,
            de=e.de.value,
            para=e.para.value,
            ator_papel=e.ator.papel.value,
            ator_id=e.ator.id,
            em=e.em,
        )
        for e in contexto.pedidos.eventos(pedido_id)
    ]


@router.post(
    "/{pedido_id}/acoes/{acao}",
    response_model=PedidoOut,
    summary="Mudar o estado do pedido",
    description=(
        "Valida quem pode (papel e pessoa), quando (estado e prazo) e com qual prova, usando "
        "`pedidos/estados.py`. Ações do sistema (expirar, confirmar pagamento, ausência, "
        "concluir por prazo) não passam por aqui. Disputa e retrabalho têm rota própria."
    ),
)
def mudar_estado(
    pedido_id: str,
    acao: Acao,
    request: Request,
    corpo: AcaoPedidoIn | None = None,
    usuario: Usuario = Depends(usuario_do_pedido_contratado),
    contexto: Contexto = Depends(obter_contexto),
) -> PedidoOut:
    from trato.api import ausencia, desistencia  # eles importam este módulo

    pedido = carregar_pedido(contexto, pedido_id, usuario)
    if _so_sistema(acao):
        raise HTTPException(403, "Esta ação é feita só pelo sistema.")
    if acao is Acao.REMARCAR:
        # Remarcar exige o aceite da outra parte: só o fluxo de proposta + aceite faz isso.
        raise HTTPException(409, MENSAGEM_SO_POR_PROPOSTA)
    if acao in _ROTA_DEDICADA:
        raise HTTPException(400, f"Use a rota {_ROTA_DEDICADA[acao]}.")
    if acao in _NAO_DISPONIVEIS:
        if usuario.papel is not PapelUsuario.EQUIPE:
            raise HTTPException(403, "Só o mediador decide a disputa.")
        raise HTTPException(501, _NAO_DISPONIVEIS[acao])

    bruto, offline_em = offline.separar(
        acao, corpo.prova if corpo else None, contexto.agora(), obter_config_uploads()
    )
    prova = _montar_prova(contexto, acao, bruto, pedido, usuario)
    servico_uploads = getattr(request.app.state, "servico_uploads", None)
    if servico_uploads is not None:  # foto de check-in/out: mídia do servidor, hora e distância
        prova = validar_prova_midia(servico_uploads, pedido, usuario.id, acao, prova)
    cfg = contexto.config.carregar()
    ip, dispositivo = ip_do_cliente(request), dispositivo_do_cliente(request)
    com_codigo = (
        acao in _ACOES_COM_CODIGO
        and not getattr(prova, "sem_codigo", False)
        and not getattr(prova, "remoto_simplificado", False)
    )
    # Execução remota (TRATO_REMOTO_LIGADO): repetição idempotente de Iniciar e Entregar.
    if (
        pedido.remoto
        and pedido.remoto_fluxo_novo
        and remoto_ligado()
        and usuario.id == pedido.profissional_id
    ):
        if acao is Acao.FAZER_CHECK_IN and pedido.estado is Estado.EM_ANDAMENTO:
            return pedido_out(pedido, usuario)
        if acao is Acao.FAZER_CHECK_OUT and pedido.estado is Estado.EM_CONFIRMACAO:
            tem_anexo = bool(getattr(prova, "anexos", ()))
            tem_texto = bool((getattr(prova, "registro_entrega", None) or "").strip())
            if not (tem_anexo or tem_texto):
                raise estados.ProvaInvalida(
                    "Para entregar o serviço remoto, envie pelo menos um anexo ou um registro "
                    "de texto."
                )
            return pedido_out(pedido, usuario)
    if com_codigo:  # A1: o código de 4 dígitos tem limite de tentativas
        try:
            contexto.limite_codigo.checar(pedido.id, ip)
        except CodigoBloqueado as bloqueio:
            raise HTTPException(
                429,
                "Muitas tentativas de código. Aguarde um pouco e tente de novo.",
                headers={"Retry-After": str(bloqueio.retry_apos_s)},
            ) from None
    if (
        acao is Acao.CONFIRMAR_CONCLUSAO
        and pedido.estado is Estado.CONCLUIDO
        and pedido.cliente_id == usuario.id
    ):  # duplo toque: já concluído por esta pessoa, devolve o mesmo sucesso
        return pedido_out(pedido, usuario)
    try:
        transicao = estados.transicionar(
            pedido, acao, ator_de(usuario, pedido), contexto.agora(), prova, cfg.prazos_pedido
        )
    except CodigoNaoConfere:
        contexto.limite_codigo.errou(
            pedido.id, ip, acao=acao.value, ator_id=usuario.id, dispositivo=dispositivo
        )
        raise
    except (estados.ForaDoDiaDaVisita, estados.EstadoInvalido) as erro:
        # 22.3: check-in guardado sem internet não se perde: vai para o analista
        if acao is not Acao.FAZER_CHECK_IN or offline_em is None:
            raise
        if not isinstance(erro, estados.ForaDoDiaDaVisita):
            if pedido.profissional_id != usuario.id or not checkin_offline.cancelado_por_falta(
                contexto, pedido
            ):
                raise
            if not checkin_offline.codigo_confere(prova.codigo_inicio, pedido):
                contexto.limite_codigo.errou(
                    pedido.id, ip, acao=acao.value, ator_id=usuario.id, dispositivo=dispositivo
                )
                raise
        offline.registrar(contexto, usuario, pedido, acao, offline_em, contexto.agora())
        resposta = checkin_offline.encaminhar(
            contexto,
            usuario.id,
            pedido.id,
            offline_em,
            lambda cliente, caso: avisar_evento(
                request,
                contexto,
                EventoAviso.CHECKIN_EM_ANALISE,
                cliente,
                pedido_id=pedido.id,
                chave=f"checkin-offline:{caso}",
            ),
        )
        if resposta is None:
            raise
        return resposta
    if com_codigo:
        contexto.limite_codigo.acertou(pedido.id)
    # 4.6 e 19.1: orçamento antigo de quem não tem MEI válido não vira contrato. O texto ao
    # cliente não revela a situação cadastral do profissional.
    if acao is Acao.ACEITAR_ORCAMENTO and transicao.pedido.profissional_id:
        from trato.api.rotas_bloqueios import exigir_sem_bloqueio

        exigir_sem_bloqueio(contexto, pedido.cliente_id, transicao.pedido.profissional_id)
    if acao is Acao.ACEITAR_ORCAMENTO and not servico_mei(request).liberado(
        transicao.pedido.profissional_id
    ):
        raise HTTPException(
            409, "Este profissional não pode receber novos serviços agora. Escolha outro orçamento."
        )
    espera = None
    if acao is Acao.REGISTRAR_CLIENTE_AUSENTE:  # 7.6: 20 min sem resposta depois da chegada
        espera = ausencia.conferir_espera(contexto, pedido)
    cancela_o_cliente = acao is Acao.CANCELAR and usuario.id == pedido.cliente_id
    # Uma transação só: contrato + pedido + garantia + efeitos no dinheiro (tudo ou nada).
    encerramentos = []
    perdedores: tuple[tuple[str, str], ...] = ()
    with ausencia.uma_por_vez(contexto, pedido.id) if cancela_o_cliente else contexto.transacao():
        if cancela_o_cliente:  # com a trava: o registro de ausência não muda no meio
            ausencia.barrar_cancelamento(contexto, pedido, desistencia.prazo(contexto, pedido)[2])
        if acao in (Acao.ACEITAR_ORCAMENTO, Acao.CANCELAR) and pedido.estado in (
            Estado.ABERTO,
            Estado.RESERVADO,
        ):
            # Encerra a exclusividade do pedido: concluída se o orçamento aceito é do profissional
            # dela; senão cancelada com estorno integral. Depois vem a transição normal.
            encerramentos = encerrar_exclusividade_do_pedido(
                contexto,
                pedido.id,
                transicao.pedido.profissional_id if acao is Acao.ACEITAR_ORCAMENTO else None,
            )
        if acao is Acao.CANCELAR:  # exclusividade do cliente: encerra sem devolver (13.6)
            encerrar_na_contratacao(contexto, pedido.id, None)
        if acao is Acao.ACEITAR_ORCAMENTO:
            # Contrato antes do pedido: se o contrato falhar (ex.: taxa não publicada), o pedido
            # continua aberto. Gravar o contrato de novo com os mesmos dados não duplica.
            # Os perdedores vêm do próprio UPDATE atômico na transação (aviso só após commit).
            orcamento = contexto.orcamentos.obter(transicao.pedido.orcamento_id or "")
            if orcamento is not None:
                recusados = contexto.contratos.salvar(
                    Contrato(
                        pedido.id,
                        orcamento.id,
                        orcamento.profissional_id,
                        orcamento.valor_centavos,
                        orcamento.categoria_id,
                        aceito_em=transicao.evento.em,
                        aceite_ip=ip,  # prova do aceite (M10)
                        aceite_dispositivo=dispositivo,
                    )
                )
                perdedores = tuple(recusados) if recusados else ()
        try:
            gravado = contexto.pedidos.salvar(transicao.pedido, transicao.evento)
        except ConflitoDeEstado:
            # Corrida de dois toques em confirmar a conclusão: quem perdeu devolve o sucesso do
            # outro (o pedido já está concluído por esta pessoa). Outros casos seguem como 409.
            atual = contexto.pedidos.obter(pedido.id)
            if atual is not None and (
                (
                    acao is Acao.CONFIRMAR_CONCLUSAO
                    and atual.estado is Estado.CONCLUIDO
                    and atual.cliente_id == usuario.id
                )
                or (
                    atual.remoto
                    and atual.remoto_fluxo_novo
                    and remoto_ligado()
                    and atual.profissional_id == usuario.id
                    and (
                        (acao is Acao.FAZER_CHECK_IN and atual.estado is Estado.EM_ANDAMENTO)
                        or (acao is Acao.FAZER_CHECK_OUT and atual.estado is Estado.EM_CONFIRMACAO)
                    )
                )
            ):
                return pedido_out(atual, usuario)
            raise
        _concluir_efeitos(contexto, gravado)
        if acao is Acao.ENCERRAR_DISPUTA_POR_ACORDO:  # 8.2: o registro fecha junto
            disputa = contexto.disputas.obter(pedido.id)
            if disputa is not None and not disputa.encerrada:
                contexto.disputas.salvar(pedido.id, disputa.encerrar_por_acordo())
        if acao is Acao.CANCELAR and transicao.evento.ator.papel is Papel.PROFISSIONAL:
            contexto.cancelamentos.registrar(
                Cancelamento(
                    pedido_id=gravado.id,
                    solicitado_por=usuario.id,
                    tipo="cancelamento_profissional",
                    status="cancelado_sem_retencao",
                    recebido_em=transicao.evento.em,
                    motivo=getattr(prova, "motivo", "") or "",
                    papel="profissional",
                )
            )
        for gancho in contexto.apos_transicao:
            gancho(pedido, gravado, acao, contexto)
        if acao is Acao.REGISTRAR_CLIENTE_AUSENTE:
            with contextlib.suppress(Exception):
                exigir_contato_livre(contexto, gravado, usuario.id)  # 9.6: sem mensagem
                conversa = contexto.conversas.abrir(gravado.id, usuario.id)
                contexto.conversas.enviar(
                    conversa,
                    usuario.id,
                    "Cheguei ao local no horário agendado, mas não encontrei o cliente. "
                    "Registrei a ocorrência com comprovação no aplicativo.",
                )
        if espera is not None:
            ausencia.abrir_justificativa(contexto, espera)
        if offline_em is not None:
            offline.registrar(contexto, usuario, pedido, acao, offline_em, contexto.agora())
    if perdedores:  # aceite já confirmado; aviso nunca desfaz nem derruba o aceite
        with contextlib.suppress(Exception):
            avisar_orcamentos_nao_escolhidos(
                request,
                contexto,
                pedido_id=gravado.id,
                perdedores=perdedores,
                vencedor_orcamento_id=gravado.orcamento_id,
                vencedor_profissional_id=gravado.profissional_id,
            )
    for enc in encerramentos:
        if enc.resultado == "cancelada":
            moedas = 100
            with contextlib.suppress(Exception):
                excl = contexto.exclusividades.obter(enc.exclusividade_id)
                if excl is not None:
                    moedas = excl.moedas_cobradas
            avisar_exclusividade_encerrada(
                request, contexto, encerramento=enc, pedido_id=pedido.id, moedas_cobradas=moedas
            )
    return pedido_out(gravado, usuario)


# --- Disputa ----------------------------------------------------------------------------


def _disputa_out(contexto: Contexto, pedido_id: str, d: disputas.Disputa) -> DisputaOut:
    proposto = acordo_disputa.proposta_de_reembolso(contexto, pedido_id, d)
    proposta = acordo = None
    if proposto is not None:
        proposta = PropostaDisputaOut(
            solucao=acordo_disputa.PARCIAL,
            reembolso_centavos=proposto,
            respondida_em=d.respondida_em,
        )
    if d.estado is disputas.Estado.ACORDO:
        # Sem decisão gravada é o acordo que libera tudo ao profissional.
        devolver = d.divisao.para_cliente if d.divisao else 0
        acordo = AcordoDisputaOut(
            solucao=d.decisao.resultado.value if d.decisao else "liberar_tudo",
            reembolso_centavos=devolver,
            liberado_centavos=d.valor_congelado - devolver,
        )
    return DisputaOut(
        proposta=proposta,
        acordo=acordo,
        pedido_id=pedido_id,
        estado=d.estado.value,
        motivo=d.motivo.value,
        valor_congelado_centavos=d.valor_congelado,
        aberta_em=d.aberta_em,
        resposta_ate=disputa_vigente(contexto, d).prazos.resposta_ate,
        decisao_ate=d.prazos.decisao_ate,
        respondida_em=d.respondida_em,
        sem_resposta=d.sem_resposta,
        resultado_esperado=d.resultado_esperado,
    )


@router.post(
    "/{pedido_id}/disputa",
    response_model=DisputaOut,
    status_code=201,
    summary="Abrir disputa",
    description=(
        "Só o cliente. O valor congelado é o que o ledger mostra como retido + a liberar "
        "no pedido (o app não envia valor)."
    ),
)
def abrir_disputa(
    pedido_id: str,
    corpo: AbrirDisputaIn,
    usuario: Usuario = Depends(usuario_do_pedido_contratado),
    contexto: Contexto = Depends(obter_contexto),
) -> DisputaOut:
    if usuario.papel is PapelUsuario.EQUIPE:
        raise HTTPException(403, "Seu perfil não pode fazer isso.")
    pedido = carregar_pedido(contexto, pedido_id, usuario)
    if pedido.cliente_id != usuario.id:
        raise HTTPException(403, "Só o cliente do pedido pode abrir disputa.")
    agora = contexto.agora()
    prova = ProvaDisputa(corpo.motivo, corpo.descricao, tuple(f.para_regra() for f in corpo.fotos))
    transicao = estados.transicionar(
        pedido, Acao.ABRIR_DISPUTA, ator_de(usuario, pedido), agora, prova
    )

    saldo = contexto.ledger.saldos_pedido(pedido.id, pedido.profissional_id)
    congelado = saldo.retido + saldo.a_liberar
    if saldo.a_liberar > 0:  # já concluído (retrabalho): a taxa descontada também pode voltar
        congelado += taxa_descontada(contexto.ledger.lancamentos(pedido.id), pedido.id)
    if congelado <= 0:
        raise HTTPException(409, "Não há valor retido neste pedido para congelar.")
    disputa = disputas.abrir(
        disputas.Ator.CLIENTE,
        congelado,
        disputas.Motivo(corpo.motivo.value),
        pedido.concluido_em or agora,
        agora,
        contexto.config.carregar().disputas,
    )
    if not disputa.abertura_dentro_da_janela_de_congelamento and agora <= fim_do_congelamento(
        contexto, pedido.concluido_em or agora
    ):
        disputa = replace(disputa, abertura_dentro_da_janela_de_congelamento=True)  # 22.3
    disputa = replace(disputa, resultado_esperado=corpo.resultado_esperado)  # 8.4
    with contexto.transacao():  # o pedido primeiro: a disputa lê a descrição do histórico dele
        contexto.pedidos.salvar(transicao.pedido, transicao.evento)
        contexto.disputas.salvar(pedido.id, disputa)
        contexto.checkout_sem_codigo.responder(pedido.id, RELATOU, agora)  # 5.7
    avisar_partes(
        contexto,
        EventoAviso.DISPUTA_ABERTA,
        (pedido.cliente_id, pedido.profissional_id),
        pedido_id=pedido.id,
        chave=f"{pedido.id}:disputa:{int(disputa.aberta_em.timestamp())}",
    )
    return _disputa_out(contexto, pedido.id, disputa)


@router.get("/{pedido_id}/disputa", response_model=DisputaOut, summary="Ver disputa")
def ver_disputa(
    pedido_id: str,
    request: Request,
    response: Response,
    usuario: Usuario = Depends(usuario_do_pedido_contratado),
    contexto: Contexto = Depends(obter_contexto),
) -> DisputaOut:
    carregar_pedido(
        contexto,
        pedido_id,
        usuario,
        request=request,
        equipe=(Permissao.DISPUTAS_VER,),
        consulta="disputa",
    )
    disputa = contexto.disputas.obter(pedido_id)
    if disputa is None:
        raise HTTPException(404, "Este pedido não tem disputa.")
    completa = _disputa_completa(contexto, pedido_id, disputa)
    pedido = contexto.pedidos.obter(pedido_id)
    reter_entrega = bool(
        pedido is not None
        and pedido.profissional_id
        and usuario.id == pedido.cliente_id
        and contato_bloqueado(contexto, pedido.cliente_id, pedido.profissional_id)
    )
    entrega = (
        entrega_remota_out(
            contexto,
            request,
            pedido.id,
            incluir_urls=usuario.papel is not PapelUsuario.EQUIPE,
            reter_texto=reter_entrega,
        )
        if pedido is not None and pedido.remoto
        else None
    )
    if entrega is not None:
        if any(a.url for a in entrega.anexos):
            response.headers["Cache-Control"] = "no-store"
        completa = completa.model_copy(update={"entrega_remota": entrega})
    # 9.6: o relato do cliente não segue à outra parte com o contato bloqueado; o Trato lê.
    if (
        completa.descricao
        and usuario.id == pedido.profissional_id
        and contato_bloqueado(contexto, pedido.cliente_id, usuario.id)
    ):
        return completa.model_copy(update={"descricao": RELATO_RETIDO})
    return completa


def _disputa_completa(contexto: Contexto, pedido_id: str, d: disputas.Disputa) -> DisputaOut:
    ler_descricao = getattr(contexto.disputas, "descricao", None)
    descricao = ler_descricao(pedido_id) if ler_descricao else None
    return _disputa_out(contexto, pedido_id, d).model_copy(update={"descricao": descricao})


@router.post(
    "/{pedido_id}/disputa/aceitar-proposta",
    response_model=DisputaOut,
    summary="Cliente aceita a devolução proposta pelo profissional (8.2)",
    description=(
        "Corpo igual à `proposta` atual, senão 409. Repetir o mesmo aceite devolve 200 sem "
        "mover dinheiro de novo."
    ),
)
def aceitar_proposta(
    pedido_id: str,
    corpo: AceitarPropostaIn,
    request: Request,
    usuario: Usuario = Depends(exigir_papel(PapelUsuario.CLIENTE, PapelUsuario.PROFISSIONAL)),
    contexto: Contexto = Depends(obter_contexto),
) -> DisputaOut:
    pedido = carregar_pedido(contexto, pedido_id, usuario)
    if pedido.cliente_id != usuario.id:
        raise HTTPException(403, "Só o cliente do pedido pode aceitar a proposta.")
    servico = getattr(request.app.state, "servico_pagamento", None)
    disputa, mudou = acordo_disputa.aceitar(
        contexto, servico, pedido.id, usuario.id, corpo.solucao, corpo.reembolso_centavos
    )
    if mudou is not None:  # depois do commit: avisos e indicações
        for gancho in contexto.apos_transicao:
            # o dinheiro já foi lançado junto com o acordo: o gancho de pagamento fica de fora
            if gancho != getattr(servico, "_apos_transicao", None):
                gancho(*mudou, Acao.ENCERRAR_DISPUTA_POR_ACORDO, contexto)
    return _disputa_completa(contexto, pedido.id, disputa)


@router.post(
    "/{pedido_id}/disputa/resposta",
    response_model=DisputaOut,
    summary="Profissional responde a disputa",
)
def responder_disputa(
    pedido_id: str,
    corpo: RespostaDisputaIn | None = None,
    usuario: Usuario = Depends(exigir_papel(PapelUsuario.PROFISSIONAL)),
    contexto: Contexto = Depends(obter_contexto),
) -> DisputaOut:
    """Sem corpo (apps antigos) só marca que respondeu. Com corpo, guarda o relato, a proposta e
    as fotos como evidência da disputa (imutável), para quem vai decidir ler."""
    pedido = carregar_pedido(contexto, pedido_id, usuario)
    if pedido.profissional_id != usuario.id:
        raise HTTPException(403, "Só o profissional contratado neste pedido pode responder.")
    disputa = contexto.disputas.obter(pedido_id)
    if disputa is None:
        raise HTTPException(404, "Este pedido não tem disputa.")
    if corpo is not None and corpo.solucao == "reembolso_parcial":
        if corpo.reembolso_parcial_centavos is None:
            raise HTTPException(422, "Informe o valor do reembolso parcial.")
        if corpo.reembolso_parcial_centavos >= disputa.valor_congelado:
            raise HTTPException(422, "O reembolso parcial precisa ser menor que o valor retido.")
    vigente = disputa_vigente(contexto, disputa)  # 22.3
    nova = vigente.responder(disputas.Ator.PROFISSIONAL, contexto.agora())
    nova = replace(nova, prazos=disputa.prazos)
    itens = _evidencias_da_resposta(corpo)
    with contexto.transacao():
        contexto.disputas.salvar(pedido_id, nova)
        registrar = getattr(contexto.disputas, "registrar_evidencias", None)
        if registrar is not None and itens:
            registrar(pedido_id, usuario.id, itens)
    avisar_partes(
        contexto,
        EventoAviso.DISPUTA_RESPONDIDA,
        (pedido.cliente_id,),
        pedido_id=pedido.id,
        chave=f"{pedido.id}:disputa-resposta:{int(nova.aberta_em.timestamp())}",
    )
    return _disputa_out(contexto, pedido_id, nova)


def _evidencias_da_resposta(
    corpo: RespostaDisputaIn | None,
) -> list[tuple[str, str | None, str | None]]:
    """(tipo, texto, midia) de cada evidência: o relato, a proposta e uma linha por foto."""
    if corpo is None:
        return []
    cfg = obter_config_seguranca()
    itens: list[tuple[str, str | None, str | None]] = [
        ("resposta", limpar_texto(corpo.mensagem, "resposta", 2000, cfg), None)
    ]
    if corpo.solucao == "retrabalho":
        itens.append(("proposta_retorno", "Propõe atender o retrabalho sem custo.", None))
    elif corpo.solucao == "reembolso_parcial" and corpo.reembolso_parcial_centavos:
        texto = acordo_disputa.texto_da_proposta(corpo.reembolso_parcial_centavos)
        itens.append(("proposta_retorno", texto, None))
    elif corpo.solucao == "discordar":
        itens.append(("proposta_retorno", "Discorda do relato e pede análise.", None))
    itens += [("foto", None, f.arquivo_id) for f in corpo.fotos]
    return itens


# --- Retrabalho -------------------------------------------------------------------------


@router.post(
    "/{pedido_id}/retrabalho",
    response_model=RetrabalhoOut,
    status_code=201,
    summary="Pedir retrabalho (suporte e análise de problemas)",
)
def pedir_retrabalho(
    pedido_id: str,
    corpo: PedirRetrabalhoIn,
    usuario: Usuario = Depends(exigir_papel(PapelUsuario.CLIENTE, PapelUsuario.PROFISSIONAL)),
    contexto: Contexto = Depends(obter_contexto),
) -> RetrabalhoOut:
    pedido = carregar_pedido(contexto, pedido_id, usuario)
    if pedido.cliente_id != usuario.id:
        raise HTTPException(403, "Só o cliente do pedido pode pedir retrabalho.")
    agora = contexto.agora()
    cfg = contexto.config.carregar()

    garantia = contexto.garantias.obter_garantia(pedido.id)
    if garantia is None and pedido.concluido_em is not None:
        contrato = contexto.contratos.obter_do_pedido(pedido.id)
        categoria = contrato.categoria_id if contrato else None
        garantia = abrir_garantia(
            pedido.concluido_em, categoria, cfg.garantias, dias_de_garantia(contexto, contrato)
        )
    prazos = cfg.prazos_pedido
    if garantia is not None:
        prazos = replace(prazos, garantia=timedelta(days=garantia.dias))

    prova = ProvaRetrabalho(corpo.descricao, tuple(f.para_regra() for f in corpo.fotos))
    transicao = estados.transicionar(
        pedido, Acao.PEDIR_RETRABALHO, ator_de(usuario, pedido), agora, prova, prazos
    )
    if garantia is None:  # transicionar já recusa pedido sem conclusão; defesa extra
        raise HTTPException(409, "Este pedido ainda não tem garantia.")
    retrabalho = abrir_retrabalho(
        garantia, corpo.descricao, agora, cfg.garantias, contexto.garantias.retrabalhos(pedido.id)
    )
    with contexto.transacao():
        contexto.garantias.salvar_garantia(pedido.id, garantia)
        contexto.garantias.salvar_retrabalho(pedido.id, retrabalho)
        gravado = contexto.pedidos.salvar(transicao.pedido, transicao.evento)
    for gancho in contexto.apos_transicao:  # avisa o profissional (NOT-1)
        gancho(pedido, gravado, Acao.PEDIR_RETRABALHO, contexto)
    return RetrabalhoOut(
        pedido_id=pedido.id,
        estado=retrabalho.estado.value,
        aberto_em=retrabalho.aberto_em,
        atender_ate=retrabalho.atender_ate,
        descricao=retrabalho.descricao,
    )


def _retrabalho_out(pedido_id: str, r) -> RetrabalhoOut:  # type: ignore[no-untyped-def]
    return RetrabalhoOut(
        pedido_id=pedido_id,
        estado=r.estado.value,
        aberto_em=r.aberto_em,
        atender_ate=r.atender_ate,
        descricao=r.descricao,
        atendido_em=r.atendido_em,
    )


def _retrabalho_visivel(contexto: Contexto, pedido, usuario: Usuario, r) -> RetrabalhoOut:  # type: ignore[no-untyped-def]
    """9.6: com o contato bloqueado, o texto do cliente não segue ao profissional."""
    saida = _retrabalho_out(pedido.id, r)
    if usuario.id == pedido.profissional_id and contato_bloqueado(
        contexto, pedido.cliente_id, usuario.id
    ):
        return saida.model_copy(update={"descricao": RELATO_RETIDO})
    return saida


@router.get(
    "/{pedido_id}/retrabalho",
    response_model=list[RetrabalhoOut],
    summary="Retrabalhos do pedido (cliente e profissional)",
)
def ver_retrabalhos(
    pedido_id: str,
    usuario: Usuario = Depends(exigir_papel(PapelUsuario.CLIENTE, PapelUsuario.PROFISSIONAL)),
    contexto: Contexto = Depends(obter_contexto),
) -> list[RetrabalhoOut]:
    pedido = carregar_pedido(contexto, pedido_id, usuario)
    return [
        _retrabalho_visivel(contexto, pedido, usuario, r)
        for r in contexto.garantias.retrabalhos(pedido.id)
    ]


_ETAPAS = {
    "aceitar": (EstadoRetrabalho.ACEITO, {EstadoRetrabalho.ABERTO}),
    "iniciar": (EstadoRetrabalho.EM_EXECUCAO, {EstadoRetrabalho.ACEITO}),
    "resolver": (EstadoRetrabalho.RESOLVIDO, {EstadoRetrabalho.EM_EXECUCAO}),
}


@router.post(
    "/{pedido_id}/retrabalho/atender",
    response_model=RetrabalhoOut,
    summary="Profissional atende o retrabalho (aceitar, iniciar, resolver)",
    description=(
        "Só o profissional contratado. A ordem é aceitar, iniciar, resolver. Depois do prazo de "
        "atendimento (configuração) só dá para aceitar se ainda não venceu: vencido, o caso segue "
        "por suporte e análise de problemas (409). Repetir a mesma etapa é seguro."
    ),
)
def atender_retrabalho(
    pedido_id: str,
    corpo: AtenderRetrabalhoIn,
    usuario: Usuario = Depends(exigir_papel(PapelUsuario.PROFISSIONAL)),
    contexto: Contexto = Depends(obter_contexto),
) -> RetrabalhoOut:
    pedido = carregar_pedido(contexto, pedido_id, usuario)
    if pedido.profissional_id != usuario.id:
        raise HTTPException(403, "Só o profissional contratado neste pedido atende o retrabalho.")
    existentes = contexto.garantias.retrabalhos(pedido.id)
    atual = next((r for r in reversed(existentes) if r.estado in EM_CURSO), None)
    destino, origens = _ETAPAS[corpo.etapa]
    if atual is None:
        ultimo = existentes[-1] if existentes else None
        if ultimo is not None and ultimo.estado is destino:
            return _retrabalho_visivel(contexto, pedido, usuario, ultimo)  # repetir é seguro
        raise HTTPException(409, "Este pedido não tem retrabalho em curso.")
    if atual.estado is destino:
        return _retrabalho_visivel(contexto, pedido, usuario, atual)
    agora = contexto.agora()
    if atual.estado not in origens:
        raise ErroRetrabalho(f"Não dá para {corpo.etapa} um retrabalho {atual.estado.value}.")
    if deve_virar_nao_atendido(atual, agora):
        raise ErroRetrabalho(
            "O prazo de atendimento acabou; o caso segue por suporte e análise de problemas."
        )
    novo = transicionar(atual, destino, agora)
    # Resolver devolve o pedido ao fluxo: aguarda o cliente confirmar de novo (RET-1). Sem
    # dinheiro novo: a garantia e o pagamento já existem.
    transicao = None
    if destino is EstadoRetrabalho.RESOLVIDO and pedido.estado is Estado.RETRABALHO:
        transicao = estados.transicionar(
            pedido,
            Acao.RESOLVER_RETRABALHO,
            ator_de(usuario, pedido),
            agora,
            None,
            contexto.config.carregar().prazos_pedido,
        )
    with contexto.transacao():
        contexto.garantias.salvar_retrabalho(pedido.id, novo)
        if transicao is not None:
            gravado = contexto.pedidos.salvar(transicao.pedido, transicao.evento)
    if transicao is not None:
        for gancho in contexto.apos_transicao:
            gancho(pedido, gravado, Acao.RESOLVER_RETRABALHO, contexto)
    return _retrabalho_visivel(contexto, pedido, usuario, novo)


_TRAVA_SUBSTITUICAO = threading.RLock()


def _cancelado_por_profissional(contexto: Contexto, pedido: Pedido) -> bool:
    if pedido.estado is not Estado.CANCELADO:
        return False
    for ev in contexto.pedidos.eventos(pedido.id):
        if ev.acao is Acao.REGISTRAR_AUSENCIA:
            return True
        if ev.acao is Acao.CANCELAR and ev.ator.papel is Papel.PROFISSIONAL:
            return True
    cancel = contexto.cancelamentos.do_pedido(pedido.id)
    return cancel is not None and cancel.tipo == "cancelamento_profissional"


@router.post(
    "/{pedido_id}/substituir",
    response_model=PedidoOut,
    status_code=201,
    summary="Criar pedido de substituição após falta ou cancelamento do profissional (Termos 7.7)",
    dependencies=[Depends(exigir_maioridade)],
)
def substituir_pedido(
    pedido_id: str,
    request: Request,
    usuario: Usuario = Depends(exigir_papel(PapelUsuario.CLIENTE, PapelUsuario.PROFISSIONAL)),
    contexto: Contexto = Depends(obter_contexto),
) -> PedidoOut:
    travar = getattr(contexto.pedidos, "travar", None)
    with _TRAVA_SUBSTITUICAO if travar is None else contextlib.nullcontext():
        with contexto.transacao():
            original = contexto.pedidos.obter(pedido_id)
            if original is None:
                raise HTTPException(404, "Pedido não encontrado.")
            if travar is not None:
                travar(original.id)
            original = contexto.pedidos.obter(pedido_id)
            if original is None:
                raise HTTPException(404, "Pedido não encontrado.")
            if original.cliente_id != usuario.id:
                raise HTTPException(403, "Só o cliente dono do pedido pode solicitar substituição.")
            if not _cancelado_por_profissional(contexto, original):
                raise HTTPException(
                    409,
                    "Só é possível substituir um pedido cancelado pelo profissional ou por "
                    "ausência dele.",
                )
            if contexto.pedidos.ja_substituido(original.id):
                raise HTTPException(409, "Este pedido já possui um pedido de substituição.")
            dados_orig = contexto.pedidos.dados_do_pedido(original.id)
            dados_copia = (
                replace(dados_orig, profissional_convidado_id=None)
                if dados_orig is not None
                else None
            )
            if dados_copia is not None:
                try:  # item ou serviço desativado desde o pedido original não é copiado
                    dados_copia = _com_itens(dados_copia, request)
                except HTTPException as erro:
                    if erro.status_code != 422:
                        raise
                    raise HTTPException(
                        422,
                        "Um item deste pedido não está mais disponível. Abra um pedido novo.",
                    ) from None
                modulo = getattr(request.app.state, "modulo_profissional", None)
                ativas = modulo.catalogo.categorias_ativas() if modulo else None
                if ativas is not None and dados_copia.categoria_id not in ativas:
                    raise HTTPException(
                        422,
                        "O serviço deste pedido não está mais disponível. Abra um pedido novo.",
                    )
            remoto_copia = bool(dados_copia is not None and dados_copia.modalidade == "remoto")
            if remoto_copia and remoto_ligado():
                _exigir_modalidade_e_endereco(dados_copia, contexto, request)
                dados_copia = replace(
                    dados_copia, endereco=None, local_aprox_lat=None, local_aprox_lng=None
                )
            novo = replace(
                estados.abrir_pedido(
                    uuid.uuid4().hex, Ator(Papel.CLIENTE, usuario.id), contexto.agora()
                ),
                substitui_pedido_id=original.id,
                remoto=remoto_copia,
                remoto_fluxo_novo=remoto_copia and remoto_ligado(),
            )
            gravado = contexto.pedidos.salvar(novo, None, dados_copia)
    if dados_copia is not None and dados_copia.urgente:
        avisar_pedido_urgente(
            request,
            contexto,
            pedido_id=gravado.id,
            categoria_id=dados_copia.categoria_id,
            cliente_id=usuario.id,
            titulo_pedido=dados_copia.titulo,
        )
    elif dados_copia is not None:
        avisar_pedido_novo(
            request,
            contexto,
            pedido_id=gravado.id,
            categoria_id=dados_copia.categoria_id,
            cidade_id=dados_copia.cidade_id,
            bairro=dados_copia.bairro,
            cliente_id=usuario.id,
            remoto=dados_copia.modalidade == "remoto",
        )
    return pedido_out(gravado, usuario)
