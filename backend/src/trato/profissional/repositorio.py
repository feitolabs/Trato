"""Perfil do profissional: dados, interfaces e a versão em memória (não é o armazenamento real).

O adaptador Postgres (`perfis_profissional`, `profissional_categorias`, `profissional_regioes`)
ainda não existe; sem ele ligado, as rotas respondem 503.
"""

from __future__ import annotations

import hashlib
import re
import threading
import unicodedata
import uuid
from collections.abc import Callable, Iterator, Sequence
from contextlib import AbstractContextManager, contextmanager
from dataclasses import dataclass, field, replace
from datetime import UTC, datetime, timedelta
from typing import TYPE_CHECKING, Protocol
from zoneinfo import ZoneInfo

from trato.profissional.nota import MINIMO_PADRAO, nota_visivel
from trato.profissional.ranking import ConfigRanking, pontuacao
from trato.profissional.relevancia import (
    DESTAQUE_MAXIMO_DIAS,
    FAIXA_RESTO,
    faixa,
    nome_casa,
    palavras_uteis,
)

_FUSO_BRASILIA = ZoneInfo("America/Sao_Paulo")
_SEPARADOR_BUSCA = re.compile(r"[^0-9a-zA-Z]+")


def normalizar_busca(texto: str) -> str:
    """Remove acentos e pontuação, mantendo palavras separadas por espaço único."""
    sem_acento = unicodedata.normalize("NFKD", texto or "").encode("ascii", "ignore").decode()
    return " ".join(_SEPARADOR_BUSCA.sub(" ", sem_acento.casefold()).split())


def nome_publico_busca(nome: str | None) -> str:
    """Forma abreviada visível na busca (primeiro nome + inicial do último)."""
    partes = (nome or "").split()
    if not partes:
        return ""
    return partes[0] if len(partes) == 1 else f"{partes[0]} {partes[-1][0]}."


def dia_semana_hoje() -> int:
    return datetime.now(_FUSO_BRASILIA).weekday()


if TYPE_CHECKING:
    from trato.api.repositorios_app import PerfilDetalhe


@dataclass(frozen=True)
class Regiao:
    cidade_id: str
    bairro: str | None = None


@dataclass(frozen=True)
class JanelaSemanal:
    dia_semana: int  # 0 = segunda ... 6 = domingo
    inicio: str  # HH:MM
    fim: str


@dataclass(frozen=True)
class ItemPortfolio:
    titulo: str
    descricao: str | None = None


# Regra da chave: a mesma, caractere por caractere, no Python e no Postgres. Só mudam caixa as
# letras listadas (o `lower` do banco depende do idioma dele); letras de outros alfabetos ficam.
_ACENTOS_SOLTOS = r"[̀-ͯ᪰-᫿᷀-᷿⃐-⃿︠-︯]"
# tudo o que não é letra nem número: ASCII, pontuação, símbolos, invisíveis e emojis
_NEM_LETRA_NEM_NUMERO = (
    r"[\u0001-/:-@[-`{-¿×÷ -⯿"
    r"　-〿︀-︟︰-﹯﻿\U0001F000-\U0001FFFF\U000E0000-\U000E007F]"
)
_MAIUSCULAS = "ABCDEFGHIJKLMNOPQRSTUVWXYZØÆŒŁĐ"
_MINUSCULAS = "abcdefghijklmnopqrstuvwxyzøæœłđ"
# a referência de foto que o app grava na descrição; a máscara de contato pode ter posto um
# "[...]" no meio do id, por isso o miolo aceita colchetes
_REF_DE_FOTO = r"^\[Foto:(.*)\]$"
_TRECHO_ENTRE_COLCHETES = r"\[[^\]]*\]"


def _so_letras_e_numeros(texto: str) -> str:
    solto = re.sub(_ACENTOS_SOLTOS, "", unicodedata.normalize("NFKD", texto))
    solto = solto.replace("ß", "ss").replace("ẞ", "ss")
    solto = solto.translate(str.maketrans(_MAIUSCULAS, _MINUSCULAS))
    return re.sub(_NEM_LETRA_NEM_NUMERO, "", solto)


