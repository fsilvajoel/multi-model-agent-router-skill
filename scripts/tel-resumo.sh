#!/usr/bin/env bash
# Resumo da telemetria por papel: execuções, % ok, duração média, % fallback (código 3), média de tentativas.
ARQ="$HOME/.cache/multi-model-agent-router/tel.jsonl"
[ -s "$ARQ" ] || { echo "sem telemetria em $ARQ"; exit 0; }
jq -rs '
  [ .[] | select(has("papel")) ] | group_by(.papel)[] |
  { papel: .[0].papel, n: length,
    ok: ((map(select(.codigo==0))|length)*100/length|round),
    dur: (map(.duracao_s)|add/length|round),
    fb: ((map(select(.codigo==3))|length)*100/length|round),
    tent: (map(.tentativas)|add/length*10|round/10) } |
  "\(.papel): \(.n) exec | ok \(.ok)% | \(.dur)s médio | fallback(3) \(.fb)% | \(.tent) tentativas"
' "$ARQ"
NOTAS="$(jq -rs '[.[]|select(has("rodadas_claude"))]|length' "$ARQ")"
if [ "$NOTAS" -gt 0 ]; then
  jq -rs '[.[]|select(has("rodadas_claude"))] | "notas: \(length) tarefas | rodadas Claude média \((map(.rodadas_claude)|add/length*10|round/10)) | fallback sonnet \(map(select(.fallback_sonnet==true))|length) | leu diff \(map(select(.leu_diff==true))|length)"' "$ARQ"
fi
if [ "$(jq -rs '[.[]|select(.tipo=="claude")]|length' "$ARQ")" -gt 0 ]; then
  jq -rs '[.[]|select(.tipo=="claude")] | "Claude: \(length) tarefas | custo-eq médio \((map(.custo_eq)|add/length|round)) tokens | chamadas médias \((map(.chamadas)|add/length*10|round/10)) | contexto médio \((map(.contexto_medio)|add/length|round)) | subagentes: \((map(.sub_chamadas // 0)|add/length*10|round/10)) chamadas/tarefa"' "$ARQ"
fi
