#!/usr/bin/env bash
# Custo do lado Claude, lido das sessões do Claude Code (só números, nunca conteúdo).
# Uso: tel-claude.sh [--sessao <id|caminho>] [--desde <ISO>|--desde-marca <nome>] [--registrar <tarefa>]
#      Sem --sessao: $CLAUDE_CODE_SESSION_ID → pasta do cwd → ancestrais → raiz do repo → worktrees <repo>-wt*; nada achado = aviso e exit 0.
#      tel-claude.sh --marca <nome>     (grava marcador com o instante atual)
# Env: CLAUDE_PROJECTS_DIR (padrão ~/.claude/projects), TEL_DIR (padrão ~/.cache/multi-model-agent-router)
# Custo equivalente (tokens de entrada) = input + 1.25*cache_write + 0.1*cache_read + 5*output.
# shellcheck disable=SC2012,SC2015
set -u
TEL_DIR="${TEL_DIR:-$HOME/.cache/multi-model-agent-router}"
PROJ="${CLAUDE_PROJECTS_DIR:-$HOME/.claude/projects}"
command -v jq >/dev/null 2>&1 || { echo "jq ausente" >&2; exit 1; }
SESSAO=""; DESDE=""; REG=""
iso_utc() { date -u -d "$1" +%Y-%m-%dT%H:%M:%S.000Z 2>/dev/null; }
while [ $# -gt 0 ]; do
  case "$1" in
    --sessao) SESSAO="${2:-}"; shift 2 ;;
    --desde) DESDE="$(iso_utc "${2:-}")" || true; [ -n "$DESDE" ] || { echo "data inválida" >&2; exit 1; }; shift 2 ;;
    --marca)
      [[ "${2:-}" =~ ^[A-Za-z0-9._-]+$ ]] || { echo "nome de marca inválido" >&2; exit 1; }
      mkdir -p "$TEL_DIR/marcas"; date -u +%Y-%m-%dT%H:%M:%S.000Z > "$TEL_DIR/marcas/$2"; echo "marca '$2' gravada"; exit 0 ;;
    --desde-marca)
      [[ "${2:-}" =~ ^[A-Za-z0-9._-]+$ ]] && [ -s "$TEL_DIR/marcas/$2" ] || { echo "marca inexistente" >&2; exit 1; }
      DESDE="$(cat "$TEL_DIR/marcas/$2")"; shift 2 ;;
    --registrar) REG="${2:-}"; [ -n "$REG" ] || { echo "falta nome da tarefa" >&2; exit 1; }; shift 2 ;;
    *) echo "uso: tel-claude.sh [--sessao <id|caminho>] [--desde <ISO>|--desde-marca <nome>] [--registrar <tarefa>] | --marca <nome>" >&2; exit 1 ;;
  esac
done

codifica() { printf '%s' "$1" | sed 's/[^A-Za-z0-9]/-/g'; }
mais_novo() { ls -t "$1"/*.jsonl 2>/dev/null | head -1; }   # transcript mais recente de uma pasta de projeto
achar_auto() { # sem --sessao: id da sessão no ambiente → cwd → ancestrais → raiz do repo (worktrees) → worktrees irmãs
  local D F ID="${CLAUDE_CODE_SESSION_ID:-}" CUR RAIZ PRE
  [[ "$ID" =~ ^[A-Za-z0-9-]+$ ]] && { F="$(ls "$PROJ"/*/"$ID.jsonl" 2>/dev/null | head -1)"; [ -n "$F" ] && { echo "$F"; return; }; }
  CUR="$(pwd -P)"
  while :; do
    F="$(mais_novo "$PROJ/$(codifica "$CUR")")"; [ -n "$F" ] && { echo "$F"; return; }
    [ "$CUR" = / ] && break; CUR="$(dirname "$CUR")"
  done
  RAIZ="$(git rev-parse --git-common-dir 2>/dev/null)" && RAIZ="$(cd "$RAIZ/.." 2>/dev/null && pwd -P)"
  if [ -n "$RAIZ" ]; then
    F="$(mais_novo "$PROJ/$(codifica "$RAIZ")")"; [ -n "$F" ] && { echo "$F"; return; }
    PRE="$(codifica "$RAIZ")-wt"   # worktrees <repo>-wt-*: o mais recente entre elas
    F="$(ls -t "$PROJ"/"$PRE"*/*.jsonl 2>/dev/null | head -1)"; [ -n "$F" ] && { echo "$F"; return; }
  fi
}
if [ -n "$SESSAO" ] && [ -f "$SESSAO" ]; then ARQ="$SESSAO"
elif [ -n "$SESSAO" ]; then
  ARQ="$PROJ/$(codifica "$(pwd)")/$SESSAO.jsonl"; [ -f "$ARQ" ] || ARQ="$(ls "$PROJ"/*/"$SESSAO.jsonl" 2>/dev/null | head -1)"
  [ -n "${ARQ:-}" ] && [ -f "$ARQ" ] || { echo "sessão não encontrada: $SESSAO" >&2; exit 1; }
