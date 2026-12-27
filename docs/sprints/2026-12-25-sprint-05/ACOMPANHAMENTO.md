# Sprint 5 — acompanhamento

Estado do registro: **documento criado em 25/12/2026 para registrar o andamento da #148 e uma pendência de ambiente. Sem planning aprovada e sem datas definidas. Não é aceite de entrega.**

*As seções 1 a 5 são a fotografia de 25/12/2026 e permanecem como foram escritas naquela data. O período da sprint foi decidido em 27/12/2026 e consta na seção 6.1; a situação da migração `032`, inclusive o caráter de proposta do destino, consta na seção 6.4.*

## 1. Calendário e fonte

| Informação | Referência |
|---|---|
| Início | **A definir pelo responsável.** O nome da pasta usa a data do primeiro registro (25/12/2026), não uma data de início decidida. |
| Duração e término | A definir pelo responsável. |
| Fuso | America/Sao_Paulo |
| Sprint anterior | [Sprint 4](../2026-11-30-sprint-04/ACOMPANHAMENTO.md), com término inclusivo em 13/12/2026. Não há registro de encerramento dela em `main`. |
| Project | [Plataforma do Reino](https://github.com/users/dgnoleto/projects/2). Iteração "Sprint 5" não conferida nesta atualização. |

## 2. Planning

Não há planning aprovada para esta sprint. Objetivo, capacidade, itens selecionados e prioridades ficam pendentes de decisão do responsável.

## 3. Andamento e registros

### 3.1 Issue #148 — Replay de comando não revalida autoridade do operador

| Dado | Situação em 25/12/2026 | Fonte |
|---|---|---|
| Migração 032 | Aplicada no TESTE (`yshmtmjqwwsjrclhaqaf`), após pré-checagem limpa e pós-checagem com bloco 1a presente e permissões corretas | Registro do próprio executor nesta sessão; conferência direta por consulta somente leitura |
| Ensaio no TESTE | Executado com ROLLBACK no commit `b4aafc9`, sem erro. A mensagem NOTICE "ENSAIO 032 OK" não foi observada na ferramenta; a conclusão é indireta | Comentário na issue #148 |
| Revisão do Codex | P148-REV-OPCAO-A-06 sobre `b4aafc9`: **Aprovado**, sem achados bloqueantes. Ressalvas: asserções SQL sem execução independente pelo revisor; independência reduzida | Comentário na issue #148 (id 8068097251) |
| PR #175 | Mergeado em `main` como `d4bbc37`, com SHA travado em `b4aafc9` | GitHub |
| Issue #148 | Fechada pelo responsável em 25/12/2026 às 13:59 UTC (motivo "completed") | GitHub |
| Corpo da issue | Critérios 1 a 5 ainda desmarcados no texto. Atualização proposta, sem publicação, aguardando autorização | Diff de 25/12/2026 |

### 3.2 Decisão sobre o PILOTO

Migração 032 **não será aplicada no PILOTO (`jvpctgqudvjealzileib`) nesta sprint**, por decisão do responsável em 25/12/2026. Coerente com o comentário da issue de 12/12/2026. Condição para retomar: ensaio prévio em banco descartável e autorização escrita específica do responsável.

## 4. Pendências

| Item | Motivo | Destino |
|---|---|---|
| Aplicação da 032 no PILOTO | Decisão de 25/12/2026 | Próxima sprint, com autorização escrita |
| Atualização dos critérios no corpo da #148 | Aguardando autorização do responsável | Ação separada |
| Encerramento da Sprint 4 | Não há registro de encerramento em `main` | Verificar com o responsável |
| Resultado histórico do replay de saída | Pode diferir do estado atual se o operador for readmitido | Limite registrado no PR e na issue |
| Leituras por equipe sem controle de versão (#180) | Respostas vencidas em TeamsPage, anteriores à #152, expostas pela exclusão de função (#152) | Issue #180, fora do escopo da #152 |

## 5. Limites

Este registro não autoriza commit, push, PR, merge, SQL, alteração de issue ou Project. Não declara aceite de entrega.

## 6. Encerramento

Estado do registro: **encerramento aceito pelo responsável em 27/12/2026**. Consolidado em 27/12/2026 pelo Claude (orquestrador), com autorização expressa do responsável.

### 6.1 Identificação

- Objetivo: **não houve planning aprovada e não há objetivo registrado.** Este encerramento não constrói um objetivo retroativo.
- Período inclusivo: 14 a 27/12/2026, definido pelo responsável em 27/12/2026 como corte retrospectivo, para não deixar vão após o término da Sprint 4 em 13/12/2026; fuso America/Sao_Paulo. O nome da pasta usa 25/12/2026, data do primeiro registro, que cumpre função distinta da data de início aqui adotada.
- Corte das evidências: repositório e issues em 27/12/2026, com `main` em `a2e1d62`.
- Project: iteração não conferida neste encerramento.

### 6.2 Resultado frente ao objetivo

Sem planning aprovada, não há compromisso contra o qual medir o resultado. O que se registra é o movimento do período, contado em America/Sao_Paulo: **25 PRs integradas em `main` e 17 issues fechadas**. O resultado operacional registrado da frente principal é que as migrações `030` e `031` foram aplicadas no piloto e o front-end correspondente foi publicado, com um item da verificação funcional em cobertura parcial, a [#167](https://github.com/dgnoleto/escala-do-reino/issues/167) mantida aberta e a revisão do runbook da Janela B pendente.

### 6.3 Entregas com evidência relida neste encerramento

Cada linha registra quem produziu a evidência de origem, o que foi relido na consolidação e por quem. Nenhuma linha afirma reconferência das execuções originais.

| Resultado | Evidência de origem e quem a produziu | O que a consolidação de 27/12/2026 releu | Limites |
|---|---|---|---|
| Aplicação da `030` no piloto | Saídas de `verify` aprovado e de comparação com 59/59 chaves, produzidas pela execução do operador por `psql` na conexão direta; registradas no [registro da Janela A](../../historico/2026-12-27-janela-a-030-031-piloto.md) | O registro citado. As leituras diretas do catálogo do piloto ali descritas foram feitas por Claude durante a execução da janela, no mesmo dia, e não foram repetidas na consolidação | A consolidação não repetiu leitura de ambiente; as leituras da janela constatam estado no instante em que foram feitas e não reproduzem o resultado das execuções |
| Aplicação da `031` no piloto | Idem, com 91/91 chaves | Idem | Idem |
| Publicação do front-end (Janela B) | Build concluído e commit de origem vêm dos metadados da Hostinger; registrados no [registro da Janela B](../../historico/2026-12-27-janela-b-deploy-front-piloto.md) | O registro citado. A leitura do bundle servido em produção ali descrita, que constatou a presença dos nomes pesquisados e a referência ao projeto do piloto, foi feita por Claude durante a execução da janela, no mesmo dia | A leitura do bundle não demonstra a origem em `main` nem o SHA do build, que vêm dos metadados |
| Verificação funcional após a publicação | Cinco dos seis itens do roteiro aprovados, executados pela product owner na interface, com a própria conta | O registro citado. A leitura do banco do piloto ali descrita, que constatou estado compatível com os resultados relatados, foi feita por Claude durante a execução da janela, no mesmo dia | Leituras de banco e de bundle **não** reconferem resultados obtidos na interface |

As demais issues e PRs do período não tiveram critérios reconferidos neste encerramento.

### 6.4 Pendências e motivos

| Item | Critério pendente | Motivo e grau de certeza | Impacto | Próximo passo proposto | Decisão do PO/PM |
|---|---|---|---|---|---|
| [#167](https://github.com/dgnoleto/escala-do-reino/issues/167) | Recusa do servidor para líder fora da lista não exercitada no piloto | Confirmado: pela interface, com a lista vazia, a situação não é alcançável pela navegação normal | Lacuna de verificação; sem impacto demonstrado em uso | Exercitar pela corrida descrita no comentário de 27/12 na issue | Lacuna registrada pelo responsável como motivo para manter a issue aberta em Backlog |
| [#166](https://github.com/dgnoleto/escala-do-reino/issues/166) | Revogação dos defaults de privilégio do postgres no piloto | Confirmado: fora do escopo das janelas de 27/12; os manifestos daquelas janelas não cobrem `pg_default_acl` | Escopo próprio | Janela própria a partir de 16/01/2027 | Mantida em Backlog |
| Migração `032` no piloto | Aplicação | Confirmado: decisão do responsável em 25/12/2026, registrada na seção 3.2 | A frente da [#148](https://github.com/dgnoleto/escala-do-reino/issues/148) permanece somente no teste | Destino proposto: próxima sprint, condicionado a ensaio prévio em banco descartável e autorização escrita | Sem decisão registrada para a sprint de destino |
| Critérios no corpo da [#148](https://github.com/dgnoleto/escala-do-reino/issues/148) | Caixas 1 a 5 desmarcadas no texto da issue | Confirmado: atualização proposta em 25/12/2026, sem publicação, aguardando autorização | O corpo da issue não registra o estado dos critérios | Publicar a atualização com autorização | Pendente |
| Revisão do runbook da Janela B | Revisão independente da versão reescrita | Confirmado: integrada sem quarta rodada, por decisão do responsável | Runbook em uso sem revisão da forma atual | Revisar como documento inteiro | Declarada na seção 6 do registro da Janela B |
| Planning desta sprint | Objetivo, capacidade e itens selecionados | Confirmado: não houve | Impede medir resultado contra compromisso | Registrar a planning da Sprint 6 antes de iniciá-la | Pendente |

### 6.5 Qualidade, riscos e verificações

| Verificação | Evidência e resultado | Classe | Tratamento |
|---|---|---|---|
| Comparação de catálogo da `030` no piloto | Conforme o registro da Janela A: reprovada na primeira aplicação, aprovada após correção | Ressalva | Incidente tratado no mesmo dia |
| Corrupção de acentos na primeira aplicação da `030` | Conforme o mesmo registro: detectada apenas pela comparação; o `verify` aprovou nas duas execuções | Ressalva | Corrigida por reaplicação com `PGCLIENTENCODING=UTF8`; pré-condição criada nos dois procedimentos |
| Reativação do deploy automático ao publicar | Conforme o registro da Janela B: ocorrida e removida em seguida, com conferência posterior | Ressalva | Sequência obrigatória acrescentada ao passo 1 da Janela B |
| Caminho de volta da publicação | Conforme o mesmo registro: instrução anterior não era executável; branch `prod/rollback-7101b9a` criada | Ressalva | Seção 4(c) dos dois procedimentos reescrita |
| Critérios de aceite das demais issues do período | Não reconferidos neste encerramento | Não executado | Consultar cada issue e seus PRs |

### 6.6 Passagem e aceite

- Estado atual e versão de referência: [`docs/ESTADO-ATUAL.md`](../../ESTADO-ATUAL.md), seção de 27/12/2026; `main` em `a2e1d62` no corte deste registro.
- Ambiente relevante: piloto com banco e front na versão nova; ponto de retorno da publicação na branch `prod/rollback-7101b9a`.
- Último passo comprovado: Janela B aprovada pela product owner, com um item em cobertura parcial.
- Planejamento seguinte: **não há planning da Sprint 6 registrada.** Registrar antes de iniciar.
- Conferência do registro: Claude (orquestrador), 27/12/2026, por leitura das issues e PRs pela API do GitHub e, para a seção 6.3, pelas releituras ali descritas.
- Aceite do encerramento pelo responsável: **aprovado em 27/12/2026**, nos termos registrados nesta seção e com os limites que ela declara, em especial o da cobertura parcial de um item da verificação funcional e o de que os critérios das demais issues do período não foram reconferidos.
