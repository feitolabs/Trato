"""Foto de portfólio removida por violar direito autoral ou de imagem (Termos 21.9).

A remoção é uma medida `remocao_conteudo` apontando para o envio: enquanto não for revertida, a
foto não é entregue por nenhuma rota. O arquivo fica guardado (prova para a contestação da 20.5);
reverter a medida devolve a foto.
"""

from __future__ import annotations

import uuid
from collections.abc import Sequence

from trato.api.contexto import Contexto
from trato.persistencia.medidas import Medida
from trato.profissional.repositorio import ItemPortfolio, id_do_item

TIPO_MEDIDA = "remocao_conteudo"
CONTEUDO_FOTO = "portfolio_foto"
CONTEUDO_TEXTO = "portfolio_texto"


def mesmo_id(a: object, b: object) -> bool:
    return str(a).replace("-", "") == str(b).replace("-", "")


def remocoes_vigentes(
    contexto: Contexto, profissional_id: str, conteudo_tipo: str = CONTEUDO_FOTO
) -> dict[str, Medida]:
    """Por id do conteúdo (sem hífen), a medida que o mantém removido. Sem a tabela de medidas
    nada foi removido; falha ao ler sobe para quem chama, que não deve mostrar o conteúdo."""
    if not contexto.medidas.disponivel():
        return {}
    medidas = contexto.medidas.remocoes_de_conteudo(profissional_id, conteudo_tipo)
    return {str(m.conteudo_id).replace("-", ""): m for m in medidas if m.conteudo_id}


def textos_visiveis(
    contexto: Contexto, profissional_id: str, itens: Sequence[ItemPortfolio]
) -> list[ItemPortfolio]:
    """Os itens de texto que outras pessoas podem ver."""
    if not itens:
        return []
    removidos = remocoes_vigentes(contexto, profissional_id, CONTEUDO_TEXTO)
    return [i for i in itens if id_do_item(i).replace("-", "") not in removidos]


def ids_de_textos_removidos(contexto: Contexto, profissional_id: str) -> set[str]:
    """Para a busca: ids como `id_do_item` os devolve (com hífen)."""
    achados = remocoes_vigentes(contexto, profissional_id, CONTEUDO_TEXTO)
    return {str(uuid.UUID(chave)) for chave in achados}


def fotos_removidas(contexto: Contexto, profissional_id: str) -> set[str]:
    """Ids (sem hífen) das fotos removidas."""
    return set(remocoes_vigentes(contexto, profissional_id))
