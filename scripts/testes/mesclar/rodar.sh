#!/usr/bin/env bash
# shellcheck disable=SC2034  # OUT e RC são lidos dentro de checa (eval)
# Testes do mesclar.sh com repositório temporário e reparador falso. Não chama modelo.
set -uo pipefail
AQUI="$(dirname "$(realpath "${BASH_SOURCE[0]}")")"
MESCLAR="$AQUI/../../mesclar.sh"
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
FALHAS=0; N=0
ok() { N=$((N+1)); echo "  ok   $1"; }
ko() { N=$((N+1)); FALHAS=$((FALHAS+1)); echo "  FAIL $1"; }
checa() { if eval "$2"; then ok "$1"; else ko "$1"; fi; }

# reparador falso: registra CAUSA e o pedido; "conserta" criando fix.txt (cwd = worktree)
cat > "$TMP/reparar-falso.sh" <<'FALSO'
#!/usr/bin/env bash
echo "$CAUSA" > "$MESCLAR_TESTE_LOG.causa"
cp "$1" "$MESCLAR_TESTE_LOG.pedido"
echo conserto > fix.txt
exit "${FALSO_RC:-0}"
FALSO
chmod +x "$TMP/reparar-falso.sh"
export MESCLAR_REPARAR_BIN="$TMP/reparar-falso.sh"

novo_repo() { # $1 = nome; cria repo com main e branches a (a.txt), b (b.txt), c (conflita com a em shared.txt)
  local R="$TMP/$1"
  mkdir -p "$R"; git -C "$R" init -q -b main
  git -C "$R" config user.email t@t; git -C "$R" config user.name t
  echo base > "$R/shared.txt"; git -C "$R" add .; git -C "$R" commit -qm base
  local B f
  for B in a b c; do
    git -C "$R" checkout -q -b "router/$B" main
    case "$B" in a) f=a.txt; echo a > "$R/shared.txt" ;; b) f=b.txt ;; c) f=c.txt; echo c > "$R/shared.txt" ;; esac
    echo "$B" > "$R/$f"; git -C "$R" add .; git -C "$R" commit -qm "feat $B"
  done
  git -C "$R" checkout -q main
  echo "$R"
}
export MESCLAR_TESTE_LOG="$TMP/fake"

echo "1) duas branches sem conflito + validação ok"
R="$(novo_repo t1)"; cd "$R" || exit 1
OUT="$(bash "$MESCLAR" --integracao integ/um --validar "test -f a.txt && test -f b.txt" router/a router/b 2>&1)"; RC=$?
checa "exit 0" "[ $RC -eq 0 ]"
checa "saída <=12 linhas" "[ \$(printf '%s\n' \"\$OUT\" | wc -l) -le 12 ]"
checa "duas mescladas" "[ \$(printf '%s\n' \"\$OUT\" | grep -c '✅ router/') -eq 2 ]"
WT="${R}-wt-integ-integ-um"
checa "worktree criada" "[ -d '$WT' ]"
checa "main intacta" "[ ! -f '$R/a.txt' ] && [ \"\$(git -C '$R' symbolic-ref --short HEAD)\" = main ] && [ \"\$(git -C '$R' rev-list --count main)\" = 1 ]"
checa "merge --no-ff com trailer" "git -C '$WT' log -1 --format=%B | grep -q 'Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>' && [ \$(git -C '$WT' log --merges --oneline | wc -l) -eq 2 ]"
checa "json ok" "jq -e '.status==\"ok\" and (.mescladas|length)==2' '$R/.router/integ-integ-um.json' > /dev/null"
checa "reuso da worktree (idempotente)" "bash '$MESCLAR' --integracao integ/um --validar true router/a > /dev/null 2>&1"

echo "2) branch conflitante: aborta e segue"
R="$(novo_repo t2)"; cd "$R" || exit 1
OUT="$(bash "$MESCLAR" --integracao integ/dois --validar "test -f b.txt" router/a router/c router/b 2>&1)"; RC=$?
WT="${R}-wt-integ-integ-dois"
checa "exit 1" "[ $RC -eq 1 ]"
checa "conflito reportado com arquivo" "printf '%s\n' \"\$OUT\" | grep -q '❌ router/c: conflito: shared.txt'"
checa "b mesclada depois do conflito" "[ -f '$WT/b.txt' ] && [ ! -f '$WT/c.txt' ]"
checa "worktree sem merge pendente" "[ -z \"\$(git -C '$WT' status --porcelain)\" ] && ! git -C '$WT' rev-parse -q --verify MERGE_HEAD"
checa "json lista conflito" "jq -e '.status==\"falhou\" and .conflitos==[\"router/c\"]' '$R/.router/integ-integ-dois.json' > /dev/null"

