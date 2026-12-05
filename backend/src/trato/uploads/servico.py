"""Serviço de upload: pede a URL de envio, REVALIDA o arquivo e só então registra.

Fluxo: `pedir` valida os metadados (bucket, tipo, tamanho) e emite uma URL assinada curta para um
caminho com o id do dono; o app envia o arquivo direto ao Storage; `concluir` lê o arquivo,
confere o tipo REAL pelo conteúdo, o tamanho, remove EXIF/GPS (imagem), calcula o SHA-256 e
registra em `midias` ou `verificacao_documentos`. O app nunca registra nada por conta própria.
"""

from __future__ import annotations

import hashlib
import logging
import math
import threading
import uuid
from collections.abc import Callable, Iterator, Sequence
from contextlib import AbstractContextManager, contextmanager
from dataclasses import dataclass, replace
from datetime import datetime, timedelta
from typing import Protocol

from trato.seguranca.config import ConfigSeguranca
from trato.seguranca.upload import ErroUpload, validar_conteudo, validar_metadados
from trato.uploads.armazenamento import ArmazenamentoArquivos, ArquivoNaoEncontrado
from trato.uploads.config import ConfigUploads
from trato.uploads.imagem import ImagemInvalida, limpar_metadados


class UploadNegado(Exception):
    """O usuário não pode enviar isto (vira 403/404 na rota)."""


class SolicitacaoInvalida(Exception):
    """Estado da solicitação não permite concluir (vira 409/410/422)."""

    def __init__(self, mensagem: str, status: int = 409) -> None:
        super().__init__(mensagem)
        self.status = status


@dataclass(frozen=True)
class Destino:
    bucket: str
    categoria: str  # chave de `ConfigSeguranca.uploads` (tipos e tamanho)
    registro: str  # "midia" | "documento" | "avatar" | "portfolio"


# O destino decide bucket, regra de tipo/tamanho e onde registrar (docs/seguranca-banco.md).
DESTINOS: dict[str, Destino] = {
    "pedido": Destino("pedido-midias", "anexo_pedido", "midia"),
    "antes": Destino("pedido-midias", "anexo_pedido", "midia"),
    "durante": Destino("pedido-midias", "anexo_pedido", "midia"),
    "depois": Destino("pedido-midias", "anexo_pedido", "midia"),
    "checkin": Destino("pedido-midias", "foto", "midia"),
    "checkout": Destino("pedido-midias", "foto", "midia"),
    "nota_material": Destino("pedido-midias", "anexo_pedido", "midia"),
    "disputa": Destino("pedido-midias", "anexo_pedido", "midia"),
    "retrabalho": Destino("pedido-midias", "anexo_pedido", "midia"),
    "chat": Destino("chat-anexos", "anexo_pedido", "midia"),
    "avatar": Destino("avatar", "foto", "avatar"),
    # Foto do portfólio do profissional: só imagem (EXIF/GPS removidos no `concluir`). Fica no
    # bucket `avatar`, sob a pasta do dono (`<dono>/portfolio/...`), que a política já cobre.
    "portfolio": Destino("avatar", "portfolio", "portfolio"),
    "verificacao": Destino("verificacao", "documento", "documento"),
}
# Quem pode enviar para cada finalidade de mídia do pedido (papel no pedido).
SO_PROFISSIONAL = frozenset({"checkin", "checkout", "nota_material", "durante", "depois"})
SO_CLIENTE = frozenset({"pedido"})


@dataclass(frozen=True)
class Solicitacao:
    id: str
    dono_id: str
    destino: str
    bucket: str
    caminho: str
    content_type: str
    tamanho_bytes: int
    criada_em: datetime
    pedido_id: str | None = None
    tipo_documento: str | None = None
    status: str = "pendente"
    registro_id: str | None = None


