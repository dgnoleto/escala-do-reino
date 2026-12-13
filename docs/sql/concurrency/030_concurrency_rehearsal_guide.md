# Concorrência, Barreira de Admissão Automática (Opção A) e Checklist HTTP/PostgREST — Migration 030 (Issue #150)

Este roteiro consolida a montagem da **base descartável a partir do baseline canônico**, as provas concorrentes em **duas sessões independentes**, o **procedimento operacional de barreira de admissão automática (Opção A) e isolamento `READ COMMITTED` do rollback**, e a matriz de **testes HTTP/PostgREST** exigida antes do merge do PR #154.

> **STATUS DE EXECUÇÃO (12/12/2026 — base descartável `escala_conc_086d` no laboratório PostgreSQL 17, descartada ao final):**
> - **CONCLUÍDO E COMPROVADO NO LABORATÓRIO LOCAL (com `COMMIT` em base descartável limpa e descartada ao final):**
>   - Instalação `030`, `030_verify` (**17/17** constraints, allowlist estrita `postgres` e **inventário automático: 43 escritores, 0 fora do inventário**), `030_rehearsal`, rollback R1 (vazio) e R2 (`P0001`).
>   - **Barreira de admissão automática (Opção A — F2):** `030_rollback_admission_suspend.sql` revogou `EXECUTE` de `authenticated` e `anon` em **43** funções `SECURITY DEFINER` escritoras e `ALL` nas **24** tabelas de `app_private`. Em outra sessão: `auth_allowed=0`, `anon_allowed=0`, `app_private_tbl_allowed=0`, chamada autenticada (`effective_role=authenticated`) recusada com **`42501`** (`permission denied for function add_church_liturgy_leader`). Após `030_rollback_admission_reopen.sql` (`rpcs_reopened=43`), em outra sessão: `has_function_privilege('authenticated', ..., 'EXECUTE') = true` em **43/43** funções (`anon=0`) e chamada autenticada válida (`effective_role=authenticated`) executou `add_church_liturgy_leader` com sucesso, inserindo `active_leaders_inserted=1`.
>   - **Sessões A × B (`assign_event_liturgy_leader` — F4):** `pid=23573` bloqueou `pid=23588` (`WAIT_OBSERVED`, `lock_type=transactionid`, `ShareLock`, `xid(67479)`); `PASS_SESSION_A` + `PASS_SESSION_B_P0020` (`P0020`) preservando `00000000-0000-4000-8300-000000000031` e `version = 2`. **`40P01`: não ocorreu.**
>   - **Rollback R3a (`hold=2s` — F6a):** escritor `pid=23791` segurou lock 2s; rollback esperou (`1736ms`), enxergou o commit sob `READ COMMITTED` e bloqueou com **`P0001`** (`church_liturgy_leaders=1, receipts=1, audit=1`). **`40P01`: não ocorreu.**
>   - **Rollback R3b (`hold=7s` — F6b):** escritor `pid=23868` segurou lock 7s; rollback abortou por `lock_timeout = '5s'` (`5179ms`) com **`55P03`** (`canceling statement due to lock timeout` em `app_private.church_liturgy_leaders`). **`40P01`: não ocorreu.**
>   - **Auditoria isolada própria do PR #154 (`026 + 030`, sem `031` — 13/12/2026):** universo completo sem filtro de texto = **75** funções `SECURITY DEFINER` (`45` escritoras revogadas + `26` chamáveis não escritoras + `4` helpers não chamáveis em `app_private`), `030_verify` aprovado (`45 escritores, 0 fora do inventário`). **Transitividade por função:** todas as **26** chamáveis não escritoras aprovadas (0 DML/escrita/SQL dinâmico em chamadas diretas e indiretas até as folhas). **Prova de escrita por estatísticas (`pg_stat_user_tables` com `pg_stat_force_next_flush()` + `pg_stat_clear_snapshot()`) + checksum MD5 por tabela:** todas as **26/26** chamáveis executadas em sessão separada (`role=authenticated`) durante a suspensão retornaram `sqlstate=00000`, `rows >= 1`, `d_ins=0`, `d_upd=0`, `d_del=0` e `md5_diff=0` nas **24** tabelas de `app_private`. Sob `USAGE` temporário em `app_private`, `9/9` DMLs diretos (`members`, `church_liturgy_leaders`, `events`) falharam com `42501` (`permission denied for table ...`), `public` teve `0` tabelas (`relkind='r'`) e o `USAGE` temporário foi revogado (`f`) antes do descarte. Ver [`2026-12-13-auditoria-log-bruto-030.txt`](2026-12-13-auditoria-log-bruto-030.txt).
> - **ÚNICO ITEM PENDENTE (NÃO EXECUTADO NESTA ETAPA):**
>   - **Testes HTTP/PostgREST no banco de teste (`yshmtmjqwwsjrclhaqaf`)**, pendentes de nova aprovação do Codex e autorização expressa para aplicar a migração 030 no ambiente de teste.
> - **Nenhuma migração foi aplicada** no banco de teste (`yshmtmjqwwsjrclhaqaf`) nem no piloto (`jvpctgqudvjealzileib`).

