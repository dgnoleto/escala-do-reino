# Concorrência, Rollback e Checklist HTTP/PostgREST — Migration 030 (Issue #150)

Este roteiro cobre as provas concorrentes em **duas sessões independentes**, os três cenários obrigatórios de **guarda de rollback** e a matriz de **testes HTTP/PostgREST** exigida antes do merge do PR #154.

> **Aviso de escopo:** nenhuma migração foi aplicada no banco de teste (`yshmtmjqwwsjrclhaqaf`) ou no piloto (`jvpctgqudvjealzileib`) durante a preparação destes arquivos. Todas as provas físicas com `COMMIT` devem rodar exclusivamente em banco descartável (`escala_rehearsal_030`) ou, no caso dos testes HTTP/PostgREST, no ambiente de teste **somente após revisão aprovada do Codex e autorização expressa do responsável**.

---

## 1. Concorrência em duas sessões independentes (`assign_event_liturgy_leader` — `P0020`)

Arquivos executáveis (em banco descartável com a migration 030 instalada e fixtures limpas):
- [`030_concurrency_session_a.sql`](030_concurrency_session_a.sql)
- [`030_concurrency_session_b.sql`](030_concurrency_session_b.sql)

Procedimento:
1. Iniciar `030_concurrency_session_a.sql` na sessão A (`psql -X -v ON_ERROR_STOP=1 ...`). Ela cria fixtures isoladas com **dois admins elegíveis** (trigger de continuidade administrativa permanece ativo), dois líderes ativos na lista e um evento em `version = 1`.
2. A sessão A inicia `assign_event_liturgy_leader(..., p_expected_version => 1)` (retendo lock `FOR UPDATE` em `app_private.events`) e imprime `SESSION_A_READY_HOLDING_LOCK`.
3. Iniciar `030_concurrency_session_b.sql` na sessão B (em paralelo, sessão independente) tentando `assign_event_liturgy_leader(..., p_expected_version => 1)` sobre o mesmo evento.
4. A sessão A comprova via `pg_blocking_pids` que a sessão B está bloqueada diretamente pelo PID de A (`WAIT_OBSERVED`) e só então executa `COMMIT`.
5. A sessão B desbloqueia sob `READ COMMITTED`, enxerga `version = 2` e falha obrigatoriamente com **SQLSTATE `P0020`** (sem sobrescrever a designação da sessão A).

Critério de aprovação:
- Ambas as sessões encerram com código 0 (`PASS_SESSION_A` + `PASS_SESSION_B_P0020`).
- A prova **não pode** ser substituída por execução sequencial na mesma sessão.

---

## 2. Ensaio dos três cenários de guarda do rollback (`030_rollback_church_liturgy_leaders.sql`)

Executar em três bases descartáveis limpas com a migration 030 instalada:

1. **Cenário R1 — Reversão vazia (sem dados dependentes):**
   - Tabela `app_private.church_liturgy_leaders` vazia e nenhum recibo/auditoria das ações `add_church_liturgy_leader` / `remove_church_liturgy_leader`.
   - Executar `030_rollback_church_liturgy_leaders.sql`.
   - **Esperado:** `COMMIT` com sucesso; tabela e 3 funções novas removidas; `create_church_event_edition` (023b via 025), `create_church_event` (corpo verbatim da SQL 016 linhas 2210–2431, incluindo a checagem do membro indicado) e `assign_event_liturgy_leader` (016) restauradas com owner `postgres` e ACLs canônicas na mesma transação.

2. **Cenário R2 — Reversão com dados dependentes (bloqueio obrigatório):**
   - Adicionar 1 membro na lista (`add_church_liturgy_leader`) e commitar.
   - Executar `030_rollback_church_liturgy_leaders.sql`.
   - **Esperado:** erro `P0001` (`ROLLBACK 030 BLOQUEADO`), transação revertida, nenhum dado apagado, tabela e funções 030 intactas.

3. **Cenário R3 — Reversão com escritor concorrente ativo:**
   - Sessão A abre transação e executa `add_church_liturgy_leader` (ou `create_church_event_edition`) sem commitar ainda, mantendo lock em `app_private.church_liturgy_leaders` / `app_private.events`.
   - Sessão B inicia `030_rollback_church_liturgy_leaders.sql`.
   - **Esperado:** sessão B tenta adquirir `LOCK TABLE app_private.church_liturgy_leaders IN ACCESS EXCLUSIVE MODE` + `SHARE ROW EXCLUSIVE MODE` em `events`, `command_receipts`, `event_planning_receipts` e `audit_entries` sob `lock_timeout = '5s'`:
     - Se a sessão A segurar além de 5s: sessão B falha com **`55P03` (lock_not_available)** — rollback abortado sem apagar dados.
     - Se a sessão A commitar antes de 5s: sessão B adquire os locks após o `COMMIT`, conta os dados recém-gravados por A e falha com **`P0001` (`ROLLBACK 030 BLOQUEADO`)** — **nunca** apaga dados nem deixa estado parcial.

---

## 3. Checklist de testes HTTP / PostgREST (antes do merge)

Executar contra `yshmtmjqwwsjrclhaqaf` **somente após revisão do Codex e autorização expressa de aplicação da 030 no banco de teste**. Registrar **HTTP Status** e **SQLSTATE** separadamente em cada linha, e cruzar o resultado com o catálogo (`030_verify_church_liturgy_leaders.sql`):

| # | Cenário HTTP/PostgREST | RPC | HTTP esperado | SQLSTATE esperado | Observação / Verificação cruzada |
|---|---|---|---|---|---|
| H1 | Membro comum tenta criar evento | `create_church_event_edition` e `create_church_event` | `403` ou `400` (registrar exato do PostgREST) | `42501` | Ambas as RPCs recusam sem vazar dados |
| H2 | Líder de equipe fora da lista tenta criar evento | `create_church_event_edition` e `create_church_event` | `403` ou `400` | `42501` | Ambas as RPCs recusam |
| H3 | Conta de outra igreja tenta criar, listar, gerenciar lista ou designar | Todas as 6 RPCs da 030 | `403` ou `400` | `42501` | Mensagem uniforme, sem vazar `P0020` |
| H4 | Líder da lista (não admin) tenta adicionar ou remover da lista | `add_church_liturgy_leader` e `remove_church_liturgy_leader` | `403` ou `400` | `42501` | Nem auto-remoção é permitida |
| H5 | Líder da lista (não admin) cria evento indicando **outro** líder ativo da lista | `create_church_event_edition` e `create_church_event` | `200` | `00000` | Contrato confirmado pelo responsável (12/12/2026) |
| H6 | Designação posterior por usuário fora de admin (incl. líder da lista) | `assign_event_liturgy_leader` | `403` ou `400` | `42501` | Mesmo com evento/alvo inexistente não vaza `P0020` |
| H7 | Replay autorizado do mesmo `command_id` | Criação, lista e designação | `200` | `00000` | Sem efeito duplicado em `events`, `church_liturgy_leaders`, recibos e auditoria |
| H8 | Replay após perda de autoridade (revogação de admin ou remoção da lista) | Criação (ambas RPCs), remoção da lista e designação | `403` ou `400` | `42501` | Recibo anterior nunca concede acesso |
| H9 | Inspeção de catálogo pós-instalação (`030_verify_church_liturgy_leaders.sql`) | — | — | `00000` | Sobrecargas = 1 nas 6 RPCs, owner `postgres`, allowlist ACL, RLS/FORCE RLS |
