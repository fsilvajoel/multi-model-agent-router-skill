#!/usr/bin/env bash
# Manda um worker externo (modelo grátis do OpenRouter, via Claude Code em modo -p) executar o pedido de um arquivo.
# Quem chama (o Claude orquestrador) preenche antes o pedido a partir de docs/modelo-pedido.md.
# O worker CRIA e ALTERA arquivos do repositório e pode rodar comandos (Bash livre, inclusive ctx7),
# mas o pedido proíbe commit/push e mexer fora da lista de arquivos.
#
# Uso: bash rotear.sh <arquivo-do-pedido> <papel>   (rodar na raiz do repositório)
#   arquiteto  (arquitetura, PRD, ADR, RFC, modelagem, estratégia)
#   redator    (doc simples: spec curta, README, regra de negócio)
#   construtor (código de produção e testes)
#   reparador  (build/lint/tipos/testes quebrados)
#   revisor    (lê e comenta um diff; NÃO altera arquivos)
# Os modelos de cada papel (ordem = preferência/fallback) ficam em modelos.conf.
# Variáveis: ROTEAR_MODELO=<slug> usa esse modelo primeiro (fallback pelos demais do papel);
#            ROTEAR_EVITAR=<slug> pula esse slug (ex.: o revisor não ser o autor);
#            ROTEAR_MODELOS_CONF=<arq> troca o modelos.conf; ROTEAR_CHECAR=0 desliga a checagem de gratuidade;
#            ROTEAR_ESPERA=<s> pausa entre as 2 tentativas no mesmo modelo (padrão 30).
# Falha por cota/429 ou modelo indisponível/inexistente: troca para o próximo modelo do papel e imprime "fallback: de -> para (motivo)".
# Sucesso: grava o slug usado em .router/<nome>.modelo.
# Saída: stdout = só a resposta final do worker, truncada a 40 linhas / 3000 bytes (aponta o log quando truncar);
#        o log completo fica em .router/<nome-do-pedido>.log
# Códigos: 0 ok | 1 uso/ambiente | 2 falhou nas 2 tentativas | 3 TODOS os modelos do papel esgotaram (cota/indisponível) | 4 sem vaga (RAM ou slots)

set -uo pipefail

PEDIDO="${1:-}"
PAPEL="${2:-}"
MAX_SLOTS=10
RAM_MIN_MB=600
T_INI=$SECONDS
AQUI="$(dirname "$(realpath "${BASH_SOURCE[0]}")")"
TEL="$AQUI/tel.sh"
CONF="${ROTEAR_MODELOS_CONF:-$AQUI/modelos.conf}"
ESPERA="${ROTEAR_ESPERA:-30}"
MODELO=""
# shellcheck source=lib-pedido.sh
. "$AQUI/lib-pedido.sh"
SLOT=""; TENTATIVAS_FEITAS=0; NUM_TURNS=""; USAGE=""; LINHAS_SAIDA=0; LOG=""
# Telemetria (uma linha JSON por execução; ver tel.sh). Sai com o código dado.
fim() {
  local COD="$1" PROJ BP=0 BL=0
  PROJ="$(basename "$(git rev-parse --show-toplevel 2>/dev/null || pwd)")"
  [ -f "${PEDIDO_ABS:-$PEDIDO}" ] && BP="$(wc -c < "${PEDIDO_ABS:-$PEDIDO}")"
  [ -n "$LOG" ] && [ -f "$LOG" ] && BL="$(wc -c < "$LOG")"
  bash "$TEL" "$PROJ" "${NOME:-$(basename "$PEDIDO" .md)}" "$PAPEL" "$MODELO" "${SLOT:-0}" "$TENTATIVAS_FEITAS" "$COD" "$((SECONDS - T_INI))" "$BP" "$BL" "$LINHAS_SAIDA" "$NUM_TURNS" "$USAGE" 2>/dev/null || true
  exit "$COD"
}

MODELOS_PAPEL=()
if [ -f "$CONF" ]; then mapfile -t MODELOS_PAPEL < <(modelos_do_papel "$CONF" "$PAPEL"); fi
if [ -z "$PAPEL" ] || [ "${#MODELOS_PAPEL[@]}" -eq 0 ]; then
  echo "ERRO: papel deve ser arquiteto, redator, construtor, reparador ou revisor, e ter modelos em $CONF (recebi '$PAPEL')."; exit 1
fi

if [ -z "$PEDIDO" ] || [ ! -f "$PEDIDO" ]; then
  echo "ERRO: informe o arquivo do pedido (recebi '${PEDIDO}'). Preencha-o a partir de docs/modelo-pedido.md."
  exit 1
fi
if ! command -v claude >/dev/null 2>&1; then echo "ERRO: o Claude Code (claude) não está instalado."; exit 1; fi

