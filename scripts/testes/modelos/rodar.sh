#!/usr/bin/env bash
# Testes do roteamento de modelos (override, evitar, fallback, esgotamento, .modelo, checagem de gratuidade).
# shellcheck disable=SC2034  # SAIDA e RC são lidos dentro de eval em checa()
# Usa um `claude` falso no PATH e HOME temporário: nenhuma chamada real, nenhum crédito gasto.
set -uo pipefail
AQUI="$(dirname "$(realpath "${BASH_SOURCE[0]}")")"
ROTEAR="$AQUI/../../rotear.sh"
CHECAR="$AQUI/../../checar-modelos.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
export HOME="$T/home"; mkdir -p "$HOME/.cache/multi-model-agent-router" "$T/bin" "$T/stub" "$T/repo"
export OPENROUTER_API_KEY="chave-falsa-de-teste" ROTEAR_ESPERA=0 STUB_DIR="$T/stub"
export PATH="$T/bin:$PATH"
M1=nvidia/nemotron-3-ultra-550b-a55b:free; M2=nvidia/nemotron-3.5-super-vl:free
M3=ficticio/construtor:free; M4=ficticio/outro:free
# conf própria do teste: não depende dos modelos escolhidos em scripts/modelos.conf
export ROTEAR_MODELOS_CONF="$T/modelos.conf"
printf 'construtor %s\nconstrutor %s\nrevisor %s\nrevisor %s\nrevisor %s\n' "$M3" "$M2" "$M1" "$M3" "$M4" > "$ROTEAR_MODELOS_CONF"

# claude falso: comportamento por modelo em $STUB_DIR/<slug com / -> _>: ok | cota | indisp | falha
cat > "$T/bin/claude" <<'STUB'
#!/usr/bin/env bash
while [ $# -gt 0 ]; do [ "$1" = "--model" ] && { M="$2"; break; }; shift; done
echo "$M" >> "$STUB_DIR/chamadas"
C="$(cat "$STUB_DIR/${M//\//_}" 2>/dev/null || echo ok)"
case "$C" in
  ok) printf '{"result":"feito por %s","num_turns":1}\n' "$M" ;;
  cota) echo "API Error: 429 rate limit exceeded" >&2; exit 1 ;;
  indisp) echo "400 model is unavailable for free" >&2; exit 1 ;;
  falha) echo "erro qualquer" >&2; exit 1 ;;
  degraded) echo "API Error: 400 Function id 'x': DEGRADED function cannot be invoked" >&2; exit 1 ;;
  safety503) echo "API Error: 503 content safety screening is temporarily unavailable" >&2; exit 1 ;;
  mencao) echo '{"result":"return 503; estado degraded","num_turns":1}' ;;
esac
STUB
chmod +x "$T/bin/claude"
cd "$T/repo" && git init -q . && echo "# pedido" > pedido.md

# cache de modelos "frescos" e todos grátis (a checagem lê daqui; sem rede)
cache() { # cache <slug-não-grátis ou vazio>
  jq -n --arg ruim "${1:-}" --argjson ids "$(printf '%s\n' $M1 $M2 $M3 $M4 | jq -R . | jq -s .)" \
    '{data:[$ids[]|{id:., pricing:{prompt:(if .==$ruim then "0.001" else "0" end),completion:"0"}}]}' \
    > "$HOME/.cache/multi-model-agent-router/modelos.json"
}
cache ""

