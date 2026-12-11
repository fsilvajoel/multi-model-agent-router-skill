#!/usr/bin/env bash
# Testes do triar.sh com claude falso. Não chama modelo nem rede.
# shellcheck disable=SC2016,SC2001,SC2034
set -uo pipefail
AQUI="$(dirname "$(realpath "${BASH_SOURCE[0]}")")"
TRIAR="$AQUI/../../triar.sh"
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
FALHAS=0; N=0
ok() { N=$((N+1)); echo "  ok   $1"; }
ko() { N=$((N+1)); FALHAS=$((FALHAS+1)); echo "  FAIL $1"; }
checa() { if eval "$2"; then ok "$1"; else ko "$1"; fi; }

# claude falso: guarda argumentos e stdin; responde com cerca de markdown + JSON
cat > "$TMP/claude" <<'F'
#!/usr/bin/env bash
echo "$*" > "$FAKE_ARGS"
cat > "$FAKE_STDIN"
[ "${FAKE_FALHA:-0}" = 1 ] && { echo "boom" >&2; exit 1; }
printf 'Claro:\n```json\n{"tarefa":"x","causa_raiz":"teste falha por tipo","categoria":"bug_modelo","acao":"reparar","ajuste_sugerido":"corrigir o tipo em a.ts"}\n```\n'
F
chmod +x "$TMP/claude"
export TRIAR_CLAUDE_BIN="$TMP/claude" FAKE_ARGS="$TMP/args" FAKE_STDIN="$TMP/stdin"

REPO="$TMP/repo"; WT="$TMP/repo-wt-router-tar"; mkdir -p "$REPO/.router" "$WT/.router"
CHAVE="sk-or-v1-abcdef0123456789abcdef0123456789"
echo '{"tarefa":"tar","status":"falhou_gate","branch":"router/tar","commit":"","worktree":"'"$WT"'","modelo":"m","motivo":"validação falhou"}' > "$REPO/.router/tar.resultado.json"
echo '{"tarefa":"boa","status":"pronto","branch":"router/boa","commit":"abc"}' > "$REPO/.router/boa.resultado.json"
{
  echo "10:00 worker ok"
  echo "OPENROUTER_API_KEY=$CHAVE"
  echo "chamando com $CHAVE no header"
  echo "AWS AKIAABCDEFGHIJKLMNOP vazou"
  echo "-----BEGIN PRIVATE KEY-----"; echo "MIIEvQIBADANBgkqhkiG9w0BAQEFAASC"; echo "-----END PRIVATE KEY-----"
  echo "DB_PASSWORD=hunter2"
  echo "src/a.ts(3,1): error TS2322: Type 'string' is not assignable to type 'number'."
} > "$WT/.router/tar.exec.log"
echo "FAIL a.test.ts expected 1 got 2" > "$WT/.router/tar.audit.log"

echo "== falha com segredos =="
OUT="$("$TRIAR" "$REPO" 2>&1)"; C=$?
echo "$OUT" | sed 's/^/    | /'
checa "exit 0" '[ $C -eq 0 ]'
checa "saída ≤ 5 linhas" '[ "$(echo "$OUT" | wc -l)" -le 5 ]'
checa "stub recebeu o erro de tipo" 'grep -q "TS2322" "$FAKE_STDIN"'
checa "stub recebeu a saída da validação" 'grep -q "expected 1 got 2" "$FAKE_STDIN"'
checa "chave sk-or não chegou" '! grep -q "abcdef0123456789" "$FAKE_STDIN"'
checa "AKIA não chegou" '! grep -q "AKIAABCDEFGHIJKLMNOP" "$FAKE_STDIN"'
checa "chave privada não chegou" '! grep -q "MIIEvQIBADANBg" "$FAKE_STDIN"'
checa "linha PASSWORD= removida" '! grep -q "hunter2" "$FAKE_STDIN" && grep -q "\[removido\]" "$FAKE_STDIN"'
checa "chave não está nos argumentos" '! grep -q "abcdef0123456789" "$FAKE_ARGS"'
checa "flags: sem ferramentas, 1 turno, haiku" 'grep -q -- "--max-turns 1" "$FAKE_ARGS" && grep -q -- "--tools" "$FAKE_ARGS" && grep -q -- "--model haiku" "$FAKE_ARGS"'
checa "entrada ≤ 15 KB (+ moldura)" '[ "$(wc -c < "$FAKE_STDIN")" -le 16500 ]'
T="$REPO/.router/tar.triagem.json"
checa "triagem.json gravada" '[ -f "$T" ]'
checa "JSON do stub normalizado" '[ "$(jq -r "[.tarefa,.categoria,.acao]|join(\",\")" "$T")" = "tar,bug_modelo,reparar" ]'
checa "tarefa pronta não triada" '[ ! -f "$REPO/.router/boa.triagem.json" ]'