# Lista de candidatos: override primeiro, depois os do papel; pula o ROTEAR_EVITAR e (se a API responder) os que não são mais grátis.
RUINS=""
if [ "${ROTEAR_CHECAR:-1}" != "0" ] && [ -f "$AQUI/checar-modelos.sh" ]; then
  RUINS="$(timeout 20 bash "$AQUI/checar-modelos.sh" --ruins "$PAPEL" 2>/dev/null || true)"
fi
CANDS=()
for M in "${ROTEAR_MODELO:-}" "${MODELOS_PAPEL[@]}"; do
  [ -z "$M" ] && continue
  [ "$M" = "${ROTEAR_EVITAR:-}" ] && continue
  printf '%s\n' "${CANDS[@]:-}" | grep -qxF -- "$M" && continue
  if [ "$M" != "${ROTEAR_MODELO:-}" ] && printf '%s\n' "$RUINS" | grep -qxF -- "$M"; then
    echo "pulando $M: não existe ou não é mais grátis (checar-modelos.sh)"; continue
  fi
  CANDS+=("$M")
done
MODELO="${CANDS[0]:-${MODELOS_PAPEL[0]}}"

# Chaves: OPENROUTER_API_KEY, OPENROUTER_API_KEY_2 ... (até 10 slots; com menos chaves, rodízio), no ambiente ou no topo do ~/.bashrc.
# Shell não interativo não carrega o resto do .bashrc, então lê só as linhas de export.
ler_chave() {
  local NOME="$1" VALOR="${!1:-}"
  if [ -z "$VALOR" ] && [ -f "$HOME/.bashrc" ]; then
    VALOR="$(sed -nE "s/^[[:space:]]*export[[:space:]]+${NOME}=[\"']?([^\"' ]+)[\"']?.*/\1/p" "$HOME/.bashrc" | tail -n 1)"
  fi
  printf '%s' "$VALOR"
}
CHAVES=()
for SUF in "" _2 _3 _4 _5 _6 _7 _8; do
  C="$(ler_chave "OPENROUTER_API_KEY${SUF}")"
  [ -n "$C" ] && CHAVES+=("$C")
done
if [ "${#CHAVES[@]}" -eq 0 ]; then
  echo "ERRO: nenhuma OPENROUTER_API_KEY definida. Coloque 'export OPENROUTER_API_KEY=...' no topo do ~/.bashrc."
  exit 1
fi
CTX7_KEY="$(ler_chave CONTEXT7_API_KEY)"

# Vaga: até MAX_SLOTS workers ao mesmo tempo; cada slot usa uma chave (rodízio se houver menos chaves).
# Também espera RAM livre: a VM é pequena e cada worker é um processo Node.
DIR_SLOTS="$HOME/.cache/multi-model-agent-router"
mkdir -p "$DIR_SLOTS"
SLOT=""
for _ in $(seq 1 80); do   # até ~20 min esperando vaga
  RAM_MB=$(( $(awk '/MemAvailable/ {print $2}' /proc/meminfo) / 1024 ))
  if [ "$RAM_MB" -ge "$RAM_MIN_MB" ]; then
    for I in $(seq 1 "$MAX_SLOTS"); do
      exec {FD}>"$DIR_SLOTS/slot-$I.lock"
      if flock -n "$FD"; then SLOT="$I"; break; fi
      exec {FD}>&-
    done
  fi
  [ -n "$SLOT" ] && break
  sleep 15
done
if [ -z "$SLOT" ]; then
  echo "ERRO: sem vaga depois de 20 min (RAM livre ${RAM_MB} MB, mínimo ${RAM_MIN_MB}; ou os ${MAX_SLOTS} slots ocupados)."
  fim 4
fi
CHAVE="${CHAVES[$(( (SLOT - 1) % ${#CHAVES[@]} ))]}"

RAIZ="$(git rev-parse --show-toplevel 2>/dev/null || pwd)"
cd "$RAIZ" || exit 1
PEDIDO_ABS="$(realpath "$PEDIDO")"
PEDIDO_REL="$(realpath --relative-to="$RAIZ" "$PEDIDO_ABS")"
mkdir -p .router
# .router/ fica fora do git: se o git ainda não ignora a pasta, entra no info/exclude (local, sem commit).
if git rev-parse --git-dir >/dev/null 2>&1 && ! git check-ignore -q .router/x; then
  EXCLUDE="$(git rev-parse --git-path info/exclude)"
  mkdir -p "$(dirname "$EXCLUDE")"
  printf '\n.router/\n' >> "$EXCLUDE"
fi
NOME="$(basename "$PEDIDO_ABS" .md)"
LOG=".router/${NOME}.log"

