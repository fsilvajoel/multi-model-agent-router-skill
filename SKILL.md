---
name: multi-model-agent-router
description: Padrão para todo desenvolvimento em qualquer projeto de ~/code. O Claude orquestra e roteia o trabalho para modelos grátis do OpenRouter, cada um no que faz melhor. O Nemotron Ultra rascunha arquitetura, PRD, ADR, RFC e modelagem. O Muse Ember 1.1 implementa código de produção e testes. O Flint 1.1 conserta build, lint, tipos e testes quebrados. O Claude recorta a tarefa, escreve o pedido, consulta a documentação oficial das bibliotecas pelo Context7 (ctx7), audita por gates mecânicos, faz o commit e reporta. Use sempre que for implementar uma feature, criar ou alterar endpoint, componente, serviço, migração ou teste, rascunhar ADR/PRD/RFC/spec, refatorar, ou quando build, lint, typecheck ou testes falharem, mesmo que o pedido não cite modelo nenhum, como em "implementa a rota X", "cria a tela Y", "escreve os testes de Z", "o build quebrou", "rascunha a ADR de W". Substitui a antiga nemotron-worker. Roteia por tiers: mudança pequena (≤40 linhas, ≤2 arquivos, sem teste novo), reparo com 1 erro óbvio, material sensível/.env e produção o Claude faz direto, sem worker. Não use para decisão de produto nem para mudança em produção.
---

# Multi-Model Agent Router

Você (Claude) é o tech lead. Os workers são modelos grátis, rápidos e bons de volume, mas não viram a conversa e erram se o pedido for vago. Objetivo: poupar o seu limite sem perder qualidade. Pedido fechado; auditoria por gates, nunca por fé. O Claude lê o mínimo, mas **nunca aprova sem os gates verdes**.

## Papéis (`rotear.sh <pedido> <papel>`)

Os modelos de cada papel vêm de `scripts/modelos.conf` (1º = padrão, os demais = fallback automático). `checar-modelos.sh` confere se ainda são grátis. O modelo usado fica em `.router/<nome>.modelo`.

| Papel | Modelo padrão | Faz | Não faz |
|---|---|---|---|
| `arquiteto` | nemotron-3-ultra | arquitetura, PRD/ADR/RFC, modelagem, contratos | código (só pseudocódigo/assinaturas) |
| `redator` | nemotron-3.5-super-vl | doc simples já decidida | decisão de arquitetura |
| `construtor` | meta/muse-ember-1.1:free | código de produção e **testes** (frontend: sem teste de tela) | redesenhar arquitetura |
| `reparador` | flint-v1.1 | build/lint/tipos/testes quebrados | feature nova; apagar teste para passar |
| `revisor` | nemotron-3-ultra (nunca o autor) | lê o diff e devolve achados; não edita | escrever código |

Decisão de produto é do Joel. Modelos `:free` podem guardar prompts: nada sensível sai daqui.

## Tiers (valores iniciais, calibrar pela telemetria)

| Tier | Quando | Quem |
|---|---|---|
| DIRETO | sensível/produção/`.env`; ou ≤40 linhas, ≤2 arquivos, sem teste novo; ou reparo com 1 erro óbvio | Claude, sem worker |
| CONSTRUTOR | 40–300 linhas, ou ≥3 arquivos, ou teste novo | `executar.sh`/`despachar.sh` |
| REPARADOR | log >80 linhas, ou >3 erros distintos, ou 2ª tentativa falhou | `reparar.sh` |
| COMPLETO | contrato/schema, migração, módulo novo, >300 linhas ou cruza pacotes | arquiteto antes, depois construtor |

O tipo da mudança decide antes; a contagem de linhas desempata.

## Passo a passo (fluxo em lote)

1. **Sessão nova (ou `/clear`) por tarefa/lote.** No início: `bash ~/.claude/skills/multi-model-agent-router/scripts/tel-claude.sh --marca <lote>`.
2. **Recorte**: leia a seção do projeto em `references/projetos.md` (sem seção: `CLAUDE.md`/`AGENTS.md`, `.env` proibido). Uma tarefa = um pedido = lista fechada de arquivos; pedidos de um lote não podem cruzar listas. Docs pelo `ctx7` (`references/context7.md`).
3. **Plano**: escreva o plano curto (formato em `references/plano.md`: `# Lote:`, e por tarefa `objetivo`, `arquivos`, `criterios`, `validar`) em `.router/<lote>.plano.md`. O `expandir.sh` monta os pedidos completos (regras do projeto, referências, ctx7). Comandos de `validar` usam `python3` no Debian (não `python`).
4. **Disparo único**, na raiz do repo, com `run_in_background`; não acompanhe no meio:
   `bash ~/.claude/skills/multi-model-agent-router/scripts/despachar.sh .router/<lote>.plano.md`
   (também aceita diretório de pedidos ou pedidos `.md` soltos, de `references/modelo-pedido.md`). Plano inválido: aborta com exit 2 e a mensagem do expandir; corrija o plano. Cada pedido vira worktree + branch `router/<nome>`: worker, gates (`auditar.sh`), reparo (`reparar.sh`), revisão cruzada (`revisar.sh`), correção dos achados e commit. Nunca push, hooks sempre ligados. Comando de validação inexistente (exit 127) vira status `ambiente`, sem gastar reparo.
