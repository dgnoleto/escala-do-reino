# Concorrência, Barreira de Admissão de Rollback e Checklist HTTP/PostgREST — Migration 030 (Issue #150)

Este roteiro define a montagem da **base descartável a partir do baseline canônico**, as provas concorrentes em **duas sessões independentes**, o **procedimento operacional de barreira de admissão e isolamento `READ COMMITTED` do rollback** e a matriz de **testes HTTP/PostgREST** exigida antes do merge do PR #154.

> **STATUS DE EXECUÇÃO (transparência obrigatória — 12/12/2026):**
> - **EXECUTADO E COMPROVADO NO LABORATÓRIO LOCAL (PostgreSQL 17, base descartável `escala_conc_086d`, descartada ao final):**
>   - Instalação `030`, `030_verify` (17/17 constraints + allowlist estrita), `030_rehearsal`, rollback R1 (vazio) e R2 (`P0001`).
>   - Barreira de admissão (`030_rollback_admission_suspend.sql` / `reopen.sql`): 13/13 assinaturas conferidas via `to_regprocedure`; em outra sessão, ACL `authenticated = false` em 13 RPCs e 5 tabelas com recusa `42501` (`permission denied`), voltando a admitir após reabertura.
>   - **Parte D — Sessões A e B com `COMMIT`:** `pid=19588` bloqueou `pid=19609` (`WAIT_OBSERVED`, `lock_type=transactionid`, `ShareLock`, `xid(67330)`); `PASS_SESSION_A` + `PASS_SESSION_B_P0020` (`P0020`) preservando `v_lit1_mid` e `version = 2`.
>   - **Parte D — Rollback R3a (`hold=2s`):** `pid=19789` bloqueou `pid=19803` (`AccessExclusiveLock` em `app_private.church_liturgy_leaders`), commitou e Sessão B retornou **`P0001`** (`church_liturgy_leaders=1, receipts=1, audit=1`). **`40P01`: não ocorreu.**
>   - **Parte D — Rollback R3b (`hold=7s`):** `pid=19858` bloqueou `pid=19872` (`AccessExclusiveLock` em `app_private.church_liturgy_leaders`); Sessão B retornou **`55P03`** (`lock timeout`), dados preservados após commit de A. **`40P01`: não ocorreu.**
> - **AINDA PENDENTE (NÃO EXECUTADO):**
>   - Testes HTTP/PostgREST no banco de teste (`yshmtmjqwwsjrclhaqaf`), pendentes de aprovação do Codex e aplicação autorizada da migração 030.
> - **Nenhuma migração foi aplicada** no banco de teste (`yshmtmjqwwsjrclhaqaf`) ou no piloto (`jvpctgqudvjealzileib`).

---

## 1. Montagem da base descartável (baseline canônico — NUNCA usar banco de teste)

As provas físicas com `COMMIT` da Parte D devem rodar exclusivamente em uma **base descartável local** (`escala_rehearsal_030`) montada a partir do dump somente-schema do baseline canônico no contêiner de laboratório (`supabase_db_escala-convites-http-lab`), **nunca** contra o banco de teste (`yshmtmjqwwsjrclhaqaf`) nem contra o piloto (`jvpctgqudvjealzileib`):

1. Obter autorização expressa do responsável para criar e descartar `escala_rehearsal_030`.
2. Produzir dump somente-schema (`pg_dump --schema-only`) do baseline canônico (sem dados, sem senhas/tokens).
3. Criar `escala_rehearsal_030`, restaurar o schema canônico, confirmar 0 registros em `app_private.churches`, instalar `030_church_liturgy_leaders.sql` e rodar `030_verify_church_liturgy_leaders.sql`.
4. Provisionar base limpa separada para cada cenário destrutivo/concorrente abaixo; descartar `escala_rehearsal_030` ao final sem `FORCE`.

---

## 2. Concorrência em duas sessões independentes (`assign_event_liturgy_leader` — `WAIT_OBSERVED` → `P0020`)

Arquivos executáveis (argumentos nomeados + identificação específica de `escala_conc_030_session_b` + inspeção de `pg_locks`):
- [`030_concurrency_session_a.sql`](030_concurrency_session_a.sql)
- [`030_concurrency_session_b.sql`](030_concurrency_session_b.sql)