# Barreira contra leitura de .env/.env.* (exceto .env.test) pelo worker. Parcial: Bash é difícil de cobrir por completo.
NEGAR=(
  "Read(**/.env)" "Read(**/.env.local)" "Read(**/.env.production)" "Read(**/.env.prod)"
  "Read(**/.env.development)" "Read(**/.env.dev)" "Read(**/.env.staging)" "Read(**/.env.*.local)"
  "Bash(* .env)" "Bash(* */.env)" "Bash(* .env.local*)" "Bash(* .env.prod*)" "Bash(* .env.dev*)"
  "Bash(* .env.staging*)" "Bash(* */.env.local*)" "Bash(* */.env.prod*)" "Bash(* */.env.dev*)" "Bash(* */.env.staging*)"
  "Bash(printenv*)" "Bash(env)" "Bash(set)" "Bash(export -p*)" "Bash(* ~/.bashrc*)" "Bash(* \$HOME/.bashrc*)"
)

# Isolamento: --bare desliga a busca automática de CLAUDE.md (que subiria até
# o CLAUDE.md global do usuário, com dados de infraestrutura), memória, hooks e plugins.
# Vai só o CLAUDE.md e o AGENTS.md da raiz do projeto, concatenados e passados de forma explícita.
# Cada slot tem a própria pasta de config para processos paralelos não se atropelarem.
export CLAUDE_CONFIG_DIR="$HOME/.config/router-claude/slot-$SLOT"
mkdir -p "$CLAUDE_CONFIG_DIR"
CONTEXTO=()
CONTEXTO_ARQ="$RAIZ/.router/contexto-projeto.md"
if [ ! -s "$CONTEXTO_ARQ" ] || [ -n "$(find "$RAIZ" -maxdepth 1 \( -name CLAUDE.md -o -name AGENTS.md \) -newer "$CONTEXTO_ARQ" 2>/dev/null)" ]; then
  TMP_CTX="$(mktemp "$RAIZ/.router/ctx.XXXXXX")"
  for ARQ in CLAUDE.md AGENTS.md; do
    if [ -f "$RAIZ/$ARQ" ]; then
      { echo "# Conteúdo de $ARQ"; cat "$RAIZ/$ARQ"; echo; } >> "$TMP_CTX"
    fi
  done
  mv "$TMP_CTX" "$CONTEXTO_ARQ"
fi
[ -s "$CONTEXTO_ARQ" ] && CONTEXTO=(--append-system-prompt-file "$CONTEXTO_ARQ")

INSTRUCAO="Leia o arquivo $PEDIDO_REL, na raiz deste repositório, e execute exatamente o que ele pede. Crie e altere apenas os arquivos listados nele. Antes de usar a API de qualquer biblioteca ou framework, consulte a documentação oficial com o comando ctx7, conforme a seção 'Documentação (Context7)' do pedido; nunca invente função, opção ou import. Se o pedido mandar rodar testes ou build, rode só os de lógica e build e só termine com eles passando. NÃO rode testes e2e (Playwright) nem suba servidor de desenvolvimento: escreva o código e deixe o e2e para o Claude, no fim do lote. Não faça perguntas, faça direto. Não faça commit nem push, e não mexa em nada fora deste repositório. No fim, responda no formato que o pedido define. Responda em português do Brasil."

if [ "$PAPEL" = "revisor" ]; then
  INSTRUCAO="Leia o arquivo $PEDIDO_REL, na raiz deste repositório: é um pedido de REVISÃO. Leia o diff e os arquivos que ele indica (git diff, git show, Read, Grep) e comente: bugs, riscos, desvios do pedido, testes faltando. NÃO crie, altere nem apague nenhum arquivo; NÃO faça commit nem push. Não faça perguntas. No fim, responda no formato que o pedido define, citando arquivo:linha. Responda em português do Brasil."
  NEGAR+=("Edit" "Write" "NotebookEdit")
  PERMITIR="Read,Glob,Grep,Bash(git diff*),Bash(git log*),Bash(git show*),Bash(git status*),Bash(ctx7*)"
else
  PERMITIR="Read,Write,Edit,Glob,Grep,Bash"
fi

rodar() {
  # Variáveis da sessão do Claude pai não passam para o filho.
  env -u CLAUDECODE -u CLAUDE_CODE_SESSION_ID -u CLAUDE_CODE_CHILD_SESSION \
      -u CLAUDE_CODE_MESSAGING_SOCKET -u CLAUDE_CODE_MESSAGING_TOKEN -u CLAUDE_CODE_ENTRYPOINT \
  ANTHROPIC_BASE_URL="https://openrouter.ai/api" \
  ANTHROPIC_AUTH_TOKEN="$CHAVE" \
  ANTHROPIC_API_KEY="" \
  ANTHROPIC_DEFAULT_SONNET_MODEL="$MODELO" \
  ANTHROPIC_DEFAULT_HAIKU_MODEL="$MODELO" \
  ANTHROPIC_DEFAULT_OPUS_MODEL="$MODELO" \
  CONTEXT7_API_KEY="$CTX7_KEY" \
  CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1 \
  timeout 20m claude -p "$INSTRUCAO" --bare "${CONTEXTO[@]}" \
    --model "$MODELO" \
    ${ROTEAR_MAX_TURNS:+--max-turns "$ROTEAR_MAX_TURNS"} \
    --disallowedTools "${NEGAR[@]}" \
    --allowedTools "$PERMITIR" \
    --output-format json \
    < /dev/null 2>> "$LOG"
}

