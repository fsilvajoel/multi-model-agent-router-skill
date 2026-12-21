---
name: multi-model-agent-router
description: Padrão para todo desenvolvimento em qualquer projeto de ~/code. O Claude orquestra e roteia o trabalho para modelos grátis do OpenRouter, cada um no que faz melhor. O Nemotron Ultra rascunha arquitetura, PRD, ADR, RFC e modelagem. O Nemotron Ultra implementa código de produção e testes. O Nemotron 3.5 Super conserta build, lint, tipos e testes quebrados. O Claude recorta a tarefa, escreve o pedido, consulta a documentação oficial das bibliotecas pelo Context7 (ctx7), audita por gates mecânicos, faz o commit e reporta. Use sempre que for implementar uma feature, criar ou alterar endpoint, componente, serviço, migração ou teste, rascunhar ADR/PRD/RFC/spec, refatorar, ou quando build, lint, typecheck ou testes falharem, mesmo que o pedido não cite modelo nenhum, como em "implementa a rota X", "cria a tela Y", "escreve os testes de Z", "o build quebrou", "rascunha a ADR de W". Substitui a antiga nemotron-worker. Roteia por tiers: mudança pequena (≤40 linhas, ≤2 arquivos, sem teste novo), reparo com 1 erro óbvio, material sensível (segredo real) e produção o Claude faz direto, sem worker. Não use para decisão de produto nem para mudança em produção.
---

# Multi-Model Agent Router

Você (Claude) é o tech lead. Os workers são modelos grátis, rápidos e bons de volume, mas não viram a conversa e erram se o pedido for vago. Objetivo: poupar o seu limite sem perder qualidade. Pedido fechado; auditoria por gates, nunca por fé. O Claude lê o mínimo, mas **nunca aprova sem os gates verdes**.

## Papéis (`rotear.sh <pedido> <papel>`)

Os modelos de cada papel vêm de `scripts/modelos.conf` (1º = padrão, os demais = fallback automático). `checar-modelos.sh` confere se ainda são grátis. O modelo usado fica em `.router/<nome>.modelo`.

| Papel | Modelo padrão | Faz | Não faz |
|---|---|---|---|
| `arquiteto` | nemotron-3-ultra | arquitetura, PRD/ADR/RFC, modelagem, contratos | código (só pseudocódigo/assinaturas) |
| `redator` | nemotron-3.5-super-vl | doc simples já decidida | decisão de arquitetura |
| `construtor` | nemotron-3-ultra (reserva: 3.5-super) | código de produção e **testes** (frontend: sem teste de tela) | redesenhar arquitetura |
| `reparador` | nemotron-3.5-super (reservas: 3.5-lightning, glm-5.3, flint-v1.1) | build/lint/tipos/testes quebrados | feature nova; apagar teste para passar |
| `revisor` | nemotron-3-ultra (nunca o autor) | lê o diff e devolve achados; não edita | escrever código |

Decisão de produto é do Joel. Modelos `:free` podem guardar prompts: nada sensível sai daqui.

## Modelos Claude: Opus só em caso extremo

Vale para o orquestrador e para todo subagente Claude disparado por esta skill. **Na dúvida, o menor que dê conta.**

| Modelo | Uso |
|---|---|
| `haiku` | busca, leitura, resumo, edição pontual, triagem |
| `sonnet` (padrão) | orquestração, feature delimitada, testes, refactor, auditoria, revisão, fallback de cota |
| `opus` | exceção: o raciocínio exigido passa do Sonnet (critérios abaixo) |

**Opus exige pelo menos um:**
- depuração que **já falhou em Sonnet** (houve tentativa real e há evidência: o que foi tentado e o erro que ficou);
- arquitetura difícil: decisão cara de reverter, cruzando vários módulos, com trade-offs que o rascunho do `arquiteto` + Sonnet não fecharam.

**Não bastam sozinhos:** tocar em dinheiro, auth ou migração; tarefa grande ou com muitos arquivos; pressa; cota dos workers esgotada; "para garantir".

**Antes de disparar Opus**, escreva uma linha: `Opus porque: <critério> — <evidência>`. Sem essa linha, use Sonnet. Vale um disparo, para aquele problema; o resto volta a Sonnet/Haiku.

**Como operar:**
- Todo subagente leva `model` **explícito**: omitir herda o modelo da sessão (que pode ser Opus). Não use `fork` (herda sempre) quando a sessão estiver em Opus.
- A orquestração é trabalho de Sonnet. A skill não troca o modelo da sessão: se ela estiver em Opus e a tarefa não cumprir os critérios, avise o Joel em uma linha para usar `/model sonnet` e delegue o braçal a `sonnet`/`haiku`.

## Tiers (valores iniciais, calibrar pela telemetria)

