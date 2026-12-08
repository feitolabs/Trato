"""Rotas que o app pede: orçamentos do pedido, valores do pagamento, mensagens, notificações,
perfil, pedidos abertos, resumo de orçamento, verificação do profissional e avaliação.

Nenhuma regra de dinheiro mora aqui: o app só
pede e mostra. Dados pessoais (documento, telefone, e-mail, endereço exato) nunca saem daqui.
"""

from __future__ import annotations

import hashlib
import logging
from collections.abc import Sequence
from datetime import date, datetime, timedelta
from decimal import Decimal, InvalidOperation
from typing import Annotated, Any, Literal

from fastapi import APIRouter, Depends, HTTPException, Query, Request, Response, status
from pydantic import (
    BaseModel,
    ConfigDict,
    Field,
    StrictBool,
    StrictInt,
    field_validator,
    model_validator,
)

from trato.api.admin.papeis import Permissao
from trato.api.auth import PapelUsuario, Usuario
from trato.api.avisos import (
    avisar_evento,
    avisar_mensagem_nova,
    avisar_orcamento_recebido,
    servicos_de_notificacao,
)
from trato.api.cautela import exigir_contato_livre
from trato.api.contexto import (
    Contexto,
    exigir_papel,
    obter_contexto,
    usuario_atual,
    usuario_para_reativacao,
)
from trato.api.elogios import validar_etiquetas_elogio
from trato.api.exclusividades import profissional_exclusivo
from trato.api.indisponibilidade import APP, prazo_vigente
from trato.api.maioridade import exigir_maioridade
from trato.api.moedas import (
    CARTEIRA_PROFISSIONAL,
    TIPO_BONUS_PROFISSIONAL,
    bonus_avaliacao_disponivel,
    calcular_uso_moedas,
    conceder_bonus_avaliacao,
    conceder_bonus_profissional,
    disponibilidade_desconto,
    resumo_pendentes,
    saldo_profissional,
    vencimento_de_credito_novo,
)
from trato.api.moedas_saldo import creditos_validos
from trato.api.repositorios import PRAZO_AVALIACAO_PADRAO_DIAS, EtapaProposta, ItemOrcamento
from trato.api.repositorios_app import (
    NIVEIS_VERIFICACAO,
    TIPOS_DOCUMENTO,
    Avaliacao,
    DocumentoVerificacao,
)
from trato.api.rotas_profissional_cadastro import AvaliacaoRecebidaOut
from trato.api.selo import exigir_selo_para_orcar
from trato.api.servicos import (
    carregar_pedido,
    eh_participante,
    garantia_minima_do_pedido,
    nome_abreviado,
    nomes_de_categorias,
)
from trato.api.validade import validade_vigente, venceu
from trato.api.visibilidade import pedido_visivel_ao_profissional
from trato.config import obter_config
from trato.financeiro import periodo
from trato.notificacoes.eventos import Evento
from trato.pagamentos.cupons import validar_e_calcular_cupom
from trato.pagamentos.custo import ConfigCustoPagamento, MeioPagamento, calcular_custo_stripe
from trato.pedidos.estados import Estado, Pedido
from trato.persistencia.erros import Duplicado, RegraDoBanco
from trato.profissional.config import ORDEM_NIVEIS, obter_config_profissional
from trato.profissional.nota import minimo_de_avaliacoes, nota_visivel
from trato.profissional.repositorio import slugs
from trato.seguranca.config import obter_config_seguranca
from trato.seguranca.texto_livre import limpar_texto
from trato.uploads.armazenamento import ArquivoNaoEncontrado

router = APIRouter(prefix="/v1", tags=["app"])
log = logging.getLogger("trato.api")

TETO_ORCAMENTO_CENTAVOS = 50_000_000  # R$ 500.000,00


class _Entrada(BaseModel):
    model_config = ConfigDict(extra="forbid")


# --- Saídas -----------------------------------------------------------------------------


class OrcamentoOut(BaseModel):
    id: str
    profissional_id: str
    profissional_nome: str | None
    versao: int
    valor_centavos: int
    prazo_execucao_dias: int | None
    garantia_dias: int | None
    observacoes: str | None
    enviado_em: datetime | None
    aceito: bool
    profissional_nivel_verificacao: str | None = Field(
        None, description="Selo do profissional (basico, verificado, verificado_plus)."
    )
    profissional_nota: float | None = None
    profissional_avaliacoes_total: int = 0
    nota_minimo_avaliacoes: int = Field(1, description="Abaixo disto a nota vem null (12.3).")
    profissional_servicos_concluidos: int | None = None


class ItemOrcamentoIn(BaseModel):
    tipo: Literal["deslocamento", "horas", "material", "outro"] = Field(
        description="Os mesmos valores aceitos pelo banco (`orcamento_itens_tipo_check`)."
    )
    descricao: str = Field(min_length=1, max_length=200)
    quantidade: Decimal = Field(gt=0, description="Ex.: 1, 2.5")
    valor_unitario_centavos: int = Field(
        ge=0, le=TETO_ORCAMENTO_CENTAVOS, description="Em centavos"
    )


class EtapaPropostaIn(BaseModel):
    descricao: str = Field(min_length=1, max_length=200)
    valor_centavos: int = Field(gt=0)


class CriarOrcamentoIn(BaseModel):
    itens: list[ItemOrcamentoIn] = Field(min_length=1)
    # Termos 5.2: valor (itens), prazo, validade e garantia são obrigatórios no envio. O que
    # está incluído são os itens; o que não está incluído vai em `fora_do_escopo`.
    prazo_execucao_dias: int = Field(ge=1, le=365, description="Prazo de execução, em dias.")
    validade_ate: datetime = Field(description="Até quando o orçamento vale (data futura).")
    garantia_dias: int = Field(
        ge=0, le=730, description="Garantia oferecida, em dias (respeita a mínima do serviço)."
    )
    fora_do_escopo: str = Field(
        min_length=2,
        max_length=1000,
        description='Obrigatório (5.2): o que NÃO está incluído ("não incluído").',
    )
    sinal_material_centavos: int | None = Field(default=None, ge=0)
    observacoes: str | None = Field(default=None, max_length=1000)
    etapas: list[EtapaPropostaIn] = Field(default_factory=list)


class CriarOrcamentoOut(BaseModel):
    id: str
    pedido_id: str
    profissional_id: str
    versao: int
    status: str
    valor_total_centavos: int
    enviado_em: datetime | None = None


class OpcaoParcelamentoOut(BaseModel):
    parcelas: int
    custo_centavos: int = Field(description="Custo do provedor repassado ao cliente.")
    total_centavos: int = Field(description="Serviço + custo, em centavos.")
    valor_parcela_centavos: int = Field(
        description="Valor de todas as parcelas menos a última (use `valores_parcelas_centavos`)."
    )
    valores_parcelas_centavos: list[int] = Field(
        description="Uma por parcela, na ordem; a soma é `total_centavos`."
    )
    ultima_parcela_centavos: int
    custo_total_bps: int = Field(
        description="Custo do provedor em pontos-base (100 = 1%) sobre o valor à vista, cobrado "
        "UMA vez no total. NÃO é taxa de juros ao mês (use `juros_mensal_bps`)."
    )
    diferenca_a_vista_centavos: int = Field(description="Quanto custa a mais que à vista (6.4).")
    sem_juros: bool = Field(description="true: esta opção não tem custo nenhum.")
    juros_mensal_bps: int = Field(
        ge=0,
        description="Taxa de juros efetiva ao mês aplicada (6.4), em centésimos de ponto "
        "percentual: 199 = 1,99% a.m. 0 quando `sem_juros`. Calculada pelas parcelas cobradas.",
    )


class PagamentoValoresOut(BaseModel):
    pedido_id: str
    estado: str
    valor_centavos: int | None = Field(
        None, description="Valor do SERVIÇO (o orçamento), em centavos."
    )
    total_a_pagar_centavos: int | None = Field(
        None,
        description="Pix e cartão à vista: o serviço. O Trato absorve o custo do provedor.",
    )
    opcoes_parcelamento: list[OpcaoParcelamentoOut] = Field(
        default_factory=list,
        description="Cartão parcelado: total por número de parcelas (custo do provedor repassado). "
        "Vazia = parcelado desligado.",
    )
    pago_centavos: int = Field(description="O que o ledger mostra como pago (webhook assinado).")
    pagamento_confirmado: bool
    validade_ate: datetime | None = Field(
        None,
        description="Validade do orçamento aceito (Termos 5.2): depois dela não há cobrança. "
        "Null: sem validade ou sem contrato.",
    )
    pix_disponivel: bool | None = Field(
        None,
        description="O Pix pode ser oferecido agora (config `TRATO_PIX_HABILITADO`; padrão false). "
        "O app esconde o Pix quando não for true.",
    )
    meios_disponiveis: list[str]
    cobranca_pendente_id: str | None = None
    desconto_centavos: int = 0
    cupom_codigo: str | None = None
    moedas_usadas: int = Field(0, description="Moedas que serão usadas (já no desconto).")
    moedas_saldo: int = Field(0, description="Saldo de moedas do cliente.")
    moedas_desconto_centavos: int = Field(0, description="Parte do desconto que vem das moedas.")
    desconto_cupom_centavos: int = Field(
        0,
        ge=0,
        description="Parte do desconto que vem do cupom (desconto_centavos = cupom + moedas).",
    )
    desconto_disponivel: bool = Field(
        True, description="Se o desconto de moedas pode ser dado (orçamento e teto do cliente)."
    )
    desconto_indisponivel_motivo: str | None = Field(
        None,
        description="`orcamento_esgotado`, `limite_diario` ou `teto_cliente` quando indisponível.",
    )
    desconto_volta_em: date | None = Field(
        None,
        description="Quando o desconto volta (Brasília): `limite_diario` amanhã; "
        "`orcamento_esgotado` e `teto_cliente` dia 1º do próximo mês; disponível: null.",
    )
    desconto_possivel_centavos: int = Field(
        0,
        description="Quanto de desconto de moedas SERIA aplicado neste pedido se o cliente "
        "ligasse o interruptor agora (saldo, % máximo, tetos e orçamento; nada é reservado).",
    )


