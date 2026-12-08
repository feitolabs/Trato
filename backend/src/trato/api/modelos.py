"""Corpos de entrada e saída da API. Dinheiro sempre em centavos inteiros."""

from __future__ import annotations

from datetime import date, datetime
from typing import Any, Literal

from pydantic import AwareDatetime, BaseModel, ConfigDict, Field

from trato.api.localizacao import na_grade
from trato.api.repositorios import DadosPedido, EnderecoPedido, RespostaPedido
from trato.pedidos.estados import (
    Foto,
    Janela,
    Localizacao,
    MotivoDisputa,
    ProvaAceite,
    ProvaAgenda,
    ProvaCancelamento,
    ProvaCheckIn,
    ProvaCheckOut,
    ProvaClienteAusente,
)
from trato.seguranca.config import obter_config_seguranca
from trato.seguranca.texto_livre import limpar_texto


class _Entrada(BaseModel):
    model_config = ConfigDict(extra="forbid")


# --- Provas (entrada) -----------------------------------------------------------------


class FotoIn(_Entrada):
    arquivo_id: str
    tirada_em: AwareDatetime

    def para_regra(self) -> Foto:
        return Foto(self.arquivo_id, self.tirada_em)


class LocalizacaoIn(_Entrada):
    latitude: float
    longitude: float


class JanelaIn(_Entrada):
    inicio: AwareDatetime
    fim: AwareDatetime


class RespostaIn(_Entrada):
    pergunta_id: str
    resposta: Any


class EnderecoIn(_Entrada):
    logradouro: str = Field(min_length=1)
    numero: str | None = None
    complemento: str | None = None
    bairro: str | None = None
    cep: str | None = None
    referencia: str | None = None
    lat: float | None = Field(default=None, ge=-90, le=90)
    lng: float | None = Field(default=None, ge=-180, le=180)


class AbrirPedidoIn(_Entrada):
    """O que o cliente descreve. Com repositório em memória o corpo é opcional."""

    categoria_id: str
    cidade_id: str
    titulo: str = Field(min_length=1)
    descricao: str = Field(min_length=1)
    bairro: str | None = None
    local_aprox_lat: float | None = Field(default=None, ge=-90, le=90)
    local_aprox_lng: float | None = Field(default=None, ge=-180, le=180)
    prazo_desejado: date | None = None
    faixa_preco_min_centavos: int | None = Field(default=None, ge=0)
    faixa_preco_max_centavos: int | None = Field(default=None, ge=0)
    urgente: bool = False
    respostas: list[RespostaIn] = Field(default_factory=list)
    item_ids: list[str] = Field(
        default_factory=list,
        max_length=50,
        description="Opcional: itens do serviço (`GET /v1/catalogo`).",
    )
    endereco: EnderecoIn | None = None
    modalidade: Literal["presencial", "remoto"] = Field(
        default="presencial",
        description="Use `presencial`. `remoto` é recusado em pedido novo (Termos 3.7); só "
        "pedidos antigos o trazem. Presencial exige endereço completo "
        "(rua, número, bairro e CEP).",
    )
    profissional_convidado_id: str | None = Field(
        default=None,
        description="Opcional: id do profissional a quem o cliente direciona o pedido.",
    )

    def para_dados(self) -> DadosPedido:
        remoto = self.modalidade == "remoto"
        return DadosPedido(
            categoria_id=self.categoria_id,
            cidade_id=self.cidade_id,
            titulo=self.titulo,
            descricao=self.descricao,
            bairro=self.bairro,
            # MAP-1: o servidor guarda só a grade de ~500 m; remoto nunca tem ponto
            local_aprox_lat=None if remoto else na_grade(self.local_aprox_lat),
            local_aprox_lng=None if remoto else na_grade(self.local_aprox_lng),
            prazo_desejado=self.prazo_desejado,
            faixa_preco_min_centavos=self.faixa_preco_min_centavos,
            faixa_preco_max_centavos=self.faixa_preco_max_centavos,
            urgente=self.urgente,
            respostas=tuple(RespostaPedido(r.pergunta_id, r.resposta) for r in self.respostas),
            itens=tuple((i, "") for i in dict.fromkeys(self.item_ids)),
            endereco=EnderecoPedido(**self.endereco.model_dump()) if self.endereco else None,
            modalidade=self.modalidade,
            profissional_convidado_id=(
                self.profissional_convidado_id.strip()
                if self.profissional_convidado_id and self.profissional_convidado_id.strip()
                else None
            ),
        )