@dataclass(frozen=True)
class Midia:
    id: str
    pedido_id: str
    enviada_por: str
    finalidade: str
    bucket: str
    storage_path: str
    mime: str
    tamanho_bytes: int
    sha256: str
    criada_em: datetime
    # Posição que o app informou na conclusão (o check-in compara com o local do pedido).
    lat: float | None = None
    lng: float | None = None


@dataclass(frozen=True)
class DocumentoGuardado:
    id: str
    dono_id: str
    tipo: str
    bucket: str
    storage_path: str
    sha256: str
    criado_em: datetime


class RepositorioUploads(Protocol):
    def salvar_solicitacao(self, s: Solicitacao) -> None: ...
    def solicitacao(self, solicitacao_id: str, estrito: bool = False) -> Solicitacao | None:
        """`estrito`: falha ao ler sobe, em vez de parecer que o envio não existe."""
        ...

    def salvar_midia(self, m: Midia) -> None: ...
    def midia(self, midia_id: str, estrito: bool = False) -> Midia | None: ...
    def midias_do_pedido(self, pedido_id: str, finalidades: tuple[str, ...]) -> list[Midia]: ...
    def salvar_documento(self, d: DocumentoGuardado) -> None: ...
    def documento_por_caminho(self, caminho: str) -> DocumentoGuardado | None: ...
    def definir_foto_perfil(self, usuario_id: str, caminho: str) -> None: ...
    def foto_perfil(self, usuario_id: str) -> str | None: ...
    def transacao(self) -> AbstractContextManager[None]:
        """O que for salvo dentro entra todo ou nada."""
        ...

    def trava_avatar(self, usuario_id: str) -> AbstractContextManager[None]:
        """Quem troca e quem remove (21.9) a foto de perfil de alguém: um de cada vez."""
        ...

    def avatar_do_caminho(self, dono_id: str, caminho: str) -> Solicitacao | None: ...
    def portfolio_do_dono(
        self, dono_id: str, limite: int, estrito: bool = False
    ) -> list[Solicitacao]:
        """Fotos de portfólio já concluídas do dono, das mais novas às mais antigas.
        `estrito`: falha ao ler sobe, em vez de parecer que não há foto."""
        ...


class UploadsEmMemoria:
    """Solicitações, mídias e documentos de verificação. Não é o armazenamento real."""

    def __init__(self) -> None:
        self.solicitacoes: dict[str, Solicitacao] = {}
        self.midias: dict[str, Midia] = {}
        self.documentos: dict[str, DocumentoGuardado] = {}
        self.fotos_de_perfil: dict[str, str] = {}
        self._filas: dict[str, threading.RLock] = {}

    @contextmanager
    def transacao(self) -> Iterator[None]:
        yield  # memória: não há gravação que falhe pela metade

    @contextmanager
    def trava_avatar(self, usuario_id: str) -> Iterator[None]:
        with self._filas.setdefault(str(usuario_id).replace("-", ""), threading.RLock()):
            yield

    def salvar_solicitacao(self, s: Solicitacao) -> None:
        self.solicitacoes[s.id] = s

    def solicitacao(self, solicitacao_id: str, estrito: bool = False) -> Solicitacao | None:
        return self.solicitacoes.get(solicitacao_id)

    def salvar_midia(self, m: Midia) -> None:
        self.midias[m.id] = m

    def midia(self, midia_id: str, estrito: bool = False) -> Midia | None:
        return self.midias.get(midia_id)

    def midias_do_pedido(self, pedido_id: str, finalidades: tuple[str, ...]) -> list[Midia]:
        achadas = [
            m
            for m in self.midias.values()
            if m.pedido_id == pedido_id and m.finalidade in finalidades
        ]
        return sorted(achadas, key=lambda m: m.criada_em)

    def salvar_documento(self, d: DocumentoGuardado) -> None:
        self.documentos[d.id] = d

    def documento_por_caminho(self, caminho: str) -> DocumentoGuardado | None:
        return next((d for d in self.documentos.values() if d.storage_path == caminho), None)

    def definir_foto_perfil(self, usuario_id: str, caminho: str) -> None:
        self.fotos_de_perfil[str(usuario_id).replace("-", "")] = caminho

    def foto_perfil(self, usuario_id: str) -> str | None:
        return self.fotos_de_perfil.get(str(usuario_id).replace("-", ""))

    def avatar_do_caminho(self, dono_id: str, caminho: str) -> Solicitacao | None:
        chave = str(dono_id).replace("-", "")
        return next(
            (
                s
                for s in self.solicitacoes.values()
                if s.destino == "avatar"
                and s.status == "concluida"
                and s.caminho == caminho
                and str(s.dono_id).replace("-", "") == chave
            ),
            None,
        )

    def portfolio_do_dono(
        self, dono_id: str, limite: int, estrito: bool = False
    ) -> list[Solicitacao]:
        chave = str(dono_id).replace("-", "")
        achadas = [
            s
            for s in self.solicitacoes.values()
            if s.destino == "portfolio"
            and s.status == "concluida"
            and str(s.dono_id).replace("-", "") == chave
        ]
        return sorted(achadas, key=lambda s: s.criada_em, reverse=True)[:limite]


