#!/usr/bin/env bash
# Despacha um lote de pedidos: cada um vira um executar.sh (worktree + worker + gates + revisão + commit), até 6 em paralelo.
# Feito para UMA chamada do Claude com run_in_background.
# Uso: bash despachar.sh <pedido1.md|dir> [pedido2.md ...] [--base <ref>] [--repo <dir>]
#   Diretório: pega os *.md dele (ignora *-fix<n>.md, *-corr<n>.md, *-revisao.md, *-r2.md e contexto-projeto.md).
# Antes de tudo confere que as listas "Pode criar ou alterar" não se cruzam (se cruzam, aborta e diz quais).
# Saída: uma linha por tarefa + uma linha de total; JSONs em <repo>/.router/lote-<data>.json.
# Plano: se o argumento é um .md cujo conteúdo começa com "# Lote:", roda expandir.sh antes (exit≠0 → aborta com a mensagem dele, exit 2)
#   e despacha o diretório gerado (<repo>/.router/<lote>/).
# Se houver falha, roda triar.sh em cada tarefa falha e acrescenta 1 linha: "<tarefa>: <categoria> → <acao>: <ajuste>" + caminho das triagens.
# Códigos: 0 todas prontas | 1 alguma falhou | 2 uso / listas cruzadas
# Env: DESPACHAR_MAX (padrão 6), DESPACHAR_ESPERA (s entre tentativas após sem vaga; padrão 60),
#      DESPACHAR_TENTATIVAS (padrão 10), EXECUTAR_BIN (troca o executar.sh, p/ testes),
#      DESPACHAR_TRIAR=0 (desliga a triagem), EXPANDIR_BIN / TRIAR_BIN (trocam expandir.sh / triar.sh, p/ testes; TRIAR_CLAUDE_BIN vale para o triar).
set -uo pipefail
AQUI="$(dirname "$(realpath "${BASH_SOURCE[0]}")")"
# shellcheck source=/dev/null
. "$AQUI/lib-pedido.sh"
EXECUTAR="${EXECUTAR_BIN:-$AQUI/executar.sh}"
EXPANDIR="${EXPANDIR_BIN:-$AQUI/expandir.sh}"
TRIAR="${TRIAR_BIN:-$AQUI/triar.sh}"
MAX="${DESPACHAR_MAX:-6}"; [ "$MAX" -gt 6 ] && MAX=6
ESPERA="${DESPACHAR_ESPERA:-60}"
TENT_MAX="${DESPACHAR_TENTATIVAS:-10}"
T0=$SECONDS

uso() { echo "uso: despachar.sh <pedido.md|dir> [...] [--base <ref>] [--repo <dir>]"; exit 2; }
PEDIDOS=(); EXTRA=(); REPO=""; PLANOS=()
add_dir() {
  local F
  while IFS= read -r -d '' F; do
    case "$(basename "$F")" in
      contexto-projeto.md|*-fix[0-9]*.md|*-corr[0-9]*.md|*-revisao.md|*-r2.md) ;;
      *) PEDIDOS+=("$(realpath "$F")") ;;
    esac
  done < <(find "$1" -maxdepth 1 -type f -name '*.md' -print0 | sort -z)
}
is_plano() { [ -f "$1" ] && grep -m1 -v '^[[:space:]]*$' "$1" 2>/dev/null | grep -qE '^#[[:space:]]*Lote:'; }
while [ $# -gt 0 ]; do
  case "$1" in
    --base) [ $# -ge 2 ] || uso; EXTRA+=(--base "$2"); shift 2 ;;
    --repo) [ $# -ge 2 ] || uso; REPO="$2"; shift 2 ;;
    -h|--help) uso ;;
    *)
      if [ -d "$1" ]; then add_dir "$1"
      elif is_plano "$1"; then PLANOS+=("$(realpath "$1")")
      elif [ -f "$1" ]; then PEDIDOS+=("$(realpath "$1")")
      else echo "ERRO: não existe: $1"; exit 2; fi
      shift ;;
  esac
