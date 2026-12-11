#!/usr/bin/env bash
# Nota manual por tarefa (o script não vê rodadas do Claude nem leitura de diff).
# Uso: tel-nota.sh <nome> <rodadas_claude> <fallback_sonnet:sim|nao> <leu_diff:sim|nao>
if [ $# -ne 4 ] || ! [[ "$2" =~ ^[0-9]+$ ]] || ! [[ "$3" =~ ^(sim|nao)$ ]] || ! [[ "$4" =~ ^(sim|nao)$ ]]; then
  echo "uso: tel-nota.sh <nome> <rodadas_claude> <fallback_sonnet:sim|nao> <leu_diff:sim|nao>"; exit 1
fi
DIR="$HOME/.cache/multi-model-agent-router"; mkdir -p "$DIR"
jq -nc --arg ts "$(date -Iseconds)" --arg nome "$1" --argjson r "$2" --arg f "$3" --arg d "$4" \
  '{ts:$ts,nota:true,pedido:$nome,rodadas_claude:$r,fallback_sonnet:($f=="sim"),leu_diff:($d=="sim")}' >> "$DIR/tel.jsonl"
