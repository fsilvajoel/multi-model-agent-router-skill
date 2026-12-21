#!/usr/bin/env bash
# Execução ponta a ponta de UM pedido, sem turnos do Claude no meio:
#   worktree própria → rotear (papel do pedido) → auditar → reparar → revisar → corrigir achados → commit na branch.
# Uso: bash executar.sh <pedido.md> [--base <ref>] [--repo <dir>]
#   Campos do pedido: "Papel:" (padrão construtor) e "Commit:" (padrão "feat: <nome>"), no cabeçalho.
# Worktree: <repo>-wt-router-<nome>, branch router/<nome> (reaproveitada se já existir = retomada).
# Saída: até 6 linhas de progresso + UMA linha JSON (também em .router/<nome>.resultado.json no worktree e no repo).
# Códigos: 0 pronto | 1 falhou_gate/falhou_revisao/falhou_hook/ambiente | 3 cota | 4 sem vaga
# Nunca faz push, nunca desliga hooks do git, nunca copia/linka .env (só .env.test).
# Env de teste: EXEC_ROTEAR_BIN, EXEC_AUDITAR_BIN, EXEC_REPARAR_BIN, EXEC_REVISAR_BIN, EXEC_TELNOTA_BIN.
set -uo pipefail
LIB_ENTREGUES="$(cd "$(dirname "$0")" && pwd)/lib-entregues.sh"
AQUI="$(dirname "$(realpath "${BASH_SOURCE[0]}")")"
# shellcheck source=/dev/null
. "$AQUI/lib-pedido.sh"
ROTEAR="${EXEC_ROTEAR_BIN:-$AQUI/rotear.sh}"
AUDITAR="${EXEC_AUDITAR_BIN:-$AQUI/auditar.sh}"
REPARAR="${EXEC_REPARAR_BIN:-$AQUI/reparar.sh}"
REVISAR="${EXEC_REVISAR_BIN:-$AQUI/revisar.sh}"
TELNOTA="${EXEC_TELNOTA_BIN:-$AQUI/tel-nota.sh}"
TRAILER="Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>"
T0=$SECONDS

PEDIDO=""; BASE=""; REPO=""
while [ $# -gt 0 ]; do
  case "$1" in
    --base) BASE="${2:-}"; shift 2 || shift ;;
    --repo) REPO="${2:-}"; shift 2 || shift ;;
    -h|--help) echo "uso: executar.sh <pedido.md> [--base <ref>] [--repo <dir>]"; exit 1 ;;
    *) PEDIDO="$1"; shift ;;
  esac
done

# Estado do resultado
NOME="$(basename "${PEDIDO:-sem-nome}" .md)"
STATUS=""; MOTIVO=""; BRANCH="router/$NOME"; COMMIT=""; WT=""; MODELO=""
N_ARQ=0; LINHAS="+0 -0"; RISCO="baixo"; REVISAO="pulada"; CALIB=0; NPROG=0

prog() { # no máximo 6 linhas de progresso
  NPROG=$((NPROG + 1)); [ "$NPROG" -le 6 ] && echo "▶ $*"
  [ -n "$WT" ] && [ -d "$WT/.router" ] && echo "$(date +%T) $*" >> "$WT/.router/$NOME.exec.log"
  return 0
}

