"""Bloqueio de usuários entre cliente e profissional (requisito Google Play para apps com chat).

Tabela esperada no Postgres: `public.bloqueios_usuario` (migration a cargo do Banco).
Se a tabela ainda não existir no banco:
- leituras de efeito (`existe_bloqueio`, `bloqueados_por`, `bloqueado_por`) caem no padrão
  (`False` / `set()`) sem quebrar nenhuma rota existente;
- `disponivel()` devolve `False` e as rotas `/v1/bloqueios` respondem 503 claro.
"""

from __future__ import annotations

import threading
from dataclasses import dataclass
from datetime import datetime
from typing import Any

from trato.persistencia.comum import como_uuid
from trato.persistencia.conexao import Banco


@dataclass(frozen=True)
class BloqueioUsuario:
    bloqueador_id: str
    bloqueado_id: str
    criado_em: datetime
    motivo: str | None = None


class BloqueiosUsuarioEmMemoria:
    def __init__(self, *, disponivel: bool = True) -> None:
        self._disponivel = disponivel
        self._itens: dict[tuple[str, str], BloqueioUsuario] = {}
        self._trava = threading.RLock()

    def disponivel(self) -> bool:
        return self._disponivel

    def bloquear(
        self,
        bloqueador_id: str,
        bloqueado_id: str,
        agora: datetime,
        motivo: str | None = None,
    ) -> BloqueioUsuario:
        chave = (bloqueador_id, bloqueado_id)
        with self._trava:
            existente = self._itens.get(chave)
            if existente is not None:
                return existente
            novo = BloqueioUsuario(bloqueador_id, bloqueado_id, agora, motivo)
            self._itens[chave] = novo
            return novo

    def desbloquear(self, bloqueador_id: str, bloqueado_id: str) -> bool:
        with self._trava:
            return self._itens.pop((bloqueador_id, bloqueado_id), None) is not None

    def listar(self, bloqueador_id: str) -> list[BloqueioUsuario]:
        with self._trava:
            itens = [b for (a, _), b in self._itens.items() if a == bloqueador_id]
        itens.sort(key=lambda b: b.criado_em, reverse=True)
        return itens

    def bloqueados_por(self, bloqueador_id: str) -> set[str]:
        if not self._disponivel:
            return set()
        with self._trava:
            return {b for (a, b) in self._itens if a == bloqueador_id}

    def bloqueado_por(self, bloqueador_id: str, bloqueado_id: str) -> bool:
        if not self._disponivel:
            return False
        with self._trava:
            return (bloqueador_id, bloqueado_id) in self._itens

    def existe_bloqueio(self, usuario_a: str, usuario_b: str) -> bool:
        if not self._disponivel:
            return False
        with self._trava:
            return (usuario_a, usuario_b) in self._itens or (usuario_b, usuario_a) in self._itens


class BloqueiosUsuarioPostgres:
    def __init__(self, banco: Banco) -> None:
        self._banco = banco

    @staticmethod
    def _existe(con: Any) -> bool:
        return bool(
            con.execute(
                "select to_regclass('public.bloqueios_usuario') is not null as tem"
            ).fetchone()["tem"]
        )

    def disponivel(self) -> bool:
        try:
            with self._banco.transacao() as con:
                return self._existe(con)
        except Exception:  # noqa: BLE001 - falha de leitura não derruba o app
            return False

    def bloquear(
        self,
        bloqueador_id: str,
        bloqueado_id: str,
        agora: datetime,
        motivo: str | None = None,
    ) -> BloqueioUsuario:
        a = como_uuid(bloqueador_id)
        b = como_uuid(bloqueado_id)
        if a is None or b is None:
            raise ValueError("Identificador de usuário inválido.")
        with self._banco.transacao() as con:
            con.execute(
                "insert into public.bloqueios_usuario "
                "(bloqueador_id, bloqueado_id, criado_em, motivo) "
                "values (%s, %s, %s, %s) "
                "on conflict (bloqueador_id, bloqueado_id) do nothing",
                (a, b, agora, motivo),
            )
            linha = con.execute(
                "select bloqueador_id, bloqueado_id, criado_em, motivo "
                "from public.bloqueios_usuario "
                "where bloqueador_id = %s and bloqueado_id = %s",
                (a, b),
            ).fetchone()
        return BloqueioUsuario(
            bloqueador_id=str(linha["bloqueador_id"]),
            bloqueado_id=str(linha["bloqueado_id"]),
            criado_em=linha["criado_em"],
            motivo=linha["motivo"],
        )

    def desbloquear(self, bloqueador_id: str, bloqueado_id: str) -> bool:
        a = como_uuid(bloqueador_id)
        b = como_uuid(bloqueado_id)
        if a is None or b is None:
            return False
        with self._banco.transacao() as con:
            res = con.execute(
                "delete from public.bloqueios_usuario "
                "where bloqueador_id = %s and bloqueado_id = %s",
                (a, b),
            )
        return res.rowcount > 0

    def listar(self, bloqueador_id: str) -> list[BloqueioUsuario]:
        a = como_uuid(bloqueador_id)
        if a is None:
            return []
        with self._banco.transacao() as con:
            if not self._existe(con):
                return []
            linhas = con.execute(
                "select bloqueador_id, bloqueado_id, criado_em, motivo "
                "from public.bloqueios_usuario "
                "where bloqueador_id = %s order by criado_em desc",
                (a,),
            ).fetchall()
        return [
            BloqueioUsuario(
                bloqueador_id=str(x["bloqueador_id"]),
                bloqueado_id=str(x["bloqueado_id"]),
                criado_em=x["criado_em"],
                motivo=x["motivo"],
            )
            for x in linhas
        ]

    def bloqueados_por(self, bloqueador_id: str) -> set[str]:
        a = como_uuid(bloqueador_id)
        if a is None:
            return set()
        with self._banco.transacao() as con:
            if not self._existe(con):
                return set()
            linhas = con.execute(
                "select bloqueado_id from public.bloqueios_usuario where bloqueador_id = %s",
                (a,),
            ).fetchall()
        return {str(x["bloqueado_id"]) for x in linhas}

    def bloqueado_por(self, bloqueador_id: str, bloqueado_id: str) -> bool:
        a = como_uuid(bloqueador_id)
        b = como_uuid(bloqueado_id)
        if a is None or b is None:
            return False
        with self._banco.transacao() as con:
            if not self._existe(con):
                return False
            linha = con.execute(
                "select 1 from public.bloqueios_usuario "
                "where bloqueador_id = %s and bloqueado_id = %s limit 1",
                (a, b),
            ).fetchone()
        return linha is not None

    def existe_bloqueio(self, usuario_a: str, usuario_b: str) -> bool:
        a = como_uuid(usuario_a)
        b = como_uuid(usuario_b)
        if a is None or b is None:
            return False
        with self._banco.transacao() as con:
            if not self._existe(con):
                return False
            linha = con.execute(
                "select 1 from public.bloqueios_usuario "
                "where (bloqueador_id = %s and bloqueado_id = %s) "
                "   or (bloqueador_id = %s and bloqueado_id = %s) limit 1",
                (a, b, b, a),
            ).fetchone()
        return linha is not None