def _parte(texto: str) -> str:
    """Só sinais (nada sobra): vale o texto exato, para itens diferentes não virarem um só."""
    return _so_letras_e_numeros(texto) or (f"={texto}" if texto else "")


def _chave_do_item(item: ItemPortfolio) -> str:
    descricao = item.descricao or ""
    # fullmatch: o `$` do Python aceitaria uma quebra de linha sobrando; o do banco, não
    foto = re.fullmatch(_REF_DE_FOTO, descricao, re.DOTALL)
    # o app renumera os títulos ("Trabalho 3") ao apagar ou reordenar: com foto, vale só ela
    if foto and _so_letras_e_numeros(re.sub(_TRECHO_ENTRE_COLCHETES, "", foto[1])):
        return "foto:" + _so_letras_e_numeros(foto[1])
    return f"texto:{_parte(item.titulo)}\x1f{_parte(descricao)}"


def id_do_item(item: ItemPortfolio) -> str:
    """Id do item de texto, que não tem um próprio, em formato de UUID. Com referência de foto
    na descrição, sai só dela; senão, do título e da descrição sem acento, caixa, espaço ou
    pontuação. A busca no Postgres calcula o mesmo em SQL (`ID_DO_ITEM_SQL`)."""
    base = _chave_do_item(item).encode()
    return str(uuid.UUID(hashlib.md5(base, usedforsecurity=False).hexdigest()))


def id_da_bio(bio: str) -> str:
    """Id da biografia para a remoção (21.9): sem acento, caixa, espaço ou pontuação."""
    base = f"bio:{_parte(bio)}".encode()
    return str(uuid.UUID(hashlib.md5(base, usedforsecurity=False).hexdigest()))


def _so_letras_e_numeros_sql(expr: str) -> str:
    sem_acento = f"regexp_replace(normalize({expr}, NFKD), '{_ACENTOS_SOLTOS}', '', 'g')"
    sem_eszett = f"replace(replace({sem_acento}, 'ß', 'ss'), 'ẞ', 'ss')"
    minusculo = f"translate({sem_eszett}, '{_MAIUSCULAS}', '{_MINUSCULAS}')"
    return f"regexp_replace({minusculo}, '{_NEM_LETRA_NEM_NUMERO}', '', 'g')"


def _parte_sql(expr: str) -> str:
    return (
        f"coalesce(nullif({_so_letras_e_numeros_sql(expr)}, ''), "
        f"case when {expr} <> '' then '=' || {expr} else '' end)"
    )


def _id_do_item_sql() -> str:
    titulo, descricao = "coalesce(item->>'titulo', '')", "coalesce(item->>'descricao', '')"
    miolo = f"substring({descricao} from '{_REF_DE_FOTO}')"
    sem_colchetes = f"regexp_replace({miolo}, '{_TRECHO_ENTRE_COLCHETES}', '', 'g')"
    return (
        f"md5(case when {_so_letras_e_numeros_sql(sem_colchetes)} <> '' "
        f"then 'foto:' || {_so_letras_e_numeros_sql(miolo)} "
        f"else 'texto:' || {_parte_sql(titulo)} || chr(31) || {_parte_sql(descricao)} end)::uuid"
    )


# o mesmo cálculo de `id_do_item`, sobre um elemento `item` de `perfis_profissional.portfolio`
ID_DO_ITEM_SQL = _id_do_item_sql()
# o mesmo cálculo de `id_da_bio`
_BIO_SQL = "coalesce(p.bio, '')"
ID_DA_BIO_SQL = f"md5('bio:' || {_parte_sql(_BIO_SQL)})::uuid"


@dataclass(frozen=True)
class ContaRecebimento:
    """Conta de liquidação / chave Pix do profissional para recebimento de repasses (D15)."""

    tipo_pix: str  # cpf | cnpj | email | telefone | aleatoria
    chave_pix: str
    banco_codigo: str | None = None
    banco_nome: str | None = None
    agencia: str | None = None
    conta: str | None = None
    tipo_conta: str | None = None  # corrente | poupanca
    atualizada_em: datetime | None = None


class LimiteFundadoresErro(Exception):
    """Limite máximo de profissionais com Selo Fundador atingido."""


