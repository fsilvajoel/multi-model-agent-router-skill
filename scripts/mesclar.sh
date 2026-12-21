#!/usr/bin/env bash
# Mescla branches router/* numa branch de integração (worktree própria), valida e, se falhar, repara.
# Uso: bash mesclar.sh --integracao <branch> [--base <ref>] [--validar "<cmd>"] [--baseline <arq>] <branch1> [branch2 ...]   (rodar na raiz do repo)
# Nunca toca o checkout principal nem main/master; nunca faz push; nunca usa --no-verify nem desliga hooks.
# Códigos: 0 tudo ok | 1 conflito, branch inválida, hook recusou ou validação falhou | 2 uso | 3 cota no reparo
# Baseline: --baseline <arq> | ROUTER_BASELINE_FILE | .router/<lote>.baseline (lote = último trecho do nome da integração, se existir):
#   falhas de teste que já estão no baseline não reprovam; ROUTER_BASELINE=0 desliga.
# Env de teste: MESCLAR_REPARAR_BIN (padrão: reparar.sh ao lado; recebe <pedido.md>, roda dentro da worktree, lê CAUSA).
set -uo pipefail
LIB_ENTREGUES="$(cd "$(dirname "$0")" && pwd)/lib-entregues.sh"
REPARAR="${MESCLAR_REPARAR_BIN:-$(dirname "$(realpath "${BASH_SOURCE[0]}")")/reparar.sh}"
. "$(dirname "$(realpath "${BASH_SOURCE[0]}")")/lib-baseline.sh"
TRAILER="Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>"

uso() { echo "uso: mesclar.sh --integracao <branch> [--base <ref>] [--validar \"<cmd>\"] <branch1> [branch2 ...]"; exit 2; }
INTEG=""; BASE="HEAD"; VALIDAR=""; BRANCHES=()
while [ $# -gt 0 ]; do
  case "$1" in
    --integracao) [ $# -ge 2 ] || uso; INTEG="$2"; shift 2 ;;
    --base) [ $# -ge 2 ] || uso; BASE="$2"; shift 2 ;;
    --validar) [ $# -ge 2 ] || uso; VALIDAR="$2"; shift 2 ;;
    --baseline) [ $# -ge 2 ] || uso; ROUTER_BASELINE_FILE="$2"; shift 2 ;;
    -h|--help) uso ;;
    -*) uso ;;
    *) BRANCHES+=("$1"); shift ;;
  esac
done
if [ -z "$INTEG" ] || [ "${#BRANCHES[@]}" -eq 0 ]; then uso; fi
command -v jq > /dev/null || { echo "ERRO: jq não encontrado"; exit 2; }
git check-ref-format --branch "$INTEG" > /dev/null 2>&1 || { echo "ERRO: nome de branch inválido: $INTEG"; exit 2; }
case "$INTEG" in main|master) echo "ERRO: a integração nunca pode ser main/master"; exit 2 ;; esac
REPO="$(git rev-parse --show-toplevel 2>/dev/null)" || { echo "ERRO: fora de um repositório git"; exit 2; }
BASE_SHA="$(git -C "$REPO" rev-parse --verify --quiet "$BASE^{commit}")" || { echo "ERRO: --base inválida: $BASE"; exit 2; }

SAN="$(printf '%s' "$INTEG" | tr -c 'A-Za-z0-9._\n-' '-')"
WT="${REPO}-wt-integ-${SAN}"
mkdir -p "$REPO/.router"
if [ -z "${ROUTER_BASELINE_FILE:-}" ] && [ -f "$REPO/.router/${INTEG##*/}.baseline" ]; then ROUTER_BASELINE_FILE="$REPO/.router/${INTEG##*/}.baseline"; fi
export ROUTER_BASELINE_FILE
IGN_ALL=""
EXCL="$(git -C "$REPO" rev-parse --path-format=absolute --git-path info/exclude)"
grep -qxF '.router/' "$EXCL" 2>/dev/null || { mkdir -p "$(dirname "$EXCL")"; echo '.router/' >> "$EXCL"; }

if [ -d "$WT" ]; then
  [ "$(git -C "$WT" symbolic-ref --short HEAD 2>/dev/null)" = "$INTEG" ] || { echo "ERRO: $WT existe mas não está na branch $INTEG"; exit 2; }
  [ -z "$(git -C "$WT" status --porcelain)" ] || { echo "ERRO: worktree $WT com alterações pendentes"; exit 2; }
elif git -C "$REPO" show-ref --verify --quiet "refs/heads/$INTEG"; then
  git -C "$REPO" worktree add "$WT" "$INTEG" > /dev/null 2>&1 || { echo "ERRO: não consegui criar worktree de $INTEG (em uso?)"; exit 2; }
else
  git -C "$REPO" worktree add -b "$INTEG" "$WT" "$BASE_SHA" > /dev/null 2>&1 || { echo "ERRO: não consegui criar worktree/branch $INTEG"; exit 2; }
