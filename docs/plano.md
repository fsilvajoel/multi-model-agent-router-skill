# Plano de lote (entrada do `expandir.sh`)

O Claude escreve só este plano curto; `scripts/expandir.sh` gera os pedidos completos (formato de `modelo-pedido.md`). Saída do Claude custa caro: escreva o mínimo e deixe o script copiar regras do projeto, referências e docs do Context7.

```bash
bash ~/.claude/skills/multi-model-agent-router/scripts/expandir.sh plano.md [--saida <dir>] [--repo <dir>]
# padrão: <repo>/.router/<lote>/<tarefa>.md ; depois: despachar.sh .router/<lote>/
```

## Formato

```markdown
# Lote: parcelas-v1
Projeto: pilla
Contexto: Módulo lending. Valores em centavos (inteiro), nunca float.

## gerar-cronograma
papel: construtor | commit: feat(lending): generate installment schedule
objetivo: Criar a função que gera o cronograma de parcelas (Price) a partir de valor, taxa e prazo.
arquivos: packages/lending/src/schedule.ts, packages/lending/src/schedule.test.ts
referencia: packages/lending/src/money.ts
criterios:
- retorna uma parcela por mês, com soma igual ao valor financiado mais juros
- rejeita prazo menor que 1 com erro tipado
- teste cobre taxa zero e arredondamento da última parcela
validar: pnpm --filter @pilla/lending test

## rota-parcelas
objetivo: Expor GET /loans/:id/schedule usando gerar-cronograma.
arquivos: apps/api/src/lending/schedule.controller.ts
criterios:
- responde 404 quando o empréstimo não existe
- valida o parâmetro id com zod
validar: pnpm --filter @pilla/api typecheck
```

- Cabeçalho (antes do primeiro `##`): `# Lote:` (obrigatório, vira o nome do diretório), `Projeto:` (nome da seção de `projetos.md`; sem ele, usa o nome do diretório do repo), `Contexto:` (1 a 3 linhas, vale para todas as tarefas).
- `Preflight:` (opcional, repetível, 1 comando por linha): checagens do ambiente do gate, rodadas na raiz do repo por `despachar.sh` **antes de criar worktrees** (ex.: `Preflight: pg_isready -h localhost -p 5433`, `Preflight: .venv/bin/alembic heads`). Sem o campo, usa o item `**Preflight:**` da seção do projeto em `projetos.md` (sub-itens com o comando entre crases). Falhou: `ABORTADO: preflight falhou: <cmd>`, exit 1, nada é criado. `ROUTER_PREFLIGHT=0` desliga. O `validar` de migração de projeto com banco deve usar o mesmo ambiente (theia: `alembic upgrade heads`, plural).
- Por tarefa (`## <nome>`, só letras, números, `.`, `_`, `-`): `papel:` (padrão `construtor`) e `commit:` (padrão `feat: <nome>`), na mesma linha separados por ` | ` ou em linhas próprias; `objetivo:`, `arquivos:` (separados por vírgula; vira a lista fechada), `referencia:` (opcional), `criterios:` (lista com `-`), `validar:` (comando exato; uma linha, use `&&`).

## O que o script faz

- Preenche todas as seções do modelo de pedido; `Papel:` e `Commit:` ficam no cabeçalho (lidos por `executar.sh`).
- Regras do projeto: Idioma, Stack e "regras que costumam escapar" da seção de `projetos.md` (até 2,5 KB) e os arquivos sensíveis da seção em "Não toque".
- Referências: lista com "leia antes" e, de cada arquivo, até 40 linhas de assinaturas/exports (total até 6 KB), em citação `>` para não quebrar o parse das seções.
- Context7: até 3 libs do manifesto (`package.json`, `pyproject.toml`, `requirements*.txt`) citadas no objetivo/critérios ou importadas pelos arquivos de referência; consulta `ctx7 library` + `ctx7 docs --tag <versão>` com o objetivo como tópico, corta em 3 KB e guarda cache em `~/.cache/multi-model-agent-router/ctx7/<lib>@<versão>-<hash>.md`. Sem ctx7 ou com falha: segue e escreve `Context7: indisponível` no pedido (com os comandos para o worker consultar).
- Env: `EXPANDIR_CTX7_BIN` (troca o ctx7), `EXPANDIR_PROJETOS`, `EXPANDIR_CACHE`.

## Validações (exit 1, mensagem curta, nada é gerado)

- listas `arquivos` de tarefas diferentes se cruzam (inclui diretório com `/` e glob);
- falta `objetivo`, `arquivos`, `criterios` ou `validar`;
- critério vago: contém `bom`, `boa`, `adequad`, `melhorar`, `corretamente`, `de forma limpa` ou `etc`, ou tem menos de 3 palavras;
- arquivo sensível em `arquivos` ou `referencia`: `.env*` (exceto `.env.test`), `*.pem`, `*.key`, `*.p12`, `*.pfx`, `id_rsa*` e os sensíveis da seção do projeto;
- aviso (não aborta): primeira palavra de `validar` não existe no PATH.

Saída: até 8 linhas (pedidos, tamanhos, ctx7, projeto, avisos). Códigos: 0 ok, 1 plano inválido, 2 uso.

## Triagem de falhas (`triar.sh`)

Falhou? Não leia log. `bash scripts/triar.sh .router/ [--modelo haiku|sonnet]` junta resultado + trechos de log (sem segredos, até 15 KB) por tarefa falha, pergunta a um Claude barato (`claude -p`, sem ferramentas, 1 turno) e imprime até 5 linhas por tarefa: categoria (`pedido_vago|bug_modelo|ambiente|teste_fraco|conflito|cota|outro`) e ação (`reenviar_com_ajuste|reparar|claude_direto|escalar_joel`). Grava `.router/<nome>.triagem.json`. Cota/sem vaga: triagem local, sem chamar o modelo. Códigos: 0 ok, 1 nada para triar, 2 uso, 3 falha ao chamar o modelo. Env: `TRIAR_CLAUDE_BIN`, `TRIAR_MAX_BYTES`.

`falhou_revisao` com achado grave de design/contrato/segurança (ou reparador que já falhou/estourou o tempo nos achados) vira `escalar_joel` local (sem modelo, sem `reparar.sh`), com `achados_graves` no JSON e 1 linha `grave:` por achado. Só texto/lint continua indo ao reparo. `ROUTER_ESCALAR_GRAVE=0` desliga.