Procedimento (pendente de autorização da Parte D em `escala_rehearsal_030`):
1. Iniciar `030_concurrency_session_a.sql` (`psql -X -v ON_ERROR_STOP=1 ...`). Aguardar `SESSION_A_READY_HOLDING_LOCK`.
2. Iniciar `030_concurrency_session_b.sql` em segunda sessão independente.
3. Registrar na saída, **nesta ordem**:
   - Sessão A: `WAIT_OBSERVED session_b_pid=... session_b_app=escala_conc_030_session_b blocked_by_pid=... lock_type=... lock_mode=... lock_target=...` e `PASS_SESSION_A preserved_leader=... preserved_version=2`.
   - Sessão B: `PASS_SESSION_B_P0020 sqlstate=P0020 final_leader=... version=2`.

---

## 3. Barreira de admissão, isolamento `READ COMMITTED` e ensaios do rollback (`030_rollback_church_liturgy_leaders.sql`)

### 3.1 Procedimento operacional obrigatório (barreira de admissão → drenagem → rollback → reabertura no COMMIT)

> **Importante:** consultar `pg_stat_activity` isoladamente **NÃO** fecha a janela contra novos escritores. Ela deve ser usada apenas como **verificação adicional de drenagem** depois que a entrada de novos escritores já foi suspensa.

Executar estritamente nesta ordem em ambiente compartilhado:

1. **Passo 1 — Suspender a entrada de escritores (escopo completo, via [`030_rollback_admission_suspend.sql`](030_rollback_admission_suspend.sql)):**
   - **Conferência obrigatória pré-REVOKE:** valida todas as 13 assinaturas canônicas com `to_regprocedure()` e aborta com erro claro se alguma não existir no catálogo (sem executar `REVOKE` parcial).
   - **RPCs suspensas (`REVOKE EXECUTE ... FROM authenticated`):**
     - `public.add_church_liturgy_leader(uuid,uuid,uuid)`
     - `public.remove_church_liturgy_leader(uuid,uuid,uuid)`
     - `public.create_church_event_edition(uuid,uuid,text,text,timestamp with time zone,timestamp with time zone,uuid,text)`
     - `public.create_church_event(uuid,uuid,text,text,timestamp with time zone,timestamp with time zone,uuid)`
     - `public.assign_event_liturgy_leader(uuid,uuid,uuid,uuid,integer)`
     - `public.cancel_church_event(uuid,uuid,uuid,text,integer)`
     - `public.start_event_service(uuid,uuid,uuid,integer)`
     - `public.finish_event_service(uuid,uuid,uuid,integer)`
     - `public.set_event_duration_policy(uuid,uuid,uuid,text)`
     - `public.publish_event_program(uuid,uuid,uuid)`
     - `public.save_event_program_draft(uuid,uuid,uuid)`
     - `public.create_event_item(uuid,uuid,uuid,text,text,integer,integer,uuid,uuid)`
     - `public.reorder_event_items(uuid,uuid,uuid,uuid[])`
   - **Acessos diretos às tabelas envolvidos (`REVOKE ALL ON TABLE ... FROM authenticated`):** `app_private.church_liturgy_leaders`, `app_private.events`, `app_private.event_planning_receipts`, `app_private.audit_entries` e `app_private.command_receipts`.
   - **Jobs e caminhos de escrita externos:** no baseline atual `pg_cron` e `pgmq` não estão instalados; qualquer job externo, script de manutenção ou Edge Function que escreva em `app_private.*` deve ser pausado antes do Passo 2.
   - **Verificação obrigatória em OUTRA sessão após o `COMMIT` preparatório:** confirmar `has_function_privilege('authenticated', sig::regprocedure, 'EXECUTE') = false` nas 13 RPCs, `has_table_privilege('authenticated', tbl, 'INSERT,UPDATE,DELETE') = false` nas 5 tabelas, e testar uma chamada real como `authenticated` confirmando recusa `42501` (`permission denied`).

2. **Passo 2 — Drenar os escritores já admitidos (verificação adicional via `pg_stat_activity`):**
   ```sql
   select pid, application_name, state, wait_event_type, wait_event, query_start
   from pg_stat_activity
   where datname = current_database()
     and pid <> pg_backend_pid()
     and state in ('active', 'idle in transaction', 'idle in transaction (aborted)');
   -- Aguardar até 0 linhas de escritores ativos/em transação (verificação complementar à Fase 1).
   ```

3. **Passo 3 — Executar o rollback sob `READ COMMITTED` (`030_rollback_church_liturgy_leaders.sql`):**
   - Fixa explicitamente `BEGIN ISOLATION LEVEL READ COMMITTED` (impede snapshot congelado antes da espera de lock, que esconderia um commit concorrente no cenário R3a).
   - Valida `to_regprocedure` antes do `REVOKE` interno, reforça o `REVOKE` nas 5 RPCs e nas 5 tabelas envolvidas, mantém os locks internos (`church_liturgy_leaders` → `events` → `event_planning_receipts` → `audit_entries` → `command_receipts`, `lock_timeout = '5s'`) protegendo a contagem e a remoção, executa `pg_stat_activity` apenas como diagnóstico adicional, bloqueia com `P0001` se houver dados dependentes, restaura definições anteriores + ACLs e dropa os objetos da 030 mantendo a suspensão até o `COMMIT`.

