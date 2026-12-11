#!/usr/bin/env bash
# shellcheck disable=SC2015
# Testes do revisar.sh com rotear.sh falso e repo git temporário. Uso: bash rodar.sh
set -uo pipefail
AQUI="$(dirname "$(realpath "${BASH_SOURCE[0]}")")"
REV="$AQUI/../../revisar.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
export REVISAR_CACHE="$T/cache"
FALHAS=0
ok()  { echo "  ok: $1"; }
bad() { echo "  FALHOU: $1"; FALHAS=$((FALHAS + 1)); }

# rotear falso: FAKE_MODO=aprovado|reprovado|lixo|cota|cercado ; registra env/args em $FAKE_LOG
cat > "$T/rotear-falso.sh" <<'FK'
#!/usr/bin/env bash
echo "evitar=${ROTEAR_EVITAR:-} args=$*" >> "$FAKE_LOG"
case "$FAKE_MODO" in
  aprovado) echo '{"veredito":"aprovado","achados":[{"gravidade":"menor","arquivo":"a.ts","linha":2,"descricao":"nome fraco"}]}' ;;
  reprovado) printf 'Segue:\n```json\n{"veredito":"reprovado","achados":[{"gravidade":"grave","arquivo":"a.ts","linha":1,"descricao":"bug"}]}\n```\nfim\n' ;;
  lixo) echo 'não sei, parece bom' ;;
  cota) exit 3 ;;
esac
FK
export FAKE_LOG="$T/fake.log"

novo_repo() {
  R="$T/repo-$1"; mkdir -p "$R"; cd "$R" || exit 1
  git init -q -b main; git config user.email t@t; git config user.name t
  echo "base" > README.md; git add .; git commit -qm base
  git checkout -qb feat
  mkdir -p .router; echo muse > .router/tarefa.modelo
  cat > .router/tarefa.md <<'PD'
# Pedido: x
Papel: construtor

## Objetivo
Criar a.ts com função soma.

## Regras
- Tipagem forte.

## Pode criar ou alterar (só estes)
- a.ts

## Critérios de pronto
- [ ] soma funciona

## Como validar
```bash
true
```
PD
  echo "export const soma = (a: number, b: number): number => a + b;" > a.ts
  : > "$FAKE_LOG"
}
rodar() { FAKE_MODO="$1" REVISAR_ROTEAR_BIN="$T/rotear-falso.sh" bash "$REV" .router/tarefa.md > "$T/out" 2>&1; echo $?; }

echo "aprovado (so menor) -> 0, evitar=muse, diff com arquivo novo"
novo_repo a; C="$(rodar aprovado)"
[ "$C" = 0 ] && ok "exit 0" || bad "exit $C"
grep -q '^evitar=muse args=.router/tarefa-revisao.md revisor' "$FAKE_LOG" && ok "ROTEAR_EVITAR=autor e args" || bad "evitar/args: $(cat "$FAKE_LOG")"
grep -q '+export const soma' .router/tarefa-revisao.md && ok "pedido inclui arquivo novo" || bad "sem arquivo novo no pedido"
grep -q 'soma funciona' .router/tarefa-revisao.md && grep -q 'Tipagem forte' .router/tarefa-revisao.md && ok "criterios e regras copiados" || bad "criterios/regras"
[ -f .router/tarefa.achados.json ] && ok "achados.json gravado" || bad "sem achados.json"
grep -q 'CALIBRANDO 1/10' "$T/out" && ok "calibrando" || bad "sem CALIBRANDO"
[ "$(wc -l < "$REVISAR_CACHE/revisoes.jsonl")" = 1 ] && ok "revisoes.jsonl" || bad "jsonl"

echo "reprovado com JSON cercado -> 1"
novo_repo b; C="$(rodar reprovado)"
[ "$C" = 1 ] && ok "exit 1" || bad "exit $C"
grep -q 'grave a.ts:1 bug' "$T/out" && ok "lista grave" || bad "sem grave na saida"

echo "JSON invalido 2x -> 7"
novo_repo c; C="$(rodar lixo)"
[ "$C" = 7 ] && ok "exit 7" || bad "exit $C"
[ "$(wc -l < "$FAKE_LOG")" = 2 ] && ok "tentou 2 vezes" || bad "tentativas: $(wc -l < "$FAKE_LOG")"

echo "cota -> 3"
novo_repo d; C="$(rodar cota)"; [ "$C" = 3 ] && ok "exit 3" || bad "exit $C"

echo ".env no diff -> 8, modelo nao chamado"
novo_repo e; echo "X=1" > .env.local; git add -f .env.local; C="$(rodar aprovado)"
[ "$C" = 8 ] && ok "exit 8" || bad "exit $C"
[ ! -s "$FAKE_LOG" ] && ok "rotear nao chamado" || bad "rotear chamado"

echo "chave no diff -> 8"
novo_repo f; echo "const k = 'AKIAABCDEFGHIJKLMNOP';" >> a.ts; C="$(rodar aprovado)"
[ "$C" = 8 ] && ok "exit 8" || bad "exit $C"

echo ".env.test permitido"
novo_repo g; echo "X=1" > .env.test; git add -f .env.test; C="$(rodar aprovado)"
[ "$C" = 0 ] && ok "exit 0" || bad "exit $C"

echo "uso -> 2"
C="$(FAKE_MODO=x bash "$REV" /nao/existe.md >/dev/null 2>&1; echo $?)"; [ "$C" = 2 ] && ok "exit 2" || bad "exit $C"

echo
[ "$FALHAS" -eq 0 ] && echo "TODOS OS TESTES PASSARAM" || echo "$FALHAS FALHA(S)"
exit "$FALHAS"
