"""Verificação automática do Trato: segredos, backend (lint + testes), app, painel e site web.

Uso: python harness/verificar.py [--etapa segredos|backend|app|admin|web]   (ou harness/verificar.ps1 / harness/verificar.sh)
Sai com código 1 se qualquer etapa falhar.
"""

from __future__ import annotations

import argparse
import os
import re
import shutil
import subprocess
import sys
from pathlib import Path

RAIZ = Path(__file__).resolve().parent.parent
BACKEND = RAIZ / "backend"
APP = RAIZ / "app"
ADMIN = RAIZ / "admin"
WEB = RAIZ / "web"
PROJETOS_FLUTTER = (APP, ADMIN)

# Padrões de segredo. Nomes de variáveis sozinhos (ex.: STRIPE_SECRET_KEY=) não disparam.
PADROES_SEGREDO = {
    "chave Stripe": re.compile(r"\b(sk|rk|pk)_(live|test)_[0-9A-Za-z]{10,}"),
    "webhook Stripe": re.compile(r"\bwhsec_[0-9A-Za-z]{10,}"),
    "JWT (chave Supabase)": re.compile(r"\beyJ[0-9A-Za-z_-]{10,}\.eyJ[0-9A-Za-z_-]{10,}\.[0-9A-Za-z_-]{10,}"),
    "token GitHub": re.compile(r"\b(ghp|gho|ghs|ghu|github_pat)_[0-9A-Za-z_]{20,}"),
    "chave privada": re.compile(r"-----BEGIN [A-Z ]*PRIVATE KEY-----"),
    "chave AWS": re.compile(r"\bAKIA[0-9A-Z]{16}\b"),
    "URL com senha": re.compile(r"[a-z]+://[^\s:/@]+:[^\s@/]{6,}@"),
    "senha atribuída": re.compile(
        r"(?i)\b(password|senha|secret|api_key|apikey|token)\b\s*[:=]\s*['\"][^'\"\s]{6,}['\"]"
    ),
}
# Exceções estreitas da varredura de segredos (arquivo + padrão + formato exato da linha).
# Só valem para a senha de uma CONTA DE TESTE em testes do app: chamada `entrarComEmail` com e-mail
# de domínio teste.com e senha no formato palavra-palavra-dígito (veja a regex abaixo). A varredura
# continua ligada para todo o resto, inclusive para o restante desses mesmos arquivos.
_LINHA_LOGIN_DE_TESTE = re.compile(
    r"entrarComEmail\(\s*email:\s*'[^'\s]+@teste\.com',\s*senha:\s*'[a-z]+-[a-z]+-\d'\s*\)"
)
EXCECOES_SEGREDO: dict[tuple[str, str], re.Pattern[str]] = {
    ("app/test/dados/fluxo_ligado_test.dart", "senha atribuída"): _LINHA_LOGIN_DE_TESTE,
    ("app/test/qa_correcoes_test.dart", "senha atribuída"): _LINHA_LOGIN_DE_TESTE,
}
EXTENSOES_BINARIAS = {
    ".pdf", ".png", ".jpg", ".jpeg", ".gif", ".webp", ".ico", ".ttf", ".otf", ".woff", ".woff2",
    ".apk", ".aab", ".ipa", ".so", ".jar", ".zip", ".gz", ".wasm", ".symbols",
}


def titulo(texto: str) -> None:
    print(f"\n== {texto} ==", flush=True)


def arquivos_do_projeto() -> list[Path]:
    """Arquivos versionados ou novos, respeitando o .gitignore."""
    saida = subprocess.run(
        ["git", "ls-files", "-co", "--exclude-standard", "-z"],
        cwd=RAIZ, capture_output=True, check=True,
    ).stdout.decode("utf-8")
    return [RAIZ / p for p in saida.split("\0") if p]


def checar_segredos() -> bool:
    titulo("Segredos")
    ok = True
    for arquivo in arquivos_do_projeto():
        if arquivo.suffix.lower() in EXTENSOES_BINARIAS or not arquivo.is_file():
            continue
        if arquivo.name == ".env" or (arquivo.name.startswith(".env.") and arquivo.name != ".env.example"):
            print(f"FALHA: {arquivo.relative_to(RAIZ)} não pode ser versionado")
            ok = False
            continue
        texto = arquivo.read_text(encoding="utf-8", errors="ignore")
        for numero, linha in enumerate(texto.splitlines(), start=1):
            if "verificar: ignorar" in linha:
                continue
            for nome, padrao in PADROES_SEGREDO.items():
                if padrao.search(linha):
                    excecao = EXCECOES_SEGREDO.get((arquivo.relative_to(RAIZ).as_posix(), nome))
                    if excecao is not None and excecao.search(linha):
                        continue
                    print(f"FALHA: possível {nome} em {arquivo.relative_to(RAIZ)}:{numero}")
                    ok = False
    if ok:
        print("ok — nenhum segredo encontrado")
    return ok


