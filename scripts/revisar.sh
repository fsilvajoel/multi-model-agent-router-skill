#!/usr/bin/env bash
# shellcheck disable=SC2015
# Revisor cruzado (Fase 2): um modelo diferente do autor revisa o diff da tarefa. Só lê, não edita.
# Uso: bash revisar.sh <pedido.md>   (rodar na raiz do worktree da tarefa)
# Env: REVISAR_BASE (base do diff; padrão: upstream ou main) | REVISAR_ROTEAR_BIN (troca o rotear.sh, p/ testes)
#      REVISAR_CACHE (dir do revisoes.jsonl; padrão ~/.cache/multi-model-agent-router)
# Saída: .router/<nome>-revisao.md (pedido), .router/<nome>.achados.json. Stdout <= 10 linhas.
# Códigos: 0 aprovado | 1 reprovado (>=1 grave) | 2 uso | 3 cota | 4 sem vaga | 5 rotear falhou (ambiente/worker)
#          7 resposta inválida 2x | 8 diff com .env/segredo (modelo NÃO chamado)
set -uo pipefail
DIR="$(dirname "$(realpath "${BASH_SOURCE[0]}")")"
# shellcheck source=/dev/null
. "$DIR/lib-pedido.sh"
ROTEAR="${REVISAR_ROTEAR_BIN:-$DIR/rotear.sh}"
MAXB=61440

PEDIDO="${1:-}"
[ -n "$PEDIDO" ] && [ -f "$PEDIDO" ] || { echo "uso: revisar.sh <pedido.md> (na raiz do worktree)"; exit 2; }
git rev-parse --verify -q HEAD >/dev/null 2>&1 || { echo "ERRO: rode num repositório git com ao menos um commit."; exit 2; }
PEDIDO="$(realpath "$PEDIDO")"
cd "$(git rev-parse --show-toplevel)" || exit 2
command -v python3 >/dev/null || { echo "ERRO: python3 ausente."; exit 2; }
NOME="$(basename "$PEDIDO" .md)"
mkdir -p .router
REQ=".router/${NOME}-revisao.md"
ACH=".router/${NOME}.achados.json"
SAIDA=".router/${NOME}.revisao.out"

# base do diff
BASE="${REVISAR_BASE:-}"
if [ -z "$BASE" ]; then
  BASE="$(git rev-parse --abbrev-ref --symbolic-full-name '@{u}' 2>/dev/null || true)"
  [ -n "$BASE" ] || BASE=main
fi
MB="$(git merge-base HEAD "$BASE" 2>/dev/null || true)"
AVISOS=()
if [ -z "$MB" ]; then MB=HEAD; AVISOS+=("base '$BASE' não encontrada; diff só das mudanças não commitadas"); fi