5. **Ao receber a tabela/JSON**: leia só ela. Diff da branch **apenas** se `ler_diff=true` (risco alto, CALIBRANDO, revisão pulada). Em falha, o `despachar.sh` já roda `triar.sh` (Claude barato, sem ferramentas; `DESPACHAR_TRIAR=0` desliga) e imprime 1 linha por tarefa: `<tarefa>: <categoria> → <acao>: <ajuste>`. Leia só ela e aja pela ação, sem abrir logs (só se a triagem não resolver):
   - `reenviar_com_ajuste`: corrija o plano conforme o ajuste e redespache só aquela tarefa;
   - `reparar`: `reparar.sh` (com `CAUSA=` da triagem);
   - `claude_direto`: o Claude faz;
   - `escalar_joel`: pare e avise o Joel.
6. **Mesclar** (também em background): `bash ~/.claude/skills/multi-model-agent-router/scripts/mesclar.sh --integracao router/<lote> router/a router/b` (worktree própria, valida, repara; nunca toca main).
7. **E2E do lote (uma vez, no fim)**: tarefas com `validar` de Playwright/e2e não rodam no gate do worker (`auditar.sh` marca `e2e adiado`; o worker recebe ordem de não rodar e2e). Depois do `mesclar.sh`, o Claude roda o e2e na branch de integração, uma vez, com o comando do `validar`. Falhou: `reparar.sh` com o log, uma rodada. Nunca em paralelo com outras tarefas. Forçar no gate: `ROUTER_E2E=1`.
8. **Fim**: `tel-claude.sh --desde-marca <lote> --registrar <lote>`. **Relatório curto**: o que foi feito, branch de integração, quem fez cada parte, ✅/❌, fallbacks.

Tarefa avulsa sem lote: `rotear.sh` + `auditar.sh` + `reparar.sh` manuais (`references/worktrees-ambiente.md`). Nunca finja o trabalho do worker.

**Registro de entregas:** `executar.sh` e `reparar.sh` gravam os arquivos entregues em `.router/entregues/<lote>.txt` (`scripts/lib-entregues.sh`). O hook `hooks/router_edit_guard.sh` nega Edit/Write nesses arquivos: a correção passa por `reparar.sh`. `mesclar.sh` apaga o registro ao integrar o lote. Só cobre Edit/Write; escrita via Bash não é travada.

**Subagentes Claude:** operacional = sonnet/haiku; opus para planejamento/análise e, na execução, só em atividade complexa ou muito delicada (dinheiro, auth, migração, depuração difícil).

## Códigos de saída

`executar.sh`/`despachar.sh`: 0 pronto, 1 falha/ambiente, 3 cota, 4 sem vaga (o despachar espera e retenta), 2 uso/listas cruzadas.
`rotear.sh`: 0 ok | 1 ambiente/chave (avise o Joel) | 2 falhou 2 vezes | 3 todos os modelos do papel sem cota | 4 sem vaga.
`reparar.sh` (até 4 rodadas): 0 ok, 3 cota, 4 sem vaga, 5 travado, 6 esgotou (5 e 6: leia a causa raiz; `fluxos.md`).
`revisar.sh`: 0 aprovado, 1 reprovado, 3 cota, 4 sem vaga, 5 rotear falhou, 7 resposta inválida, 8 segredo no diff (modelo não chamado); no `executar.sh` 5/7 viram revisão "pulada" (`ler_diff=true`).

**Fallback de cota:** automático. Cota/429 ou modelo indisponível faz o `rotear.sh` passar ao próximo modelo grátis do papel (`fallback: de -> para`). Só com exit 3 (todos esgotados): Claude direto se o tier era pequeno, senão subagente sonnet. Avise no relatório.

**Turnos**: sem teto por padrão. Tarefa grande usa bem o contexto de 1 milhão de tokens e não deve ser cortada no meio. Para limitar, defina `ROTEAR_MAX_TURNS` conscientemente. O que reduz custo é o aproveitamento de cada turno: pedido com contexto colado, sem exploração repetida, e e2e fora do worker.

## Leia só se precisar

- `references/fluxos.md`: tabela de fluxos por situação, tiers detalhados, rodadas, escalonamento, paralelismo.
- `references/auditoria.md`: checklist completo, regras de risco alto, telemetria da auditoria, Fase 2 (revisor cruzado).
- `references/worktrees-ambiente.md`: executar/despachar, worktrees, chaves, `--bare`, `.env.test`, telemetria.
- `references/projetos.md`, `references/context7.md`, `references/modelo-pedido.md`.
