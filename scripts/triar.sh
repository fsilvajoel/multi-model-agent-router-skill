#!/usr/bin/env bash
# Triagem barata de falhas fora do contexto do Claude principal.
# Uso: bash triar.sh <dir-ou-arquivo-resultado> [--modelo haiku|sonnet]
#   dir: procura *.resultado.json (executar.sh) e integ-*.json (mesclar.sh) em <dir> e <dir>/.router.
#   Para cada tarefa que NÃO está "pronto"/"ok": junta o JSON + trechos dos logs (worktree e repo), remove segredos,
#   limita a ~15 KB e chama `claude -p` sem ferramentas (1 turno). Grava .router/<nome>.triagem.json ao lado do resultado.
#   status cota/sem_vaga: triagem local, sem chamar o modelo (não gasta limite).
#   falhou_revisao com achado grave de design/contrato/segurança (ou o reparador já falhou/estourou o tempo nos achados):
#   triagem local → escalar_joel, com "achados_graves" no JSON (1 linha por achado); nunca vai ao reparo. ROUTER_ESCALAR_GRAVE=0 desliga.
# Saída: ≤ 5 linhas por tarefa. Códigos: 0 ok | 1 nada para triar | 2 uso | 3 falha ao chamar o modelo.
# Env: TRIAR_CLAUDE_BIN (padrão claude), TRIAR_MAX_BYTES (padrão 15000).
# shellcheck disable=SC2015,SC2012
set -uo pipefail
. "$(dirname "$(realpath "${BASH_SOURCE[0]}")")/lib-pedido.sh"
CLAUDE="${TRIAR_CLAUDE_BIN:-claude}"
MAXB="${TRIAR_MAX_BYTES:-15000}"

uso() { echo "uso: triar.sh <dir-ou-arquivo-resultado> [--modelo haiku|sonnet]"; exit 2; }
ALVO=""; MODELO="haiku"
while [ $# -gt 0 ]; do
  case "$1" in
    --modelo) [ $# -ge 2 ] || uso; MODELO="$2"; shift 2 ;;
    -h|--help|-*) uso ;;
    *) [ -z "$ALVO" ] || uso; ALVO="$1"; shift ;;
  esac
done
[ -n "$ALVO" ] && [ -e "$ALVO" ] || { echo "ERRO: não existe: ${ALVO:-<vazio>}"; uso; }
case "$MODELO" in haiku|sonnet) ;; *) uso ;; esac
command -v jq >/dev/null 2>&1 || { echo "ERRO: jq ausente"; exit 2; }

# ---------- quais resultados triar ----------
ARQS=()
if [ -d "$ALVO" ]; then
  for D in "$ALVO" "$ALVO/.router"; do
    [ -d "$D" ] || continue
    while IFS= read -r -d '' F; do ARQS+=("$F"); done < <(find "$D" -maxdepth 1 -type f \( -name '*.resultado.json' -o -name 'integ-*.json' \) -print0 | sort -z)
  done
else ARQS+=("$ALVO"); fi

