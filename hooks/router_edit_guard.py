#!/usr/bin/env python3
"""PreToolUse (Edit|Write|MultiEdit|NotebookEdit): trava o tier DIRETO em ~/code/<repo>.

Soma linhas alteradas (git diff --numstat HEAD + nao rastreados) dos arquivos de codigo
mais o alvo; passou de 40 linhas ou 2 arquivos: nega. Ignora .md, docs/, .router/,
openspec/ e .env*. Excecao: <repo>/.router/fallback-exit3 apontando para resultado.json
com status 'cota'. Falha aberta com aviso em erro inesperado.
"""
from __future__ import annotations

import subprocess
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from router_common import CODE_ROOT, cota_esgotada, deny, read_event, under_code  # noqa: E402

MAX_LINES = 40
MAX_FILES = 2
IGNORED_DIRS = {"docs", ".router", "openspec"}
MSG = ("passou do tier DIRETO: use despachar.sh/reparar.sh (limite: {l} linhas e {f} arquivos "
       "de codigo; agora {nl} linhas em {nf} arquivos: {lst}). Codigo vai por "
       "bash ~/.claude/skills/multi-model-agent-router/scripts/despachar.sh .router/<lote>.plano.md "
       "na conversa principal, com run_in_background.")


def git(repo: Path, *args: str) -> str:
    r = subprocess.run(["git", "-C", str(repo), *args], capture_output=True, text=True, timeout=5)
    return r.stdout if r.returncode == 0 else ""


def is_exempt(rel: Path) -> bool:
    if rel.suffix.lower() == ".md" or rel.name == ".env" or rel.name.startswith(".env."):
        return True
    return any(part in IGNORED_DIRS for part in rel.parts[:-1])


def count_lines(path: Path) -> int:
    try:
        with path.open("rb") as fh:
            return sum(1 for _ in fh)
    except OSError:
        return 0


MSG_ENTREGUE = ("arquivo entregue pelo worker (lote {lote}): não reescreva à mão. Corrija com "
                "reparar.sh (ou, se a cota acabou, .router/fallback-exit3).")


def registro_entregues(repo: Path, rel: Path) -> str:
    """Lote que entregou o arquivo (registro em <repo principal>/.router/entregues), ou ''."""
    comum = git(repo, "rev-parse", "--path-format=absolute", "--git-common-dir").strip()
    if not comum:
        return ""
    pasta = Path(comum).parent / ".router" / "entregues"
    alvo = rel.as_posix()
    try:
        arquivos = sorted(pasta.glob("*.txt"))
    except OSError:
        return ""
    for arq in arquivos:
        try:
            linhas = arq.read_text(encoding="utf-8", errors="ignore").splitlines()
        except OSError:
            continue
        if alvo in {x.strip() for x in linhas}:
            return arq.stem
    return ""


def main() -> int:
    ev = read_event()
    ti = ev.get("tool_input") or {}
    fp = str(ti.get("file_path") or ti.get("notebook_path") or "")
    if not fp:
        return 0
    target = Path(fp)
    if not target.is_absolute():
        target = Path(str(ev.get("cwd") or ".")) / target
    target = Path(target.absolute())
    if not under_code(str(target)):
        return 0
    try:
        top = target.relative_to(CODE_ROOT).parts
    except ValueError:
        return 0
    if len(top) < 2:
        return 0
    probe = target.parent if target.parent.exists() else CODE_ROOT / top[0]
    root_s = git(probe, "rev-parse", "--show-toplevel").strip()
    if not root_s:
        return 0
    repo = Path(root_s)
    if not under_code(str(repo)) or repo == CODE_ROOT:
        return 0
    try:
        rel_t = target.relative_to(repo)
    except ValueError:
        return 0
    if is_exempt(rel_t):
        return 0

    flag = repo / ".router" / "fallback-exit3"
    if flag.is_file():
        ref = flag.read_text(encoding="utf-8", errors="ignore").strip().splitlines()
        if ref and cota_esgotada(ref[0], repo):
            return 0

    lote = registro_entregues(repo, rel_t)
    if lote:
        deny(MSG_ENTREGUE.format(lote=lote))
        return 0

    files: dict[str, int] = {}
    for line in git(repo, "diff", "--numstat", "HEAD").splitlines():
        parts = line.split("\t", 2)
        if len(parts) != 3:
            continue
        add, dele, name = parts
        if " => " in name:
            continue
        n = (int(add) if add.isdigit() else 0) + (int(dele) if dele.isdigit() else 0)
        if not is_exempt(Path(name)):
            files[name] = n
    for name in git(repo, "ls-files", "--others", "--exclude-standard").splitlines():
        if name and not is_exempt(Path(name)):
            files[name] = count_lines(repo / name)
    files.setdefault(str(rel_t), 0)

    nl, nf = sum(files.values()), len(files)
    if nl > MAX_LINES or nf > MAX_FILES:
        lst = ", ".join(sorted(files)[:6])
        deny(MSG.format(l=MAX_LINES, f=MAX_FILES, nl=nl, nf=nf, lst=lst))
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except Exception as exc:  # falha aberta
        sys.stderr.write(f"[router_edit_guard] erro inesperado, liberando: {exc!r}\n")
        sys.exit(0)
