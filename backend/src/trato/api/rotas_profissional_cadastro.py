"""Cadastro e perfil do profissional.

`POST /v1/profissional/cadastro`, `GET/PATCH /v1/profissional/perfil` e o perfil público
`GET /v1/profissionais/{id}` (sem dado pessoal sensível: nada de documento, telefone, e-mail,
endereço; o nome sai abreviado). O texto livre passa pelo mascaramento de contato.
"""

from __future__ import annotations

import logging
import re
from collections.abc import Callable
from dataclasses import asdict, replace
from datetime import date, datetime
from functools import partial
from typing import Annotated, Literal
from zoneinfo import ZoneInfo

from fastapi import APIRouter, Depends, FastAPI, HTTPException, Query, Request, Response
from fastapi.responses import JSONResponse
from pydantic import BaseModel, ConfigDict, Field, field_validator

from trato.api.auth import PapelUsuario, Usuario
from trato.api.contexto import Contexto, exigir_papel, obter_contexto, usuario_atual
from trato.api.elogios import etiquetas_top
from trato.api.maioridade import exigir_maioridade
from trato.api.portfolio_removido import (
    CONTEUDO_BIO,
    CONTEUDO_TEXTO,
    avatar_visivel,
    bio_visivel,
    cria_ou_altera_texto,
    fotos_removidas,
    ids_de_textos_removidos,
    remocoes_vigentes,
    textos_visiveis,
)
from trato.api.repositorios_app import NIVEIS_VERIFICACAO, PerfilDetalhe
from trato.api.resposta_real import responde_em_faixa
from trato.config import remoto_ligado
from trato.garantias.config import garantia_minima_do_slug
from trato.profissional.config import ConfigProfissional, obter_config_profissional
from trato.profissional.mei import cnpj_valido, normalizar_cnpj
from trato.profissional.nota import minimo_de_avaliacoes, nota_visivel
from trato.profissional.relevancia import categorias_por_faixa, palavras_uteis
from trato.profissional.repositorio import (
    CatalogoEmMemoria,
    CatalogoProfissional,
    ContaRecebimento,
    FiltroBusca,
    ItemPortfolio,
    JanelaSemanal,
    PerfilProfissional,
    ProfissionaisEmMemoria,
    Regiao,
    RepositorioProfissionais,
    grupos_do_catalogo,
    normalizar_busca,
    servico_atual,
    slugs,
    slugs_antigos,
)
from trato.seguranca.config import obter_config_seguranca
from trato.seguranca.cpf import cpf_valido, normalizar_cpf
from trato.seguranca.texto_livre import limpar_texto

_log_portfolio = logging.getLogger("trato.portfolio")
router = APIRouter(prefix="/v1", tags=["profissional"])

_pessoa = exigir_papel(PapelUsuario.CLIENTE, PapelUsuario.PROFISSIONAL)
_HORA = re.compile(r"^([01]\d|2[0-3]):[0-5]\d$")


class _Entrada(BaseModel):
    model_config = ConfigDict(extra="forbid")


class RegiaoIO(_Entrada):
    cidade_id: str = Field(min_length=1, max_length=64)
    bairro: str | None = Field(None, max_length=80)


class JanelaIO(_Entrada):
    dia_semana: int = Field(ge=0, le=6, description="0 = segunda ... 6 = domingo.")
    inicio: str = Field(description="HH:MM")
    fim: str = Field(description="HH:MM")


class PortfolioIO(_Entrada):
    titulo: str = Field(min_length=1, max_length=120)
    descricao: str | None = Field(None, max_length=600)


class CadastroIn(_Entrada):
    atende_presencial: bool = Field(True, description="Atende no local do cliente.")
    atende_remoto: bool = Field(
        False, description="Atende à distância (só nas categorias que aceitam)."
    )
    categorias: list[str] = Field(default_factory=list, max_length=100)
    grupo_ids: list[str] = Field(
        default_factory=list,
        max_length=50,
        description="Categorias inteiras (`GET /v1/catalogo`). Vincula todos os serviços delas.",
    )
    regioes: list[RegiaoIO] = Field(min_length=1, max_length=200)
    disponibilidade: list[JanelaIO] = Field(default_factory=list, max_length=100)
    bio: str | None = Field(None, max_length=20_000)
    portfolio: list[PortfolioIO] = Field(default_factory=list, max_length=100)
    cnpj: str = Field(
        min_length=1,
        max_length=32,
        description=(
            "CNPJ do MEI (obrigatório; 14 dígitos com dígito verificador válido, com ou sem "
            "pontuação). A aprovação do cadastro só sai com MEI `valido`."
        ),
    )

    @field_validator("cnpj")
    @classmethod
    def _cnpj_com_digito_valido(cls, v: str) -> str:
        if not cnpj_valido(v):
            raise ValueError("Informe um CNPJ válido (14 dígitos).")
        return normalizar_cnpj(v)


class ContaRecebimentoIn(_Entrada):
    tipo_pix: Literal["cpf", "cnpj", "email", "telefone", "aleatoria"]
    chave_pix: str = Field(min_length=1, max_length=140)
    banco_codigo: str | None = Field(None, max_length=10)
    banco_nome: str | None = Field(None, max_length=80)
    agencia: str | None = Field(None, max_length=12)
    conta: str | None = Field(None, max_length=24)
    tipo_conta: Literal["corrente", "poupanca"] | None = None


class ContaRecebimentoOut(BaseModel):
    cadastrada: bool
    tipo_pix: str | None = None
    chave_pix: str | None = None
    chave_pix_mascarada: str | None = None
    banco_codigo: str | None = None
    banco_nome: str | None = None
    agencia: str | None = None
    conta: str | None = None
    tipo_conta: str | None = None
    resumo_exibicao: str | None = None
    atualizada_em: datetime | None = None


class PerfilEditarIn(_Entrada):
    atende_presencial: bool | None = None
    atende_remoto: bool | None = None
    disponivel_agora: bool | None = None
    categorias: list[str] | None = Field(None, min_length=1, max_length=100)
    grupo_ids: list[str] | None = Field(None, min_length=1, max_length=50)
    regioes: list[RegiaoIO] | None = Field(None, min_length=1, max_length=200)
    disponibilidade: list[JanelaIO] | None = Field(None, max_length=100)
    bio: str | None = Field(None, max_length=20_000)
    portfolio: list[PortfolioIO] | None = Field(None, max_length=100)


DESCRICAO_DATA_DO_SELO = (
    "Termos 10.2: data em que a identidade foi conferida (selo). Null: sem selo ou sem data "
    "registrada; não mostrar data."
)


class PerfilProfissionalOut(BaseModel):
    usuario_id: str
    status: str
    nivel_verificacao: str
    nivel_verificacao_exigido: str = Field(description="Mínimo para as suas categorias.")
    atende_presencial: bool = True
    atende_remoto: bool = False
    disponivel_agora: bool = False
    conta_recebimento: ContaRecebimentoOut | None = None
    bio: str | None
    categorias: list[str]
    grupo_ids: list[str] = Field(default_factory=list, description="Categorias inteiras.")
    regioes: list[RegiaoIO]
    disponibilidade: list[JanelaIO]
    portfolio: list[PortfolioIO]
    mei_status: str | None = Field(
        None,
        description=(
            "Só no POST do cadastro: nao_informado | pendente | valido | invalido. Pendente = a "
            "Receita não respondeu; reenvie com PUT /v1/profissional/mei."
        ),
    )
    mei_motivo: str | None = None


class AvaliacaoRecebidaOut(BaseModel):
    id: str | None = None
    nota_geral: int
    nota_decimal: float | None = None
    criterios: dict[str, int] | None = None
    comentario: str | None
    resposta: str | None = None
    etiquetas: list[str]
    criada_em: datetime
    cliente_nome: str | None = Field(
        None, description="Quem avaliou, abreviado (primeiro nome e inicial do último)."
    )
    categoria: str | None = Field(None, description="Categoria do serviço avaliado.")


class EtiquetaTopOut(BaseModel):
    etiqueta: str
    total: int