class EditarPedidoIn(_Entrada):
    """Campos que o cliente pode trocar enquanto o pedido aguarda orçamentos (todos opcionais).
    Para limpar a faixa de preço, mande `0`. Endereço vem inteiro (substitui o anterior)."""

    descricao: str | None = Field(default=None, min_length=1)
    faixa_preco_min_centavos: int | None = Field(default=None, ge=0)
    faixa_preco_max_centavos: int | None = Field(default=None, ge=0)
    prazo_desejado: date | None = None
    urgente: bool | None = None
    endereco: EnderecoIn | None = None


class RespostaPedidoOut(BaseModel):
    pergunta: str
    resposta: Any


class ItemPedidoOut(BaseModel):
    id: str
    nome: str


class DadosPedidoOut(BaseModel):
    titulo: str
    descricao: str
    bairro: str | None = None
    prazo_desejado: date | None = None
    faixa_preco_min_centavos: int | None = None
    faixa_preco_max_centavos: int | None = None
    urgente: bool = False
    endereco: EnderecoIn | None = None
    modalidade: str = "presencial"
    respostas: list[RespostaPedidoOut] = Field(
        default_factory=list, description="Respostas às perguntas da categoria."
    )
    itens: list[ItemPedidoOut] = Field(
        default_factory=list, description="Itens escolhidos; vazio em pedido antigo."
    )
    exige_registro: bool = Field(
        default=False,
        description="O serviço ou um item pode exigir registro profissional (mostre o aviso).",
    )
    fotos_urls: list[str] = Field(
        default_factory=list, description="URLs assinadas curtas das fotos do pedido."
    )
    profissional_convidado_id: str | None = Field(
        default=None, description="Profissional convidado diretamente na abertura, se houver."
    )


class AceitarOrcamentoIn(_Entrada):
    orcamento_id: str

    def para_regra(self, profissional_id: str) -> ProvaAceite:
        return ProvaAceite(self.orcamento_id, profissional_id)


class ConfirmarAgendaIn(_Entrada):
    janela: JanelaIn

    def para_regra(self) -> ProvaAgenda:
        return ProvaAgenda(Janela(self.janela.inicio, self.janela.fim))


class CheckInIn(_Entrada):
    # Foto e localização: obrigatórias no presencial (a regra confere), dispensadas no remoto.
    foto: FotoIn | None = None
    localizacao: LocalizacaoIn | None = None
    codigo_inicio: str = ""
    # Mantidos só para o app antigo receber um 422 claro (Termos 5.5), e não "campo extra".
    sem_codigo: bool = Field(False, description="Retirado: `true` é recusado com 422.")
    justificativa: str | None = Field(None, max_length=500, description="Sem uso no check-in.")

    def para_regra(self) -> ProvaCheckIn:
        return ProvaCheckIn(
            foto=self.foto.para_regra() if self.foto else None,
            localizacao=Localizacao(self.localizacao.latitude, self.localizacao.longitude)
            if self.localizacao
            else None,
            codigo_inicio=self.codigo_inicio,
            sem_codigo=self.sem_codigo,
            justificativa=self.justificativa.strip()
            if self.justificativa and self.justificativa.strip()
            else None,
        )


class ClienteAusenteIn(_Entrada):
    foto: FotoIn | None = None
    localizacao: LocalizacaoIn | None = None
    observacao: str | None = Field(None, max_length=400)

    def para_regra(self) -> ProvaClienteAusente:
        return ProvaClienteAusente(
            foto=self.foto.para_regra() if self.foto else None,
            localizacao=Localizacao(self.localizacao.latitude, self.localizacao.longitude)
            if self.localizacao
            else None,
            observacao=self.observacao.strip()
            if self.observacao and self.observacao.strip()
            else None,
        )


class CheckOutIn(_Entrada):
    foto_final: FotoIn | None = None
    localizacao: LocalizacaoIn | None = None
    codigo_conclusao: str = ""
    sem_codigo: bool = False
    justificativa: str | None = Field(None, max_length=500)
    anexos: list[str] = Field(default_factory=list, max_length=10)
    registro_entrega: str | None = Field(None, max_length=2000)

    def para_regra(self) -> ProvaCheckOut:
        return ProvaCheckOut(
            foto_final=self.foto_final.para_regra() if self.foto_final else None,
            localizacao=Localizacao(self.localizacao.latitude, self.localizacao.longitude)
            if self.localizacao
            else None,
            codigo_conclusao=self.codigo_conclusao,
            sem_codigo=self.sem_codigo,
            justificativa=self.justificativa.strip()
            if self.justificativa and self.justificativa.strip()
            else None,
            anexos=tuple(a.strip() for a in self.anexos if a and a.strip()),
            registro_entrega=(
                limpar_texto(
                    self.registro_entrega, "registro_entrega", 2000, obter_config_seguranca()
                )
                or None
            )
            if self.registro_entrega and self.registro_entrega.strip()
            else None,
        )


class CancelarIn(_Entrada):
    motivo: str

    def para_regra(self) -> ProvaCancelamento:
        return ProvaCancelamento(self.motivo)


