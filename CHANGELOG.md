# Changelog

## Não lançado

- **Melhorias que só existiam localmente.** Baseline de testes (`lib-baseline.sh`), preflight do ambiente, escalonamento de achado grave, reenvio de tarefa sem diff, `erro_de_plano` e tempo total no `reparar.sh`, telemetria que acha a sessão sozinha e até 10 workers em paralelo.
- **Modelos.** Nemotron Ultra constrói; Nemotron 3.5 Super conserta (reservas: Nemotron 3.5 Lightning, GLM 5.3 e Flint). Muse Ember saiu.
- **Correção:** os scripts apontavam para `references/`, que não existe no repositório; agora apontam para `docs/`.
- **E2E fora do worker.** O pedido manda não rodar Playwright nem subir servidor. O `auditar.sh` não roda `validar` com `playwright` ou `e2e` no gate da tarefa (marca "e2e adiado"). O Claude roda o e2e uma vez no fim do lote, na integração. Forçar no gate: `ROUTER_E2E=1`.
- **Turnos sem teto por padrão.** `ROTEAR_MAX_TURNS` só adiciona `--max-turns` quando definido. Tarefa grande usa o contexto de 1 milhão de tokens e não é cortada no meio.
- **Retry por timeout desligado por padrão.** Timeout (124) não repete no mesmo modelo; o reparador trata. `ROTEAR_SEM_RETRY_TIMEOUT=0` volta ao comportamento antigo.
- **Motivo:** a telemetria mostrou workers de e2e com mais de 100 turnos, reenviando centenas de milhares de tokens de entrada (quase tudo cache). O custo vinha de rodar Playwright dentro do worker.

## Pendências conhecidas

- Telemetria não registra `usage` nem `num_turns` em falha ou timeout. Hoje o custo de falhas fica invisível.