class TabelaIndisponivelErro(Exception):
    """Coluna ou tabela ainda não aplicada no banco."""


@dataclass(frozen=True)
class PerfilProfissional:
    usuario_id: str
    status: str  # em_analise | aprovado | recusado | suspenso
    bio: str | None
    categorias: tuple[str, ...]  # ids de categoria
    regioes: tuple[Regiao, ...]
    disponibilidade: tuple[JanelaSemanal, ...]
    portfolio: tuple[ItemPortfolio, ...]
    criado_em: datetime
    nivel_verificacao: str = "basico"
    # O que o profissional atende. Padrão = só presencial (como os cadastros anteriores).
    atende_presencial: bool = True
    atende_remoto: bool = False
    disponivel_agora: bool = False
    conta_recebimento: ContaRecebimento | None = None
    fundador: bool = False
    fundador_em: datetime | None = None
    destaque_busca_ate: datetime | None = None
    grupos: tuple[str, ...] = ()  # categorias inteiras escolhidas (ids de grupo)


@dataclass(frozen=True)
class CategoriaPublica:
    id: str
    nome: str
    slug: str
    icone: str | None = None
    pai_id: str | None = None
    aceita_remoto: bool = False  # o admin liga por categoria; padrão: só presencial
    incluido: tuple[str, ...] = ()
    nao_incluido: tuple[str, ...] = ()


@dataclass(frozen=True)
class ItemCatalogo:
    id: str
    nome: str
    exige_registro: bool = False  # o app mostra o aviso; o Trato não confere o registro


@dataclass(frozen=True)
class ServicoCatalogo:
    """Uma linha de `categorias` dentro do catálogo em 3 níveis."""

    id: str
    nome: str
    slug: str
    remoto: bool = False
    presencial: bool = True
    itens: tuple[ItemCatalogo, ...] = ()
    exige_registro: bool = False


@dataclass(frozen=True)
class GrupoCatalogo:
    """A "Categoria" da tela (`categoria_grupos`)."""

    id: str
    nome: str
    slug: str
    ordem: int = 0
    servicos: tuple[ServicoCatalogo, ...] = ()


def grupos_do_catalogo(catalogo: object) -> list[GrupoCatalogo]:
    """Vazio = catálogo ainda sem grupos (migration não aplicada)."""
    ler = getattr(catalogo, "grupos_publicos", None)
    return list(ler()) if ler else []


def servico_atual(catalogo: CatalogoProfissional, categoria_id: str) -> str:
    """App antigo: id de categoria desativada vira o serviço novo (`categoria_mapeamento`)."""
    ler = getattr(catalogo, "mapa_antigas", None)
    novo = ler().get(categoria_id) if ler else None
    if novo is None or categoria_id in catalogo.categorias_ativas():
        return categoria_id
    return novo


def pedido_exige_registro(
    catalogo: object, categoria_id: str, item_ids: Sequence[str] = ()
) -> bool:
    """O serviço do pedido ou algum item escolhido pode exigir registro profissional."""
    return any(
        s.exige_registro or any(i.exige_registro for i in s.itens if i.id in item_ids)
        for g in grupos_do_catalogo(catalogo)
        for s in g.servicos
        if categoria_id in (s.id, s.slug)
    )


@dataclass(frozen=True)
class CidadePublica:
    id: str
    nome: str
    uf: str


