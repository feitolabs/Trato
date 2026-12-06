"""MEI do profissional: valida o CNPJ na BrasilAPI e guarda o estado da validação.

Regra (João, 25/11): só MEI, de qualquer atividade: CNPJ com dígito verificador válido, situação
cadastral ATIVA e optante pelo MEI. `tipo_cnpj` fica "mei"; registros antigos com "outro" (outras
empresas, aceitas antes) deixam de valer na leitura, sem regravar o banco.
Falha da API (rede, timeout, 429, 5xx) nunca aprova nem reprova: fica "pendente".
Só o CNPJ (14 dígitos) sai na requisição; nenhum dado pessoal.
"""

from __future__ import annotations

import os
import re
import threading
from collections.abc import Callable
from dataclasses import dataclass, replace
from datetime import UTC, date, datetime, timedelta
from enum import StrEnum
from typing import Any, Protocol

import httpx

from trato.financeiro import periodo

_DIGITOS = re.compile(r"\D")
URL_BRASILAPI = "https://brasilapi.com.br/api/cnpj/v1/{cnpj}"

BuscadorJson = Callable[[str], tuple[int, dict[str, Any] | None]]


class StatusMei(StrEnum):
    NAO_INFORMADO = "nao_informado"
    PENDENTE = "pendente"
    VALIDO = "valido"
    INVALIDO = "invalido"


MOTIVOS = {
    StatusMei.NAO_INFORMADO: "Informe o CNPJ do seu MEI para enviar orçamentos e receber.",
    StatusMei.PENDENTE: "Não conseguimos consultar a Receita agora. Tentaremos de novo em breve.",
    StatusMei.VALIDO: "MEI ativo.",
}
MOTIVO_DIGITO = "O CNPJ informado não é válido. Confira os 14 números."
# Texto neutro: o mesmo para CNPJ não encontrado e para CNPJ já usado por outra conta, para a
# resposta nunca revelar que um CNPJ existe no Trato.
MOTIVO_NAO_ENCONTRADO = "Não foi possível validar este CNPJ como MEI. Confira o número informado."
MOTIVO_EM_USO = MOTIVO_NAO_ENCONTRADO
MOTIVO_INATIVO = "O CNPJ não está com situação cadastral ativa na Receita Federal."
MOTIVO_NAO_MEI = (
    "Só aceitamos MEI (Microempreendedor Individual). Este CNPJ não é optante pelo MEI."
)
MENSAGEM_BLOQUEIO = (
    "Para enviar orçamentos, valide o CNPJ do seu MEI no perfil. Seu cadastro e a navegação "
    "continuam liberados."
)


@dataclass(frozen=True)
class ConfigMei:
    """Valores ajustáveis (env `TRATO_MEI_*`); nada fixo no código das regras."""

    obrigatorio: bool = True  # Termos 4.6 e 19.1; só `TRATO_MEI_OBRIGATORIO=false` desliga
    cache_horas: int = 24
    timeout_segundos: float = 3.0
    tentativas_extras: int = 1
    aviso_em: date | None = None  # dia (Brasília) em que os profissionais foram avisados
    prazo_aviso_dias: int = 30  # Termos 23.2: nunca menos que 30

    def bloqueio_a_partir_de(self) -> date | None:
        """Primeiro dia (Brasília) do bloqueio. Sem aviso datado ou desligado: nunca."""
        if not self.obrigatorio or self.aviso_em is None:
            return None
        return self.aviso_em + timedelta(days=max(30, self.prazo_aviso_dias))


