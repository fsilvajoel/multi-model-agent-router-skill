#!/usr/bin/env bash
# Auditoria mecânica (sem LLM) do que um worker fez, para o Claude não ler o diff inteiro.
# Uso: bash auditar.sh <pedido.md>   (rodar na raiz do repositório)
# Gates: a) arquivos fora de "Pode criar ou alterar"; b) padrões proibidos em linhas adicionadas / teste removido;
#        c) comando de "Como validar" (timeout 15 min; saída em .router/<nome>.audit.log); d) digest do diff e risco.
# Stdout <= 15 linhas. Baseline (ROUTER_BASELINE_FILE): falhas já existentes na base não reprovam (ROUTER_BASELINE=0 desliga). Códigos: 0 ok | 1 algum gate falhou | 2 uso/ambiente (pedido, git ou comando de validação ausente: exit 127, 1ª linha "comando de validação não encontrado: <cmd>")
set -uo pipefail
. "$(dirname "$(realpath "${BASH_SOURCE[0]}")")/lib-pedido.sh"
. "$(dirname "$(realpath "${BASH_SOURCE[0]}")")/lib-baseline.sh"

PEDIDO="${1:-}"
[ -n "$PEDIDO" ] && [ -f "$PEDIDO" ] || { echo "uso: auditar.sh <pedido.md> (na raiz do repo)"; exit 2; }
git rev-parse --verify -q HEAD >/dev/null 2>&1 || { echo "ERRO: rode dentro de um repositório git com ao menos um commit."; exit 2; }
cd "$(git rev-parse --show-toplevel)" || exit 2
NOME="$(basename "$PEDIDO" .md)"
mkdir -p .router
LOG=".router/${NOME}.audit.log"
LISTA="$(permitidos "$PEDIDO")"
CMD="$(validacao "$PEDIDO")"
[ -n "$LISTA" ] || { echo "ERRO: seção 'Pode criar ou alterar' vazia no pedido."; exit 2; }
[ -n "$CMD" ] || { echo "ERRO: nenhum comando em 'Como validar' (use bloco de código)."; exit 2; }

