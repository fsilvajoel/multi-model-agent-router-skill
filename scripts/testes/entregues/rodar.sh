#!/usr/bin/env bash
# Teste do registro de entregas (lib-entregues.sh + hook router_edit_guard.py). Sem rede, sem modelo.
set -uo pipefail
AQUI="$(cd "$(dirname "$0")/../../.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
falhas=0
checa() { if eval "$2"; then echo "  ok   $1"; else echo "  FAIL $1"; falhas=$((falhas+1)); fi; }
mkdir -p "$T/code" && cd "$T/code" || exit 1
git init -q proj && cd proj && git config user.email t@t && git config user.name t
mkdir src && echo 'a=1' > src/a.py && echo 'b=1' > src/b.py && git add . && git commit -qm base
git worktree add -q -b router/lote1 "$T/code/proj-wt"
cd "$T/code/proj-wt" && echo 'a=2' > src/a.py && git commit -qam worker
. "$AQUI/scripts/lib-entregues.sh"
registrar_entregues lote1 HEAD
checa "registro gravado na raiz principal" '[ "$(cat "$T/code/proj/.router/entregues/lote1.txt")" = src/a.py ]'
H="$AQUI/hooks/router_edit_guard.py"
run() { printf '%s' "$1" | ROUTER_CODE_ROOT="$T/code" python3 -I "$H"; }
EDIT_A="{\"tool_name\":\"Edit\",\"cwd\":\"$T/code/proj-wt\",\"tool_input\":{\"file_path\":\"$T/code/proj-wt/src/a.py\"}}"
EDIT_B="{\"tool_name\":\"Edit\",\"cwd\":\"$T/code/proj-wt\",\"tool_input\":{\"file_path\":\"$T/code/proj-wt/src/b.py\"}}"
checa "editar arquivo entregue: nega" 'run "$EDIT_A" | grep -q "\"permissionDecision\": \"deny\""'
checa "editar outro arquivo pequeno: libera" '[ -z "$(run "$EDIT_B")" ]'
limpar_entregues lote1
checa "após limpar o registro: libera" '[ -z "$(run "$EDIT_A")" ]'
registrar_entregues lote1 HEAD
mkdir -p "$T/code/proj-wt/.router" && echo "$T/code/proj/.router/cota.json" > "$T/code/proj-wt/.router/fallback-exit3"
echo '{"status":"cota"}' > "$T/code/proj/.router/cota.json"
checa "fallback-exit3 com cota: libera" '[ -z "$(run "$EDIT_A")" ]'
rm -f "$T/code/proj-wt/.router/fallback-exit3"
checa "sem fallback: nega de novo" 'run "$EDIT_A" | grep -q deny'
echo "$([ "$falhas" -eq 0 ] && echo PASSOU || echo "FALHARAM: $falhas")"
exit "$falhas"