class MensagemOut(BaseModel):
    id: int
    autor_id: str
    minha: bool
    texto: str
    mascarada: bool
    enviada_em: datetime
    lida_em: datetime | None
    entregue_em: datetime | None = Field(
        None, description="Quando chegou ao aparelho de quem recebeu (a leitura também conta)."
    )


class NotificacaoOut(BaseModel):
    id: str
    tipo: str
    titulo: str
    corpo: str | None
    dados: dict
    criada_em: datetime
    lida: bool


class PerfilOut(BaseModel):
    avaliacoes_total: int = Field(0, description="Avaliações publicadas recebidas (12.3).")
    nota_minimo_avaliacoes: int = Field(
        1, description="Abaixo disto a nota vem null (mostre 'novo no Trato')."
    )
    id: str
    nome: str | None
    papel: str
    status: str
    nivel_verificacao: str | None
    nota_publica: float | None
    servicos_concluidos: int | None
    papeis: list[str] = Field(default_factory=list)
    tem_perfil_profissional: bool = False
    status_verificacao: str | None = Field(
        None, description="Verificação mais recente: enviada, em_analise, aprovada ou recusada."
    )
    disponivel_agora: bool = False
    cpf_cadastrado: bool = False
    exclusao_agendada_em: datetime | None = None


class PedidoAbertoOut(BaseModel):
    id: str
    titulo: str
    descricao: str
    bairro: str | None
    categoria_id: str | None
    faixa_preco_min_centavos: int | None
    faixa_preco_max_centavos: int | None
    urgente: bool
    prazo_desejado: date | None
    aberto_em: datetime
    local_aprox_lat: float | None = None
    local_aprox_lng: float | None = None
    distancia_km: float | None = Field(
        default=None,
        description="Distância em linha reta até o ponto aproximado do pedido. Só vem quando o "
        "profissional manda `lat` e `lng`.",
    )
    cliente_id: str | None = Field(
        default=None, description="Quem pediu, para o app buscar a foto de perfil."
    )
    cliente_nome: str | None = Field(
        default=None, description="Primeiro nome e inicial do sobrenome (nunca dado de contato)."
    )
    modalidade: str = Field("presencial", description="`presencial` ou `remoto`.")
    categoria_nome: str | None = Field(
        None, description="Nome da categoria do pedido (catálogo vivo); null se não achar."
    )
    ja_avaliou: bool = Field(
        False, description="Sempre false: pedido aberto ainda não tem serviço para avaliar."
    )
    convidado: bool = Field(
        default=False, description="Verdadeiro quando o cliente direcionou este pedido a você."
    )


class ResumoOrcamentoOut(BaseModel):
    valor_centavos: int = Field(
        description="O valor do orçamento (serviço). O cliente paga e o profissional recebe isso: "
        "o Trato não cobra taxa."
    )
    custo_provedor_estimado_centavos: int = Field(
        description="ESTIMATIVA do custo do meio de pagamento (o maior entre Pix e cartão). "
        "Pix e cartão à vista: o Trato absorve. Não reduz o que o profissional recebe."
    )
    custo_provedor_estimativa: bool = True


class VerificacaoOut(BaseModel):
    id: str
    nivel_solicitado: str
    status: str
    enviada_em: datetime
    documentos: list[str] = Field(description="Só os tipos enviados; os arquivos ficam privados.")
    status_app: str = Field(
        description="O que o app mostra: em_analise, aprovado ou pendente (com `motivo`)."
    )
    motivo: str | None = Field(None, description="Por que ficou pendente, quando recusada.")
    finalidade: str = Field(description="Para que os documentos são usados (consentimento LGPD).")
    retencao_dias: int = Field(description="Quanto tempo os documentos ficam guardados.")


class AvaliacaoOut(BaseModel):
    id: str | None = None
    pedido_id: str
    direcao: str
    nota_geral: int
    nota_decimal: float | None = None
    criterios: dict[str, int] | None = None
    comentario: str | None
    resposta: str | None = None
    etiquetas: list[str]
    criada_em: datetime
    moedas_ganhas: int = Field(0, description="Moedas de bônus por esta avaliação (0 se nenhuma).")
    bonus_validade_dias: int | None = Field(
        None, description="13.3: validade, em dias a partir do crédito, do bônus ganho."
    )


class ResponderAvaliacaoIn(_Entrada):
    resposta: str = Field(min_length=1, max_length=1000)


class AvaliacaoDadosOut(BaseModel):
    pedido_id: str
    bonus_validade_dias: int | None = Field(
        None,
        description="Termos 13.3: validade, em dias a partir do crédito, do bônus anunciado. "
        "Null: sem bônus.",
    )
    ja_avaliou: bool = Field(description="Esta pessoa já avaliou este serviço.")
    bonus_disponivel: bool = Field(
        description="Avaliar agora rende Tratinhos de bônus (teto do mês, limite por profissional "
        "e valor mínimo já considerados). O app só promete o bônus se for verdadeiro."
    )
    bonus_moedas: int = Field(0, description="Quantas moedas o bônus daria agora (0 se nenhuma).")
    avaliar_ate: datetime | None = Field(
        None, description="Último instante para avaliar (Termos 12.1); null sem data de conclusão."
    )
    prazo_encerrado: bool = Field(False, description="O prazo para avaliar já terminou.")


class MoedaLancamentoOut(BaseModel):
    tipo: str
    quantidade: int
    criada_em: datetime
    expira_em: datetime | None


class CreditoMoedaOut(BaseModel):
    moedas: int = Field(description="Tratinhos que ainda restam deste crédito.")
    expira_em: datetime | None = None


class MoedasOut(BaseModel):
    creditos: list[CreditoMoedaOut] = Field(
        default_factory=list,
        description="Carteira do cliente por validade (13.4), na ordem em que serão usados.",
    )
    creditos_profissional: list[CreditoMoedaOut] = Field(
        default_factory=list,
        description="O mesmo para a carteira do PROFISSIONAL (13.3 e 13.4).",
    )
    saldo: int = Field(description="Tratinhos da carteira do CLIENTE (a do desconto).")
    saldo_profissional: int = Field(
        0, description="Tratinhos da carteira do PROFISSIONAL (nunca viram desconto)."
    )
    moedas_pendentes_profissional: int = Field(
        0, description="Bônus do profissional ainda aguardando a liberação (não é saldo)."
    )
    valor_moeda_centavos: int | None = Field(
        None,
        description="Quanto vale 1 Tratinho em centavos (carteira do cliente). Null para o "
        "profissional: a moeda dele nunca vira desconto.",
    )
    proxima_liberacao_profissional: date | None = Field(
        None, description="Data (Brasília) do próximo bônus pendente do PROFISSIONAL."
    )
    extrato: list[MoedaLancamentoOut]
    desconto_disponivel: bool = True
    desconto_indisponivel_motivo: str | None = Field(
        None, description="`orcamento_esgotado`, `limite_diario` ou `teto_cliente`."
    )
    desconto_volta_em: date | None = Field(
        None, description="Quando o desconto volta (Brasília); null se disponível."
    )
    moedas_pendentes: int = Field(
        0, description="Bônus de avaliação ainda aguardando a liberação (não é saldo)."
    )
    proxima_liberacao: date | None = Field(
        None, description="Data (Brasília) da próxima liberação de bônus pendente."
    )
    saldo_vence_em: datetime | None = Field(
        None, description="Quando vence o próximo lote de Tratinhos do cliente (null: sem saldo)."
    )
    teto_desconto_mes_centavos: int | None = Field(
        None, description="Teto mensal de desconto por cliente, em centavos (da configuração)."
    )
    desconto_usado_mes_centavos: int | None = Field(
        None, description="Desconto já usado pelo cliente no mês, em centavos (null: sem dado)."
    )


# --- Entradas ---------------------------------------------------------------------------


class EnviarMensagemIn(_Entrada):
    texto: str = Field(min_length=1, max_length=2000)

    @field_validator("texto")
    @classmethod
    def _texto_nao_so_espacos(cls, v: str) -> str:
        if not v.strip():
            raise ValueError("A mensagem não pode ser só espaços.")
        return v


class ResumoOrcamentoIn(_Entrada):
    valor_centavos: StrictInt = Field(
        gt=0, le=TETO_ORCAMENTO_CENTAVOS, description="Total do orçamento, em centavos."
    )


class DocumentoIn(_Entrada):
    tipo: str
    upload_id: str | None = Field(
        None,
        max_length=64,
        description="Id de um envio CONCLUÍDO em `/v1/uploads` (destino `verificacao`).",
    )
    storage_path: str | None = Field(
        None,
        min_length=3,
        max_length=300,
        description="Só sem o serviço de upload ligado: caminho no bucket privado, não uma URL.",
    )


class VerificacaoIn(_Entrada):
    nivel_solicitado: str = "verificado"
    consentimento_lgpd: StrictBool
    documentos: list[DocumentoIn] = Field(min_length=1, max_length=12)


CRITERIOS_AVALIACAO = frozenset(
    {"pontualidade", "qualidade", "limpeza", "comunicacao", "preco_justo"}
)


