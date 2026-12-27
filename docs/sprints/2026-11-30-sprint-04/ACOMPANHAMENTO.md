# Sprint 4 — acompanhamento

Estado do registro: **planning aprovada pelo responsável em 29/11/2026, com seis itens selecionados (#58 incluída em 30/11/2026, após desbloqueio registrado em 29/11/2026). Aplicação no Project pendente de conferência e de autorização expressa. Não é aceite de entrega.**

## 1. Calendário e fonte

| Informação | Referência |
|---|---|
| Project | [Plataforma do Reino](https://github.com/users/dgnoleto/projects/2) |
| Campo | Sprint, tipo Iteration |
| Iteração | **Sprint 4 — ainda não criada no Project.** Criação pendente de autorização do responsável. |
| Início | 30/11/2026 (decisão do responsável em 29/11/2026) |
| Início efetivo | **29/11/2026** (antecipado por decisão do responsável; as datas do cronograma permanecem as mesmas, de 30/11 a 13/12/2026) |
| Duração | 14 dias inclusivos (decisão do responsável em 29/11/2026) |
| Término inclusivo | 13/12/2026 (calculado a partir do início e da duração) |
| Fuso | America/Sao_Paulo |
| Sprint anterior | [Sprint 3 (16 a 29/11/2026)](../2026-11-16-sprint-03/ACOMPANHAMENTO.md), encerrada documentalmente com aceite em 29/11/2026 |

## 2. Planning

### 2.1 Objetivo

**Finalizar a parte de cadastros iniciais antes de iniciar a etapa em que o culto acontece** (decisão do responsável em 29/11/2026).

### 2.2 Capacidade

| Dado | Valor |
|---|---|
| Disponibilidade do responsável | 1 a 1,5 hora por dia (decisão do responsável em 29/11/2026) |
| Dias | 14 |
| Capacidade estimada | **14 a 21 horas** |

Base: a disponibilidade informada multiplicada pelos dias da sprint. Nenhuma issue está estimada, e a capacidade precisa cobrir implementação, testes, revisão e aceite.

### 2.3 Itens selecionados (redução de 12 para 6)

Atualização de 30/11/2026: a #58 passou para a Sprint 4 depois de desbloqueada na issue, com autorização expressa registrada em 29/11/2026 (registro do dia 29/11). Ela deixou a seção 2.4.

A lista original tinha 12 issues sem estimativa para 14 a 21 horas. A redução abaixo prioriza segurança, dependências e frentes pequenas, e segue a regra de uma frente complexa por vez (AGENTS, seção 1.7, item 6). Ela pode ser revista pelo responsável.

Itens que já estavam fechados antes da planning e por isso não entram: #89 e #90 (fechadas em 27/11 e 26/11), #100 e #101 (fechadas em 29/11).

| Issue | Resultado e critérios | Dependências | Esforço/base e incerteza | Decisão do PO/PM | Sprint/Status pretendidos |
|---|---|---|---|---|---|
| [#69](https://github.com/dgnoleto/escala-do-reino/issues/69) `npm test` no banco do laboratório | Pré-requisito de #91 e de #58; a execução de testes não pode alterar o banco do laboratório | Nenhuma | Não estimado | Selecionada (primeira da sequência) | Sprint 4 · Pronto para iniciar |
| [#91](https://github.com/dgnoleto/escala-do-reino/issues/91) piloto sem o endurecimento do incremento 021 | Exclusão de tipo de evento e de atividade padrão sem contenção; aplicar e verificar o endurecimento | Ensaio prévio com #69; o ensaio depende também de #58, que está bloqueada | Não estimado. Incerteza alta pela dependência de #58 | Selecionada; natureza de segurança | Sprint 4 · Pronto para iniciar, com ensaio condicionado |
| [#86](https://github.com/dgnoleto/escala-do-reino/issues/86) deriva entre banco e repositório | `list_church_members_admin` e `manage_church_admin` com versão não versionada; tela Membros retorna 403 | Verificação do piloto e do repositório | Não estimado | Selecionada; bug de uso real | Sprint 4 · Pronto para iniciar |
| [#72](https://github.com/dgnoleto/escala-do-reino/issues/72) conter acesso MCP de agentes ao piloto | Restringir o acesso dos agentes ao piloto Supabase | Decisão do responsável sobre o escopo de acesso | Não estimado | Selecionada; natureza de segurança | Sprint 4 · Pronto para iniciar, após a decisão |
| [#85](https://github.com/dgnoleto/escala-do-reino/issues/85) "Criar minha igreja" exibida a convidado ou membro já vinculado | Opção indevida removida para quem já é membro | Nenhuma | Não estimado. Frente pequena | Selecionada | Sprint 4 · Pronto para iniciar |
| [#58](https://github.com/dgnoleto/escala-do-reino/issues/58) laboratório (Gate 3 SQL 024) | Passo 4 (preflight de catálogo) implementado e aprovado na terceira reauditoria do Codex; PR [#112](https://github.com/dgnoleto/escala-do-reino/pull/112) aberto, aguardando decisão de merge. Evidências versionadas do plano e dos relatórios ainda pendentes | #69 concluída; condição de desbloqueio e autorização registradas nos comentários da issue | Não estimado | Selecionada após desbloqueio (29/11/2026) | Sprint 4 · Pronto para iniciar |

### 2.4 Itens fora da sprint (Backlog)

| Issue | Motivo da saída na redução |
|---|---|
| [#51](https://github.com/dgnoleto/escala-do-reino/issues/51) integração à navegação autenticada (carry-over) | Frente grande; CA04 exige segunda igreja de teste. Pode voltar se o responsável decidir priorizá-la |
| [#88](https://github.com/dgnoleto/escala-do-reino/issues/88) fase 2 (permissão para dirigente) | Exige autorização SQL e revisão do Codex; frente complexa, a ser priorizada depois de #91 |
| [#80](https://github.com/dgnoleto/escala-do-reino/issues/80) CI de testes | Depende da decisão do responsável sobre GitHub Actions |
| [#87](https://github.com/dgnoleto/escala-do-reino/issues/87) leitura da programação negada | Depende de decisão de regra de negócio do responsável |
| [#97](https://github.com/dgnoleto/escala-do-reino/issues/97) navegação por teclado | Pequena, mas sem prioridade frente às de segurança e uso real |
| [#67](https://github.com/dgnoleto/escala-do-reino/issues/67) governança reutilizável | Sem prioridade para o objetivo de cadastros |
| [#31](https://github.com/dgnoleto/escala-do-reino/issues/31) e [#44](https://github.com/dgnoleto/escala-do-reino/issues/44) escala nominal | Fora da sprint por decisão anterior |
| Issues `escopo:1.1` (#32, #33, #41, #45, #46, #48) | Adiadas para a versão 1.1 |

## 3. Pendências do ciclo anterior

| Item | O que falta e motivo | Impacto | Destino proposto | Decisão do PO/PM |
|---|---|---|---|---|
| [#51](https://github.com/dgnoleto/escala-do-reino/issues/51) | Critérios CA04 a CA08 não concluídos | Compromisso da Sprint 3 não entregue | Backlog (seção 2.4) | Pendente de confirmação |
| [#58](https://github.com/dgnoleto/escala-do-reino/issues/58) | Bloqueada desde 22/11; desbloqueada em 29/11/2026 com autorização registrada na issue. Passo 4 aguarda merge do PR #112 | Dependência de #91 | Sprint 4 (seção 2.3) | Desbloqueio registrado pelo responsável (registro de 29/11/2026) |
| Migrações 024 a 026 no piloto | Histórico registra só 020 a 023; SQL pronto na seção 8 do registro de 27/11 | Operação de banco não concluída | Executar com autorização ou liberar a ferramenta | Pendente |
| Portas do `EscalaReinoLab` | Publicadas em `0.0.0.0`; firewall não aplicado (exige administrador) | Risco de segurança na rede local | Tratar como prioridade de segurança | Pendente |
| IP `54.232.189.113` | Confirmação de endereço público pendente | Possível exposição à internet | Confirmar com operadora ou roteador | Pendente |
| "Papéis: membro ()" | Rótulo vazio no seletor | Exibição | Analisar em frente própria | Pendente |

## 4. Limites, riscos e condições de aceite

- **Fora do escopo:** itens da seção 2.4.
- **Riscos fundamentados:**
  - #91 depende do ensaio com #58. A #58 foi desbloqueada em 29/11/2026, mas o ensaio só deve seguir depois do merge do PR #112 e da conclusão da #58. Tratamento: decisão de merge do PR #112 e conclusão da #58 antes do ensaio da #91; sem isso, #91 fica só na preparação.
  - Portas do laboratório expostas na rede local (confirmado no host). Tratamento: regra de firewall como administrador.
  - Acesso de agentes ao piloto (#72). Tratamento: decisão do responsável sobre o escopo.
- **Critérios de saída:** evidência por issue, conforme o método de validação de cada uma. Não declarar aceite por commit, merge ou contagem de testes.
- **Autorizações ainda ausentes:** criação da iteração Sprint 4 no Project; aplicação dos campos do Project; qualquer SQL no piloto; regra de firewall; decisão sobre o escopo de #72.

## 5. Aplicação no Project e conferência

| Item/campo | Decisão autorizada | Resultado conferido | Pendência manual para PO/PM |
|---|---|---|---|
| Iteração Sprint 4 (início 30/11/2026, 14 dias) | Decisão registrada, aplicação não autorizada | Não aplicado | Criar a iteração no Project, ou autorizar a criação |
| Campo Sprint das 6 issues selecionadas | Decisão registrada, aplicação não autorizada | Não aplicado nesta atualização | Atribuir Sprint 4 após a criação da iteração |
| Status das 6 issues selecionadas | Decisão registrada, aplicação não autorizada | Não aplicado nesta atualização | Pronto para iniciar |
| #58 | Desbloqueio e inclusão na Sprint 4 registrados no registro de 29/11 (aplicação no Project relatada, não conferida nesta atualização) | Não conferido | Conferir Sprint e status da #58 no Project |
| #51 | Decisão de Backlog registrada, aplicação não autorizada | Não aplicado | Retirar Sprint 4 se já tiver sido atribuída |

## 6. Aprovação e próximo passo

- **Decisão do PO/PM:** planning aprovada em 29/11/2026, com início em 30/11/2026, duração de 14 dias, capacidade de 1 a 1,5 hora por dia, objetivo de cadastros iniciais e os seis itens da seção 2.3, incluindo a #58 após desbloqueio (atualização de 30/11/2026). #51 e os demais itens da seção 2.4 ficam no Backlog.
- **Próxima tarefa autorizada:** criar a iteração e aplicar os campos no Project, somente após autorização.
- **Próxima revisão/planning:** a definir pelo responsável.

## 7. Encerramento

Estado do registro: **encerramento aceito pelo responsável em 27/12/2026**. Consolidado em 27/12/2026 pelo Claude (orquestrador), com autorização expressa do responsável, catorze dias após o término do período.

### 7.1 Identificação

- Objetivo e período inclusivo: finalizar a parte de cadastros iniciais antes de iniciar a etapa em que o culto acontece; de 30/11 a 13/12/2026, com início efetivo em 29/11/2026; fuso America/Sao_Paulo.
- Corte das evidências: repositório e issues em 27/12/2026, com `main` em `a2e1d62`.
- Planning de referência: seção 2 deste documento, aprovada em 29/11/2026. A [#58](https://github.com/dgnoleto/escala-do-reino/issues/58) entrou em 30/11/2026, após desbloqueio, e não constava da seleção inicial.
- Project: a seção 5 registra a iteração como não criada; este encerramento não conferiu o quadro.

### 7.2 Resultado frente ao objetivo

Os seis itens selecionados estão fechados. **O resultado frente ao objetivo não foi aferido neste encerramento.** O que se comprova aqui são fechamentos de issue e referências documentais, não o atendimento dos critérios de cada uma, que permanece nos próprios issues e PRs. Fechamento e merge não comprovam atendimento de critério.

### 7.3 Fechamentos e referências documentais comprovados

| Issue | Critérios atendidos | Referência | Método desta conferência | Limites |
|---|---|---|---|---|
| [#69](https://github.com/dgnoleto/escala-do-reino/issues/69) | Não reconferidos neste encerramento | Fechada em 29/11/2026 | Leitura da issue pela API do GitHub em 27/12/2026 | Fechada no início efetivo, antes da data nominal de início |
| [#91](https://github.com/dgnoleto/escala-do-reino/issues/91) | Não reconferidos neste encerramento | PR #118; fechada em 30/11/2026 | Idem | — |
| [#85](https://github.com/dgnoleto/escala-do-reino/issues/85) | Não reconferidos neste encerramento | PR #120; fechada em 03/12/2026 no fuso da sprint (04/12 em UTC) | Idem | — |
| [#58](https://github.com/dgnoleto/escala-do-reino/issues/58) | Não reconferidos neste encerramento | PRs #112, #114, #115, #116; fechada em 12/12/2026 | Idem | Incluída na sprint em 30/11, após a planning |
| [#72](https://github.com/dgnoleto/escala-do-reino/issues/72) | Não reconferidos neste encerramento | PRs #126, #146; fechada em 12/12/2026 | Idem | — |
| [#86](https://github.com/dgnoleto/escala-do-reino/issues/86) | Não reconferidos neste encerramento | Fechada em 12/12/2026 | Idem | — |

No período, 26 PRs foram integradas em `main` e 11 issues foram fechadas, contadas em America/Sao_Paulo.

### 7.4 Pendências e motivos

| Item | Critério pendente | Motivo e grau de certeza | Impacto | Próximo passo proposto | Decisão do PO/PM |
|---|---|---|---|---|---|
| Iteração e campos no Project | Criação da iteração e atribuição de Sprint e Status | Confirmado pela seção 5: autorização de aplicação ausente à época | Correspondência do quadro com a sprint não conferida neste encerramento | Aplicar ou declarar que o quadro não será retroagido | Pendente |
| Seção de encerramento no prazo | Registro ao fim do período | Não localizado nas fontes consultadas, que foram este documento e `main` até 27/12/2026 | Lacuna de rastreabilidade, suprida com atraso por esta seção | Nenhum | Pendente |
| Confirmação do IP `54.232.189.113` | Natureza do endereço | Confirmado: aparece atribuído ao adaptador "Topaz Loopback"; natureza pública, interna ou de VPN não confirmada | Possível exposição à internet, não demonstrada | Confirmar com operadora ou roteador | Pendente |

Sobre o firewall do `EscalaReinoLab`, a pendência não permanece como estava na seção 3: o estado versionado registra que a regra "Bloqueio portas EscalaReinoLab (54321-54329)" foi aplicada em 30/11/2026 e removida pelo responsável em 01/12/2026, por ser redundante com a publicação do laboratório em `127.0.0.1`, feita no mesmo dia. O que segue pendente é a confirmação do IP, na linha acima.

### 7.5 Qualidade, riscos e verificações

| Verificação | Evidência e resultado | Classe | Tratamento |
|---|---|---|---|
| Fechamento dos seis itens selecionados | Conferido por leitura das issues em 27/12/2026 | Aprovado | — |
| Critérios de aceite por issue | Não reconferidos neste encerramento | Não executado | Consultar cada issue e seus PRs |
| Estado do quadro no Project | Não conferido | Não executado | Conferência pelo responsável |

### 7.6 Passagem e aceite

- Sprint seguinte: Sprint 5, com período de 14 a 27/12/2026 e encerramento na seção 6 do [acompanhamento dela](../2026-12-25-sprint-05/ACOMPANHAMENTO.md).
- Conferência do registro: Claude (orquestrador), 27/12/2026, por leitura das issues e PRs pela API do GitHub.
- Aceite do encerramento pelo responsável: **aprovado em 27/12/2026**, nos termos registrados nesta seção e com os limites que ela declara, em especial o de que o resultado frente ao objetivo não foi aferido e os critérios de cada issue não foram reconferidos.

Referência de processo: [guia de trabalho no GitHub](../../operacao/GUIA-TRABALHO-GITHUB.md). Esta planning não autoriza implicitamente commit, push, PR, merge, SQL, deploy ou descarte de recursos.
