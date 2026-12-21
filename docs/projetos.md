# Projetos: dados para o multi-model-agent-router

Use a seção do projeto atual (a raiz é `git rev-parse --show-toplevel`). Se o projeto não estiver aqui, use só o `CLAUDE.md` e o `AGENTS.md` dele e trate `.env` como proibido no pedido.

Em toda seção: o que está em "Sensíveis" nunca entra no pedido nem vai a nenhum worker externo. Os modelos `:free` do OpenRouter podem guardar os prompts.

---

## Theia

- **Raiz:** `~/code/theia`
- **Idioma:** pt-BR em tudo (código, nomes de teste, mensagens, docs, commits).
- **Stack:** Python (FastAPI, Postgres). Tipagem: anotações de tipo em tudo, sem `Any`.
- **Sensíveis:** `.env`, `docs/custos_MVP_WhatsApp.xlsx`, `docs/projetoTDH.md`, `docs/pesquisa/`.
- **Regras que costumam escapar:**
  - nenhum dado de saúde: não perguntar diagnóstico, remédio nem humor;
  - nunca alegar que trata TDAH;
  - tom acolhedor, sem culpa, frases curtas;
  - respostas numeradas 1/2/3;
  - lembrete em até 3 toques; "Fiz" cancela os próximos.
- **Validação:** `pytest`. Teste de migração: o `validar` usa o banco de dev em `localhost:5433` e `alembic upgrade heads` (plural: há 2 cabeças por causa do Procrastinate; `upgrade head` falha).
- **Preflight:**
  - `pg_isready -h localhost -p 5433`
  - `.venv/bin/alembic heads`
- **ADR:** mande ler `.claude/skills/nova-adr/SKILL.md`, exceto o passo de commit.
- **Specs:** OpenSpec. Regras e formato em `openspec/config.yaml` e nas specs vigentes em `openspec/specs/`.
- **Commit:** em pt-BR, dizendo o que mudou. O CLAUDE.md do projeto não detalha formato.
- **Skills e arquivos a mandar ler:** `.claude/skills/nova-adr/SKILL.md` (ADR); `openspec/config.yaml` (spec).

---

## pilla

- **Raiz:** `~/code/pilla`. Monorepo TypeScript com pnpm e turbo. Repositório **público**.
- **Leia antes** (já conferidos): `CLAUDE.md`, `AGENTS.md`, `docs/README.md`.
- **Idioma (ADR-0012):** código, nomes de teste, commits e títulos de PR em inglês. Docs, comentários, corpo de PR e textos do sistema em pt-BR. Nomes do domínio: `docs/glossario.md`.
- **Sensíveis:** `.env` e `.env.*`, exceto `.env.example`.
- **Regras que costumam escapar:**
  - repositório público: nada de IP, senha, token ou detalhe de infraestrutura em arquivo versionado;
  - só implementar PRD/RFC **Aprovado** e ADR **Aceito**; citar os IDs (regras `RN-…`, `ADR-…`) no commit, no corpo e no PR;
  - nome de termo novo entra no glossário antes do código;
  - tipagem forte: TypeScript sem `any`, `@ts-ignore`, `eslint-disable`, `.only`, `.skip`, `console.` nem TODO sem ID;
  - nunca `float` para dinheiro;
  - ADR aceita não é editada: cria-se outra que a substitui;
  - nunca ler nem escrever tabela de outro módulo;
  - **harness Ada suspenso:** no pedido, não cite gates, `estado.json` nem `check:status`.
- **Validação:** `pnpm test`, `pnpm typecheck`, `pnpm lint`. Tudo: `pnpm verify`.
- **Testes de frontend:** sem teste de tela nesta fase (ADR-0017, emenda de 19/11, citada em `docs/pendencias/DEF-008.md`). Testes só em lógica de backend. Atenção: o ADR-0017 também prevê Vitest para lógica extraída de tela e Playwright para fluxos críticos. Em dúvida, pergunte ao Joel.
- **ADR nova:** modelo em `docs/adr/_modelo.md`. PRD em `docs/prd/`, RFC em `docs/rfc/` (modelo em `docs/rfc/_modelo.md`).
- **Commit:** Conventional Commits em inglês, por exemplo `feat(lending): generate installment schedule`. Validado por commitlint no `lefthook.yml`. Nunca use `--no-verify`.
- **PR:** título em inglês; corpo em pt-BR.
- **Skills e arquivos a mandar ler:** `.claude/skills/escrever-teste/SKILL.md` (ao pedir testes); `docs/adr/_modelo.md` (ao pedir ADR).

---

## Projeto novo

Se o projeto não tiver seção aqui: leia só o `CLAUDE.md` e o `AGENTS.md` da raiz (se existirem) e pergunte ao Joel as regras que faltam antes de delegar. Trate `.env` como proibido.