echo "== --modelo sonnet e arquivo único =="
"$TRIAR" "$REPO/.router/tar.resultado.json" --modelo sonnet >/dev/null 2>&1; C=$?
checa "arquivo único exit 0" '[ $C -eq 0 ]'
checa "modelo sonnet repassado" 'grep -q -- "--model sonnet" "$FAKE_ARGS"'

echo "== entrada grande é cortada =="
head -c 60000 /dev/zero | tr '\0' 'x' | fold -w 100 > "$WT/.router/tar.exec.log"
TRIAR_MAX_BYTES=5000 "$TRIAR" "$REPO" >/dev/null 2>&1
checa "corpo respeita TRIAR_MAX_BYTES" '[ "$(wc -c < "$FAKE_STDIN")" -le 6500 ]'

echo "== cota: triagem local =="
mkdir -p "$TMP/r2/.router"
echo '{"tarefa":"c1","status":"cota","motivo":"429"}' > "$TMP/r2/.router/c1.resultado.json"
rm -f "$FAKE_ARGS"
OUT="$("$TRIAR" "$TMP/r2" 2>&1)"; C=$?
checa "cota: exit 0 sem chamar o modelo" '[ $C -eq 0 ] && [ ! -f "$FAKE_ARGS" ]'
checa "cota: categoria cota gravada" '[ "$(jq -r .categoria "$TMP/r2/.router/c1.triagem.json")" = cota ]'

echo "== nada para triar =="
mkdir -p "$TMP/r3/.router"
echo '{"tarefa":"ok1","status":"pronto"}' > "$TMP/r3/.router/ok1.resultado.json"
"$TRIAR" "$TMP/r3" >/dev/null 2>&1; C=$?
checa "só prontas: exit 1" '[ $C -eq 1 ]'
mkdir -p "$TMP/r4"
"$TRIAR" "$TMP/r4" >/dev/null 2>&1; C=$?
checa "dir vazio: exit 1" '[ $C -eq 1 ]'

echo "== falha do modelo =="
FAKE_FALHA=1 "$TRIAR" "$REPO" >/dev/null 2>&1; C=$?
checa "modelo falha: exit 3" '[ $C -eq 3 ]'

echo "== mesclar (integ-*.json) =="
mkdir -p "$TMP/r5/.router"
echo '{"integracao":"router/x","status":"falhou","worktree":"","mescladas":["a"],"conflitos":["b"],"falhas":[],"validacao":{"ok":true,"etapa_falhou":"","reparada":false},"cota":false}' > "$TMP/r5/.router/integ-router_x.json"
echo "CONFLICT (content): Merge conflict in src/a.ts" > "$TMP/r5/.router/integ-router_x.log"
"$TRIAR" "$TMP/r5" >/dev/null 2>&1; C=$?
checa "integ falho triado" '[ $C -eq 0 ] && [ -f "$TMP/r5/.router/integ-router_x.triagem.json" ] && grep -q "Merge conflict" "$FAKE_STDIN"'

echo "== uso =="
"$TRIAR" >/dev/null 2>&1; C=$?; checa "sem argumento: exit 2" '[ $C -eq 2 ]'
"$TRIAR" "$REPO" --modelo opus >/dev/null 2>&1; C=$?; checa "modelo inválido: exit 2" '[ $C -eq 2 ]'

echo "== $N testes, $FALHAS falha(s) =="
[ "$FALHAS" -eq 0 ]
