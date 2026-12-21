#!/usr/bin/env bash
# Expande um PLANO curto (docs/plano.md) em pedidos completos (docs/modelo-pedido.md).
# Uso: bash expandir.sh <plano.md> [--saida <dir>] [--repo <dir>]
#   Saída padrão: <repo>/.router/<lote>/<tarefa>.md. Nada é gerado se o plano for inválido.
# Códigos: 0 ok | 1 plano inválido | 2 uso
# Env: EXPANDIR_CTX7_BIN (padrão ctx7), EXPANDIR_PROJETOS (padrão docs/projetos.md),
#      EXPANDIR_CACHE (padrão ~/.cache/multi-model-agent-router/ctx7).
# Só lê o plano, os manifestos e os arquivos de referência (nunca .env nem chaves).
# shellcheck disable=SC2016,SC2015
set -uo pipefail
AQUI="$(dirname "$(realpath "${BASH_SOURCE[0]}")")"
PROJETOS="${EXPANDIR_PROJETOS:-$AQUI/../docs/projetos.md}"
CTX7="${EXPANDIR_CTX7_BIN:-ctx7}"
CACHE="${EXPANDIR_CACHE:-$HOME/.cache/multi-model-agent-router/ctx7}"
# shellcheck source=/dev/null
. "$AQUI/lib-pedido.sh"

uso() { echo "uso: expandir.sh <plano.md> [--saida <dir>] [--repo <dir>]"; exit 2; }
PLANO=""; SAIDA=""; REPO=""
while [ $# -gt 0 ]; do
  case "$1" in
    --saida) [ $# -ge 2 ] || uso; SAIDA="$2"; shift 2 ;;
    --repo) [ $# -ge 2 ] || uso; REPO="$2"; shift 2 ;;
    -h|--help) uso ;;
    -*) uso ;;
    *) [ -z "$PLANO" ] || uso; PLANO="$1"; shift ;;
  esac
done
[ -n "$PLANO" ] && [ -f "$PLANO" ] || { echo "ERRO: plano inexistente: ${PLANO:-<vazio>}"; uso; }
command -v jq >/dev/null 2>&1 || { echo "ERRO: jq ausente"; exit 1; }
if [ -z "$REPO" ]; then REPO="$(git rev-parse --show-toplevel 2>/dev/null || pwd)"; fi
[ -d "$REPO" ] || { echo "ERRO: repo inexistente: $REPO"; exit 2; }
REPO="$(cd "$REPO" && pwd)"

ERROS=(); AVISOS=()
erro() { ERROS+=("$1"); }

