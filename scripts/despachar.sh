#!/usr/bin/env bash
# Despacha um lote de pedidos: cada um vira um executar.sh (worktree + worker + gates + revisão + commit), até 10 em paralelo.
# Feito para UMA chamada do Claude com run_in_background.
# Uso: bash despachar.sh <pedido1.md|dir> [pedido2.md ...] [--base <ref>] [--repo <dir>]
#   Diretório: pega os *.md dele (ignora *-fix<n>.md, *-corr<n>.md, *-revisao.md, *-r2.md e contexto-projeto.md).
# Antes de tudo confere que as listas "Pode criar ou alterar" não se cruzam (se cruzam, aborta e diz quais).
# Saída: uma linha por tarefa + uma linha de total; JSONs em <repo>/.router/lote-<data>.json.
# Plano: se o argumento é um .md cujo conteúdo começa com "# Lote:", roda expandir.sh antes (exit≠0 → aborta com a mensagem dele, exit 2)
#   e despacha o diretório gerado (<repo>/.router/<lote>/).
# Se houver falha, roda triar.sh em cada tarefa falha e acrescenta 1 linha: "<tarefa>: <categoria> → <acao>: <ajuste>" + caminho das triagens.
# Preflight (antes de qualquer worktree): comandos de "Preflight:" no cabeçalho do plano (1 por linha) ou, sem isso, da seção do projeto
#   em docs/projetos.md (item "**Preflight:**" com sub-itens `cmd`). Comando falhou → "ABORTADO: preflight falhou: <cmd>", exit 1. ROUTER_PREFLIGHT=0 desliga.
# Baseline: roda os comandos de "Como validar" na base (checkout) e grava as falhas já existentes em <repo>/.router/<lote>.baseline;
#   auditar/reparar/mesclar só reprovam por falhas novas (ROUTER_BASELINE_FILE exportado). Sem como obter: aviso e segue sem baseline. ROUTER_BASELINE=0 desliga.
# Reenvio: tarefa `ambiente`/`falhou_gate` sem diff (+0 -0) é reenviada 1 vez (após novo preflight ok); JSON ganha tentativas (1 ou 2). DESPACHAR_REENVIO=0 desliga.
# Códigos: 0 todas prontas | 1 alguma falhou (ou preflight falhou) | 2 uso / listas cruzadas
# Env: DESPACHAR_MAX (padrão 10), DESPACHAR_ESPERA (s entre tentativas após sem vaga; padrão 60),
#      DESPACHAR_TENTATIVAS (padrão 10), EXECUTAR_BIN (troca o executar.sh, p/ testes),
#      DESPACHAR_TRIAR=0 (desliga a triagem), EXPANDIR_BIN / TRIAR_BIN (trocam expandir.sh / triar.sh, p/ testes; TRIAR_CLAUDE_BIN vale para o triar).
set -uo pipefail
AQUI="$(dirname "$(realpath "${BASH_SOURCE[0]}")")"
# shellcheck source=/dev/null
. "$AQUI/lib-pedido.sh"
. "$AQUI/lib-baseline.sh"
EXECUTAR="${EXECUTAR_BIN:-$AQUI/executar.sh}"
EXPANDIR="${EXPANDIR_BIN:-$AQUI/expandir.sh}"
TRIAR="${TRIAR_BIN:-$AQUI/triar.sh}"
MAX="${DESPACHAR_MAX:-10}"; [ "$MAX" -gt 10 ] && MAX=10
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

# ---------- preflight (ambiente do gate) ----------
PRE_CMDS=(); PRE_FALHOU=""
carregar_preflight() {
  local PL L PROJ="" PROJS="${EXPANDIR_PROJETOS:-$AQUI/../docs/projetos.md}"
  for PL in "${PLANOS[@]}"; do
    while IFS= read -r L; do [ -n "$L" ] && PRE_CMDS+=("$L"); done < <(awk '/^##[ \t]/ { exit }
      tolower($0) ~ /^preflight:/ { s = $0; sub(/^[^:]*:[ \t]*/, "", s); sub(/[ \t\r]+$/, "", s); gsub(/^`|`$/, "", s); if (s != "") print s }' "$PL")
    [ -n "$PROJ" ] || PROJ="$(awk '/^##[ \t]/ { exit } tolower($0) ~ /^projeto:/ { s = $0; sub(/^[^:]*:[ \t]*/, "", s); sub(/[ \t\r]+$/, "", s); print s; exit }' "$PL")"
  done
  [ "${#PRE_CMDS[@]}" -eq 0 ] || return 0
  [ -n "$PROJ" ] || PROJ="$(basename "$REPO")"
  [ -f "$PROJS" ] || return 0
  while IFS= read -r L; do [ -n "$L" ] && PRE_CMDS+=("$L"); done < <(awk -v a="${PROJ,,}" '
    /^## / { s = substr($0, 4); sub(/[ \t]+$/, "", s); em = (tolower(s) == a); pf = 0; next }
    /^---[ \t]*$/ { em = 0; pf = 0; next }
    !em { next }
    /^- \*\*Preflight:\*\*/ { pf = 1; next }
    pf && /^[ \t]+[-*][ \t]+`[^`]+`/ { match($0, /`[^`]+`/); print substr($0, RSTART + 1, RLENGTH - 2); next }
    pf && /^- / { pf = 0 }' "$PROJS")
}
preflight() { # 0 ok; senão PRE_FALHOU = comando que falhou
  PRE_FALHOU=""
  [ "${ROUTER_PREFLIGHT:-1}" = 0 ] && return 0
  local C
  for C in "${PRE_CMDS[@]}"; do
    (cd "$REPO" && timeout 60 bash -c "$C" < /dev/null > /dev/null 2>&1) || { PRE_FALHOU="$C"; return 1; }
  done
  return 0
}
carregar_preflight
preflight || { echo "ABORTADO: preflight falhou: $PRE_FALHOU"; exit 1; }

