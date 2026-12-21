# Fluxos, rodadas e escalonamento

Leia só se precisar do detalhe. O resumo está no `SKILL.md`.

## Fluxos por situação

| Situação | Sequência |
|---|---|
| Feature nova | arquiteto (plano) → Claude revisa → construtor → `auditar.sh` → `reparar.sh` se falhar → Claude fecha |
| Mudança em feature existente | construtor → `auditar.sh` → `reparar.sh` se falhar → Claude fecha |
| Bug | Claude lê o log e acha a causa raiz → reparador aplica → testes → até 4 rodadas (`reparar.sh`) → Claude fecha |
| Refatoração | arquiteto (estratégia) → construtor aplica → testes → `reparar.sh` se falhar → Claude fecha |
| Build/lint/typecheck/teste quebrado | `reparar.sh` (até 4 rodadas) → Claude |
| ADR/PRD/RFC | arquiteto rascunha → Claude revisa e manda as melhorias (rodada 2) → Joel aprova |

Feature pequena que não mexe em arquitetura (um endpoint num módulo que já existe, um componente) pula o arquiteto. O tier (ver `SKILL.md`) decide se há worker.

## Tiers: detalhes e desempate

Todos os números são **valores iniciais**, para calibrar pela telemetria (`tel-resumo.sh`, `tel-nota.sh`).

| Tier | Quando | Quem faz |
|---|---|---|
| DIRETO | sensível (segredo real; `.env.example`, compose, Dockerfile e CI não são)/produção; ou ≤40 linhas estimadas, ≤2 arquivos e sem teste novo; ou reparo com 1 erro óbvio em 1 arquivo (teste/CI/lint/tipos quebrados: `reparar.sh`) | Claude, sem worker |
| CONSTRUTOR + gates | 40–300 linhas, ou ≥3 arquivos, ou teste novo (teste é volume puro: sempre vale rotear) | construtor → `auditar.sh` |
| REPARADOR | log >80 linhas, ou >3 erros distintos, ou 2ª tentativa falhou | `reparar.sh` |
| COMPLETO | contrato/schema compartilhado, migração, módulo novo, >300 linhas ou cruza pacotes | arquiteto → revisão → construtor → gates |

O tipo da mudança decide antes; a contagem de linhas só desempata.

## Rodadas

- **Construtor**: se houver ❌ não trivial, mande uma rodada 2 com o arquivo `-r2` (o que já está ✅ e só os ❌, com arquivo:linha). Se falhar de novo, escalone.
- **Reparador**: até **4 rodadas**, dentro do `reparar.sh` (ele roda a validação, manda ao reparador a saída nova cortada no essencial mais o que a rodada anterior tentou). Para se o erro não mudou em 2 rodadas seguidas: o problema não é local.
- **Arquiteto**: revise o rascunho (coerência com as ADRs aceitas, trade-offs, riscos, o que falta) e mande as melhorias numa rodada 2. O documento sai com status **Proposto**. Quem aprova é o Joel.

## Escalonamento

- Construtor falhou 2 vezes → peça ao arquiteto para redesenhar **a abordagem daquela parte** e mande o plano novo ao construtor.
- Reparador esgotou as rodadas (exit 6) ou travou (exit 5) → você lê a causa raiz. Se ela for de desenho, peça análise ao arquiteto e regenere **só a parte afetada** com o construtor. Nunca reescreva a feature inteira por causa de uma falha local.
- Se ainda assim travar, relate ao Joel com o checklist e o log.

## Fallback de cota (exit 3, 429)

Ordem:
1. outro modelo grátis do mesmo papel (**planejado**: o `rotear.sh` ainda não tem modelo alternativo por papel);
2. Claude direto, se o tier era pequeno (DIRETO ou CONSTRUTOR de até ~100 linhas);
3. subagente `model: sonnet` ("leia `.router/x.md` e execute") só se o tier era grande, com a linha `Router: fallback-exit3 <resultado.json>` no pedido (o hook `router_agent_guard.sh` confere que o JSON mostra cota). Fora de exit 3, subagente Claude não escreve código.

Avise o fallback no relatório e em `tel-nota.sh` (`fallback_sonnet`).

## Paralelismo

Pedidos independentes rodam em paralelo (até 10) desde que as listas de arquivos **não se cruzem**. O construtor só começa depois que o plano do arquiteto foi revisado. Cada um com o seu `run_in_background`, ou um único comando com `wait` no fim. **Nunca** `( rotear.sh … ) &` em subshell: o aviso de "concluído" chega quando o wrapper sai, com workers ainda rodando. Antes de auditar: `pgrep -fc "claude -p Leia o arquivo .router"` deve dar 0. Em paralelo no mesmo repositório, uma worktree por pedido (ver `worktrees-ambiente.md`).

## Melhorias do lote 1 do theia (baseline, preflight, triagem, reenvio)

- **Baseline** (`ROUTER_BASELINE=0` desliga): o `despachar.sh` roda os `validar` do lote na base e grava as falhas existentes em `.router/<lote>.baseline` (1 id por linha; pytest `FAILED/ERROR id`, jest `FAIL arq`, mypy `arq:linha: error: ... [código]` vira `arq:código`; o pytest roda com `PYTEST_ADDOPTS=-rfE` para sempre imprimir o resumo; `-rN` explícito no comando anula). `auditar.sh`, `reparar.sh` e `mesclar.sh` (`--baseline <arq>`) só reprovam por falhas **novas** e logam `falha pré-existente ignorada: X`. Sem ids reconhecíveis: aviso e segue sem baseline.
- **Reparo fora da lista** (`REPARAR_FORA_LISTA=0` desliga): se todos os erros do gate estão em arquivos fora de `arquivos` (e que a tarefa não alterou), `reparar.sh` não chama o reparador: exit 7, status `erro_de_plano`, triagem local `reenviar_com_ajuste` ("restrinja o validar").
- **Tempo total do reparo** (`REPARAR_TIMEOUT_TOTAL=<s>`, padrão 900, `0` desliga): cobre validações, rodadas e fallbacks; estourou = exit 5 e mata a árvore de processos (rotear/claude/curl) que o script iniciou.
- **Telemetria em subagente**: `tel-claude.sh` sem `--sessao` usa `CLAUDE_CODE_SESSION_ID`, depois cwd, ancestrais, raiz do repo e worktrees `<repo>-wt*`; sem achar, avisa e sai 0 (use `--sessao <id|arquivo.jsonl>`).
- **Preflight** (`ROUTER_PREFLIGHT=0` desliga): comandos de `Preflight:` (plano) ou da seção do projeto, antes das worktrees; falha = exit 1 com 1 linha. Ver `plano.md`.
- **Triagem** (`ROUTER_ESCALAR_GRAVE=0` desliga): `falhou_revisao` com grave de design/contrato/segurança, ou reparador já falho, é `escalar_joel` sem chamar `reparar.sh`; `executar.sh` também não manda esse achado ao reparador, e o reparador que estoura 20 min não é repetido (`ROTEAR_SEM_RETRY_TIMEOUT`).
- **Reenvio** (`DESPACHAR_REENVIO=0` desliga): `ambiente`/`falhou_gate` com `+0 -0` é reenviado 1 vez após novo preflight; JSON e tabela trazem `tentativas` (`tentativas=2` na tabela).
