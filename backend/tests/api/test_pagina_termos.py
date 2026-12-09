"""PAGINA-TERMOS: GET /termos mostra a versão em vigor, nunca uma antiga como atual."""

from __future__ import annotations

import re
from datetime import UTC, date, datetime
from html import unescape

import pytest

from trato import legal


def _texto_visivel(html: str) -> str:
    principal = html.split("<main>")[1].split("</main>")[0]
    sem_marcas = re.sub(r"</?(strong|code)>", "", principal)  # não separam palavras
    return " ".join(unescape(re.sub(r"<[^>]+>", " ", sem_marcas)).split())


def _palavras_da_fonte(markdown: str) -> str:
    linhas = [x for x in markdown.splitlines() if not x.startswith("# ") and x != "---"]
    limpo = "\n".join(re.sub(r"^(##|-|\d+\.) ", "", x) for x in linhas)
    return " ".join(limpo.replace("**", "").replace("`", "").split())


@pytest.mark.parametrize(
    "dia, versao, vigencia",
    [(8, "1.1", "22/11/2026"), (9, "1.1.1", "09/12/2026")],
)
def test_mostra_o_texto_vigente_com_rotulo_da_fonte(amb, dia, versao, vigencia):
    amb.relogio.agora = datetime(2026, 12, dia, 15, 0, tzinfo=UTC)
    r = amb.cliente.get("/termos")
    assert r.status_code == 200, r.text
    assert f"Versão {versao} · Vigência: {vigencia}" in r.text
    da_api = amb.cliente.get(f"/v1/termos/versoes/{versao}").json()["texto"]
    assert _texto_visivel(r.text) == _palavras_da_fonte(da_api)  # nenhuma palavra muda
    assert "taxa da plataforma" not in r.text


def test_versao_futura_entra_sozinha_e_marca_do_texto_e_escapada(amb, monkeypatch):
    class Futura(legal.VersaoDosTermos):
        def texto(self) -> str:
            return "# T\n\n## 1. Novo\n\n<script>x</script> e **forte**\n"

    amb.relogio.agora = datetime(2027, 2, 1, 15, 0, tzinfo=UTC)
    monkeypatch.setattr(legal, "VERSOES", (*legal.VERSOES, Futura("2.0", date(2027, 1, 1))))
    r = amb.cliente.get("/termos")
    assert "Versão 2.0 · Vigência: 01/01/2027" in r.text and "<strong>forte</strong>" in r.text
    assert "<script>" not in r.text and "&lt;script&gt;" in r.text


def test_sem_o_texto_vigente_avisa_e_nao_mostra_o_antigo(amb, monkeypatch):
    class Quebrada(legal.VersaoDosTermos):
        def texto(self) -> str:
            raise FileNotFoundError("sem arquivo")

    amb.relogio.agora = datetime(2027, 2, 1, 15, 0, tzinfo=UTC)
    monkeypatch.setattr(legal, "VERSOES", (*legal.VERSOES, Quebrada("2.0", date(2027, 1, 1))))
    r = amb.cliente.get("/termos")
    assert r.status_code == 503 and "Não conseguimos mostrar" in r.text
    assert "Versão" not in r.text and "Quem somos" not in r.text


def test_privacidade_continua_redirecionando(amb):
    r = amb.cliente.get("/privacidade", follow_redirects=False)
    assert r.status_code == 302