echo "# pedido: $PEDIDO_REL | papel: $PAPEL | slot: $SLOT | início: $(date -Iseconds)" > "$LOG"

COTA_RE='429|rate.?limit|quota|insufficient credits|free-models-per-day'
INDISP_RE='unavailable for free|no endpoints found|invalid model|model[^.]{0,60}(not found|not available|unavailable|does not exist|not a valid)|(^|[^0-9])404([^0-9]|$)|(^|[^0-9])400([^0-9]|$).*model|DEGRADED function cannot be invoked|content safety screening is temporarily unavailable'

for IDX in "${!CANDS[@]}"; do
  MODELO="${CANDS[$IDX]}"
  echo "# pedido: $PEDIDO_REL | papel: $PAPEL | modelo: $MODELO | slot: $SLOT | início: $(date -Iseconds)" >> "$LOG"
  MOTIVO=""
  for TENTATIVA in 1 2; do
    LINHAS_ANTES=$(wc -l < "$LOG")
    TENTATIVAS_FEITAS=$((TENTATIVAS_FEITAS + 1))
    SAIDA="$(rodar)"
    CODIGO=$?
    # --output-format json devolve um objeto com .result; extrai o texto e a métrica. Se não for JSON, usa o texto cru.
    if printf '%s' "$SAIDA" | jq -e 'type=="object" and (.result|type=="string")' >/dev/null 2>&1; then
      NUM_TURNS="$(printf '%s' "$SAIDA" | jq -r '.num_turns // empty' 2>/dev/null)"
      USAGE="$(printf '%s' "$SAIDA" | jq -c '.usage // empty' 2>/dev/null)"
      SAIDA="$(printf '%s' "$SAIDA" | jq -r '.result')"
    fi
    echo "## tentativa $TENTATIVA em $MODELO (código $CODIGO, $(date -Iseconds))" >> "$LOG"
    echo "$SAIDA" >> "$LOG"
    if [ "$CODIGO" -eq 0 ] && [ -n "$SAIDA" ] && ! printf '%s' "$SAIDA" | grep -qiE '^API Error'; then
      LINHAS_SAIDA="$(printf '%s\n' "$SAIDA" | wc -l)"
      CURTA="$(printf '%s\n' "$SAIDA" | head -n 40 | head -c 3000 | iconv -c -f utf-8 -t utf-8 2>/dev/null)"
      printf '%s\n' "$CURTA"
      if [ "$LINHAS_SAIDA" -gt 40 ] || [ "$(printf '%s\n' "$SAIDA" | wc -c)" -gt 3000 ]; then
        echo "[resposta truncada] log completo: $LOG"
      fi
      echo "$MODELO" > ".router/${NOME}.modelo"
      fim 0
    fi
    SEG="$(tail -n +"$((LINHAS_ANTES + 1))" "$LOG")"
    # Cota ou modelo indisponível: não adianta repetir no mesmo modelo, passa ao próximo.
    if printf '%s' "$SEG" | grep -qiE "$INDISP_RE"; then MOTIVO="modelo indisponível"; break
    elif printf '%s' "$SEG" | grep -qiE "$COTA_RE"; then MOTIVO="cota/429"; break; fi
    [ "$CODIGO" -eq 124 ] && [ "${ROTEAR_SEM_RETRY_TIMEOUT:-1}" = 1 ] && break   # estourou o tempo: não repete (reparador em falhou_revisao)
    [ "$TENTATIVA" -eq 1 ] && sleep "$ESPERA"
  done
  if [ -n "$MOTIVO" ]; then
    [ -n "${CANDS[$((IDX + 1))]:-}" ] && echo "fallback: $MODELO -> ${CANDS[$((IDX + 1))]} ($MOTIVO)"
    continue
  fi
  echo "ERRO: o worker $PAPEL ($MODELO) falhou nas 2 tentativas (último código $CODIGO; 124 = estourou 20 min). Veja $LOG."
  echo "$SAIDA" | tail -n 20
  fim 2
done

echo "ERRO: todos os modelos do papel $PAPEL esgotaram por cota/indisponibilidade (${CANDS[*]:-nenhum candidato}). Caia para o subagente Sonnet com o mesmo pedido. Veja $LOG."
fim 3