class AvaliarIn(_Entrada):
    nota_geral: StrictInt = Field(ge=1, le=5)
    nota_decimal: float | None = Field(
        None,
        description=(
            "Média opcional dos critérios (1.00 a 5.00, máx. 2 casas e a até 0,5 de nota_geral)."
        ),
    )
    criterios: dict[str, int] | None = Field(
        None,
        description=(
            "Notas opcionais de 1 a 5 por critério "
            "(pontualidade, qualidade, limpeza, comunicacao, preco_justo)."
        ),
    )
    # Tamanhos finais vêm da configuração (`TRATO_SEG_COMENTARIO_MAX_CHARS` etc.); estes tetos
    # só protegem a validação contra corpo absurdo.
    comentario: str | None = Field(None, max_length=20_000)
    etiquetas: list[str] = Field(default_factory=list, max_length=200)

    @field_validator("criterios", mode="before")
    @classmethod
    def _validar_criterios(cls, v: Any) -> dict[str, int] | None:
        if v is None:
            return None
        if not isinstance(v, dict):
            raise ValueError("criterios deve ser um objeto com notas inteiras de 1 a 5.")
        limpo: dict[str, int] = {}
        for chave, nota in v.items():
            if not isinstance(chave, str) or chave not in CRITERIOS_AVALIACAO:
                raise ValueError(f"Critério desconhecido: {chave!r}.")
            if isinstance(nota, bool) or not isinstance(nota, int) or not (1 <= nota <= 5):
                raise ValueError(f"Nota do critério '{chave}' deve ser um inteiro de 1 a 5.")
            limpo[chave] = nota
        return limpo or None

    @field_validator("nota_decimal", mode="before")
    @classmethod
    def _validar_nota_decimal(cls, v: Any) -> float | None:
        if v is None:
            return None
        if isinstance(v, bool) or not isinstance(v, (int, float, Decimal)):
            raise ValueError("nota_decimal deve ser um número entre 1.00 e 5.00.")
        try:
            dec = Decimal(str(v))
        except InvalidOperation as err:
            raise ValueError("nota_decimal inválida.") from err
        if not dec.is_finite():
            raise ValueError("nota_decimal deve ser um número finito.")
        if dec < Decimal("1") or dec > Decimal("5"):
            raise ValueError("nota_decimal deve ficar entre 1.00 e 5.00.")
        if dec != dec.quantize(Decimal("0.01")):
            raise ValueError("nota_decimal aceita no máximo 2 casas decimais.")
        return float(dec)

    @model_validator(mode="after")
    def _coerencia_nota_decimal(self) -> AvaliarIn:
        if self.criterios:
            media = round(sum(self.criterios.values()) / len(self.criterios), 2)
            self.nota_decimal = media
            self.nota_geral = max(1, min(5, int(media + 0.5)))
            return self
        if self.nota_decimal is not None:
            diff = abs(Decimal(str(self.nota_decimal)) - Decimal(self.nota_geral))
            if diff > Decimal("0.5"):
                raise ValueError(
                    "nota_decimal deve estar a no máximo 0,5 de distância de nota_geral."
                )
        return self


# --- Acesso -----------------------------------------------------------------------------


def _pedido_visivel(
    contexto: Contexto,
    pedido_id: str,
    usuario: Usuario,
    request: Request | None = None,
    *,
    equipe: tuple[Permissao, ...] = (),
    consulta: str = "pedido",
    com_disputa: bool = False,
) -> Pedido:
    """Como `carregar_pedido`, mas o profissional também vê pedido ABERTO (para orçar/conversar).

    A equipe só passa pela matriz de permissões (`equipe=`); `com_disputa` ainda exige que o
    pedido tenha disputa (o chat só é do mediador que está julgando)."""
    if usuario.papel is PapelUsuario.EQUIPE:
        pedido = carregar_pedido(
            contexto, pedido_id, usuario, request=request, equipe=equipe, consulta=consulta
        )
        if com_disputa and contexto.disputas.obter(pedido.id) is None:
            raise HTTPException(403, "Seu papel na equipe não permite isso.")
        return pedido
    pedido = contexto.pedidos.obter(pedido_id)
    if pedido is None:
        raise HTTPException(404, "Pedido não encontrado.")
    if eh_participante(pedido, usuario):
        return pedido
    if usuario.papel is PapelUsuario.PROFISSIONAL and pedido.estado is Estado.ABERTO:
        return pedido
    if (
        usuario.papel is PapelUsuario.PROFISSIONAL
        and pedido.estado is Estado.RESERVADO
        and profissional_exclusivo(contexto, pedido.id) == usuario.id
    ):
        return pedido
    raise HTTPException(404, "Pedido não encontrado.")


def _custo_provedor_estimado() -> ConfigCustoPagamento:
    """Custos do provedor ainda são ESTIMATIVAS até haver proposta comercial (P7)."""
    from trato.pagamentos.custo import CUSTO_PROVEDOR_ESTIMADO

    return CUSTO_PROVEDOR_ESTIMADO


# --- Orçamentos e pagamento -------------------------------------------------------------


@router.get(
    "/pedidos/{pedido_id}/orcamentos",
    response_model=list[OrcamentoOut],
    summary="Orçamentos recebidos pelo pedido",
    description="O cliente (dono) e a equipe veem todos; o profissional vê só o próprio.",
)
def listar_orcamentos(
    pedido_id: str,
    request: Request,
    usuario: Usuario = Depends(usuario_atual),
    contexto: Contexto = Depends(obter_contexto),
) -> list[OrcamentoOut]:
    pedido = _pedido_visivel(
        contexto,
        pedido_id,
        usuario,
        request,
        equipe=(Permissao.PEDIDOS_BUSCAR,),
        consulta="orcamentos",
    )
    itens = contexto.orcamentos.do_pedido(pedido.id)
    # Vale a relação com o pedido: profissional aprovado também pode ser o cliente dele.
    if usuario.papel is PapelUsuario.PROFISSIONAL and pedido.cliente_id != usuario.id:
        itens = [o for o in itens if o.profissional_id == usuario.id]
    detalhes = {i: contexto.usuarios.detalhe(i) for i in {o.profissional_id for o in itens}}
    return [
        OrcamentoOut(
            profissional_nivel_verificacao=getattr(
                detalhes[o.profissional_id], "nivel_verificacao", None
            ),
            profissional_nota=nota_visivel(
                getattr(detalhes[o.profissional_id], "nota_publica", None),
                getattr(detalhes[o.profissional_id], "avaliacoes_total", 0),
                minimo_de_avaliacoes(contexto.config),
            ),
            profissional_avaliacoes_total=getattr(
                detalhes[o.profissional_id], "avaliacoes_total", 0
            ),
            nota_minimo_avaliacoes=minimo_de_avaliacoes(contexto.config),
            profissional_servicos_concluidos=getattr(
                detalhes[o.profissional_id], "servicos_concluidos", None
            ),
            id=o.id,
            profissional_id=o.profissional_id,
            profissional_nome=o.profissional_nome,
            versao=o.versao,
            valor_centavos=o.valor_centavos,
            prazo_execucao_dias=o.prazo_execucao_dias,
            garantia_dias=o.garantia_dias,
            observacoes=o.observacoes,
            enviado_em=o.enviado_em,
            aceito=o.id == pedido.orcamento_id,
        )
        for o in itens
    ]


class OrcamentoEnviadoOut(BaseModel):
    orcamento_id: str
    pedido_id: str
    titulo_pedido: str | None
    versao: int
    valor_centavos: int
    enviado_em: datetime | None
    prazo_execucao_dias: int | None = None
    situacao: Literal["aguardando", "aceito", "encerrado"] = Field(
        description="`aguardando`: o cliente ainda decide. `aceito`: virou contrato. "
        "`encerrado`: o cliente escolheu outro orçamento ou o pedido acabou."
    )


@router.get(
    "/profissional/orcamentos",
    response_model=list[OrcamentoEnviadoOut],
    summary="Os orçamentos que eu enviei",
    description=(
        "A última versão de cada orçamento do profissional, do mais novo ao mais antigo, com a "
        "situação (aguardando o cliente, aceito ou encerrado) e o título do pedido."
    ),
)
def meus_orcamentos(
    usuario: Usuario = Depends(exigir_papel(PapelUsuario.PROFISSIONAL)),
    contexto: Contexto = Depends(obter_contexto),
) -> list[OrcamentoEnviadoOut]:
    saida = []
    for o in contexto.orcamentos.do_profissional(usuario.id):
        pedido = contexto.pedidos.obter(o.pedido_id)
        if pedido is None or pedido.cliente_id == usuario.id:
            continue
        if pedido.orcamento_id == o.id or o.status == "aceito":
            situacao = "aceito"
        elif pedido.estado is Estado.ABERTO and o.status == "enviado":
            situacao = "aguardando"
        else:
            situacao = "encerrado"
        dados = contexto.pedidos.dados_do_pedido(pedido.id)
        saida.append(
            OrcamentoEnviadoOut(
                orcamento_id=o.id,
                pedido_id=o.pedido_id,
                titulo_pedido=dados.titulo if dados else None,
                versao=o.versao,
                valor_centavos=o.valor_centavos,
                enviado_em=o.enviado_em,
                prazo_execucao_dias=o.prazo_execucao_dias,
                situacao=situacao,
            )
        )
    return saida