finalizar() { # $1 = status, $2 = motivo
  STATUS="$1"; MOTIVO="${2:-}"
  local LD=false COD J
  { [ "$RISCO" = alto ] || [ "$CALIB" -eq 1 ] || [ "$REVISAO" = pulada ]; } && LD=true
  [ -z "$MODELO" ] && [ -n "$WT" ] && [ -f "$WT/.router/$NOME.modelo" ] && MODELO="$(head -n 1 "$WT/.router/$NOME.modelo")"
  J="$(jq -nc --arg tarefa "$NOME" --arg status "$STATUS" --arg branch "$BRANCH" --arg commit "$COMMIT" \
        --arg worktree "$WT" --arg modelo "$MODELO" --argjson arquivos "$N_ARQ" --arg linhas "$LINHAS" \
        --arg risco "$RISCO" --arg revisao "$REVISAO" --argjson ler_diff "$LD" --arg motivo "${MOTIVO:0:200}" \
        --argjson segundos "$((SECONDS - T0))" \
        '{tarefa:$tarefa,status:$status,branch:$branch,commit:$commit,worktree:$worktree,modelo:$modelo,arquivos:$arquivos,linhas:$linhas,risco:$risco,revisao:$revisao,ler_diff:$ler_diff}
         + (if $status != "pronto" and $motivo != "" then {motivo:$motivo} else {} end) + {segundos:$segundos}')"
  [ -n "$WT" ] && [ -d "$WT/.router" ] && printf '%s\n' "$J" > "$WT/.router/$NOME.resultado.json"
  if [ -n "$REPO" ] && [ -d "$REPO" ]; then mkdir -p "$REPO/.router" && printf '%s\n' "$J" > "$REPO/.router/$NOME.resultado.json"; fi
  if [ -n "$WT" ] && [ "$STATUS" != ambiente ]; then
    local TL=nao; { [ "$RISCO" = alto ] || [ "$CALIB" -eq 1 ]; } && TL=sim
    bash "$TELNOTA" "$NOME" 0 nao "$TL" >/dev/null 2>&1 || true
  fi
  printf '%s\n' "$J"
  case "$STATUS" in pronto) COD=0 ;; cota) COD=3 ;; sem_vaga) COD=4 ;; *) COD=1 ;; esac
  exit "$COD"
}

# ---------- validação do pedido ----------
if [ -z "$PEDIDO" ] || [ ! -f "$PEDIDO" ]; then finalizar ambiente "pedido inexistente: ${PEDIDO:-<vazio>}"; fi
command -v jq >/dev/null 2>&1 || { echo '{"status":"ambiente","motivo":"jq ausente"}'; exit 1; }
PEDIDO="$(realpath "$PEDIDO")"
LISTA="$(permitidos "$PEDIDO")"
[ -n "$LISTA" ] || finalizar ambiente "seção 'Pode criar ou alterar' vazia"
[ -n "$(validacao "$PEDIDO")" ] || finalizar ambiente "sem comando em 'Como validar'"
campo() { # campo do cabeçalho (antes do primeiro "## "), ignorando placeholder <...>
  awk -v c="$1" 'BEGIN { IGNORECASE = 1 } /^##[ \t]/ { exit }
    $0 ~ "^" c ":" { s = $0; sub(/^[^:]*:[ \t]*/, "", s); sub(/[ \t\r]+$/, "", s); gsub(/^`|`$/, "", s)
      if (s != "" && s !~ /^</) { print s; exit } }' "$PEDIDO"
}
PAPEL="$(campo Papel | awk '{ print tolower($1) }')"; PAPEL="${PAPEL:-construtor}"
case "$PAPEL" in arquiteto|redator|construtor|reparador) ;; *) finalizar ambiente "Papel inválido: $PAPEL" ;; esac
MSG="$(campo Commit)"; MSG="${MSG:-feat: $NOME}"

# ---------- repositório e worktree ----------
if [ -z "$REPO" ]; then
  REPO="$(git rev-parse --show-toplevel 2>/dev/null || git -C "$(dirname "$PEDIDO")" rev-parse --show-toplevel 2>/dev/null || true)"
fi
if [ -z "$REPO" ] || ! git -C "$REPO" rev-parse --verify -q HEAD >/dev/null 2>&1; then REPO=""; finalizar ambiente "repositório git inválido"; fi
REPO="$(git -C "$REPO" rev-parse --show-toplevel)"
BASE_SHA="$(git -C "$REPO" rev-parse --verify -q "${BASE:-HEAD}^{commit}")" || finalizar ambiente "base inválida: ${BASE:-HEAD}"
WT_DIR="${REPO}-wt-router-${NOME}"
COMUM="$(git -C "$REPO" rev-parse --path-format=absolute --git-common-dir)"
RETOMADA=0
exec {LK}>"$COMUM/router-worktree.lock"; flock "$LK"   # git worktree add em paralelo disputa locks
if [ -e "$WT_DIR" ]; then
  if [ "$(git -C "$WT_DIR" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" != "$COMUM" ] \
     || [ "$(git -C "$WT_DIR" symbolic-ref -q --short HEAD)" != "$BRANCH" ]; then
    flock -u "$LK"; finalizar ambiente "$WT_DIR existe e não é a worktree de $BRANCH"
  fi
  RETOMADA=1
