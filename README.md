# Multi-Model Agent Router 🚀

Padrão de desenvolvimento para **Claude Code**: orquestração inteligente de modelos de IA especializados, cada um no que faz melhor.

## O Conceito

**Você** (Claude) é o tech lead. **Workers** (Nemotron, GLM, Flint) são modelos especializados e rápidos via OpenRouter. Claude recorta tarefas, escreve pedidos precisos, valida com gates mecânicos e integra o resultado. Resultado: mantém qualidade, economiza tokens.

```
┌─────────────────────────────────────────────────────┐
│  Tarefa → Claude recorta/escreve pedido             │
│  ├─ Arquiteto (Nemotron)  → ADR, schema, contratos │
│  ├─ Construtor (Ultra)    → código + testes        │
│  ├─ Reparador (3.5 Super)→ build, lint, tipos     │
│  └─ Revisor (Nemotron)    → audita o diff          │
│  ↓                                                   │
│  Gates mecânicos + commit automático                │
└─────────────────────────────────────────────────────┘
```

## Começar

### Instalação

```bash
# Copie para ~/.claude/skills/
cp -r . ~/.claude/skills/multi-model-agent-router

# Ou use direto do repo:
bash ./scripts/tel-claude.sh --marca meu-lote
```

### Uso Rápido

**1. Plano curto** (`docs/plano.md` para formato):
```markdown
# Lote: meu-lote

## Tarefa 1: endpoint GET /users
- objetivo: implementar endpoint que lista usuários com paginação
- arquivos: src/routes/users.ts, src/services/UserService.ts, tests/users.test.ts
- criterios: cobertura >80%, typecheck ✅, tests verdes
- validar: npm run test && npm run typecheck
```

Salve em `.router/meu-lote.plano.md`.

**2. Despache**:
```bash
bash ./scripts/despachar.sh .router/meu-lote.plano.md
```

Aguarde. Cada tarefa vira uma branch `router/tarefa-1`, `router/tarefa-2`, etc.

**3. Integre**:
```bash
bash ./scripts/mesclar.sh --integracao router/meu-lote router/tarefa-1 router/tarefa-2
```

**4. Reporte**:
```bash
bash ./scripts/tel-claude.sh --desde-marca meu-lote --registrar meu-lote
```

## Estrutura

```
.
├── README.md              ← você está aqui
├── SKILL.md              ← especificação técnica completa
├── LICENSE               ← Apache 2.0
├── docs/                 ← documentação técnica
│   ├── plano.md          ← formato do plano de tarefas
│   ├── modelo-pedido.md  ← template de pedido para workers
│   ├── context7.md       ← libs/ferramentas (desatualiza rápido; mantenha)
│   ├── projetos.md       ← config por projeto (~code/)
│   ├── fluxos.md         ← decisão de tiers, escalonamento
│   ├── auditoria.md      ← gates mecânicos, telemetria
│   └── worktrees-ambiente.md ← setup de worktrees e chaves
├── scripts/              ← orquestração (shell)
│   ├── rotear.sh         ← despacha 1 worker
│   ├── executar.sh       ← roda 1 tarefa de um plano
│   ├── despachar.sh      ← roda lote inteiro (cli principal)
│   ├── auditar.sh        ← valida com gates
│   ├── reparar.sh        ← até 4 rodadas de conserto
│   ├── revisar.sh        ← revisor cruzado
│   ├── mesclar.sh        ← integra branches
│   ├── tel-claude.sh     ← telemetria / registro
│   ├── tel-resumo.sh     ← relatório humanizado
│   ├── tel-nota.sh       ← anota eventos
│   ├── modelos.conf      ← lista de modelos grátis
│   ├── checar-modelos.sh ← verifica cota
│   ├── lib-pedido.sh     ← helpers
│   ├── expandir.sh       ← monta pedidos completos
│   ├── triar.sh          ← diagnóstico rápido (Haiku)
│   └── testes/           ← testes dos scripts (bash)
└── evals/                ← test suites para problemas tipo
    ├── adr-fila-jobs/
    ├── feature-endpoint-pilla/
    └── typecheck-quebrado/
```

