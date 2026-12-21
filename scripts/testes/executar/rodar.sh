#!/usr/bin/env bash
# Testes do executar.sh e do despachar.sh com repositório temporário e scripts falsos. Não chama modelo nem lê .env.
set -uo pipefail
AQUI="$(dirname "$(realpath "${BASH_SOURCE[0]}")")"
EXECUTAR="$AQUI/../../executar.sh"
DESPACHAR="$AQUI/../../despachar.sh"
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
FALHAS=0; N=0
ok() { N=$((N+1)); echo "  ok   $1"; }
ko() { N=$((N+1)); FALHAS=$((FALHAS+1)); echo "  FAIL $1"; }
checa() { if eval "$2"; then ok "$1"; else ko "$1"; fi; }

# ---------- falsos ----------
# prox <tipo> <tarefa>: próximo código da sequência FAKE_<TIPO>_SEQ_<tarefa> ou FAKE_<TIPO>_SEQ (padrão 0).
cat > "$TMP/lib-falso.sh" <<'LIB'
prox() {
  local K="$FAKE_EST/$2.$1.n" I V S
  I=$(( $(cat "$K" 2>/dev/null || echo 0) + 1 )); echo "$I" > "$K"
  V="FAKE_${1^^}_SEQ_$2"; S="${!V:-}"; [ -z "$S" ] && { V="FAKE_${1^^}_SEQ"; S="${!V:-}"; }
  read -r -a A <<< "$S"
  if [ "${#A[@]}" -eq 0 ]; then echo 0; elif [ "$I" -le "${#A[@]}" ]; then echo "${A[$((I-1))]}"; else echo "${A[-1]}"; fi
}
tarefa() { local B; B="$(basename "$1" .md)"; echo "${B%-corr[0-9]*}"; }
LIB
cat > "$TMP/rotear.sh" <<'F'
#!/usr/bin/env bash
. "$FAKE_LIB"; T="$(tarefa "$1")"
echo "rotear $(basename "$1" .md) $2" >> "$FAKE_EST/chamadas.$T"
mkdir "$FAKE_EST/ativo.$T.$$"
ls -d "$FAKE_EST"/ativo.* | wc -l >> "$FAKE_EST/concorrencia"
sleep "${FAKE_SLEEP:-0}"; rmdir "$FAKE_EST/ativo.$T.$$"
C="$(prox rotear "$T")"
[ "$C" -eq 0 ] || exit "$C"
mkdir -p src
if [ "$2" = reparador ]; then
  [ "${FAKE_RUIM_PERSISTE:-0}" = 1 ] || echo corrigido > "src/$T.txt"
else
  if [ "${FAKE_RUIM:-0}" = 1 ]; then echo RUIM > "src/$T.txt"; else echo "conteudo $T" > "src/$T.txt"; fi
  echo fora > fora.txt
  echo "fake/modelo-a" > ".router/$T.modelo"