@router.post(
    "/pedidos/{pedido_id}/orcamentos",
    dependencies=[Depends(exigir_maioridade)],
    response_model=CriarOrcamentoOut,
    status_code=status.HTTP_201_CREATED,
    summary="Enviar orçamento para um pedido",
    description="Profissional autenticado envia um orçamento para um pedido aberto.",
)
def enviar_orcamento(
    pedido_id: str,
    dados: CriarOrcamentoIn,
    request: Request,
    usuario: Usuario = Depends(exigir_papel(PapelUsuario.PROFISSIONAL)),
    contexto: Contexto = Depends(obter_contexto),
) -> CriarOrcamentoOut:
    pedido = contexto.pedidos.obter(pedido_id)
    if pedido is None:
        raise HTTPException(404, "Pedido não encontrado.")
    if pedido.estado is Estado.RESERVADO:
        # Exclusividade ativa: só o profissional dela envia orçamento (os outros esperam as 48h).
        if profissional_exclusivo(contexto, pedido.id) != usuario.id:
            raise HTTPException(409, "Este pedido está reservado para outro profissional.")
    elif pedido.estado is not Estado.ABERTO:
        raise HTTPException(409, "Este pedido não recebe mais orçamentos.")
    if pedido.cliente_id == usuario.id:
        raise HTTPException(403, "Você não pode orçar o seu próprio pedido.")
    # Só orça quem atua na categoria e na região do pedido (mesma regra da lista de abertos).
    if pedido_visivel_ao_profissional(contexto, pedido.id, usuario.id) is None:
        raise HTTPException(404, "Pedido não encontrado.")

    from trato.api.rotas_mei import servico_mei
    from trato.profissional.mei import MENSAGEM_BLOQUEIO

    if not servico_mei(request).liberado(usuario.id):
        raise HTTPException(422, MENSAGEM_BLOQUEIO)
    exigir_contato_livre(contexto, pedido, usuario.id)  # 9.6: o orçamento leva texto livre
    from trato.api.rotas_bloqueios import exigir_sem_bloqueio

    exigir_sem_bloqueio(contexto, usuario.id, pedido.cliente_id)

    exigir_selo_para_orcar(contexto, usuario.id)  # 10.3
    agora = contexto.agora()
    total_estimado = sum(int(i.quantidade * i.valor_unitario_centavos) for i in dados.itens)
    if total_estimado <= 0:
        raise HTTPException(422, "O valor total do orçamento precisa ser maior que zero.")
    if total_estimado > TETO_ORCAMENTO_CENTAVOS:
        raise HTTPException(422, "O valor total do orçamento não pode passar de R$ 500.000,00.")
    if venceu(dados.validade_ate, agora):
        raise HTTPException(422, "A validade do orçamento precisa ser uma data futura.")
    minima = garantia_minima_do_pedido(request, contexto, pedido.id)
    if dados.garantia_dias is not None and minima is not None and dados.garantia_dias < minima:
        raise HTTPException(
            422,
            f"A garantia mínima para este serviço é de {minima} dias "
            "(Código de Defesa do Consumidor).",
        )
    fora_do_escopo = limpar_texto(dados.fora_do_escopo, "fora_do_escopo", 1000)
    if len((fora_do_escopo or "").strip()) < 2:
        raise HTTPException(422, "Escreva o que não está incluído no orçamento (Termos 5.2).")
    itens = [
        ItemOrcamento(
            tipo=i.tipo.strip().lower(),
            descricao=limpar_texto(i.descricao, "descricao", 200),
            quantidade=i.quantidade,
            valor_unitario_centavos=i.valor_unitario_centavos,
        )
        for i in dados.itens
    ]
    etapas = [
        EtapaProposta(
            descricao=limpar_texto(e.descricao, "etapa", 200),
            valor_centavos=e.valor_centavos,
        )
        for e in dados.etapas
    ]
    try:
        orcamento_id = contexto.orcamentos.enviar(
            pedido_id=pedido.id,
            profissional_id=usuario.id,
            itens=itens,
            agora=agora,
            etapas=etapas,
            prazo_execucao_dias=dados.prazo_execucao_dias,
            validade_ate=dados.validade_ate,
            garantia_dias=dados.garantia_dias,
            fora_do_escopo=fora_do_escopo,
            sinal_material_centavos=dados.sinal_material_centavos,
            observacoes=(
                limpar_texto(dados.observacoes, "observacoes", 1000) if dados.observacoes else None
            ),
        )
    except RegraDoBanco as erro:
        if "aprovado e verificado" in str(erro):
            raise HTTPException(
                403,
                "Seu cadastro ainda está em análise. Você poderá enviar orçamentos assim que "
                "for aprovado e verificado.",
            ) from erro
        raise
    avisar_orcamento_recebido(
        request,
        contexto,
        pedido_id=pedido.id,
        cliente_id=pedido.cliente_id,
        orcamento_id=orcamento_id,
    )
    detalhe = contexto.orcamentos.detalhe(orcamento_id)
    if detalhe is None:
        orc = contexto.orcamentos.obter(orcamento_id)
        return CriarOrcamentoOut(
            id=orcamento_id,
            pedido_id=pedido.id,
            profissional_id=usuario.id,
            versao=1,
            status="enviado",
            valor_total_centavos=(
                orc.valor_centavos if orc else sum(i.total_centavos for i in itens)
            ),
            enviado_em=agora,
        )
    return CriarOrcamentoOut(
        id=detalhe.id,
        pedido_id=detalhe.pedido_id,
        profissional_id=detalhe.profissional_id,
        versao=detalhe.versao,
        status=detalhe.status,
        valor_total_centavos=detalhe.valor_centavos,
        enviado_em=detalhe.enviado_em,
    )


@router.get(
    "/pedidos/{pedido_id}/pagamento",
    response_model=PagamentoValoresOut,
    summary="Valores do pagamento (o que o app mostra antes de pagar)",
)
def valores_do_pagamento(
    pedido_id: str,
    request: Request,
    cupom: Annotated[str | None, Query(max_length=30)] = None,
    usar_moedas: bool = False,
    usuario: Usuario = Depends(
        exigir_papel(PapelUsuario.CLIENTE, PapelUsuario.PROFISSIONAL, PapelUsuario.EQUIPE)
    ),
    contexto: Contexto = Depends(obter_contexto),
) -> PagamentoValoresOut:
    pedido = carregar_pedido(
        contexto,
        pedido_id,
        usuario,
        request=request,
        equipe=(Permissao.PAGAMENTOS_VER,),
        consulta="pagamento",
    )
    if usuario.papel is not PapelUsuario.EQUIPE and pedido.cliente_id != usuario.id:
        raise HTTPException(403, "Só o cliente do pedido vê os valores do pagamento.")
    contrato = contexto.contratos.obter_do_pedido(pedido.id)
    saldo = contexto.ledger.saldos_pedido(pedido.id, pedido.profissional_id)
    servico = getattr(request.app.state, "servico_pagamento", None)
    pendente = None
    if servico is not None:
        pendente = next(
            (
                c.id
                for c in servico.cobrancas.do_pedido(pedido.id)
                if c.status.value == "aguardando"
            ),
            None,
        )
    total = None
    desconto_centavos = 0
    cupom_codigo: str | None = None
    moedas_usadas = 0
    moedas_desconto = 0
    desconto_cupom = 0
    ignorar = servico.reservas_pendentes_do_pedido(pedido.id) if servico is not None else set()
    disp = disponibilidade_desconto(
        contexto.moedas, usuario_id=usuario.id, agora=contexto.agora(), ignorar=ignorar
    )
    desconto_disponivel, desconto_motivo, desconto_volta = (
        disp.disponivel,
        disp.motivo,
        disp.volta_em,
    )
    desconto_possivel = 0
    opcoes: list[OpcaoParcelamentoOut] = []
    if contrato is not None and servico is not None:
        base_centavos = contrato.valor_centavos
        if cupom and cupom.strip():
            try:
                aplicado = validar_e_calcular_cupom(
                    contexto, cupom, contrato.valor_centavos, usuario_id=usuario.id
                )
            except ValueError as erro:
                raise HTTPException(422, str(erro)) from None
            base_centavos = aplicado.servico_com_desconto_centavos
            desconto_centavos = aplicado.desconto_centavos
            desconto_cupom = aplicado.desconto_centavos
            cupom_codigo = aplicado.codigo
        if pedido.cliente_id == usuario.id:
            # Sempre calcula (sem reservar): o app mostra "você pode abater até R$ X" mesmo com o
            # interruptor desligado. Só aplica se `usar_moedas`.
            uso = calcular_uso_moedas(
                contexto.moedas,
                usuario_id=usuario.id,
                servico_centavos=base_centavos,
                agora=contexto.agora(),
                ignorar=ignorar,
            )
            desconto_possivel = uso.desconto_centavos
            desconto_disponivel, desconto_motivo, desconto_volta = (
                uso.disponivel,
                uso.motivo,
                uso.volta_em,
            )
            if usar_moedas:
                moedas_usadas = uso.moedas
                moedas_desconto = uso.desconto_centavos
                base_centavos -= uso.desconto_centavos
                desconto_centavos += uso.desconto_centavos
        conta = servico.total_a_cobrar(contexto, pedido, base_centavos)
        total = conta.cobrado_centavos
        opcoes = [
            OpcaoParcelamentoOut(**vars(o)) for o in servico.config().parcelamento.opcoes(total)
        ]
    orcamento = contexto.orcamentos.detalhe(contrato.orcamento_id) if contrato else None
    return PagamentoValoresOut(
        validade_ate=validade_vigente(contexto, orcamento) if orcamento else None,
        pedido_id=pedido.id,
        estado=pedido.estado.value,
        valor_centavos=contrato.valor_centavos if contrato else None,
        total_a_pagar_centavos=total,
        opcoes_parcelamento=opcoes,
        pago_centavos=saldo.cliente_pagou,
        pagamento_confirmado=pedido.referencia_pagamento is not None,
        pix_disponivel=bool(obter_config().trato_pix_habilitado),
        meios_disponiveis=[m.value for m in MeioPagamento],
        cobranca_pendente_id=pendente,
        desconto_centavos=desconto_centavos,
        cupom_codigo=cupom_codigo,
        moedas_usadas=moedas_usadas,
        moedas_desconto_centavos=moedas_desconto,
        desconto_cupom_centavos=desconto_cupom,
        desconto_disponivel=desconto_disponivel,
        desconto_indisponivel_motivo=desconto_motivo,
        desconto_volta_em=desconto_volta,
        desconto_possivel_centavos=desconto_possivel,
        moedas_saldo=(
            contexto.moedas.saldo(usuario.id, contexto.agora())
            if pedido.cliente_id == usuario.id
            else 0
        ),
    )


@router.post(
    "/orcamentos/resumo",
    response_model=ResumoOrcamentoOut,
    summary="Resumo de um valor (calculadora do profissional)",
    description="Sem taxa: devolve o valor e a estimativa do custo do provedor. Nada é gravado.",
)
def resumo_do_orcamento(
    corpo: ResumoOrcamentoIn,
    usuario: Usuario = Depends(exigir_papel(PapelUsuario.PROFISSIONAL)),
    contexto: Contexto = Depends(obter_contexto),
) -> ResumoOrcamentoOut:
    custo = contexto.extras.get("custo_provedor") or _custo_provedor_estimado()
    return ResumoOrcamentoOut(
        valor_centavos=corpo.valor_centavos,
        custo_provedor_estimado_centavos=max(
            calcular_custo_stripe(corpo.valor_centavos, meio, custo) for meio in MeioPagamento
        ),
    )


# --- Mensagens --------------------------------------------------------------------------