def checar_defines() -> bool:
    """M14: nenhum --dart-define com segredo (ver harness/verificar_defines.py)."""
    import verificar_defines

    return verificar_defines.main() == 0


def checar_env_ignorado() -> bool:
    titulo(".env ignorado pelo git")
    resultado = subprocess.run(["git", "check-ignore", "-q", ".env"], cwd=RAIZ)
    if resultado.returncode == 0:
        print("ok")
        return True
    print("FALHA: .env não está no .gitignore")
    return False


def _arquivos_dart(projetos: tuple[Path, ...] = PROJETOS_FLUTTER) -> list[Path]:
    """Dart de lib/ dos projetos pedidos; sem argumento, app e painel admin (build/ e .dart_tool/ ficam de fora)."""
    return [a for pasta in projetos if (pasta / "lib").is_dir() for a in (pasta / "lib").rglob("*.dart")]


def checar_cores_soltas(projetos: tuple[Path, ...] = PROJETOS_FLUTTER) -> bool:
    """Regra 7: cor só no tema. Color(0x...) e Colors.* fora de lib/tema/ falham."""
    titulo(f"{', '.join(p.name for p in projetos)} — cores fora do tema")
    padrao = re.compile(r"\bColor\(\s*0x|\bColor\.fromARGB\(|\bColor\.fromRGBO\(|\bColors\.(?!transparent\b)")
    ok = True
    for arquivo in _arquivos_dart(projetos):
        if arquivo.parent.name == "tema" or "tema" in arquivo.relative_to(RAIZ).parts[:-1]:
            continue
        for numero, linha in enumerate(arquivo.read_text(encoding="utf-8").splitlines(), start=1):
            if padrao.search(linha):
                print(f"FALHA: cor solta em {arquivo.relative_to(RAIZ)}:{numero} — use CoresTrato")
                ok = False
    if ok:
        print("ok")
    return ok


# Textos proibidos pela decisão D13 (Auditoria V2). Só valem em texto de tela: comentários ficam livres.
TEXTOS_PROIBIDOS = re.compile(
    r"(?i)escrow|garantia total|profissional seguro|reembolso autom[aá]tico"
    r"|menor taxa do mercado|atendimento 24\s*/\s*7|24\s*/\s*7|24 horas por dia"
)


def checar_textos_proibidos(projetos: tuple[Path, ...] = PROJETOS_FLUTTER) -> bool:
    """D13: o app não pode exibir promessas proibidas. Comentários (//) são ignorados;
    `verificar: ignorar` na linha libera um caso justificado."""
    titulo(f"{', '.join(p.name for p in projetos)} — textos proibidos (D13)")
    ok = True
    for arquivo in _arquivos_dart(projetos):
        for numero, linha in enumerate(arquivo.read_text(encoding="utf-8").splitlines(), start=1):
            codigo = linha.split("//", 1)[0] if linha.lstrip().startswith("//") else linha
            if linha.lstrip().startswith("//") or "verificar: ignorar" in linha:
                continue
            if TEXTOS_PROIBIDOS.search(codigo):
                print(f"FALHA: texto proibido (D13) em {arquivo.relative_to(RAIZ)}:{numero}")
                ok = False
    if ok:
        print("ok")
    return ok


def python_do_backend() -> str:
    """Python do backend: $TRATO_PYTHON, backend/.venv, .venv da raiz ou o python que roda este script."""
    if (env := os.environ.get("TRATO_PYTHON")) and Path(env).exists():
        return env
    sub = "Scripts/python.exe" if sys.platform == "win32" else "bin/python"
    for venv in (BACKEND / ".venv", RAIZ / ".venv"):
        if (venv / sub).exists():
            return str(venv / sub)
    return sys.executable


def faltam_modulos(py: str, modulos: list[str]) -> list[str]:
    """Módulos que o python do backend não consegue importar."""
    faltam = []
    for modulo in modulos:
        achou = subprocess.run([py, "-c", f"import {modulo}"], capture_output=True)
        if achou.returncode != 0:
            faltam.append(modulo)
    return faltam