# arquivos: tocados (vs base + working tree) e novos não rastreados (.router/ ignorado)
mapfile -d '' TOCADOS < <({ git -c core.quotepath=off diff "$MB" --name-only --no-renames -z; git ls-files -o --exclude-standard -z; } | sort -zu)
LISTA="$(permitidos "$PEDIDO")"
NOVOS=()
while IFS= read -r -d '' U; do
  [[ "$U" == .router/* ]] && continue
  no_permitido "$U" "$LISTA" && NOVOS+=("$U")
done < <(git ls-files -o --exclude-standard -z)

# diff (sem .router/)
DIFF_FILE="$(mktemp)"; trap 'rm -f "$DIFF_FILE"' EXIT
{
  git -c core.quotepath=off diff "$MB" --no-color --no-renames -- . ':(exclude).router'
  for U in "${NOVOS[@]}"; do
    [ -f "$U" ] && grep -Iq . "$U" 2>/dev/null || continue
    printf 'diff --git a/%s b/%s\nnew file\n--- /dev/null\n+++ b/%s\n' "$U" "$U" "$U"
    sed 's/^/+/' "$U"
  done
} > "$DIFF_FILE"

# segurança: .env* (exceto .env.test) ou padrão de chave -> aborta sem chamar modelo
for F in "${TOCADOS[@]}"; do
  [ -n "$F" ] && [[ "$F" != .router/* ]] || continue
  B="${F##*/}"
  if [[ "$B" == .env || "$B" == .env.* ]] && [ "$B" != .env.test ]; then
    echo "ABORTADO (8): diff toca arquivo de ambiente: $F. Modelo não foi chamado."; exit 8
  fi
done
if grep -Eq 'sk-or-|sk-[A-Za-z0-9_-]{20,}|BEGIN [A-Z ]*PRIVATE KEY|AKIA[0-9A-Z]{16}' "$DIFF_FILE"; then
  echo "ABORTADO (8): diff contém padrão de chave/segredo. Modelo não foi chamado."; exit 8
fi

TAM="$(wc -c < "$DIFF_FILE")"
if [ "$TAM" -gt "$MAXB" ]; then
  head -c "$MAXB" "$DIFF_FILE" > "$DIFF_FILE.cut" && mv "$DIFF_FILE.cut" "$DIFF_FILE"
  AVISOS+=("diff cortado em ${MAXB} de ${TAM} bytes; o revisor não viu o resto")
fi

# pedido de revisão
{
  echo "# Pedido: Revisão cruzada de $NOME"
  echo "Papel: revisor"
  echo
  echo "Você só LÊ e julga. Não edite arquivos, não rode comandos que alterem algo. Nunca leia nem imprima .env ou chaves."
  echo
  echo "## Objetivo da tarefa"; secao "$PEDIDO" "Objetivo"
  echo; echo "## Critérios de pronto"; secao "$PEDIDO" "Critérios de pronto"
  echo; echo "## Regras do projeto (do pedido original)"
  secao "$PEDIDO" "Contexto mínimo"; secao "$PEDIDO" "Regras"
  echo; echo "## Diff da tarefa"
  [ "${#AVISOS[@]}" -gt 0 ] && printf 'AVISO: %s\n' "${AVISOS[@]}"
  echo '```diff'; cat "$DIFF_FILE"; echo; echo '```'
  cat <<'CHK'

## Checklist (verifique cada item contra o diff)
- Bug de lógica (condição errada, off-by-one, erro engolido, caso de borda).
- Critério de pronto não atendido.
- Teste que não testa nada ou com asserção fraca (sempre verdadeira, só "não lança").
- Segurança: segredo no código, injeção, falha de autenticação/autorização.
- Tipagem fraca (any, cast forçado, @ts-ignore, anotação ausente).
- Regra do projeto violada.
- Código morto ou sobra de debug.
Grave = quebra critério, bug, segurança ou teste falso. O resto é menor. Não invente achado: sem evidência no diff, não relate.

## Resposta final
Responda SÓ com uma linha JSON, nada além (sem markdown em volta):
{"veredito":"aprovado|reprovado","achados":[{"gravidade":"grave|menor","arquivo":"","linha":0,"descricao":""}]}
Reprovado se houver ao menos um achado grave; aprovado se não houver.
CHK
} > "$REQ"

AUTOR=""
[ -f ".router/${NOME}.modelo" ] && AUTOR="$(head -n1 ".router/${NOME}.modelo" | tr -d '[:space:]')"
[ -n "$AUTOR" ] || AVISOS+=("autor desconhecido (.router/${NOME}.modelo ausente): revisão não é garantidamente cruzada")

# extrai e valida o JSON do veredito; imprime JSON normalizado
extrair() {
  python3 -I - "$1" <<'PY'
import json, sys
t = open(sys.argv[1], errors="replace").read()
dec = json.JSONDecoder()
for i, c in enumerate(t):
    if c != "{": continue
    try: o, _ = dec.raw_decode(t[i:])
    except ValueError: continue
    if isinstance(o, dict) and o.get("veredito") in ("aprovado", "reprovado") and isinstance(o.get("achados"), list):
        a = [x for x in o["achados"] if isinstance(x, dict)]
        for x in a:
            x["gravidade"] = "grave" if x.get("gravidade") == "grave" else "menor"
        o["achados"] = a
        print(json.dumps(o, ensure_ascii=False)); sys.exit(0)
sys.exit(1)
PY
}

OK=0
for _ in 1 2; do
  ROTEAR_EVITAR="$AUTOR" bash "$ROTEAR" "$REQ" revisor > "$SAIDA" 2>&1
  COD=$?
  case "$COD" in
    0) ;;
    3) echo "COTA: modelos de revisão esgotados (rotear exit 3). Log: .router/${NOME}.log"; exit 3 ;;
    4) echo "SEM VAGA: rotear exit 4. Tente depois."; exit 4 ;;
    *) echo "ERRO: rotear falhou (exit $COD). Log: .router/${NOME}.log"; exit 5 ;;
  esac
  if extrair "$SAIDA" > "$ACH"; then OK=1; break; fi
  rm -f "$ACH"
done
[ "$OK" -eq 1 ] || { echo "RESPOSTA INVÁLIDA (7): sem JSON de veredito após 2 tentativas. Saída: $SAIDA"; exit 7; }

read -r VER NG NM < <(python3 -I -c '
import json,sys
o=json.load(open(sys.argv[1])); a=o["achados"]
g=sum(1 for x in a if x["gravidade"]=="grave")
print(o["veredito"], g, len(a)-g)' "$ACH")
# veredito efetivo segue os achados graves
[ "$NG" -gt 0 ] && VER=reprovado || VER=aprovado

# calibração
CACHE="${REVISAR_CACHE:-$HOME/.cache/multi-model-agent-router}"
mkdir -p "$CACHE"; JL="$CACHE/revisoes.jsonl"
N=0; [ -f "$JL" ] && N="$(wc -l < "$JL")"
REVISOR=""
[ -f ".router/${NOME}-revisao.modelo" ] && REVISOR="$(head -n1 ".router/${NOME}-revisao.modelo" | tr -d '[:space:]')"
[ -n "$REVISOR" ] || REVISOR=desconhecido
python3 -I -c '
import json,sys,datetime
print(json.dumps({"data":datetime.datetime.now().astimezone().isoformat(timespec="seconds"),"tarefa":sys.argv[1],"revisor":sys.argv[2],"autor":sys.argv[3],"veredito":sys.argv[4],"graves":int(sys.argv[5]),"menores":int(sys.argv[6])},ensure_ascii=False))' \
  "$NOME" "$REVISOR" "$AUTOR" "$VER" "$NG" "$NM" >> "$JL"
N=$((N + 1))

{
  echo "REVISÃO $NOME: ${VER^^} (graves: $NG, menores: $NM)"
  python3 -I -c '
import json,sys
for x in [x for x in json.load(open(sys.argv[1]))["achados"] if x["gravidade"]=="grave"][:5]:
    print("  grave %s:%s %s" % (x.get("arquivo",""), x.get("linha",0), str(x.get("descricao",""))[:150].replace("\n"," ")))' "$ACH"
  for A in "${AVISOS[@]}"; do echo "  aviso: $A"; done
  [ "$N" -lt 10 ] && echo "CALIBRANDO $N/10: Claude deve ler o diff inteiro e comparar"
  echo "achados: $ACH"
} | head -n 10
[ "$NG" -gt 0 ] && exit 1 || exit 0
