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
| DIRETO | sensível/produção/`.env`; ou ≤40 linhas estimadas, ≤2 arquivos e sem teste novo; ou reparo com 1 erro óbvio | Claude, sem worker |
| CONSTRUTOR + gates | 40–300 linhas, ou ≥3 arquivos, ou teste novo (teste é volume puro: sempre vale rotear) | construtor → `auditar.sh` |
| REPARADOR | log >80 linhas, ou >3 erros distintos, ou 2ª tentativa falhou | `reparar.sh` |
| COMPLETO | contrato/schema compartilhado, migração, módulo novo, >300 linhas ou cruza pacotes | arquiteto → revisão → construtor → gates |

O tipo da mudança decide antes; a contagem de linhas só desempata.

## Rodadas

- **Construtor**: se houver ❌ não trivial, mande uma rodada 2 com o arquivo `-r2` (o que já está ✅ e só os ❌, com arquivo:linha). Se falhar de novo, escalone.
- **Reparador**: até **4 rodadas**, dentro do `reparar.sh` (ele roda a validação, manda ao Flint a saída nova cortada no essencial mais o que a rodada anterior tentou). Para se o erro não mudou em 2 rodadas seguidas: o problema não é local.
- **Arquiteto**: revise o rascunho (coerência com as ADRs aceitas, trade-offs, riscos, o que falta) e mande as melhorias numa rodada 2. O documento sai com status **Proposto**. Quem aprova é o Joel.

## Escalonamento

- Construtor falhou 2 vezes → peça ao arquiteto para redesenhar **a abordagem daquela parte** e mande o plano novo ao construtor.
- Reparador esgotou as rodadas (exit 6) ou travou (exit 5) → você lê a causa raiz. Se ela for de desenho, peça análise ao arquiteto e regenere **só a parte afetada** com o construtor. Nunca reescreva a feature inteira por causa de uma falha local.
- Se ainda assim travar, relate ao Joel com o checklist e o log.

## Fallback de cota (exit 3, 429)

Ordem:
1. outro modelo grátis do mesmo papel (**planejado**: o `rotear.sh` ainda não tem modelo alternativo por papel);
2. Claude direto, se o tier era pequeno (DIRETO ou CONSTRUTOR de até ~100 linhas);
3. subagente `model: sonnet` ("leia `.router/x.md` e execute") só se o tier era grande.

Avise o fallback no relatório e em `tel-nota.sh` (`fallback_sonnet`).

## Paralelismo

Pedidos independentes rodam em paralelo (até 6) desde que as listas de arquivos **não se cruzem**. O construtor só começa depois que o plano do arquiteto foi revisado. Cada um com o seu `run_in_background`, ou um único comando com `wait` no fim. **Nunca** `( rotear.sh … ) &` em subshell: o aviso de "concluído" chega quando o wrapper sai, com workers ainda rodando. Antes de auditar: `pgrep -fc "claude -p Leia o arquivo .router"` deve dar 0. Em paralelo no mesmo repositório, uma worktree por pedido (ver `worktrees-ambiente.md`).
