#!/usr/bin/env bash
# Laço de reparo (até 4 rodadas): valida; se falhar, gera .router/<nome>-fix<n>.md e chama rotear.sh <fix> reparador.
# Uso: bash reparar.sh <pedido-original.md>   (rodar na raiz do repositório; env CAUSA="diagnóstico do orquestrador" opcional)
# Para se o erro normalizado (sem timestamps, durações, caminhos absolutos, números de linha) tiver o mesmo hash em 2 rodadas seguidas.
# Códigos: 0 validação passa | 2 uso/ambiente | 3 cota (repassado do rotear) | 4 sem vaga (repassado)
#          5 travado: erro não mudou, validação com exit 127 (comando inexistente) ou estourou REPARAR_TIMEOUT_TOTAL | 6 4 rodadas sem sucesso
#          7 erro_de_plano: todos os erros estão em arquivos fora da lista da tarefa (e que ela não alterou); não chama o reparador,
#            ação reenviar_com_ajuste ("restrinja o validar"). REPARAR_FORA_LISTA=0 desliga. Sem commit. Stdout <= 10 linhas.
# Tempo total: REPARAR_TIMEOUT_TOTAL (s, padrão 900; 0 desliga) cobre validações + todas as rodadas/modelos; ao estourar mata a árvore
#   de processos que este script iniciou (rotear/claude/curl) e sai com 5.
# Env de teste: ROTEAR_BIN (padrão: rotear.sh ao lado).
set -uo pipefail
LIB_ENTREGUES="$(cd "$(dirname "$0")" && pwd)/lib-entregues.sh"
AQUI="$(dirname "$(realpath "${BASH_SOURCE[0]}")")"
. "$AQUI/lib-pedido.sh"
. "$AQUI/lib-baseline.sh"
ROTEAR="${ROTEAR_BIN:-$AQUI/rotear.sh}"

PEDIDO="${1:-}"
[ -n "$PEDIDO" ] && [ -f "$PEDIDO" ] || { echo "uso: reparar.sh <pedido-original.md> (na raiz do repo)"; exit 2; }
cd "$(git rev-parse --show-toplevel 2>/dev/null || pwd)" || exit 2
NOME="$(basename "$PEDIDO" .md)"
mkdir -p .router
CMD="$(validacao "$PEDIDO")"
LISTA="$(permitidos "$PEDIDO")"
[ -n "$CMD" ] || { echo "ERRO: nenhum comando em 'Como validar' (use bloco de código)."; exit 2; }
[ -n "$LISTA" ] || { echo "ERRO: seção 'Pode criar ou alterar' vazia no pedido."; exit 2; }