4. **Passo 4 — Reabrir admissão das RPCs canônicas após o `COMMIT` (via [`030_rollback_admission_reopen.sql`](030_rollback_admission_reopen.sql)):**
   - Reabre `GRANT EXECUTE ... TO authenticated` nas 11 RPCs canônicas do baseline (e em `add/remove_church_liturgy_leader` somente se o rollback tiver sido bloqueado por `P0001` e a 030 mantida). Acessos diretos às tabelas `app_private.*` permanecem revogados.
   - **Verificação obrigatória em OUTRA sessão após a reabertura:** confirmar `has_function_privilege('authenticated', sig::regprocedure, 'EXECUTE') = true` e que uma chamada autorizada volta a ser admitida (não falha com `permission denied for function`).

### 3.2 Cenários de ensaio do rollback (Parte D — R3a/R3b/40P01 PENDENTES de autorização de base descartável)

1. **Cenário R1 (vazio) e Cenário R2 (com dados → `P0001`):** já validados em ensaio reversível (`BEGIN ... ROLLBACK`) no laboratório local.
2. **Cenário R3a (espera seguida de `P0001`) — PENDENTE:**
   - Sessão A: `psql -X -v ON_ERROR_STOP=1 -c "set escala.hold_seconds='2';" -f 030_rollback_concurrency_writer.sql`
   - Sessão B (iniciar ao ver `RB_WRITER_READY`): `PGAPPNAME=escala_rb_030_runner psql -X -v ON_ERROR_STOP=1 -f ../030_rollback_church_liturgy_leaders.sql`
   - Registrar evidência bruta: `RB_WAIT_OBSERVED`, SQLSTATE da Sessão B (esperado `P0001`), se ocorreu `40P01` (deadlock — registrar explicitamente `SIM/NÃO`) e preservação dos dados.
3. **Cenário R3b (timeout `55P03`) — PENDENTE:**
   - Repetir com `set escala.hold_seconds='7';` (acima de `lock_timeout = '5s'`).
   - Registrar evidência bruta: `RB_WAIT_OBSERVED`, SQLSTATE da Sessão B (esperado `55P03`), se ocorreu `40P01` (registrar explicitamente `SIM/NÃO`) e integridade após `RB_WRITER_COMMITTED`.

---

## 4. Checklist de testes HTTP / PostgREST (PENDENTE — somente após aplicação autorizada no banco de teste)

Registrar **Status HTTP** e **código/SQLSTATE do corpo da resposta** em colunas separadas e cruzar com o catálogo (`030_verify_church_liturgy_leaders.sql`):

| # | Cenário HTTP/PostgREST | RPCs | Status HTTP esperado | Código / SQLSTATE esperado no corpo | Resultado |
|---|---|---|---|---|---|
| H1 | Admin: listagem, inclusão, remoção, criação (2 RPCs) e designação | Todas as 6 RPCs | `200` | `00000` (sem erro) | Pendente |
| H2 | Líder da lista (não admin): listagem OK; inclusão/remoção recusadas; criação (2 RPCs) indicando outro líder da lista OK; designação posterior recusada | Todas as 6 RPCs | `200` (leitura/criação) / `403` ou `400` (recusas) | `00000` / `42501` | Pendente |
| H3 | Líder de equipe fora da lista: criação (2 RPCs), inclusão, remoção e designação recusadas | 5 RPCs de escrita | `403` / `400` | `42501` | Pendente |
| H4 | Membro comum: criação (2 RPCs), inclusão, remoção e designação recusadas | 5 RPCs de escrita | `403` / `400` | `42501` | Pendente |
| H5 | Conta de outra igreja: todas as 6 RPCs recusadas uniformemente (sem vazar `P0020`) | Todas as 6 RPCs | `403` / `400` | `42501` | Pendente |
| H6 | Replay autorizado (sem efeito duplicado) e replay pós-revogação/remoção da lista | Criação (2 RPCs), lista e designação | `200` / `403` ou `400` | `00000` / `42501` | Pendente |
| H7 | Inspeção de catálogo pós-instalação (`030_verify_church_liturgy_leaders.sql`) | Catálogo | — | `00000` | Pendente |
