"""Foto de portfólio removida por violar direito autoral ou de imagem (Termos 21.9).

A remoção é uma medida `remocao_conteudo` apontando para o envio: enquanto não for revertida, a
foto não é entregue por nenhuma rota. O arquivo fica guardado (prova para a contestação da 20.5);
reverter a medida devolve a foto.
"""

from __future__ import annotations

from trato.api.contexto import Contexto
from trato.persistencia.medidas import Medida

TIPO_MEDIDA = "remocao_conteudo"
CONTEUDO_FOTO = "portfolio_foto"


def mesmo_id(a: object, b: object) -> bool:
    return str(a).replace("-", "") == str(b).replace("-", "")


def remocoes_vigentes(contexto: Contexto, profissional_id: str) -> dict[str, Medida]:
    """Por id de foto (sem hífen), a medida que a mantém removida. Sem a tabela de medidas nada
    foi removido; falha ao ler sobe para quem chama, que não deve mostrar a foto."""
    if not contexto.medidas.disponivel():
        return {}
    medidas, _ = contexto.medidas.listar(usuario_id=profissional_id, tipo=TIPO_MEDIDA, limite=500)
    return {
        str(m.conteudo_id).replace("-", ""): m
        for m in medidas
        if m.revertida_em is None and m.conteudo_tipo == CONTEUDO_FOTO and m.conteudo_id
    }


def fotos_removidas(contexto: Contexto, profissional_id: str) -> set[str]:
    """Ids (sem hífen) das fotos removidas."""
    return set(remocoes_vigentes(contexto, profissional_id))