def obter_config_mei() -> ConfigMei:
    padrao = ConfigMei()

    def _num(nome: str, valor, tipo):
        try:
            return tipo(os.environ.get(nome, valor))
        except ValueError:
            return valor

    try:
        aviso_em = date.fromisoformat(os.environ.get("TRATO_MEI_AVISO_EM", "").strip())
    except ValueError:  # vazio ou mal escrito: sem data, sem bloqueio
        aviso_em = None

    return ConfigMei(
        aviso_em=aviso_em,
        prazo_aviso_dias=_num("TRATO_MEI_PRAZO_AVISO_DIAS", padrao.prazo_aviso_dias, int),
        obrigatorio=os.environ.get("TRATO_MEI_OBRIGATORIO", "").strip().lower()
        not in ("0", "false", "nao", "não"),
        cache_horas=_num("TRATO_MEI_CACHE_HORAS", padrao.cache_horas, int),
        timeout_segundos=_num("TRATO_MEI_TIMEOUT_S", padrao.timeout_segundos, float),
        tentativas_extras=_num("TRATO_MEI_TENTATIVAS_EXTRAS", padrao.tentativas_extras, int),
    )


# --- CNPJ ---------------------------------------------------------------------------------


def normalizar_cnpj(bruto: str | None) -> str:
    return _DIGITOS.sub("", bruto or "")


def cnpj_valido(bruto: str | None) -> bool:
    """14 dígitos, não repetidos, com os dois dígitos verificadores corretos."""
    cnpj = normalizar_cnpj(bruto)
    if len(cnpj) != 14 or len(set(cnpj)) == 1:
        return False

    def dv(base: str) -> str:
        pesos = (
            [5, 4, 3, 2, 9, 8, 7, 6, 5, 4, 3, 2]
            if len(base) == 12
            else [6, 5, 4, 3, 2, 9, 8, 7, 6, 5, 4, 3, 2]
        )
        resto = sum(int(d) * p for d, p in zip(base, pesos, strict=True)) % 11
        return "0" if resto < 2 else str(11 - resto)

    primeiro = dv(cnpj[:12])
    return cnpj[12] == primeiro and cnpj[13] == dv(cnpj[:12] + primeiro)


# --- Estado e repositório -------------------------------------------------------------------


@dataclass(frozen=True)
class RegistroMei:
    profissional_id: str
    cnpj: str | None = None
    mei_status: StatusMei = StatusMei.NAO_INFORMADO
    mei_motivo: str = MOTIVOS[StatusMei.NAO_INFORMADO]
    mei_validado_em: datetime | None = None
    razao_social: str | None = None
    tipo_cnpj: str | None = None  # "mei" | "outro"; só preenchido quando valido


class CnpjEmUso(Exception):
    """Outro profissional já tem este CNPJ validado (índice único). Nunca vai para o cliente."""


class PerfilInexistente(Exception):
    """O profissional ainda não tem perfil: não há onde gravar o MEI."""


class RepositorioMei(Protocol):
    def obter(self, profissional_id: str) -> RegistroMei | None: ...

    def salvar(self, registro: RegistroMei) -> None:
        """Só grava `cnpj` quando `mei_status` é valido; senão o CNPJ NÃO é guardado (não ocupa
        o índice único). Levanta CnpjEmUso se outro profissional já tem o CNPJ validado."""
        ...


class MeiEmMemoria:
    def __init__(self) -> None:
        self._dados: dict[str, RegistroMei] = {}
        self._trava = threading.Lock()

    def obter(self, profissional_id: str) -> RegistroMei | None:
        with self._trava:
            return self._dados.get(profissional_id)

    def salvar(self, registro: RegistroMei) -> None:
        with self._trava:
            if registro.mei_status is StatusMei.VALIDO:
                if any(
                    r.cnpj == registro.cnpj and r.profissional_id != registro.profissional_id
                    for r in self._dados.values()
                ):
                    raise CnpjEmUso
            else:  # mesma regra do Postgres: pendente/inválido não guardam (nem reservam) o CNPJ
                registro = replace(registro, cnpj=None, tipo_cnpj=None)
            self._dados[registro.profissional_id] = registro


# --- Consulta à BrasilAPI --------------------------------------------------------------------


class ConsultaIndisponivel(Exception):
    """A BrasilAPI não respondeu de forma conclusiva (rede, timeout, 429, 5xx)."""


@dataclass(frozen=True)
class DadosCnpj:
    encontrado: bool
    ativo: bool = False
    mei: bool = False
    razao_social: str | None = None