class PerfilPublicoOut(BaseModel):
    avaliacoes_total: int = Field(0, description="Avaliações publicadas recebidas (12.3).")
    nota_minimo_avaliacoes: int = Field(
        1, description="Abaixo disto a nota vem null (mostre 'novo no Trato')."
    )
    id: str
    nome: str | None
    bio: str | None
    nivel_verificacao: str
    selo_conferido_em: datetime | None = Field(None, description=DESCRICAO_DATA_DO_SELO)
    nota_publica: float | None
    servicos_concluidos: int | None
    taxa_conclusao: int | None = Field(
        None, description="% de serviços encerrados que foram concluídos; nulo sem histórico."
    )
    atende_presencial: bool = True
    atende_remoto: bool = False
    fundador: bool = False
    destaque_ativo: bool = False
    categorias: list[str]
    regioes: list[RegiaoIO]
    disponibilidade: list[JanelaIO]
    portfolio: list[PortfolioIO]
    avaliacoes: list[AvaliacaoRecebidaOut]
    responde_em_faixa: str | None = Field(
        None,
        description=(
            'Selo de resposta real: "no mesmo dia" (mediana até 24 h em 5+ pedidos dos últimos '
            "90 dias) ou nulo. Nunca devolve faixa pior."
        ),
    )
    etiquetas_top: list[EtiquetaTopOut] = Field(
        default_factory=list,
        description="Até 3 elogios mais usados (total desc, depois nome). Só contagem.",
    )
    no_trato_desde: datetime = Field(description="Quando o perfil foi criado.")
    cidades: list[str] = Field(
        default_factory=list, description='Cidades que atende, em texto ("Belo Horizonte/MG").'
    )


# --- Ligações ----------------------------------------------------------------------------


class Modulo:
    """O que as rotas precisam: repositório, catálogo e configuração."""

    def __init__(
        self,
        repo: RepositorioProfissionais,
        catalogo: CatalogoProfissional,
        config: ConfigProfissional,
    ) -> None:
        self.repo, self.catalogo, self.config = repo, catalogo, config


def obter_modulo(request: Request) -> Modulo:
    modulo = getattr(request.app.state, "modulo_profissional", None)
    if modulo is None:
        raise HTTPException(503, "O cadastro de profissionais ainda não foi ligado.")
    return modulo


def registrar_rotas(
    app: FastAPI,
    repo: RepositorioProfissionais | None = None,
    catalogo: CatalogoProfissional | None = None,
) -> None:
    """Liga as rotas. Sem adaptador Postgres, passe `repo`/`catalogo` (ou use os de memória)."""
    app.include_router(router)
    app.include_router(router_publico)
    if repo is not None and catalogo is not None:
        app.state.modulo_profissional = Modulo(repo, catalogo, obter_config_profissional())


def modulo_em_memoria(app: FastAPI) -> Modulo:
    """Só para teste e demonstração local: repositório e catálogo em memória."""
    modulo = Modulo(ProfissionaisEmMemoria(), CatalogoEmMemoria(), obter_config_profissional())
    app.state.modulo_profissional = modulo
    return modulo


# --- Validação ---------------------------------------------------------------------------


def _texto(valor: str | None, campo: str, maximo: int) -> str | None:
    if not valor or not valor.strip():
        return None
    return limpar_texto(valor, campo, maximo, obter_config_seguranca())


def _escolha(
    modulo: Modulo,
    categorias: list[str],
    grupo_ids: list[str] | None,
    grupos_atuais: tuple[str, ...] = (),
) -> tuple[list[str], tuple[str, ...]]:
    """(serviços, grupos escolhidos). Marcar um grupo vincula todos os serviços ativos dele.
    App antigo (sem `grupo_ids`) mantém só os grupos que continuam inteiros na lista."""
    grupos = {g.id: g for g in grupos_do_catalogo(modulo.catalogo)}
    if grupo_ids:
        if not grupos:
            raise HTTPException(503, "A escolha por categoria ainda não está disponível.")
        if any(g not in grupos for g in grupo_ids):
            raise HTTPException(422, "Uma das categorias não existe ou não está ativa.")
        escolhidos = tuple(dict.fromkeys(grupo_ids))
        servicos = [s.id for g in escolhidos for s in grupos[g].servicos]
        return list(dict.fromkeys([*categorias, *servicos])), escolhidos
    mantidos = tuple(
        g
        for g in grupos_atuais
        if g in grupos and {s.id for s in grupos[g].servicos} <= set(categorias)
    )
    return categorias, mantidos


def _categorias(modulo: Modulo, ids: list[str], atuais: tuple[str, ...] = ()) -> tuple[str, ...]:
    unicas = tuple(
        dict.fromkeys(c if c in atuais else servico_atual(modulo.catalogo, c) for c in ids)
    )
    # Com o catálogo em 3 níveis o limite conta por categoria (grupo), não por serviço.
    grupo_de = {s.id: g.id for g in grupos_do_catalogo(modulo.catalogo) for s in g.servicos}
    contadas = len({grupo_de.get(c, c) for c in unicas})
    antes = len({grupo_de.get(c, c) for c in atuais})
    # Edição de perfil (`atuais` preenchido): o limite só bloqueia se o conjunto CRESCE acima dele
    # (perfil antigo com 23 pode reenviar, ou tirar uma). Categoria inativa que o perfil já tinha
    # pode ficar; nova inativa não entra. Cadastro novo (`atuais` vazio): limite e só ativas.
    if contadas > modulo.config.categorias_max and contadas > antes:
        raise HTTPException(
            422,
            f"Categorias: escolha no máximo {modulo.config.categorias_max} "
            f"(você enviou {contadas}). Remova algumas e tente de novo.",
        )
    ativas = modulo.catalogo.categorias_ativas()
    if any(c not in ativas and c not in atuais for c in unicas):
        raise HTTPException(422, "Uma das categorias não existe ou não está ativa.")
    return unicas


def _regioes(modulo: Modulo, itens: list[RegiaoIO]) -> tuple[Regiao, ...]:
    if len(itens) > modulo.config.regioes_max:
        raise HTTPException(422, f"Informe no máximo {modulo.config.regioes_max} regiões.")
    cidades = modulo.catalogo.cidades_ativas()
    saida: dict[tuple[str, str], Regiao] = {}
    for r in itens:
        if r.cidade_id not in cidades:
            raise HTTPException(422, "Uma das cidades não existe ou não está ativa.")
        bairro = _texto(r.bairro, "bairro", 80)
        saida[(r.cidade_id, (bairro or "").lower())] = Regiao(r.cidade_id, bairro)
    return tuple(saida.values())


def _disponibilidade(modulo: Modulo, itens: list[JanelaIO]) -> tuple[JanelaSemanal, ...]:
    if len(itens) > modulo.config.disponibilidade_max:
        raise HTTPException(422, "Janelas de disponibilidade demais.")
    for j in itens:
        if not (_HORA.match(j.inicio) and _HORA.match(j.fim)) or j.fim <= j.inicio:
            raise HTTPException(422, "Horário inválido: use HH:MM e o fim depois do início.")
    return tuple(JanelaSemanal(j.dia_semana, j.inicio, j.fim) for j in itens)


# só os formatos de um id do servidor (32 dígitos ou UUID com hífens nas posições certas)
_REF_DE_ENVIO = re.compile(
    r"\[Foto:([0-9a-f]{32}|[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12})\]"
)


class _NaoConferido(Exception):
    """Não deu para saber se um envio ou uma remoção libera o texto: 503, nada é salvo."""


class _Travado(Exception):
    """Há texto removido em vigor e o pedido cria ou altera texto: 409, nada é salvo."""


def _e_envio_do_proprio(servico, usuario_id: str, ref: str) -> bool:  # type: ignore[no-untyped-def]
    envio = servico.repo.solicitacao(ref, True)  # estrito: falha de leitura sobe
    return (
        envio is not None
        and envio.id.replace("-", "") == ref
        and envio.destino == "portfolio"
        and envio.status == "concluida"
        and str(envio.dono_id).replace("-", "") == usuario_id.replace("-", "")
    )