else
  ARQ="$(achar_auto)"
  if [ -z "$ARQ" ]; then   # degrada: sem custo Claude, mas não quebra o fluxo (ex.: despacho conduzido por subagente em outra pasta)
    echo "AVISO: sessão Claude não localizada (cwd $(pwd)); telemetria Claude indisponível. Use --sessao <id|arquivo.jsonl> (subagente: transcript em ~/.claude/projects/*/<sessão>.jsonl)" >&2
    exit 0
  fi
fi
SUBDIR="${ARQ%.jsonl}/subagents"
SUBS=(); [ -d "$SUBDIR" ] && while IFS= read -r f; do SUBS+=("$f"); done < <(find "$SUBDIR" -maxdepth 1 -name '*.jsonl' | sort)

# Extrai registros {src,model,id,ts,i,w,r,o}; dedup por id (última ocorrência) é feita no agregador.
extrai() { # $1=src $2..=arquivos
  local src="$1"; shift
  [ $# -gt 0 ] || return 0
  jq -c --arg src "$src" --arg desde "$DESDE" 'select(.type=="assistant" and (.message.usage|type)=="object" and (.message.id|type)=="string")
    | select($desde=="" or ((.timestamp // "") >= $desde))
    | {src:$src,model:(.message.model // "?"),id:.message.id,
       i:(.message.usage.input_tokens // 0),w:(.message.usage.cache_creation_input_tokens // 0),
       r:(.message.usage.cache_read_input_tokens // 0),o:(.message.usage.output_tokens // 0)}' "$@" 2>/dev/null
}
DADOS="$( { extrai main "$ARQ"; extrai sub "${SUBS[@]+"${SUBS[@]}"}"; } | jq -cs '
  def somar: {n:length, i:(map(.i)|add // 0), w:(map(.w)|add // 0), r:(map(.r)|add // 0), o:(map(.o)|add // 0)}
    | . + {custo:(.i + 1.25*.w + 0.1*.r + 5*.o)};
  # mesma id repetida (um bloco por linha): fica a última; o mesmo id em arquivos distintos conta uma vez por src
  (reduce .[] as $x ({}; .[$x.src+"|"+$x.id] = $x) | [.[]]) as $u
  | {main: ($u|map(select(.src=="main"))), sub: ($u|map(select(.src=="sub")))}
  | with_entries(.value |= (group_by(.model) | map({model:.[0].model} + somar)))' )"
[ -n "$DADOS" ] || DADOS='{"main":[],"sub":[]}'

fmt() { # $1 = rótulo, chave main|sub
  jq -r --arg rot "$1" --arg k "$2" '
    def p(a;b): if b>0 then (a*100/b|round|tostring)+"%" else "0%" end;
    def f: if . >= 1000000 then ((./100000|round)/10|tostring)+"M" elif . >= 1000 then ((./100)|round/10|tostring)+"k" else (round|tostring) end;
    .[$k][] | (.i + .w + .r) as $ctx | "\($rot) \(.model): \(.n) chamadas | ctx médio \(if .n>0 then ($ctx/.n) else 0 end|f) | in \(.i|f) cw \(.w|f) cr \(.r|f) out \(.o|f) | custo-eq \(.custo|f) (novo \(p(.i + 1.25*.w; .custo)) releitura \(p(0.1*.r; .custo)) saída \(p(5*.o; .custo)))"' <<<"$DADOS"
}
SAIDA="$( { fmt main main; fmt sub sub; } )"
[ -n "$SAIDA" ] && printf '%s\n' "$SAIDA" || echo "sem chamadas de assistente no período"
jq -r '"total: \(([.main[],.sub[]]|map(.custo)|add // 0)|round) tokens-eq | subagentes \(.sub|map(.n)|add // 0) chamadas | arquivos de subagente: '"${#SUBS[@]}"'"' <<<"$DADOS"

if [ -n "$REG" ]; then
  mkdir -p "$TEL_DIR"
  jq -nc --arg ts "$(date -Iseconds)" --arg proj "$(basename "$(pwd)")" --arg t "$REG" --argjson d "$DADOS" '
    def tot(l): {chamadas:(l|map(.n)|add // 0), input:(l|map(.i)|add // 0), cache_write:(l|map(.w)|add // 0),
                 cache_read:(l|map(.r)|add // 0), output:(l|map(.o)|add // 0), custo_eq:((l|map(.custo)|add // 0)|round)};
    tot($d.main) as $m | tot($d.sub) as $s
    | {ts:$ts,tipo:"claude",projeto:$proj,pedido:$t} + $m
      + {contexto_medio:(if $m.chamadas>0 then (($m.input+$m.cache_write+$m.cache_read)/$m.chamadas|round) else 0 end),
         modelos:($d.main|map(.model)), sub_chamadas:$s.chamadas, sub_custo_eq:$s.custo_eq}' >> "$TEL_DIR/tel.jsonl"
  echo "registrado em $TEL_DIR/tel.jsonl"
fi