elif git -C "$REPO" show-ref -q --verify "refs/heads/$BRANCH"; then
  git -C "$REPO" worktree add -q "$WT_DIR" "$BRANCH" >/dev/null 2>&1 || { flock -u "$LK"; finalizar ambiente "git worktree add falhou (branch $BRANCH)"; }
  RETOMADA=1
else
  git -C "$REPO" worktree add -q -b "$BRANCH" "$WT_DIR" "$BASE_SHA" >/dev/null 2>&1 || { flock -u "$LK"; finalizar ambiente "git worktree add falhou"; }
fi
flock -u "$LK"; exec {LK}>&-
WT="$WT_DIR"
cd "$WT" || finalizar ambiente "não entrou em $WT"
mkdir -p .router
git check-ignore -q .router/x || printf '\n.router/\n' >> "$(git rev-parse --git-path info/exclude)"
[ "$PEDIDO" = "$(realpath -m ".router/$NOME.md")" ] || cp "$PEDIDO" ".router/$NOME.md"
PW=".router/$NOME.md"
REV_BASE="$(git merge-base HEAD "$BASE_SHA" 2>/dev/null || echo "$BASE_SHA")"
if [ "$RETOMADA" -eq 1 ]; then prog "$NOME: retomando $WT"; else prog "$NOME: worktree $WT ($PAPEL)"; fi

# Idempotência: já pronto e commit ainda é o HEAD da branch → devolve o resultado salvo.
if [ "$RETOMADA" -eq 1 ] && [ -f ".router/$NOME.resultado.json" ] \
   && [ "$(jq -r .status ".router/$NOME.resultado.json" 2>/dev/null)" = pronto ] \
   && [ "$(jq -r .commit ".router/$NOME.resultado.json")" = "$(git rev-parse HEAD)" ]; then
  mkdir -p "$REPO/.router"; cp ".router/$NOME.resultado.json" "$REPO/.router/$NOME.resultado.json"
  cat ".router/$NOME.resultado.json"; exit 0
fi

# .env.test (nunca .env)
[ -f "$REPO/.env.test" ] && [ ! -e .env.test ] && cp "$REPO/.env.test" .env.test

# Dependências (só se faltar node_modules/.venv)
SETUP=".router/$NOME.setup.log"
INST=""
if [ -f pnpm-lock.yaml ] && [ ! -d node_modules ]; then INST="pnpm install --frozen-lockfile --prefer-offline"
elif [ -f package-lock.json ] && [ ! -d node_modules ]; then INST="npm ci --prefer-offline --no-audit --no-fund"
elif [ -f uv.lock ] && [ ! -d .venv ]; then INST="uv sync --frozen"
elif [ -f requirements.txt ] && [ ! -d .venv ]; then INST="python3 -m venv .venv && .venv/bin/pip install -q -r requirements.txt"
fi
if [ -n "$INST" ]; then
  echo "# $INST ($(date -Iseconds))" > "$SETUP"
  timeout 20m bash -c "$INST" < /dev/null >> "$SETUP" 2>&1 || finalizar ambiente "instalação de dependências falhou (ver $SETUP)"
  prog "dependências instaladas"
fi