fi
echo '{"validacao":"ok"}'
F
cat > "$TMP/auditar.sh" <<'F'
#!/usr/bin/env bash
. "$FAKE_LIB"; T="$(tarefa "$1")"
echo "auditar" >> "$FAKE_EST/chamadas.$T"
C="$(prox auditar "$T")"
[ "$C" -eq 0 ] && echo "AUDITORIA $T: OK" || echo "AUDITORIA $T: FALHOU"; [ "$C" -eq 1 ] && echo "❌ validação falhou (código 1)"
echo "RISCO: ${FAKE_RISCO:-baixo} (x)"
exit "$C"
F
cat > "$TMP/reparar.sh" <<'F'
#!/usr/bin/env bash
. "$FAKE_LIB"; T="$(tarefa "$1")"
echo "reparar CAUSA=$(printf '%s' "${CAUSA:-}" | head -n 1)" >> "$FAKE_EST/chamadas.$T"
C="$(prox reparar "$T")"; [ "$C" -eq 0 ] && echo reparado > "src/$T.txt"
exit "$C"
F
cat > "$TMP/revisar.sh" <<'F'
#!/usr/bin/env bash
. "$FAKE_LIB"; T="$(tarefa "$1")"
echo "revisar base=${REVISAR_BASE:-}" >> "$FAKE_EST/chamadas.$T"
[ "${FAKE_CALIB:-0}" = 1 ] && echo "CALIBRANDO 3/10"
C="$(prox revisar "$T")"
[ "$C" -eq 1 ] && echo '{"veredito":"reprovado","achados":[{"gravidade":"grave","arquivo":"src/x.txt","linha":3,"descricao":"falta validar entrada"},{"gravidade":"menor","arquivo":"a","linha":1,"descricao":"estilo"}]}' > ".router/$T.achados.json"
exit "$C"
F
cat > "$TMP/tel-nota.sh" <<'F'
#!/usr/bin/env bash
echo "telnota $*" >> "$FAKE_EST/chamadas.$1"
F
chmod +x "$TMP"/*.sh
export FAKE_LIB="$TMP/lib-falso.sh"
export EXEC_ROTEAR_BIN="$TMP/rotear.sh" EXEC_AUDITAR_BIN="$TMP/auditar.sh" EXEC_REPARAR_BIN="$TMP/reparar.sh"
export EXEC_REVISAR_BIN="$TMP/revisar.sh" EXEC_TELNOTA_BIN="$TMP/tel-nota.sh"

novo_repo() { # $1 = nome; repo com main e hook pre-commit que recusa "RUIM" e conta execuções
  local R="$TMP/$1"
  mkdir -p "$R/src"; git -C "$R" init -q -b main
  git -C "$R" config user.email t@t; git -C "$R" config user.name t
  echo base > "$R/src/base.txt"; git -C "$R" add .; git -C "$R" commit -qm base
  cat > "$R/.git/hooks/pre-commit" <<'H'
#!/bin/sh
echo x >> "$FAKE_EST/hook"
if git diff --cached --name-only | xargs -r cat | grep -q RUIM; then echo "hook: RUIM no commit" >&2; exit 1; fi
H
  chmod +x "$R/.git/hooks/pre-commit"
  echo "$R"
}
pedido() { # $1 = repo, $2 = tarefa, $3 = linha Commit (opcional), $4 = arquivo da lista (padrão src/<tarefa>.txt)
  mkdir -p "$1/.router"
  {
    echo "# Pedido: $2"
    echo "Papel: construtor"
    [ -n "${3:-}" ] && echo "Commit: $3"
    echo; echo "## Objetivo"; echo "Criar o arquivo."
    echo; echo "## Pode criar ou alterar (só estes)"; echo "- \`${4:-src/$2.txt}\`"
    echo; echo "## Como validar"; echo '```bash'; echo "test -f ${4:-src/$2.txt}"; echo '```'
  } > "$1/.router/$2.md"
  echo "$1/.router/$2.md"
}
novo_est() { export FAKE_EST="$TMP/est-$1"; mkdir -p "$FAKE_EST"; }
roda() { # roda executar.sh; OUT = stdout, RC = código, J = última linha JSON
  OUT="$(bash "$EXECUTAR" "$@" 2>&1)"; RC=$?; J="$(printf '%s\n' "$OUT" | tail -n 1)"
}
jf() { printf '%s' "$J" | jq -r "$1"; }
cham() { cat "$FAKE_EST/chamadas.$1" 2>/dev/null; }

echo "1) caminho feliz"
novo_est 1; R="$(novo_repo r1)"; P="$(pedido "$R" t1 "feat(x): add t1")"
cd "$R" || exit 1
roda "$P"
WT="$R-wt-router-t1"
checa "exit 0, status pronto" "[ $RC -eq 0 ] && [ \"\$(jf .status)\" = pronto ]"
checa "JSON válido com campos do contrato" "printf '%s' \"\$J\" | jq -e 'has(\"tarefa\") and has(\"branch\") and has(\"commit\") and has(\"worktree\") and has(\"modelo\") and has(\"arquivos\") and has(\"linhas\") and has(\"risco\") and has(\"revisao\") and has(\"ler_diff\") and has(\"segundos\") and (has(\"motivo\")|not)' >/dev/null"
checa "≤ 6 linhas de progresso + JSON" "[ \$(printf '%s\n' \"\$OUT\" | wc -l) -le 7 ]"
checa "commit só com src/t1.txt (sem fora.txt nem .router/)" "[ \"\$(git -C '$R' show --name-only --format= router/t1)\" = src/t1.txt ]"
checa "mensagem e Co-Authored-By" "git -C '$R' log -1 --format=%B router/t1 | head -n 1 | grep -qx 'feat(x): add t1' && git -C '$R' log -1 --format=%B router/t1 | grep -qx 'Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>'"
checa "commit do JSON = HEAD da branch" "[ \"\$(jf .commit)\" = \"\$(git -C '$R' rev-parse router/t1)\" ]"
checa "modelo, branch, worktree, linhas, revisão" "[ \"\$(jf .modelo)\" = fake/modelo-a ] && [ \"\$(jf .branch)\" = router/t1 ] && [ \"\$(jf .worktree)\" = '$WT' ] && [ \"\$(jf .linhas)\" = '+1 -0' ] && [ \"\$(jf .arquivos)\" = 1 ] && [ \"\$(jf .revisao)\" = aprovado ] && [ \"\$(jf .ler_diff)\" = false ]"
checa "resultado.json no worktree e no repo" "cmp -s '$WT/.router/t1.resultado.json' '$R/.router/t1.resultado.json'"
checa "ordem: rotear → auditar → revisar(base) → telnota" "[ \"\$(cham t1 | paste -sd'|')\" = 'rotear t1 construtor|auditar|revisar base=$(git -C "$R" rev-parse main)|telnota t1 0 nao nao' ]"
checa "fora.txt continua só no worktree, main intacta" "[ -f '$WT/fora.txt' ] && [ \"\$(git -C '$R' rev-list --count main)\" = 1 ]"
checa "sem .env no worktree" "[ ! -e '$WT/.env' ]"

echo "2) gate falha → reparo ok (Commit padrão)"
novo_est 2; R="$(novo_repo r2)"; P="$(pedido "$R" t2)"
export FAKE_AUDITAR_SEQ="1 0"
roda "$P" --repo "$R"; unset FAKE_AUDITAR_SEQ
checa "pronto" "[ $RC -eq 0 ] && [ \"\$(jf .status)\" = pronto ]"
checa "reparar recebeu a saída do auditar como CAUSA" "cham t2 | grep -q '^reparar CAUSA=AUDITORIA t2: FALHOU'"
checa "auditar 2x" "[ \$(cham t2 | grep -c '^auditar') -eq 2 ]"
checa "mensagem padrão feat: t2" "[ \"\$(git -C '$R' log -1 --format=%s router/t2)\" = 'feat: t2' ]"
checa "conteúdo reparado commitado" "[ \"\$(git -C '$R' show router/t2:src/t2.txt)\" = reparado ]"

echo "3) gate falha e reparo esgota → falhou_gate"
novo_est 3; R="$(novo_repo r3)"; P="$(pedido "$R" t3)"
FAKE_AUDITAR_SEQ="1" FAKE_REPARAR_SEQ="6" roda "$P" --repo "$R"
checa "exit 1, falhou_gate com motivo, sem commit" "[ $RC -eq 1 ] && [ \"\$(jf .status)\" = falhou_gate ] && [ -n \"\$(jf .motivo)\" ] && [ \"\$(git -C '$R' rev-list --count router/t3)\" = 1 ]"

echo "4) revisão reprovada → correção → aprovada (calibrando)"
novo_est 4; R="$(novo_repo r4)"; P="$(pedido "$R" t4 "fix: t4")"
FAKE_REVISAR_SEQ="1 0" FAKE_CALIB=1 roda "$P" --repo "$R"
checa "pronto, revisão aprovada" "[ $RC -eq 0 ] && [ \"\$(jf .status)\" = pronto ] && [ \"\$(jf .revisao)\" = aprovado ]"
checa "reparador recebeu pedido com o achado grave (sem o menor)" "cham t4 | grep -q '^rotear t4-corr1 reparador' && grep -q 'falta validar entrada' '$R-wt-router-t4/.router/t4-corr1.md' && ! grep -q estilo '$R-wt-router-t4/.router/t4-corr1.md'"
checa "revisar 2x, auditar 2x" "[ \$(cham t4 | grep -c '^revisar') -eq 2 ] && [ \$(cham t4 | grep -c '^auditar') -eq 2 ]"
checa "calibrando → ler_diff true e tel-nota leu_diff sim" "[ \"\$(jf .ler_diff)\" = true ] && cham t4 | grep -qx 'telnota t4 0 nao sim'"
checa "commit com conteúdo corrigido" "[ \"\$(git -C '$R' show router/t4:src/t4.txt)\" = corrigido ]"

echo "5) revisão reprovada 2x → falhou_revisao"
novo_est 5; R="$(novo_repo r5)"; P="$(pedido "$R" t5)"
FAKE_REVISAR_SEQ="1" roda "$P" --repo "$R"
checa "exit 1, falhou_revisao, sem commit" "[ $RC -eq 1 ] && [ \"\$(jf .status)\" = falhou_revisao ] && [ \"\$(jf .revisao)\" = reprovado ] && [ \"\$(git -C '$R' rev-list --count router/t5)\" = 1 ]"

echo "6) cota"
novo_est 6; R="$(novo_repo r6)"; P="$(pedido "$R" t6)"
FAKE_ROTEAR_SEQ="3" roda "$P" --repo "$R"
checa "exit 3, status cota, sem commit, sem auditar" "[ $RC -eq 3 ] && [ \"\$(jf .status)\" = cota ] && [ \"\$(git -C '$R' rev-list --count router/t6)\" = 1 ] && ! cham t6 | grep -q auditar"

echo "7) hook pre-commit recusa sempre → falhou_hook"
novo_est 7; R="$(novo_repo r7)"; P="$(pedido "$R" t7)"
FAKE_RUIM=1 FAKE_RUIM_PERSISTE=1 roda "$P" --repo "$R"
checa "exit 1, falhou_hook com motivo do hook" "[ $RC -eq 1 ] && [ \"\$(jf .status)\" = falhou_hook ] && jf .motivo | grep -q RUIM"
checa "hook rodou 2x (nunca pulado), 1 correção" "[ \$(wc -l < '$FAKE_EST/hook') -eq 2 ] && [ \$(cham t7 | grep -c '^rotear t7-corr1 reparador') -eq 1 ]"
checa "sem commit novo e índice limpo" "[ \"\$(git -C '$R' rev-list --count router/t7)\" = 1 ] && [ -z \"\$(git -C '$R-wt-router-t7' diff --cached --name-only)\" ]"
checa "executar.sh não usa --no-verify nem desliga hooks" "! grep -qE -- 'no-verify|hooksPath|LEFTHOOK=0|HUSKY=0' '$EXECUTAR' '$DESPACHAR'"

echo "8) hook recusa, correção resolve → pronto"
novo_est 8; R="$(novo_repo r8)"; P="$(pedido "$R" t8)"
FAKE_RUIM=1 roda "$P" --repo "$R"
checa "pronto após corrigir hook" "[ $RC -eq 0 ] && [ \"\$(jf .status)\" = pronto ] && [ \"\$(git -C '$R' show router/t8:src/t8.txt)\" = corrigido ]"

echo "9) retomada de worktree existente"
novo_est 9; R="$(novo_repo r9)"; P="$(pedido "$R" t9)"
FAKE_AUDITAR_SEQ="2 0" roda "$P" --repo "$R"
checa "1ª: ambiente (exit 1), worktree fica" "[ $RC -eq 1 ] && [ \"\$(jf .status)\" = ambiente ] && [ -d '$R-wt-router-t9' ]"
FAKE_AUDITAR_SEQ="2 0" roda "$P" --repo "$R"
checa "2ª: retoma, não chama o worker de novo, pronto" "[ $RC -eq 0 ] && [ \"\$(jf .status)\" = pronto ] && [ \$(cham t9 | grep -c '^rotear') -eq 1 ] && printf '%s' \"\$OUT\" | grep -q retomando"
C1="$(jf .commit)"; NCH=$(cham t9 | wc -l)
roda "$P" --repo "$R"
checa "3ª: idempotente (mesmo commit, nenhuma chamada)" "[ $RC -eq 0 ] && [ \"\$(jf .commit)\" = '$C1' ] && [ \$(cham t9 | wc -l) -eq $NCH ]"

echo "10) revisar.sh ausente → pulada; .env.test copiado, .env não"
novo_est 10; R="$(novo_repo r10)"; P="$(pedido "$R" t10)"
echo "X=1" > "$R/.env.test"; touch "$R/.env"
EXEC_REVISAR_BIN="$TMP/nao-existe.sh" roda "$P" --repo "$R"
checa "pronto, revisao pulada, ler_diff true" "[ $RC -eq 0 ] && [ \"\$(jf .revisao)\" = pulada ] && [ \"\$(jf .ler_diff)\" = true ]"
checa ".env.test copiado, .env ausente" "[ -f '$R-wt-router-t10/.env.test' ] && [ ! -e '$R-wt-router-t10/.env' ]"
FAKE_REVISAR_SEQ="7" roda "$(pedido "$R" t10b src/t10b.txt)" --repo "$R"
checa "revisar exit 7 → pulada, não bloqueia" "[ $RC -eq 0 ] && [ \"\$(jf .revisao)\" = pulada ]"

echo "11) pedido inválido"
roda "$TMP/nao-existe.md"
checa "exit 1, ambiente" "[ $RC -eq 1 ] && [ \"\$(jf .status)\" = ambiente ]"

echo "12) despachar: 3 pedidos em paralelo (um com sem vaga na 1ª)"
novo_est 12; R="$(novo_repo r12)"
mkdir -p "$TMP/lote"
for T in d1 d2 d3; do P="$(pedido "$R" "$T" "feat: $T")"; mv "$P" "$TMP/lote/"; done
cd "$R" || exit 1
OUT="$(FAKE_SLEEP=2 FAKE_ROTEAR_SEQ_d3="4 0" DESPACHAR_ESPERA=1 bash "$DESPACHAR" "$TMP/lote" 2>&1)"; RC=$?
while IFS= read -r L; do echo "     | $L"; done <<< "$OUT"
checa "exit 0, 3 prontas" "[ $RC -eq 0 ] && printf '%s' \"\$OUT\" | grep -q 'TOTAL: 3 pronta(s), 0 falha(s)'"
checa "saída compacta (≤ 6 linhas, com o aviso de baseline)" "[ \$(printf '%s\n' \"\$OUT\" | wc -l) -le 6 ]"
LOTE="$(find "$R/.router" -maxdepth 1 -name 'lote-*.json' | head -n 1)"
checa "lote-<data>.json com 3 JSONs prontos" "[ -n '$LOTE' ] && [ \"\$(jq '[.[] | select(.status==\"pronto\")] | length' '$LOTE')\" = 3 ]"
checa "rodou em paralelo (3 workers ao mesmo tempo)" "[ \"\$(sort -n '$FAKE_EST/concorrencia' | tail -n 1)\" -ge 3 ]"
checa "sem vaga → nova tentativa (d3 rotear 2x)" "[ \$(cham d3 | grep -c '^rotear') -eq 2 ]"
checa "3 branches com 1 commit cada" "for B in d1 d2 d3; do [ \"\$(git -C '$R' rev-list --count router/\$B)\" = 2 ] || exit 1; done"

echo "13) despachar: listas cruzadas abortam"
novo_est 13; R="$(novo_repo r13)"
P1="$(pedido "$R" c1 "" src/comum.txt)"; P2="$(pedido "$R" c2 "" src/)"; P3="$(pedido "$R" c3)"
OUT="$(bash "$DESPACHAR" "$P1" "$P2" "$P3" --repo "$R" 2>&1)"; RC=$?
checa "exit 2, diz quais se cruzam" "[ $RC -eq 2 ] && printf '%s' \"\$OUT\" | grep -q 'c1 × c2: src/comum.txt' && printf '%s' \"\$OUT\" | grep -q 'c2 × c3'"
checa "nada executado (sem worktree)" "[ ! -e '$R-wt-router-c1' ] && [ ! -e '$R-wt-router-c3' ] && [ ! -e '$FAKE_EST/chamadas.c1' ]"

echo "14) despachar: plano .md (expandir.sh real) → diretório gerado"
novo_est 14; R="$(novo_repo r14)"
cat > "$R/lote.plano.md" <<'PL'
# Lote: lote-p
Contexto: Teste.

## p1
objetivo: Criar o arquivo p1 com conteúdo fixo de teste.
arquivos: src/p1.txt
criterios:
- o arquivo existe e contém texto fixo
validar: test -f src/p1.txt
PL
cd "$R" || exit 1
OUT="$(EXPANDIR_CTX7_BIN=/nao/existe EXPANDIR_CACHE="$TMP/cache" bash "$DESPACHAR" lote.plano.md 2>&1)"; RC=$?
checa "exit 0, 1 pronta, pedido gerado em .router/lote-p/" "[ $RC -eq 0 ] && printf '%s' \"\$OUT\" | grep -q 'TOTAL: 1 pronta(s), 0 falha(s)' && [ -f .router/lote-p/p1.md ] && printf '%s' \"\$OUT\" | grep -q '^OK lote lote-p'"
checa "branch router/p1 criada" "git rev-parse -q --verify router/p1 >/dev/null"
printf '# Lote: ruim\n\n## x\nobjetivo: sem o resto\n' > ruim.plano.md
OUT="$(bash "$DESPACHAR" ruim.plano.md 2>&1)"; RC=$?
checa "plano inválido: exit 2 com a mensagem do expandir, nada executado" "[ $RC -eq 2 ] && printf '%s' \"\$OUT\" | grep -q 'ABORTADO: expandir.sh falhou' && printf '%s' \"\$OUT\" | grep -qi 'arquivos' && [ ! -e '$R-wt-router-x' ]"
checa "pedido .md comum continua valendo" "[ -f .router/lote-p/p1.md ] && OUT=\"\$(bash '$DESPACHAR' .router/lote-p/p1.md 2>&1)\" && printf '%s' \"\$OUT\" | grep -q 'TOTAL: 1 pronta(s)'"

echo "15) despachar: triagem das falhas (claude falso)"
cat > "$TMP/claude" <<'F'
#!/usr/bin/env bash
cat > /dev/null
echo '{"tarefa":"x","causa_raiz":"gate falhou","categoria":"bug_modelo","acao":"reparar","ajuste_sugerido":"corrigir o tipo em a.ts"}'
F
chmod +x "$TMP/claude"
novo_est 15; R="$(novo_repo r15)"; mkdir -p "$TMP/lote15"
P="$(pedido "$R" f1 "feat: f1")"; mv "$P" "$TMP/lote15/"; P="$(pedido "$R" f2 "feat: f2")"; mv "$P" "$TMP/lote15/"
cd "$R" || exit 1
OUT="$(TRIAR_CLAUDE_BIN="$TMP/claude" FAKE_AUDITAR_SEQ_f1="1" FAKE_REPARAR_SEQ_f1="6" bash "$DESPACHAR" "$TMP/lote15" 2>&1)"; RC=$?
checa "exit 1, 1 pronta e 1 falha" "[ $RC -eq 1 ] && printf '%s' \"\$OUT\" | grep -q 'TOTAL: 1 pronta(s), 1 falha(s)'"
checa "linha de triagem curta da tarefa falha + caminho" "printf '%s\n' \"\$OUT\" | grep -qx 'f1: bug_modelo → reparar: corrigir o tipo em a.ts' && printf '%s' \"\$OUT\" | grep -q '^triagens: .router/f1.triagem.json' && [ -s .router/f1.triagem.json ]"
checa "tarefa pronta não é triada" "[ ! -e .router/f2.triagem.json ]"
rm -f .router/f1.triagem.json
OUT="$(DESPACHAR_TRIAR=0 TRIAR_CLAUDE_BIN="$TMP/claude" FAKE_AUDITAR_SEQ_f1="1" FAKE_REPARAR_SEQ_f1="6" bash "$DESPACHAR" "$TMP/lote15/f1.md" 2>&1)"; RC=$?
checa "DESPACHAR_TRIAR=0 desliga" "[ $RC -eq 1 ] && ! printf '%s' \"\$OUT\" | grep -q 'triagens:' && [ ! -e .router/f1.triagem.json ]"

echo "16) comando de validação inexistente (127) → ambiente, sem reparador"
novo_est 16; R="$(novo_repo r16)"; P="$(pedido "$R" v1 "feat: v1")"
sed -i 's/^test -f src\/v1.txt$/comando-que-nao-existe-xyz --versao/' "$P"
cd "$R" || exit 1
OUT="$(bash "$AQUI/../../auditar.sh" "$P" 2>&1)"; RC=$?
checa "auditar.sh: exit 2 e 1ª linha com o comando" "[ $RC -eq 2 ] && [ \"\$(printf '%s\n' \"\$OUT\" | head -n 1)\" = 'comando de validação não encontrado: comando-que-nao-existe-xyz' ]"
cat > "$TMP/rotear-conta.sh" <<'F'
#!/usr/bin/env bash
echo chamou >> "$FAKE_EST/rotear-reparar"
F
chmod +x "$TMP/rotear-conta.sh"
OUT="$(ROTEAR_BIN="$TMP/rotear-conta.sh" bash "$AQUI/../../reparar.sh" "$P" 2>&1)"; RC=$?
checa "reparar.sh: exit 5, motivo claro, reparador não chamado" "[ $RC -eq 5 ] && printf '%s' \"\$OUT\" | grep -q 'comando de validação não encontrado: comando-que-nao-existe-xyz' && [ ! -e '$FAKE_EST/rotear-reparar' ]"
# executar.sh com o auditar real e o reparar contador
rm -rf "$R-wt-router-v1"; git -C "$R" worktree prune; git -C "$R" branch -D router/v1 >/dev/null 2>&1
OUT="$(EXEC_AUDITAR_BIN="$AQUI/../../auditar.sh" EXEC_REPARAR_BIN="$TMP/reparar.sh" bash "$EXECUTAR" "$P" --repo "$R" 2>&1)"; RC=$?; J="$(printf '%s\n' "$OUT" | tail -n 1)"
checa "executar.sh: exit 1, status ambiente, motivo do comando, sem reparar" "[ $RC -eq 1 ] && [ \"\$(jf .status)\" = ambiente ] && [ \"\$(jf .motivo)\" = 'comando de validação não encontrado: comando-que-nao-existe-xyz' ] && ! cham v1 | grep -q '^reparar'"

echo
echo "$((N-FALHAS))/$N passaram"
[ "$FALHAS" -eq 0 ]