FALHOU=0
SAI=()
# Alterados + novos (ignora .router/). -z para nomes com espaço.
mapfile -d '' ALTERADOS < <({ git -c core.quotepath=off diff HEAD --name-only --no-renames -z; git ls-files -o --exclude-standard -z; } | sort -zu)
CHANGED=()
for F in "${ALTERADOS[@]}"; do [ -n "$F" ] && [[ "$F" != .router/* ]] && CHANGED+=("$F"); done

# a) fora da lista
FORA=()
for F in "${CHANGED[@]}"; do no_permitido "$F" "$LISTA" || FORA+=("$F"); done
if [ "${#FORA[@]}" -gt 0 ]; then
  FALHOU=1
  SAI+=("❌ fora da lista (${#FORA[@]}): $(printf '%s, ' "${FORA[@]:0:5}" | sed 's/, $//')$([ "${#FORA[@]}" -gt 5 ] && echo ' ...')")
else
  SAI+=("✅ arquivos dentro da lista (${#CHANGED[@]})")
fi

# b) padrões proibidos em linhas adicionadas; teste removido
ACHADOS="$(
  {
    git -c core.quotepath=off diff HEAD -U0 --no-color --no-renames
    while IFS= read -r -d '' U; do
      [ -f "$U" ] && grep -Iq . "$U" 2>/dev/null || continue
      printf '+++ b/%s\n' "$U"; sed 's/^/+/' "$U"
    done < <(git ls-files -o --exclude-standard -z | grep -zv "^\.router/")
  } | awk '
    function teste(p) { return p ~ /(\.|\/)(test|spec)\.[A-Za-z]+$/ || p ~ /(^|\/)(__tests__|tests?)\// || p ~ /(^|\/)test_[^\/]*\.py$/ }
    function pad(l) {
      if (l ~ /:[ \t]*any([^A-Za-z0-9_]|$)/) return ": any"
      if (l ~ /[ \t]as[ \t]+any([^A-Za-z0-9_]|$)/) return "as any"
      if (l ~ /@ts-ignore/) return "@ts-ignore"
      if (l ~ /@ts-nocheck/) return "@ts-nocheck"
      if (l ~ /eslint-disable/) return "eslint-disable"
      if (l ~ /\.only\(/) return ".only("
      if (l ~ /\.skip\(/) return ".skip("
      if (l ~ /console\.log/) return "console.log"
      if (l ~ /(^|[^A-Za-z0-9_])debugger([^A-Za-z0-9_]|$)/) return "debugger"
      if (l ~ /--no-verify/) return "--no-verify"
      return ""
    }
    /^--- (a\/|\/dev\/null)/ { a = substr($0, 5); sub(/\t.*$/, "", a); sub(/^a\//, "", a); if (a == "/dev/null") a = ""; arq = a; next }
    /^\+\+\+ (b\/|\/dev\/null)/ { b = substr($0, 5); sub(/\t.*$/, "", b); sub(/^b\//, "", b); if (b != "/dev/null") arq = b; else { apagado[arq] = 1 } ; next }
    /^diff / { next }
    /^\+/ { l = substr($0, 2); p = pad(l); if (p != "") { n[arq SUBSEP p]++; ordem[arq SUBSEP p] = 1 }
            if (teste(arq) && l ~ /^[ \t]*(it|test)(\.each)?[ \t]*[(`]/) add[arq]++; next }
    /^-/ { if (teste(arq) && $0 ~ /^-[ \t]*(it|test)(\.each)?[ \t]*[(`]/) rem[arq]++ }
    END {
      for (k in ordem) { split(k, x, SUBSEP); print x[1] ": " x[2] " (x" n[k] ")" }
      for (f in apagado) if (teste(f)) print f ": arquivo de teste apagado"
      for (f in rem) if (!(f in apagado) && rem[f] > add[f]) print f ": teste removido (" rem[f] " removidos, " add[f]+0 " novos)"
    }' | sort -u
)"
if [ -n "$ACHADOS" ]; then
  FALHOU=1
  N="$(printf '%s\n' "$ACHADOS" | wc -l)"
  SAI+=("❌ proibidos/teste removido ($N): $(printf '%s\n' "$ACHADOS" | head -n 3 | paste -sd';' | cut -c1-230)")
else
  SAI+=("✅ sem padrões proibidos nem teste removido")
fi

# c) validação
T0=$SECONDS
E2E_ADIADO=0
# e2e (Playwright) não roda no gate da tarefa: o Claude roda no fim do lote. ROUTER_E2E=1 força aqui.
if [[ "$CMD" == *playwright* || "$CMD" == *e2e* ]] && [ "${ROUTER_E2E:-0}" != 1 ]; then
  echo "# validação e2e adiada para o fim do lote: $CMD" > "$LOG"
  COD=0; E2E_ADIADO=1
else
  { echo "# validação: $CMD"; echo "# início: $(date -Iseconds)"; } > "$LOG"
  timeout 15m bash -e -o pipefail -c "$CMD" < /dev/null >> "$LOG" 2>&1
  COD=$?
fi
if [ "$COD" -eq 127 ]; then   # comando inexistente: problema de ambiente, não de código (não vai ao reparador)
  FALTA="$(sed -nE 's/^(.*: )?([^: ]+): (comando não encontrado|command not found)$/\2/p' "$LOG" | tail -n 1)"
  [ -n "$FALTA" ] || FALTA="${CMD%%[[:space:]]*}"
  echo "comando de validação não encontrado: $FALTA"
  echo "AUDITORIA $NOME: AMBIENTE (validação com exit 127; log: $LOG)"
  exit 2
fi
IGN=""
if [ "$COD" -ne 0 ] && [ "$COD" -ne 124 ]; then   # só falhas pré-existentes (baseline) não reprovam
  if IGN="$(baseline_so_preexistentes "$LOG")"; then
    printf '%s\n' "$IGN" >> "$LOG"; COD=0
    while IFS= read -r L; do SAI+=("⚠️ $L"); done <<< "$IGN"
  fi
fi
if [ "$E2E_ADIADO" -eq 1 ]; then
  SAI+=("⏭ e2e adiado para o fim do lote (não rodado nesta tarefa)")
elif [ "$COD" -eq 0 ]; then
  SAI+=("✅ validação passou$([ -n "$IGN" ] && echo ' (só falhas pré-existentes)') ($((SECONDS - T0))s)")
else
  FALHOU=1
  [ "$COD" -eq 124 ] && MOT="estourou 15 min" || MOT="código $COD"
  SAI+=("❌ validação falhou ($MOT). Últimas linhas:")
  while IFS= read -r L; do SAI+=("   ${L:0:160}"); done < <(grep -vE '^[[:space:]]*$' "$LOG" | tail -n 8)
fi

# d) digest e risco
NUM="$({ git diff HEAD --numstat --no-renames; while IFS= read -r -d '' U; do
          [ -f "$U" ] && printf '%s\t0\t%s\n' "$(wc -l < "$U")" "$U"; done < <(git ls-files -o --exclude-standard -z | grep -zv '^\.router/'); } \
        | awk -F'\t' '$3 !~ /^\.router\// { a += ($1 ~ /^[0-9]+$/ ? $1 : 0); r += ($2 ~ /^[0-9]+$/ ? $2 : 0); n++ } END { printf "%d %d %d", n, a, r }')"
read -r NF NA NR <<< "$NUM"
SAI+=("📊 $NF arquivo(s), +$NA -$NR")
RISCO=()
for F in "${CHANGED[@]}"; do
  shopt -s nocasematch
  [[ "$F" =~ auth|payment|pagamento|billing|migration|schema|prisma/migrations|\.env|contract|dinheiro|money ]] && RISCO+=("$F")
  shopt -u nocasematch
done
if [ "${#RISCO[@]}" -gt 0 ]; then
  SAI+=("RISCO: alto (arquivo sensível: $(printf '%s, ' "${RISCO[@]:0:3}" | sed 's/, $//'))")
elif [ "$NF" -gt 15 ] || [ $((NA + NR)) -gt 500 ]; then
  SAI+=("RISCO: alto (diff grande: $NF arquivos, $((NA + NR)) linhas)")
else
  SAI+=("RISCO: baixo (nenhum arquivo sensível, diff pequeno)")
fi
SAI+=("log: $LOG")

[ "$FALHOU" -eq 0 ] && echo "AUDITORIA $NOME: OK" || echo "AUDITORIA $NOME: FALHOU"
printf '%s\n' "${SAI[@]}" | head -n 14
exit "$FALHOU"