# ---------- baseline de testes (falhas pré-existentes) ----------
mkdir -p "$REPO/.router"
LOTE_NOME="avulso"
if [ "${#PLANOS[@]}" -gt 0 ]; then LOTE_NOME="$(basename "${PLANOS[0]}" .md)"; LOTE_NOME="${LOTE_NOME%.plano}"
elif [ "$(basename "$(dirname "$(dirname "${PEDIDOS[0]}")")")" = .router ]; then LOTE_NOME="$(basename "$(dirname "${PEDIDOS[0]}")")"; fi
unset ROUTER_BASELINE_FILE
if baseline_ativo; then
  BL="$REPO/.router/$LOTE_NOME.baseline"; rm -f "$BL"
  declare -A CMD_VISTO=(); BL_CMDS=()
  for P in "${PEDIDOS[@]}"; do
    C="$(validacao "$P")"
    [ -n "$C" ] && [ -z "${CMD_VISTO[$C]:-}" ] && { CMD_VISTO[$C]=1; BL_CMDS+=("$C"); }
  done
  if [ "${#BL_CMDS[@]}" -gt 0 ] && baseline_gerar "$REPO" "$BL" "${BL_CMDS[@]}"; then
    export ROUTER_BASELINE_FILE="$BL"
    [ ! -s "$BL" ] || echo "baseline: $(wc -l < "$BL") falha(s) pré-existente(s) em ${BL#"$REPO"/}"
  else
    rm -f "$BL"; echo "AVISO: baseline indisponível (validação sem ids de falha reconhecíveis, timeout ou comando ausente); seguindo sem baseline"
  fi
fi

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
declare -A PID_NOME=() TENT=() PED=() RETRY=()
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
  elif [ "$COD" -ne 0 ] && [ "$COD" -ne 3 ] && [ "${DESPACHAR_REENVIO:-1}" != 0 ] && [ "${RETRY[$N]:-0}" -eq 0 ]; then
    # ambiente/falhou_gate sem nenhum diff: reenvia 1 vez (preflight de novo; o worker é refeito)
    JR="$(grep -E '^\{.*\}$' "$REPO/.router/$N.despacho.out" 2>/dev/null | tail -n 1)"
    SR="$(printf '%s' "$JR" | jq -r '.status // "ambiente"' 2>/dev/null || echo ambiente)"
    LR="$(printf '%s' "$JR" | jq -r '.linhas // "+0 -0"' 2>/dev/null || echo '+0 -0')"
    if { [ "$SR" = ambiente ] || [ "$SR" = falhou_gate ]; } && [ "$LR" = "+0 -0" ]; then
      if preflight; then
        RETRY[$N]=1
        rm -f "${REPO}-wt-router-${N}/.router/$N.rotear.ok"
        echo "reenviando $N ($SR, 0 linhas de diff): tentativa 2"
        FILA+=("$N")
      else
        echo "sem reenvio de $N: preflight falhou: $PRE_FALHOU"
      fi
    fi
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
  J="$(printf '%s' "$J" | jq -c --argjson t "$(( 1 + ${RETRY[$N]:-0} ))" '. + {tentativas:$t}')"
  JSONS+=("$J")
  if [ "$(printf '%s' "$J" | jq -r .status)" = pronto ]; then OK=$((OK + 1)); else FALHA=$((FALHA + 1)); fi
  printf '%s' "$J" | jq -r '[.tarefa, .status, ((.commit // "")[0:7] | if . == "" then "-" else . end), (.linhas // "-"),
      ("risco " + (.risco // "-")), ("rev " + (.revisao // "-")), (if .ler_diff then "LER DIFF" else "" end),
      (if (.tentativas // 1) > 1 then "tentativas=\(.tentativas)" else "" end), (.motivo // "")] | map(select(. != "")) | join(" | ")' | cut -c1-200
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
      jq -r '.achados_graves[]? | "  grave: " + .' "$T" | cut -c1-200
      TRIAGENS+=(".router/$N.triagem.json")
    else
      echo "$N: triagem indisponível (ver .router/$N.triagem.out)"
    fi
  done
  [ "${#TRIAGENS[@]}" -gt 0 ] && echo "triagens: ${TRIAGENS[*]}"
fi
[ "$FALHA" -eq 0 ]