def rodar(
    passo: str, comando: list[str], pasta: Path, env: dict[str, str] | None = None
) -> bool:
    titulo(passo)
    resultado = subprocess.run(comando, cwd=pasta, env=env)
    if resultado.returncode != 0:
        print(f"FALHA: {passo}")
        return False
    return True


def rodar_testes_flutter(flutter: str, pasta: Path) -> bool:
    """`flutter test`; no CI usa `--reporter expanded` e resume as falhas em $GITHUB_STEP_SUMMARY."""
    resumo = os.environ.get("GITHUB_STEP_SUMMARY")
    if not os.environ.get("GITHUB_ACTIONS"):
        return rodar(f"{pasta.name} — testes (flutter test)", [flutter, "test"], pasta)
    titulo(f"{pasta.name} — testes (flutter test --reporter expanded)")
    proc = subprocess.Popen(
        [flutter, "test", "--reporter", "expanded"], cwd=pasta, stdout=subprocess.PIPE,
        stderr=subprocess.STDOUT, text=True, encoding="utf-8", errors="replace",
    )
    linhas: list[str] = []
    for linha in proc.stdout or []:
        print(linha, end="", flush=True)
        linhas.append(linha.rstrip("\n"))
    proc.wait()
    if resumo:
        escrever_resumo_testes(Path(resumo), linhas, proc.returncode, pasta.name)
    if proc.returncode != 0:
        print(f"FALHA: {pasta.name} — testes (flutter test)")
        return False
    return True


def escrever_resumo_testes(
    destino: Path, linhas: list[str], codigo: int, destino_projeto: str = ""
) -> None:
    inicio = re.compile(r"^\d\d:\d\d \+\d+")
    falhos: list[str] = []
    blocos: list[str] = []
    atual: list[str] | None = None
    for linha in linhas:
        if inicio.match(linha):
            if atual is not None:
                blocos.append("\n".join(atual))
                atual = None
            if "[E]" in linha:
                nome = linha.split(": ", 1)[-1].replace("[E]", "").strip()
                if nome not in falhos:
                    falhos.append(nome)
                atual = [linha]
        elif atual is not None:
            atual.append(linha)
    if atual is not None:
        blocos.append("\n".join(atual))
    ultima = next((ln for ln in reversed(linhas) if inicio.match(ln)), "")
    projeto = destino_projeto or "App"
    saida = [f"### {projeto} — flutter test: {'OK' if codigo == 0 else 'FALHOU'}", "", f"`{ultima}`", ""]
    if falhos:
        saida += [f"**{len(falhos)} teste(s) falharam**", "", "<details><summary>Nomes</summary>", ""]
        saida += [f"- {n}" for n in falhos] + ["", "</details>", ""]
        saida += [f"**Primeiros {min(30, len(blocos))} erros**", ""]
        for bloco in blocos[:30]:
            saida += ["```", bloco[:1500], "```"]
    with destino.open("a", encoding="utf-8") as f:
        f.write("\n".join(saida) + "\n")


def interpretar_shard(valor: str) -> tuple[int, int]:
    """Aceita 'I/N' com 1 <= I <= N."""
    partes = valor.split("/")
    if len(partes) != 2 or not all(p.isdigit() for p in partes):
        raise argparse.ArgumentTypeError("use o formato I/N, ex.: 1/4")
    indice, total = int(partes[0]), int(partes[1])
    if total < 1 or not (1 <= indice <= total):
        raise argparse.ArgumentTypeError("shard inválido: precisa ser 1 <= I <= N")
    return indice, total


def checar_backend(shard: tuple[int, int] | None = None) -> bool:
    py = python_do_backend()
    # fastapi/psycopg/jwt: dependências de execução; ruff/pytest/httpx: extras `dev`.
    if faltam := faltam_modulos(py, ["ruff", "pytest", "httpx", "fastapi", "psycopg", "jwt"]):
        titulo("Backend — ambiente")
        print(f"FALHA: python usado: {py}")
        print(f"FALHA: faltam no ambiente: {', '.join(faltam)}")
        print("Prepare o ambiente uma vez (cria backend/.venv e instala tudo):")
        print(r"  Windows:       .\harness\preparar-ambiente.ps1")
        print("  macOS/Linux:   ./harness/preparar-ambiente.sh")
        return False
    ok = True
    if shard is None or shard[0] == 1:
        ok = rodar("Backend — lint (ruff)", [py, "-m", "ruff", "check", "."], BACKEND) and ok
        ok = (
            rodar("Backend — formatação (ruff)", [py, "-m", "ruff", "format", "--check", "."], BACKEND)
            and ok
        )
    if shard is None:
        ok = rodar("Backend — testes (pytest)", [py, "-m", "pytest", "-q"], BACKEND) and ok
    else:
        indice, total = shard
        env = os.environ.copy()
        harness_dir = str(RAIZ / "harness")
        env["PYTHONPATH"] = (
            f"{harness_dir}{os.pathsep}{env['PYTHONPATH']}" if env.get("PYTHONPATH") else harness_dir
        )
        env["TRATO_PYTEST_SHARD"] = f"{indice}/{total}"
        ok = (
            rodar(
                f"Backend — testes (pytest {indice}/{total})",
                [py, "-m", "pytest", "-q", "-p", "pytest_shard"],
                BACKEND,
                env=env,
            )
            and ok
        )
    return ok