def _exigir_profissional_do_pedido(contexto: Contexto, pedido, usuario: Usuario) -> None:
    """Profissional só conversa num pedido que ele pode ver (categoria e região) ou que o contratou.

    Sem isso, qualquer profissional abriria conversa em qualquer pedido aberto."""
    if usuario.papel is not PapelUsuario.PROFISSIONAL:
        return
    # Profissional agindo como cliente no PRÓPRIO pedido: vale a regra do cliente.
    if pedido.cliente_id == usuario.id or pedido.profissional_id == usuario.id:
        return
    if pedido.profissional_id is not None:
        raise HTTPException(404, "Pedido não encontrado.")
    if pedido_visivel_ao_profissional(contexto, pedido.id, usuario.id) is None:
        raise HTTPException(404, "Pedido não encontrado.")


def _profissional_mais_recente(
    contexto: Contexto, request: Request, pedido: Pedido, usuario: Usuario
) -> str | None:
    """Cliente sem dizer o profissional (ex.: toque numa notificação): usa a conversa mais recente
    deste pedido; sem conversa, o único profissional que orçou."""
    try:
        _, mensagens = servicos_de_notificacao(request, contexto)
        da_vez = [c for c in mensagens.conversas(usuario.id) if c.pedido_id == pedido.id]
    except Exception:  # noqa: BLE001 - sem o atalho, vale a regra antiga (422)
        da_vez = []
    if da_vez:
        return da_vez[0].outra_parte_id
    orcaram = {o.profissional_id for o in contexto.orcamentos.do_pedido(pedido.id)}
    return next(iter(orcaram)) if len(orcaram) == 1 else None


def _ja_conversaram(
    contexto: Contexto, request: Request, pedido: Pedido, usuario: Usuario, alvo: str
) -> bool:
    """O profissional puxou conversa (tirar dúvida) antes de orçar: o cliente precisa conseguir ler
    e responder, senão a conversa aparece na lista e não abre."""
    try:
        _, mensagens = servicos_de_notificacao(request, contexto)
        return any(
            c.pedido_id == pedido.id and c.outra_parte_id == alvo
            for c in mensagens.conversas(usuario.id)
        )
    except Exception:  # noqa: BLE001 - sem o atalho, vale a regra antiga (404)
        return False


def _profissional_da_conversa(
    contexto: Contexto,
    request: Request,
    pedido: Pedido,
    usuario: Usuario,
    profissional_id: str | None,
) -> str:
    if usuario.papel is PapelUsuario.PROFISSIONAL and pedido.cliente_id != usuario.id:
        return usuario.id
    alvo = profissional_id or pedido.profissional_id
    if alvo is None:
        alvo = _profissional_mais_recente(contexto, request, pedido, usuario)
    if alvo is None:
        raise HTTPException(422, "Diga com qual profissional você quer conversar.")
    if alvo == pedido.cliente_id:
        raise HTTPException(403, "Você não pode conversar consigo mesmo no seu próprio pedido.")
    orcou = any(o.profissional_id == alvo for o in contexto.orcamentos.do_pedido(pedido.id))
    if (
        alvo != pedido.profissional_id
        and not orcou
        and not _ja_conversaram(contexto, request, pedido, usuario, alvo)
    ):
        raise HTTPException(404, "Esse profissional não está neste pedido.")
    return alvo


def _conversa_do_pedido(
    contexto: Contexto,
    pedido: Pedido,
    usuario: Usuario,
    profissional_id: str | None,
    request: Request,
) -> str:
    """Abre (ou acha) a conversa do pedido com UM profissional."""
    alvo = _profissional_da_conversa(contexto, request, pedido, usuario, profissional_id)
    return contexto.conversas.abrir(pedido.id, alvo)


def _mensagens_out(contexto: Contexto, conversa: str, usuario: Usuario) -> list[MensagemOut]:
    return [
        MensagemOut(
            id=m.id,
            autor_id=m.autor_id,
            minha=m.autor_id == usuario.id,
            texto=m.texto,
            mascarada=m.mascarada,
            enviada_em=m.enviada_em,
            lida_em=m.lida_em,
            entregue_em=m.entregue_em or m.lida_em,
        )
        for m in contexto.conversas.listar(conversa)
    ]


@router.get(
    "/pedidos/{pedido_id}/mensagens",
    response_model=list[MensagemOut],
    summary="Mensagens do pedido",
    description=(
        "Para o cliente, `profissional_id` escolhe a conversa (sem ele, vale o profissional "
        "contratado). Antes da contratação, e-mail e telefone saem ocultos; com o pagamento "
        "confirmado, o telefone passa na conversa com o profissional contratado."
    ),
)
def listar_mensagens(
    pedido_id: str,
    request: Request,
    profissional_id: Annotated[str | None, Query()] = None,
    usuario: Usuario = Depends(usuario_atual),
    contexto: Contexto = Depends(obter_contexto),
) -> list[MensagemOut]:
    pedido = _pedido_visivel(
        contexto,
        pedido_id,
        usuario,
        request,
        equipe=(Permissao.DISPUTAS_DECIDIR,),
        consulta="chat",
        com_disputa=True,
    )
    _exigir_profissional_do_pedido(contexto, pedido, usuario)
    conversa = _conversa_do_pedido(contexto, pedido, usuario, profissional_id, request)
    if usuario.papel is not PapelUsuario.EQUIPE:
        # Quem abre (ou atualiza) a conversa leu o que a outra parte mandou.
        try:
            servico, mensagens = servicos_de_notificacao(request, contexto)
            mensagens.repo.marcar_conversa_lida(conversa, usuario.id, servico.agora())
        except Exception:  # noqa: BLE001 - a leitura é secundária; a lista segue
            log.exception("Não foi possível marcar a conversa como lida")
    return _mensagens_out(contexto, conversa, usuario)


class InterlocutorOut(BaseModel):
    id: str
    nome: str
    papel: str = Field(description="`cliente` ou `profissional`: quem está do outro lado.")


@router.get(
    "/pedidos/{pedido_id}/interlocutor",
    response_model=InterlocutorOut,
    summary="Quem está do outro lado da conversa do pedido",
    description=(
        "Só o primeiro nome e a inicial do sobrenome (o app mostra no topo do chat). Para o "
        "cliente, `profissional_id` escolhe a conversa, como em `/mensagens`."
    ),
)
def interlocutor(
    pedido_id: str,
    request: Request,
    profissional_id: Annotated[str | None, Query()] = None,
    usuario: Usuario = Depends(usuario_atual),
    contexto: Contexto = Depends(obter_contexto),
) -> InterlocutorOut:
    pedido = _pedido_visivel(contexto, pedido_id, usuario, request, consulta="chat")
    # Valida o mesmo acesso da conversa (e 404/422 iguais).
    alvo = _profissional_da_conversa(contexto, request, pedido, usuario, profissional_id)
    if usuario.papel is PapelUsuario.PROFISSIONAL and pedido.cliente_id != usuario.id:
        outro, papel = pedido.cliente_id, "cliente"
    else:
        outro, papel = alvo, "profissional"
    detalhe = contexto.usuarios.detalhe(outro) if outro else None
    nome = (detalhe.nome if detalhe else None) or papel.capitalize()
    partes = nome.split()
    curto = partes[0] if len(partes) == 1 else f"{partes[0]} {partes[-1][0]}."
    return InterlocutorOut(id=outro or "", nome=curto, papel=papel)


class PerfilClienteResumoOut(BaseModel):
    nome: str = Field(description="Primeiro nome e inicial do último (sem sobrenome completo).")
    nota_media: float | None = Field(
        None, description="Média das avaliações recebidas pelo cliente (null se nenhuma)."
    )
    total_avaliacoes: int = Field(0, description="Quantidade de avaliações recebidas pelo cliente.")
    servicos_concluidos: int = Field(
        0, description="Quantidade de pedidos concluídos por este cliente."
    )
    membro_desde: str | None = Field(
        None, description="Data de criação da conta do cliente (YYYY-MM-DD, Brasília), se houver."
    )


@router.get(
    "/pedidos/{pedido_id}/perfil-cliente",
    response_model=PerfilClienteResumoOut,
    summary="Resumo seguro (LGPD) do cliente do pedido para o profissional no chat",
    description=(
        "Somente o profissional autenticado com vínculo legítimo no pedido (atribuído, que enviou "
        "orçamento ou elegível ao chat do pedido). Nunca retorna telefone, e-mail, CPF, endereço "
        "ou sobrenome completo."
    ),
)
def perfil_cliente_do_pedido(
    pedido_id: str,
    request: Request,
    usuario: Usuario = Depends(exigir_papel(PapelUsuario.PROFISSIONAL)),
    contexto: Contexto = Depends(obter_contexto),
) -> PerfilClienteResumoOut:
    from zoneinfo import ZoneInfo

    from trato.api.rotas_profissional_cadastro import _nome_abreviado

    pedido = _pedido_visivel(contexto, pedido_id, usuario, request, consulta="chat")
    if pedido.cliente_id == usuario.id:
        raise HTTPException(403, "Só o profissional do pedido pode ver o perfil do cliente.")
    if pedido.profissional_id != usuario.id:
        orcou = any(
            o.profissional_id == usuario.id for o in contexto.orcamentos.do_pedido(pedido.id)
        )
        if not orcou:
            _exigir_profissional_do_pedido(contexto, pedido, usuario)

    detalhe = contexto.usuarios.detalhe(pedido.cliente_id)
    nome = _nome_abreviado(detalhe.nome if detalhe else None) or "Cliente"

    nota_media: float | None = None
    total_avaliacoes = 0
    try:
        recebidas = getattr(contexto.avaliacoes, "recebidas", None)
        if recebidas is not None:
            avs = [
                a
                for a in recebidas(pedido.cliente_id)
                if a.direcao == "profissional_para_cliente" and a.status == "publicada"
            ]
            total_avaliacoes = len(avs)
            if total_avaliacoes:
                soma = sum(
                    a.nota_decimal if a.nota_decimal is not None else float(a.nota_geral)
                    for a in avs
                )
                nota_media = round(soma / total_avaliacoes, 2)
    except Exception:  # noqa: BLE001 - fallback seguro se tabela/coluna opcional faltar
        nota_media = None
        total_avaliacoes = 0

    servicos_concluidos = 0
    try:
        pedidos_cliente = contexto.pedidos.listar_do_usuario(
            pedido.cliente_id, como_cliente=True, limite=1000
        )
        servicos_concluidos = sum(1 for p in pedidos_cliente if p.estado is Estado.CONCLUIDO)
    except Exception:  # noqa: BLE001 - fallback seguro
        servicos_concluidos = 0

    membro_desde: str | None = None
    if detalhe is not None and detalhe.criado_em is not None:
        dt = detalhe.criado_em
        if dt.tzinfo is not None:
            membro_desde = dt.astimezone(ZoneInfo("America/Sao_Paulo")).date().isoformat()
        else:
            membro_desde = dt.date().isoformat()

    return PerfilClienteResumoOut(
        nome=nome,
        nota_media=nota_media,
        total_avaliacoes=total_avaliacoes,
        servicos_concluidos=servicos_concluidos,
        membro_desde=membro_desde,
    )