T_INI=$SECONDS; TOTAL="${REPARAR_TIMEOUT_TOTAL:-900}"
restante() { [ "$TOTAL" -gt 0 ] 2>/dev/null && echo $((TOTAL - (SECONDS - T_INI))) || echo 999999; }
lim_validacao() { local T; T="$(restante)"; [ "$T" -gt 900 ] && echo 15m || echo "$((T > 1 ? T : 1))s"; }
matar_arvore() { # $1 = pid raiz iniciado por este script: mata filhos e netos (só descendentes)
  local P="$1" K
  for K in $(pgrep -P "$P" 2>/dev/null); do matar_arvore "$K"; done
  kill -TERM "$P" 2>/dev/null; kill -TERM -- "-$P" 2>/dev/null   # o rotear roda em sessão própria (setsid): -PID pega também órfãos
  sleep 0.2; kill -KILL "$P" 2>/dev/null; kill -KILL -- "-$P" 2>/dev/null; return 0
}
arquivos_com_erro() { # $1 = log; arquivos do projeto citados nos erros (existentes, fora de deps), um por linha
  local F TOP; TOP="$(pwd)"
  grep -vE '^# (início|validação):' "$1" | sed -E 's/\x1b\[[0-9;]*[A-Za-z]//g' \
    | grep -oE '[A-Za-z0-9_./@+~-]+\.[A-Za-z0-9]{1,5}(:[0-9]+|::|\()' | sed -E 's/(:[0-9]+|::|\()$//' | sort -u \
    | while IFS= read -r F; do
        F="${F#"$TOP"/}"; F="${F#./}"
        case "$F" in /*|.router/*|*node_modules/*|*.venv/*|*site-packages/*|../*) continue ;; esac
        [ -f "$F" ] && printf '%s\n' "$F"
      done
}
fora_da_lista() { # $1 = log; imprime os arquivos (vírgula) se TODOS os erros estão fora da lista e intocados; 0 nesse caso
  [ "${REPARAR_FORA_LISTA:-1}" != 0 ] || return 1
  local F FORA=() N=0
  while IFS= read -r F; do
    [ -n "$F" ] || continue; N=$((N + 1))
    no_permitido "$F" "$LISTA" && return 1
    [ -z "$(git status --porcelain -- "$F" 2>/dev/null)" ] || return 1   # a tarefa mexeu nele: não é pré-existente
    FORA+=("$F")
  done < <(arquivos_com_erro "$1")
  [ "$N" -gt 0 ] || return 1
  local IFS=,; printf '%s' "${FORA[*]:0:5}" | sed 's/,/, /g'
}
validar() { # $1 = arquivo de log; devolve o código do comando
  { echo "# validação: $CMD"; echo "# início: $(date -Iseconds)"; } > "$1"
  timeout "$(lim_validacao)" bash -e -o pipefail -c "$CMD" < /dev/null >> "$1" 2>&1
  local C=$? IGN
  if [ "$C" -ne 0 ] && [ "$C" -ne 124 ] && [ "$C" -ne 127 ] && IGN="$(baseline_so_preexistentes "$1")"; then
    printf '%s\n' "$IGN" >> "$1"; return 0   # só falhas pré-existentes (baseline)
  fi
  return "$C"
}
normalizar_hash() { # stdin = saída crua; imprime o hash
  sed -E 's/\x1b\[[0-9;]*[A-Za-z]//g' \
  | sed -E 's/[0-9]{4}-[0-9]{2}-[0-9]{2}[T ][0-9:.,+Z-]+//g; s/[0-9]{1,2}:[0-9]{2}:[0-9]{2}(\.[0-9]+)?//g' \
  | sed -E 's/[0-9]+(\.[0-9]+)?[ ]?(ms|s|sec|secs|seconds|min)\b//g' \
  | sed -E 's#(/[A-Za-z0-9._@+~-]+)+/([A-Za-z0-9._@+~-]+)#\2#g' \
  | sed -E 's/:[0-9]+(:[0-9]+)?//g; s/\([0-9]+,[0-9]+\)//g; s/[Ll]ine [0-9]+//g; s/0x[0-9a-f]+//g' \
  | sed -E 's/[[:space:]]+/ /g; /^ ?$/d; /^# (início|validação)/d' | sort -u | sha256sum | cut -c1-16
}
essencial() { # stdin = saída; primeira ocorrência de erro por arquivo, até 60 linhas
  local T; T="$(grep -vE '^# (início|validação):' )"
  local R
  R="$(printf '%s\n' "$T" | sed -E 's/\x1b\[[0-9;]*[A-Za-z]//g' | awk '
    /(error|FAIL|failed|✗|×|AssertionError|Expected|Received|Cannot find|not assignable)/ && !c {
      k = "_"; if (match($0, /[A-Za-z0-9_.\/@-]+\.[A-Za-z]{1,4}[:(]/)) k = substr($0, RSTART, RLENGTH)
      if (k == "_" ? !(($0) in vl) : !(k in vk)) { if (k == "_") vl[$0] = 1; else vk[k] = 1; print; c = 2; next }
    }
    c > 0 { print; c--; next }' | head -n 60)"
  [ -n "$R" ] || R="$(printf '%s\n' "$T" | tail -n 40)"
  printf '%s\n' "$R"
}
gerar_fix() { # $1 = n, $2 = log da validação
  local N="$1" LOGV="$2" F=".router/${NOME}-fix${1}.md" CAUSA_TXT ANT
  CAUSA_TXT="${CAUSA:-gerado automaticamente; sem diagnóstico do orquestrador}"
  if [ "$N" -eq 1 ]; then ANT="Primeira tentativa; nada foi tentado antes."
  else ANT="A rodada $((N-1)) já rodou o reparador e o erro continua. Mudanças atuais: $(git diff HEAD --shortstat 2>/dev/null | sed 's/^ //' | grep . || echo 'nenhuma no diff rastreado'). Faça algo diferente do que já foi tentado."; fi
  {
    echo "# Pedido: reparar falha de validação ($NOME)"
    echo "Papel: reparador"
    echo
    echo "## Objetivo"
    echo "Fazer o comando de \"Como validar\" passar sem mudar o comportamento esperado."
    echo
    echo "## Falha atual"
    echo '```'
    essencial < "$LOGV"
    echo '```'
    echo "Saída completa: $LOGV"
    echo
    echo "## Causa provável (do orquestrador)"
    echo "$CAUSA_TXT"
    echo
    echo "## Rodada $N de 4"
    echo "$ANT"
    echo
    echo "## Leia antes"
    echo "- $PEDIDO — pedido original (objetivo e critérios)"
    echo
    echo "## Pode criar ou alterar (só estes)"
    printf '%s\n' "$LISTA" | sed 's/^/- /'
    echo
    echo "## Não toque"
    echo "- Qualquer arquivo fora da lista acima."
    echo "- Nunca leia, imprima, copie nem mencione o conteúdo de \`.env\` ou \`.env.*\` (exceto \`.env.test\`), nem de chaves/tokens/senhas."
    echo
    echo "## Regras"
    echo "- Corrija o código existente com a menor mudança possível."
    echo "- Não crie arquitetura nova, não apague nem enfraqueça teste para passar."
    echo "- Tipagem forte: sem any, @ts-ignore, eslint-disable. Sem commit nem push; sem dependência nova."
    echo "- Se a causa não for nos arquivos da lista, pare e diga em 'resumo'."
    echo
    echo "## Critérios de pronto"
    echo "- [ ] O comando de validação abaixo passa."
    echo
    echo "## Como validar"
    echo '```bash'
    printf '%s\n' "$CMD"
    echo '```'
    echo
    echo "## Resposta final"
    echo 'Só uma linha JSON, nada além: {"arquivos":[...],"criterios":[{"i":1,"ok":true,"nota":"..."}],"ctx7":[{"id":"/x/y","versao":"1","pergunta":"..."}],"validacao":"ok|falhou","resumo":"≤2 frases"}'
  } > "$F"
  echo "$F"
}

cauda() { grep -vE '^# (início|validação):' "$1" | tail -n 5 | cut -c1-160; }
PREV=""; FEITAS=0
fim() { # $1 = código, $2 = mensagem
  . "$LIB_ENTREGUES" && registrar_entregues "$NOME" ""
  echo "reparar $NOME: $2"
  echo "rodadas de reparo: $FEITAS | logs: .router/${NOME}-validacao*.log, .router/${NOME}-fix*.md/.log"
  exit "$1"
}
for N in 1 2 3 4 5; do
  LOGV=".router/${NOME}-validacao${N}.log"
  validar "$LOGV"; RCV=$?
  if [ "$RCV" -eq 0 ]; then
    [ "$FEITAS" -eq 0 ] && fim 0 "validação já passava" || fim 0 "OK, validação passou após $FEITAS rodada(s) de reparo"
  fi
  if [ "$RCV" -eq 127 ]; then   # comando inexistente: não é erro de código, não gasta rodada do reparador
    FALTA="$(sed -nE 's/^(.*: )?([^: ]+): (comando não encontrado|command not found)$/\2/p' "$LOGV" | tail -n 1)"
    [ -n "$FALTA" ] || FALTA="${CMD%%[[:space:]]*}"
    fim 5 "comando de validação não encontrado: $FALTA (ambiente, não é erro de código)"
  fi
  if FORA="$(fora_da_lista "$LOGV")"; then
    echo "erro_de_plano | reenviar_com_ajuste"
    fim 7 "erro_de_plano: erro em arquivo fora da lista: $FORA; restrinja o validar"
  fi
  [ "$(restante)" -gt 0 ] || { cauda "$LOGV"; fim 5 "travado: tempo total do reparo estourou (${TOTAL}s)"; }
  H="$(normalizar_hash < "$LOGV")"
  if [ "$H" = "$PREV" ]; then
    cauda "$LOGV"
    fim 5 "travado: erro não mudou (hash $H), causa provável não é local"
  fi
  PREV="$H"
  [ "$N" -eq 5 ] && break   # a 5ª validação só confere o resultado da 4ª rodada
  FIX="$(gerar_fix "$N" "$LOGV")"
  FEITAS=$N
  setsid bash "$ROTEAR" "$FIX" reparador > ".router/${NOME}-fix${N}.out" 2>&1 &
  RP=$!
  while kill -0 "$RP" 2>/dev/null; do
    if [ "$(restante)" -le 0 ]; then
      matar_arvore "$RP"; wait "$RP" 2>/dev/null
      fim 5 "travado: tempo total do reparo estourou (${TOTAL}s; processos do reparo encerrados)"
    fi
    sleep 1
  done
  wait "$RP"; RC=$?
  case "$RC" in
    3|4) fim "$RC" "rotear devolveu $RC ($([ "$RC" -eq 3 ] && echo 'cota do OpenRouter' || echo 'sem vaga')); repassando" ;;
    1) fim 2 "rotear devolveu 1 (uso/ambiente): $(tail -n 1 ".router/${NOME}-fix${N}.out" | cut -c1-160)" ;;
  esac
done
cauda ".router/${NOME}-validacao5.log"
fim 6 "FALHOU: 4 rodadas sem sucesso"