done
for PL in "${PLANOS[@]}"; do
  OUT_EXP="$(bash "$EXPANDIR" "$PL" ${REPO:+--repo "$REPO"} 2>&1)"; CE=$?
  if [ "$CE" -ne 0 ]; then echo "ABORTADO: expandir.sh falhou (exit $CE) para $(basename "$PL"):"; printf '%s\n' "$OUT_EXP"; exit 2; fi
  printf '%s\n' "$OUT_EXP" | head -n 1
  DIR_EXP="$(printf '%s\n' "$OUT_EXP" | sed -nE '1s/^OK lote .* pedido\(s\) em (.+)$/\1/p')"
  [ -d "$DIR_EXP" ] || { echo "ABORTADO: expandir.sh não informou o diretório gerado."; exit 2; }
  add_dir "$DIR_EXP"
done
[ "${#PEDIDOS[@]}" -gt 0 ] || uso
[ -n "$REPO" ] || REPO="$(git rev-parse --show-toplevel 2>/dev/null || git -C "$(dirname "${PEDIDOS[0]}")" rev-parse --show-toplevel 2>/dev/null)"
if [ -z "$REPO" ] || ! git -C "$REPO" rev-parse -q --verify HEAD >/dev/null 2>&1; then echo "ERRO: repositório git inválido (use --repo)."; exit 2; fi
REPO="$(git -C "$REPO" rev-parse --show-toplevel)"

# ---------- nomes únicos e listas que não se cruzam ----------
declare -A LISTAS=() VISTO=()
NOMES=()
for P in "${PEDIDOS[@]}"; do
  N="$(basename "$P" .md)"
  [ -n "${VISTO[$N]:-}" ] && { echo "ERRO: nome repetido no lote: $N"; exit 2; }
  VISTO[$N]=1; NOMES+=("$N")
  LISTAS[$N]="$(permitidos "$P")"
  [ -n "${LISTAS[$N]}" ] || { echo "ERRO: $N sem lista em 'Pode criar ou alterar'."; exit 2; }