def achar_flutter() -> str | None:
    """Flutter no PATH, em $FLUTTER_ROOT ou na instalação padrão C:\\flutter."""
    if achado := shutil.which("flutter"):
        return achado
    nome = "flutter.bat" if sys.platform == "win32" else "flutter"
    for raiz in (os.environ.get("FLUTTER_ROOT"), "C:/flutter"):
        if raiz and (Path(raiz) / "bin" / nome).exists():
            return str(Path(raiz) / "bin" / nome)
    return None


def checar_flutter(nome: str, pasta: Path, opcoes_pub: tuple[str, ...] = ()) -> bool:
    flutter = achar_flutter()
    if not flutter:
        titulo(nome)
        print(f"AVISO: Flutter SDK não instalado — análise e testes de {nome} foram pulados.")
        return True
    if not pasta.is_dir():
        return True
    ok = rodar(f"{nome} — dependências", [flutter, "pub", "get", *opcoes_pub], pasta)
    ok = rodar(f"{nome} — análise (flutter analyze)", [flutter, "analyze"], pasta) and ok
    ok = rodar_testes_flutter(flutter, pasta) and ok
    return ok


def checar_app() -> bool:
    return checar_flutter("App", APP)


def checar_admin() -> bool:
    return checar_flutter("Painel admin", ADMIN)


def checar_web() -> bool:
    """Site web: cores, textos, dependências travadas no pubspec.lock, analyze, testes e build web.

    O build só prova que compila: vai sem --dart-define e sai em build/verificar_web, sem tocar no
    build/web que a Vercel publica. O build para publicar é o web/tool/build_web.py.
    """
    if not (WEB / "pubspec.yaml").is_file():
        titulo("Site web")
        print("FALHA: web/pubspec.yaml não encontrado")
        return False
    ok = checar_cores_soltas((WEB,))
    ok = checar_textos_proibidos((WEB,)) and ok
    ok = checar_flutter("Site web", WEB, ("--enforce-lockfile",)) and ok
    if flutter := achar_flutter():
        saida = WEB / "build" / "verificar_web"
        comando = [flutter, "build", "web", "--release", "--output", str(saida)]
        ok = rodar("Site web — build (flutter build web)", comando, WEB) and ok
    return ok


ETAPAS = {
    "segredos": [checar_segredos, checar_env_ignorado, checar_defines],
    "backend": [checar_backend],
    "app": [checar_cores_soltas, checar_textos_proibidos, checar_app],
    "admin": [checar_cores_soltas, checar_textos_proibidos, checar_admin],
    "web": [checar_web],
}


def main() -> int:
    sys.stdout.reconfigure(encoding="utf-8")
    parser = argparse.ArgumentParser(description="Verificação do Trato.")
    parser.add_argument(
        "--etapa",
        choices=["todas", *ETAPAS],
        default="todas",
        help="roda só um grupo de checagens (o CI usa um job por grupo); padrão: todas",
    )
    parser.add_argument(
        "--backend-shard",
        type=interpretar_shard,
        default=None,
        metavar="I/N",
        help="divide os arquivos de teste do backend em N partes e roda só a parte I (ruff roda só na 1/N)",
    )
    args = parser.parse_args()
    grupos = list(ETAPAS) if args.etapa == "todas" else [args.etapa]
    resultados = [
        checar(args.backend_shard) if checar is checar_backend else checar()
        for grupo in grupos
        for checar in ETAPAS[grupo]
    ]
    titulo("Resultado")
    if all(resultados):
        print("TUDO OK")
        return 0
    print("VERIFICAÇÃO FALHOU")
    return 1


if __name__ == "__main__":
    sys.exit(main())
