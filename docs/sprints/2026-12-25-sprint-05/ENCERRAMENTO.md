# Encerramento — Sprint 5 (14 a 27/12/2026)

Estado do registro: **rascunho — aceite do responsável pendente**.

## Identificação

- Projeto/quadro: [Plataforma do Reino](https://github.com/users/dgnoleto/projects/2). Iteração não conferida neste encerramento.
- Objetivo e período inclusivo: **não houve planning aprovada e, portanto, não há objetivo registrado**. Período de 14 a 27/12/2026, definido pelo responsável em 27/12/2026, de modo a não deixar vão entre o término da Sprint 4 e este encerramento; fuso America/Sao_Paulo.
- Data de consolidação e responsável: 27/12/2026, consolidado pelo Claude (orquestrador) com autorização expressa do responsável.
- Corte das evidências: estado do repositório e das issues em 27/12/2026, com `main` em `a2e1d62`.
- Planning de referência: **ausente**, conforme declarado no [ACOMPANHAMENTO.md](ACOMPANHAMENTO.md) desta sprint. O nome da pasta usa 25/12/2026, data do primeiro registro, e não a data de início do período aqui adotado.

## Resultado frente ao objetivo

Sem planning aprovada, não há objetivo contra o qual medir o resultado, e este encerramento não constrói um retroativamente. O que se registra é o que foi integrado e fechado no período: 27 PRs integradas em `main` e 18 issues fechadas. A principal frente concluída foi a promoção das migrações `030` e `031` do teste para o piloto, com a publicação do front-end correspondente.

## Entregas comprovadas

Apenas os itens abaixo tiveram evidência reconferida neste encerramento. O restante consta na seção seguinte como integrado e fechado, sem reconferência.

| Issue/resultado | Critérios atendidos | PR/versão e evidência | Método de validação | Limites |
|---|---|---|---|---|
| Aplicação da `030` no piloto | `verify` aprovado e comparação pós-aplicação aprovada em 59/59 chaves | PRs #186, #189; [registro](../../historico/2026-12-27-janela-a-030-031-piloto.md) | Serviço real: execução por `psql` na conexão direta e leitura de catálogo | Cobre as 59 chaves do escopo da `030`; não afirma paridade do banco inteiro |
| Aplicação da `031` no piloto | `verify` aprovado e comparação pós-aplicação aprovada em 91/91 chaves | PRs #187, #189; mesmo registro | Serviço real: idem | Cobre as 91 chaves do escopo da `031` |
| Publicação do front-end no piloto (Janela B) | Build publicado a partir de `main`, com as RPCs novas presentes e alvo no projeto do piloto | PR #190; [registro](../../historico/2026-12-27-janela-b-deploy-front-piloto.md) | HTTP e navegador: leitura do bundle servido em produção | Cobre o bundle e o projeto referenciado; não cobre os valores das variáveis no painel |
| Verificação funcional após a publicação | Cinco dos seis itens do roteiro aprovados | Mesmo registro, seção 4 | Navegador, pela product owner com a própria conta | Um item com cobertura parcial, declarada na seção 5 do registro |

## Pendências e motivos

| Item | Critério pendente | Motivo/causa e grau de certeza | Impacto/dependência | Próximo passo proposto | Decisão do PO/PM |
|---|---|---|---|---|---|
| [#167](https://github.com/dgnoleto/escala-do-reino/issues/167) | Recusa do servidor para líder fora da lista não exercitada no piloto | Confirmado: pela interface, com a lista vazia, a situação não é alcançável | Sem impacto conhecido em uso; lacuna de verificação | Exercitar pela corrida descrita no comentário da issue | Issue mantida aberta em backlog |
| [#166](https://github.com/dgnoleto/escala-do-reino/issues/166) | Revogação dos defaults de privilégio no piloto | Confirmado: fora do escopo das janelas de 27/12 | É a diferença esperada na comparação piloto × teste | Janela própria a partir de 16/01/2027 | Mantida em backlog |
| Migração `032` no piloto | Aplicação | Confirmado: decisão do responsável em 25/12/2026 | Frente da #148 fica só no teste | Próxima sprint, com autorização escrita | Registrada no acompanhamento |
| Critérios no corpo da [#148](https://github.com/dgnoleto/escala-do-reino/issues/148) | Marcação dos critérios 1 a 5 | Confirmado: atualização proposta e não publicada | Corpo da issue não reflete o entregue | Publicar com autorização | Pendente |
| Revisão do runbook da Janela B | Revisão independente da versão reescrita | Confirmado: integrada sem quarta rodada, por decisão do responsável | Runbook em uso sem revisão da forma atual | Revisar como documento inteiro | Declarada na seção 6 do registro da Janela B |
| Planning desta sprint | Objetivo, capacidade e itens selecionados | Confirmado: não houve | Impede medir resultado contra compromisso | Registrar planning da próxima sprint antes de iniciá-la | Pendente |

## Qualidade, riscos e verificações

| Verificação/risco | Evidência e resultado | Classe | Tratamento/condição de liberação |
|---|---|---|---|
| Comparação de catálogo da `030` no piloto | Reprovada na primeira aplicação, aprovada após correção | Ressalva | Incidente de codificação registrado e tratado; gate acrescentado aos procedimentos |
| Corrupção de acentos na primeira aplicação da `030` | Detectada apenas pela comparação; o `verify` aprovou nas duas execuções | Ressalva | Corrigido por reaplicação com `PGCLIENTENCODING=UTF8`; pré-condição criada nos dois procedimentos |
| Reativação do deploy automático ao publicar | Ocorrida e removida em seguida, com conferência posterior | Ressalva | Sequência obrigatória acrescentada ao passo 1 da Janela B |
| Caminho de volta da publicação | Instrução anterior não era executável; branch `prod/rollback-7101b9a` criada | Ressalva | Seção 4(c) dos dois procedimentos reescrita |
| Critérios de aceite das demais issues do período | Não reconferidos neste encerramento | Não executado | Consultar cada issue e seus PRs |

## Decisões e situação do acompanhamento

- Decisões do PO/PM: antecipar a resolução da #167 para 27/12/2026; executar as duas Janelas A e a Janela B no mesmo dia; integrar o runbook reescrito sem quarta rodada de revisão; manter a #167 aberta em backlog; adotar o período de 14 a 27/12/2026 para esta sprint.
- Autorizações pendentes: publicação da atualização dos critérios no corpo da #148.
- Issues e campos atualizados: comentários publicados em #147 e #167; rótulo `janela-16-01` removido da #167. Nenhum campo do Project alterado.
- Ajustes manuais pendentes: nenhum identificado além do Project, não conferido.
- Melhorias futuras: revisão do runbook como documento próprio, registrada no registro da Janela B.

## Passagem para a próxima conversa

- Estado atual e versão de referência: [`docs/ESTADO-ATUAL.md`](../../ESTADO-ATUAL.md), seção de 27/12/2026; `main` em `a2e1d62`.
- Ambiente relevante: piloto com banco e front na versão nova; ponto de retorno da publicação na branch `prod/rollback-7101b9a`.
- Leituras essenciais: os dois registros de 27/12 em `docs/historico`, os dois procedimentos de deploy e o comentário de 27/12 na #167.
- Último passo comprovado: Janela B aprovada pela product owner, com um item em cobertura parcial.
- Próximo passo e seus limites: a #167 e a #166 seguem em backlog; a `032` no piloto exige autorização escrita.
- Planejamento seguinte: **não há planning da Sprint 6 registrada.** Registrar antes de iniciar.

## Revisão, aceite e complementos

- Conferência do registro: Claude (orquestrador), 27/12/2026, por leitura das issues e PRs pela API do GitHub e, para os itens da tabela de entregas, por leitura direta do banco do piloto e do bundle servido em produção.
- Aceite do encerramento pelo PO/PM: **pendente**.
- Complementos posteriores: nenhum.

Referência de processo: [guia de trabalho no GitHub](../../operacao/GUIA-TRABALHO-GITHUB.md).