---

## 1. Montagem da base descartável (baseline canônico — NUNCA usar banco de teste)

As provas físicas com `COMMIT` rodam exclusivamente em uma **base descartável local** (`escala_conc_086d`) clonada do baseline canônico limpo (`escala_rehearsal_086c`) no contêiner de laboratório (`supabase_db_escala-convites-http-lab`), **nunca** contra o banco de teste (`yshmtmjqwwsjrclhaqaf`) nem contra o piloto (`jvpctgqudvjealzileib`):

1. Provisionar `CREATE DATABASE escala_conc_086d TEMPLATE escala_rehearsal_086c OWNER postgres;` (confirmando 0 registros em `auth.users` e `app_private.churches` no baseline).
2. Instalar `030_church_liturgy_leaders.sql` e executar `030_verify_church_liturgy_leaders.sql`.
3. Usar base descartável limpa por cenário destrutivo/concorrente e descartar `escala_conc_086d` ao final (`DROP DATABASE IF EXISTS escala_conc_086d`), confirmando `0` bases descartáveis remanescentes e `escala_rehearsal_086c` intacto (`auth_users=0`, `churches=0`).

---

## 2. Concorrência em duas sessões independentes (`assign_event_liturgy_leader` — `WAIT_OBSERVED` → `P0020`) — CONCLUÍDO NO LAB

Arquivos executáveis (argumentos nomeados, `perform pg_stat_clear_snapshot();`, identificação específica de `escala_conc_030_session_b` e inspeção de `pg_locks`):
- [`030_concurrency_session_a.sql`](030_concurrency_session_a.sql)
- [`030_concurrency_session_b.sql`](030_concurrency_session_b.sql)

**Resultado observado no laboratório (`escala_conc_086d`, 12/12/2026):**
- Sessão A (`pid=23573`, `escala_conc_030_session_a`): `WAIT_OBSERVED session_b_pid=23588 session_b_app=escala_conc_030_session_b blocked_by_pid=23573 lock_type=transactionid lock_mode=ShareLock lock_target=xid(67479)` → `PASS_SESSION_A preserved_leader=00000000-0000-4000-8300-000000000031 preserved_version=2`.
- Sessão B (`pid=23588`, `escala_conc_030_session_b`): `PASS_SESSION_B_P0020 sqlstate=P0020 final_leader=00000000-0000-4000-8300-000000000031 version=2`.
- Deadlock `40P01`: **NÃO ocorreu**.

---

## 3. Barreira de admissão automática (Opção A), isolamento `READ COMMITTED` e ensaios do rollback

### 3.1 Procedimento operacional obrigatório (barreira automática → drenagem → rollback → reabertura no COMMIT)

> **Importante:** consultar `pg_stat_activity` isoladamente **NÃO** fecha a janela contra novos escritores. Ela funciona apenas como **verificação adicional de drenagem** após a suspensão da entrada de novos escritores.