def distancia_metros(lat1: float, lng1: float, lat2: float, lng2: float) -> float:
    """Distância entre dois pontos (haversine), em metros. Calculada SEMPRE no servidor."""
    r = 6_371_000.0
    p1, p2 = math.radians(lat1), math.radians(lat2)
    dp, dl = p2 - p1, math.radians(lng2 - lng1)
    a = math.sin(dp / 2) ** 2 + math.cos(p1) * math.cos(p2) * math.sin(dl / 2) ** 2
    return 2 * r * math.asin(math.sqrt(a))


class ServicoUploads:
    def __init__(
        self,
        armazenamento: ArmazenamentoArquivos,
        repo: RepositorioUploads,
        seguranca: ConfigSeguranca,
        config: ConfigUploads,
        agora: Callable[[], datetime],
        local_do_pedido: Callable[[str], tuple[float, float] | None] | None = None,
    ) -> None:
        self.armazenamento = armazenamento
        self.repo = repo
        self.seguranca = seguranca
        self.config = config
        self.agora = agora
        self.local_do_pedido = local_do_pedido or (lambda _pedido: None)

    def pedir(
        self,
        dono_id: str,
        destino: str,
        content_type: str,
        tamanho_bytes: int,
        nome: str,
        *,
        pedido_id: str | None = None,
        tipo_documento: str | None = None,
    ) -> tuple[Solicitacao, str]:
        regra = DESTINOS.get(destino)
        if regra is None:
            raise ErroUpload("Destino de arquivo desconhecido.")
        nome_seguro = validar_metadados(
            self.seguranca, regra.categoria, content_type, tamanho_bytes, nome
        )
        sol_id = uuid.uuid4().hex
        if regra.registro == "midia":
            # O caminho começa pelo pedido (convenção do Storage); o dono fica na solicitação.
            caminho = f"{pedido_id}/{sol_id[:8]}_{nome_seguro}"
        elif regra.registro == "avatar":
            caminho = f"{dono_id}/{sol_id[:8]}_{nome_seguro}"
        elif regra.registro == "portfolio":
            caminho = f"{dono_id}/portfolio/{sol_id[:8]}_{nome_seguro}"
        else:
            caminho = f"{dono_id}/pendente/{sol_id[:8]}_{nome_seguro}"
        tipo = content_type.split(";")[0].strip().lower()
        sol = Solicitacao(
            sol_id, dono_id, destino, regra.bucket, caminho, tipo, tamanho_bytes,
            self.agora(), pedido_id, tipo_documento,
        )  # fmt: skip
        self.repo.salvar_solicitacao(sol)
        url = self.armazenamento.url_envio(
            regra.bucket, caminho, tipo, self.config.url_envio_segundos
        )
        return sol, url

    def concluir(
        self,
        dono_id: str,
        solicitacao_id: str,
        *,
        lat: float | None = None,
        lng: float | None = None,
        removidos: Callable[[], Sequence[Solicitacao]] = tuple,
    ) -> Solicitacao:
        """`removidos`: lê as fotos de perfil removidas do dono (21.9). O arquivo é lido, limpo
        e regravado ANTES da fila da foto de perfil; dentro dela só há banco, para um Storage
        lento não segurar conexões."""
        sol = self.repo.solicitacao(solicitacao_id, estrito=True)
        if sol is None or str(sol.dono_id).replace("-", "") != str(dono_id).replace(
            "-", ""
        ):  # não revela que existe
            raise UploadNegado("Envio não encontrado.")
        if sol.status == "concluida":
            return sol
        validade = timedelta(seconds=self.config.solicitacao_validade_segundos)
        if self.agora() - sol.criada_em > validade:
            raise SolicitacaoInvalida("O prazo deste envio acabou. Peça um novo.", 410)
        dados = self._revalidar(sol)
        sha = hashlib.sha256(dados).hexdigest()
        if DESTINOS[sol.destino].registro == "avatar":
            return self._concluir_avatar(sol, dados, sha, removidos)
        self.armazenamento.gravar(sol.bucket, sol.caminho, dados, sol.content_type)
        with self.repo.transacao():  # a foto e o envio concluído entram juntos ou nenhum
            return self._registrar(dono_id, sol, len(dados), sha, lat, lng)[0]

    def _revalidar(self, sol: Solicitacao) -> bytes:
        """Os bytes conferidos e sem metadados."""
        regra = DESTINOS[sol.destino]
        try:
            dados = self.armazenamento.ler(sol.bucket, sol.caminho)
        except ArquivoNaoEncontrado:
            raise SolicitacaoInvalida("O arquivo ainda não foi enviado.", 409) from None
        try:
            # Revalida tudo: o app pode ter declarado um tipo e enviado outra coisa.
            if len(dados) > sol.tamanho_bytes:
                raise ErroUpload("O arquivo é maior do que o informado.")
            validar_conteudo(self.seguranca, regra.categoria, sol.content_type, dados)
            if sol.content_type.startswith("image/"):
                dados = limpar_metadados(sol.content_type, dados)
        except (ErroUpload, ImagemInvalida) as erro:
            self._descartar(sol)  # arquivo suspeito não fica
            raise SolicitacaoInvalida(str(erro), 422) from None
        return dados

    def _descartar(self, sol: Solicitacao) -> None:
        """Apaga um envio recusado, menos se outro pedido já o concluiu (pode ser prova)."""
        atual = self.repo.solicitacao(sol.id, estrito=True)
        if atual is None or atual.status != "concluida":
            self.armazenamento.remover(sol.bucket, sol.caminho)

    def _hash_da_prova(self, removido: Solicitacao) -> str | None:
        try:
            antigo = self.armazenamento.ler(removido.bucket, removido.caminho)
        except ArquivoNaoEncontrado:  # prova perdida não trava o usuário para sempre
            logging.getLogger(__name__).error("Prova de foto removida ausente.")
            return None
        except Exception:  # noqa: BLE001 - sem comparar, não aceita
            raise SolicitacaoInvalida(
                "Não foi possível conferir a foto agora. Tente de novo.", 503
            ) from None
        return hashlib.sha256(antigo).hexdigest()

    def _concluir_avatar(
        self,
        sol: Solicitacao,
        dados: bytes,
        sha: str,
        removidos: Callable[[], Sequence[Solicitacao]],
    ) -> Solicitacao:
        provas: dict[str, str | None] = {}  # id do envio removido -> sha256

        def sem_hash(ativos: Sequence[Solicitacao]) -> list[Solicitacao]:
            return [r for r in ativos if r.id != sol.id and r.id not in provas]

        def recusada(ativos: Sequence[Solicitacao]) -> bool:
            return any(provas.get(r.id) == sha for r in ativos)

        def recusar() -> None:
            self._descartar(sol)
            raise SolicitacaoInvalida(
                "Esta foto foi removida por violar direito autoral ou de imagem. "
                "Escolha outra; para discordar, conteste a medida.",
                409,
            )

        ativos = removidos()
        provas.update({r.id: self._hash_da_prova(r) for r in sem_hash(ativos)})
        if recusada(ativos):
            recusar()
        self.armazenamento.gravar(sol.bucket, sol.caminho, dados, sol.content_type)
        for _ in range(3):  # remoção nova no meio do caminho: sai da fila, lê e volta
            with self.repo.trava_avatar(sol.dono_id):
                atual = self.repo.solicitacao(sol.id, estrito=True)
                if atual is not None and atual.status == "concluida":
                    return atual
                ativos = removidos()
                novos = sem_hash(ativos)
                if not novos and not recusada(ativos):
                    feita, anterior = self._registrar(sol.dono_id, sol, len(dados), sha, None, None)
                    break
            if not novos:
                recusar()
            provas.update({r.id: self._hash_da_prova(r) for r in novos})
        else:
            raise SolicitacaoInvalida("Não foi possível conferir a foto agora. Tente de novo.", 503)
        if anterior:
            self._apagar_avatar_antigo(sol.dono_id, feita.bucket, anterior, removidos)
        return feita

    def _apagar_avatar_antigo(
        self,
        dono_id: str,
        bucket: str,
        anterior: str,
        removidos: Callable[[], Sequence[Solicitacao]],
    ) -> None:
        """Sem sobra de rosto, mas nunca a prova de uma remoção. Confere na fila (se a troca não
        ficou gravada ou não der para saber o que foi removido, o arquivo fica) e apaga fora
        dela: o que deixou de ser a foto atual não volta a ser, nem recebe remoção nova."""
        try:
            with self.repo.trava_avatar(dono_id):
                if self.repo.foto_perfil(dono_id) == anterior:
                    return
                if anterior in {r.caminho for r in removidos()}:
                    return
            self.armazenamento.remover(bucket, anterior)
        except Exception:  # noqa: BLE001 - "melhor esforço": a troca já valeu
            logging.getLogger(__name__).warning("Não removi a foto de perfil antiga.")

    def _registrar(
        self,
        dono_id: str,
        sol: Solicitacao,
        tamanho: int,
        sha: str,
        lat: float | None,
        lng: float | None,
    ) -> tuple[Solicitacao, str | None]:
        """Só banco. (envio concluído, foto de perfil que ele substituiu)."""
        regra = DESTINOS[sol.destino]
        substituida = None
        agora = self.agora()
        registro_id = uuid.uuid4().hex
        if regra.registro == "midia":
            if sol.pedido_id is None:
                raise SolicitacaoInvalida("Envio sem pedido.", 422)
            self.repo.salvar_midia(
                Midia(
                    registro_id,
                    sol.pedido_id,
                    dono_id,
                    sol.destino,
                    sol.bucket,
                    sol.caminho,
                    sol.content_type,
                    tamanho,
                    sha,
                    agora,
                    lat,
                    lng,
                )  # fmt: skip
            )
        elif regra.registro == "documento":
            self.repo.salvar_documento(
                DocumentoGuardado(
                    registro_id,
                    dono_id,
                    sol.tipo_documento or "outro",
                    sol.bucket,
                    sol.caminho,
                    sha,
                    agora,
                )  # fmt: skip
            )
        elif regra.registro == "avatar":
            # A foto de perfil passa a ser esta; a anterior sai depois, em `concluir`.
            anterior = self.repo.foto_perfil(dono_id)
            self.repo.definir_foto_perfil(dono_id, sol.caminho)
            if anterior != sol.caminho:
                substituida = anterior
        feita = replace(sol, status="concluida", registro_id=registro_id)
        self.repo.salvar_solicitacao(feita)
        return feita, substituida
