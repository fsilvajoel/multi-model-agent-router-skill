# Modelo do pedido ao worker

Copie para `.router/<nome-curto>.md` (ex.: `.router/rota-parcelas.md`) e preencha. O worker não viu a conversa: tudo o que ele precisa saber tem que estar aqui. Use frases curtas, sem ambiguidade e nada de "como combinamos". Corte as seções que não se aplicam ao papel.

Pedido a **subagente Claude** (não a worker) leva obrigatoriamente uma linha `Router: sem-codigo` ou `Router: fallback-exit3 <resultado.json>`; o hook `~/.claude/hooks/router_agent_guard.sh` nega sem ela. Nunca escreva "quando se aplicar".

Campos do cabeçalho (antes do primeiro `##`), lidos pelo `executar.sh`/`despachar.sh`; ambos opcionais, pedido antigo sem eles continua valendo:
- `Papel:` papel do worker. Padrão: `construtor`. Placeholder `<...>` conta como ausente.
- `Commit:` primeira linha da mensagem do commit (o script acrescenta `Co-Authored-By`). Padrão: `feat: <nome-do-pedido>`. Siga a convenção do projeto (`docs/projetos.md`), senão o hook de commit recusa.

````markdown
# Pedido: <título curto>
Papel: <arquiteto | redator | construtor | reparador>
Commit: <mensagem do commit, na convenção do projeto, ex.: feat(lending): generate installment schedule>

## Objetivo
<1–2 frases: o que deve existir no fim.>

## Contexto mínimo
<Só as regras do projeto que afetam ESTA tarefa, copiadas do CLAUDE.md/AGENTS.md, da ADR, da RFC ou da spec.
Para o construtor: cole o plano aprovado do arquiteto (ou o trecho dele) aqui.>

## Leia antes
- <caminho/arquivo> — <por que ler>

## Documentação (Context7)
Use o comando `ctx7` antes de usar qualquer API destas bibliotecas. Uma pergunta por consulta.
- `<id, ex.: /vercel/next.js>` versão `<x.y>`: `ctx7 docs <id> "<pergunta>" --tag <x.y>`
<Trecho crítico já consultado pelo orquestrador, se houver.>
As docs do projeto vencem em caso de conflito; se achar conflito, diga na resposta.

## Pode criar ou alterar (só estes)
- <caminho/arquivo>
<Se mudar schema, tipo ou contrato compartilhado: inclua também os testes que descrevem o contrato antigo (ex.: um teste que espera o corpo sem o campo novo). Sem isso, o worker deixa a quebra passar.>

## Não toque
- Qualquer arquivo fora da lista acima.
- Nunca leia, imprima, copie nem mencione o conteúdo de `.env` ou `.env.*` (exceto `.env.test`), nem de chaves/tokens/senhas.
- <Arquivos sensíveis do projeto, de docs/projetos.md.>

## Regras
- Idioma: <conforme a seção do projeto em docs/projetos.md>.
- Tipagem forte (TypeScript: sem any, @ts-ignore, eslint-disable; Python: anotações, sem Any).
- Não faça commit nem push. Não instale dependência nova sem estar listada aqui.
- Arquiteto: não escreva código de implementação além de pseudocódigo e assinaturas. Status do documento: Proposto.
- Construtor: não mude arquitetura, estrutura de pastas nem modelagem de domínio. Se o plano não fechar, pare e explique.
- Reparador: corrija o código existente com a menor mudança possível. Não crie arquitetura nova nem apague teste para passar.
- <Se for ADR/teste: mande ler a skill/modelo indicado em docs/projetos.md.>

## Critérios de pronto
- [ ] <item verificável 1>
- [ ] <item verificável 2>

## Como validar
Comando exato num bloco de código (o `auditar.sh` e o `reparar.sh` leem e executam só este bloco; um comando por linha). Rode e só termine com tudo passando.
```bash
<ex.: pnpm typecheck && pnpm test --filter lending>
<Se mudou contrato compartilhado, inclua os testes dos consumidores: pnpm --filter @pilla/schemas test && pnpm --filter @pilla/api exec vitest run src/core/http/health.controller.test.ts>
```

## Resposta final
Responda SÓ com uma linha JSON, nada além disso (sem explicação longa, sem markdown em volta):
{"arquivos":["caminho"],"criterios":[{"i":1,"ok":true,"nota":"≤1 linha"}],"ctx7":[{"id":"/x/y","versao":"1","pergunta":"..."}],"validacao":"ok|falhou","resumo":"≤2 frases"}
````

## Pedido do reparador

Gerado automaticamente por `scripts/reparar.sh` (laço de até 4 rodadas, com detecção de erro repetido; `CAUSA="..."` no ambiente preenche a causa provável). Escrito à mão, usa o mesmo modelo, com estas seções no lugar de Objetivo e Contexto:

```markdown
## Objetivo
Fazer `<comando>` passar sem mudar o comportamento esperado.

## Falha atual
<Saída do comando, cortada no essencial: primeiro erro de cada arquivo, stack trace até o código do projeto.>

## Causa provável (do orquestrador)
<1 parágrafo: o que o Claude concluiu ao ler o erro. Em bug, a causa raiz já identificada.>

## Rodada <n> de 4
<A partir da 2: o que a rodada anterior tentou e por que não bastou.>
```

## Rodada 2 (correção de construtor ou arquiteto)

Use o mesmo arquivo com o sufixo `-r2` (ex.: `.router/rota-parcelas-r2.md`) e troque "Objetivo" e "Critérios de pronto" por:

```markdown
## Objetivo
Corrigir só os itens ❌ abaixo, sem desfazer o que já está certo.

## Já está certo (não mexa)
- ✅ <item>

## Falta corrigir
- ❌ <item> — <o que está errado, com arquivo:linha e o comportamento esperado>
```

Para o arquiteto, "Falta corrigir" traz a revisão do Claude: as melhorias sugeridas, cada uma com a seção do documento e o porquê.