def _fotos_proprias(
    request: Request, usuario_id: str, itens: list[PortfolioIO], gravados: set[str | None]
) -> Callable[[str], bool]:
    """Confere os envios ANTES da transação (consulta que falha lá dentro a estragaria) e
    devolve a resposta pronta para cada descrição que é exatamente `[Foto:id]`. O que não deu
    para conferir só vira erro se a resposta for mesmo necessária."""
    servico = getattr(request.app.state, "servico_uploads", None)
    respostas: dict[str, bool | None] = {}
    for item in itens:
        descricao = item.descricao or ""
        achado = _REF_DE_ENVIO.fullmatch(descricao)
        if achado is None or descricao in gravados or descricao in respostas:
            continue
        try:
            if servico is None:
                raise _NaoConferido
            respostas[descricao] = _e_envio_do_proprio(
                servico, usuario_id, achado[1].replace("-", "")
            )
        except Exception:  # noqa: BLE001 - sem conferir, não libera
            _log_portfolio.warning("referência de foto não conferida", exc_info=True)
            respostas[descricao] = None

    def foto_propria(descricao: str) -> bool:
        if _REF_DE_ENVIO.fullmatch(descricao) is None:
            return False
        resposta = respostas.get(descricao)
        if resposta is None:  # falhou, ou o perfil mudou entre a conferência e a fila
            raise _NaoConferido
        return resposta

    return foto_propria


class _BioTravada(Exception):
    """Há biografia removida em vigor e o pedido grava outra: 409, nada é salvo."""


def _exigir_bio_liberada(
    contexto: Contexto, usuario_id: str, antes: str | None, depois: str | None
) -> None:
    """21.9: com biografia removida em vigor, só dá para mantê-la ou apagá-la."""
    if not depois or depois == antes:
        return
    try:
        removidas = remocoes_vigentes(contexto, usuario_id, CONTEUDO_BIO)
    except Exception as erro:  # noqa: BLE001 - na dúvida, não libera
        _log_portfolio.warning("trava da biografia não conferida", exc_info=True)
        raise _NaoConferido from erro
    if removidas:
        raise _BioTravada


def _resposta_da_trava(erro: Exception) -> JSONResponse:
    if isinstance(erro, _BioTravada):
        return JSONResponse(
            status_code=409,
            content={
                "detail": "Sua biografia foi removida por violação de direito. Enquanto a "
                "remoção valer, você não pode escrever outra; para discordar, conteste a "
                "medida. Nada foi salvo.",
                "codigo": "bio_travada",
            },
        )
    if isinstance(erro, _Travado):
        return JSONResponse(
            status_code=409,
            content={"detail": _TEXTO_TRAVADO, "codigo": "texto_portfolio_travado"},
        )
    return JSONResponse(
        status_code=503,
        content={
            "detail": "Não foi possível conferir o portfólio agora. Nada foi salvo; tente de novo.",
            "codigo": "indisponivel",
        },
    )


def _portfolio(
    modulo: Modulo,
    itens: list[PortfolioIO],
    gravados: tuple[ItemPortfolio, ...] = (),
    foto_propria: Callable[[str], bool] = lambda _: False,
) -> tuple[ItemPortfolio, ...]:
    """Texto que o perfil já tem, reenviado igual, não passa de novo pela máscara: ela esconderia
    mais um trecho a cada vez e o item deixaria de ser reconhecido como removido (21.9)."""
    if len(itens) > modulo.config.portfolio_max:
        raise HTTPException(422, f"No máximo {modulo.config.portfolio_max} itens no portfólio.")
    titulos = {g.titulo for g in gravados}
    descricoes = {g.descricao for g in gravados if g.descricao}

    def limpo(valor: str | None, campo: str, maximo: int, ja_tem: set[str]) -> str | None:
        return valor if valor in ja_tem else _texto(valor, campo, maximo)

    def descricao(valor: str | None) -> str | None:
        limpa = limpo(valor, "descrição", 600, descricoes)
        # Se o perfil já tem a versão mascarada desta referência, ela fica: dado gravado não se
        # conserta aqui, e o id do item (21.9) não pode mudar num reenvio.
        if limpa != valor and limpa not in descricoes and foto_propria(valor or ""):
            return valor
        return limpa

    return tuple(
        ItemPortfolio(
            limpo(i.titulo, "título", 120, titulos) or "",
            descricao(i.descricao),
        )
        for i in itens
    )


_TEXTO_TRAVADO = (
    "Um texto do seu portfólio foi removido pela equipe. Enquanto a remoção valer, você pode "
    "apagar, reordenar e adicionar fotos, mas não criar nem alterar textos. Veja o aviso nas "
    "suas medidas, onde também dá para contestar. Nada foi salvo."
)


def _exigir_texto_liberado(
    contexto: Contexto,
    usuario_id: str,
    antes: tuple[ItemPortfolio, ...],
    depois: tuple[ItemPortfolio, ...],
    foto_propria: Callable[[str], bool],
) -> None:
    """21.9: com texto removido em vigor, não se cria nem se altera texto. Só quem traz texto
    precisa da conferência; se ela falhar, o texto não entra. Chamar dentro da fila."""
    if not cria_ou_altera_texto(antes, depois, foto_propria):
        return
    try:
        removidos = remocoes_vigentes(contexto, usuario_id, CONTEUDO_TEXTO)
    except Exception as erro:  # noqa: BLE001 - na dúvida, não libera
        _log_portfolio.warning("trava de texto do portfólio não conferida", exc_info=True)
        raise _NaoConferido from erro
    if removidos:
        raise _Travado


def _bio(modulo: Modulo, bio: str | None) -> str | None:
    return _texto(bio, "bio", modulo.config.bio_max_chars)


_ROTULOS_PIX = {
    "cpf": "CPF",
    "cnpj": "CNPJ",
    "email": "E-mail",
    "telefone": "Celular",
    "aleatoria": "Chave aleatória",
}


def _mascarar_chave_pix(tipo_pix: str, chave_pix: str) -> str:
    if tipo_pix == "cpf" and len(chave_pix) == 11:
        return f"***.{chave_pix[3:6]}.{chave_pix[6:9]}-**"
    if tipo_pix == "cnpj" and len(chave_pix) == 14:
        return f"**.{chave_pix[2:5]}.{chave_pix[5:8]}/****-{chave_pix[-2:]}"
    if tipo_pix == "telefone" and len(chave_pix) >= 10:
        return f"({chave_pix[:2]}) *****-{chave_pix[-4:]}"
    if tipo_pix == "email" and "@" in chave_pix:
        parte, dom = chave_pix.split("@", 1)
        return f"{parte[:2]}***@{dom}"
    if len(chave_pix) > 10:
        return f"{chave_pix[:6]}...{chave_pix[-4:]}"
    return chave_pix


def _conta_recebimento_out(conta: ContaRecebimento | None) -> ContaRecebimentoOut:
    if conta is None:
        return ContaRecebimentoOut(cadastrada=False)
    mascarada = _mascarar_chave_pix(conta.tipo_pix, conta.chave_pix)
    rotulo = _ROTULOS_PIX.get(conta.tipo_pix, "Pix")
    resumo = f"Pix ({rotulo}): {mascarada}"
    if (conta.banco_nome or conta.banco_codigo) and conta.agencia and conta.conta:
        banco = conta.banco_nome or f"Banco {conta.banco_codigo}"
        resumo = f"{resumo} · {banco} · Ag. {conta.agencia} · Conta {conta.conta}"
    return ContaRecebimentoOut(
        cadastrada=True,
        tipo_pix=conta.tipo_pix,
        chave_pix=conta.chave_pix,
        chave_pix_mascarada=mascarada,
        banco_codigo=conta.banco_codigo,
        banco_nome=conta.banco_nome,
        agencia=conta.agencia,
        conta=conta.conta,
        tipo_conta=conta.tipo_conta,
        resumo_exibicao=resumo,
        atualizada_em=conta.atualizada_em,
    )


def _limpar_opcional(valor: str | None, maximo: int) -> str | None:
    if valor is None:
        return None
    limpo = " ".join(valor.strip().split())
    return limpo[:maximo] if limpo else None