1. **Passo 1 — Suspender a entrada de escritores via inventário automático — Opção A ([`030_rollback_admission_suspend.sql`](030_rollback_admission_suspend.sql)):**
   - **Sem lista fixa:** gera dinamicamente no próprio script o inventário de **todas** as funções `SECURITY DEFINER` de `public` (e de `app_private` quando chamadas por `public`) cujo corpo referencia `INSERT INTO`, `UPDATE` ou `DELETE FROM` em qualquer tabela do escopo (`members`, `access_invitations`, `church_access`, `churches`, `audit_entries`, `command_receipts`, `events`, `event_planning_receipts`, `church_liturgy_leaders`, `member_permission_receipts`, `event_items`, `assignments`, `teams`, `team_memberships`, `team_roles`, `member_qualifications`, `access_requests`, `event_types`, `standard_activities`, `service_templates`, `service_template_activities`, `service_template_parallel_services`, `event_type_activity_receipts`, `service_template_receipts`).
   - Valida cada assinatura via `to_regprocedure()`, revoga `EXECUTE` de **`authenticated` e `anon`**, e revoga `ALL` de `authenticated` e `anon` em todas as tabelas de `app_private` (24 tabelas no baseline com 030).
   - **Cobertura garantida pelo verify (Parte A):** o Passo 6 de [`030_verify_church_liturgy_leaders.sql`](../030_verify_church_liturgy_leaders.sql) **falha com `RAISE EXCEPTION`** se existir qualquer função `SECURITY DEFINER` escritora fora do inventário automático.
   - **Caminhos de escrita fora de RPCs (Parte B):** jobs externos, Edge Functions e qualquer conexão com papel de serviço (`service_role`) ou de dono (`postgres`/`supabase_admin`) **NÃO são cobertos** pela revogação de `EXECUTE` de `authenticated`/`anon`. A regra operacional obrigatória é **pausar todas essas integrações antes da drenagem (Passo 2)**. No baseline canônico não há `pg_cron` nem `pgmq` instalados, mas a pausa de jobs externos permanece procedimento obrigatório mesmo sem extensão instalada.
   - **Verificação em outra sessão (executada em F2, 12/12/2026):** `total_inv=43`, `auth_allowed=0`, `anon_allowed=0`, `app_private_tbl_allowed=0`, `effective_role=authenticated`, recusa **`42501`** (`permission denied for function add_church_liturgy_leader`).

2. **Passo 2 — Drenar os escritores já admitidos (verificação adicional via `pg_stat_activity`):**
   ```sql
   select pid, application_name, state, wait_event_type, wait_event, query_start
   from pg_stat_activity
   where datname = current_database()
     and pid <> pg_backend_pid()
     and state in ('active', 'idle in transaction', 'idle in transaction (aborted)');
   ```

3. **Passo 3 — Executar o rollback sob `READ COMMITTED` ([`030_rollback_church_liturgy_leaders.sql`](../030_rollback_church_liturgy_leaders.sql)):**
   - Fixa `BEGIN ISOLATION LEVEL READ COMMITTED` e `lock_timeout = '5s'`; reforça `REVOKE` de `authenticated, anon`; adquire locks internos na ordem canônica (`church_liturgy_leaders` → `events` → `event_planning_receipts` → `audit_entries` → `command_receipts`); bloqueia com `P0001` se houver dados dependentes; caso vazio, restaura definições anteriores + ACLs e dropa objetos da 030 mantendo a suspensão até o `COMMIT`.

4. **Passo 4 — Reabrir admissão após o `COMMIT` ([`030_rollback_admission_reopen.sql`](030_rollback_admission_reopen.sql)) e comprovar com chamada autenticada válida (Parte C):**
   - Reabre `GRANT EXECUTE ... TO authenticated` (nunca `anon`) pelo mesmo inventário automático e valida `has_function_privilege('authenticated', oid, 'EXECUTE') = true` em cada assinatura reaberta.
   - **Prova executada em outra sessão (F2, 12/12/2026 — chamada autenticada válida, sem sonda `28000`):** `REOPEN_030_OK rpcs_reopened=43`; em outra sessão: `has_function_privilege('authenticated') = true` em **43/43** funções (`anon = 0/43`), `effective_role = authenticated` (JWT `sub` de admin ativo), chamada real a `add_church_liturgy_leader` retornou sucesso e inseriu `active_leaders_inserted=1`.

### 3.2 Inventário automático gerado no laboratório (condicional à instalação da SQL 026)

O total de funções `SECURITY DEFINER` escritoras no inventário automático varia conforme a presença da SQL `026_event_program_editing.sql` (`+2`: `update_event_item` e `remove_event_item`) e das migrações 030/031 sobre as **41** escritoras do baseline canônico `escala_rehearsal_086c` (todas as 4 configurações verificadas fisicamente em 12/12/2026 com `0` escritores fora do inventário):