@router.post(
    "/pedidos/{pedido_id}/mensagens",
    response_model=MensagemOut,
    status_code=201,
    summary="Enviar mensagem no pedido",
)
def enviar_mensagem(
    pedido_id: str,
    corpo: EnviarMensagemIn,
    request: Request,
    profissional_id: Annotated[str | None, Query()] = None,
    usuario: Usuario = Depends(exigir_papel(PapelUsuario.CLIENTE, PapelUsuario.PROFISSIONAL)),
    contexto: Contexto = Depends(obter_contexto),
) -> MensagemOut:
    pedido = _pedido_visivel(contexto, pedido_id, usuario)
    _exigir_profissional_do_pedido(contexto, pedido, usuario)
    alvo = _profissional_da_conversa(contexto, request, pedido, usuario, profissional_id)
    exigir_contato_livre(contexto, pedido, alvo)
    from trato.api.rotas_bloqueios import MENSAGEM_CHAT_BLOQUEADO, exigir_sem_bloqueio

    outro_chat = pedido.cliente_id if usuario.id == alvo else alvo
    exigir_sem_bloqueio(contexto, usuario.id, outro_chat, MENSAGEM_CHAT_BLOQUEADO)
    conversa = contexto.conversas.abrir(pedido.id, alvo)
    nova = contexto.conversas.enviar(conversa, usuario.id, corpo.texto)
    avisar_mensagem_nova(
        request,
        contexto,
        conversa_id=conversa,
        pedido_id=pedido.id,
        autor_id=usuario.id,
        destinatario_id=pedido.cliente_id if usuario.id == alvo else alvo,
        mensagem_id=nova,
    )
    return next(m for m in _mensagens_out(contexto, conversa, usuario) if m.id == nova)


# --- Notificações, perfil, pedidos abertos ----------------------------------------------


@router.get(
    "/notificacoes",
    response_model=list[NotificacaoOut],
    summary="Minhas notificações",
    include_in_schema=False,
    operation_id="listar_notificacoes_app_legado",
)
def listar_notificacoes(
    nao_lidas: bool = False,
    usuario: Usuario = Depends(exigir_papel(PapelUsuario.CLIENTE, PapelUsuario.PROFISSIONAL)),
    contexto: Contexto = Depends(obter_contexto),
) -> list[NotificacaoOut]:
    return [
        NotificacaoOut(
            id=n.id,
            tipo=n.tipo,
            titulo=n.titulo,
            corpo=n.corpo,
            dados=n.dados,
            criada_em=n.criada_em,
            lida=n.lida_em is not None,
        )
        for n in contexto.notificacoes.listar(usuario.id, nao_lidas)
    ]


# `GET /v1/me`, `PATCH /v1/me` e `GET /v1/profissional/pedidos-abertos`: `rotas_pedido_contrato.py`.


# --- Verificação do profissional --------------------------------------------------------


def _nivel_exigido(request: Request, usuario: Usuario, cfg) -> str:  # type: ignore[no-untyped-def]
    """Nível mínimo pelas categorias do profissional (risco da categoria, em configuração)."""
    modulo = getattr(request.app.state, "modulo_profissional", None)
    perfil = modulo.repo.obter(usuario.id) if modulo else None
    if perfil is None:
        return cfg.verificacao_nivel_padrao
    return cfg.nivel_exigido(slugs(modulo.catalogo, perfil.categorias))


def _documentos_da_verificacao(
    request: Request, corpo: VerificacaoIn, usuario: Usuario, excluir_em: datetime
) -> list[DocumentoVerificacao]:
    servico = getattr(request.app.state, "servico_uploads", None)
    docs: list[DocumentoVerificacao] = []
    usados: set[str] = set()
    for d in corpo.documentos:
        if servico is None:  # sem o serviço de upload: só a referência, como antes
            if d.storage_path is None or not _caminho_valido(d.storage_path, usuario):
                raise HTTPException(422, "O caminho de um arquivo não é válido.")
            docs.append(DocumentoVerificacao(d.tipo, d.storage_path, None, excluir_em))
            continue
        sol = servico.repo.solicitacao(d.upload_id or "")
        docs_map = getattr(servico.repo, "documentos", {})
        guardado = docs_map.get(sol.registro_id or "") if sol and hasattr(docs_map, "get") else None
        if (
            sol is None
            or sol.status != "concluida"
            or str(sol.dono_id).replace("-", "") != str(usuario.id).replace("-", "")
            or sol.destino != "verificacao"
            or (sol.tipo_documento and sol.tipo_documento != d.tipo)
            or sol.id in usados
        ):
            raise HTTPException(422, "Um dos arquivos não foi enviado ou não confere com o tipo.")
        usados.add(sol.id)
        sha = guardado.sha256 if guardado else _hash_do_documento(servico, sol)
        docs.append(DocumentoVerificacao(d.tipo, sol.caminho, sha, excluir_em))
    return docs


def _hash_do_documento(servico: Any, sol: Any) -> str:
    """A memória do hash some no reinício (ou é de outra instância): calcula do arquivo guardado,
    que a conclusão do envio já regravou limpo. Sem conseguir ler, a verificação não entra.
    Chamar fora de transação."""
    try:
        dados = servico.armazenamento.ler(sol.bucket, sol.caminho)
    except ArquivoNaoEncontrado:
        raise HTTPException(422, "Um dos arquivos não foi encontrado. Envie de novo.") from None
    except Exception:  # noqa: BLE001 - sem o log do erro: pode citar o caminho do documento
        log.warning("documento de verificação não lido: %s", sol.id)
        raise HTTPException(
            503, "Não foi possível conferir os documentos agora. Tente de novo."
        ) from None
    return hashlib.sha256(dados).hexdigest()


def _caminho_valido(caminho: str, usuario: Usuario) -> bool:
    partes = caminho.split("/")
    if "://" in caminho or ".." in partes or caminho.startswith("/") or "" in partes:
        return False
    if partes[0] == "verificacao":
        partes = partes[1:]
    return len(partes) >= 2 and partes[0] == usuario.id


_STATUS_APP = {"enviada": "em_analise", "em_analise": "em_analise", "aprovada": "aprovado"}


def _verificacao_out(v) -> VerificacaoOut:
    cfg = obter_config_profissional()
    return VerificacaoOut(
        status_app=_STATUS_APP.get(v.status, "pendente"),
        motivo=v.motivo_recusa if v.status == "recusada" else None,
        finalidade=cfg.verificacao_finalidade,
        retencao_dias=cfg.verificacao_retencao_dias,
        id=v.id,
        nivel_solicitado=v.nivel_solicitado,
        status=v.status,
        enviada_em=v.enviada_em,
        documentos=[d.tipo for d in v.documentos],
    )


_ROTULO_NIVEL = {"verificado": "padrão", "verificado_plus": "reforçada"}
_ROTULO_DOCUMENTO = {
    "documento_frente": "frente do documento",
    "documento_verso": "verso do documento",
    "selfie": "selfie",
    "antecedentes": "certidão de antecedentes",
    "comprovante_endereco": "comprovante de endereço",
    "registro_profissional": "registro profissional",
    "curso_nr10": "curso NR-10",
    "seguro": "seguro",
    "outro": "outro documento",
}


@router.post(
    "/profissional/verificacao",
    response_model=VerificacaoOut,
    status_code=201,
    summary="Enviar documento e selfie para a verificação",
    description=(
        "Recebe só REFERÊNCIAS dos arquivos (caminho no bucket privado), nunca o arquivo nem "
        "o número do documento. Exige o consentimento LGPD, a frente do documento e a selfie."
    ),
)
def enviar_verificacao(
    corpo: VerificacaoIn,
    request: Request,
    usuario: Usuario = Depends(exigir_papel(PapelUsuario.CLIENTE, PapelUsuario.PROFISSIONAL)),
    contexto: Contexto = Depends(obter_contexto),
) -> VerificacaoOut:
    if not corpo.consentimento_lgpd:
        raise HTTPException(422, "Precisamos do seu consentimento para tratar seus documentos.")
    if corpo.nivel_solicitado not in NIVEIS_VERIFICACAO:
        raise HTTPException(422, "Nível de verificação inválido.")
    cfg = obter_config_profissional()
    exigido = _nivel_exigido(request, usuario, cfg)
    if ORDEM_NIVEIS.index(corpo.nivel_solicitado) < ORDEM_NIVEIS.index(exigido):
        raise HTTPException(
            422,
            "Para as suas categorias é preciso a verificação "
            + _ROTULO_NIVEL.get(exigido, "mais completa")
            + ".",
        )
    tipos = {d.tipo for d in corpo.documentos}
    if not tipos <= set(TIPOS_DOCUMENTO):
        raise HTTPException(422, "Tipo de documento inválido.")
    faltam = set(cfg.verificacao_documentos_obrigatorios[corpo.nivel_solicitado]) - tipos
    if faltam:
        nomes = [_ROTULO_DOCUMENTO.get(t, "outro documento") for t in sorted(faltam)]
        raise HTTPException(422, f"Faltam documentos: {', '.join(nomes)}.")
    agora = contexto.agora()
    excluir_em = agora + timedelta(days=cfg.verificacao_retencao_dias)
    docs = _documentos_da_verificacao(request, corpo, usuario, excluir_em)
    nova = contexto.verificacoes.enviar(usuario.id, corpo.nivel_solicitado, docs, agora)
    return _verificacao_out(nova)