OK=0; FALHAS=0
unset_stub() { rm -f "$T"/stub/*; : > "$T/stub/chamadas"; rm -rf "$T/repo/.router"; }
checa() { # checa <descrição> <condição shell>
  if eval "$2"; then echo "ok   - $1"; OK=$((OK + 1)); else echo "FALHA - $1"; FALHAS=$((FALHAS + 1)); fi
}
rodar() { SAIDA="$(bash "$ROTEAR" pedido.md "$1" 2>&1)"; RC=$?; }
chamadas() { tr '\n' ' ' < "$T/stub/chamadas"; }

unset_stub; rodar construtor
checa "padrão: usa o 1º do papel, exit 0" '[ $RC -eq 0 ] && [ "$(chamadas)" = "$M3 " ]'
checa "grava .router/pedido.modelo" '[ "$(cat .router/pedido.modelo)" = "$M3" ]'
checa "telemetria traz o modelo" 'tail -n1 "$HOME/.cache/multi-model-agent-router/tel.jsonl" | jq -e --arg m "$M3" ".modelo==\$m and .codigo==0" >/dev/null'

unset_stub; ROTEAR_MODELO=$M4 rodar construtor
checa "override: usa o slug indicado" '[ $RC -eq 0 ] && [ "$(chamadas)" = "$M4 " ] && [ "$(cat .router/pedido.modelo)" = "$M4" ]'

unset_stub; echo cota > "$T/stub/${M4//\//_}"; ROTEAR_MODELO=$M4 rodar construtor
checa "override com cota: fallback pelos do papel" '[ $RC -eq 0 ] && [ "$(chamadas)" = "$M4 $M3 " ] && grep -q "^fallback: $M4 -> $M3 (cota" <<< "$SAIDA"'

unset_stub; ROTEAR_EVITAR=$M3 rodar construtor
checa "evitar: pula o slug" '[ $RC -eq 0 ] && [ "$(chamadas)" = "$M2 " ]'

unset_stub; ROTEAR_EVITAR=$M1 rodar revisor
checa "revisor evita o autor, usa o seguinte" '[ $RC -eq 0 ] && [ "$(chamadas)" = "$M3 " ]'

unset_stub; echo cota > "$T/stub/${M3//\//_}"; rodar construtor
checa "fallback por cota: 1 chamada só no modelo, depois o próximo" '[ $RC -eq 0 ] && [ "$(chamadas)" = "$M3 $M2 " ] && grep -q "^fallback: $M3 -> $M2 (cota" <<< "$SAIDA" && [ "$(cat .router/pedido.modelo)" = "$M2" ]'

unset_stub; echo indisp > "$T/stub/${M3//\//_}"; rodar construtor
checa "fallback por 'unavailable for free'" '[ $RC -eq 0 ] && [ "$(chamadas)" = "$M3 $M2 " ] && grep -q "^fallback: $M3 -> $M2 (modelo indispon" <<< "$SAIDA"'

for MODO in degraded safety503; do
  unset_stub; echo "$MODO" > "$T/stub/${M3//\//_}"; rodar construtor
  checa "fallback por $MODO" '[ $RC -eq 0 ] && [ "$(chamadas)" = "$M3 $M2 " ] && grep -q "^fallback: $M3 -> $M2 (modelo indispon" <<< "$SAIDA"'
done

unset_stub; echo mencao > "$T/stub/${M3//\//_}"; rodar construtor
checa "resposta que cita 503/degraded não dispara fallback" '[ $RC -eq 0 ] && [ "$(chamadas)" = "$M3 " ]'

unset_stub; echo cota > "$T/stub/${M3//\//_}"; echo indisp > "$T/stub/${M2//\//_}"; rodar construtor
checa "esgotamento de todos: exit 3, sem .modelo" '[ $RC -eq 3 ] && [ "$(chamadas)" = "$M3 $M2 " ] && [ ! -e .router/pedido.modelo ]'

unset_stub; echo falha > "$T/stub/${M3//\//_}"; rodar construtor
checa "falha comum: 2 tentativas no mesmo modelo, exit 2, sem fallback" '[ $RC -eq 2 ] && [ "$(chamadas)" = "$M3 $M3 " ]'

unset_stub; cache "$M3"; rodar construtor
checa "checagem: slug não grátis é pulado" '[ $RC -eq 0 ] && [ "$(chamadas)" = "$M2 " ] && grep -q "pulando $M3" <<< "$SAIDA"'
cache ""

unset_stub; rodar xyz
checa "papel inválido: exit 1" '[ $RC -eq 1 ]'

# revisor não pode editar: confere os argumentos que chegam ao claude
cat > "$T/bin/claude" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$@" > "$STUB_DIR/args"
echo '{"result":"revisado"}'
STUB
unset_stub; rodar revisor
checa "revisor: nega Edit/Write e não libera Write" '[ $RC -eq 0 ] && grep -qx "Write" "$T/stub/args" && grep -qx "Edit" "$T/stub/args" && ! grep -E "^Read,Write" "$T/stub/args"'

# checar-modelos.sh
cache ""; SAIDA="$(bash "$CHECAR")"; RC=$?
checa "checar: tudo grátis, exit 0, ≤12 linhas" '[ $RC -eq 0 ] && [ "$(wc -l <<< "$SAIDA")" -le 12 ]'
cache "$M3"; SAIDA="$(bash "$CHECAR" construtor)"; RC=$?
checa "checar: papel com 1 grátis ainda exit 0 e mostra ❌" '[ $RC -eq 0 ] && grep -q "❌" <<< "$SAIDA"'
printf 'x %s\n' "$M3" > "$T/conf"
SAIDA="$(ROTEAR_MODELOS_CONF="$T/conf" bash "$CHECAR" x)"; RC=$?
checa "checar: papel sem nenhum grátis, exit 1" '[ $RC -eq 1 ]'

echo "---- $OK ok, $FALHAS falhas"
[ "$FALHAS" -eq 0 ]
