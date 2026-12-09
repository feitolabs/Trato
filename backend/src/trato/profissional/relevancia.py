"""Relevância da busca: o destaque por indicação só reordena quem é relevante.

Faixas (vêm antes do destaque): 0 = faz o serviço ou item buscado, ou o nome digitado é o dele;
1 = categoria próxima; 2 = o resto, sem destaque.
"""

from __future__ import annotations

from collections.abc import Iterable, Sequence
from typing import Any

FAIXA_DIRETA, FAIXA_PROXIMA, FAIXA_RESTO = 0, 1, 2
# Teto do destaque acumulado; a tabela de configuração pode baixar, nunca passar disto.
CHAVE_DESTAQUE_MAXIMO = "destaque_busca_maximo_dias"
DESTAQUE_MAXIMO_DIAS = 30

# Palavras que não dizem qual é o serviço (já sem acento, como sai de `normalizar_busca`).
PALAVRAS_GENERICAS = frozenset(
    "a o e as os um uma de da do das dos em no na nos nas ao aos por para pra pro com sem que "
    "meu minha preciso quero fazer colocar troca trocar conserto consertar reparo reparar "
    "arrumar instalacao instalar manutencao servico servicos".split()
)


def palavras_uteis(texto_normalizado: str) -> list[str]:
    """Sem as genéricas. Se só sobrarem genéricas, vale o que foi digitado."""
    todas = texto_normalizado.split()
    return [p for p in todas if p not in PALAVRAS_GENERICAS] or todas


def _casa(palavra: str, termos: Sequence[str]) -> bool:
    return any(t.startswith(palavra) for t in termos)  # começo de palavra: "ar" não é "reparo"


def nome_casa(palavras: Sequence[str], nome_normalizado: str) -> bool:
    termos = nome_normalizado.split()
    return bool(palavras) and all(_casa(p, termos) for p in palavras)


def categorias_por_faixa(
    palavras: Sequence[str],
    textos: dict[str, str],  # serviço -> nome, slug, categoria e itens (normalizados)
    parentes: Iterable[Iterable[str]] = (),  # conjuntos de serviços próximos entre si
) -> tuple[frozenset[str], frozenset[str]]:
    """(diretas, próximas). Direta: um mesmo serviço cobre todas as palavras."""
    if not palavras:
        return frozenset(), frozenset()
    termos = {i: t.split() for i, t in textos.items()}
    diretas = {i for i, t in termos.items() if all(_casa(p, t) for p in palavras)}
    proximas = {i for i, t in termos.items() if any(_casa(p, t) for p in palavras)}
    for grupo in map(set, parentes):
        if grupo & diretas:
            proximas |= grupo
    return frozenset(diretas), frozenset(proximas - diretas)


def faixa(
    palavras: Sequence[str],
    nome_normalizado: str,
    categorias: Iterable[str],
    diretas: frozenset[str],
    proximas: frozenset[str],
) -> int:
    if not palavras or nome_casa(palavras, nome_normalizado):
        return FAIXA_DIRETA  # sem texto, o filtro já escolheu quem é relevante
    feitas = set(categorias)
    if feitas & diretas:
        return FAIXA_DIRETA
    return FAIXA_PROXIMA if feitas & proximas else FAIXA_RESTO


def maximo_de_destaque(config: Any) -> int:
    try:
        valor = config.parametro_inteiro(CHAVE_DESTAQUE_MAXIMO)
    except Exception:  # noqa: BLE001 - sem a configuração, vale o padrão
        return DESTAQUE_MAXIMO_DIAS
    if not isinstance(valor, int):
        return DESTAQUE_MAXIMO_DIAS
    return max(0, min(valor, DESTAQUE_MAXIMO_DIAS))
