#!/usr/bin/env bash
# Testes do expandir.sh: repositório e projetos.md temporários, ctx7 falso. Não chama rede nem modelo.
# shellcheck disable=SC2016,SC2001,SC2034
set -uo pipefail
AQUI="$(dirname "$(realpath "${BASH_SOURCE[0]}")")"
SCR="$AQUI/../.."
EXP="$SCR/expandir.sh"
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
FALHAS=0; N=0
ok() { N=$((N+1)); echo "  ok   $1"; }
ko() { N=$((N+1)); FALHAS=$((FALHAS+1)); echo "  FAIL $1"; }
checa() { if eval "$2"; then ok "$1"; else ko "$1"; fi; }
# shellcheck source=/dev/null
. "$SCR/lib-pedido.sh"

REPO="$TMP/proj"; mkdir -p "$REPO/src" "$REPO/tests"; git -C "$REPO" init -q 2>/dev/null
cat > "$REPO/package.json" <<'J'
{"dependencies":{"zod":"^3.25.1","left-pad":"1.0.0"},"devDependencies":{"vitest":"~2.1.0"}}
J
cat > "$REPO/src/ref.ts" <<'T'
import { z } from 'zod';
export const Esquema = z.object({ id: z.string() });
export function criar(x: number): number { return x; }
T
cat > "$TMP/projetos.md" <<'P'
# Projetos

## Proj

- **Raiz:** `~/code/proj`
- **Idioma:** pt-BR em tudo.
- **Stack:** TypeScript.
- **Sensíveis:** `.env`, `docs/segredo.xlsx`, `docs/privado/`.
- **Regras que costumam escapar:**
  - nunca float para dinheiro;
  - sem any.
- **Validação:** `pnpm test`.

---
P
export EXPANDIR_PROJETOS="$TMP/projetos.md" EXPANDIR_CACHE="$TMP/cache" EXPANDIR_CTX7_BIN="$TMP/ctx7"

# ctx7 falso: conta chamadas
cat > "$TMP/ctx7" <<'F'
#!/usr/bin/env bash
echo "$*" >> "$CTX7_LOG"
case "$1" in
  library) echo '[{"id":"/colinhacks/zod","title":"Zod"}]' ;;
  docs) echo "# Zod docs falsos"; echo '```ts'; echo "z.object({})"; echo '```'; echo "## Secao" ;;
esac
F
chmod +x "$TMP/ctx7"; export CTX7_LOG="$TMP/ctx7.log"; : > "$CTX7_LOG"

plano_ok() {
cat > "$TMP/plano.md" <<'P'
# Lote: lote-a
Projeto: Proj
Contexto: Módulo de teste.
Segunda linha de contexto.

## tarefa-um
papel: construtor | commit: feat: cria esquema
objetivo: Criar o esquema de entrada com zod validando o id.
arquivos: src/a.ts, tests/a.test.ts
referencia: src/ref.ts
criterios:
- rejeita id vazio com erro claro
- aceita id string não vazia
validar: ls

## tarefa-dois
objetivo: Criar utilitário de formatação.
arquivos: src/b.ts
criterios:
- retorna string com duas casas decimais
validar: comando-inexistente-xyz --rodar
P
}

echo "== plano válido =="
plano_ok
OUT="$("$EXP" "$TMP/plano.md" --repo "$REPO" 2>&1)"; C=$?
echo "$OUT" | sed 's/^/    | /'
checa "exit 0" '[ $C -eq 0 ]'
checa "saída ≤ 8 linhas" '[ "$(echo "$OUT" | wc -l)" -le 8 ]'
D="$REPO/.router/lote-a"
checa "2 pedidos gerados" '[ -f "$D/tarefa-um.md" ] && [ -f "$D/tarefa-dois.md" ]'
P1="$D/tarefa-um.md"
LP="$(permitidos "$P1")"
checa "permitidos lê os 2 arquivos" '[ "$LP" = $'"'"'src/a.ts\ntests/a.test.ts'"'"' ]'
checa "validacao lê o comando" '[ "$(validacao "$P1")" = "ls" ]'
checa "validacao da tarefa-dois" '[ "$(validacao "$D/tarefa-dois.md")" = "comando-inexistente-xyz --rodar" ]'
checa "secao Objetivo" 'secao "$P1" "Objetivo" | grep -q "esquema de entrada"'
checa "secao Critérios com 2 itens" '[ "$(secao "$P1" "Critérios de pronto" | grep -c "^- \[ \]")" -eq 2 ]'
checa "secao Resposta final presente" 'secao "$P1" "Resposta final" | grep -q "validacao"'
checa "no_permitido cobre src/a.ts" 'no_permitido src/a.ts "$LP"'
checa "no_permitido recusa src/ref.ts" '! no_permitido src/ref.ts "$LP"'
checa "Papel/Commit no cabeçalho" 'sed -n 2,3p "$P1" | paste -sd"|" | grep -q "^Papel: construtor|Commit: feat: cria esquema$"'
checa "tarefa-dois usa padrões" 'sed -n 2,3p "$D/tarefa-dois.md" | paste -sd"|" | grep -q "^Papel: construtor|Commit: feat: tarefa-dois$"'
checa "campo Papel como o executar.sh lê" '[ "$(awk "BEGIN{IGNORECASE=1} /^##[ \t]/{exit} /^Papel:/{s=\$0; sub(/^[^:]*:[ \t]*/,\"\",s); print s; exit}" "$P1")" = construtor ]'
checa "regras do projeto copiadas" 'grep -q "nunca float para dinheiro" "$P1" && grep -q "Idioma: pt-BR" "$P1"'
checa "referência listada com assinatura" 'grep -q "src/ref.ts" "$P1" && grep -q "export const Esquema" "$P1"'
checa "ctx7 de zod no pedido" 'grep -q "Zod docs falsos" "$P1"'
checa "ctx7 não confunde secções (## do ctx7 prefixado)" '! grep -q "^## Secao" "$P1"'
checa "Pode criar ainda parseia com ctx7 dentro" '[ "$(permitidos "$P1" | wc -l)" -eq 2 ]'
checa "tarefa-dois sem lib: sem ctx7" 'grep -q "Nenhuma biblioteca" "$D/tarefa-dois.md"'
checa "aviso do comando inexistente" 'echo "$OUT" | grep -q "comando-inexistente-xyz"'