def _buscar_httpx_com(timeout: float) -> BuscadorJson:
    def buscar(url: str) -> tuple[int, dict[str, Any] | None]:
        with httpx.Client(timeout=timeout, follow_redirects=False) as cliente:
            resp = cliente.get(url, headers={"Accept": "application/json"})
        try:
            dados = resp.json() if resp.content else None
        except ValueError:
            dados = None
        return resp.status_code, dados if isinstance(dados, dict) else None

    return buscar


class ConsultaCnpj:
    """Cliente da BrasilAPI com 1 retry e cache de resultados conclusivos (24 h)."""

    def __init__(
        self,
        buscador: BuscadorJson | None = None,
        config: ConfigMei | None = None,
        agora: Callable[[], datetime] | None = None,
    ) -> None:
        self._config = config or obter_config_mei()
        self._buscador = buscador or _buscar_httpx_com(self._config.timeout_segundos)
        self._agora = agora or (lambda: datetime.now(UTC))
        self._cache: dict[str, tuple[datetime, DadosCnpj]] = {}
        self._trava = threading.Lock()

    def consultar(self, cnpj: str) -> DadosCnpj:
        agora = self._agora()
        with self._trava:
            achado = self._cache.get(cnpj)
        if achado and agora - achado[0] < timedelta(hours=self._config.cache_horas):
            return achado[1]
        dados = self._consultar_com_retry(cnpj)
        with self._trava:
            self._cache[cnpj] = (agora, dados)
        return dados

    def _consultar_com_retry(self, cnpj: str) -> DadosCnpj:
        url = URL_BRASILAPI.format(cnpj=cnpj)
        ultimo: Exception | None = None
        for _ in range(1 + max(0, self._config.tentativas_extras)):
            try:
                status, corpo = self._buscador(url)
            except Exception as erro:  # noqa: BLE001 - qualquer falha de rede vira "pendente"
                ultimo = erro
                continue
            if status in (400, 404):
                return DadosCnpj(encontrado=False)
            if status == 200 and corpo is not None:
                return _ler_resposta(corpo)
            ultimo = ConsultaIndisponivel(f"BrasilAPI respondeu {status}.")
        raise ConsultaIndisponivel("BrasilAPI indisponível.") from ultimo


def _ler_resposta(corpo: dict[str, Any]) -> DadosCnpj:
    descricao = str(corpo.get("descricao_situacao_cadastral") or "").strip().upper()
    ativo = descricao == "ATIVA" or corpo.get("situacao_cadastral") == 2
    return DadosCnpj(
        encontrado=True,
        ativo=bool(ativo),
        mei=corpo.get("opcao_pelo_mei") is True,
        razao_social=(str(corpo.get("razao_social") or "").strip() or None),
    )


def avaliar(dados: DadosCnpj) -> tuple[StatusMei, str]:
    """Aplica a regra do MEI sobre a resposta já lida."""
    if not dados.encontrado:
        return StatusMei.INVALIDO, MOTIVO_NAO_ENCONTRADO
    if not dados.ativo:
        return StatusMei.INVALIDO, MOTIVO_INATIVO
    if not dados.mei:
        return StatusMei.INVALIDO, MOTIVO_NAO_MEI
    return StatusMei.VALIDO, MOTIVOS[StatusMei.VALIDO]


# --- Serviço -----------------------------------------------------------------------------------