done
CRUZ=()
for ((i = 0; i < ${#NOMES[@]}; i++)); do
  for ((j = i + 1; j < ${#NOMES[@]}; j++)); do
    A="${NOMES[$i]}"; B="${NOMES[$j]}"; COMUNS=()
    while IFS= read -r X; do
      [ -z "$X" ] && continue
      no_permitido "${X#./}" "${LISTAS[$B]}" && COMUNS+=("$X")
    done <<< "${LISTAS[$A]}"
    while IFS= read -r X; do
      [ -z "$X" ] && continue
      no_permitido "${X#./}" "${LISTAS[$A]}" && COMUNS+=("$X")
    done <<< "${LISTAS[$B]}"
    if [ "${#COMUNS[@]}" -gt 0 ]; then
      CRUZ+=("$A × $B: $(printf '%s\n' "${COMUNS[@]}" | sort -u | head -n 4 | paste -sd, -)")
    fi
  done
done
if [ "${#CRUZ[@]}" -gt 0 ]; then
  echo "ABORTADO: listas de arquivos se cruzam (rode em série ou separe os arquivos):"
  printf '  %s\n' "${CRUZ[@]}"
  exit 2
fi

# ---------- execução paralela ----------
mkdir -p "$REPO/.router"
declare -A PID_NOME=() TENT=() PED=()
for ((i = 0; i < ${#NOMES[@]}; i++)); do PED[${NOMES[$i]}]="${PEDIDOS[$i]}"; TENT[${NOMES[$i]}]=0; done
FILA=("${NOMES[@]}")
declare -A PRONTO_EM=()   # nome → SECONDS a partir do qual pode tentar de novo (sem vaga)
RODANDO=0
echo "despachando ${#NOMES[@]} tarefa(s), até $MAX em paralelo"
iniciar() {
  local N="$1"
  TENT[$N]=$(( ${TENT[$N]} + 1 ))
  bash "$EXECUTAR" "${PED[$N]}" --repo "$REPO" "${EXTRA[@]}" > "$REPO/.router/$N.despacho.out" 2>&1 < /dev/null &
  PID_NOME[$!]="$N"; RODANDO=$((RODANDO + 1))
}
while [ "${#FILA[@]}" -gt 0 ] || [ "$RODANDO" -gt 0 ]; do
  RESTO=()
  for N in "${FILA[@]}"; do
    if [ "$RODANDO" -lt "$MAX" ] && [ "${PRONTO_EM[$N]:-0}" -le "$SECONDS" ]; then iniciar "$N"; else RESTO+=("$N"); fi
  done
  FILA=("${RESTO[@]}")
  if [ "$RODANDO" -eq 0 ]; then sleep 1; continue; fi   # só tarefas esperando vaga
  wait -n -p FIM; COD=$?
  if [ -z "${FIM:-}" ] || [ -z "${PID_NOME[$FIM]:-}" ]; then continue; fi
  N="${PID_NOME[$FIM]}"; unset "PID_NOME[$FIM]"; RODANDO=$((RODANDO - 1))
  if [ "$COD" -eq 4 ] && [ "${TENT[$N]}" -lt "$TENT_MAX" ]; then
    PRONTO_EM[$N]=$((SECONDS + ESPERA)); FILA+=("$N")
  fi
done

# ---------- relatório ----------
LOTE="$REPO/.router/lote-$(date +%Y%m%d-%H%M%S).json"
JSONS=(); OK=0; FALHA=0
for N in "${NOMES[@]}"; do
  J="$(grep -E '^\{.*\}$' "$REPO/.router/$N.despacho.out" 2>/dev/null | tail -n 1)"
  if [ -z "$J" ] || ! printf '%s' "$J" | jq -e 'type=="object"' >/dev/null 2>&1; then
    J="$(jq -nc --arg t "$N" --arg m "executar.sh sem JSON (ver .router/$N.despacho.out)" '{tarefa:$t,status:"ambiente",motivo:$m}')"
  fi
  JSONS+=("$J")
  if [ "$(printf '%s' "$J" | jq -r .status)" = pronto ]; then OK=$((OK + 1)); else FALHA=$((FALHA + 1)); fi
  printf '%s' "$J" | jq -r '[.tarefa, .status, ((.commit // "")[0:7] | if . == "" then "-" else . end), (.linhas // "-"),
      ("risco " + (.risco // "-")), ("rev " + (.revisao // "-")), (if .ler_diff then "LER DIFF" else "" end),
      (.motivo // "")] | map(select(. != "")) | join(" | ")' | cut -c1-200
done
printf '%s\n' "${JSONS[@]}" | jq -s '.' > "$LOTE"
echo "TOTAL: $OK pronta(s), $FALHA falha(s), $((SECONDS - T0))s | ${LOTE#"$REPO"/}"
if [ "$FALHA" -gt 0 ] && [ "${DESPACHAR_TRIAR:-1}" != 0 ]; then
  TRIAGENS=()
  for N in "${NOMES[@]}"; do
    R="$REPO/.router/$N.resultado.json"
    jq -e '.status == "pronto"' "$R" >/dev/null 2>&1 && continue
    # garante um resultado falho para triar (executar.sh sem JSON, p.ex.)
    [ -s "$R" ] || printf '%s' "$(printf '%s\n' "${JSONS[@]}" | jq -c --arg t "$N" 'select(.tarefa == $t)' | head -n 1)" > "$R"
    bash "$TRIAR" "$R" > "$REPO/.router/$N.triagem.out" 2>&1 < /dev/null
    T="$REPO/.router/$N.triagem.json"
    if [ -s "$T" ]; then
      jq -r '"\(.tarefa): \(.categoria) → \(.acao): \(.ajuste_sugerido)"' "$T" | tr '\n' ' ' | sed 's/ $//' | cut -c1-200; echo
      TRIAGENS+=(".router/$N.triagem.json")
    else
      echo "$N: triagem indisponível (ver .router/$N.triagem.out)"
    fi
  done
  [ "${#TRIAGENS[@]}" -gt 0 ] && echo "triagens: ${TRIAGENS[*]}"
fi
[ "$FALHA" -eq 0 ]