echo "== ctx7 stub com cache =="
CH_ANTES="$(grep -c . "$CTX7_LOG")"
rm -rf "$REPO/.router"
OUT="$("$EXP" "$TMP/plano.md" --repo "$REPO" 2>&1)"; C=$?
checa "segunda rodada exit 0" '[ $C -eq 0 ]'
checa "cache usado (sem novas chamadas)" '[ "$(grep -c . "$CTX7_LOG")" -eq "$CH_ANTES" ]'
checa "arquivo de cache criado" 'ls "$TMP/cache"/zod@3.25.1-*.md >/dev/null 2>&1'
checa "chamada docs usou --tag 3.25.1" 'grep -q "^docs /colinhacks/zod .* --tag 3.25.1" "$CTX7_LOG"'
checa "ctx7 reportado como usado" 'echo "$OUT" | grep -q "ctx7: usado"'

echo "== ctx7 ausente =="
rm -rf "$REPO/.router" "$TMP/cache"
OUT="$(EXPANDIR_CTX7_BIN="$TMP/nao-existe" "$EXP" "$TMP/plano.md" --repo "$REPO" 2>&1)"; C=$?
checa "exit 0 sem ctx7" '[ $C -eq 0 ]'
checa "pedido marca Context7 indisponível" 'grep -q "Context7: indisponível" "$REPO/.router/lote-a/tarefa-um.md"'
checa "resumo diz indisponível" 'echo "$OUT" | grep -q "indisponível"'

echo "== validações (nada gerado) =="
invalido() { # $1 descrição, $2 trecho esperado na saída; plano em $TMP/plano.md
  rm -rf "$TMP/o"; local O CC
  O="$("$EXP" "$TMP/plano.md" --repo "$REPO" --saida "$TMP/o" 2>&1)"; CC=$?
  if [ "$CC" -eq 1 ] && echo "$O" | grep -qiE "$2" && [ ! -e "$TMP/o" ]; then ok "$1"; else ko "$1 (exit $CC: $O)"; fi
}
plano_ok; sed -i 's#^arquivos: src/b.ts#arquivos: src/a.ts#' "$TMP/plano.md"
invalido "listas cruzadas" "cruzadas"
plano_ok; sed -i 's#retorna string com duas casas decimais#formata tudo corretamente sempre#' "$TMP/plano.md"
invalido "critério vago (corretamente)" "vago"
plano_ok; sed -i 's#retorna string com duas casas decimais#fica bom#' "$TMP/plano.md"
invalido "critério vago (bom / curto)" "vago|menos de 3"
plano_ok; sed -i 's#^- retorna string com duas casas decimais#- funciona#' "$TMP/plano.md"
invalido "critério com menos de 3 palavras" "menos de 3"
plano_ok; sed -i 's#^arquivos: src/b.ts#arquivos: src/b.ts, .env.local#' "$TMP/plano.md"
invalido ".env na lista" "sens"
plano_ok; sed -i 's#^referencia: src/ref.ts#referencia: config/chave.pem#' "$TMP/plano.md"
invalido "pem na referência" "sens"
plano_ok; sed -i 's#^arquivos: src/b.ts#arquivos: docs/privado/x.md#' "$TMP/plano.md"
invalido "sensível citado em projetos.md" "sens"
plano_ok; sed -i '/^validar: ls/d' "$TMP/plano.md"
invalido "falta validar" "falta validar"
plano_ok; sed -i '/^objetivo: Criar utilitário/d' "$TMP/plano.md"
invalido "falta objetivo" "falta objetivo"
plano_ok; sed -i 's#^arquivos: src/b.ts#arquivos: src/b.ts, .env.test#' "$TMP/plano.md"
rm -rf "$TMP/o"; "$EXP" "$TMP/plano.md" --repo "$REPO" --saida "$TMP/o" >/dev/null 2>&1
checa ".env.test é permitido" '[ -f "$TMP/o/tarefa-dois.md" ]'

echo "== uso =="
"$EXP" >/dev/null 2>&1; C=$?; checa "sem argumento: exit 2" '[ $C -eq 2 ]'
"$EXP" "$TMP/nao.md" >/dev/null 2>&1; C=$?; checa "plano inexistente: exit 2" '[ $C -eq 2 ]'

echo "== $N testes, $FALHAS falha(s) =="
[ "$FALHAS" -eq 0 ]
