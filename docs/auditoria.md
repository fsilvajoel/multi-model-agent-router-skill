# Auditoria

Regra central: o Claude lê o mínimo, mas **nunca aprova sem os gates verdes**. O checklist autoavaliado do worker não é prova.

## Fluxo

1. `bash ~/.claude/skills/multi-model-agent-router/scripts/auditar.sh .router/<nome>.md`
   Gates mecânicos sem LLM: arquivos fora da lista, padrões proibidos (`any`, `@ts-ignore`, `.only`, `console.log`…), teste removido/skip, comando de validação + testes dos consumidores, digest do diff. Saída ≤15 linhas com ✅/❌, `RISCO: baixo|alto` e caminho do log. Exit 0 ok, 1 falhou, 2 uso.
2. Falhou → `reparar.sh .router/<nome>.md` direto, **sem passar pelo Claude** (até 4 rodadas, exit 0/3/4/5/6; ver `SKILL.md`). Depois, `auditar.sh` de novo.
3. Passou com **RISCO baixo** → o Claude lê só `git diff --stat` e os trechos que o digest sinalizar, confere as "regras que costumam escapar" (`projetos.md`) e commita.
4. **RISCO alto** → o Claude lê o `git diff` inteiro. Risco alto = dinheiro, auth, migração, contrato/schema compartilhado, teste removido.

Ajuste trivial (nome, import, typo) o Claude corrige direto, sem nova rodada.

## Checklist completo (o que os gates e a leitura devem cobrir)

1. **Escopo**: mexeu só nos arquivos da lista? Reverta o que estiver fora. Se o diff incluir teste que descreve um contrato antigo, o worker pode ter deixado passar a quebra (caso real: teste C29 do schema de `/health`). Procure teste que importe o que mudou: `grep -rl "<nome do export alterado>" apps packages --include=*.test.ts`.
2. **Validação e consumidores**: rode o comando de validação **e os testes de cada consumidor** do que mudou. Mudou schema, tipo ou função exportada de um pacote? Rode também os testes dos pacotes que o importam, não só o pacote editado.
3. **Qualidade**: segue as convenções do projeto; sem código duplicado nem morto; nomes consistentes; tipagem forte; arquitetura respeitada; sem complexidade desnecessária; **nenhuma API inventada** (na dúvida, `ctx7 docs`); compila; testes e lint passam.
4. **Regras que costumam escapar** do projeto em `references/projetos.md`.
5. **Resposta JSON do worker** (arquivos, criterios, ctx7, validacao, resumo): confira se `arquivos` bate com o `git status` e se há consultas ctx7 para as bibliotecas usadas.

## Telemetria da auditoria

Ao fechar: `bash ~/.claude/skills/multi-model-agent-router/scripts/tel-nota.sh <nome> <rodadas_claude> <fallback_sonnet:sim|nao> <leu_diff:sim|nao>`. É o dado para calibrar os limiares dos tiers e do RISCO.

## Fase 2 (implementada: `scripts/revisar.sh`)

Revisor cruzado por LLM: um modelo diferente do autor revisa o diff (só lê, não edita) e devolve achados com arquivo:linha, para o Claude não precisar ler o diff em RISCO baixo.

Uso (na raiz do worktree, depois de `auditar.sh` OK): `bash ~/.claude/skills/multi-model-agent-router/scripts/revisar.sh .router/<nome>.md`
- Gera `.router/<nome>-revisao.md` (objetivo, critérios, regras, diff contra `REVISAR_BASE` [padrão: upstream ou `main`] com não commitados e novos da lista do pedido, máx. ~60 KB, checklist) e chama `ROTEAR_EVITAR=<autor> rotear.sh ... revisor`; o autor vem de `.router/<nome>.modelo`.
- Resposta: JSON `{"veredito","achados":[{"gravidade":"grave|menor","arquivo","linha","descricao"}]}`; 1 retentativa se inválida. Grava `.router/<nome>.achados.json`; histórico em `~/.cache/multi-model-agent-router/revisoes.jsonl`.
- Saída: veredito, graves/menores, até 5 graves. Enquanto houver < 10 revisões imprime `CALIBRANDO n/10`: o Claude lê o diff inteiro e compara.
- Códigos: 0 aprovado | 1 reprovado (>=1 grave) | 2 uso | 3 cota | 4 sem vaga | 5 rotear falhou | 7 resposta inválida 2x | 8 diff com `.env*` (exceto `.env.test`) ou chave (modelo não é chamado).
- Testes: `bash scripts/testes/revisar/rodar.sh` (rotear falso via `REVISAR_ROTEAR_BIN`).

**Calibração (em curso: a linha CALIBRANDO conta as revisões):**
1. Em 10 tarefas, o Claude lê o diff completo **e** roda o revisor; compare os achados.
2. Aceitar o revisor só se perder **≤1 achado grave** nas 10.
3. Depois de ativo, o Claude relê o diff completo em **1 de cada 5** tarefas (amostragem) e registra se o revisor perdeu algo grave; se perder, volta a fase de calibração.

Até a calibração fechar, vale a regra acima (gates mecânicos + leitura mínima).