trim() { local s="$1"; s="${s#"${s%%[![:space:]]*}"}"; s="${s%"${s##*[![:space:]]}"}"; printf '%s' "$s"; }

# ---------- parse do plano ----------
LOTE=""; PROJ_PLANO=""; CONTEXTO_LOTE=""
TAREFAS=()
declare -A T_papel=() T_commit=() T_objetivo=() T_arquivos=() T_referencia=() T_criterios=() T_validar=()
CUR=""; CAMPO=""; EM_CAB=1; CAB_CAMPO=""
add_campo() { # $1 tarefa, $2 campo, $3 texto: concatena (listas por vírgula, critérios por linha, resto por espaço)
  local t="$1" c="$2" v="$3"
  case "$c" in
    criterios) T_criterios[$t]+="${T_criterios[$t]:+$'\n'}$v" ;;
    arquivos) T_arquivos[$t]+="${T_arquivos[$t]:+,}$v" ;;
    referencia) T_referencia[$t]+="${T_referencia[$t]:+,}$v" ;;
    objetivo) T_objetivo[$t]+="${T_objetivo[$t]:+ }$v" ;;
    validar) T_validar[$t]+="${T_validar[$t]:+ }$v" ;;
    papel) T_papel[$t]="$v" ;;
    commit) T_commit[$t]="$v" ;;
  esac
}
while IFS= read -r LINHA || [ -n "$LINHA" ]; do
  LINHA="${LINHA%$'\r'}"
  if [[ "$LINHA" =~ ^##[[:space:]]+(.+)$ ]]; then
    EM_CAB=0; CUR="$(trim "${BASH_REMATCH[1]}")"; CAMPO=""
    TAREFAS+=("$CUR"); continue
  fi
  if [ "$EM_CAB" -eq 1 ]; then
    if [[ "$LINHA" =~ ^#[[:space:]]*[Ll]ote:[[:space:]]*(.+)$ ]]; then LOTE="$(trim "${BASH_REMATCH[1]}")"; CAB_CAMPO=""
    elif [[ "$LINHA" =~ ^[Pp]rojeto:[[:space:]]*(.*)$ ]]; then PROJ_PLANO="$(trim "${BASH_REMATCH[1]}")"; CAB_CAMPO=""
    elif [[ "$LINHA" =~ ^[Pp]reflight:[[:space:]]*(.*)$ ]]; then CAB_CAMPO=""   # lido pelo despachar.sh
    elif [[ "$LINHA" =~ ^[Cc]ontexto:[[:space:]]*(.*)$ ]]; then CONTEXTO_LOTE="$(trim "${BASH_REMATCH[1]}")"; CAB_CAMPO=ctx
    elif [ -z "$(trim "$LINHA")" ]; then CAB_CAMPO=""
    elif [ "$CAB_CAMPO" = ctx ]; then CONTEXTO_LOTE+=" $(trim "$LINHA")"
    fi
    continue
  fi
  [ -n "$(trim "$LINHA")" ] || continue
  if [[ "$LINHA" =~ ^([[:alpha:]]+):[[:space:]]*(.*)$ ]]; then
    K="${BASH_REMATCH[1],,}"; V="$(trim "${BASH_REMATCH[2]}")"
    case "$K" in critérios) K=criterios ;; referência|referencias|referências) K=referencia ;; esac
    case "$K" in
      papel|commit|objetivo|arquivos|referencia|criterios|validar)
        CAMPO="$K"
        if [ "$K" = papel ] && [[ "$V" =~ ^(.*[^[:space:]])[[:space:]]*\|[[:space:]]*[Cc]ommit:[[:space:]]*(.*)$ ]]; then
          add_campo "$CUR" papel "$(trim "${BASH_REMATCH[1]}")"; add_campo "$CUR" commit "$(trim "${BASH_REMATCH[2]}")"
        elif [ -n "$V" ]; then add_campo "$CUR" "$K" "$V"; fi
        continue ;;
    esac
  fi
  if [[ "$LINHA" =~ ^[[:space:]]*[-*][[:space:]]+(.*)$ ]]; then
    B="$(trim "${BASH_REMATCH[1]}")"; B="${B#\[ \] }"; B="${B#\[x\] }"
    [ -n "$CAMPO" ] && add_campo "$CUR" "$CAMPO" "$B"
  elif [ -n "$CAMPO" ] && [ "$CAMPO" != criterios ]; then
    add_campo "$CUR" "$CAMPO" "$(trim "$LINHA")"
  fi
done < "$PLANO"

[ -n "$LOTE" ] || erro "plano sem '# Lote: <nome>'"
[[ "$LOTE" =~ ^[A-Za-z0-9._-]+$ ]] || { [ -z "$LOTE" ] || erro "nome de lote inválido: $LOTE"; }
[ "${#TAREFAS[@]}" -gt 0 ] || erro "plano sem tarefas ('## <nome>')"

# lista "a, b" -> uma por linha, sem crases/aspas
lista() { printf '%s\n' "$1" | tr ',' '\n' | sed -E 's/^[[:space:]]+|[[:space:]]+$//g; s/^`|`$//g; s/^\.\///' | sed '/^$/d'; }

# ---------- projeto e sensíveis ----------
detecta_projeto() { # nome da seção de projetos.md que casa (sem caixa), ou vazio
  local alvo="$1"
  [ -f "$PROJETOS" ] || return 0
  awk -v a="${alvo,,}" '/^## / { s = substr($0, 4); sub(/[ \t]+$/, "", s); if (tolower(s) == a) { print s; exit } }' "$PROJETOS"
}
PROJ=""
if [ -n "$PROJ_PLANO" ]; then
  PROJ="$(detecta_projeto "$PROJ_PLANO")"
  [ -n "$PROJ" ] || AVISOS+=("projeto '$PROJ_PLANO' sem seção em projetos.md")
else
  PROJ="$(detecta_projeto "$(basename "$REPO")")"
fi
SECAO_PROJ=""
if [ -n "$PROJ" ]; then
  SECAO_PROJ="$(awk -v n="## $PROJ" '$0 == n { em = 1; next } em && (/^## / || /^---[ \t]*$/) { exit } em { print }' "$PROJETOS")"
fi
RESUMO_PROJ=""; IDIOMA_PROJ=""
if [ -n "$SECAO_PROJ" ]; then
  RESUMO_PROJ="$(printf '%s\n' "$SECAO_PROJ" | awk '
    /^- \*\*/ { keep = ($0 ~ /^- \*\*(Idioma|Stack|Regras que costumam escapar)/) }
    keep && NF { print }' | head -c 2500)"
  IDIOMA_PROJ="$(printf '%s\n' "$SECAO_PROJ" | sed -nE 's/^- \*\*Idioma[^:]*:\*\*[[:space:]]*//p' | head -n 1)"
fi
SENS_PAT=(); SENS_EXC=(".env.test")
if [ -n "$SECAO_PROJ" ]; then
  LS="$(printf '%s\n' "$SECAO_PROJ" | grep -m1 'Sensíveis' || true)"
  ANTES="${LS%%exceto*}"; DEPOIS=""; [[ "$LS" == *exceto* ]] && DEPOIS="${LS#*exceto}"
  while IFS= read -r X; do [ -n "$X" ] && SENS_PAT+=("$X"); done < <(printf '%s' "$ANTES" | grep -oE '`[^`]+`' | tr -d '`')
  while IFS= read -r X; do [ -n "$X" ] && SENS_EXC+=("$X"); done < <(printf '%s' "$DEPOIS" | grep -oE '`[^`]+`' | tr -d '`')
fi
sensivel() { # 0 se o caminho é sensível
  local p="${1#./}" b="${1##*/}" x
  for x in "${SENS_EXC[@]}"; do [[ "$b" == "$x" || "$p" == "$x" ]] && return 1; done
  # shellcheck disable=SC2053
  case "$b" in .env|.env.*|*.pem|*.key|*.p12|*.pfx|*.keystore|id_rsa*|id_ed25519*|id_ecdsa*) return 0 ;; esac
  for x in "${SENS_PAT[@]}"; do
    case "$x" in
      */) [[ "$p" == "$x"* ]] && return 0 ;;
      *) # shellcheck disable=SC2053
         [[ "$p" == $x || "$b" == $x ]] && return 0 ;;
    esac
  done
  return 1
}

