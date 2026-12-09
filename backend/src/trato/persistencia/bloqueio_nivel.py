"""Serviço novo bloqueado por falta de nível libera quando o profissional atinge o nível.

O gatilho `vincular_servico_ao_grupo` (20261208050000) cria o vínculo suspenso com
`bloqueio = 'nivel'`. Só esses saem daqui; suspensão por outro motivo nunca é levantada, e o
serviço também não sai se houver outra suspensão na mesma categoria. A exigência vem da
configuração (`verificacao_nivel_por_categoria`). Sem a coluna no banco, não faz nada.
"""

from __future__ import annotations

from typing import Any

from trato.persistencia.auditoria import registrar_na_transacao
from trato.profissional.config import ORDEM_NIVEIS, obter_config_profissional


def _posicao(nivel: str) -> int:
    return ORDEM_NIVEIS.index(nivel) if nivel in ORDEM_NIVEIS else -1  # "basico": abaixo


def liberar_bloqueios_por_nivel(
    con: Any, *, profissional_id: str | None = None, categoria_id: str | None = None
) -> int:
    """Na MESMA transação de quem mudou o nível ou o catálogo. Devolve quantos liberou."""
    tem = con.execute(
        "select exists (select 1 from information_schema.columns where table_schema = 'public' "
        "and table_name = 'profissional_categorias' and column_name = 'bloqueio') as tem"
    ).fetchone()
    if not tem["tem"]:
        return 0
    presos = con.execute(
        "select pc.profissional_id, pc.categoria_id, c.slug, p.nivel_verificacao, "
        "coalesce((select array_agg(a.slug) from public.categoria_mapeamento m "
        "join public.categorias a on a.id = m.antiga_id where m.nova_id = c.id), '{}') as antigos "
        "from public.profissional_categorias pc "
        "join public.categorias c on c.id = pc.categoria_id and c.ativa "
        "join public.perfis_profissional p on p.usuario_id = pc.profissional_id "
        "where pc.bloqueio = 'nivel' "
        # quem tirou o serviço do perfil também não; sem a coluna, o to_jsonb dá nulo
        "and to_jsonb(pc) ->> 'removida_em' is null "
        # quem desmarcou a categoria não recebe o serviço de volta sozinho
        "and exists (select 1 from public.profissional_grupos g "
        "where g.profissional_id = pc.profissional_id and g.grupo_id = c.grupo_id) "
        "and (%s::uuid is null or pc.profissional_id = %s::uuid) "
        "and (%s::uuid is null or pc.categoria_id = %s::uuid) "
        "and not exists (select 1 from public.profissional_categorias o "
        "join public.categorias oc on oc.id = o.categoria_id "
        "where o.profissional_id = pc.profissional_id and oc.grupo_id = c.grupo_id "
        "and o.suspensa_em is not null and o.bloqueio is null) "
        "for update of pc",
        (profissional_id, profissional_id, categoria_id, categoria_id),
    ).fetchall()
    config = obter_config_profissional()
    liberados = 0
    for v in presos:
        chaves = [str(v["categoria_id"]), v["slug"], *v["antigos"]]
        if _posicao(v["nivel_verificacao"]) < _posicao(config.nivel_exigido(chaves)):
            continue
        con.execute(
            "update public.profissional_categorias set suspensa_em = null, bloqueio = null "
            "where profissional_id = %s and categoria_id = %s and bloqueio = 'nivel'",
            (v["profissional_id"], v["categoria_id"]),
        )
        registrar_na_transacao(
            con,
            ator_id=None,
            ator_tipo="sistema",
            acao="profissional.servico_liberado_por_nivel",
            entidade="usuarios",
            entidade_id=str(v["profissional_id"]),
            depois={"categoria_id": str(v["categoria_id"]), "nivel": v["nivel_verificacao"]},
        )
        liberados += 1
    return liberados
