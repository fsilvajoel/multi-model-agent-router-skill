# Contribuindo

## Desenvolvimento Local

```bash
# Clone
git clone git@github.com:fsilvajoel/multi-model-agent-router-skill.git
cd multi-model-agent-router-skill

# Setup chaves (opcional, pra testar scripts)
export OPENROUTER_API_KEY=sk-...
export OPENROUTER_SITE_URL=http://seu-site.com
export OPENROUTER_SITE_NAME="seu-nome"
```

## Testando

Cada `scripts/*/rodar.sh` é um teste isolado:

```bash
# Teste individual
bash scripts/testes/expandir/rodar.sh
bash scripts/testes/executar/rodar.sh
bash scripts/testes/revisar/rodar.sh

# Todos
for t in scripts/testes/*/rodar.sh; do bash "$t" || break; done
```

## Adicionando Nova Tarefa de Teste

1. Crie `scripts/testes/meu-teste/`:
   - `rodar.sh` — script executável que valida algo
   - Pode chamar o script da skill (ex: `bash ../../expandir.sh ...`)
   - Exit 0 = passou; qualquer outro = falhou

2. Exemplo:
```bash
# scripts/testes/meu-teste/rodar.sh
#!/bin/bash
set -e

# Sua validação aqui
bash ../../expandir.sh > /tmp/out.txt
grep "✓" /tmp/out.txt || exit 1
echo "✓ meu-teste passou"
```

## Manutenção de `docs/context7.md`

Libs e ferramentas envelhecem rápido. Update mensal:
- Node/npm versões
- Python libs
- TypeScript > 5.x?
- Novas flags de CLI tools

Adicione links pra docs oficiais.

## Regras

### Scripts

- Use `set -e` (falha rápido)
- Testar `$?` explicitamente pra colocar em log
- Output estruturado: `✓ msg` / `✗ msg` / `INFO: msg`
- Sem hardcodes de path; use variáveis
- Suporte a `DEBUG=1` (bash -x)

### Docs

- Markdown limpo, nada de HTML
- Links relativos (`docs/fluxos.md` não `/docs/`)
- Comandos com `bash` não `sh`
- Code blocks com linguagem: `\`\`\`bash`, `\`\`\`json`, etc

### Telemetria

- Registre timestamps: `date -u +%s` (unix epoch)
- Resultados em JSON (`.router/<lote>.json`)
- Diffs em `.router/<lote>/diffs/`
- Logs de worker em `.router/<lote>/logs/`

## Bugfix / Feature

1. Abra issue descrevendo o problema
2. Se for seu projeto (pilla, harness-ada), faça a mudança
3. Teste com `evals/`
4. Commit + PR pra main

## Discussão

- Issues: bugs, features, ideias
- Conversa: #dev (nosso Slack)
- Tech lead: [@fsilvajoel](https://github.com/fsilvajoel)

---

Muito obrigado por contribuir! 🚀