@dataclass(frozen=True)
class FiltroBusca:
    """Filtros da busca de profissionais. Só profissionais APROVADOS entram, sempre."""

    categoria_ids: frozenset[str] | None = None  # None = qualquer categoria
    cidade_id: str | None = None
    bairro: str | None = None  # quem atende a cidade toda (sem bairro) também entra
    nota_minima: float | None = None
    atende_hoje: bool = False
    atende_remoto: bool | None = None
    disponivel_agora: bool = False
    texto: str | None = None
    # Preenchidos pela rota quando há `texto` para permitir casar categoria/cidade em memória.
    categorias_texto: frozenset[str] = field(default_factory=frozenset)
    cidades_texto: frozenset[str] = field(default_factory=frozenset)
    # Faixas de relevância do `texto` (a rota calcula pelo catálogo).
    categorias_diretas: frozenset[str] = field(default_factory=frozenset)
    categorias_proximas: frozenset[str] = field(default_factory=frozenset)
    excluir_usuario_id: str | None = None
    excluir_usuario_ids: frozenset[str] = frozenset()
    limite: int = 20
    deslocamento: int = 0
    # Pesos do ranking (vêm da tabela `ranking_config`, lida pela rota).
    ranking: ConfigRanking = field(default_factory=ConfigRanking)
    # Termos 12.3: abaixo disto a nota não aparece, não filtra e não ordena.
    nota_minimo_avaliacoes: int = MINIMO_PADRAO
    # ids dos textos de portfólio removidos do profissional (21.9). Preenchido, a busca ignora
    # esses textos (a memória chama a função; o Postgres filtra em SQL)
    itens_removidos: Callable[[str], set[str]] | None = None
    agora: datetime | None = None


@dataclass(frozen=True)
class ResultadoBusca:
    """Só o que a lista mostra: nada de documento, telefone, e-mail nem endereço."""

    usuario_id: str
    nome: str | None  # completo; a rota abrevia
    bio: str | None
    nivel_verificacao: str
    nota_publica: float | None
    servicos_concluidos: int | None
    categorias: tuple[str, ...]
    cidades: tuple[str, ...] = ()
    bairros: tuple[str, ...] = ()
    atende_remoto: bool = False
    disponivel_agora: bool = False
    fundador: bool = False
    destaque_indicacao: bool = False  # o destaque valeu NESTE resultado
    _regioes_ids: tuple[Regiao, ...] = ()
    _portfolio_texto: str = ""
    avaliacoes_total: int = 0


class RepositorioProfissionais(Protocol):
    def sob_trava(self, usuario_id: str) -> AbstractContextManager[None]:
        """Fila por profissional para o perfil: quem salva e quem remove texto (21.9) lê,
        confere e grava um de cada vez. Usar dentro de `contexto.transacao()` e reler DENTRO."""

    def obter(self, usuario_id: str) -> PerfilProfissional | None: ...

    def salvar(self, perfil: PerfilProfissional) -> None: ...

    def buscar(
        self, filtro: FiltroBusca, detalhe: Callable[[str], PerfilDetalhe | None]
    ) -> tuple[list[ResultadoBusca], int]:
        """(página, total). Ordem: melhor nota, mais serviços, id. `detalhe` dá nome e nota
        para quem não os guarda (a versão Postgres lê tudo na própria consulta)."""


class CatalogoProfissional(Protocol):
    def categorias_ativas(self) -> dict[str, str]:
        """id -> slug das categorias ATIVAS."""

    def cidades_ativas(self) -> set[str]: ...

    def categorias_publicas(self) -> list[CategoriaPublica]:
        """Categorias ativas, na ordem do catálogo."""

    def cidades_publicas(self) -> list[CidadePublica]:
        """Cidades ativas, em ordem alfabética."""


_PESO_VERIFICACAO = {
    "verificado_plus": 0,
    "verificado": 1,
    "basico": 2,
}


def _correspondencia_texto(
    p: PerfilProfissional,
    nome: str | None,
    filtro: FiltroBusca,
) -> int:
    """Devolve 0 se não há busca textual, >0 para relevância ou -1 se não casa."""
    tokens = palavras_uteis(normalizar_busca(filtro.texto or ""))
    if not tokens:
        return 0
    nome_pub = normalizar_busca(nome_publico_busca(nome))
    removidos = filtro.itens_removidos(p.usuario_id) if filtro.itens_removidos else set()
    saiu = bool(p.bio) and id_da_bio(p.bio) in removidos  # 21.9
    bio = normalizar_busca("" if saiu else p.bio or "")
    portfolio = " ".join(
        normalizar_busca(f"{i.titulo} {i.descricao or ''}")
        for i in p.portfolio
        if id_do_item(i) not in removidos  # 21.9: o removido não faz o perfil aparecer
    )
    bairros = " ".join(normalizar_busca(r.bairro or "") for r in p.regioes)
    cat_casa = bool(filtro.categorias_texto & set(p.categorias))
    cid_casa = any(r.cidade_id in filtro.cidades_texto for r in p.regioes)

    pontos = 0
    for tok in tokens:
        acertou = False
        if tok in nome_pub:
            pontos += 3
            acertou = True
        if cat_casa or tok in bio or tok in portfolio:
            pontos += 2
            acertou = True
        if cid_casa or (bairros and tok in bairros):
            pontos += 1
            acertou = True
        if not acertou:
            return -1
    return pontos