@router.get(
    "/profissional/verificacao",
    response_model=list[VerificacaoOut],
    summary="Minhas verificações",
)
def minhas_verificacoes(
    usuario: Usuario = Depends(exigir_papel(PapelUsuario.CLIENTE, PapelUsuario.PROFISSIONAL)),
    contexto: Contexto = Depends(obter_contexto),
) -> list[VerificacaoOut]:
    return [_verificacao_out(v) for v in contexto.verificacoes.da_pessoa(usuario.id)]


# --- Moedas ----------------------------------------------------------------------------


def validade_do_credito_novo(contexto: Contexto) -> int | None:
    """Dias de validade de um crédito feito agora (a mesma conta de quem credita)."""
    try:
        agora = contexto.agora()
        return (vencimento_de_credito_novo(contexto.moedas.config(), agora) - agora).days
    except Exception:  # noqa: BLE001 - campo informativo: a avaliação não quebra por ele
        log.warning("validade do bônus indisponível", exc_info=True)
        return None


@router.get(
    "/me/moedas",
    response_model=MoedasOut,
    summary="Saldo e extrato de moedas do Trato",
)
def minhas_moedas(
    usuario: Usuario = Depends(exigir_papel(PapelUsuario.CLIENTE, PapelUsuario.PROFISSIONAL)),
    contexto: Contexto = Depends(obter_contexto),
) -> MoedasOut:
    agora = contexto.agora()
    disp = disponibilidade_desconto(contexto.moedas, usuario_id=usuario.id, agora=agora)
    pendentes, proxima = resumo_pendentes(contexto.moedas, usuario.id)
    pendentes_prof, proxima_prof = resumo_pendentes(
        contexto.moedas, usuario.id, TIPO_BONUS_PROFISSIONAL
    )
    cfg_moedas = contexto.moedas.config()
    saldo_cliente = contexto.moedas.saldo(usuario.id, agora)
    vence_em: datetime | None = None
    usado_mes: int | None = None
    try:
        if saldo_cliente > 0:
            vencimentos = [
                i.expira_em
                for i in contexto.moedas.extrato(usuario.id, 500)
                if i.quantidade > 0 and i.expira_em is not None and i.expira_em > agora
            ]
            vence_em = min(vencimentos) if vencimentos else None
        inicio, fim = periodo.mes(*periodo.mes_de(agora))
        usado_mes = (
            contexto.moedas.uso_liquido_no_mes(usuario.id, inicio, fim)
            * cfg_moedas.valor_moeda_centavos
        )
    except Exception:  # noqa: BLE001 - campos opcionais: o saldo não quebra por eles
        log.warning("dados extras das moedas indisponíveis", exc_info=True)
    try:
        creditos = [
            CreditoMoedaOut(moedas=p.quantidade, expira_em=p.expira_em)
            for p in creditos_validos(contexto.moedas.lancamentos_da_carteira(usuario.id), agora)
        ]
    except Exception:  # noqa: BLE001 - sem o dado, a tela segue com o saldo
        log.warning("créditos por validade indisponíveis", exc_info=True)
        creditos = []
    try:
        creditos_profissional = [
            CreditoMoedaOut(moedas=p.quantidade, expira_em=p.expira_em)
            for p in creditos_validos(
                contexto.moedas.lancamentos_da_carteira(usuario.id, CARTEIRA_PROFISSIONAL), agora
            )
        ]
    except Exception:  # noqa: BLE001 - sem o dado, a tela segue com o saldo
        log.warning("créditos do profissional por validade indisponíveis", exc_info=True)
        creditos_profissional = []
    return MoedasOut(
        creditos=creditos,
        creditos_profissional=creditos_profissional,
        saldo_vence_em=vence_em,
        teto_desconto_mes_centavos=cfg_moedas.teto_desconto_cliente_mes_centavos,
        desconto_usado_mes_centavos=usado_mes,
        saldo=saldo_cliente,
        saldo_profissional=saldo_profissional(contexto.moedas, usuario.id, agora),
        moedas_pendentes_profissional=pendentes_prof,
        valor_moeda_centavos=(
            cfg_moedas.valor_moeda_centavos if usuario.papel is PapelUsuario.CLIENTE else None
        ),
        proxima_liberacao_profissional=proxima_prof,
        desconto_disponivel=disp.disponivel,
        desconto_indisponivel_motivo=disp.motivo,
        desconto_volta_em=disp.volta_em,
        moedas_pendentes=pendentes,
        proxima_liberacao=proxima,
        extrato=[
            MoedaLancamentoOut(
                tipo=i.tipo, quantidade=i.quantidade, criada_em=i.criada_em, expira_em=i.expira_em
            )
            for i in contexto.moedas.extrato(usuario.id)
        ],
    )


# --- Avaliação --------------------------------------------------------------------------


def _direcao_da_avaliacao(pedido: Any, usuario: Usuario) -> tuple[str, str | None]:
    if pedido.cliente_id == usuario.id:
        return "cliente_para_profissional", pedido.profissional_id
    return "profissional_para_cliente", pedido.cliente_id


@router.get(
    "/pedidos/{pedido_id}/avaliacao",
    response_model=AvaliacaoDadosOut,
    summary="Dados para avaliar: já avaliou? o bônus está disponível?",
    description="Só lê, não credita nada. `bonus_disponivel` segue as regras do bônus real.",
)
def dados_da_avaliacao(
    pedido_id: str,
    usuario: Usuario = Depends(exigir_papel(PapelUsuario.CLIENTE, PapelUsuario.PROFISSIONAL)),
    contexto: Contexto = Depends(obter_contexto),
) -> AvaliacaoDadosOut:
    pedido = carregar_pedido(contexto, pedido_id, usuario)
    direcao, avaliado = _direcao_da_avaliacao(pedido, usuario)
    ja = contexto.avaliacoes.obter(pedido.id, direcao) is not None
    moedas = 0
    if direcao == "cliente_para_profissional" and not ja and avaliado is not None:
        contrato = contexto.contratos.obter_do_pedido(pedido.id)
        moedas = bonus_avaliacao_disponivel(
            contexto.moedas,
            cliente_id=usuario.id,
            agora=contexto.agora(),
            profissional_id=avaliado,
            valor_servico_centavos=contrato.valor_centavos if contrato else 0,
        )
    ate, _ = _limite_para_avaliar(contexto, pedido)
    encerrado = ate is not None and contexto.agora() > ate
    if encerrado:
        moedas = 0
    return AvaliacaoDadosOut(
        pedido_id=pedido.id,
        ja_avaliou=ja,
        bonus_disponivel=moedas > 0,
        bonus_moedas=moedas,
        bonus_validade_dias=validade_do_credito_novo(contexto) if moedas > 0 else None,
        avaliar_ate=ate,
        prazo_encerrado=encerrado,
    )


def _limite_para_avaliar(contexto: Contexto, pedido: Any) -> tuple[datetime | None, int]:
    """(até quando dá para avaliar, prazo em dias). Sem a data da conclusão, não há limite.
    Configuração ausente, ilegível ou não positiva vale o padrão."""
    try:
        dias = contexto.config.carregar().prazo_avaliacao_dias
    except Exception:  # noqa: BLE001 - avaliar não depende de a configuração estar publicada
        dias = PRAZO_AVALIACAO_PADRAO_DIAS
    if dias <= 0:
        dias = PRAZO_AVALIACAO_PADRAO_DIAS
    concluido = pedido.concluido_em
    ate = concluido + timedelta(days=dias) if concluido else None
    return prazo_vigente(contexto, APP, concluido, ate), dias  # 22.3


def _moedas_ja_dadas(contexto: Contexto, usuario: Usuario, pedido: Any, direcao: str) -> int:
    """Bônus que a primeira chamada deixou (pendente): para a repetição devolver o mesmo corpo."""
    try:
        if direcao == "cliente_para_profissional":
            chave = f"avaliacao:{pedido.id}"
            achados = contexto.moedas.pendentes_do_usuario(usuario.id)
        else:
            chave = f"avaliacao-prof:{usuario.id}:{pedido.cliente_id}"
            achados = contexto.moedas.pendentes_do_usuario(usuario.id, TIPO_BONUS_PROFISSIONAL)
        return sum(p.quantidade for p in achados if p.chave_idempotencia == chave)
    except Exception:  # noqa: BLE001 - só informativo
        return 0


def _mesma_avaliacao(
    antiga: Avaliacao,
    nota: int,
    comentario: str | None,
    etiquetas: Sequence[str],
    nota_decimal: float | None = None,
    criterios: dict[str, int] | None = None,
) -> bool:
    return (
        antiga.nota_geral == nota
        and antiga.nota_decimal == nota_decimal
        and (antiga.criterios or None) == (criterios or None)
        and (antiga.comentario or None) == (comentario or None)
        and tuple(antiga.etiquetas) == tuple(etiquetas)
    )


def _avaliacao_repetida(
    contexto: Contexto, usuario: Usuario, pedido: Pedido, direcao: str, avaliacao: Avaliacao
) -> AvaliacaoOut:
    """Reenvio da mesma avaliação: a mesma resposta do primeiro envio."""
    ganhas = _moedas_ja_dadas(contexto, usuario, pedido, direcao)
    saida = _avaliacao_out(avaliacao, ganhas)
    if ganhas > 0:
        saida.bonus_validade_dias = validade_do_credito_novo(contexto)
    return saida