class AcaoPedidoIn(_Entrada):
    """Corpo de `POST /v1/pedidos/{id}/acoes/{acao}`. O formato de `prova` depende da ação."""

    prova: dict[str, Any] | None = Field(
        default=None,
        description=(
            "aceitar_orcamento: {orcamento_id}. confirmar_agenda: {janela:{inicio,fim}}. "
            "fazer_check_in: {foto:{arquivo_id,tirada_em}, localizacao:{latitude,longitude}, "
            "codigo_inicio}. registrar_cliente_ausente: {foto, localizacao, observacao?}. "
            "fazer_check_out: {foto_final, codigo_conclusao}. "
            "offline_capturada_em (opcional, só check-in/out): quando o aparelho capturou a "
            "ação reenviada; é evidência, a hora oficial é a do servidor. "
            "cancelar: {motivo}. confirmar_conclusao e encerrar_disputa_por_acordo: sem prova."
        ),
    )


class AbrirDisputaIn(_Entrada):
    motivo: MotivoDisputa
    descricao: str
    fotos: list[FotoIn] = []
    resultado_esperado: Literal["retrabalho", "reembolso_parcial", "reembolso_total"] | None = (
        Field(None, description="8.4: o que o cliente espera. Não muda depois.")
    )


class RespostaDisputaIn(_Entrada):
    """O que o profissional diz ao responder: o relato, o que propõe e as provas (fotos)."""

    mensagem: str = Field(min_length=1, max_length=2000)
    solucao: Literal["retrabalho", "reembolso_parcial", "discordar"] | None = None
    reembolso_parcial_centavos: int | None = Field(None, gt=0)
    fotos: list[FotoIn] = Field(default_factory=list, max_length=10)


class AtenderRetrabalhoIn(_Entrada):
    etapa: Literal["aceitar", "iniciar", "resolver"]


class PedirRetrabalhoIn(_Entrada):
    descricao: str
    fotos: list[FotoIn] = []


# --- Saídas ---------------------------------------------------------------------------


class AnexoEntregaOut(BaseModel):
    id: str
    finalidade: str | None = None
    content_type: str | None = None
    tamanho_bytes: int | None = None
    url: str | None = Field(None, description="URL assinada e curta. Não guarde.")
    expira_em_segundos: int = 300


class EntregaRemotaOut(BaseModel):
    entregue_em: datetime
    registro_entrega: str | None = None
    anexos: list[AnexoEntregaOut] = Field(default_factory=list)


class JanelaOut(BaseModel):
    inicio: datetime
    fim: datetime


class PedidoOut(BaseModel):
    id: str
    estado: str
    estado_nome: str
    cliente_id: str
    profissional_id: str | None
    aberto_em: datetime
    janela: JanelaOut | None
    cliente_ausente_em: datetime | None = Field(
        None,
        description="Quando o profissional registrou chegada sem encontrar o cliente.",
    )
    concluido_em: datetime | None
    acoes_permitidas: list[str]
    pagamento_confirmado: bool = Field(
        False,
        description="Só vira true depois que o parceiro de pagamento confirma (webhook "
        "assinado). Enquanto for false, o app não pode dizer que está pago.",
    )
    codigo_inicio: str | None = Field(
        None, description="Só o cliente vê; ele informa ao profissional."
    )
    codigo_conclusao: str | None = Field(None, description="Só o cliente vê.")
    modalidade: str = Field("presencial", description="`presencial` ou `remoto`.")
    remoto_sem_codigo: bool = Field(
        False,
        description=(
            "Verdadeiro somente quando o servidor dispensa código no início/entrega "
            "(pedido remoto criado no fluxo novo com TRATO_REMOTO_LIGADO ativo). "
            "Pedidos remotos antigos e presenciais retornam false."
        ),
    )
    urgente: bool = False
    orcamentos_recebidos: int | None = Field(
        None,
        description="Só para o cliente, com o pedido aberto ou reservado: quantos orçamentos "
        "ele já tem. null nos demais casos.",
    )
    ja_avaliou: bool = Field(
        False, description="Quem pergunta já avaliou este serviço (lista e detalhe)."
    )
    categoria_nome: str | None = Field(
        None, description="Nome da categoria do pedido (do catálogo); null se não achar."
    )
    titulo: str | None = Field(None, description="O que o cliente pediu (ex.: Montagem de móveis).")
    cliente_nome: str | None = Field(
        None, description="Nome abreviado do cliente; só para o profissional do pedido."
    )
    profissional_nome: str | None = Field(
        None, description="Nome abreviado do profissional contratado; só para o cliente do pedido."
    )
    contratado_em: datetime | None = Field(
        None, description="Quando o cliente aceitou o orçamento (o contrato nasceu)."
    )
    check_out_sem_codigo: bool = Field(
        False,
        description=(
            "Verdadeiro quando o check-out foi feito sem código do cliente e exige confirmação "
            "explícita para liberar o pagamento."
        ),
    )
    substitui_pedido_id: str | None = Field(
        None,
        description=(
            "ID do pedido original substituído após falta ou cancelamento do profissional "
            "(Termos 7.7)."
        ),
    )
    entrega_remota: EntregaRemotaOut | None = Field(
        None,
        description=(
            "Registro da entrega remota (texto e anexos com URL assinada curta). "
            "Visível apenas às partes do pedido e à equipe."
        ),
    )