def _match_exato_bairro(p: PerfilProfissional, filtro: FiltroBusca) -> bool:
    bairro = normalizar_busca(filtro.bairro or "")
    if not bairro:
        return False
    return any(
        (filtro.cidade_id is None or r.cidade_id == filtro.cidade_id)
        and r.bairro is not None
        and normalizar_busca(r.bairro) == bairro
        for r in p.regioes
    )


class ProfissionaisEmMemoria:
    def __init__(self) -> None:
        self._itens: dict[str, PerfilProfissional] = {}
        self._destaques_indicacao: dict[str, tuple[str, datetime]] = {}
        self._filas: dict[str, threading.RLock] = {}
        self._guarda_filas = threading.Lock()

    @contextmanager
    def sob_trava(self, usuario_id: str) -> Iterator[None]:
        with self._guarda_filas:
            fila = self._filas.setdefault(usuario_id, threading.RLock())
        with fila:
            yield

    def obter(self, usuario_id: str) -> PerfilProfissional | None:
        return self._itens.get(usuario_id)

    def salvar(self, perfil: PerfilProfissional) -> None:
        self._itens[perfil.usuario_id] = perfil

    def listar_disponiveis_agora(self) -> list[PerfilProfissional]:
        """Profissionais aprovados com o modo 'Disponível agora' ativo."""
        return [p for p in self._itens.values() if p.status == "aprovado" and p.disponivel_agora]

    def listar_elegiveis_para_pedido(
        self,
        categoria_id: str,
        cidade_id: str | None,
        *,
        remoto: bool = False,
        excluir_usuario_ids: tuple[str, ...] = (),
        limite: int = 20,
        detalhe: Callable[[str], PerfilDetalhe | None] | None = None,
        nota_minimo_avaliacoes: int = MINIMO_PADRAO,
    ) -> list[str]:
        """Profissionais aprovados e ativos elegíveis para aviso de pedido comum.

        Ordenados por `nota_publica` decrescente (nulos por último) e `usuario_id` crescente."""
        if limite <= 0 or (not remoto and not cidade_id):
            return []
        excluidos = set(excluir_usuario_ids)
        candidatos: list[tuple[tuple[bool, float, str], str]] = []
        for p in self._itens.values():
            if p.status != "aprovado" or p.usuario_id in excluidos:
                continue
            if categoria_id not in p.categorias:
                continue
            if remoto:
                if not p.atende_remoto:
                    continue
            elif not any(r.cidade_id == cidade_id for r in p.regioes):
                continue
            d = detalhe(p.usuario_id) if detalhe is not None else None
            if d is not None and d.status != "ativo":
                continue
            nota = (
                nota_visivel(d.nota_publica, d.avaliacoes_total, nota_minimo_avaliacoes)
                if d is not None
                else None
            )
            candidatos.append(((nota is None, -(nota or 0.0), p.usuario_id), p.usuario_id))
        candidatos.sort(key=lambda item: item[0])
        return [uid for _, uid in candidatos[:limite]]

    def resumo_fundadores(self, limite: int = 50) -> tuple[int, int]:
        total = sum(1 for p in self._itens.values() if p.fundador)
        return total, limite

    def definir_fundador(
        self, usuario_id: str, fundador: bool, agora: datetime, *, limite: int = 50
    ) -> PerfilProfissional:
        atual = self._itens.get(usuario_id)
        if atual is None:
            raise LookupError("Profissional não encontrado.")
        if fundador and not atual.fundador:
            outros = sum(1 for uid, p in self._itens.items() if p.fundador and uid != usuario_id)
            if outros >= limite:
                raise LimiteFundadoresErro(f"Limite de {limite} fundadores atingido.")
        # Conceder de novo preserva a data original; retirar o selo limpa.
        concedido_em = (atual.fundador_em or agora) if fundador else None
        novo = replace(atual, fundador=fundador, fundador_em=concedido_em)
        self._itens[usuario_id] = novo
        return novo

    def conceder_destaque_indicacao(
        self,
        indicador_usuario_id: str,
        indicado_usuario_id: str,
        agora: datetime,
        *,
        dias: int = 7,
        maximo_dias: int = DESTAQUE_MAXIMO_DIAS,
    ) -> datetime | None:
        if indicado_usuario_id in self._destaques_indicacao:
            return None
        atual = self._itens.get(indicador_usuario_id)
        if atual is None:
            return None
        base_dt = (
            atual.destaque_busca_ate
            if atual.destaque_busca_ate is not None and atual.destaque_busca_ate > agora
            else agora
        )
        novo_ate = min(base_dt + timedelta(days=dias), agora + timedelta(days=maximo_dias))
        self._itens[indicador_usuario_id] = replace(atual, destaque_busca_ate=novo_ate)
        self._destaques_indicacao[indicado_usuario_id] = (indicador_usuario_id, novo_ate)
        return novo_ate

    def buscar(
        self, filtro: FiltroBusca, detalhe: Callable[[str], PerfilDetalhe | None]
    ) -> tuple[list[ResultadoBusca], int]:
        agora = filtro.agora or datetime.now(UTC)
        hoje = dia_semana_hoje() if filtro.atende_hoje else None
        ranqueados: list[tuple[tuple[object, ...], ResultadoBusca]] = []
        for p in self._itens.values():
            if p.status != "aprovado":
                continue
            if filtro.excluir_usuario_id and p.usuario_id == filtro.excluir_usuario_id:
                continue
            if filtro.excluir_usuario_ids and p.usuario_id in filtro.excluir_usuario_ids:
                continue
            if filtro.categoria_ids is not None and not filtro.categoria_ids & set(p.categorias):
                continue
            if filtro.atende_remoto is not None and p.atende_remoto != filtro.atende_remoto:
                continue
            if filtro.disponivel_agora and not p.disponivel_agora:
                continue
            sem_regiao = not _atende(p, filtro)
            if sem_regiao and p.regioes:  # sem região cadastrada não é excluído
                continue
            if hoje is not None and not any(j.dia_semana == hoje for j in p.disponibilidade):
                continue
            d = detalhe(p.usuario_id)
            nome = d.nome if d else None
            pontos_texto = _correspondencia_texto(p, nome, filtro)
            if pontos_texto < 0:
                continue
            nota = (
                nota_visivel(d.nota_publica, d.avaliacoes_total, filtro.nota_minimo_avaliacoes)
                if d
                else None
            )
            if filtro.nota_minima is not None and (nota is None or nota < filtro.nota_minima):
                continue
            bairros = tuple(
                dict.fromkeys(r.bairro.strip() for r in p.regioes if r.bairro and r.bairro.strip())
            )
            destaque_ativo = bool(p.destaque_busca_ate and p.destaque_busca_ate > agora)
            palavras = palavras_uteis(normalizar_busca(filtro.texto or ""))
            nome_pub = normalizar_busca(nome_publico_busca(nome))
            relevancia = faixa(
                palavras,
                nome_pub,
                p.categorias,
                filtro.categorias_diretas,
                filtro.categorias_proximas,
            )
            destacado = destaque_ativo and relevancia < FAIXA_RESTO and not sem_regiao
            resultado = ResultadoBusca(
                p.usuario_id,
                nome,
                p.bio,
                p.nivel_verificacao,
                nota,
                d.servicos_concluidos if d else None,
                p.categorias,
                bairros=bairros,
                atende_remoto=p.atende_remoto,
                disponivel_agora=p.disponivel_agora,
                fundador=p.fundador,
                destaque_indicacao=destacado,
                _regioes_ids=p.regioes,
                avaliacoes_total=d.avaliacoes_total if d else 0,
            )
            concluidos = d.servicos_concluidos if d and d.servicos_concluidos else 0
            nota_composta = pontuacao(
                nota=nota,
                avaliacoes=d.avaliacoes_total if d else 0,
                concluidos=concluidos,
                nivel_verificacao=p.nivel_verificacao,
                disponivel_agora=p.disponivel_agora,
                cfg=filtro.ranking,
            )
            chave = (
                relevancia,
                sem_regiao,
                not destacado,
                not nome_casa(palavras, nome_pub),
                -pontos_texto,
                -nota_composta,
                -concluidos,
                not _match_exato_bairro(p, filtro),
                _PESO_VERIFICACAO.get(p.nivel_verificacao, 9),
                not bool((p.bio or "").strip()),
                p.usuario_id,
            )
            ranqueados.append((chave, resultado))
        ranqueados.sort(key=lambda par: par[0])
        achados = [par[1] for par in ranqueados]
        return achados[filtro.deslocamento : filtro.deslocamento + filtro.limite], len(achados)


