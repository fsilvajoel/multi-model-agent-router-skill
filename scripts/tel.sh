#!/usr/bin/env bash
# Telemetria: acrescenta UMA linha JSON em ~/.cache/multi-model-agent-router/tel.jsonl.
# Uso: tel.sh <projeto> <pedido> <papel> <modelo> <slot> <tentativas> <codigo> <duracao_s> <bytes_pedido> <bytes_log> <linhas_stdout> [num_turns] [usage_json]
# Nunca grava conteúdo do pedido, chaves nem caminhos. Falha em silêncio (não pode quebrar o roteador).
set -u
DIR="$HOME/.cache/multi-model-agent-router"
mkdir -p "$DIR" 2>/dev/null || exit 0
command -v jq >/dev/null 2>&1 || exit 0
num() { case "${1:-}" in ''|*[!0-9]*) echo 0 ;; *) echo "$1" ;; esac; }
TURNS="${12:-}"; USAGE="${13:-}"
[ -n "$USAGE" ] && ! printf '%s' "$USAGE" | jq -e 'type=="object"' >/dev/null 2>&1 && USAGE=""
jq -nc --arg ts "$(date -Iseconds)" --arg projeto "${1:-}" --arg pedido "${2:-}" --arg papel "${3:-}" --arg modelo "${4:-}" \
  --argjson slot "$(num "${5:-}")" --argjson tentativas "$(num "${6:-}")" --argjson codigo "$(num "${7:-}")" \
  --argjson duracao_s "$(num "${8:-}")" --argjson bytes_pedido "$(num "${9:-}")" --argjson bytes_log "$(num "${10:-}")" \
  --argjson linhas_stdout "$(num "${11:-}")" --arg turns "$TURNS" --arg usage "$USAGE" \
  '{ts:$ts,projeto:$projeto,pedido:$pedido,papel:$papel,modelo:$modelo,slot:$slot,tentativas:$tentativas,codigo:$codigo,duracao_s:$duracao_s,bytes_pedido:$bytes_pedido,bytes_log:$bytes_log,linhas_stdout:$linhas_stdout}
   + (if $turns != "" then {num_turns:($turns|tonumber? // null)} else {} end)
   + (if $usage != "" then {usage:($usage|fromjson)} else {} end)' >> "$DIR/tel.jsonl" 2>/dev/null
exit 0