# ---------- helpers ----------
LOGX=".router/$NOME.exec.log"
OUT_AUD=""
auditar() { # 0 ok, 1 falhou, 2 ambiente; guarda a saída e o risco
  OUT_AUD="$(bash "$AUDITAR" "$PW" 2>&1)"; local C=$?
  printf '## auditar (%s)\n%s\n' "$C" "$OUT_AUD" >> "$LOGX"
  local R; R="$(printf '%s\n' "$OUT_AUD" | sed -nE 's/^RISCO:[[:space:]]*(baixo|alto).*/\1/p' | tail -n 1)"
  [ -n "$R" ] && RISCO="$R"
  return "$C"
}
reparar() { # $1 = causa; devolve o código do reparar.sh
  local OUT C
  OUT="$(CAUSA="${1:0:3000}" bash "$REPARAR" "$PW" 2>&1)"; C=$?
  REP_OUT="$OUT"
  printf '## reparar (%s)\n%s\n' "$C" "$OUT" >> "$LOGX"
  return "$C"
}
mapa_reparo() { # código do reparar.sh ≠ 0 → finaliza
  case "$1" in
    3) finalizar cota "cota no reparo" ;;
    4) finalizar sem_vaga "sem vaga no reparo" ;;
    5) finalizar falhou_gate "reparo travado: $2" ;;
    6) finalizar falhou_gate "reparo esgotou 4 rodadas: $2" ;;
    7) finalizar erro_de_plano "$(printf '%s\n' "$REP_OUT" | sed -nE 's/^reparar [^:]*: erro_de_plano: //p' | head -n 1)" ;;
    *) finalizar ambiente "reparar.sh devolveu $1" ;;
  esac
}
REP_OUT=""
NFIX=0; CORR_TIMEOUT=0
corrigir() { # $1 = título, $2 = texto. Pedido de reparo direto ao reparador (reparar.sh só age com validação falhando).
  NFIX=$((NFIX + 1))
  local F=".router/${NOME}-corr${NFIX}.md" OUT C
  {
    echo "# Pedido: corrigir $1 ($NOME)"
    echo "Papel: reparador"
    echo; echo "## Objetivo"
    echo "Corrigir só os problemas abaixo ($1), sem desfazer o resto do trabalho."
    echo; echo "## Falha atual"; echo '```'; printf '%s\n' "${2:0:4000}"; echo '```'
    echo; echo "## Leia antes"; echo "- $PW — pedido original (objetivo, regras e critérios)"
    echo; echo "## Pode criar ou alterar (só estes)"; printf '%s\n' "$LISTA" | sed 's/^/- /'
    echo; echo "## Não toque"; echo "- Qualquer arquivo fora da lista acima."
    echo "- Nunca leia, imprima, copie nem mencione o conteúdo de \`.env\` ou \`.env.*\` (exceto \`.env.test\`)."
    echo; echo "## Regras"
    echo "- Menor mudança possível; não apague nem enfraqueça teste; tipagem forte; sem commit nem push."
    echo; echo "## Como validar"; echo '```bash'; validacao "$PW"; echo '```'
    echo; echo "## Resposta final"
    echo 'Só uma linha JSON: {"arquivos":[...],"validacao":"ok|falhou","resumo":"≤2 frases"}'
  } > "$F"
  OUT="$(ROTEAR_SEM_RETRY_TIMEOUT=1 bash "$ROTEAR" "$F" reparador 2>&1)"; C=$?
  printf '## rotear reparador %s (%s)\n%s\n' "$F" "$C" "$OUT" >> "$LOGX"
  printf '%s' "$OUT" | grep -q 'último código 124' && CORR_TIMEOUT=1
  case "$C" in 0) ;; 3) finalizar cota "cota ao corrigir $1" ;; 4) finalizar sem_vaga "sem vaga ao corrigir $1" ;;
    1) finalizar ambiente "rotear (reparador) ambiente" ;; *) return 1 ;; esac
}
amb_aud() { # motivo do ambiente a partir da 1ª linha do auditar (127 vira "comando de validação não encontrado: x")
  local L; L="$(printf '%s\n' "$OUT_AUD" | head -n 1 | cut -c1-150)"
  case "$L" in "comando de validação não encontrado:"*) printf '%s' "$L" ;; *) printf 'auditar: %s' "$L" ;; esac
}
gate() { # auditar; se falhar, reparar (CAUSA = saída do auditar) e auditar de novo. Finaliza em falha.
  auditar; local C=$?
  [ "$C" -eq 0 ] && return 0
  [ "$C" -eq 2 ] && finalizar ambiente "$(amb_aud)"
  prog "auditoria falhou → reparar"
  reparar "$OUT_AUD"; C=$?
  [ "$C" -eq 0 ] || mapa_reparo "$C" "$(printf '%s\n' "$OUT_AUD" | grep -m1 '❌' | cut -c1-150)"
  auditar; C=$?
  [ "$C" -eq 0 ] && return 0
  [ "$C" -eq 2 ] && finalizar ambiente "$(amb_aud)"
  finalizar falhou_gate "$(printf '%s\n' "$OUT_AUD" | grep -m1 '❌' | cut -c1-180)"
}
OUT_REV=""
revisar() { # 0 aprovado, 1 reprovado, 3 cota, 4 sem vaga, 8 segredo, 9 pulada
  [ -f "$REVISAR" ] || { REVISAO=pulada; return 9; }
  OUT_REV="$(REVISAR_BASE="$REV_BASE" bash "$REVISAR" "$PW" 2>&1)"; local C=$?
  printf '## revisar (%s)\n%s\n' "$C" "$OUT_REV" >> "$LOGX"
  printf '%s\n' "$OUT_REV" | grep -q 'CALIBRANDO' && CALIB=1
  case "$C" in
    0) REVISAO=aprovado ;; 1) REVISAO=reprovado ;;
    3|4|8) ;;
    *) REVISAO=pulada; C=9 ;;   # 7 resposta inválida, 2 uso, 5 rotear falhou: não bloqueia
  esac
  return "$C"
}
achados() {
  local A=".router/$NOME.achados.json"
  if [ -f "$A" ]; then
    jq -r '(if type=="object" and (.achados|type)=="array" then .achados elif type=="array" then . else [.] end)
      | map(select((type!="object") or ((.gravidade // "grave") == "grave")))
      | .[] | if type=="object" then "- \(.arquivo // "?"):\(.linha // 0) \(.descricao // tojson)" else "- \(tostring)" end' "$A" 2>/dev/null \
      | head -n 40 || head -c 3000 "$A"
  else
    printf '%s\n' "$OUT_REV" | head -n 20
  fi
}
alterados() { # arquivos alterados/novos DA LISTA (sem .router/), um por linha
  local F
  { git -c core.quotepath=off diff HEAD --name-only --no-renames -z; git -c core.quotepath=off ls-files -o --exclude-standard -z; } \
    | sort -zu | while IFS= read -r -d '' F; do
      [ -n "$F" ] && [[ "$F" != .router/* ]] && no_permitido "$F" "$LISTA" && printf '%s\n' "$F"
    done
}
medir() { # N_ARQ e LINHAS dos arquivos da lista alterados (rastreados + novos)
  local -a FS; mapfile -t FS < <(alterados)
  N_ARQ=${#FS[@]}; [ "$N_ARQ" -eq 0 ] && { LINHAS="+0 -0"; return; }
  local A=0 R=0 F a r
  for F in "${FS[@]}"; do
    if git ls-files --error-unmatch -- "$F" >/dev/null 2>&1; then
      read -r a r _ < <(git diff HEAD --numstat --no-renames -- "$F")
      [[ "${a:-}" =~ ^[0-9]+$ ]] && A=$((A + a)); [[ "${r:-}" =~ ^[0-9]+$ ]] && R=$((R + r))
    elif [ -f "$F" ]; then A=$((A + $(wc -l < "$F"))); fi
  done
  LINHAS="+$A -$R"
}

# ---------- 1. worker ----------
if [ "$RETOMADA" -eq 1 ] && [ -f ".router/$NOME.rotear.ok" ]; then
  prog "worker já concluído antes; seguindo para os gates"
else
  OUT="$(bash "$ROTEAR" "$PW" "$PAPEL" 2>&1)"; C=$?
  printf '## rotear %s (%s)\n%s\n' "$PAPEL" "$C" "$OUT" >> "$LOGX"
  case "$C" in
    0) date -Iseconds > ".router/$NOME.rotear.ok" ;;
    1) finalizar ambiente "rotear: $(printf '%s\n' "$OUT" | grep -m1 -i erro | cut -c1-150)" ;;
    3) finalizar cota "cota em todos os modelos de $PAPEL" ;;
    4) finalizar sem_vaga "sem vaga para o worker" ;;
    *) finalizar falhou_gate "worker $PAPEL falhou 2 vezes (rotear $C)" ;;
  esac
  [ -f ".router/$NOME.modelo" ] && MODELO="$(head -n 1 ".router/$NOME.modelo")"
  prog "worker $PAPEL ok${MODELO:+ ($MODELO)}"
fi
[ -f ".router/$NOME.modelo" ] && MODELO="$(head -n 1 ".router/$NOME.modelo")"

# ---------- 2. gates ----------
gate
medir
[ "$N_ARQ" -gt 0 ] || finalizar falhou_gate "worker não alterou nenhum arquivo da lista"

# ---------- 3. revisão cruzada ----------
revisar; C=$?
case "$C" in
  3) finalizar cota "cota no revisor" ;; 4) finalizar sem_vaga "sem vaga no revisor" ;;
  8) REVISAO=reprovado; finalizar falhou_revisao "diff com segredo/.env (revisor não chamado)" ;;
  1)
    if [ "${ROUTER_ESCALAR_GRAVE:-1}" != 0 ]; then   # achado grave de design/contrato/segurança não vai ao reparador
      GD="$(achados_graves_design ".router/$NOME.achados.json")"
      [ -z "$GD" ] || finalizar falhou_revisao "achado grave de design/contrato/segurança (escalar): $(printf '%s' "$GD" | head -n 1 | cut -c1-140)"
    fi
    prog "revisão reprovou → corrigir achados"
    ACH="$(achados)"
    corrigir "achados da revisão" "$ACH" || finalizar falhou_revisao "reparador falhou nos achados$([ "$CORR_TIMEOUT" -eq 1 ] && echo ' (timeout, sem repetir)'): $(printf '%s' "$ACH" | head -n 1 | cut -c1-120)"
    gate
    revisar; C=$?
    case "$C" in
      3) finalizar cota "cota no revisor" ;; 4) finalizar sem_vaga "sem vaga no revisor" ;;
      8) REVISAO=reprovado; finalizar falhou_revisao "diff com segredo/.env" ;;
      1) finalizar falhou_revisao "$(achados | head -n 1 | cut -c1-180)" ;;
    esac ;;
esac
medir
[ "$N_ARQ" -gt 0 ] || finalizar falhou_gate "nenhum arquivo da lista alterado após correções"

# ---------- 4. commit (hooks sempre ligados) ----------
MSGF=".router/$NOME.commit-msg"
printf '%s\n\n%s\n' "$MSG" "$TRAILER" > "$MSGF"
commitar() { # 0 ok; senão OUT_HOOK com a saída
  local -a FS; mapfile -t FS < <(alterados)
  git reset -q
  git add -A -- "${FS[@]}" || { OUT_HOOK="git add falhou"; return 1; }
  OUT_HOOK="$(git commit -q -F "$MSGF" 2>&1)"
}
OUT_HOOK=""
if ! commitar; then
  printf '## commit falhou\n%s\n' "$OUT_HOOK" >> "$LOGX"
  prog "hook recusou o commit → corrigir"
  git reset -q
  corrigir "falha no hook de commit" "$OUT_HOOK" || finalizar falhou_hook "hook: $(printf '%s\n' "$OUT_HOOK" | grep -m1 . | cut -c1-160)"
  auditar; C=$?
  [ "$C" -eq 0 ] || { [ "$C" -eq 2 ] && finalizar ambiente "$(amb_aud)"; finalizar falhou_gate "gate falhou após corrigir hook: $(printf '%s\n' "$OUT_AUD" | grep -m1 '❌' | cut -c1-150)"; }
  if ! commitar; then
    printf '## commit falhou de novo\n%s\n' "$OUT_HOOK" >> "$LOGX"
    git reset -q
    medir
    finalizar falhou_hook "hook: $(printf '%s\n' "$OUT_HOOK" | grep -m1 . | cut -c1-160)"
  fi
fi
COMMIT="$(git rev-parse HEAD)"
. "$LIB_ENTREGUES" && registrar_entregues "$NOME" "$COMMIT"
read -r N_ARQ A R < <(git diff --numstat "$COMMIT~1" "$COMMIT" | awk -F'\t' '{ a += ($1 ~ /^[0-9]+$/ ? $1 : 0); r += ($2 ~ /^[0-9]+$/ ? $2 : 0); n++ } END { printf "%d %d %d\n", n, a, r }')
LINHAS="+$A -$R"
prog "commit ${COMMIT:0:7} em $BRANCH ($N_ARQ arq, $LINHAS)"
finalizar pronto