def _normalizar_conta_recebimento(
    corpo: ContaRecebimentoIn, usuario_id: str, contexto: Contexto
) -> ContaRecebimento:
    bruta = corpo.chave_pix.strip()
    if corpo.tipo_pix == "cpf":
        chave = normalizar_cpf(bruta)
        if not cpf_valido(chave):
            raise HTTPException(422, "Informe um CPF válido (11 dígitos) para a chave Pix.")
        try:
            dados_conta = contexto.conta.dados(usuario_id)
        except Exception as erro:  # noqa: BLE001 - sem conferir o titular, não salva
            _log_portfolio.warning("titular da chave Pix não conferido", exc_info=True)
            raise _NaoConferido from erro
        if dados_conta and dados_conta.cpf_final and chave[-2:] != dados_conta.cpf_final:
            raise HTTPException(422, "A chave Pix de CPF precisa ser do próprio titular da conta.")
        cpfs_memoria = getattr(contexto.usuarios, "_cpfs", None)
        if isinstance(cpfs_memoria, dict):
            cpf_conta = next((c for c, uid in cpfs_memoria.items() if uid == usuario_id), None)
            if cpf_conta and chave != cpf_conta:
                raise HTTPException(
                    422, "A chave Pix de CPF precisa ser do próprio titular da conta."
                )
    elif corpo.tipo_pix == "cnpj":
        chave = re.sub(r"\D", "", bruta)
        if len(chave) != 14 or len(set(chave)) == 1:
            raise HTTPException(422, "Informe um CNPJ válido (14 dígitos) para a chave Pix.")
    elif corpo.tipo_pix == "telefone":
        chave = re.sub(r"\D", "", bruta)
        if chave.startswith("55") and len(chave) in (12, 13):
            chave = chave[2:]
        if len(chave) not in (10, 11):
            raise HTTPException(
                422, "Informe o celular com DDD (10 ou 11 dígitos) para a chave Pix."
            )
    elif corpo.tipo_pix == "email":
        chave = bruta.lower()
        if " " in chave or "@" not in chave or "." not in chave.split("@", 1)[1]:
            raise HTTPException(422, "Informe um e-mail válido para a chave Pix.")
    else:
        chave = bruta
        if " " in chave or len(chave) < 8:
            raise HTTPException(422, "Informe uma chave aleatória válida.")

    banco_codigo = _limpar_opcional(corpo.banco_codigo, 10)
    banco_nome = _limpar_opcional(corpo.banco_nome, 80)
    agencia = _limpar_opcional(corpo.agencia, 12)
    conta = _limpar_opcional(corpo.conta, 24)
    tipo_conta = corpo.tipo_conta
    algum_bancario = any((banco_codigo, banco_nome, agencia, conta, tipo_conta))
    if algum_bancario and not ((banco_nome or banco_codigo) and agencia and conta and tipo_conta):
        raise HTTPException(
            422, "Para salvar dados bancários, informe banco, agência, conta e tipo da conta."
        )
    return ContaRecebimento(
        tipo_pix=corpo.tipo_pix,
        chave_pix=chave,
        banco_codigo=banco_codigo,
        banco_nome=banco_nome,
        agencia=agencia,
        conta=conta,
        tipo_conta=tipo_conta,
        atualizada_em=contexto.agora(),
    )


def _perfil_out(modulo: Modulo, p: PerfilProfissional) -> PerfilProfissionalOut:
    return PerfilProfissionalOut(
        usuario_id=p.usuario_id,
        status=p.status,
        nivel_verificacao=p.nivel_verificacao,
        nivel_verificacao_exigido=modulo.config.nivel_exigido(slugs(modulo.catalogo, p.categorias)),
        bio=p.bio,
        atende_presencial=p.atende_presencial,
        atende_remoto=p.atende_remoto,
        disponivel_agora=p.disponivel_agora,
        conta_recebimento=_conta_recebimento_out(p.conta_recebimento),
        categorias=list(p.categorias),
        grupo_ids=list(p.grupos),
        regioes=[RegiaoIO(cidade_id=r.cidade_id, bairro=r.bairro) for r in p.regioes],
        disponibilidade=[JanelaIO(**vars(j)) for j in p.disponibilidade],
        portfolio=[PortfolioIO(**vars(i)) for i in p.portfolio],
    )


# --- Rotas -------------------------------------------------------------------------------


@router.post(
    "/profissional/cadastro",
    response_model=PerfilProfissionalOut,
    status_code=201,
    dependencies=[Depends(exigir_maioridade)],
    summary="Cadastrar-se como profissional",
    description=(
        "Categorias e cidades precisam estar ativas. O perfil nasce `em_analise`; a verificação "
        "(`/v1/profissional/verificacao`) decide quando ele aparece para os clientes."
    ),
)
def cadastrar(
    corpo: CadastroIn,
    request: Request,
    usuario: Usuario = Depends(_pessoa),
    contexto: Contexto = Depends(obter_contexto),
    modulo: Modulo = Depends(obter_modulo),
) -> PerfilProfissionalOut:
    foto_propria = _fotos_proprias(request, usuario.id, corpo.portfolio, set())
    if not corpo.categorias and not corpo.grupo_ids:
        raise HTTPException(422, "Escolha pelo menos uma categoria.")
    try:
        with contexto.transacao(), modulo.repo.sob_trava(usuario.id):
            if modulo.repo.obter(usuario.id) is not None:
                raise HTTPException(409, "Você já tem cadastro de profissional.")
            servicos, grupos = _escolha(modulo, corpo.categorias, corpo.grupo_ids)
            perfil = PerfilProfissional(
                grupos=grupos,
                usuario_id=usuario.id,
                status="em_analise",
                bio=_bio(modulo, corpo.bio),
                categorias=_categorias(modulo, servicos),
                regioes=_regioes(modulo, corpo.regioes),
                disponibilidade=_disponibilidade(modulo, corpo.disponibilidade),
                portfolio=_portfolio(
                    modulo,
                    corpo.portfolio,
                    foto_propria=foto_propria,
                ),
                criado_em=contexto.agora(),
                atende_presencial=(
                    corpo.atende_presencial
                    if remoto_ligado()
                    else (corpo.atende_presencial or corpo.atende_remoto)
                ),
                atende_remoto=corpo.atende_remoto if remoto_ligado() else False,
            )
            _exigir_alguma_modalidade(perfil)
            _exigir_texto_liberado(contexto, usuario.id, (), perfil.portfolio, foto_propria)
            modulo.repo.salvar(perfil)
    except (_NaoConferido, _Travado) as erro:
        return _resposta_da_trava(erro)
    saida = _perfil_out(modulo, perfil)
    # Depois de gravar o perfil (no Postgres o MEI mora nele). Falha de rede = pendente; nada aqui
    # bloqueia o cadastro: quem decide é a aprovação (409 `mei_obrigatorio`).
    registro = _validar_mei(request, usuario.id, corpo.cnpj)
    if registro is not None:
        saida = saida.model_copy(
            update={"mei_status": registro.mei_status.value, "mei_motivo": registro.mei_motivo}
        )
    return saida


def _validar_mei(request: Request, profissional_id: str, cnpj: str):  # type: ignore[no-untyped-def]
    from trato.api.rotas_mei import servico_mei

    try:
        return servico_mei(request).informar(profissional_id, cnpj)
    except Exception:  # noqa: BLE001 - o cadastro já foi gravado; o MEI segue nao_informado
        logging.getLogger(__name__).warning("MEI do cadastro não validado", exc_info=True)
        return None


def _exigir_alguma_modalidade(perfil: PerfilProfissional) -> None:
    if not (perfil.atende_presencial or perfil.atende_remoto):
        raise HTTPException(422, "Escolha atender presencial, remoto ou os dois.")


def _perfil_do_usuario(modulo: Modulo, usuario: Usuario) -> PerfilProfissional:
    perfil = modulo.repo.obter(usuario.id)
    if perfil is None:
        raise HTTPException(404, "Você ainda não se cadastrou como profissional.")
    return perfil


@router.get("/profissional/perfil", response_model=PerfilProfissionalOut, summary="Meu perfil")
def meu_perfil_profissional(
    usuario: Usuario = Depends(_pessoa), modulo: Modulo = Depends(obter_modulo)
) -> PerfilProfissionalOut:
    return _perfil_out(modulo, _perfil_do_usuario(modulo, usuario))