def _avaliacao_out(nova: Avaliacao, ganhas: int) -> AvaliacaoOut:
    return AvaliacaoOut(
        id=nova.id,
        moedas_ganhas=ganhas,
        pedido_id=nova.pedido_id,
        direcao=nova.direcao,
        nota_geral=nova.nota_geral,
        nota_decimal=nova.nota_decimal,
        criterios=dict(nova.criterios) if nova.criterios else None,
        comentario=nova.comentario,
        resposta=nova.resposta,
        etiquetas=list(nova.etiquetas),
        criada_em=nova.criada_em,
    )


@router.get(
    "/me/avaliacoes/recebidas",
    response_model=list[AvaliacaoRecebidaOut],
    summary="Avaliações publicadas recebidas pela pessoa autenticada (Termos 12.7)",
)
def minhas_avaliacoes_recebidas(
    request: Request,
    usuario: Usuario = Depends(exigir_papel(PapelUsuario.CLIENTE, PapelUsuario.PROFISSIONAL)),
    contexto: Contexto = Depends(obter_contexto),
) -> list[AvaliacaoRecebidaOut]:
    categorias = nomes_de_categorias(request)
    saida: list[AvaliacaoRecebidaOut] = []
    for a in contexto.avaliacoes.recebidas(usuario.id):
        quem = contexto.usuarios.detalhe(a.avaliador_id)
        dados = contexto.pedidos.dados_do_pedido(a.pedido_id)
        saida.append(
            AvaliacaoRecebidaOut(
                id=a.id,
                nota_geral=a.nota_geral,
                nota_decimal=a.nota_decimal,
                criterios=dict(a.criterios) if a.criterios else None,
                comentario=a.comentario or None,
                resposta=a.resposta,
                etiquetas=list(a.etiquetas),
                criada_em=a.criada_em,
                cliente_nome=nome_abreviado(quem.nome) if quem else None,
                categoria=categorias.get(str(dados.categoria_id)) if dados else None,
            )
        )
    return saida


@router.post(
    "/avaliacoes/{avaliacao_id}/responder",
    response_model=AvaliacaoOut,
    summary="Responder uma avaliação recebida",
    description=(
        "Somente a parte avaliada (cliente ou profissional) pode responder, "
        "uma única vez por avaliação (Termos 12.7)."
    ),
)
def responder_avaliacao(
    avaliacao_id: str,
    corpo: ResponderAvaliacaoIn,
    usuario: Usuario = Depends(exigir_papel(PapelUsuario.CLIENTE, PapelUsuario.PROFISSIONAL)),
    contexto: Contexto = Depends(obter_contexto),
) -> AvaliacaoOut:
    av = contexto.avaliacoes.obter_por_id(avaliacao_id)
    if av is None:
        raise HTTPException(404, "Avaliação não encontrada.")
    if (
        av.direcao not in ("cliente_para_profissional", "profissional_para_cliente")
        or av.avaliado_id != usuario.id
    ):
        raise HTTPException(403, "Só quem foi avaliado pode responder esta avaliação.")
    if av.status != "publicada":
        raise HTTPException(409, "Esta avaliação não está publicada.")
    if av.resposta is not None:
        raise HTTPException(409, "Esta avaliação já foi respondida.")
    cfg_seg = obter_config_seguranca()
    texto = limpar_texto(corpo.resposta, "resposta", cfg_seg.comentario_max_chars, cfg_seg)
    if not texto:
        raise HTTPException(422, "Informe uma resposta válida.")
    atualizada = contexto.avaliacoes.responder(avaliacao_id, texto)
    if atualizada is None:
        raise HTTPException(409, "Esta avaliação já foi respondida.")
    return _avaliacao_out(atualizada, 0)


@router.post(
    "/pedidos/{pedido_id}/avaliacao",
    response_model=AvaliacaoOut,
    status_code=201,
    summary="Avaliar o serviço concluído",
    description="Cliente avalia o profissional e o profissional avalia o cliente, uma vez cada.",
)
def avaliar(
    pedido_id: str,
    corpo: AvaliarIn,
    request: Request,
    resposta: Response,
    usuario: Usuario = Depends(exigir_papel(PapelUsuario.CLIENTE, PapelUsuario.PROFISSIONAL)),
    contexto: Contexto = Depends(obter_contexto),
) -> AvaliacaoOut:
    pedido = carregar_pedido(contexto, pedido_id, usuario)
    if pedido.estado is not Estado.CONCLUIDO:
        raise HTTPException(409, "Só dá para avaliar depois que o serviço for concluído.")
    if pedido.cliente_id == usuario.id:
        direcao, avaliado = "cliente_para_profissional", pedido.profissional_id
    else:
        direcao, avaliado = "profissional_para_cliente", pedido.cliente_id
    if avaliado is None:
        raise HTTPException(409, "Este pedido não tem profissional contratado.")
    cfg_seg = obter_config_seguranca()
    comentario = (
        limpar_texto(corpo.comentario, "comentário", cfg_seg.comentario_max_chars, cfg_seg) or None
        if corpo.comentario
        else None
    )
    if direcao == "cliente_para_profissional":
        etiquetas = validar_etiquetas_elogio(corpo.etiquetas)
    elif any(e.strip() for e in corpo.etiquetas):
        raise HTTPException(422, "Só o cliente pode escolher etiquetas de elogio.")
    else:
        etiquetas = ()
    if corpo.criterios:
        media = round(sum(corpo.criterios.values()) / len(corpo.criterios), 2)
        nota_decimal: float | None = media
        nota_geral = max(1, min(5, int(media + 0.5)))
    else:
        nota_decimal = corpo.nota_decimal
        nota_geral = corpo.nota_geral
    repetida = contexto.avaliacoes.obter(pedido.id, direcao)
    if repetida is not None:
        if not _mesma_avaliacao(
            repetida, nota_geral, comentario, etiquetas, nota_decimal, corpo.criterios
        ):
            raise HTTPException(409, "Você já avaliou este serviço.")
        # duplo toque (mesmo corpo): o mesmo sucesso, sem novo registro nem novo bônus
        resposta.status_code = 200
        return _avaliacao_repetida(contexto, usuario, pedido, direcao, repetida)
    ate, dias = _limite_para_avaliar(contexto, pedido)
    if ate is not None and contexto.agora() > ate:
        raise HTTPException(
            409, f"O prazo para avaliar ({dias} dias após a conclusão do pedido) terminou."
        )
    nova = Avaliacao(
        pedido_id=pedido.id,
        direcao=direcao,
        avaliador_id=usuario.id,
        avaliado_id=avaliado,
        nota_geral=nota_geral,
        nota_decimal=nota_decimal,
        criterios=dict(corpo.criterios) if corpo.criterios else None,
        comentario=comentario,
        etiquetas=etiquetas,
        criada_em=contexto.agora(),
    )
    try:
        contexto.avaliacoes.salvar(nova)
    except Duplicado:  # corrida de dois toques: quem perdeu devolve o sucesso de quem ganhou
        repetida = contexto.avaliacoes.obter(pedido.id, direcao)
        if repetida is None or not _mesma_avaliacao(
            repetida, nota_geral, comentario, etiquetas, nota_decimal, corpo.criterios
        ):
            raise
        resposta.status_code = 200
        return _avaliacao_repetida(contexto, usuario, pedido, direcao, repetida)
    ganhas = 0
    if direcao == "cliente_para_profissional":
        try:
            contrato = contexto.contratos.obter_do_pedido(pedido.id)
            ganhas = conceder_bonus_avaliacao(
                contexto.moedas,
                cliente_id=usuario.id,
                pedido_id=pedido.id,
                agora=contexto.agora(),
                profissional_id=avaliado,
                valor_servico_centavos=contrato.valor_centavos if contrato else 0,
            )
        except Exception:  # noqa: BLE001 - gamificação nunca derruba a avaliação
            ganhas = 0
    else:
        # Profissional avaliando o cliente: bônus pendente, 1 por cliente para sempre.
        try:
            ganhas = conceder_bonus_profissional(
                contexto.moedas,
                profissional_id=usuario.id,
                cliente_id=avaliado,
                pedido_id=pedido.id,
                agora=contexto.agora(),
            )
        except Exception:  # noqa: BLE001 - gamificação nunca derruba a avaliação
            ganhas = 0
    avisar_evento(
        request,
        contexto,
        Evento.AVALIACAO,
        avaliado,
        pedido_id=pedido.id,
        chave=f"{pedido.id}:{direcao}",
        corpo=(
            "Seu profissional avaliou você."
            if direcao == "profissional_para_cliente"
            else None  # o texto padrão do evento; o comentário nunca vai no aviso
        ),
    )
    salva = contexto.avaliacoes.obter(pedido.id, direcao) or nova
    saida = _avaliacao_out(salva, ganhas)
    if ganhas > 0:
        saida.bonus_validade_dias = validade_do_credito_novo(contexto)
    return saida


class ReativarContaOut(BaseModel):
    usuario_id: str
    status: str
    reativada: bool


@router.post(
    "/me/reativar",
    response_model=ReativarContaOut,
    summary="Reativar a própria conta inativa gratuitamente (Termos 4.9)",
)
def reativar_minha_conta(
    usuario: Usuario = Depends(usuario_para_reativacao),
    contexto: Contexto = Depends(obter_contexto),
) -> ReativarContaOut:
    banco = contexto.extras.get("banco") if contexto.extras else None
    reativada = False
    if banco is not None:
        from trato.persistencia.comum import como_uuid

        uid = como_uuid(usuario.id)
        if uid is not None:
            with contexto.transacao(), banco.transacao() as con:
                linha = con.execute(
                    "UPDATE public.usuarios SET status = 'ativo', atualizado_em = now() "
                    "WHERE id = %s AND status = 'inativo' RETURNING id",
                    (uid,),
                ).fetchone()
                reativada = linha is not None
    else:
        definir_auth = getattr(contexto.auth, "definir_inativo", None)
        if definir_auth is not None:
            estava_inativa = any(
                u.id == usuario.id and tok in contexto.auth.inativos
                for tok, u in getattr(contexto.auth, "_usuarios", {}).items()
            )
            if estava_inativa:
                definir_auth(usuario.id, False)
                reativada = True
    return ReativarContaOut(usuario_id=usuario.id, status="ativo", reativada=reativada)
