#!/usr/bin/env bash
# Confere se os slugs de modelos.conf ainda existem e são grátis na API pública do OpenRouter (sem chave).
# Uso: checar-modelos.sh [papel]            -> ✅/❌ por slug (≤12 linhas); exit 1 se algum papel ficou sem grátis
#      checar-modelos.sh --ruins <papel>    -> só os slugs ❌ do papel (um por linha); sempre exit 0 (uso do rotear.sh)
# Cache: ~/.cache/multi-model-agent-router/modelos.json (6 h). API fora do ar: usa cache velho ou segue sem checar (exit 0).
set -uo pipefail
AQUI="$(dirname "$(realpath "${BASH_SOURCE[0]}")")"
# shellcheck source=lib-pedido.sh
. "$AQUI/lib-pedido.sh"
CONF="${ROTEAR_MODELOS_CONF:-$AQUI/modelos.conf}"
DIR="$HOME/.cache/multi-model-agent-router"
CACHE="$DIR/modelos.json"
MODO=""; if [ "${1:-}" = "--ruins" ]; then MODO="ruins"; shift; fi
ALVO="${1:-}"

[ -f "$CONF" ] || { echo "ERRO: $CONF não existe."; exit 1; }
mkdir -p "$DIR"
if [ ! -s "$CACHE" ] || [ -n "$(find "$CACHE" -mmin +360 2>/dev/null)" ]; then
  TMP="$(mktemp "$DIR/modelos.XXXXXX")"
  if curl -fsS -m 10 https://openrouter.ai/api/v1/models -o "$TMP" 2>/dev/null && jq -e '(.data|length) > 0' "$TMP" >/dev/null 2>&1; then
    mv "$TMP" "$CACHE"
  else
    rm -f "$TMP"
  fi
fi
if [ ! -s "$CACHE" ] || ! jq -e '(.data|length) > 0' "$CACHE" >/dev/null 2>&1; then
  [ -z "$MODO" ] && echo "⚠️ API de modelos não respondeu e não há cache: sem checagem."
  exit 0
fi

# Grátis = existe na API com preço de prompt e de completion iguais a 0.
gratis() { jq -e --arg id "$1" '[.data[]|select(.id==$id)|select(((.pricing.prompt//"1")|tonumber)==0 and ((.pricing.completion//"1")|tonumber)==0)]|length>0' "$CACHE" >/dev/null 2>&1; }

PAPEIS="$ALVO"
[ -z "$PAPEIS" ] && PAPEIS="$(awk '$1 !~ /^#/ && $2 != "" {print $1}' "$CONF" | awk '!v[$0]++')"
RC=0
for P in $PAPEIS; do
  SLUGS="$(modelos_do_papel "$CONF" "$P")"
  if [ -z "$SLUGS" ]; then [ -z "$MODO" ] && echo "❌ papel '$P' não existe em modelos.conf"; RC=1; continue; fi
  BONS=0
  while IFS= read -r S; do
    if gratis "$S"; then BONS=$((BONS + 1)); [ -z "$MODO" ] && echo "✅ $P $S grátis"
    else [ -n "$MODO" ] && echo "$S" || echo "❌ $P $S não existe ou não é mais grátis"; fi
  done <<< "$SLUGS"
  if [ "$BONS" -eq 0 ]; then RC=1; [ -z "$MODO" ] && echo "❌ papel $P SEM modelo grátis"; fi
done
[ -n "$MODO" ] && exit 0
exit "$RC"
