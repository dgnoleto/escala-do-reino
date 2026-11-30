# #58 — Plano de recuperação do laboratório e fechamento dos critérios pendentes

**Status:** aprovado pelo responsável em 30/11/2026, com as decisões registradas na seção 5. A aprovação do plano não autoriza a execução de cada passo de escrita, que segue as autorizações indicadas na seção 4.

**Redigido por:** Claude Code (planejamento, execução complementar). Modelo não confirmado.

## 1. Objetivo

Encerrar os critérios pendentes da #58 com evidência, sem reabrir os critérios já aceitos (backup e restauração de 26/10/2026; comparação de corpos de função de 22/11/2026).

## 2. Situação dos critérios vigentes

| # | Critério | Estado | Evidência | Decisão de 30/11/2026 |
|---|---|---|---|---|
| 1 | Backup lógico e restauração verificável | Aceito em 26/10/2026 | Ensaio `20261026-050840` (comentário de 26/10) | Sem alteração |
| 2 | Comparação piloto ↔ repositório (corpos, colunas, triggers) | Feita em 22/11/2026: 81 de 87 funções idênticas; 6 divergentes | Comentário de 22/11/2026 | Sem alteração; as 6 divergências seguem com #86 e #91 |
| 3 | Comparação de ACL, índices, constraints e sequências | Concluído | `docs/historico/2026-11-29-comparacao-catalogo-issue-58-passo3.md` (PR #114, mesclado) | **Atendido** |
| 4 | Banco de ensaio equivalente ao piloto nesses objetos | Pendente | Ver seção 4 | Em execução conforme a seção 4 |
| 5 | Preflight para SQL futuro que recuse divergência do piloto | Implementado (PR #112, mesclado) | `tools/preflight-catalogo.js`, `docs/sql/preflight/manifest-catalogo.json`, testes | **Atendido somente para catálogo** (ACL, índices, constraints e sequências). Corpos de função não são verificados pelo preflight; as seis funções divergentes ficam com #86 e #91 |
| 6 | Evidências versionadas | Parcial | Relatório do passo 3 publicado (PR #114); este plano publicado no PR desta entrega | Atendido quando este plano for mesclado |

## 3. Premissas e limites

- O laboratório `postgres` do contêiner de convites não é baseline confiável (incidente de 14/11, registrado na #58 e na #69). Não usar como referência.
- O banco `escala_rehearsal_024` está parcialmente instalado (22/27 tabelas e 22/39 assinaturas, diagnóstico de 21–23/10). Não é equivalente ao piloto e não deve ser tomado como tal sem reconciliação.
- O piloto `jvpctgqudvjealzileib` é somente leitura neste plano.
- Dados sempre fictícios. Nenhum dado pessoal ou credencial nas evidências.

## 4. Passos

Autorizações do responsável em 30/11/2026: plano aprovado; banco novo autorizado, em ambiente PostgreSQL local (contêiner próprio), fora da conta gratuita do Supabase na nuvem.

### 4.1 Leitura do ambiente existente (somente catálogo)
- Confirmar o estado de `escala_rehearsal_024` no contêiner de convites e registrar o delta contra a cadeia 001–026. Nenhuma escrita.

### 4.2 Criação do banco de ensaio
- Criar um contêiner PostgreSQL 17 local dedicado, com projeto e portas próprios, sem publicar portas em `0.0.0.0`.
- Criar o banco descartável `escala_rehearsal_058` nesse contêiner.
- Aplicar a cadeia 001–026 a partir de `origin/main` (commit registrado). Cada migração roda em transação; ensaio termina com `ROLLBACK`, conforme a seção 4 do `AGENTS.md`.

### 4.3 Comparação de catálogo
- Comparar ACL, índices, constraints e sequências entre `escala_rehearsal_058` e o piloto, pelo mesmo método do passo 3 (leitura somente-leitura nos dois lados). Publicar o relatório em `docs/historico/`.

### 4.4 Remoção do ambiente de ensaio
- Derrubar o contêiner e o banco de ensaio ao fim. Remoção exige autorização própria, a ser pedida ao concluir 4.3.

### 4.5 Fechamento
- Registrar na #58 o estado de cada critério, com evidências e hashes.
- Não remover o rótulo `bloqueado` nem fechar a issue sem o aceite do responsável.

## 5. Decisões do responsável (30/11/2026)

1. Plano aprovado.
2. Critério 3 marcado como atendido.
3. Banco novo confirmado em ambiente PostgreSQL local, não na conta gratuita do Supabase.
4. Critério 5 atendido somente para o catálogo (opção A). A verificação de corpos de função fica com #86 e #91.

## 6. Riscos (AGENTS.md, seção 1.5)

- **Qualidade:** o preflight pode aprovar um piloto com corpos divergentes. Local: `tools/preflight-catalogo.js`. Tratamento: decisão 4 acima; as seis funções seguem com #86 e #91.
- **Segurança:** portas do `EscalaReinoLab` expostas em `0.0.0.0` (confirmado no host). Não relacionado a este plano; o ensaio não usa esse contêiner.
- **Operação:** o ensaio-58 foi derrubado, sem preservação de banco. Reprodução exige nova rodada dos passos 4.1 a 4.3.

## 7. Verificação deste plano

- Conferido contra a issue #58 (comentários de 22/10, 14/11, 22/11 e 29/11/2026 e corpo vigente), o registro de 29/11/2026 e o relatório do passo 3.
- Estado atual do contêiner de convites e do `escala_rehearsal_024`: ainda não verificado; será verificado no passo 4.1.