## Fluxo Principal

| Etapa | Ator | O quê |
|-------|------|-------|
| **Recorte** | Claude | Leia projeto em `docs/projetos.md`, defina lista de arquivos por tarefa |
| **Plano** | Claude | Escreva `.router/lote.plano.md` com objetivos, arquivos, critérios, validação |
| **Despache** | CLI | `despachar.sh` cria branches, chama workers em paralelo (até 10) |
| **Auditoria** | Autom. | Gates (`auditar.sh`): typecheck, tests, lint, sem segredos no diff |
| **Reparo** | Autom. | Falhou? `reparar.sh` até 4 rodadas (o reparador conserta) |
| **Revisão** | Worker | Revisor (Nemotron) lê diff, retorna achados (fase 2: ainda em pilot) |
| **Integração** | CLI | `mesclar.sh` combina branches, resolve conflitos, valida |
| **Relatório** | CLI | `tel-resumo.sh` gera resumo pra CEO (Joel lê no celular) |

## Tiers (Quando chamar worker?)

| Tier | Quando | Quem |
|------|--------|------|
| **DIRETO** | ≤40 linhas, ≤2 arquivos, sem teste novo; ou sensível/produção | Claude, sem worker |
| **CONSTRUTOR** | 40–300 linhas, ≥3 arquivos, teste novo | Nemotron Ultra |
| **REPARADOR** | Falha no build/lint/typecheck | Nemotron 3.5 Super |
| **COMPLETO** | Contrato/schema novo, migração, módulo novo, >300 linhas | Arquiteto → construtor → reparador |

## Modelos & Papéis

| Papel | Modelo | Faz | Não faz |
|-------|--------|-----|---------|
| `arquiteto` | Nemotron Ultra | ADR, PRD, RFC, schema, contratos | código (só pseudocódigo) |
| `redator` | Nemotron 3.5 | docs já decididas | decisão arquitetural |
| `construtor` | Nemotron 3 Ultra | código produção + testes | redesenhar arquitetura |
| `reparador` | Nemotron 3.5 Super | build/lint/tipos/testes | feature nova |
| `revisor` | Nemotron Ultra | audita diff, achados | escrever código |

> Chaves OpenRouter: em `~/.claude/settings.local.json` (`OPENROUTER_API_KEY`, `OPENROUTER_SITE_URL`, `OPENROUTER_SITE_NAME`). Modelos grátis podem guardar prompts — **sem dados sensíveis**.

## Gates (Auditoria Automática)

Cada branch passa por:

- ✅ **Typecheck** (`tsc`, `python -m py_compile`, etc)
- ✅ **Tests** (`npm test`, `pytest`, etc)  
- ✅ **Lint** (`eslint`, `pylint`, etc)
- ✅ **Sem segredos** (não sai `.env`, token, senha em diff)
- ✅ **Validação customizada** (`validar:` no plano)

Falha → `reparar.sh` automático (até 4 rodadas).

## Telemetria

Tudo fica em `.router/<lote>/`:
- `.router/<lote>.plano.md` — plano original
- `.router/<lote>.log` — log da execução
- `.router/<lote>.json` — resultado por tarefa (status, tempo, achados)
- `.router/<lote>/` — dir com diffs, logs de worker, etc

**Registrar** (pra histórico):
```bash
bash ./scripts/tel-claude.sh --desde-marca meu-lote --registrar meu-lote
```

## Troubleshooting

| Problema | Solução |
|----------|---------|
| **Cota esgotada** | `checar-modelos.sh`; fallback automático (ver `SKILL.md` §Fallback) |
| **Worker errou** | `reparar.sh` até 4 rodadas; leia `.router/<lote>/` |
| **Merge conflict** | `mesclar.sh` resolve auto; se travado, manual + git add |
| **Teste falhando** | ✅ `auditar.sh` passa; ❌ leia output em `.router/` |
| **Exit code 2** | Plano inválido; leia mensagem do `expandir.sh` |
| **Exit code 3** | Cota de todos modelos; fale com Joel |