| Configuração na base descartável | Escritoras no inventário (`verify`) | Revogadas na suspensão (`suspend`) | Composição sobre as 41 do baseline |
|---|---:|---:|---|
| **#154 (030) SEM SQL 026** | **43** | **43** | 41 baseline + 2 (`add/remove_church_liturgy_leader`) |
| **#154 (030) COM SQL 026** | **45** | **45** | 41 baseline + 2 (030) + 2 (`update_event_item`, `remove_event_item`) |
| **#155 (031) SEM SQL 026** | **42** | **42** | 41 baseline + 1 (`update_church_member_admin`) |
| **#155 (031) COM SQL 026** | **44** | **44** | 41 baseline + 1 (031) + 2 (026) |
| *Combinação 026 + 030 + 031 (auditoria conjunta)* | *46* | *46* | *41 baseline + 2 (026) + 2 (030) + 1 (031)* |

Lista completa das **43** funções na configuração **#154 sem SQL 026** (confirmadas por `030_verify_church_liturgy_leaders.sql` e `030_rollback_admission_suspend.sql`, `tables_revoked=24`, `roles=authenticated,anon`), incluindo `assign_event_participant`, `replace_event_participant`, `create_event_item`, `reorder_event_items` e todas as RPCs de escrita em auditoria e recibos:

1. `public.add_church_liturgy_leader(uuid, uuid, uuid)`
2. `public.add_team_member(uuid, uuid, uuid, uuid)`
3. `public.assign_event_liturgy_leader(uuid, uuid, uuid, uuid, integer)`
4. `public.assign_event_participant(uuid, uuid, uuid, uuid, uuid, uuid, uuid, text)`
5. `public.assign_team_leader(uuid, uuid, uuid, uuid, integer)`
6. `public.cancel_church_event(uuid, uuid, uuid, text, integer)`
7. `public.create_church_event(uuid, uuid, text, text, timestamp with time zone, timestamp with time zone, uuid)`
8. `public.create_church_event_edition(uuid, uuid, text, text, timestamp with time zone, timestamp with time zone, uuid, text)`
9. `public.create_church_member(uuid, uuid, text)`
10. `public.create_church_team(uuid, uuid, text, uuid)`
11. `public.create_event_item(uuid, uuid, uuid, text, text, integer, integer, uuid, uuid)`
12. `public.create_event_type(uuid, uuid, text, text)`
13. `public.create_my_church(uuid, text, text, text, text, text, text)`
14. `public.create_service_template(uuid, uuid, uuid, text, text, jsonb, jsonb)`
15. `public.create_standard_activity(uuid, uuid, text, integer, text, text)`
16. `public.create_team_role(uuid, uuid, uuid, text, text)`
17. `public.deactivate_church_member(uuid, uuid, uuid, text)`
18. `public.decide_access_request(uuid, uuid, uuid, text)`
19. `public.delete_event_type(uuid, uuid, uuid)`
20. `public.delete_service_template(uuid, uuid)`
21. `public.delete_standard_activity(uuid, uuid, uuid)`
22. `public.finish_event_service(uuid, uuid, uuid, integer)`
23. `public.grant_member_qualification(uuid, uuid, uuid, uuid, uuid)`
24. `public.issue_church_invitation(uuid, uuid, uuid, text)`
25. `public.manage_church_admin(uuid, uuid, text, uuid)`
26. `public.publish_event_program(uuid, uuid, uuid)`
27. `public.redeem_invitation_confirm_name(uuid, text, text)`
28. `public.redeem_invitation_propose_name(uuid, text, text)`
29. `public.remove_church_liturgy_leader(uuid, uuid, uuid)`
30. `public.remove_team_member(uuid, uuid, uuid, uuid)`
31. `public.reorder_event_items(uuid, uuid, uuid, uuid[])`
32. `public.replace_event_participant(uuid, uuid, uuid, uuid, text, text)`
33. `public.restore_church_member(uuid, uuid, uuid, text)`
34. `public.revoke_member_qualification(uuid, uuid, uuid, uuid, uuid)`
35. `public.save_event_program_draft(uuid, uuid, uuid)`
36. `public.set_event_duration_policy(uuid, uuid, uuid, text)`
37. `public.start_event_service(uuid, uuid, uuid, integer)`
38. `public.toggle_event_type_status(uuid, uuid, uuid)`
39. `public.toggle_service_template_status(uuid, uuid, boolean)`
40. `public.toggle_standard_activity_status(uuid, uuid, uuid)`
41. `public.update_event_type(uuid, uuid, uuid, text, text)`
42. `public.update_service_template(uuid, uuid, uuid, text, text, jsonb, jsonb)`
43. `public.update_standard_activity(uuid, uuid, uuid, text, integer, text, text)`