fi

SAIDA=()
MESCLADAS=(); CONFLITOS=(); FALHAS=()
START="$(git -C "$WT" rev-parse HEAD)"
LOGV="$REPO/.router/integ-${SAN}.log"
git_wt() { git -C "$WT" "$@"; }

# ---- mesclas
for B in "${BRANCHES[@]}"; do
  if ! git -C "$REPO" rev-parse --verify --quiet "refs/heads/$B^{commit}" > /dev/null; then
    FALHAS+=("$B"); SAIDA+=("❌ $B: branch inexistente"); continue
  fi
  if git_wt merge-base --is-ancestor "$B" HEAD 2> /dev/null; then
    MESCLADAS+=("$B"); SAIDA+=("✅ $B: já contida"); continue
  fi
  MOUT="$(git_wt merge --no-ff -m "chore(router): merge $B" -m "$TRAILER" "$B" 2>&1 < /dev/null)"; RC=$?
  if [ "$RC" -eq 0 ]; then
    MESCLADAS+=("$B"); SAIDA+=("✅ $B: mesclada")
  else
    ARQ="$(git_wt diff --name-only --diff-filter=U | head -n 5 | paste -sd, -)"
    git_wt merge --abort > /dev/null 2>&1 || git_wt reset --merge > /dev/null 2>&1
    if [ -n "$ARQ" ]; then
      CONFLITOS+=("$B"); SAIDA+=("❌ $B: conflito: $ARQ")
    else
      FALHAS+=("$B"); SAIDA+=("❌ $B: merge recusado: $(printf '%s' "$MOUT" | tail -n 1 | cut -c1-100)")
    fi
  fi
done

# ---- validação
ETAPAS=(); CMDS=()
instalar() {
  [ -f "$WT/package.json" ] && [ ! -d "$WT/node_modules" ] || return 0
  if [ -f "$WT/pnpm-lock.yaml" ]; then (cd "$WT" && pnpm install --frozen-lockfile --prefer-offline)
  elif [ -f "$WT/yarn.lock" ]; then (cd "$WT" && yarn install --frozen-lockfile)
  elif [ -f "$WT/package-lock.json" ]; then (cd "$WT" && npm ci)
  else (cd "$WT" && npm install); fi
}
detectar() {
  if [ -n "$VALIDAR" ]; then ETAPAS=(validar); CMDS=("$VALIDAR"); return; fi
  if [ -f "$WT/package.json" ]; then
    local PM=npm S
    [ -f "$WT/pnpm-lock.yaml" ] && PM=pnpm
    [ -f "$WT/yarn.lock" ] && PM=yarn
    for S in lint typecheck test build; do
      if jq -e --arg s "$S" '(.scripts // {}) | has($s)' "$WT/package.json" > /dev/null 2>&1; then
        ETAPAS+=("$S"); CMDS+=("$PM run $S")
      fi
    done
  elif [ -f "$WT/pyproject.toml" ]; then
    ETAPAS=(pytest); CMDS=("python3 -m pytest -q")
  fi
}
ETAPA_FALHOU=""
validar() { # roda as etapas em ordem; para na primeira falha
  ETAPA_FALHOU=""
  { echo "# integ $INTEG: $(date -Iseconds)"; } > "$LOGV"
  local I
  for I in "${!ETAPAS[@]}"; do
    echo "# etapa ${ETAPAS[$I]}: ${CMDS[$I]}" >> "$LOGV"
    local SL RC IGN; SL="$(mktemp)"
    (cd "$WT" && timeout 15m bash -e -o pipefail -c "${CMDS[$I]}" < /dev/null) > "$SL" 2>&1; RC=$?
    cat "$SL" >> "$LOGV"
    if [ "$RC" -ne 0 ]; then
      if [ "$RC" -ne 124 ] && [ "$RC" -ne 127 ] && IGN="$(baseline_so_preexistentes "$SL")"; then
        IGN_ALL+="$IGN"$'\n'; printf '%s\n' "$IGN" >> "$LOGV"   # só falhas pré-existentes: segue
      else
        rm -f "$SL"; ETAPA_FALHOU="${ETAPAS[$I]}"; return 1
      fi
    fi
    rm -f "$SL"
  done
  return 0
}

detectar
VAL_OK=1; VAL_TXT=""; REPAROU=0; COTA=0
if [ "${#ETAPAS[@]}" -eq 0 ]; then
  VAL_TXT="✅ validação: nenhuma detectada (nada rodou)"