# ---------- validação ----------
VAGO='(\<bom\>|\<boa\>|adequad|melhorar|corretamente|de forma limpa|\<etc\>)'
declare -A LISTA_T=()
for T in "${TAREFAS[@]}"; do
  [[ "$T" =~ ^[A-Za-z0-9._-]+$ ]] || erro "$T: nome de tarefa inválido (use letras, números, . _ -)"
  [ -n "${T_objetivo[$T]:-}" ] || erro "$T: falta objetivo"
  [ -n "${T_arquivos[$T]:-}" ] || erro "$T: falta arquivos"
  [ -n "${T_criterios[$T]:-}" ] || erro "$T: falta criterios"
  [ -n "${T_validar[$T]:-}" ] || erro "$T: falta validar"
  case "${T_papel[$T]:-construtor}" in arquiteto|redator|construtor|reparador) ;; *) erro "$T: papel inválido: ${T_papel[$T]}" ;; esac
  LISTA_T[$T]="$(lista "${T_arquivos[$T]:-}")"
  while IFS= read -r C; do
    [ -z "$C" ] && continue
    if [ "$(printf '%s' "$C" | wc -w)" -lt 3 ]; then erro "$T: critério com menos de 3 palavras: $C"
    elif printf '%s' "$C" | grep -qiE "$VAGO"; then erro "$T: critério vago: ${C:0:60}"; fi
  done <<< "${T_criterios[$T]:-}"
  while IFS= read -r F; do
    [ -z "$F" ] && continue
    sensivel "$F" && erro "$T: arquivo sensível na lista: $F"
  done <<< "${LISTA_T[$T]}"
  while IFS= read -r F; do
    [ -z "$F" ] && continue
    sensivel "$F" && erro "$T: arquivo sensível na referência: $F"
  done < <(lista "${T_referencia[$T]:-}")
  PRIM="$(printf '%s' "${T_validar[$T]:-}" | awk '{ for (i = 1; i <= NF; i++) if ($i !~ /^[A-Za-z_][A-Za-z0-9_]*=/) { print $i; exit } }')"
  if [ -n "$PRIM" ] && ! command -v "$PRIM" >/dev/null 2>&1; then AVISOS+=("$T: comando de validar não encontrado: $PRIM"); fi
