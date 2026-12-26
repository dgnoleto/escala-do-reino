# Sprint 5 — acompanhamento

Estado do registro: **documento criado em 25/12/2026 para registrar o andamento da #148 e uma pendência de ambiente. Sem planning aprovada e sem datas definidas. Não é aceite de entrega.**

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
