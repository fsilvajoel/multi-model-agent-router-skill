"""Funcoes comuns dos hooks do router (multi-model-agent-router)."""
from __future__ import annotations

import json
import os
import sys
from pathlib import Path
from typing import Any

CODE_ROOT = Path(os.environ.get("ROUTER_CODE_ROOT", "/home/debian/code"))
DENY_ID = "PreToolUse"


def under_code(path: str) -> bool:
    try:
        Path(path).resolve().relative_to(CODE_ROOT)
        return True
    except (ValueError, OSError):
        return False


def deny(reason: str) -> None:
    out: dict[str, Any] = {
        "hookSpecificOutput": {
            "hookEventName": DENY_ID,
            "permissionDecision": "deny",
            "permissionDecisionReason": reason,
        }
    }
    sys.stdout.write(json.dumps(out, ensure_ascii=False))


def cota_esgotada(result_path: str, base: Path | None = None) -> bool:
    """True se o resultado.json (objeto ou lote em array) indica status 'cota'."""
    p = Path(result_path.strip())
    if not p.is_absolute() and base is not None:
        p = base / p
    try:
        data = json.loads(p.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return False
    items = data if isinstance(data, list) else [data]
    return any(isinstance(i, dict) and i.get("status") == "cota" for i in items)


def read_event() -> dict[str, Any]:
    raw = sys.stdin.read()
    ev = json.loads(raw) if raw.strip() else {}
    return ev if isinstance(ev, dict) else {}
