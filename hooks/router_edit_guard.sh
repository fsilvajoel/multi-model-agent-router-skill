#!/usr/bin/env bash
# PreToolUse (Edit|Write|MultiEdit|NotebookEdit): trava o tier DIRETO em ~/code/<repo>.
# 1) Arquivo registrado em .router/entregues (entregue por worker): nega; a correção passa por reparar.sh.
# 2) Soma linhas alteradas (git diff --numstat HEAD + não rastreados) dos arquivos de código
#    mais o alvo; passou de 40 linhas ou 2 arquivos: nega. Ignora .md, docs/, .router/,
#    openspec/ e .env*. Exceção: <repo>/.router/fallback-exit3 apontando para resultado.json com status 'cota'.
# Falha aberta com aviso em erro inesperado.
. "$(dirname "$(realpath "${BASH_SOURCE[0]}")")/lib-hooks.sh"

MAX_LINES=40
MAX_FILES=2
MSG_TIER="passou do tier DIRETO: use despachar.sh/reparar.sh (limite: $MAX_LINES linhas e $MAX_FILES arquivos de codigo; agora %s linhas em %s arquivos: %s). Codigo vai por bash ~/.claude/skills/multi-model-agent-router/scripts/despachar.sh .router/<lote>.plano.md na conversa principal, com run_in_background."
MSG_ENTREGUE="arquivo entregue pelo worker (lote %s): não reescreva à mão. Corrija com reparar.sh (ou, se a cota acabou, .router/fallback-exit3)."

is_exempt() { # $1 = caminho relativo ao repo
  local p="$1" base dir
  base="${p##*/}"
  case "${base,,}" in *.md) return 0 ;; esac
  case "$base" in .env|.env.*) return 0 ;; esac
  dir="${p%/*}"
  [ "$dir" = "$p" ] && return 1
  case "/$dir/" in */docs/*|*/.router/*|*/openspec/*) return 0 ;; esac
  return 1
}

registro_entregues() { # $1 = repo; $2 = caminho relativo; imprime o lote que entregou, ou nada
  local repo="$1" rel="$2" comum pasta arq
  comum="$(git -C "$repo" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" || return 0
  [ -n "$comum" ] || return 0
  pasta="$(dirname "$comum")/.router/entregues"
  for arq in "$pasta"/*.txt; do
    [ -f "$arq" ] || continue
    if grep -Fxq -- "$rel" "$arq"; then
      arq="${arq##*/}"; echo "${arq%.txt}"; return 0
    fi
  done
  return 0
}

linhas_de() { awk 'END { print NR }' "$1" 2>/dev/null || echo 0; }

main() {
  local ev fp target top repo rel lote flag ref nl=0 nf=0 name add dele n lst f
  declare -A files=()
  ev="$(cat)"
  fp="$(jq -r '.tool_input.file_path // .tool_input.notebook_path // empty' <<<"$ev")"
  [ -n "$fp" ] || return 0
  case "$fp" in
    /*) target="$fp" ;;
    *) target="$(jq -r '.cwd // "."' <<<"$ev")/$fp" ;;
  esac
  target="$(realpath -m -- "$target")"
  under_code "$target" || return 0
  top="${target#"$CODE_ROOT"/}"
  case "$top" in */*) ;; *) return 0 ;; esac
  local probe="${target%/*}"
  [ -d "$probe" ] || probe="$CODE_ROOT/${top%%/*}"
  repo="$(git -C "$probe" rev-parse --show-toplevel 2>/dev/null)" || return 0
  [ -n "$repo" ] && under_code "$repo" && [ "$repo" != "$CODE_ROOT" ] || return 0
  case "$target" in "$repo"/*) rel="${target#"$repo"/}" ;; *) return 0 ;; esac
  is_exempt "$rel" && return 0

  flag="$repo/.router/fallback-exit3"
  if [ -f "$flag" ]; then
    ref="$(head -n 1 "$flag" | tr -d '\r' | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')"
    if [ -n "$ref" ] && cota_esgotada "$ref" "$repo"; then return 0; fi
  fi

  lote="$(registro_entregues "$repo" "$rel")"
  if [ -n "$lote" ]; then
    hook_deny "$(printf "$MSG_ENTREGUE" "$lote")"
    return 0
  fi

  while IFS=$'\t' read -r add dele name; do
    [ -n "${name:-}" ] || continue
    case "$name" in *" => "*) continue ;; esac
    n=0
    [[ "$add" =~ ^[0-9]+$ ]] && n=$((n + add))
    [[ "$dele" =~ ^[0-9]+$ ]] && n=$((n + dele))
    is_exempt "$name" || files["$name"]=$n
  done < <(git -C "$repo" diff --numstat HEAD 2>/dev/null)
  while IFS= read -r name; do
    [ -n "$name" ] || continue
    is_exempt "$name" || files["$name"]=$(linhas_de "$repo/$name")
  done < <(git -C "$repo" ls-files --others --exclude-standard 2>/dev/null)
  files["$rel"]=${files["$rel"]:-0}

  for f in "${!files[@]}"; do
    nl=$((nl + files[$f])); nf=$((nf + 1))
  done
  if [ "$nl" -gt "$MAX_LINES" ] || [ "$nf" -gt "$MAX_FILES" ]; then
    lst="$(printf '%s\n' "${!files[@]}" | sort | head -n 6 | paste -sd',' - | sed 's/,/, /g')"
    hook_deny "$(printf "$MSG_TIER" "$nl" "$nf" "$lst")"
  fi
  return 0
}

hook_run router_edit_guard main