done
# listas cruzadas
for ((i = 0; i < ${#TAREFAS[@]}; i++)); do
  for ((j = i + 1; j < ${#TAREFAS[@]}; j++)); do
    A="${TAREFAS[$i]}"; B="${TAREFAS[$j]}"; COM=()
    while IFS= read -r X; do [ -n "$X" ] && no_permitido "$X" "${LISTA_T[$B]}" && COM+=("$X"); done <<< "${LISTA_T[$A]}"
    while IFS= read -r X; do [ -n "$X" ] && no_permitido "$X" "${LISTA_T[$A]}" && COM+=("$X"); done <<< "${LISTA_T[$B]}"
    [ "${#COM[@]}" -gt 0 ] && erro "listas cruzadas $A x $B: $(printf '%s\n' "${COM[@]}" | sort -u | head -n 3 | paste -sd, -)"
  done
done
if [ "${#ERROS[@]}" -gt 0 ]; then
  echo "PLANO INVÁLIDO (${#ERROS[@]} erro(s)), nada gerado:"
  printf '  - %s\n' "${ERROS[@]:0:6}"
  exit 1
fi

# ---------- Context7 ----------
declare -A MAN=()   # nome normalizado -> versão
norm() { printf '%s' "${1,,}" | tr '_' '-'; }
versao() { printf '%s' "$1" | grep -oE '[0-9][0-9A-Za-z.]*' | head -n 1; }
ler_manifestos() {
  local f n v
  for f in "$REPO/package.json" "$REPO"/{apps,packages,services}/*/package.json; do
    [ -f "$f" ] || continue
    while IFS=$'\t' read -r n v; do [ -n "$n" ] && MAN[$(norm "$n")]="$(versao "$v")"; done \
      < <(jq -r '((.dependencies // {}) + (.devDependencies // {})) | to_entries[] | "\(.key)\t\(.value)"' "$f" 2>/dev/null)
  done
  for f in "$REPO/pyproject.toml" "$REPO"/{apps,packages,services}/*/pyproject.toml; do
    [ -f "$f" ] || continue
    while IFS=$'\t' read -r n v; do [ -n "$n" ] && MAN[$(norm "$n")]="$(versao "$v")"; done < <(awk '
      /^\[/ { poetry = ($0 ~ /^\[tool\.poetry\.(group\.[^.]+\.)?dependencies\]/); lista = 0 }
      poetry && match($0, /^[A-Za-z0-9_.-]+[ \t]*=/) { n = $0; sub(/[ \t]*=.*/, "", n); v = $0; sub(/^[^=]*=[ \t]*/, "", v); if (n != "python") print n "\t" v; next }
      /^[ \t]*(dependencies|[A-Za-z0-9_-]+)[ \t]*=[ \t]*\[/ { lista = 1 }
      lista { s = $0; while (match(s, /"[A-Za-z0-9_.-]+(\[[^]]*\])?[^"]*"/)) { t = substr(s, RSTART + 1, RLENGTH - 2); s = substr(s, RSTART + RLENGTH); n = t; sub(/[\[<>=~!; ].*/, "", n); v = substr(t, length(n) + 1); print n "\t" v } }
      lista && /\]/ { lista = 0 }' "$f")
  done
  for f in "$REPO"/requirements*.txt; do
    [ -f "$f" ] || continue
    while IFS=$'\t' read -r n v; do [ -n "$n" ] && MAN[$(norm "$n")]="$(versao "$v")"; done \
      < <(sed -E 's/#.*//; /^[[:space:]]*(-|$)/d; s/\[[^]]*\]//; s/^([A-Za-z0-9_.-]+)(.*)$/\1\t\2/' "$f")
  done
}
imports_de() { # arquivo -> nomes normalizados de pacotes importados
  local f="$1"
  grep -hoE "(from|require\(|import)[[:space:]]*['\"][^'\"./][^'\"]*['\"]" "$f" 2>/dev/null \
    | sed -E "s/^[a-z(]+[[:space:]]*['\"]//; s/['\"]$//" \
    | awk -F/ '{ if ($1 ~ /^@/) print $1 "/" $2; else print $1 }'
  grep -hE '^[[:space:]]*(from|import)[[:space:]]+[A-Za-z_]' "$f" 2>/dev/null \
    | sed -E 's/^[[:space:]]*(from|import)[[:space:]]+([A-Za-z0-9_]+).*/\2/'
}
CTX7_OK=0; CTX7_FALHA=0; CTX7_USADAS=()
ctx7_disponivel() { command -v "$CTX7" >/dev/null 2>&1 || [ -x "$CTX7" ]; }
consulta_lib() { # $1 lib, $2 versão, $3 tópico: imprime o texto (≤3 KB) ou nada
  local lib="$1" ver="$2" topico="$3" h arq id txt tag=()
  h="$(printf '%s' "$topico" | sha1sum | cut -c1-10)"
  arq="$CACHE/${lib//\//__}@${ver:-sem-versao}-$h.md"
  if [ -s "$arq" ]; then cat "$arq"; return 0; fi
  id="$(timeout 40 "$CTX7" library "$lib" "$topico" --json 2>/dev/null | jq -r '.[0].id // empty' 2>/dev/null)"
  [ -n "$id" ] || return 1
  [ -n "$ver" ] && tag=(--tag "$ver")
  txt="$(timeout 60 "$CTX7" docs "$id" "$topico" "${tag[@]}" 2>/dev/null | head -c 3072 | iconv -c -f UTF-8 -t UTF-8)"
  [ -n "$txt" ] || return 1
  mkdir -p "$CACHE" && printf 'ID: %s\n%s\n' "$id" "$txt" > "$arq"
  cat "$arq"
}
ler_manifestos

# ---------- geração ----------
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
gerar() {
  local T="$1" PAPEL COMMIT OBJ ctx_txt="" refs_txt="" LIBS=() L C F tot=0 out="$TMP/$1.md"
  PAPEL="${T_papel[$T]:-construtor}"; COMMIT="${T_commit[$T]:-feat: $T}"; OBJ="${T_objetivo[$T]}"
  # referências (assinaturas/exports, ≤40 linhas por arquivo, total ≤6 KB) e imports
  local -A VISTAS=()
  while IFS= read -r F; do
    [ -z "$F" ] && continue
    if [ -f "$REPO/$F" ]; then
      local sig
      sig="$(grep -E '^[[:space:]]{0,2}(export|import|from|def |async def|class |function|interface|type |const [A-Za-z_]+ *[:=(]|module\.exports)' "$REPO/$F" 2>/dev/null | cut -c1-160 | head -n 40)"
      [ -n "$sig" ] || sig="$(head -n 40 "$REPO/$F" | cut -c1-160)"
      if [ $((tot + ${#sig})) -le 6144 ]; then tot=$((tot + ${#sig})); refs_txt+=$'\n'"\`$F\` (primeiras assinaturas):"$'\n'"$(printf '%s\n' "$sig" | sed 's/^/> /')"$'\n'; fi
      while IFS= read -r N; do [ -n "$N" ] && VISTAS[$(norm "$N")]=1; done < <(imports_de "$REPO/$F")
    fi
  done < <(lista "${T_referencia[$T]:-}")
  # libs: citadas no objetivo/critérios, depois as importadas pelas referências
  local texto="${OBJ} ${T_criterios[$T]}" N
  for N in "${!MAN[@]}"; do
    [ "${#LIBS[@]}" -ge 3 ] && break
    printf '%s' "${texto,,}" | grep -qE "(^|[^a-z0-9@/_-])$(printf '%s' "$N" | sed 's/[][\.*^$/+?(){}|]/\\&/g')([^a-z0-9_-]|$)" && LIBS+=("$N")
  done
  for N in "${!VISTAS[@]}"; do
    [ "${#LIBS[@]}" -ge 3 ] && break
    [ -n "${MAN[$N]+x}" ] || continue
    [[ " ${LIBS[*]:-} " == *" $N "* ]] || LIBS+=("$N")
  done
  local indisp=0 usadas=()
  if [ "${#LIBS[@]}" -gt 0 ]; then
    for L in "${LIBS[@]}"; do
      if ctx7_disponivel && C="$(consulta_lib "$L" "${MAN[$L]}" "$OBJ")" && [ -n "$C" ]; then
        ctx_txt+=$'\n'"Biblioteca \`$L\` versão \`${MAN[$L]:-?}\` (resumo do Context7):"$'\n'"$(printf '%s\n' "$C" | sed 's/^/> /')"$'\n'
        usadas+=("$L@${MAN[$L]:-?}"); CTX7_OK=1
      else
        indisp=1; CTX7_FALHA=1
        ctx_txt+=$'\n'"- \`$L\` versão \`${MAN[$L]:-?}\`: \`ctx7 library $L \"<pergunta>\"\`, depois \`ctx7 docs <id> \"<pergunta>\" --tag ${MAN[$L]:-<versão>}\`"$'\n'
      fi
    done
  fi
  CTX7_USADAS+=("${usadas[@]:-}")
  {
    echo "# Pedido: $T"
    echo "Papel: $PAPEL"
    echo "Commit: $COMMIT"
    echo; echo "## Objetivo"; echo "$OBJ"
    echo; echo "## Contexto mínimo"
    [ -n "$CONTEXTO_LOTE" ] && echo "$CONTEXTO_LOTE" && echo
    if [ -n "$RESUMO_PROJ" ]; then echo "Regras do projeto ($PROJ), de docs/projetos.md:"; printf '%s\n' "$RESUMO_PROJ"
    else echo "Projeto sem seção em projetos.md: leia CLAUDE.md e AGENTS.md na raiz do repositório antes de começar."; fi
    echo; echo "## Leia antes"
    if [ -n "${T_referencia[$T]:-}" ]; then
      while IFS= read -r F; do [ -n "$F" ] && echo "- \`$F\` — referência de contrato/estilo; leia antes de escrever"; done < <(lista "${T_referencia[$T]}")
      [ -n "$refs_txt" ] && printf '%s\n' "$refs_txt"
    else echo "- Os arquivos que você vai alterar, se já existirem."; fi
    echo; echo "## Documentação (Context7)"
    if [ "${#LIBS[@]}" -eq 0 ]; then echo "Nenhuma biblioteca externa detectada. Se usar alguma API nova, consulte antes: \`ctx7 library <nome> \"<pergunta>\"\` e \`ctx7 docs <id> \"<pergunta>\" --tag <versão>\`."
    else
      echo "Use o comando \`ctx7\` antes de usar qualquer API destas bibliotecas. Uma pergunta por consulta."
      [ "$indisp" -eq 1 ] && echo "Context7: indisponível (para pelo menos uma lib); consulte você mesmo com os comandos abaixo."
      printf '%s\n' "$ctx_txt"
      echo "As docs do projeto vencem em caso de conflito; se achar conflito, diga na resposta."
    fi
    echo; echo "## Pode criar ou alterar (só estes)"
    while IFS= read -r F; do [ -n "$F" ] && echo "- \`$F\`"; done <<< "${LISTA_T[$T]}"
    echo; echo "## Não toque"
    echo "- Qualquer arquivo fora da lista acima."
    echo "- Nunca leia, imprima, copie nem mencione o conteúdo de \`.env\` ou \`.env.*\` (exceto \`.env.test\`), nem de chaves/tokens/senhas."
    if [ "${#SENS_PAT[@]}" -gt 0 ]; then printf '%s\n' "- Sensíveis do projeto: $(printf '`%s` ' "${SENS_PAT[@]}")"; fi
    echo; echo "## Regras"
    [ -n "$IDIOMA_PROJ" ] && echo "- Idioma: $IDIOMA_PROJ"
    echo "- Tipagem forte (TypeScript: sem any, @ts-ignore, eslint-disable; Python: anotações, sem Any)."
    echo "- Não faça commit nem push. Não instale dependência nova."
    case "$PAPEL" in
      arquiteto) echo "- Arquiteto: não escreva código de implementação além de pseudocódigo e assinaturas. Status do documento: Proposto." ;;
      reparador) echo "- Reparador: corrija o código existente com a menor mudança possível. Não crie arquitetura nova nem apague teste para passar." ;;
      redator) echo "- Redator: documente só o que já foi decidido; não invente decisão de arquitetura." ;;
      *) echo "- Construtor: não mude arquitetura, estrutura de pastas nem modelagem de domínio. Se o plano não fechar, pare e explique." ;;
    esac
    echo; echo "## Critérios de pronto"
    while IFS= read -r C; do [ -n "$C" ] && echo "- [ ] $C"; done <<< "${T_criterios[$T]}"
    echo; echo "## Como validar"
    echo "Comando exato (o \`auditar.sh\` e o \`reparar.sh\` leem e executam só este bloco). Rode e só termine com tudo passando."
    echo '```bash'; echo "${T_validar[$T]}"; echo '```'
    echo; echo "## Resposta final"
    echo "Responda SÓ com uma linha JSON, nada além disso (sem explicação longa, sem markdown em volta):"
    echo '{"arquivos":["caminho"],"criterios":[{"i":1,"ok":true,"nota":"≤1 linha"}],"ctx7":[{"id":"/x/y","versao":"1","pergunta":"..."}],"validacao":"ok|falhou","resumo":"≤2 frases"}'
  } > "$out"
}
for T in "${TAREFAS[@]}"; do gerar "$T"; done

# ---------- grava ----------
SAIDA="${SAIDA:-$REPO/.router/$LOTE}"
mkdir -p "$SAIDA" || { echo "ERRO: não criou $SAIDA"; exit 1; }
TAMS=()
for T in "${TAREFAS[@]}"; do
  cp "$TMP/$T.md" "$SAIDA/$T.md"
  TAMS+=("$T $(awk -v b="$(wc -c < "$SAIDA/$T.md")" 'BEGIN { printf "%.1fK", b / 1024 }')")
done
echo "OK lote $LOTE: ${#TAREFAS[@]} pedido(s) em $SAIDA"
echo "tamanhos: $(printf '%s, ' "${TAMS[@]}" | sed 's/, $//')" | cut -c1-220
if [ "$CTX7_OK" -eq 1 ]; then
  echo "ctx7: usado ($(printf '%s\n' "${CTX7_USADAS[@]}" | sed '/^$/d' | sort -u | paste -sd, - | cut -c1-150))$([ "$CTX7_FALHA" -eq 1 ] && echo '; indisponível para outras libs')"
elif [ "$CTX7_FALHA" -eq 1 ]; then echo "ctx7: indisponível (marcado nos pedidos)"
else echo "ctx7: nenhuma lib detectada"; fi
[ -n "$PROJ" ] && echo "projeto: $PROJ" || echo "projeto: sem seção em projetos.md"
[ "${#AVISOS[@]}" -gt 0 ] && echo "avisos: $(printf '%s; ' "${AVISOS[@]}" | sed 's/; $//')" | cut -c1-250
exit 0