class ServicoMei:
    def __init__(
        self,
        repo: RepositorioMei | None = None,
        consulta: ConsultaCnpj | None = None,
        config: ConfigMei | None = None,
        agora: Callable[[], datetime] | None = None,
    ) -> None:
        self.config = config or obter_config_mei()
        self.repo = repo or MeiEmMemoria()
        self._agora = agora or (lambda: datetime.now(UTC))
        self.consulta = consulta or ConsultaCnpj(config=self.config, agora=self._agora)

    def status(self, profissional_id: str) -> RegistroMei:
        """Estado que vale hoje. Pendente não guarda o CNPJ (não reserva o índice único): o app
        manda o CNPJ de novo para tentar outra vez. Quem foi validado com empresa que não é MEI
        aparece como inválido (nada é regravado)."""
        registro = self.repo.obter(profissional_id) or RegistroMei(profissional_id)
        if registro.mei_status is StatusMei.VALIDO and registro.tipo_cnpj == "outro":
            return replace(registro, mei_status=StatusMei.INVALIDO, mei_motivo=MOTIVO_NAO_MEI)
        return registro

    def status_varios(self, ids: list[str]) -> dict[str, RegistroMei]:
        """O mesmo que `status` para vários (listas do painel): UMA consulta no Postgres."""
        lote = getattr(self.repo, "obter_varios", None)
        achados = lote(ids) if lote is not None else {i: self.repo.obter(i) for i in ids}
        saida: dict[str, RegistroMei] = {}
        for i in ids:
            r = achados.get(i) or RegistroMei(i)
            if r.mei_status is StatusMei.VALIDO and r.tipo_cnpj == "outro":
                r = replace(r, mei_status=StatusMei.INVALIDO, mei_motivo=MOTIVO_NAO_MEI)
            saida[i] = r
        return saida

    def informar(self, profissional_id: str, cnpj_bruto: str) -> RegistroMei:
        """Valida e grava. Só um MEI valido guarda o CNPJ. Quem já está valido nunca perde o MEI
        por uma tentativa que falhou: o resultado ruim volta, mas nada é regravado."""
        cnpj = normalizar_cnpj(cnpj_bruto)
        base = self.status(profissional_id)
        if base.mei_status is StatusMei.VALIDO and base.cnpj == cnpj:
            return base
        agora = self._agora()
        if not cnpj_valido(cnpj):
            tentativa = replace(
                base, cnpj=None, mei_status=StatusMei.INVALIDO, mei_motivo=MOTIVO_DIGITO,
                mei_validado_em=agora, razao_social=None, tipo_cnpj=None,
            )  # fmt: skip
        else:
            tentativa = self._tentativa(base, cnpj)
        if base.mei_status is StatusMei.VALIDO and tentativa.mei_status is not StatusMei.VALIDO:
            return tentativa  # não derruba o MEI que já estava valido
        try:
            self.repo.salvar(tentativa)
        except CnpjEmUso:
            tentativa = replace(
                tentativa, cnpj=None, mei_status=StatusMei.INVALIDO, mei_motivo=MOTIVO_EM_USO,
                mei_validado_em=agora, razao_social=None, tipo_cnpj=None,
            )  # fmt: skip
            if base.mei_status is not StatusMei.VALIDO:
                self.repo.salvar(tentativa)
        return tentativa

    def _tentativa(self, base: RegistroMei, cnpj: str) -> RegistroMei:
        try:
            dados = self.consulta.consultar(cnpj)
        except ConsultaIndisponivel:
            return replace(
                base, cnpj=None, mei_status=StatusMei.PENDENTE,
                mei_motivo=MOTIVOS[StatusMei.PENDENTE], mei_validado_em=None, razao_social=None,
                tipo_cnpj=None,
            )  # fmt: skip
        status, motivo = avaliar(dados)
        valido = status is StatusMei.VALIDO
        return replace(
            base, cnpj=cnpj if valido else None, mei_status=status, mei_motivo=motivo,
            mei_validado_em=self._agora(), razao_social=dados.razao_social if valido else None,
            tipo_cnpj="mei" if valido else None,
        )  # fmt: skip

    def exigindo(self) -> bool:
        """O bloqueio já está valendo hoje (dia de Brasília)?"""
        inicio = self.config.bloqueio_a_partir_de()
        return inicio is not None and self._agora().astimezone(periodo.BRASILIA).date() >= inicio

    def liberado(self, profissional_id: str) -> bool:
        """Pode enviar orçamento e receber? Sem o bloqueio ligado, todos passam."""
        if not self.exigindo():
            return True
        return self.status(profissional_id).mei_status is StatusMei.VALIDO