> *Prova física com SQL 026 instalada (12/12/2026):* instalando `026_event_program_editing.sql` sobre `escala_rehearsal_086c`, `030_verify` passou com **45 escritores (0 fora do inventário)**, `030_rollback_admission_suspend.sql` capturou automaticamente `update_event_item` e `remove_event_item` (`rpcs_revoked=45`), ambas foram negadas com `42501` como `authenticated` durante a suspensão e voltaram a executar mutações válidas (`updated_title='Louvor Editado 026 OK'`, `remaining_after_remove=0`) com `has_function_privilege = true` após `030_rollback_admission_reopen.sql` (`rpcs_reopened=45`).

### 3.3 Ensaios do rollback (`030_rollback_church_liturgy_leaders.sql`) — CONCLUÍDOS NO LAB

1. **Cenário R1 (vazio) e Cenário R2 (com dados → `P0001`):** validados no laboratório local.
2. **Cenário R3a (espera seguida de `P0001` — F6a, `hold=2s`, 12/12/2026):** escritor `pid=23791` segurou lock 2s e commitou; rollback aguardou (`1736ms`), observou os dados sob `READ COMMITTED` e bloqueou com **`P0001`** (`church_liturgy_leaders=1, receipts=1, audit=1`). **`40P01`: não ocorreu.**
3. **Cenário R3b (timeout `55P03` — F6b, `hold=7s`, 12/12/2026):** escritor `pid=23868` segurou lock 7s; rollback abortou por `lock_timeout = '5s'` (`5179ms`) com **`55P03`** (`canceling statement due to lock timeout` em `lock table app_private.church_liturgy_leaders in access exclusive mode`), preservando o commit do escritor. **`40P01`: não ocorreu.**

---

## 4. Checklist de testes HTTP / PostgREST (PENDENTE — somente após aprovação do Codex e aplicação autorizada no banco de teste)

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

---

## 5. Auditoria isolada automatizada do PR #154 (`run_isolated_pr_audit.ps1`) — OPÇÃO A (13/12/2026)

Script versionado neste repositório: `docs/sql/concurrency/run_isolated_pr_audit.ps1` (SHA-256: `DE9EDD17327BB152FBBD360F3C0A71B55CADF2597AF59577DB068419583674ED`).

