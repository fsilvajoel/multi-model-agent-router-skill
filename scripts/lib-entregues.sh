#!/usr/bin/env bash
# Registro de entregas do router: arquivos que um worker entregou (commit) ou corrigiu (reparo).
# Lido pelo hook router_edit_guard.sh: o Claude não reescreve esses arquivos à mão (use reparar.sh).
# Fica em <repo principal>/.router/entregues/<lote>.txt e é apagado por mesclar.sh quando o lote é integrado.
# Uso: source lib-entregues.sh; registrar_entregues <lote> [commit]   |   limpar_entregues <lote>

registrar_entregues() { # $1 = nome do lote; $2 = commit (vazio = árvore de trabalho)
  local lote="$1" ref="${2:-}" comum dest
  comum="$(git rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" || return 0
  dest="$(dirname "$comum")/.router/entregues"
  mkdir -p "$dest" 2>/dev/null || return 0
  {
    if [ -n "$ref" ]; then git diff --name-only "$ref~1" "$ref" 2>/dev/null
    else git diff --name-only HEAD 2>/dev/null; git ls-files --others --exclude-standard 2>/dev/null; fi
  } | grep -v '^$' >> "$dest/$lote.txt" || true
  [ -f "$dest/$lote.txt" ] && sort -u -o "$dest/$lote.txt" "$dest/$lote.txt"
  return 0
}

limpar_entregues() { # $1 = nome do lote
  local comum
  comum="$(git rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" || return 0
  rm -f "$(dirname "$comum")/.router/entregues/$1.txt"
  return 0
}
