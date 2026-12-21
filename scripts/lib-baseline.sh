#!/usr/bin/env bash
# Baseline de testes: falhas que já existem na base não reprovam o gate (auditar.sh, reparar.sh, mesclar.sh).
# Arquivo: .router/<lote>.baseline (um id de teste por linha), apontado por ROUTER_BASELINE_FILE. ROUTER_BASELINE=0 desliga tudo.
# Ids reconhecidos na saída: pytest "FAILED|ERROR <id> [- msg]" (resumo curto) e "<id> FAILED|ERROR" (-v), jest/vitest "FAIL <arquivo>",
# mypy "arq:linha: error: msg  [código]" -> "arq:código" (sem número de linha; "arq:error" se não houver código).
# O resumo do pytest é garantido com PYTEST_ADDOPTS=-rfE (some se ROUTER_BASELINE=0).

baseline_ativo() { [ "${ROUTER_BASELINE:-1}" != 0 ]; }
if baseline_ativo && [[ " ${PYTEST_ADDOPTS:-} " != *" -rfE "* ]]; then export PYTEST_ADDOPTS="${PYTEST_ADDOPTS:+$PYTEST_ADDOPTS }-rfE"; fi

falhas_ids() { # stdin = saída de testes; ids únicos, um por linha
  sed -E 's/\x1b\[[0-9;]*[A-Za-z]//g' | awk '
    /^(FAILED|ERROR)[ \t]+/ { print $2; next }
    /^[A-Za-z0-9_.\/-]+\.py::[^ ]+[ \t]+(FAILED|ERROR)/ { print $1; next }
    /^[A-Za-z0-9_.\/@+~-]+:[0-9]+(:[0-9]+)?: error:/ {
      split($0, a, ":"); c = "error"
      if (match($0, /\[[a-z0-9-]+\][ \t]*$/)) c = substr($0, RSTART + 1, RLENGTH - 2)
      gsub(/[ \t]+$/, "", c); sub(/\]$/, "", c); sub(/^\[/, "", c)
      print a[1] ":" c; next }
    /^[ \t]*FAIL[ \t]+/ { s = $0; sub(/^[ \t]*FAIL[ \t]+/, "", s); sub(/[ \t]+$/, "", s); print s }' | sort -u
}

# baseline_so_preexistentes <log>: 0 se há ≥1 falha no log e TODAS estão no baseline (imprime "falha pré-existente ignorada: X", até 3 + resumo).
baseline_so_preexistentes() {
  baseline_ativo || return 1
  local B="${ROUTER_BASELINE_FILE:-}" IDS NOVAS N
  [ -n "$B" ] && [ -f "$B" ] || return 1
  IDS="$(falhas_ids < "$1")"
  [ -n "$IDS" ] || return 1
  NOVAS="$(printf '%s\n' "$IDS" | grep -vxFf "$B" || true)"
  [ -z "$NOVAS" ] || return 1
  printf '%s\n' "$IDS" | head -n 3 | sed 's/^/falha pré-existente ignorada: /'
  N="$(printf '%s\n' "$IDS" | wc -l)"
  [ "$N" -gt 3 ] && echo "falha pré-existente ignorada: (+$((N - 3)) outras)"
  return 0
}

# baseline_gerar <repo> <arquivo> <cmd>...: roda cada comando de validação na base e grava os ids que falham.
# 0 ok (arquivo escrito, pode estar vazio); 1 sem como obter (timeout, comando inexistente, falha sem ids reconhecíveis): nada é gravado.
baseline_gerar() {
  local REPO="$1" OUT="$2" CMD C CL IDS LOGB="${2%.baseline}.baseline.log" TODOS=""
  shift 2
  : > "$LOGB"; CL="$(mktemp)"
  for CMD in "$@"; do
    printf '# %s\n' "$CMD" >> "$LOGB"
    (cd "$REPO" && timeout 15m bash -e -o pipefail -c "$CMD" < /dev/null) > "$CL" 2>&1; C=$?
    cat "$CL" >> "$LOGB"
    [ "$C" -eq 0 ] && continue
    IDS="$(falhas_ids < "$CL")"
    if [ "$C" -eq 124 ] || [ "$C" -eq 127 ] || [ -z "$IDS" ]; then rm -f "$CL"; return 1; fi
    TODOS+="$IDS"$'\n'
  done
  rm -f "$CL"
  printf '%s' "$TODOS" | sed '/^$/d' | sort -u > "$OUT"
  return 0
}
