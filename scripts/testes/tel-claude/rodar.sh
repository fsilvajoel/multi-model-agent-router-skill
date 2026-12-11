#!/usr/bin/env bash
# Teste do tel-claude.sh com sessão sintética (ids duplicados, 2 modelos, subagente, marcador).
set -u
AQUI="$(cd "$(dirname "$0")" && pwd)"; SC="$AQUI/../../tel-claude.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
export TEL_DIR="$T/tel" CLAUDE_PROJECTS_DIR="$T/proj"
CWD="$T/work"; mkdir -p "$CWD"; cd "$CWD" || exit 1
D="$T/proj/$(pwd -P | sed 's/[^A-Za-z0-9]/-/g')"; mkdir -p "$D/sess1/subagents"
a() { printf '{"type":"assistant","timestamp":"%s","message":{"id":"%s","model":"%s","content":[{"type":"text","text":"SEGREDO"}],"usage":{"input_tokens":%s,"cache_creation_input_tokens":%s,"cache_read_input_tokens":%s,"output_tokens":%s}}}\n' "$@"; }
{ a 2026-01-01T10:00:00.000Z m1 claude-opus-5-5 10 100 1000 20
  a 2026-01-01T10:00:01.000Z m1 claude-opus-5-5 10 100 1000 20   # bloco duplicado
  a 2026-01-01T10:00:05.000Z m2 claude-sonnet-5-5 5 0 2000 10
  a 2026-01-01T12:00:00.000Z m3 claude-sonnet-5-5 1 0 100 1
  echo '{"type":"user","message":{"content":"x"}}'; } > "$D/sess1.jsonl"
a 2026-01-01T10:01:00.000Z s1 claude-haiku-5-5 2 40 0 4 > "$D/sess1/subagents/agent-x.jsonl"
touch "$D/sess1.jsonl"
fail=0; ck() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FALHA $1: esperado '$3' obtido '$2'"; fail=1; fi; }
has() { if grep -q -- "$3" <<<"$2"; then echo "ok   $1"; else echo "FALHA $1: sem '$3' em: $2"; fail=1; fi; }

S="$(bash "$SC")"
has "opus dedup 1 chamada" "$S" "main claude-opus-5-5: 1 chamadas"
has "sonnet 2 chamadas" "$S" "main claude-sonnet-5-5: 2 chamadas"
has "sub haiku" "$S" "sub claude-haiku-5-5: 1 chamadas"
# opus: 10+125+100+100=335 ; sonnet: 5+200+50 + 1+10+5 = 271 ; haiku: 2+50+0+20=72 ; total 678
has "total" "$S" "total: 678 tokens-eq"
ck "sem conteúdo" "$(grep -c SEGREDO <<<"$S")" 0
ck "<=8 linhas" "$([ "$(wc -l <<<"$S")" -le 8 ] && echo s)" s
S2="$(bash "$SC" --desde 2026-01-01T10:00:03Z)"
has "desde: sonnet 2" "$S2" "main claude-sonnet-5-5: 2 chamadas"
ck "desde: sem opus" "$(grep -c 'main claude-opus' <<<"$S2")" 0
bash "$SC" --marca m >/dev/null; ck "marca gravada" "$([ -s "$TEL_DIR/marcas/m" ] && echo s)" s
echo 2026-01-01T11:00:00.000Z > "$TEL_DIR/marcas/m"
S3="$(bash "$SC" --desde-marca m)"
has "marca: 1 chamada sonnet" "$S3" "main claude-sonnet-5-5: 1 chamadas"
ck "marca: sem sub" "$(grep -c '^sub' <<<"$S3")" 0
bash "$SC" --sessao sess1 --registrar tarefa-x >/dev/null
L="$(tail -1 "$TEL_DIR/tel.jsonl")"
ck "registro tipo" "$(jq -r .tipo <<<"$L")" claude
ck "registro chamadas" "$(jq -r .chamadas <<<"$L")" 3
ck "registro custo_eq" "$(jq -r .custo_eq <<<"$L")" 606
ck "registro sub" "$(jq -r .sub_custo_eq <<<"$L")" 72
echo '{"papel":"x","codigo":0,"duracao_s":1,"tentativas":1}' >> "$TEL_DIR/tel.jsonl"
R="$(HOME="$T/h" bash -c 'mkdir -p "$HOME/.cache"; ln -s "$TEL_DIR" "$HOME/.cache/multi-model-agent-router"; bash "$0"' "$AQUI/../../tel-resumo.sh")"
has "resumo Claude" "$R" "Claude: 1 tarefas"
has "resumo papel" "$R" "x: 1 exec"
if [ "$fail" = 0 ]; then echo "TUDO OK"; else echo "COM FALHAS"; exit 1; fi