falhou() { # arquivo -> 0 se é resultado falho
  jq -e 'type == "object" and (
      (has("tarefa") and ((.status // "") != "pronto"))
      or (has("integracao") and ((.status // "") != "ok")))' "$1" >/dev/null 2>&1
}

# ---------- filtro de segredos ----------
filtrar() {
  sed -E '/BEGIN [A-Z ]*PRIVATE KEY/,/END [A-Z ]*PRIVATE KEY/c\[removido]' \
  | sed -E '
      s/sk-or-[A-Za-z0-9_-]+/[removido]/g
      s/sk-[A-Za-z0-9_-]{8,}/[removido]/g
      s/AKIA[0-9A-Z]{16}/[removido]/g
      s/gh[pousr]_[A-Za-z0-9]{20,}/[removido]/g
      s/([Bb]earer )[A-Za-z0-9._~+\/=-]{12,}/\1[removido]/g
      s/("[A-Za-z0-9_]*([Kk][Ee][Yy]|[Tt][Oo][Kk][Ee][Nn]|[Ss][Ee][Cc][Rr][Ee][Tt]|[Pp][Aa][Ss][Ss][Ww][Oo][Rr][Dd])[A-Za-z0-9_]*"[[:space:]]*:[[:space:]]*)"[^"]+"/\1"[removido]"/g
      /[A-Za-z0-9_]*(KEY|TOKEN|SECRET|PASSWORD)[A-Za-z0-9_]*[[:space:]]*=/Ic\[removido]' \
  | sed -E 's/\x1b\[[0-9;]*[A-Za-z]//g'
}

trecho() { # <arquivo> <título> <linhas> <bytes>: acrescenta a $COLETA a cauda do arquivo, se existir e não estiver vazio
  [ -s "$1" ] || return 0
  { printf '\n### %s\n' "$2"; tail -n "$3" "$1" | tail -c "$4"; printf '\n'; } >> "$COLETA"
}

SISTEMA='Você é um triador de falhas de build/testes. Responda SOMENTE com um objeto JSON em uma linha, sem markdown e sem texto extra.'
ENUM_CAT='erro_de_plano|pedido_vago|bug_modelo|ambiente|teste_fraco|conflito|cota|outro'
ENUM_ACAO='reenviar_com_ajuste|reparar|claude_direto|escalar_joel'

NOK=0; NFALHA_MODELO=0; NTRIADAS=0
CAB="$(mktemp -d)"; trap 'rm -rf "$CAB"' EXIT
for R in "${ARQS[@]}"; do
  falhou "$R" || continue
  NTRIADAS=$((NTRIADAS + 1))
  BASEDIR="$(cd "$(dirname "$R")" && pwd)"
  if jq -e 'has("integracao")' "$R" >/dev/null 2>&1; then
    NOME="$(basename "$R" .json)"; STATUS="$(jq -r '.status' "$R")"; WT="$(jq -r '.worktree // ""' "$R")"; INTEG=1
  else
    NOME="$(jq -r '.tarefa' "$R")"; STATUS="$(jq -r '.status' "$R")"; WT="$(jq -r '.worktree // ""' "$R")"; INTEG=0
  fi
  [[ "$NOME" =~ ^[A-Za-z0-9._/-]+$ ]] || NOME="$(basename "$R" .json)"
  NOME="${NOME//\//_}"
  SAIDAJ="$BASEDIR/$NOME.triagem.json"

  # triagem local para cota/sem vaga (não gasta modelo)
  if [ "$STATUS" = cota ] || [ "$STATUS" = sem_vaga ]; then
    J="$(jq -nc --arg t "$NOME" --arg c "cota/vaga esgotada nos modelos grátis ($STATUS)" \
      '{tarefa:$t,causa_raiz:$c,categoria:"cota",acao:"claude_direto",ajuste_sugerido:"Esperar a cota voltar ou fazer direto/subagente sonnet."}')"
    printf '%s\n' "$J" > "$SAIDAJ"; NOK=$((NOK + 1))
    echo "$NOME [$STATUS]: cota -> claude_direto (triagem local, sem modelo)"
    echo "  salvo: $SAIDAJ"
    continue
  fi

  # erro_de_plano: erro em arquivo fora da lista da tarefa (reparar.sh exit 7); o pedido é que está mal recortado (triagem local, sem modelo)
  if [ "$STATUS" = erro_de_plano ]; then
    MOT="$(jq -r '.motivo // "erro em arquivo fora da lista; restrinja o validar"' "$R")"
    J="$(jq -nc --arg t "$NOME" --arg c "$MOT" \
      '{tarefa:$t,causa_raiz:$c,categoria:"erro_de_plano",acao:"reenviar_com_ajuste",ajuste_sugerido:"Restrinja o comando de Como validar aos arquivos da lista (ou inclua o arquivo na lista); não chamar reparar.sh."}')"
    printf '%s\n' "$J" > "$SAIDAJ"; NOK=$((NOK + 1))
    echo "$NOME [$STATUS]: erro_de_plano -> reenviar_com_ajuste (triagem local, sem modelo)"
    echo "  causa: $MOT"
    echo "  salvo: $SAIDAJ"
    continue
  fi

  # falhou_revisao: decisão de design/contrato/segurança é do Joel, não do reparador (triagem local, sem modelo)
  if [ "$INTEG" -eq 0 ] && [ "$STATUS" = falhou_revisao ] && [ "${ROUTER_ESCALAR_GRAVE:-1}" != 0 ]; then
    AJ=""; for D in "$BASEDIR" "${WT:+$WT/.router}"; do [ -n "$D" ] && [ -f "$D/$NOME.achados.json" ] && { AJ="$D/$NOME.achados.json"; break; }; done
    GD=""; [ -n "$AJ" ] && GD="$(achados_graves_design "$AJ")"
    REPFALHOU=0; jq -e '(.motivo // "") | test("reparador falhou|timeout|achado grave")' "$R" >/dev/null 2>&1 && REPFALHOU=1
    if [ -n "$GD" ] || { [ "$REPFALHOU" -eq 1 ] && [ -n "$AJ" ]; }; then
      [ -n "$GD" ] || GD="$(achados_graves_todos "$AJ")"
      [ -n "$GD" ] || GD="$(jq -r '.motivo // "revisão reprovou"' "$R")"
      J="$(jq -nc --arg t "$NOME" --arg g "$GD" --arg c "revisão reprovou com achado grave de design/contrato/segurança, ou o reparador já falhou" \
        '{tarefa:$t,causa_raiz:$c,categoria:"bug_modelo",acao:"escalar_joel",ajuste_sugerido:"Decisão do Joel; não chamar reparar.sh.",achados_graves:($g | split("\n") | map(select(. != "")) | .[0:10])}')"
      printf '%s\n' "$J" > "$SAIDAJ"; NOK=$((NOK + 1))
      echo "$NOME [$STATUS]: bug_modelo -> escalar_joel (triagem local, sem reparo)"
      printf '%s\n' "$GD" | head -n 10 | sed 's/^/  grave: /'
      echo "  salvo: $SAIDAJ"
      continue
    fi
  fi

  # ---------- coleta ----------
  DIRS=("$BASEDIR"); [ -n "$WT" ] && [ -d "$WT/.router" ] && [ "$(cd "$WT/.router" && pwd)" != "$BASEDIR" ] && DIRS+=("$WT/.router")
  COLETA="$CAB/coleta.txt"; : > "$COLETA"
  for D in "${DIRS[@]}"; do
    if [ "$INTEG" -eq 1 ]; then
      trecho "$D/$NOME.log" "$NOME.log" 60 4000
      trecho "$D/$NOME.install.log" "$NOME.install.log" 30 2500
      trecho "$D/$NOME.reparo.out" "$NOME.reparo.out" 40 3000
    else
      trecho "$D/$NOME.exec.log" "$NOME.exec.log" 50 4000
      trecho "$D/$NOME.audit.log" "$NOME.audit.log (saída da validação)" 60 4500
      V="$(ls -t "$D/$NOME"-validacao*.log 2>/dev/null | head -n 1)"
      [ -n "$V" ] && trecho "$V" "$(basename "$V")" 50 3500
      trecho "$D/$NOME.achados.json" "$NOME.achados.json" 40 3000
      trecho "$D/$NOME.revisao.out" "$NOME.revisao.out" 20 2000
      trecho "$D/$NOME.log" "$NOME.log" 40 3000
      trecho "$D/$NOME.despacho.out" "$NOME.despacho.out" 15 1500
      trecho "$D/$NOME.setup.log" "$NOME.setup.log" 20 2000
    fi
  done
  CORPO="$( { echo "### resultado"; jq -c . "$R"; cat "$COLETA"; } | filtrar)"
  # teto final: mantém o início (resultado) e corta o excesso do fim dos logs
  CORPO="$(printf '%s' "$CORPO" | head -c "$MAXB")"

  PROMPT="Tarefa de um pipeline de desenvolvimento (workers de modelos grátis) falhou. Diagnostique pela evidência abaixo.
Responda SOMENTE com JSON em uma linha:
{\"tarefa\":\"$NOME\",\"causa_raiz\":\"<1 frase>\",\"categoria\":\"$ENUM_CAT\",\"acao\":\"$ENUM_ACAO\",\"ajuste_sugerido\":\"<=2 linhas, o que mudar no pedido/código>\"}
Significado das ações: reenviar_com_ajuste (pedido ruim, refazer mais fechado), reparar (erro concreto de build/teste), claude_direto (pequeno ou sensível, o Claude faz), escalar_joel (decisão humana, produção, segredo).

$CORPO"

  # ---------- chamada ----------
  SAIDA_M="$(cd "$CAB" && printf '%s' "$PROMPT" | timeout 180 "$CLAUDE" -p --model "$MODELO" --max-turns 1 --tools "" \
      --system-prompt "$SISTEMA" --strict-mcp-config --disable-slash-commands --no-session-persistence 2>"$CAB/err.txt")"
  CM=$?
  if [ "$CM" -ne 0 ] || [ -z "$SAIDA_M" ]; then
    NFALHA_MODELO=$((NFALHA_MODELO + 1))
    echo "$NOME [$STATUS]: falha ao chamar o modelo (exit $CM): $(head -c 150 "$CAB/err.txt" | tr '\n' ' ')"
    continue
  fi
  # extrai o primeiro objeto JSON (tolera cerca de markdown e texto em volta)
  J="$(printf '%s' "$SAIDA_M" | jq -c 'select(type=="object")' 2>/dev/null | head -n 1)"
  [ -n "$J" ] || J="$(printf '%s' "$SAIDA_M" | tr '\n' ' ' | sed -E 's/^[^{]*//; s/[^}]*$//' | jq -c 'select(type=="object")' 2>/dev/null | head -n 1)"
  if [ -z "$J" ]; then
    NFALHA_MODELO=$((NFALHA_MODELO + 1)); echo "$NOME [$STATUS]: resposta do modelo sem JSON válido"; continue
  fi
  J="$(printf '%s' "$J" | jq -c --arg t "$NOME" \
    --arg cats "$ENUM_CAT" --arg acoes "$ENUM_ACAO" '
    ($cats | split("|")) as $C | ($acoes | split("|")) as $A |
    {tarefa: $t,
     causa_raiz: ((.causa_raiz // "não informada") | tostring | .[0:300]),
     categoria: (if (.categoria | IN($C[])) then .categoria else "outro" end),
     acao: (if (.acao | IN($A[])) then .acao else "escalar_joel" end),
     ajuste_sugerido: ((.ajuste_sugerido // "") | tostring | .[0:300])}')"
  printf '%s\n' "$J" > "$SAIDAJ"; NOK=$((NOK + 1))
  printf '%s\n' "$J" | jq -r --arg s "$STATUS" '"\(.tarefa) [\($s)]: \(.categoria) -> \(.acao)", "  causa: \(.causa_raiz)", "  ajuste: \(.ajuste_sugerido)"' | cut -c1-240
  echo "  salvo: $SAIDAJ"
done

[ "$NTRIADAS" -gt 0 ] || { echo "nada para triar (nenhum resultado falho em $ALVO)"; exit 1; }
[ "$NFALHA_MODELO" -eq 0 ] || exit 3
exit 0