@router.patch(
    "/profissional/perfil",
    response_model=PerfilProfissionalOut,
    summary="Editar meu perfil (só os campos enviados)",
    description="Status e nível de verificação não se editam aqui: só a equipe os muda.",
)
def editar_perfil(
    corpo: PerfilEditarIn,
    request: Request,
    usuario: Usuario = Depends(_pessoa),
    contexto: Contexto = Depends(obter_contexto),
    modulo: Modulo = Depends(obter_modulo),
) -> PerfilProfissionalOut:
    # os envios são conferidos antes da fila; o perfil é relido dentro dela
    antes = _perfil_do_usuario(modulo, usuario)
    foto_propria = _fotos_proprias(
        request, usuario.id, corpo.portfolio or [], {i.descricao for i in antes.portfolio}
    )
    try:
        with contexto.transacao(), modulo.repo.sob_trava(usuario.id):
            atual = _perfil_do_usuario(modulo, usuario)
            enviados = corpo.model_fields_set
            categorias = atual.categorias
            grupos = atual.grupos
            if corpo.categorias is not None or corpo.grupo_ids is not None:
                servicos, grupos = _escolha(
                    modulo, corpo.categorias or [], corpo.grupo_ids, atual.grupos
                )
                novas = _categorias(modulo, servicos, atual.categorias)
                travado = atual.status == "aprovado" or any(
                    v.status in ("enviada", "em_analise", "aprovada")
                    for v in contexto.verificacoes.da_pessoa(usuario.id)
                )
                # Categoria que o perfil já tinha e hoje está INATIVA não conta como mudança: o app
                # só enxerga as ativas e não a reenvia. Só as ativas são comparadas e a inativa
                # que o perfil tinha é mantida (não some por omissão).
                ativas = modulo.catalogo.categorias_ativas()
                inativas_que_tinha = tuple(c for c in atual.categorias if c not in ativas)
                if travado and {c for c in novas if c in ativas} != {
                    c for c in atual.categorias if c in ativas
                }:
                    raise HTTPException(
                        409,
                        "Suas categorias estão vinculadas à sua verificação e não podem "
                        "ser alteradas.",
                    )
                categorias = novas
                if travado:
                    categorias += tuple(c for c in inativas_que_tinha if c not in novas)
            novo = replace(
                atual,
                bio=_bio(modulo, corpo.bio) if "bio" in enviados else atual.bio,
                categorias=categorias,
                grupos=grupos,
                regioes=_regioes(modulo, corpo.regioes)
                if corpo.regioes is not None
                else atual.regioes,
                disponibilidade=_disponibilidade(modulo, corpo.disponibilidade)
                if corpo.disponibilidade is not None
                else atual.disponibilidade,
                portfolio=_portfolio(
                    modulo,
                    corpo.portfolio,
                    atual.portfolio,
                    foto_propria,
                )
                if corpo.portfolio is not None
                else atual.portfolio,
                atende_presencial=atual.atende_presencial
                if corpo.atende_presencial is None
                else corpo.atende_presencial,
                atende_remoto=(
                    (atual.atende_remoto if corpo.atende_remoto is None else corpo.atende_remoto)
                    if remoto_ligado()
                    else (atual.atende_remoto and corpo.atende_remoto is not False)
                ),
                disponivel_agora=atual.disponivel_agora
                if corpo.disponivel_agora is None
                else corpo.disponivel_agora,
            )
            if (
                not remoto_ligado()
                and corpo.atende_remoto
                and not (novo.atende_presencial or novo.atende_remoto)
            ):
                novo = replace(
                    novo, atende_presencial=atual.atende_presencial
                )  # o pedido foi ignorado
            _exigir_alguma_modalidade(novo)
            _exigir_bio_liberada(contexto, usuario.id, atual.bio, novo.bio)
            if corpo.portfolio is not None:
                _exigir_texto_liberado(
                    contexto, usuario.id, atual.portfolio, novo.portfolio, foto_propria
                )
            modulo.repo.salvar(novo)
    except (_NaoConferido, _Travado, _BioTravada) as erro:
        return _resposta_da_trava(erro)
    return _perfil_out(modulo, novo)


@router.get(
    "/profissional/conta-recebimento",
    response_model=ContaRecebimentoOut,
    summary="Minha conta de recebimento (Pix e dados bancários)",
)
def obter_conta_recebimento(
    usuario: Usuario = Depends(_pessoa),
    modulo: Modulo = Depends(obter_modulo),
) -> ContaRecebimentoOut:
    perfil = _perfil_do_usuario(modulo, usuario)
    return _conta_recebimento_out(perfil.conta_recebimento)


@router.put(
    "/profissional/conta-recebimento",
    response_model=ContaRecebimentoOut,
    summary="Cadastrar ou atualizar conta de recebimento (Pix / banco para repasse)",
)
def salvar_conta_recebimento(
    corpo: ContaRecebimentoIn,
    usuario: Usuario = Depends(_pessoa),
    contexto: Contexto = Depends(obter_contexto),
    modulo: Modulo = Depends(obter_modulo),
) -> ContaRecebimentoOut:
    _perfil_do_usuario(modulo, usuario)  # sem cadastro é 404, antes de validar a chave
    # fora da transação: uma leitura que falha dentro dela aborta a transação no Postgres
    try:
        nova = _normalizar_conta_recebimento(corpo, usuario.id, contexto)
    except _NaoConferido:
        return JSONResponse(
            status_code=503,
            content={
                "detail": "Não foi possível conferir seu CPF agora. Nada foi salvo; tente de novo.",
                "codigo": "indisponivel",
            },
        )
    with contexto.transacao(), modulo.repo.sob_trava(usuario.id):
        # salvar regrava o perfil inteiro: relido na fila, não devolve um portfólio antigo
        atual = _perfil_do_usuario(modulo, usuario)
        modulo.repo.salvar(replace(atual, conta_recebimento=nova))
    auditoria = contexto.extras.get("auditoria")
    if auditoria is not None:
        auditoria.registrar(
            ator_id=usuario.id,
            ator_tipo="profissional",
            acao="profissional.conta_recebimento_atualizada",
            entidade="perfis_profissional",
            entidade_id=usuario.id,
            depois={
                "tipo_pix": nova.tipo_pix,
                "tem_dados_bancarios": bool(nova.conta),
            },
        )
    return _conta_recebimento_out(nova)


def _nome_abreviado(nome: str | None) -> str | None:
    partes = (nome or "").split()
    if not partes:
        return None
    return partes[0] if len(partes) == 1 else f"{partes[0]} {partes[-1][0]}."


# --- Catálogo e busca ----------------------------------------------------------------------


class CategoriaOut(BaseModel):
    id: str
    nome: str
    slug: str
    icone: str | None
    pai_id: str | None
    aceita_remoto: bool = Field(
        False, description="O serviço desta categoria pode ser feito de forma remota."
    )
    garantia_minima_dias: int = Field(
        30, description="Garantia mínima (CDC) que o orçamento desta categoria precisa dar."
    )
    incluido: list[str] = Field(
        default_factory=list,
        description="Itens incluídos nesta categoria (Termos 3.6; vazio se não configurado).",
    )
    nao_incluido: list[str] = Field(
        default_factory=list,
        description="Itens não incluídos nesta categoria (Termos 3.6; vazio se não configurado).",
    )


class CidadeOut(BaseModel):
    id: str
    nome: str
    uf: str


def _datas_dos_selos(contexto: Contexto, perfis: dict[str, str]) -> dict[str, datetime]:
    """{id: data} só de quem exibe o selo. `perfis`: id -> nível de verificação."""
    buscar = getattr(contexto.usuarios, "selos_conferidos_em", None)
    com_selo = [i for i, nivel in perfis.items() if nivel in NIVEIS_VERIFICACAO]
    if buscar is None or not com_selo:
        return {}
    return buscar(com_selo)