### 5.1 Comando de execução e modelo de suspensão/reabertura (Opção A: superfície exposta pela API e `app_private`)

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File "docs/sql/concurrency/run_isolated_pr_audit.ps1" -TargetPR 154 -OutLogPath "docs/sql/concurrency/2026-12-13-auditoria-log-bruto-030.txt"
```

- **Escopo da garantia (`030_rollback_admission_suspend.sql`):** suspensão exaustiva sobre a superfície exposta pela API (`PGRST_DB_SCHEMAS = public`) e sobre `app_private`; objetos de schemas de plataforma (`extensions`, `supabase_functions`, `auth`, `storage`) são listados com justificativa e fora do alcance declarado. Revoga `EXECUTE` de `authenticated`, `anon` e `PUBLIC` em **100% das funções `SECURITY DEFINER`** dos schemas expostos pela API (`PGRST_DB_SCHEMAS = public`) e de `app_private` (`75` funções no universo `026+030`), sem filtro textual de escritoras, além de revogar todos os privilégios de tabelas, views, sequências e colunas (`24` relações).
- **Indisponibilidade de leituras durante a janela:** chamadas autenticadas/anon de leitura também retornam `42501` na janela (decisão aceita pelo responsável em 13/12/2026).
- **Caminhos fora da suspensão:** `service_role`, dono das funções (`postgres`/`supabase_admin`) e integrações externas (jobs, Edge Functions, conexões de dono) não são cobertos pelo `REVOKE` e exigem pausa e drenagem operacional antes da janela.
- **Armazenamento e guarda operacional do snapshot de ACL (sem objeto no banco):**
  1. **Emissão e guarda:** durante a suspensão (`030_rollback_admission_suspend.sql`), após confirmar `PUBLIC_PRECHECK_OK`, o script emite `ACL_SNAPSHOT_B64|<base64>`, `ACL_SNAPSHOT_SHA256|<sha256>` e a âncora externa `OPERATION_ID_ANCHOR|<operation_id>|<pr>|<config>|<suspended_at>`. O operador responsável pela janela deve registrar a âncora e salvar o snapshot/SHA-256 em artefato local fora do banco antes de iniciar a transação de rollback/reabertura.
  2. **Validação fail-closed, concedente e transação única (`030_rollback_admission_reopen.sql`):** executa em uma única transação (`BEGIN ISOLATION LEVEL READ COMMITTED ... COMMIT`): (a) validação fail-closed (âncora externa obrigatória `expected_operation_id` `P00A5`, presença `P00A1`, SHA-256 `P00A2`, base64/JSON `P00A3`, estrutura/tipos/contagens/escopo/âncora `P00A4`) e verificação prévia de concedente (`P00A6` se o papel executor não puder assumir algum `grantor` via `SET LOCAL ROLE`); (b) mudanças do rollback sem nenhum `GRANT` prévio; (c) restauração exata de ACL (funções, relações, todas as colunas inclusive `attacl NULL`, schemas e `default_acls`, com `grantor` via `SET LOCAL ROLE`); (d) comparação final via `aclexplode` + medição de acesso efetivo pré-`COMMIT` (`has_function_privilege`, `has_table_privilege` com `MAINTAIN`, `has_column_privilege`). Testado nos 9 casos negativos (`SNAPSHOT_AUSENTE`, `SNAPSHOT_TRUNCADO`, `SNAPSHOT_ALTERADO`, `JSON_VAZIO_HASH_PROPRIO`, `OUTRA_JANELA_OPID`, `JSON_INCOMPLETO_HASH_PROPRIO`, `ANCORA_ATUAL_SNAP_OUTRA_JANELA`, `SNAP_ATUAL_ANCORA_OUTRA_JANELA`, `SEM_ANCORA`) tanto em modo `aborted` quanto em modo `committed` (rollback desfeito, `acl_unchanged=True` e `priv_unchanged=True`).
  3. **Limitação aceita de concedente (`grantor`):** a restauração de concedente é comprovada apenas no laboratório com `supabase_admin`; em ambiente hospedado, o operador deve executar com papel que consiga assumir os concedentes do snapshot, ou a reabertura recusa antes de qualquer alteração com `P00A6` (comprovado com executor `postgres` -> `exit=3`, `P00A6`, `acl_unchanged=True`, `priv_unchanged=True`). Nada além disso é garantido.
  4. **Regra em caso de perda do snapshot ou da âncora:** **falha fechada (não reabrir)**. Se o snapshot, seu SHA-256 ou a âncora externa forem perdidos, é proibido recalcular permissões pelo corpo das funções ou conceder acesso manualmente sem conferência; o operador deve manter a janela fechada e escalar ao DBA/responsável pelo produto para reconstrução auditada a partir do backup/catálogo. Alternativa considerada e descartada: tabela permanente em `app_private`, evitando qualquer novo objeto de banco.
- **Schemas fora do alcance e `pg_default_acl`:** no laboratório, `PGRST_DB_SCHEMAS = public` (confirmado no contêiner PostgREST `supabase_rest_escala-convites-http-lab` e sem `pgrst.db_schemas` em `pg_settings`/`pg_db_role_setting`). Os objetos de plataforma acessíveis a `authenticated`/`anon`/`PUBLIC` fora de `public` e `app_private` não são alcançáveis pela API e ficam fora do escopo da suspensão: `extensions.pg_stat_statements` e `extensions.pg_stat_statements_info` (views da extensão `pg_stat_statements` `1.11`, dono `supabase_admin`, `SELECT` para `PUBLIC`, somente leitura) e `supabase_functions.http_request()` (função `RETURNS trigger`, dono `supabase_functions_admin`, `EXECUTE` para `anon`/`authenticated`/`service_role`/`postgres`, gatilho de webhooks da plataforma e não invocável como RPC). `auth` e `storage` têm `rel_accessible=0` e `secdef=0`. Em `app_private`, `pg_default_acl` não possui entradas concedendo privilégios a `authenticated`/`anon`/`PUBLIC` (tabelas criadas após reabertura nascem inacessíveis; funções exigem `REVOKE ALL FROM PUBLIC` explícito conforme padrão do repositório).
- **Reabertura exata e Parte F (`030_rollback_admission_reopen.sql`):**
  - **Rollback abortado:** `REOPEN_030_OK mode=aborted fns_restored=75 rels_restored=24 cols_restored=235 defacls_restored=96 fns_dropped_by_rollback=0 acl_mismatches=0` (`PRE_COMMIT_PRIV_MEASUREMENT` == `POST_COMMIT_PRIV_MEASUREMENT`, `priv_hash=9c4e3316e1d2219b2d7c2cd4084b7ea2`).
  - **Bloco 3 (coluna real, `default_acls` e divergência proposital):** `cols_revoked=1`, `defacls_restored=97`, detecção de divergência proposital em coluna (`ACL_COMPARE_DIFF | column | app_private.members.id`) e `default_acls` (`ACL_COMPARE_DIFF | default_acls`).
  - **Guarda de função nova:** `REOPEN_UNEXPECTED_CODE=3 AUTH_HAS_EXEC_ON_NEW_FN=f`.
  - **Transação única com rollback confirmado (`COMMIT`):** falha em `(d)` abortou a transação inteira (`SINGLE_TX_ABORT_TEST code=3 rollback_undone=t`); execução limpa: `REOPEN_030_OK mode=committed fns_restored=72 rels_restored=23 cols_restored=228 defacls_restored=96 fns_dropped_by_rollback=3 acl_mismatches=0` (`PRE_COMMIT_PRIV_MEASUREMENT` == `POST_COMMIT_PRIV_MEASUREMENT`, `priv_hash=e3d907bb6aaeb29836d5c1b6762a678f`).
  - **Parte F R3a/R3b sobre a suspensão acima:** `R3a` (`hold=2s`, `rb_wait_ms=2294`, `P0001`, sem `40P01`, `REOPEN_POS_P0001=OK`); `R3b` (`hold=7s`, `rb_wait_ms=5156`, `55P03`, sem `40P01`, `REOPEN_POS_55P03=OK`). Variantes de convite não se aplicam ao `#154` (pertencem à SQL `031`).

