#!/usr/bin/env bash
# Funções compartilhadas por auditar.sh e reparar.sh: extrai dados de um pedido (modelo em docs/modelo-pedido.md).
# Só LÊ o arquivo do pedido; nada do pedido é executado aqui.

# secao <pedido> <prefixo do título>: imprime o corpo da seção "## <prefixo>..." (cercas de código preservadas).
secao() {
  awk -v pre="## $2" '
    /^[ \t]*```/ { if (em) print; f = !f; next }
    !f && /^##[ \t]/ { em = (index($0, pre) == 1); next }
    em { print }' "$1"
}

# permitidos <pedido>: um caminho (ou diretório com / no fim, ou glob) por linha.
permitidos() {
  secao "$1" "Pode criar ou alterar" | awk '
    /^[ \t]*```/ { f = !f; next }
    f { next }
    /^[ \t]*[-*][ \t]+/ {
      s = $0; sub(/^[ \t]*[-*][ \t]+/, "", s)
      if (match(s, /`[^`]+`/)) s = substr(s, RSTART + 1, RLENGTH - 2)
      else { sub(/[ \t]+(—|–|-|\().*$/, "", s); sub(/[ \t]+$/, "", s) }
      gsub(/^["\x27]|["\x27]$/, "", s)
      if (s == "" || s ~ /^</ || s ~ /[<>]/) next
      print s
    }'
}

# validacao <pedido>: comando(s) de "Como validar", um por linha. Bloco de código; senão trechos `inline`.
validacao() {
  local B
  B="$(secao "$1" "Como validar" | awk '
    /^[ \t]*```/ { f = !f; next }
    f && $0 !~ /^[ \t]*(#|<|$)/ { print }')"
  if [ -z "$B" ]; then
    B="$(secao "$1" "Como validar" | grep -vE '^[ \t]*(```|<)' | grep -oE '`[^`]+`' | tr -d '`' | grep -vE '^[ \t]*<' || true)"
  fi
  printf '%s' "$B" | sed '/^[ \t]*$/d'
}

# no_permitido <caminho> <lista (uma por linha)>: 0 se o caminho está coberto pela lista.
no_permitido() {
  local F="$1" P
  while IFS= read -r P; do
    [ -z "$P" ] && continue
    P="${P#./}"
    case "$P" in
      */) [[ "$F" == "$P"* ]] && return 0 ;;
      *) [[ "$F" == "$P" ]] && return 0
         # shellcheck disable=SC2053
         [[ "$P" == *[\*\?\[]* ]] && [[ "$F" == $P ]] && return 0 ;;
    esac
  done <<< "$2"
  return 1
}

# modelos_do_papel <modelos.conf> <papel>: slugs do papel, um por linha, na ordem do arquivo.
modelos_do_papel() {
  awk -v p="$2" '$1 !~ /^#/ && $1 == p && $2 != "" { print $2 }' "$1" 2>/dev/null
}

# achados_graves_design <achados.json>: uma linha por achado grave de design/contrato/segurança ("arquivo:linha descrição").
# Só texto/lint/estilo fica de fora (esses vão ao reparo). Desliga com ROUTER_ESCALAR_GRAVE=0 (quem chama confere).
ACHADOS_DESIGN_RE='design|contrato|segur|autentic|autoriz|permiss|inje[cç]|vazamento|vaza |segredo|credencial|senha|token|schema|arquitet|breaking|incompat|idempot|race condition|concorr[eê]ncia|lgpd|sa[úu]de|api p[úu]blica'
achados_graves_design() {
  [ -f "$1" ] || return 0
  jq -r --arg re "$ACHADOS_DESIGN_RE" '(if type=="object" and (.achados|type)=="array" then .achados elif type=="array" then . else [] end)
    | map(select(type=="object" and .gravidade == "grave" and ((((.descricao // "") + " " + (.categoria // "") + " " + (.tipo // "")) | test($re; "i")))))
    | .[] | "\(.arquivo // "?"):\(.linha // 0) \(.descricao // "")" | .[0:200]' "$1" 2>/dev/null
}
# achados_graves <achados.json>: todos os graves (qualquer tipo), mesmo formato.
achados_graves_todos() {
  [ -f "$1" ] || return 0
  jq -r '(if type=="object" and (.achados|type)=="array" then .achados elif type=="array" then . else [] end)
    | map(select(type=="object" and .gravidade == "grave")) | .[] | "\(.arquivo // "?"):\(.linha // 0) \(.descricao // "")" | .[0:200]' "$1" 2>/dev/null
}
