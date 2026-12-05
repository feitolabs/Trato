"""Persistência de solicitações de upload e mídias no Postgres.

Grava em `public.upload_solicitacoes` e `public.midias`. Mantém suporte transparente a
documentos e fallback em memória caso IDs sintéticos não-UUID sejam utilizados em testes.
"""

from __future__ import annotations

import logging
import uuid
from collections.abc import Iterator
from contextlib import contextmanager

from trato.persistencia.comum import como_uuid
from trato.persistencia.conexao import Banco
from trato.persistencia.erros import BancoIndisponivel
from trato.uploads.servico import DocumentoGuardado, Midia, Solicitacao, UploadsEmMemoria

logger = logging.getLogger(__name__)


def _para_hex(val: object) -> str:
    try:
        return uuid.UUID(str(val)).hex
    except ValueError:
        return str(val)


class UploadsPostgres:
    def __init__(self, banco: Banco) -> None:
        self._banco = banco
        self._memoria = UploadsEmMemoria()

    def salvar_solicitacao(self, s: Solicitacao) -> None:
        dono_id = como_uuid(s.dono_id)
        pedido_id = como_uuid(s.pedido_id) if s.pedido_id else None
        sol_id = como_uuid(s.id)
        registro_id = como_uuid(s.registro_id) if s.registro_id else None

        if not dono_id or not sol_id:
            self._memoria.salvar_solicitacao(s)
            return

        try:
            with self._banco.transacao() as con:
                # Remove tentativa pendente anterior no mesmo caminho para evitar colisão
                # na constraint unique.
                con.execute(
                    """
                    delete from public.upload_solicitacoes
                    where bucket = %s and caminho = %s and id <> %s and status = 'pendente'
                    """,
                    (s.bucket, s.caminho, sol_id),
                )
                con.execute(
                    """
                    insert into public.upload_solicitacoes (
                        id, dono_id, destino, pedido_id, tipo_documento,
                        bucket, caminho, content_type, tamanho_bytes, status, registro_id, criada_em
                    ) values (%s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s)
                    on conflict (id) do update set
                        status = excluded.status,
                        registro_id = excluded.registro_id
                    """,
                    (
                        sol_id,
                        dono_id,
                        s.destino,
                        pedido_id,
                        s.tipo_documento,
                        s.bucket,
                        s.caminho,
                        s.content_type,
                        s.tamanho_bytes,
                        s.status,
                        registro_id,
                        s.criada_em,
                    ),
                )
        except Exception as err:
            # guardar só na memória responderia sucesso a um envio que some no reinício
            raise BancoIndisponivel("Não foi possível registrar o envio.") from err

    def solicitacao(self, solicitacao_id: str, estrito: bool = False) -> Solicitacao | None:
        sol_id = como_uuid(solicitacao_id)
        if not sol_id:
            return self._memoria.solicitacao(solicitacao_id)

        try:
            with self._banco.transacao() as con:
                row = con.execute(
                    """
                    select id, dono_id, destino, pedido_id, tipo_documento,
                           bucket, caminho, content_type, tamanho_bytes, status,
                           registro_id, criada_em
                    from public.upload_solicitacoes
                    where id = %s
                    """,
                    (sol_id,),
                ).fetchone()
                if row:
                    return Solicitacao(
                        id=_para_hex(row["id"]),
                        dono_id=str(row["dono_id"]),
                        destino=row["destino"],
                        bucket=row["bucket"],
                        caminho=row["caminho"],
                        content_type=row["content_type"],
                        tamanho_bytes=row["tamanho_bytes"],
                        criada_em=row["criada_em"],
                        pedido_id=str(row["pedido_id"]) if row["pedido_id"] else None,
                        tipo_documento=row["tipo_documento"],
                        status=row["status"],
                        registro_id=_para_hex(row["registro_id"]) if row["registro_id"] else None,
                    )
        except Exception as err:
            if estrito:
                raise BancoIndisponivel("Não foi possível ler o envio.") from err
            logger.debug("Falha ao buscar solicitacao de upload no banco: %s", err)

        return self._memoria.solicitacao(solicitacao_id)

    @contextmanager
    def trava_avatar(self, usuario_id: str) -> Iterator[None]:
        """Fila por usuário para a foto de perfil, entre processos: trava consultiva até o fim
        da transação. Semente 2190, própria (11: medidas; 219: perfil profissional)."""
        uid = como_uuid(usuario_id)
        if not uid:
            with self._memoria.trava_avatar(usuario_id):
                yield
            return
        with self._banco.transacao() as con:
            con.execute("select pg_advisory_xact_lock(hashtextextended(%s, 2190))", (str(uid),))
            yield

    def avatar_do_caminho(self, dono_id: str, caminho: str) -> Solicitacao | None:
        """O envio concluído que gerou a foto de perfil. Falha ao ler sobe."""
        achado = como_uuid(dono_id)
        if not achado:
            return self._memoria.avatar_do_caminho(dono_id, caminho)
        try:
            with self._banco.transacao() as con:
                linha = con.execute(
                    "select id from public.upload_solicitacoes where dono_id = %s "
                    "and destino = 'avatar' and status = 'concluida' and caminho = %s limit 1",
                    (achado, caminho),
                ).fetchone()
        except Exception as err:
            raise BancoIndisponivel("Não foi possível ler o envio.") from err
        return self.solicitacao(_para_hex(linha["id"]), estrito=True) if linha else None

    def portfolio_do_dono(
        self, dono_id: str, limite: int, estrito: bool = False
    ) -> list[Solicitacao]:
        achado = como_uuid(dono_id)
        memoria = self._memoria.portfolio_do_dono(dono_id, limite)
        if not achado:
            return memoria
        try:
            with self._banco.transacao() as con:
                linhas = con.execute(
                    "select id, dono_id, destino, pedido_id, tipo_documento, bucket, caminho, "
                    "content_type, tamanho_bytes, status, registro_id, criada_em "
                    "from public.upload_solicitacoes "
                    "where dono_id = %s and destino = 'portfolio' and status = 'concluida' "
                    "order by criada_em desc limit %s",
                    (achado, limite),
                ).fetchall()
        except Exception as err:  # noqa: BLE001 - sem a tabela, o perfil sai sem fotos
            if estrito:
                raise BancoIndisponivel("Não foi possível ler o portfólio.") from err
            logger.debug("Falha ao listar portfólio no banco: %s", err)
            return memoria
        return [
            Solicitacao(
                id=_para_hex(r["id"]),
                dono_id=str(r["dono_id"]),
                destino=r["destino"],
                bucket=r["bucket"],
                caminho=r["caminho"],
                content_type=r["content_type"],
                tamanho_bytes=r["tamanho_bytes"],
                criada_em=r["criada_em"],
                pedido_id=str(r["pedido_id"]) if r["pedido_id"] else None,
                tipo_documento=r["tipo_documento"],
                status=r["status"],
                registro_id=_para_hex(r["registro_id"]) if r["registro_id"] else None,
            )
            for r in linhas
        ]

    @contextmanager
    def transacao(self) -> Iterator[None]:
        with self._banco.transacao():
            yield

    def salvar_midia(self, m: Midia) -> None:
        midia_id = como_uuid(m.id)
        pedido_id = como_uuid(m.pedido_id)
        enviada_por = como_uuid(m.enviada_por)

        if not midia_id or not pedido_id or not enviada_por:
            self._memoria.salvar_midia(m)
            return

        try:
            with self._banco.transacao() as con:
                con.execute(
                    """
                    insert into public.midias (
                        id, pedido_id, enviada_por, finalidade, bucket,
                        storage_path, mime, tamanho_bytes, sha256, capturada_em,
                        lat, lng, criado_em
                    ) values (%s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s)
                    on conflict (id) do nothing
                    """,
                    (
                        midia_id,
                        pedido_id,
                        enviada_por,
                        m.finalidade,
                        m.bucket,
                        m.storage_path,
                        m.mime,
                        m.tamanho_bytes,
                        m.sha256,
                        m.criada_em,
                        m.lat,
                        m.lng,
                        m.criada_em,
                    ),
                )
        except Exception as err:
            raise BancoIndisponivel("Não foi possível registrar a foto.") from err

    def midia(self, midia_id: str, estrito: bool = False) -> Midia | None:
        m_id = como_uuid(midia_id)
        if not m_id:
            return self._memoria.midia(midia_id)

        try:
            with self._banco.transacao() as con:
                row = con.execute(
                    """
                    select id, pedido_id, enviada_por, finalidade, bucket,
                           storage_path, mime, tamanho_bytes, sha256,
                           criado_em, lat, lng
                    from public.midias
                    where id = %s
                    """,
                    (m_id,),
                ).fetchone()
                if row:
                    return Midia(
                        id=_para_hex(row["id"]),
                        pedido_id=str(row["pedido_id"]),
                        enviada_por=str(row["enviada_por"]),
                        finalidade=row["finalidade"],
                        bucket=row["bucket"],
                        storage_path=row["storage_path"],
                        mime=row["mime"] or "application/octet-stream",
                        tamanho_bytes=row["tamanho_bytes"] or 0,
                        sha256=row["sha256"] or "",
                        criada_em=row["criado_em"],
                        lat=row["lat"],
                        lng=row["lng"],
                    )
        except Exception as err:
            if estrito:
                raise BancoIndisponivel("Não foi possível ler a foto.") from err
            logger.debug("Falha ao buscar midia no banco: %s", err)

        return self._memoria.midia(midia_id)

    def midias_do_pedido(self, pedido_id: str, finalidades: tuple[str, ...]) -> list[Midia]:
        p_id = como_uuid(pedido_id)
        if not p_id:
            return self._memoria.midias_do_pedido(pedido_id, finalidades)
        try:
            with self._banco.transacao() as con:
                linhas = con.execute(
                    """
                    select id, pedido_id, enviada_por, finalidade, bucket,
                           storage_path, mime, tamanho_bytes, sha256,
                           criado_em, lat, lng
                    from public.midias
                    where pedido_id = %s and finalidade = any(%s)
                    order by criado_em
                    """,
                    (p_id, list(finalidades)),
                ).fetchall()
            return [
                Midia(
                    id=_para_hex(row["id"]),
                    pedido_id=str(row["pedido_id"]),
                    enviada_por=str(row["enviada_por"]),
                    finalidade=row["finalidade"],
                    bucket=row["bucket"],
                    storage_path=row["storage_path"],
                    mime=row["mime"] or "application/octet-stream",
                    tamanho_bytes=row["tamanho_bytes"] or 0,
                    sha256=row["sha256"] or "",
                    criada_em=row["criado_em"],
                    lat=row["lat"],
                    lng=row["lng"],
                )
                for row in linhas
            ]
        except Exception as err:
            logger.warning("Falha ao listar midias do pedido no banco: %s", err)
            return self._memoria.midias_do_pedido(pedido_id, finalidades)

    def definir_foto_perfil(self, usuario_id: str, caminho: str) -> None:
        uid = como_uuid(usuario_id)
        if not uid:
            self._memoria.definir_foto_perfil(usuario_id, caminho)
            return
        with self._banco.transacao() as con:
            con.execute("update public.usuarios set foto_path = %s where id = %s", (caminho, uid))

    def foto_perfil(self, usuario_id: str) -> str | None:
        uid = como_uuid(usuario_id)
        if not uid:
            return self._memoria.foto_perfil(usuario_id)
        with self._banco.transacao() as con:
            linha = con.execute(
                "select foto_path from public.usuarios where id = %s", (uid,)
            ).fetchone()
        return linha["foto_path"] if linha else None

    @property
    def documentos(self) -> dict[str, DocumentoGuardado]:
        return self._memoria.documentos

    def salvar_documento(self, d: DocumentoGuardado) -> None:
        self._memoria.salvar_documento(d)

    def documento_por_caminho(self, caminho: str) -> DocumentoGuardado | None:
        return self._memoria.documento_por_caminho(caminho)

    def documento_por_id(self, doc_id: str) -> DocumentoGuardado | None:
        return self._memoria.documentos.get(doc_id)