### 5.2 Conjunto monitorado, controle positivo e janela (`026 + 030`, sem `031`)

- `track_counts = on` confirmado antes das provas; **`25` tabelas monitoradas** derivadas do catálogo (`24` em `app_private` + `auth.users`, `0` em `public`).
- **Controle positivo por tabela:**
  - **Antes da janela (`ANTES_DA_JANELA`):** **`25/25` `VALIDADA`**, `flush_wait_ms=265ms` (`polls=1`, `timeout=5000ms`).
  - **Depois da janela (`DEPOIS_DA_JANELA`):** **`25/25` `VALIDADA`**, `flush_wait_ms=277ms` (`polls=1`, `timeout=5000ms`).
- **Chamadas autenticadas durante a janela e integridade de `auth.users`:**
  - **`26/26` funções** previamente chamáveis negadas com **`sqlstate=42501`** e **`d_ins=0, d_upd=0, d_del=0, md5_diff=0`** nas 25 tabelas.
  - **`auth.users`:** `rows=4->4`, `n_tup_ins=4->4 (d=0)`, `n_tup_upd=1->1 (d=0)`, `n_tup_del=0->0 (d=0)`, `md5_before=620a273919603a9b17dc4f25e57a7a43`, `md5_after=620a273919603a9b17dc4f25e57a7a43`, `intact=True`.
- **Evidência complementar (análise textual):** classificação renomeada para **`removida na suspensao`** (`71` removidas, `4` não chamáveis; `26` não-DML com análise complementar por assinatura aprovada, alcance declarado apenas para chamadas explícitas nos esquemas previstos).

### 5.3 Evidência bruta própria do PR #154

- Arquivo UTF-8 (sem BOM): `docs/sql/concurrency/2026-12-13-auditoria-log-bruto-030.txt`
- SHA-256: `3F501C9C3D164176DB283BDBE81CD136B26366DE31E65A1A99745A8FFB7C0503`