else
  if ! instalar > "$REPO/.router/integ-${SAN}.install.log" 2>&1; then
    VAL_OK=0; ETAPA_FALHOU="install"; VAL_TXT="❌ validação: falhou em install (ver .router/integ-${SAN}.install.log)"
  elif validar; then
    VAL_TXT="✅ validação: ok (${ETAPAS[*]})"
  else
    ETAPA1="$ETAPA_FALHOU"
    TOCADOS="$(git_wt diff --name-only "$START" HEAD)"
    PEDIDO="$REPO/.router/integ-${SAN}.md"
    if [ -z "$TOCADOS" ]; then
      VAL_OK=0; VAL_TXT="❌ validação: falhou em $ETAPA1 (sem arquivos mesclados para reparar)"
    else
      CAUSA_TXT="$(grep -vE '^# ' "$LOGV" | tail -n 80)"
      {
        echo "# Pedido: reparar integração $INTEG"
        echo "Papel: reparador"
        echo
        echo "## Objetivo"
        echo "Fazer a validação da branch de integração $INTEG passar após mesclar: ${MESCLADAS[*]:-nenhuma}."
        echo
        echo "## Pode criar ou alterar (só estes)"
        while IFS= read -r T; do printf -- '- %s%s%s\n' '`' "$T" '`'; done <<< "$TOCADOS"
        echo
        echo "## Como validar"
        echo '```bash'
        printf '%s\n' "${CMDS[@]}"
        echo '```'
      } > "$PEDIDO"
      (cd "$WT" && CAUSA="$CAUSA_TXT" bash "$REPARAR" "$PEDIDO") > "$REPO/.router/integ-${SAN}.reparo.out" 2>&1; RR=$?
      if [ "$RR" -eq 3 ]; then
        COTA=1; VAL_OK=0; VAL_TXT="❌ validação: falhou em $ETAPA1; reparo sem cota (exit 3)"
      elif [ "$RR" -ne 0 ]; then
        VAL_OK=0; VAL_TXT="❌ validação: falhou em $ETAPA1; reparo exit $RR"
      else
        REPAROU=1
        if [ -n "$(git_wt status --porcelain)" ]; then
          git_wt add -A > /dev/null 2>&1
          if ! CMSG="$(git_wt commit -q -m "fix: integração $INTEG" -m "$TRAILER" 2>&1 < /dev/null)"; then
            VAL_OK=0; VAL_TXT="❌ validação: reparo ok mas commit recusado: $(printf '%s' "$CMSG" | tail -n 1 | cut -c1-100)"
            git_wt reset -q > /dev/null 2>&1
          fi
        fi
        if [ "$VAL_OK" -eq 1 ]; then
          if validar; then VAL_TXT="✅ validação: ok após reparo (falhou em $ETAPA1)"
          else VAL_OK=0; VAL_TXT="❌ validação: falhou em $ETAPA_FALHOU mesmo após reparo"; fi
        fi
      fi
    fi
  fi
fi
SAIDA+=("$VAL_TXT")
while IFS= read -r L; do [ -n "$L" ] && SAIDA+=("⚠️ $L"); done < <(printf '%s' "$IGN_ALL" | sort -u)

# ---- resultado
FINAL="$(git_wt rev-parse --short HEAD)"
FINAL_FULL="$(git_wt rev-parse HEAD)"
SAIDA+=("commit final: $FINAL (branch $INTEG)" "worktree: $WT")
OK=1
{ [ "${#CONFLITOS[@]}" -gt 0 ] || [ "${#FALHAS[@]}" -gt 0 ] || [ "$VAL_OK" -eq 0 ]; } && OK=0
lista() { if [ "$#" -eq 0 ]; then echo '[]'; else printf '%s\n' "$@" | jq -R . | jq -s .; fi; }
jq -n --arg integ "$INTEG" --arg base "$BASE_SHA" --arg wt "$WT" --arg commit "$FINAL_FULL" \
  --arg status "$([ "$OK" -eq 1 ] && echo ok || echo falhou)" --arg etapa "$ETAPA_FALHOU" \
  --argjson valok "$VAL_OK" --argjson reparou "$REPAROU" --argjson cota "$COTA" \
  --argjson mescladas "$(lista "${MESCLADAS[@]}")" --argjson conflitos "$(lista "${CONFLITOS[@]}")" \
  --argjson falhas "$(lista "${FALHAS[@]}")" \
  '{integracao:$integ,status:$status,base:$base,commit:$commit,worktree:$wt,mescladas:$mescladas,conflitos:$conflitos,falhas:$falhas,
    validacao:{ok:($valok==1),etapa_falhou:$etapa,reparada:($reparou==1)},cota:($cota==1)}' > "$REPO/.router/integ-${SAN}.json"

printf '%s\n' "${SAIDA[@]}" | head -n 12
[ "$COTA" -eq 1 ] && exit 3
if [ "$OK" -eq 1 ]; then
  . "$LIB_ENTREGUES"; for B_ in "${BRANCHES[@]}"; do limpar_entregues "${B_#router/}"; done; limpar_entregues "integ-$SAN"
  exit 0
fi
exit 1