echo "3) validação falha -> reparo ok -> revalida"
R="$(novo_repo t3)"; cd "$R" || exit 1
OUT="$(bash "$MESCLAR" --integracao integ/tres --validar "echo FALHA-XYZ >&2; test -f fix.txt" router/a router/b 2>&1)"; RC=$?
WT="${R}-wt-integ-integ-tres"
checa "exit 0" "[ $RC -eq 0 ]"
checa "linha de reparo" "printf '%s\n' \"\$OUT\" | grep -q 'ok após reparo'"
checa "commit fix com trailer" "git -C '$WT' log -1 --format=%B | grep -q '^fix: integração integ/tres' && git -C '$WT' log -1 --format=%B | grep -q 'Co-Authored-By: Claude Opus 5.5'"
checa "CAUSA recebeu a falha" "grep -q FALHA-XYZ '$TMP/fake.causa'"
checa "pedido lista arquivos tocados e comando" "grep -q '\`a.txt\`' '$TMP/fake.pedido' && grep -q '\`b.txt\`' '$TMP/fake.pedido' && grep -q 'test -f fix.txt' '$TMP/fake.pedido' && grep -q '^## Pode criar ou alterar' '$TMP/fake.pedido'"
checa ".router/integ-*.md existe" "[ -f '$R/.router/integ-integ-tres.md' ]"
checa "worktree limpa" "[ -z \"\$(git -C '$WT' status --porcelain)\" ]"

echo "3b) reparo sem cota => exit 3"
R="$(novo_repo t3b)"; cd "$R" || exit 1
FALSO_RC=3 bash "$MESCLAR" --integracao integ/cota --validar "test -f fix.txt" router/a > /dev/null 2>&1; RC=$?
checa "exit 3" "[ $RC -eq 3 ]"

echo "4) hook recusando: reporta falha sem burlar"
R="$(novo_repo t4)"; cd "$R" || exit 1
printf '#!/bin/sh\necho hook-recusou-merge >&2\nexit 1\n' > "$R/.git/hooks/pre-merge-commit"; chmod +x "$R/.git/hooks/pre-merge-commit"
OUT="$(bash "$MESCLAR" --integracao integ/hook --validar true router/a 2>&1)"; RC=$?
WT="${R}-wt-integ-integ-hook"
checa "exit 1" "[ $RC -eq 1 ]"
checa "reporta merge recusado" "printf '%s\n' \"\$OUT\" | grep -q '❌ router/a: merge recusado'"
checa "nada mesclado e sem estado pendente" "[ ! -f '$WT/a.txt' ] && ! git -C '$WT' rev-parse -q --verify MERGE_HEAD && [ -z \"\$(git -C '$WT' status --porcelain)\" ]"
rm "$R/.git/hooks/pre-merge-commit"
echo "4b) hook pre-commit recusando o commit do conserto"
R="$(novo_repo t4b)"; cd "$R" || exit 1
printf '#!/bin/sh\necho hook-recusou-commit >&2\nexit 1\n' > "$R/.git/hooks/pre-commit"; chmod +x "$R/.git/hooks/pre-commit"
OUT="$(bash "$MESCLAR" --integracao integ/hook2 --validar "test -f fix.txt" router/a 2>&1)"; RC=$?
WT="${R}-wt-integ-integ-hook2"
checa "exit 1" "[ $RC -eq 1 ]"
checa "reporta commit recusado" "printf '%s\n' \"\$OUT\" | grep -q 'commit recusado'"
checa "sem commit de fix" "! git -C '$WT' log --format=%s | grep -q '^fix:'"

echo "5) uso e proteção"
bash "$MESCLAR" > /dev/null 2>&1; checa "sem args: exit 2" "[ $? -eq 2 ]"
bash "$MESCLAR" --integracao main router/a > /dev/null 2>&1; checa "integração=main: exit 2" "[ $? -eq 2 ]"
R="$(novo_repo t5)"; cd "$R" || exit 1
bash "$MESCLAR" --integracao integ/x --validar true router/nao-existe > "$TMP/x.out" 2>&1; RC=$?
checa "branch inexistente: exit 1" "[ $RC -eq 1 ] && grep -q inexistente '$TMP/x.out'"

echo "6) detecção por package.json (sem validar)"
R="$(novo_repo t6)"; cd "$R" || exit 1
git checkout -q -b router/pkg main
printf '{"name":"x","version":"1.0.0","scripts":{"test":"test -f a.txt","build":"true"}}\n' > package.json
git add .; git commit -qm pkg; git checkout -q main
bash "$MESCLAR" --integracao integ/pkg router/a router/pkg > "$TMP/pkg.out" 2>&1; RC=$?
checa "exit 0 com etapas test build" "[ $RC -eq 0 ] && grep -q 'ok (test build)' '$TMP/pkg.out'"

echo
echo "$((N-FALHAS))/$N passaram"
[ "$FALHAS" -eq 0 ]
