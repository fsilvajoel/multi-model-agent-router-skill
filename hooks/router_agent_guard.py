#!/usr/bin/env python3
"""PreToolUse (Agent|Task): trava disparo de subagente Claude em ~/code.

Regras: model explicito (exceto fork); opus exige 'Opus porque:'; prompt exige
'Router: sem-codigo' ou 'Router: fallback-exit3 <resultado.json>' (cota esgotada).
Falha aberta com aviso em erro inesperado.
"""
from __future__ import annotations

import re
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from router_common import cota_esgotada, deny, read_event, under_code  # noqa: E402

TAIL = (
    " Codigo vai por despachar.sh (ou reparar.sh) na conversa principal, com "
    "run_in_background: bash ~/.claude/skills/multi-model-agent-router/scripts/despachar.sh "
    ".router/<lote>.plano.md. Subagente Claude so para trabalho sem codigo, ou plano B "
    "quando o worker saiu com exit 3 (cota)."
)


def main() -> int:
    ev = read_event()
    if ev.get("tool_name") not in ("Agent", "Task"):
        return 0
    cwd = str(ev.get("cwd") or "")
    if not cwd or not under_code(cwd):
        return 0
    ti = ev.get("tool_input") or {}
    prompt = str(ti.get("prompt") or "")
    model = str(ti.get("model") or "").strip()
    stype = str(ti.get("subagent_type") or "").strip()

    if not model and stype != "fork":
        deny("Router: falta o parametro model no subagente (haiku, sonnet ou opus). "
             "Omitir herda o modelo da sessao." + TAIL)
        return 0
    if model == "opus" and not re.search(r"^\s*Opus porque:\s*\S", prompt, re.M):
        deny("Router: model=opus exige uma linha 'Opus porque: <criterio> - <evidencia>' "
             "no prompt. Sem ela, use sonnet ou haiku." + TAIL)
        return 0
    m = re.search(r"^\s*Router:\s*(\S+)(?:[ \t]+(\S+))?", prompt, re.M)
    if not m:
        deny("Router: o prompt do subagente precisa de uma linha 'Router: sem-codigo' ou "
             "'Router: fallback-exit3 <caminho do resultado.json>'." + TAIL)
        return 0
    val, arg = m.group(1), m.group(2)
    if val == "sem-codigo":
        return 0
    if val == "fallback-exit3":
        if not arg:
            deny("Router: fallback-exit3 exige o caminho do resultado.json." + TAIL)
            return 0
        if not cota_esgotada(arg, Path(cwd)):
            deny(f"Router: {arg} nao existe ou nao indica cota esgotada (status 'cota'); "
                 "fallback-exit3 so vale com exit 3 real do worker." + TAIL)
            return 0
        return 0
    deny(f"Router: valor '{val}' invalido; use 'sem-codigo' ou 'fallback-exit3 <resultado.json>'." + TAIL)
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except Exception as exc:  # falha aberta
        sys.stderr.write(f"[router_agent_guard] erro inesperado, liberando: {exc!r}\n")
        sys.exit(0)