class ProfissionalBuscaOut(BaseModel):
    avaliacoes_total: int = Field(0, description="Avaliações publicadas recebidas (12.3).")
    nota_minimo_avaliacoes: int = Field(
        1, description="Abaixo disto a nota vem null (mostre 'novo no Trato')."
    )
    id: str
    nome: str | None = Field(description="Abreviado (primeiro nome e inicial do último).")
    bio: str | None
    nivel_verificacao: str
    selo_conferido_em: datetime | None = Field(None, description=DESCRICAO_DATA_DO_SELO)
    nota_publica: float | None
    servicos_concluidos: int | None
    categorias: list[str] = Field(description="Ids das categorias em que atua (não suspensas).")
    cidades: list[str] = Field(
        default_factory=list, description='Cidades que atende ("Divinópolis/MG").'
    )
    bairros: list[str] = Field(default_factory=list)
    atende_remoto: bool = False
    disponivel_agora: bool = False
    fundador: bool = False
    destaque_indicacao: bool = Field(
        False, description="O destaque por indicação está valendo neste resultado."
    )


class BuscaProfissionaisOut(BaseModel):
    itens: list[ProfissionalBuscaOut]
    pagina: int
    limite: int
    total: int
    tem_mais: bool


@router.get(
    "/catalogo/categorias",
    response_model=list[CategoriaOut],
    summary="Categorias ativas (para o cadastro e a busca)",
    description="Só categorias ativas, na ordem do catálogo. Exige login; não traz dado pessoal.",
)
def catalogo_categorias(
    _: Usuario = Depends(usuario_atual), modulo: Modulo = Depends(obter_modulo)
) -> list[CategoriaOut]:
    antigos = slugs_antigos(modulo.catalogo)
    return [
        CategoriaOut(
            **vars(c),
            garantia_minima_dias=garantia_minima_do_slug(c.slug, antigos.get(c.id, ())),
        )
        for c in modulo.catalogo.categorias_publicas()
    ]


class ItemCatalogoOut(BaseModel):
    id: str
    nome: str
    exige_registro: bool


class ServicoCatalogoOut(BaseModel):
    id: str
    nome: str
    slug: str
    remoto: bool
    presencial: bool
    exige_registro: bool
    itens: list[ItemCatalogoOut]


class GrupoCatalogoOut(BaseModel):
    id: str
    nome: str
    slug: str
    ordem: int
    servicos: list[ServicoCatalogoOut]


class CatalogoOut(BaseModel):
    categorias: list[GrupoCatalogoOut]


@router.get(
    "/catalogo",
    response_model=CatalogoOut,
    summary="Catálogo em 3 níveis: categoria, serviço e item",
    description=(
        "Só ativos. Exige login. Lista vazia = catálogo novo ainda não disponível: use "
        "`/v1/catalogo/categorias`."
    ),
)
def catalogo_completo(
    _: Usuario = Depends(usuario_atual), modulo: Modulo = Depends(obter_modulo)
) -> CatalogoOut:
    return CatalogoOut(categorias=[asdict(g) for g in grupos_do_catalogo(modulo.catalogo)])


@router.get(
    "/catalogo/cidades",
    response_model=list[CidadeOut],
    summary="Cidades ativas (para o cadastro e a busca)",
    description="Só cidades onde o Trato atende, em ordem alfabética. Exige login.",
)
def catalogo_cidades(
    _: Usuario = Depends(usuario_atual), modulo: Modulo = Depends(obter_modulo)
) -> list[CidadeOut]:
    return [CidadeOut(**vars(c)) for c in modulo.catalogo.cidades_publicas()]


def _normalizar(texto: str) -> str:
    return normalizar_busca(texto)


def _categorias_do_servico(modulo: Modulo, servico: str) -> set[str]:
    """Ids das categorias cujo nome ou slug contém o texto (e as filhas delas)."""
    busca = _normalizar(servico)
    if not busca:
        return set()
    todas = modulo.catalogo.categorias_publicas()
    tokens = busca.split()
    achadas = {
        c.id
        for c in todas
        if busca in _normalizar(c.nome)
        or busca in _normalizar(c.slug)
        or all(t in f"{_normalizar(c.nome)} {_normalizar(c.slug)}" for t in tokens)
    }
    for g in grupos_do_catalogo(modulo.catalogo):
        grupo_casa = busca in _normalizar(g.nome)
        achadas |= {
            s.id
            for s in g.servicos
            if grupo_casa or any(busca in _normalizar(i.nome) for i in s.itens)
        }
    return achadas | {c.id for c in todas if c.pai_id in achadas}


def _cidades_nomes_map(modulo: Modulo) -> dict[str, str]:
    return {
        c.id: f"{c.nome}/{c.uf}" if c.uf else c.nome for c in modulo.catalogo.cidades_publicas()
    }


def _categorias_por_tokens(modulo: Modulo, tokens: list[str]) -> frozenset[str]:
    if not tokens:
        return frozenset()
    todas = modulo.catalogo.categorias_publicas()
    achadas = {
        c.id
        for c in todas
        if any(t in _normalizar(c.nome) or t in _normalizar(c.slug) for t in tokens)
    }
    for g in grupos_do_catalogo(modulo.catalogo):
        for s in g.servicos:
            nomes = [_normalizar(g.nome), *(_normalizar(i.nome) for i in s.itens)]
            if any(t in n for t in tokens for n in nomes):
                achadas.add(s.id)
    return frozenset(achadas | {c.id for c in todas if c.pai_id in achadas})


def _faixas_de_categorias(
    modulo: Modulo, palavras: list[str]
) -> tuple[frozenset[str], frozenset[str]]:
    """(diretas, próximas). Próximas: mesma categoria do catálogo ou mãe/filha."""
    todas = modulo.catalogo.categorias_publicas()
    textos = {c.id: f"{_normalizar(c.nome)} {_normalizar(c.slug)}" for c in todas}
    parentes = [{c.id, c.pai_id} for c in todas if c.pai_id]
    for g in grupos_do_catalogo(modulo.catalogo):
        parentes.append({s.id for s in g.servicos})
        for s in g.servicos:
            nomes = [g.nome, *(i.nome for i in s.itens)]
            textos[s.id] = " ".join([textos.get(s.id, ""), *map(_normalizar, nomes)])
    return categorias_por_faixa(palavras, textos, parentes)


def _cidades_por_tokens(modulo: Modulo, tokens: list[str]) -> frozenset[str]:
    if not tokens:
        return frozenset()
    return frozenset(
        c.id
        for c in modulo.catalogo.cidades_publicas()
        if any(t in _normalizar(f"{c.nome} {c.uf}") for t in tokens)
    )


