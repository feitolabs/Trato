"""Foto de portfólio removida por violar direito autoral ou de imagem (Termos 21.9).

A remoção é uma medida `remocao_conteudo` apontando para o envio: enquanto não for revertida, a
foto não é entregue por nenhuma rota. O arquivo fica guardado (prova para a contestação da 20.5);
reverter a medida devolve a foto.
"""

from __future__ import annotations

import logging
import re
import uuid
from collections.abc import Callable, Sequence
from typing import Any

from trato.api.contexto import Contexto
from trato.persistencia.medidas import Medida
from trato.profissional.repositorio import ItemPortfolio, id_da_bio, id_do_item

log = logging.getLogger("trato.medidas")

TIPO_MEDIDA = "remocao_conteudo"
CONTEUDO_FOTO = "portfolio_foto"
CONTEUDO_TEXTO = "portfolio_texto"
CONTEUDO_AVATAR = "foto_perfil"  # conteudo_id: o envio
CONTEUDO_BIO = "bio"  # conteudo_id: `id_da_bio`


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


# o título que o app põe em cada foto (pela posição)
_TITULO_DO_APP = re.compile(r"Trabalho [1-9][0-9]{0,2}")


def cria_ou_altera_texto(
    antes: Sequence[ItemPortfolio],
    depois: Sequence[ItemPortfolio],
    foto_propria: Callable[[str], bool],
) -> bool:
    """O portfólio novo cria ou altera texto? Só passa: item que já estava, com o mesmo título e
    descrição (apagar e reordenar); o mesmo, só renumerado pelo app para "Trabalho N", sem mudar
    o id (21.9) nem a descrição; e foto nova, enviada pelo próprio usuário, com o título do app.
    """
    pares: dict[str, set[tuple[str, str]]] = {}
    for item in antes:
        pares.setdefault(id_do_item(item), set()).add((item.titulo, item.descricao or ""))
    for item in depois:
        ja_tinha = pares.get(id_do_item(item), set())
        descricao = item.descricao or ""
        if (item.titulo, descricao) in ja_tinha:
            continue
        if _TITULO_DO_APP.fullmatch(item.titulo) is None:
            return True
        if not (any(d == descricao for _, d in ja_tinha) or foto_propria(descricao)):
            return True
    return False


def ids_de_textos_removidos(contexto: Contexto, profissional_id: str) -> set[str]:
    """Para a busca: ids como `id_do_item` os devolve (com hífen)."""
    achados = remocoes_vigentes(contexto, profissional_id, CONTEUDO_TEXTO)
    achados |= remocoes_vigentes(contexto, profissional_id, CONTEUDO_BIO)
    return {str(uuid.UUID(chave)) for chave in achados}


def bio_visivel(contexto: Contexto, profissional_id: str, bio: str | None) -> str | None:
    """A biografia que outras pessoas podem ler. Sem conseguir conferir, nenhuma."""
    if not bio:
        return bio
    try:
        removidas = remocoes_vigentes(contexto, profissional_id, CONTEUDO_BIO)
    except Exception:  # noqa: BLE001 - na dúvida, não mostra
        log.warning("biografia não conferida", exc_info=True)
        return None
    return None if id_da_bio(bio).replace("-", "") in removidas else bio


def avatares_removidos(contexto: Contexto, servico: Any, usuario_id: str) -> list[Any]:
    """Os envios de foto de perfil removidos e em vigor. Falha ao ler sobe."""
    envios = []
    for medida in remocoes_vigentes(contexto, usuario_id, CONTEUDO_AVATAR).values():
        envio = servico.repo.solicitacao(str(medida.conteudo_id).replace("-", ""), estrito=True)
        if envio is None:  # registro perdido não pode esconder ou travar a foto para sempre
            log.error("envio da foto removida não encontrado: medida %s", medida.id)
            continue
        envios.append(envio)
    return envios


def avatar_visivel(contexto: Contexto, servico: Any, usuario_id: str) -> str | None:
    """Caminho da foto de perfil que pode ser entregue. Sem conseguir conferir, nenhum."""
    try:
        caminho = servico.repo.foto_perfil(usuario_id)
        if not caminho:
            return None
        removidos = {e.caminho for e in avatares_removidos(contexto, servico, usuario_id)}
    except Exception:  # noqa: BLE001 - o app e o site mostram as iniciais
        log.warning("foto de perfil não conferida", exc_info=True)
        return None
    return None if caminho in removidos else caminho


def fotos_removidas(contexto: Contexto, profissional_id: str) -> set[str]:
    """Ids (sem hífen) das fotos removidas."""
    return set(remocoes_vigentes(contexto, profissional_id))