def _atende(p: PerfilProfissional, filtro: FiltroBusca) -> bool:
    if filtro.cidade_id is None and filtro.bairro is None:
        return True
    bairro = normalizar_busca(filtro.bairro or "")
    for r in p.regioes:
        if filtro.cidade_id is not None and r.cidade_id != filtro.cidade_id:
            continue
        if bairro and r.bairro is not None and normalizar_busca(r.bairro) != bairro:
            continue
        return True
    return False


@dataclass
class CatalogoEmMemoria:
    categorias: dict[str, str] = field(default_factory=dict)
    cidades: set[str] = field(default_factory=set)
    # Opcionais (a demonstração local): nome e UF; sem eles usa o slug / o id.
    nomes: dict[str, str] = field(default_factory=dict)
    ufs: dict[str, str] = field(default_factory=dict)
    incluido: dict[str, Sequence[str]] = field(default_factory=dict)
    nao_incluido: dict[str, Sequence[str]] = field(default_factory=dict)
    grupos: list[GrupoCatalogo] = field(default_factory=list)
    mapeamento: dict[str, str] = field(default_factory=dict)  # antiga -> serviço novo

    def mapa_antigas(self) -> dict[str, str]:
        return dict(self.mapeamento)

    antigos: dict[str, tuple[str, ...]] = field(default_factory=dict)  # serviço -> slugs antigos

    def slugs_antigos(self) -> dict[str, tuple[str, ...]]:
        return dict(self.antigos)

    inativas: dict[str, str] = field(default_factory=dict)  # id -> slug

    def slug_de(self, categoria_id: str) -> str | None:
        return self.categorias.get(categoria_id) or self.inativas.get(categoria_id)

    def grupos_publicos(self) -> list[GrupoCatalogo]:
        return list(self.grupos)

    def categorias_ativas(self) -> dict[str, str]:
        return dict(self.categorias)

    def cidades_ativas(self) -> set[str]:
        return set(self.cidades)

    def categorias_publicas(self) -> list[CategoriaPublica]:
        return [
            CategoriaPublica(
                i,
                self.nomes.get(i, slug),
                slug,
                incluido=tuple(self.incluido.get(i, ())),
                nao_incluido=tuple(self.nao_incluido.get(i, ())),
            )
            for i, slug in sorted(
                self.categorias.items(),
                key=lambda kv: (normalizar_busca(self.nomes.get(kv[0], kv[1])), kv[0]),
            )
        ]

    def cidades_publicas(self) -> list[CidadePublica]:
        return sorted(
            (CidadePublica(i, self.nomes.get(i, i), self.ufs.get(i, "")) for i in self.cidades),
            key=lambda c: (c.nome, c.id),
        )


def slugs_antigos(catalogo: object) -> dict[str, tuple[str, ...]]:
    """Serviço novo -> slugs das categorias antigas que viraram ele."""
    ler = getattr(catalogo, "slugs_antigos", None)
    return ler() if ler else {}


def slugs(catalogo: CatalogoProfissional, ids: Sequence[str]) -> list[str]:
    """Slugs dos serviços e os antigos deles: regra por slug antigo continua valendo."""
    ativas = catalogo.categorias_ativas()
    antigos = slugs_antigos(catalogo)
    return [s for i in ids if i in ativas for s in (ativas[i], *antigos.get(i, ()))]
