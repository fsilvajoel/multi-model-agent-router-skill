# Context7 (ctx7): documentação oficial das bibliotecas

O Context7 entrega, na hora, a documentação e exemplos **da versão** de uma biblioteca ou framework. Não há cache local: cada consulta busca a versão pedida (ou a mais próxima). Ele **complementa** as docs do projeto (CLAUDE.md, ADR, RFC, glossário). Em conflito, vale o projeto, e a divergência é anotada no relatório.

CLI instalado globalmente: `ctx7` (pacote npm `ctx7`). Funciona sem login, com limite menor. Se existir `CONTEXT7_API_KEY` no topo do `~/.bashrc`, o `rotear.sh` repassa a chave aos workers.

## Comandos

```bash
ctx7 library <nome> "<o que vai fazer>"        # acha o ID, ex.: /vercel/next.js, /prisma/docs
ctx7 docs <id> "<uma pergunta só>" --tag <versão>   # doc + exemplos da versão do projeto
ctx7 code <id> "<padrão>"                       # procura no código-fonte da biblioteca
ctx7 get-upgrade-guide <id> <de> [para]         # o que muda entre versões
ctx7 search "<pergunta>"                        # busca ampla, quando não sabe a biblioteca
```

Uma pergunta por consulta. Para dois conceitos, faça duas consultas, a não ser que a dúvida seja como eles interagem.

## Papel do orquestrador (antes de escrever o pedido)

1. Leia a versão real no manifesto do projeto (`package.json`, `pnpm-lock.yaml`, `pyproject.toml`, `requirements*.txt`). A versão vai em `--tag`. Sem ela, o Context7 serve a mais nova, e isso causa API errada.
2. Resolva os IDs com `ctx7 library` e escolha o de maior reputação/score que bata com a biblioteca do projeto.
3. Preencha a seção "Documentação (Context7)" do pedido: ID, versão e as perguntas que o worker deve fazer. Se a tarefa depende de um detalhe crítico (assinatura, opção de config), rode você a consulta e cole o trecho curto no pedido. Assim o worker não depende de achar sozinho.

## Papel do worker

- Consultar `ctx7 docs` antes de usar qualquer API de biblioteca que não esteja já usada do mesmo jeito no repositório.
- Na resposta final, listar as consultas feitas (ID, versão e pergunta).

## Documentação técnica (ADR, RFC, PRD, spec)

Todo documento técnico que cite comportamento de biblioteca ou framework traz, na seção de referências, as fontes consultadas no formato:

`Context7: /vercel/next.js @ 16.x — "route handler POST request body"`

e, quando a saída trouxer, a URL `Source:` que o ctx7 mostra.

## Auditoria (Claude)

Na revisão, qualquer import, função ou opção de biblioteca que você não reconheça com certeza é conferida com `ctx7 docs` (ou `ctx7 code`) antes de aceitar. "APIs alucinadas" é o erro mais comum dos modelos menores.

## Privacidade

As consultas vão aos servidores do Context7. Pergunte só coisas técnicas genéricas ("prisma transaction isolation level"), nunca regra de negócio, nome de cliente, dado ou trecho de arquivo sensível.