@router.get(
    "/profissionais",
    response_model=BuscaProfissionaisOut,
    summary="Buscar profissionais por texto, serviço, categoria ou região",
    description=(
        "Só profissionais APROVADOS. Sem documento, telefone, e-mail nem endereço; o nome sai "
        "abreviado. `q` procura em categoria, nome abreviado, bio, portfólio, cidade e bairro; "
        "`servico` procura na categoria (sem acento, sem hífen, sem maiúsculas); "
        "`categoria_id` é exato; `cidade_id` e `bairro` filtram a região (quem atende a cidade "
        "toda também entra). Paginada (`pagina` a partir de 1)."
    ),
)
def buscar_profissionais(
    q: Annotated[str | None, Query(min_length=2, max_length=80)] = None,
    servico: Annotated[str | None, Query(min_length=2, max_length=80)] = None,
    categoria_id: Annotated[str | None, Query(max_length=64)] = None,
    cidade_id: Annotated[str | None, Query(max_length=64)] = None,
    bairro: Annotated[str | None, Query(min_length=2, max_length=80)] = None,
    nota_minima: Annotated[float | None, Query(ge=0.0, le=5.0)] = None,
    atende_hoje: Annotated[bool, Query()] = False,
    atende_remoto: Annotated[bool | None, Query()] = None,
    disponivel_agora: Annotated[bool, Query()] = False,
    pagina: Annotated[int, Query(ge=1, le=1000)] = 1,
    limite: Annotated[int, Query(ge=1, le=50)] = 20,
    usuario: Usuario = Depends(_pessoa),
    contexto: Contexto = Depends(obter_contexto),
    modulo: Modulo = Depends(obter_modulo),
) -> BuscaProfissionaisOut:
    categorias: set[str] | None = None
    if servico is not None:
        categorias = _categorias_do_servico(modulo, servico)
    if categoria_id is not None:
        atual = servico_atual(modulo.catalogo, categoria_id)
        categorias = {atual} if categorias is None else categorias & {atual}
    vazio = BuscaProfissionaisOut(itens=[], pagina=pagina, limite=limite, total=0, tem_mais=False)
    if categorias is not None and not categorias:
        return vazio
    tokens_texto = palavras_uteis(_normalizar(q or ""))
    diretas, proximas = _faixas_de_categorias(modulo, tokens_texto)
    filtro = FiltroBusca(
        categorias_diretas=diretas,
        categorias_proximas=proximas,
        itens_removidos=partial(ids_de_textos_removidos, contexto),
        categoria_ids=frozenset(categorias) if categorias is not None else None,
        cidade_id=cidade_id,
        bairro=bairro,
        nota_minima=nota_minima,
        atende_hoje=atende_hoje,
        atende_remoto=atende_remoto,
        disponivel_agora=disponivel_agora,
        texto=q,
        categorias_texto=_categorias_por_tokens(modulo, tokens_texto),
        cidades_texto=_cidades_por_tokens(modulo, tokens_texto),
        excluir_usuario_id=usuario.id,
        excluir_usuario_ids=frozenset(contexto.bloqueios_usuario.bloqueados_por(usuario.id)),
        limite=limite,
        deslocamento=(pagina - 1) * limite,
        ranking=contexto.ranking.config(),
        nota_minimo_avaliacoes=minimo_de_avaliacoes(contexto.config),
        agora=contexto.agora(),
    )
    achados, total = modulo.repo.buscar(filtro, contexto.usuarios.detalhe)
    selos = _datas_dos_selos(contexto, {r.usuario_id: r.nivel_verificacao for r in achados})
    mapa_cidades = _cidades_nomes_map(modulo)
    return BuscaProfissionaisOut(
        itens=[
            ProfissionalBuscaOut(
                id=r.usuario_id,
                nome=_nome_abreviado(r.nome),
                bio=bio_visivel(contexto, r.usuario_id, r.bio),
                nivel_verificacao=r.nivel_verificacao,
                selo_conferido_em=selos.get(r.usuario_id),
                nota_publica=r.nota_publica,
                avaliacoes_total=r.avaliacoes_total,
                nota_minimo_avaliacoes=filtro.nota_minimo_avaliacoes,
                servicos_concluidos=r.servicos_concluidos,
                categorias=list(r.categorias),
                cidades=list(
                    r.cidades
                    or dict.fromkeys(
                        mapa_cidades[reg.cidade_id]
                        for reg in r._regioes_ids
                        if reg.cidade_id in mapa_cidades
                    )
                ),
                bairros=list(r.bairros),
                atende_remoto=r.atende_remoto,
                disponivel_agora=r.disponivel_agora,
                fundador=r.fundador,
                destaque_indicacao=r.destaque_indicacao,
            )
            for r in achados
        ],
        pagina=pagina,
        limite=limite,
        total=total,
        tem_mais=pagina * limite < total,
    )


def _textos_para_os_outros(contexto: Contexto, perfil: PerfilProfissional) -> list[PortfolioIO]:
    """21.9: sem os removidos. Se não der para saber o que foi removido, nenhum texto sai."""
    try:
        itens = textos_visiveis(contexto, perfil.usuario_id, perfil.portfolio)
    except Exception:  # noqa: BLE001 - o resto do perfil continua
        _log_portfolio.warning("textos do portfólio não conferidos", exc_info=True)
        return []
    return [PortfolioIO(**vars(i)) for i in itens]


@router.get(
    "/profissionais/{profissional_id}",
    response_model=PerfilPublicoOut,
    summary="Perfil público do profissional (com as avaliações recebidas)",
    description=(
        "Só profissionais aprovados aparecem. Sem documento, telefone, e-mail, endereço nem "
        "o nome completo; a avaliação não mostra quem avaliou."
    ),
)
def perfil_publico(
    profissional_id: str,
    resposta: Response,
    _: Usuario = Depends(usuario_atual),
    contexto: Contexto = Depends(obter_contexto),
    modulo: Modulo = Depends(obter_modulo),
) -> PerfilPublicoOut:
    perfil = modulo.repo.obter(profissional_id)
    if perfil is None or perfil.status != "aprovado":
        raise HTTPException(404, "Profissional não encontrado.")
    detalhe = contexto.usuarios.detalhe(profissional_id) or PerfilDetalhe(
        profissional_id, None, PapelUsuario.PROFISSIONAL
    )
    recebidas = getattr(contexto.avaliacoes, "recebidas", None)
    avaliacoes = recebidas(profissional_id) if recebidas else ()
    base = _perfil_out(modulo, perfil)
    textos = _textos_para_os_outros(contexto, perfil)
    if textos or base.bio:  # 21.9: texto removido não pode continuar saindo de um cache
        resposta.headers["Cache-Control"] = "no-store"
    nomes = {
        c.id: f"{c.nome}/{c.uf}" if c.uf else c.nome for c in modulo.catalogo.cidades_publicas()
    }
    nomes_categorias = {c.id: c.nome for c in modulo.catalogo.categorias_publicas()}

    def _avaliacao_out(a) -> AvaliacaoRecebidaOut:  # type: ignore[no-untyped-def]
        quem = contexto.usuarios.detalhe(a.avaliador_id)
        dados = contexto.pedidos.dados_do_pedido(a.pedido_id)
        return AvaliacaoRecebidaOut(
            id=a.id,
            nota_geral=a.nota_geral,
            nota_decimal=a.nota_decimal,
            criterios=dict(a.criterios) if a.criterios else None,
            # sem moderação ainda: mesma regra da rota pública (ver a flag)
            comentario=(a.comentario or None) if PERFIL_PUBLICO_EXIBE_COMENTARIO else None,
            resposta=a.resposta,
            etiquetas=list(a.etiquetas),
            criada_em=a.criada_em,
            cliente_nome=_nome_abreviado(quem.nome) if quem else None,
            categoria=nomes_categorias.get(dados.categoria_id) if dados else None,
        )

    nota_publica = detalhe.nota_publica
    if nota_publica is None and hasattr(contexto.avaliacoes, "media_recebida"):
        nota_publica = contexto.avaliacoes.media_recebida(profissional_id)
    minimo = minimo_de_avaliacoes(contexto.config)
    # Depois do cálculo de reserva: abaixo do mínimo nenhuma média sai (12.3).
    nota_publica = nota_visivel(nota_publica, detalhe.avaliacoes_total, minimo)

    return PerfilPublicoOut(
        no_trato_desde=perfil.criado_em,
        cidades=list(
            dict.fromkeys(nomes[r.cidade_id] for r in perfil.regioes if r.cidade_id in nomes)
        ),
        id=perfil.usuario_id,
        nome=_nome_abreviado(detalhe.nome),
        bio=bio_visivel(contexto, perfil.usuario_id, base.bio),
        nivel_verificacao=perfil.nivel_verificacao,
        selo_conferido_em=_datas_dos_selos(
            contexto, {perfil.usuario_id: perfil.nivel_verificacao}
        ).get(perfil.usuario_id),
        nota_publica=nota_publica,
        avaliacoes_total=detalhe.avaliacoes_total,
        nota_minimo_avaliacoes=minimo,
        servicos_concluidos=detalhe.servicos_concluidos,
        taxa_conclusao=detalhe.taxa_conclusao,
        atende_presencial=perfil.atende_presencial,
        atende_remoto=perfil.atende_remoto,
        fundador=perfil.fundador,
        destaque_ativo=bool(
            perfil.destaque_busca_ate and perfil.destaque_busca_ate > contexto.agora()
        ),
        categorias=base.categorias,
        regioes=base.regioes,
        disponibilidade=base.disponibilidade,
        portfolio=textos,
        avaliacoes=[
            _avaliacao_out(a) for a in avaliacoes if a.direcao == "cliente_para_profissional"
        ],
        responde_em_faixa=responde_em_faixa(contexto, profissional_id, contexto.agora()),
        etiquetas_top=etiquetas_top(
            a for a in avaliacoes if a.direcao == "cliente_para_profissional"
        ),
    )


