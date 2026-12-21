# Worktrees, ambiente e telemetria

## Execução ponta a ponta (padrão): `executar.sh` / `despachar.sh`

O Claude dispara **uma** chamada em segundo plano e recebe a tarefa commitada numa branch, sem turnos no meio.

```bash
# um pedido
bash ~/.claude/skills/multi-model-agent-router/scripts/executar.sh .router/<nome>.md [--base <ref>] [--repo <dir>]
# lote (arquivos ou um diretório), até 10 em paralelo; aborta se as listas de arquivos se cruzam
bash ~/.claude/skills/multi-model-agent-router/scripts/despachar.sh .router/a.md .router/b.md [--base <ref>]
```

`executar.sh`: worktree `<repo>-wt-router-<nome>` na branch `router/<nome>` (já existe = retomada; se já está pronta, só devolve o resultado salvo) → copia o pedido para `.router/`, `.env.test` se houver (nunca `.env`), instala dependências se faltar `node_modules`/`.venv` (log `.router/<nome>.setup.log`) → `rotear.sh` (papel do campo `Papel:`) → `auditar.sh` → `reparar.sh` se falhar → `revisar.sh` → se reprovado, pedido de correção ao reparador com os achados graves → gates → revisão de novo (uma vez) → commit **só** dos arquivos da lista que mudaram, mensagem do campo `Commit:` + `Co-Authored-By`. Hooks sempre ligados: hook recusou → uma correção com a saída do hook; recusou de novo → `falhou_hook`. Nunca push.

Saída: ≤6 linhas de progresso + uma linha JSON (também em `.router/<nome>.resultado.json` no worktree e no repo): `tarefa, status (pronto|falhou_gate|falhou_revisao|falhou_hook|cota|ambiente|sem_vaga), branch, commit, worktree, modelo, arquivos, linhas, risco, revisao (aprovado|reprovado|pulada), ler_diff, motivo (só em falha), segundos`. Exit: 0 pronto, 1 falha/ambiente, 3 cota, 4 sem vaga. `ler_diff=true` (risco alto, revisor calibrando ou revisão pulada) → o Claude lê o diff da branch antes de mesclar; senão basta o JSON. Log das etapas: `.router/<nome>.exec.log` no worktree.

`despachar.sh`: reexecuta quem saiu com 4 (sem vaga) após uma espera; imprime 1 linha por tarefa + total e grava `.router/lote-<data>.json`. Exit 0 se todas prontas, 1 se alguma falhou, 2 se uso ou listas cruzadas. Mesclar as branches: `mesclar.sh`.

Testes: `bash scripts/testes/executar/rodar.sh` (repo temporário, scripts falsos via `EXEC_*_BIN`).

## Worktrees manuais

Para testar a skill, ou para rodar pedidos em paralelo que alteram código, use uma worktree por pedido. Nunca na checkout principal nem em worktree que já esteja em uso (`git worktree list`). Assim dois workers não disputam o mesmo `node_modules` e o mesmo índice do git.

```bash
cd ~/code/<projeto>
git worktree add -b router/<nome> ~/code/<projeto>-wt-router-<nome> main
# NUNCA linke o .env: o worker tem Bash livre. Só se existir .env.test (uso liberado pelo Joel para testes de worker):
[ -f ~/code/<projeto>/.env.test ] && cp ~/code/<projeto>/.env.test ~/code/<projeto>-wt-router-<nome>/.env.test
cd ~/code/<projeto>-wt-router-<nome> && pnpm install --frozen-lockfile --prefer-offline
```

Ao terminar, e depois que o Joel revisar: `git worktree remove --force <caminho>` e `git worktree prune`. A branch `router/<nome>` fica, com os commits, para revisão. Sem `.env.test`, a worktree fica sem nenhum `.env`: se a validação depender de variáveis, você roda a validação por conta própria depois do worker.

Instalar as dependências em cada worktree custa RAM e disco. Com ~4 GB livres, 3 worktrees com `pnpm install` em paralelo funcionou; o teto de workers é 10 (CLAUDE.md global), mas com worktrees faça em lotes de 3.

## Ambiente

- Chaves no **topo** do `~/.bashrc`, antes do bloco que encerra shells não interativos: `OPENROUTER_API_KEY` e, se houver, `OPENROUTER_API_KEY_2` … `_10` (uma por slot, em rodízio se houver menos). Chaves da mesma conta dividem o limite diário dos modelos grátis: elas separam o uso por agente, não somam cota. Opcional: `CONTEXT7_API_KEY`.
- O worker roda com `--bare`: não carrega o CLAUDE.md global (tem dados de infraestrutura), memória, hooks nem skills. Recebe só o `CLAUDE.md` e o `AGENTS.md` da raiz do projeto. O script nega ao worker a leitura de `.env`/`.env.*` (exceto `.env.test`) via `--disallowedTools`; é barreira parcial (Bash é difícil de cobrir), por isso a regra também vai no pedido e o `.env` nunca entra na worktree. Se a tarefa depende de uma skill do projeto, mande ler o caminho do `SKILL.md` no pedido.
- O worker usa o `ctx7` pelo Bash (`/usr/local/bin/ctx7`).
- O script cria `.router/` e a põe no `info/exclude` do repositório.

## Execução do `rotear.sh`

Espera vaga (até 10 slots e RAM livre ≥ 600 MB), usa uma chave do OpenRouter por slot, limita cada tentativa a 20 min e tenta 2 vezes. Log completo em `.router/<nome>.log`; no stdout imprime no máximo 40 linhas/3 KB. O worker responde em JSON curto (arquivos, criterios, ctx7, validacao, resumo). Enquanto roda, siga em **outros** arquivos e não reescreva o que foi delegado.

## Telemetria

Cada execução do `rotear.sh` acrescenta uma linha JSON em `~/.cache/multi-model-agent-router/tel.jsonl` (projeto, pedido, papel, modelo, slot, tentativas, código, duração, tamanhos, turnos/uso). Não grava conteúdo do pedido nem chaves.
- Resumo por papel: `bash ~/.claude/skills/multi-model-agent-router/scripts/tel-resumo.sh`.
- O script não vê rodadas do Claude nem leitura de diff: ao fechar a tarefa, `bash ~/.claude/skills/multi-model-agent-router/scripts/tel-nota.sh <nome> <rodadas_claude> <fallback_sonnet:sim|nao> <leu_diff:sim|nao>`.
