#!/usr/bin/env bash
# PreToolUse (Agent|Task): trava disparo de subagente Claude em ~/code.
# Regras: model explícito (exceto fork); opus exige 'Opus porque:'; prompt exige
# 'Router: sem-codigo' ou 'Router: fallback-exit3 <resultado.json>' (cota esgotada).
# Falha aberta com aviso em erro inesperado.
. "$(dirname "$(realpath "${BASH_SOURCE[0]}")")/lib-hooks.sh"

TAIL=" Codigo vai por despachar.sh (ou reparar.sh) na conversa principal, com run_in_background: bash ~/.claude/skills/multi-model-agent-router/scripts/despachar.sh .router/<lote>.plano.md. Subagente Claude so para trabalho sem codigo, ou plano B quando o worker saiu com exit 3 (cota)."

main() {
  local ev tool cwd prompt model stype linha val arg _
  ev="$(cat)"
  tool="$(jq -r '.tool_name // empty' <<<"$ev")"
  case "$tool" in Agent|Task) ;; *) return 0 ;; esac
  cwd="$(jq -r '.cwd // empty' <<<"$ev")"
  [ -n "$cwd" ] && under_code "$cwd" || return 0
  prompt="$(jq -r '.tool_input.prompt // empty' <<<"$ev")"
  model="$(jq -r '.tool_input.model // empty' <<<"$ev" | tr -d '[:space:]')"
  stype="$(jq -r '.tool_input.subagent_type // empty' <<<"$ev" | tr -d '[:space:]')"

  if [ -z "$model" ] && [ "$stype" != fork ]; then
    hook_deny "Router: falta o parametro model no subagente (haiku, sonnet ou opus). Omitir herda o modelo da sessao.$TAIL"
    return 0
  fi
  if [ "$model" = opus ] && ! grep -Eq '^[[:space:]]*Opus porque:[[:space:]]*[^[:space:]]' <<<"$prompt"; then
    hook_deny "Router: model=opus exige uma linha 'Opus porque: <criterio> - <evidencia>' no prompt. Sem ela, use sonnet ou haiku.$TAIL"
    return 0
  fi
  linha="$(grep -E -m1 '^[[:space:]]*Router:' <<<"$prompt" || true)"
  if [ -z "$linha" ]; then
    hook_deny "Router: o prompt do subagente precisa de uma linha 'Router: sem-codigo' ou 'Router: fallback-exit3 <caminho do resultado.json>'.$TAIL"
    return 0
  fi
  read -r val arg _ <<<"${linha#*Router:}"
  case "$val" in
    sem-codigo) return 0 ;;
    fallback-exit3)
      if [ -z "$arg" ]; then
        hook_deny "Router: fallback-exit3 exige o caminho do resultado.json.$TAIL"; return 0
      fi
      if ! cota_esgotada "$arg" "$cwd"; then
        hook_deny "Router: $arg nao existe ou nao indica cota esgotada (status 'cota'); fallback-exit3 so vale com exit 3 real do worker.$TAIL"
        return 0
      fi
      return 0 ;;
    *)
      hook_deny "Router: valor '${val:-vazio}' invalido; use 'sem-codigo' ou 'fallback-exit3 <resultado.json>'.$TAIL"
      return 0 ;;
  esac
}

hook_run router_agent_guard main
