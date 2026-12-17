#!/usr/bin/env bash
# Funções comuns dos hooks do router (multi-model-agent-router). Dependências: jq, git, realpath.
# Hooks PreToolUse: stdin = JSON do evento; decisão "deny" em stdout (JSON); sem saída = liberar.
CODE_ROOT="$(realpath -m "${ROUTER_CODE_ROOT:-/home/debian/code}")"

hook_deny() { # $1 = motivo
  jq -nc --arg r "$1" '{hookSpecificOutput:{hookEventName:"PreToolUse",permissionDecision:"deny",permissionDecisionReason:$r}}'
}

under_code() { # $1 = caminho; 0 se está em CODE_ROOT (ou é ele)
  local p
  p="$(realpath -m -- "$1" 2>/dev/null)" || return 1
  case "$p/" in "$CODE_ROOT"/*) return 0 ;; esac
  return 1
}

cota_esgotada() { # $1 = caminho do resultado.json (relativo a $2, se houver); 0 se status 'cota'
  local p="$1"
  [ -n "$p" ] || return 1
  case "$p" in /*) ;; *) [ -n "${2:-}" ] && p="$2/$p" ;; esac
  [ -f "$p" ] || return 1
  jq -e 'if type == "array" then any(.[]; type == "object" and .status == "cota")
         elif type == "object" then .status == "cota" else false end' "$p" >/dev/null 2>&1
}

# Trata falha inesperada sem bloquear a sessão (fail-open, como os hooks em Python).
hook_run() { # $1 = nome do hook; demais = função principal e argumentos
  local nome="$1"; shift
  "$@" || { echo "[$nome] erro inesperado, liberando" >&2; exit 0; }
  exit 0
}