class EventoOut(BaseModel):
    acao: str
    de: str
    para: str
    ator_papel: str
    ator_id: str
    em: datetime


class ContaOut(BaseModel):
    tipo: str
    titular: str | None


class LancamentoOut(BaseModel):
    id: str
    pedido_id: str
    tipo: str
    valor_centavos: int
    data: datetime
    debito: ContaOut
    credito: ContaOut
    estorno_de: str | None


class ExtratoOut(BaseModel):
    itens: list[LancamentoOut]
    total: int
    limite: int
    deslocamento: int


class SaldoPedidoOut(BaseModel):
    pedido_id: str
    cliente_pagou_centavos: int
    retido_centavos: int
    a_liberar_centavos: int
    liberado_centavos: int
    liberacao_prevista_em: datetime | None = None  # quando o valor do pedido é liberado
    valor_contratado_centavos: int | None = None  # o orçamento aceito; não muda com reembolso
    reembolsado_centavos: int = 0  # o que já voltou ao cliente
    pago_centavos: int = 0  # tudo o que o cliente pagou, antes de qualquer reembolso
    # só com garantia retendo: em_analise | prazo_de_contestacao | contestacao_em_analise
    garantia_fase: str | None = None
    garantia_contestar_ate: datetime | None = None  # fim do prazo (8.7), só nessa fase
    # relato_de_garantia | em_analise (rótulo neutro). Para o cliente: só relato_de_garantia
    liberacao_retida_por: str | None = None


class LiberacaoPrevistaOut(BaseModel):
    pedido_id: str
    valor_centavos: int
    liberacao_prevista_em: datetime | None = None
    retido_por: str | None = None  # relato_de_garantia | em_analise
    garantia_fase: str | None = None  # ver `SaldoPedidoOut`
    garantia_contestar_ate: datetime | None = None


class SaldoProfissionalOut(BaseModel):
    a_liberar_centavos: int
    liberado_centavos: int
    retido_centavos: int = 0  # pago pelo cliente e retido, de pedidos ainda não liberados
    # Só leitura: quando cada valor "a liberar" passa a liberado (null se o prazo não existe).
    proxima_liberacao_em: datetime | None = None
    liberacoes_previstas: list[LiberacaoPrevistaOut] = Field(default_factory=list)
    a_liberar_retido_centavos: int = 0  # parte do "a liberar" parada (ver `retido_por`)


class AceitarPropostaIn(_Entrada):
    """A proposta que o cliente está vendo: tem de bater com a atual."""

    solucao: str = Field(min_length=1, max_length=40)
    reembolso_centavos: int = Field(ge=0, strict=True)


class PropostaDisputaOut(BaseModel):
    solucao: str = Field(description="reembolso_parcial")
    reembolso_centavos: int = Field(description="Valor a devolver ao cliente.")
    respondida_em: datetime


class AcordoDisputaOut(BaseModel):
    solucao: str = Field(description="reembolso_parcial | liberar_tudo")
    reembolso_centavos: int = Field(
        description="Valor acordado para devolver; a devolução depende do provedor."
    )
    liberado_centavos: int = Field(
        description="Parte do profissional; sai pela liberação normal, com as travas."
    )


class DisputaOut(BaseModel):
    pedido_id: str
    estado: str
    motivo: str
    valor_congelado_centavos: int
    aberta_em: datetime
    resposta_ate: datetime
    decisao_ate: datetime
    respondida_em: datetime | None
    sem_resposta: bool
    resultado_esperado: str | None = Field(
        None, description="8.4: o que o cliente pediu ao abrir; null se não informou."
    )
    descricao: str | None = Field(
        None, description="O relato do cliente ao abrir (só em `GET .../disputa`)."
    )
    proposta: PropostaDisputaOut | None = None
    acordo: AcordoDisputaOut | None = None
    entrega_remota: EntregaRemotaOut | None = None


class RetrabalhoOut(BaseModel):
    pedido_id: str
    estado: str
    aberto_em: datetime
    atender_ate: datetime
    descricao: str
    atendido_em: datetime | None = None


class WebhookOut(BaseModel):
    recebido: bool
    duplicado: bool
    tratado: bool