## Docs & Referências

- **[SKILL.md](SKILL.md)** — especificação técnica completa (tiers, fluxos, códigos saída)
- **[docs/fluxos.md](docs/fluxos.md)** — matriz de decisão por situação
- **[docs/auditoria.md](docs/auditoria.md)** — gates, checklist, telemetria
- **[docs/plano.md](docs/plano.md)** — template e regras de plano
- **[docs/modelo-pedido.md](docs/modelo-pedido.md)** — template de pedido para worker
- **[docs/projetos.md](docs/projetos.md)** — config por projeto de `~/code`
- **[docs/context7.md](docs/context7.md)** — libs, ferramentas, versões (atualizar frequentemente)
- **[docs/worktrees-ambiente.md](docs/worktrees-ambiente.md)** — setup de chaves, .env, telemetria

## Casos de Uso

### Feature pequena (≤40 linhas)
```bash
# Claude faz direto, sem worker
```

### Feature média (100–200 linhas)
```bash
# 1. Plano
echo '# Lote: feature-x
## Tarefa 1: endpoint GET /items
- objetivo: ...
- arquivos: src/routes.ts, tests/routes.test.ts
- criterios: ...
- validar: npm test' > .router/feature-x.plano.md

# 2. Despache
bash scripts/despachar.sh .router/feature-x.plano.md

# 3. Integre
bash scripts/mesclar.sh --integracao router/feature-x router/tarefa-1
```

### ADR + Implementação (arquitetura nova)
```bash
# 1. Arquiteto rascunha ADR
bash scripts/rotear.sh "Rascunha ADR para filas assíncronas no pilla" arquiteto

# 2. Leia ADR, refine
# 3. Plano com 3–4 tarefas
# 4. Despache (o construtor implementa)
bash scripts/despachar.sh .router/arquitetura.plano.md
```

### Build quebrado
```bash
# Reparador automático
bash scripts/reparar.sh "npm run build falhou: tipos errados"
```

## Contribuir

- Teste em `evals/` antes de mudar `scripts/`
- Atualizar `docs/context7.md` mensalmente (libs evoluem rápido)
- Relatórios em `.router/` com telemetria (via `tel-claude.sh`)

## Licença

Apache 2.0 — veja [LICENSE](LICENSE).

---

**Versão**: 1.0 (Fases A/B, Dec 2024)  
**Mantém**: [@fsilvajoel](https://github.com/fsilvajoel)  
**Usado em**: [pilla](https://github.com/fsilvajoel/pilla), [harness-ada](https://github.com/fsilvajoel/harness-ada), projetos de ~/code  

## Hooks (travas do Claude Code)

`hooks/` tem as travas em bash (exige `jq`, `git` e `realpath`). Não são instaladas sozinhas: o Claude Code só executa o que estiver em `~/.claude/hooks/` e registrado no `~/.claude/settings.json`:

```bash
mkdir -p ~/.claude/hooks && cp hooks/*.sh ~/.claude/hooks/ && chmod +x ~/.claude/hooks/*.sh
```

```json
"PreToolUse": [
  {"matcher": "Agent|Task", "hooks": [{"type": "command", "command": "/home/USUARIO/.claude/hooks/router_agent_guard.sh", "timeout": 5}]},
  {"matcher": "Edit|Write|MultiEdit|NotebookEdit", "hooks": [{"type": "command", "command": "/home/USUARIO/.claude/hooks/router_edit_guard.sh", "timeout": 5}]}
]
```

Valem só em sessão nova (ou depois de `/hooks`). Só atuam em `~/code` (variável `ROUTER_CODE_ROOT` muda a raiz).