| Tier | Quando | Quem |
|---|---|---|
| DIRETO | sensível/produção; ou ≤40 linhas, ≤2 arquivos, sem teste novo; ou reparo com 1 erro óbvio em 1 arquivo | Claude, sem worker |
| CONSTRUTOR | 40–300 linhas, ou ≥3 arquivos, ou teste novo | `executar.sh`/`despachar.sh` |
| REPARADOR | log >80 linhas, ou >3 erros distintos, ou 2ª tentativa falhou | `reparar.sh` |
| COMPLETO | contrato/schema, migração, módulo novo, >300 linhas ou cruza pacotes | arquiteto antes, depois construtor |

O tipo da mudança decide antes; a contagem de linhas desempata.

**Sensível** = arquivo com segredo real (`.env` real, chaves, credenciais). `.env.example`, compose, Dockerfile e CI **não** são sensíveis: contam linhas e arquivos como qualquer código. Teste, CI, lint ou tipos quebrados vão sempre a `reparar.sh`, salvo 1 erro óbvio em 1 arquivo.

## Regras duras (travadas por hook)

- **Subagente Claude nunca escreve código.** Código vai por `despachar.sh`/`reparar.sh`. Única exceção: plano B após exit 3 (cota esgotada).
- **Orquestração** (plano, disparo, receber resultado) fica na conversa principal, com `run_in_background` e aviso de conclusão. Nunca em subagente, nunca acompanhando no meio.
- **Todo pedido a subagente Claude leva uma linha `Router:`**: `Router: sem-codigo` ou `Router: fallback-exit3 <.router/x.resultado.json>` (o JSON precisa mostrar `status: cota`). Nunca escreva "quando se aplicar".
- **Registro de entregas**: `executar.sh` e `reparar.sh` gravam os arquivos entregues em `.router/entregues/<lote>.txt` (`lib-entregues.sh`). O hook `router_edit_guard.sh` nega Edit/Write nesses arquivos: correção passa por `reparar.sh`. `mesclar.sh` apaga o registro ao integrar o lote. Só cobre Edit/Write; escrita via Bash não é travada.
- **Turnos**: sem teto por padrão. Tarefa grande usa bem o contexto de 1 milhão de tokens e não deve ser cortada no meio. Para limitar, defina `ROTEAR_MAX_TURNS` conscientemente. O que reduz custo é o aproveitamento de cada turno: pedido com contexto colado, sem exploração repetida, e e2e fora do worker.

**Relatório final**, por tarefa: `tier X porque Y; worker sim/não`.
- Hooks que impõem isso (valem em `~/code`): `~/.claude/hooks/router_agent_guard.sh` (Agent/Task: `model` explícito, `Opus porque:`, linha `Router:`) e `~/.claude/hooks/router_edit_guard.sh` (Edit/Write: bloqueia passar de 40 linhas ou 2 arquivos de código; libera com `.router/fallback-exit3` apontando para um resultado com cota esgotada). Ignoram `.md`, `docs/`, `.router/`, `openspec/` e `.env*`.

## Passo a passo (fluxo em lote)

1. **Sessão nova (ou `/clear`) por tarefa/lote.** No início: `bash ~/.claude/skills/multi-model-agent-router/scripts/tel-claude.sh --marca <lote>`.
2. **Recorte**: leia a seção do projeto em `docs/projetos.md` (sem seção: `CLAUDE.md`/`AGENTS.md`, `.env` proibido). Uma tarefa = um pedido = lista fechada de arquivos; pedidos de um lote não podem cruzar listas. Docs pelo `ctx7` (`docs/context7.md`).
3. **Plano**: escreva o plano curto (formato em `docs/plano.md`: `# Lote:`, e por tarefa `objetivo`, `arquivos`, `criterios`, `validar`) em `.router/<lote>.plano.md`. O `expandir.sh` monta os pedidos completos (regras do projeto, referências, ctx7). Comandos de `validar` usam `python3` no Debian (não `python`).
4. **Disparo único**, na raiz do repo, com `run_in_background`; não acompanhe no meio:
   `bash ~/.claude/skills/multi-model-agent-router/scripts/despachar.sh .router/<lote>.plano.md`
   (também aceita diretório de pedidos ou pedidos `.md` soltos, de `docs/modelo-pedido.md`). Plano inválido: aborta com exit 2 e a mensagem do expandir; corrija o plano. Cada pedido vira worktree + branch `router/<nome>`: worker, gates (`auditar.sh`), reparo (`reparar.sh`), revisão cruzada (`revisar.sh`), correção dos achados e commit. Nunca push, hooks sempre ligados. Comando de validação inexistente (exit 127) vira status `ambiente`, sem gastar reparo.