# --- Perfil público SEM login (página web "Cliente fixo") --------------------------------------

router_publico = APIRouter(prefix="/v1/publico", tags=["público"])

NAO_ENCONTRADO_PUBLICO = "Profissional não encontrado."
CACHE_PUBLICO = "public, max-age=60"


class AvaliacaoAnonimaOut(BaseModel):
    nota: int
    criterios: dict[str, int] | None = None
    comentario: str | None = None
    resposta: str | None = None
    data: date


MAX_PORTFOLIO_PUBLICO = 6
MAX_AVALIACOES_PUBLICAS = 5
# Sem moderação ainda: o comentário do cliente NÃO sai na rota pública (vem sempre null).
# Liberar (True) só quando houver moderação dos comentários.
PERFIL_PUBLICO_EXIBE_COMENTARIO = False


class PerfilSitePublicoOut(BaseModel):
    """Só o que qualquer pessoa pode ver. Sem telefone, e-mail, documento, endereço nem banco."""

    id: str = Field(description="O mesmo id da URL.")
    nome: str | None = Field(description='Primeiro nome e inicial do sobrenome ("João C.").')
    foto_url: str | None = Field(None, description="URL curta da foto de perfil; null sem foto.")
    categorias: list[str] = Field(description="Nomes dos serviços oferecidos.")
    nota_media: float | None = Field(description="Nota média (null sem avaliações).")
    avaliacoes_total: int
    nota_minimo_avaliacoes: int = Field(1, description="Abaixo disto `nota_media` vem null.")
    servicos_concluidos: int
    identidade_verificada: bool = Field(description='Selo "Identidade verificada".')
    selo_conferido_em: datetime | None = Field(None, description=DESCRICAO_DATA_DO_SELO)
    cidades: list[str] = Field(description='Cidades que atende ("Belo Horizonte/MG").')
    fundador: bool = False
    sobre: str | None = Field(description='Texto "Sobre", se existir.')
    portfolio: list[str] = Field(
        default_factory=list,
        description="Até 6 URLs assinadas curtas das fotos do portfólio (vazio sem fotos).",
    )
    avaliacoes_recentes: list[AvaliacaoAnonimaOut] = Field(
        default_factory=list, description="Até 5 avaliações recentes de clientes, sem identificar."
    )


def _foto_publica(request: Request, contexto: Contexto, profissional_id: str) -> str | None:
    servico = getattr(request.app.state, "servico_uploads", None)
    if servico is None:
        return None
    try:
        caminho = avatar_visivel(contexto, servico, profissional_id)  # 21.9
        if not caminho:
            return None
        return servico.armazenamento.url_leitura("avatar", caminho, 300)
    except Exception:  # noqa: BLE001 - sem foto o site mostra as iniciais
        return None


def _portfolio_publico(request: Request, contexto: Contexto, profissional_id: str) -> list[str]:
    """URLs curtas das fotos que o profissional já enviou ao portfólio (mais novas primeiro)."""
    servico = getattr(request.app.state, "servico_uploads", None)
    listar = getattr(getattr(servico, "repo", None), "portfolio_do_dono", None)
    if servico is None or listar is None:
        return []

    def url_ou_none(sol) -> str | None:  # type: ignore[no-untyped-def]
        try:
            return servico.armazenamento.url_leitura(sol.bucket, sol.caminho, 300)
        except Exception:  # noqa: BLE001 - uma foto fora do ar não derruba o perfil
            return None

    try:
        removidas = fotos_removidas(contexto, profissional_id)  # 21.9; falhou: nenhuma foto
        urls = [
            url_ou_none(sol)
            for sol in listar(profissional_id, MAX_PORTFOLIO_PUBLICO + len(removidas))
            if sol.id.replace("-", "") not in removidas
        ]
    except Exception:  # noqa: BLE001 - sem portfólio, o site mostra só o resto
        return []
    return [u for u in urls if u][:MAX_PORTFOLIO_PUBLICO]


def _avaliacoes_publicas(contexto: Contexto, profissional_id: str) -> list[AvaliacaoAnonimaOut]:
    """O que o app já mostra no perfil: avaliações de clientes, da mais nova à mais antiga.

    Sem nome, id de pedido ou de cliente nem etiquetas."""
    recebidas = getattr(contexto.avaliacoes, "recebidas", None)
    if recebidas is None:
        return []
    try:
        itens = [a for a in recebidas(profissional_id) if a.direcao == "cliente_para_profissional"]
    except Exception:  # noqa: BLE001 - sem avaliações, o site mostra só o resto
        return []
    itens.sort(key=lambda a: a.criada_em, reverse=True)
    return [
        AvaliacaoAnonimaOut(
            nota=a.nota_geral,
            criterios=dict(a.criterios) if a.criterios else None,
            comentario=(a.comentario or None) if PERFIL_PUBLICO_EXIBE_COMENTARIO else None,
            resposta=a.resposta,
            data=a.criada_em.astimezone(ZoneInfo("America/Sao_Paulo")).date(),
        )
        for a in itens[:MAX_AVALIACOES_PUBLICAS]
    ]


@router_publico.get(
    "/profissionais/{profissional_id}",
    response_model=PerfilSitePublicoOut,
    summary="Perfil público do profissional (sem login)",
    description=(
        "Só profissional aprovado e com conta ativa. Qualquer outro caso (não existe, em análise, "
        "suspenso, bloqueado) responde 404 com a mesma mensagem. Cache de 60 s; sem cookies."
    ),
)
def perfil_publico_site(
    profissional_id: str,
    request: Request,
    resposta: Response,
    contexto: Contexto = Depends(obter_contexto),
    modulo: Modulo = Depends(obter_modulo),
) -> PerfilSitePublicoOut:
    perfil = modulo.repo.obter(profissional_id)
    detalhe = contexto.usuarios.detalhe(profissional_id) if perfil is not None else None
    if (
        perfil is None
        or perfil.status != "aprovado"
        or detalhe is None
        or detalhe.status != "ativo"
        or detalhe.papel is not PapelUsuario.PROFISSIONAL
    ):
        raise HTTPException(404, NAO_ENCONTRADO_PUBLICO)
    nomes_cidades = {
        c.id: f"{c.nome}/{c.uf}" if c.uf else c.nome for c in modulo.catalogo.cidades_publicas()
    }
    nomes_categorias = {c.id: c.nome for c in modulo.catalogo.categorias_publicas()}
    foto_url = _foto_publica(request, contexto, profissional_id)
    portfolio = _portfolio_publico(request, contexto, profissional_id)
    # Com URL assinada não se guarda em cache: foto removida (21.9) não pode continuar saindo.
    resposta.headers["Cache-Control"] = (
        "no-store" if foto_url or portfolio or perfil.bio else CACHE_PUBLICO
    )
    return PerfilSitePublicoOut(
        id=profissional_id,
        nome=_nome_abreviado(detalhe.nome),
        foto_url=foto_url,
        categorias=[nomes_categorias[c] for c in perfil.categorias if c in nomes_categorias],
        nota_media=nota_visivel(
            detalhe.nota_publica,
            detalhe.avaliacoes_total,
            minimo_de_avaliacoes(contexto.config),
        ),
        avaliacoes_total=detalhe.avaliacoes_total,
        nota_minimo_avaliacoes=minimo_de_avaliacoes(contexto.config),
        servicos_concluidos=detalhe.servicos_concluidos or 0,
        identidade_verificada=perfil.nivel_verificacao in NIVEIS_VERIFICACAO,
        selo_conferido_em=_datas_dos_selos(
            contexto, {perfil.usuario_id: perfil.nivel_verificacao}
        ).get(perfil.usuario_id),
        cidades=list(
            dict.fromkeys(
                nomes_cidades[r.cidade_id] for r in perfil.regioes if r.cidade_id in nomes_cidades
            )
        ),
        fundador=perfil.fundador,
        sobre=bio_visivel(contexto, profissional_id, perfil.bio) or None,
        portfolio=portfolio,
        avaliacoes_recentes=_avaliacoes_publicas(contexto, profissional_id),
    )