5. **Ao receber a tabela/JSON**: leia só ela. Diff da branch **apenas** se `ler_diff=true` (risco alto, CALIBRANDO, revisão pulada). Em falha, o `despachar.sh` já roda `triar.sh` (Claude barato, sem ferramentas; `DESPACHAR_TRIAR=0` desliga) e imprime 1 linha por tarefa: `<tarefa>: <categoria> → <acao>: <ajuste>`. Leia só ela e aja pela ação, sem abrir logs (só se a triagem não resolver):
   - `reenviar_com_ajuste`: corrija o plano conforme o ajuste e redespache só aquela tarefa;
   - `reparar`: `reparar.sh` (com `CAUSA=` da triagem);
   - `claude_direto`: o Claude faz;
   - `escalar_joel`: pare e avise o Joel.
6. **Mesclar** (também em background): `bash ~/.claude/skills/multi-model-agent-router/scripts/mesclar.sh --integracao router/<lote> router/a router/b` (worktree própria, valida, repara; nunca toca main).
7. **E2E do lote (uma vez, no fim)**: tarefas com `validar` de Playwright/e2e não rodam no gate do worker (`auditar.sh` marca `e2e adiado`; o worker recebe ordem de não rodar e2e). Depois do `mesclar.sh`, o Claude roda o e2e na branch de integração, uma vez, com o comando do `validar`. Falhou: `reparar.sh` com o log, uma rodada. Nunca em paralelo com outras tarefas. Forçar no gate: `ROUTER_E2E=1`.
8. **Fim**: `tel-claude.sh --desde-marca <lote> --registrar <lote>`. **Relatório curto**: o que foi feito, branch de integração, quem fez cada parte, ✅/❌, fallbacks.

Tarefa avulsa sem lote: `rotear.sh` + `auditar.sh` + `reparar.sh` manuais (`docs/worktrees-ambiente.md`). Nunca finja o trabalho do worker.

**Melhorias (lote 1 theia):** (1) baseline de testes: falhas já existentes na base (`.router/<lote>.baseline`) não reprovam gate/mesclagem, `ROUTER_BASELINE=0` desliga; (2) preflight do ambiente (`Preflight:` no plano ou em `projetos.md`) antes das worktrees, `ROUTER_PREFLIGHT=0` desliga; (3) `falhou_revisao` com achado grave de design/contrato/segurança vai a `escalar_joel`, sem reparo (`ROUTER_ESCALAR_GRAVE=0` desliga); (4) `ambiente`/`falhou_gate` sem diff é reenviado 1 vez (`tentativas=2`; `DESPACHAR_REENVIO=0` desliga). Detalhes em `docs/fluxos.md` e `plano.md`.

## Códigos de saída

`executar.sh`/`despachar.sh`: 0 pronto, 1 falha/ambiente, 3 cota, 4 sem vaga (o despachar espera e retenta), 2 uso/listas cruzadas.
`rotear.sh`: 0 ok | 1 ambiente/chave (avise o Joel) | 2 falhou 2 vezes | 3 todos os modelos do papel sem cota | 4 sem vaga.
`reparar.sh` (até 4 rodadas): 0 ok, 3 cota, 4 sem vaga, 5 travado (inclui estourar `REPARAR_TIMEOUT_TOTAL`, 900 s), 6 esgotou, 7 `erro_de_plano` (erro só em arquivo fora da lista: `reenviar_com_ajuste`, restrinja o validar) (5 a 7: leia a causa raiz; `fluxos.md`).
`revisar.sh`: 0 aprovado, 1 reprovado, 3 cota, 4 sem vaga, 5 rotear falhou, 7 resposta inválida, 8 segredo no diff (modelo não chamado); no `executar.sh` 5/7 viram revisão "pulada" (`ler_diff=true`).

**Fallback de cota:** automático. Cota/429 ou modelo indisponível faz o `rotear.sh` passar ao próximo modelo grátis do papel (`fallback: de -> para`). Só com exit 3 (todos esgotados): plano B, Claude direto se o tier era pequeno, senão subagente sonnet com `Router: fallback-exit3 <resultado.json>` (o Claude direto em repo grande precisa de `.router/fallback-exit3` com o caminho do resultado). Avise no relatório.

**Turnos**: sem teto por padrão. Tarefa grande usa bem o contexto de 1 milhão de tokens e não deve ser cortada no meio. Para limitar, defina `ROTEAR_MAX_TURNS` conscientemente. O que reduz custo é o aproveitamento de cada turno: pedido com contexto colado, sem exploração repetida, e e2e fora do worker.

## Leia só se precisar

- `docs/fluxos.md`: tabela de fluxos por situação, tiers detalhados, rodadas, escalonamento, paralelismo.
- `docs/auditoria.md`: checklist completo, regras de risco alto, telemetria da auditoria, Fase 2 (revisor cruzado).
- `docs/worktrees-ambiente.md`: executar/despachar, worktrees, chaves, `--bare`, `.env.test`, telemetria.
- `docs/projetos.md`, `docs/context7.md`, `docs/modelo-pedido.md`.
