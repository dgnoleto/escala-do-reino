# Concorrência, Barreira de Admissão Automática (Opção A) e Checklist HTTP/PostgREST — Migration 031 (Issue #147)

Este roteiro consolida a montagem da **base descartável a partir do baseline canônico**, as provas concorrentes em **duas sessões independentes** (incluindo as **3 variantes de concorrência de convites**), o **procedimento operacional de barreira de admissão automática (Opção A) e isolamento `READ COMMITTED` do rollback**, e a matriz de **testes HTTP/PostgREST** exigida antes do merge do PR #155.

> **STATUS DE EXECUÇÃO (12/12/2026 — base descartável `escala_conc_086d` no laboratório PostgreSQL 17, descartada ao final):**
> - **CONCLUÍDO E COMPROVADO NO LABORATÓRIO LOCAL (com `COMMIT` em base descartável limpa e descartada ao final):**
>   - Preflight pré-031 (`PRE_031_SEM_CONTACT_EMAIL`) e pós-031 (`POS_031_COM_CONTACT_EMAIL`), instalação `031`, `031_verify` (**35/35** constraints, trigger monotônico `tgfoid` + `tgtype=19`, allowlist estrita `postgres` e **inventário automático: 42 escritores, 0 fora do inventário**), `031_rehearsal` (incl. múltiplas chamadas no mesmo `DO` com `P0019`), rollback R1 (vazio) e R2 (`P0001`).
>   - **Barreira de admissão automática (Opção A — F1):** `031_rollback_admission_suspend.sql` revogou `EXECUTE` de `authenticated` e `anon` em **42** funções `SECURITY DEFINER` escritoras e `ALL` nas **23** tabelas de `app_private`. Em outra sessão: `auth_allowed=0`, `anon_allowed=0`, `app_private_tbl_allowed=0`, chamada autenticada (`effective_role=authenticated`) recusada com **`42501`** (`permission denied for function update_church_member_admin`). Após `031_rollback_admission_reopen.sql` (`rpcs_reopened=42`), em outra sessão: `has_function_privilege('authenticated', ..., 'EXECUTE') = true` em **42/42** funções (`anon=0`) e chamada autenticada válida (`effective_role=authenticated`) executou `update_church_member_admin` com sucesso, persistindo `'Membro F1 Reaberto OK'` / `'membro.f1.reaberto@exemplo.com'`.
>   - **Sessões A × B (`update_church_member_admin` — F3):** `pid=23505` bloqueou `pid=23520` (`WAIT_OBSERVED`, `lock_type=advisory`, `ExclusiveLock`, `advisory(1254849172,3114946510,objsubid=2)`); `PASS_SESSION_A` + `PASS_SESSION_B_P0019` (`P0019`) preservando `'Alvo Editado Sessao A'`. **`40P01`: não ocorreu.**
>   - **Rollback R3a (`hold=2s` — F5a):** escritor `pid=23643` segurou lock 2s; rollback esperou (`1780ms`), enxergou o commit sob `READ COMMITTED` e bloqueou com **`P0001`** (`contact_email=1, receipts=1, audit=1`). **`40P01`: não ocorreu.**
>   - **Rollback R3b (`hold=7s` — F5b):** escritor `pid=23720` segurou lock 7s; rollback abortou por `lock_timeout = '5s'` (`5139ms`) com **`55P03`** (`canceling statement due to lock timeout` em `app_private.members`). **`40P01`: não ocorreu.**
>   - **Concorrência de convites — 3 variantes na ordem direta (F7a–F7c) e na ordem inversa ([`031_concurrency_invite_inverse.ps1`](031_concurrency_invite_inverse.ps1)):**
>     - **Variante 1 (Edição × Emissão):** direta (`pid=23947` → `23962`, A edita + B emite, OK); inversa (B `pid=25737` confirmou primeiro, A `pid=25752` esperou por B → A recebe **`P0026`**, `ver_preserved=t`, `auth_users_intact=2`, `40P01: não ocorreu`).
>     - **Variante 2 (Edição × Reemissão):** direta (`pid=24018` → `24033`, A reemite → B recebe **`P0026`**); inversa (B `pid=25807` confirmou primeiro, A `pid=25822` esperou por B → A revoga v1 editado e emite v2, `ver_advanced=t`, `auth_users_intact=2`, `40P01: não ocorreu`).
>     - **Variante 3 (Edição × Resgate):** direta (`pid=24088` → `24103`, A resgata → B recebe **`P0026`**); inversa com precondição limpa (**edição vence; resgate recusado por mudança de destinatário**): `auth_users_for_recipient=0` confirmado antes do início; **confirmou primeiro:** B (`pid=27109`, `00000`); **esperou por B:** A (`pid=27124`, `pg_blocking_pids={27109}` antes do COMMIT de B → `{}` após o COMMIT, `advisory ExclusiveLock`); após desbloquear, A leu o estado novo (`recipient_seen_by_a=editado.antes.resgate@exemplo.com`, `read_new_state=t`) e recebeu **`42501`** (`Convite não associado a esta conta.`), mesmo resultado do controle sequencial sem concorrência (`40P01: não ocorreu`).
>   - **Auditoria isolada própria do PR #155 (`026 + 031`, sem `030` — 13/12/2026):** universo completo sem filtro de texto = **73** funções `SECURITY DEFINER` (`44` escritoras revogadas + `25` chamáveis não escritoras + `4` helpers não chamáveis em `app_private`), `031_verify` aprovado (`44 escritores, 0 fora do inventário`). **Transitividade por função:** todas as **25** chamáveis não escritoras aprovadas (0 DML/escrita/SQL dinâmico em chamadas diretas e indiretas até as folhas). **Prova de escrita por estatísticas (`pg_stat_user_tables` com `pg_stat_force_next_flush()` + `pg_stat_clear_snapshot()`) + checksum MD5 por tabela:** todas as **25/25** chamáveis executadas em sessão separada (`role=authenticated`) durante a suspensão retornaram `sqlstate=00000`, `rows >= 1`, `d_ins=0`, `d_upd=0`, `d_del=0` e `md5_diff=0` nas **23** tabelas de `app_private`. Sob `USAGE` temporário em `app_private`, `9/9` DMLs diretos (`members`, `access_invitations`, `events`) falharam com `42501` (`permission denied for table ...`), `public` teve `0` tabelas (`relkind='r'`) e o `USAGE` temporário foi revogado (`f`) antes do descarte. Ver [`2026-12-13-auditoria-log-bruto-031.txt`](2026-12-13-auditoria-log-bruto-031.txt).
> - **ÚNICO ITEM PENDENTE (NÃO EXECUTADO NESTA ETAPA):**
>   - **Testes HTTP/PostgREST no banco de teste (`yshmtmjqwwsjrclhaqaf`)**, pendentes de nova aprovação do Codex e autorização expressa para aplicar a migração 031 no ambiente de teste.
> - **Nenhuma migração foi aplicada** no banco de teste (`yshmtmjqwwsjrclhaqaf`) nem no piloto (`jvpctgqudvjealzileib`).

---

## 1. Montagem da base descartável (baseline canônico — NUNCA usar banco de teste)

As provas físicas com `COMMIT` rodam exclusivamente em uma **base descartável local** (`escala_conc_086d`) clonada do baseline canônico limpo (`escala_rehearsal_086c`) no contêiner de laboratório (`supabase_db_escala-convites-http-lab`), **nunca** contra o banco de teste (`yshmtmjqwwsjrclhaqaf`) nem contra o piloto (`jvpctgqudvjealzileib`):

1. Provisionar `CREATE DATABASE escala_conc_086d TEMPLATE escala_rehearsal_086c OWNER postgres;` (confirmando 0 registros em `auth.users` e `app_private.churches` no baseline).
2. Executar `031_preflight_update_church_member_admin.sql` (pré-031), instalar `031_update_church_member_admin.sql`, rodar `031_verify_update_church_member_admin.sql` e reexecutar o preflight (pós-031).
3. Usar base descartável limpa por cenário destrutivo/concorrente e descartar `escala_conc_086d` ao final (`DROP DATABASE IF EXISTS escala_conc_086d`), confirmando `0` bases descartáveis remanescentes e `escala_rehearsal_086c` intacto (`auth_users=0`, `churches=0`).

---

## 2. Pré-requisito de produção/piloto (Preflight agregado pré e pós-031)

Executar [`docs/sql/031_preflight_update_church_member_admin.sql`](../031_preflight_update_church_member_admin.sql) (somente leitura, sem PII, executável sob `SET TRANSACTION READ ONLY`):

- **Antes da 031 (`preflight_stage = 'PRE_031_SEM_CONTACT_EMAIL'`):** funciona sem depender de `m.contact_email`; colunas exclusivas de `contact_email` retornam `NULL` (nunca falso zero).
- **Depois da 031 (`preflight_stage = 'POS_031_COM_CONTACT_EMAIL'`):** calcula todas as 5 condições de impacto `P0026` e separa o diagnóstico amplo (`diagnostic_open_invitations_without_contact_email`).
- Não extrapolar contagem zero do banco de teste para o piloto.

---

## 3. Concorrência em duas sessões independentes (`update_church_member_admin`)

### 3.1 Duas edições concorrentes sobre o mesmo membro (`WAIT_OBSERVED` → `P0019`) — CONCLUÍDO NO LAB

Arquivos executáveis (argumentos nomeados, `perform pg_stat_clear_snapshot();`, identificação específica de `escala_conc_031_session_b` e inspeção de `pg_locks`):
- [`031_concurrency_session_a.sql`](031_concurrency_session_a.sql)
- [`031_concurrency_session_b.sql`](031_concurrency_session_b.sql)

**Resultado observado no laboratório (`escala_conc_086d`, 12/12/2026):**
- Sessão A (`pid=23505`, `escala_conc_031_session_a`): `WAIT_OBSERVED session_b_pid=23520 session_b_app=escala_conc_031_session_b blocked_by_pid=23505 lock_type=advisory lock_mode=ExclusiveLock lock_target=advisory(1254849172,3114946510,objsubid=2)` → `PASS_SESSION_A preserved_display_name=Alvo Editado Sessao A`.
- Sessão B (`pid=23520`, `escala_conc_031_session_b`): `PASS_SESSION_B_P0019 sqlstate=P0019 final_name=Alvo Editado Sessao A`.
- Deadlock `40P01`: **NÃO ocorreu**.

### 3.2 Roteiro reproduzível de concorrência de convites (Parte D) — CONCLUÍDO NO LAB

A ordem física global de locks em `031_update_church_member_admin.sql` segue a mesma direção do resgate da SQL 028 (`church_admin_continuity` → `auth.users FOR SHARE` → `escala_elegibilidade_email:` ASC → `escala_elegibilidade_usuario:` ASC → linhas de domínio). Três variantes separadas e reproduzíveis foram implementadas e executadas com `COMMIT` na base descartável `escala_conc_086d`:

| Variante | Scripts executáveis | Condições iniciais, papéis e ordem controlada | Resultado esperado na ordem inversa | Resultado observado no laboratório (12/12/2026) |
|---|---|---|---|---|
| **V1 — Edição × Emissão** | Direta: [`031_concurrency_invite_issue_a.sql`](031_concurrency_invite_issue_a.sql) + [`b.sql`](031_concurrency_invite_issue_b.sql) · Inversa: [`031_concurrency_invite_inverse.ps1`](031_concurrency_invite_inverse.ps1) (`-Variant issue`) | 2 admins ativos (`authenticated`), membro pré-resgate (`orig.emissao@exemplo.com`) sem convite, sem `church_access` e sem `auth.users`. **Direta:** A edita → B emite. **Inversa:** B emite primeiro → A tenta editar. | **Inversa observada (12/12/2026):** B (`pid=25737`) commitou primeiro após `WAIT_OBSERVED` (`waiter_pid=25752`, `advisory ExclusiveLock`); A recebeu **`P0026`** (`ver_preserved=t`, `invite_recipient=emissao.b@exemplo.com`, `redeemed=f`, `access=0`, `receipts_edit=0`, `receipts_issue=1`, `auth_users_intact=2`, **`40P01`: não ocorreu**). | **PASS (direta):** `pid=23947` bloqueou `pid=23962` (`advisory ExclusiveLock`, `role=authenticated`); após COMMIT de A, B emitiu convite (`redeemed=null`, `access=0`, `receipts_edit=1`, `receipts_issue=1`, `auth_users_intact=2`, **`40P01`: não ocorreu**). |
| **V2 — Edição × Reemissão** | Direta: [`031_concurrency_invite_reissue_a.sql`](031_concurrency_invite_reissue_a.sql) + [`b.sql`](031_concurrency_invite_reissue_b.sql) · Inversa: [`031_concurrency_invite_inverse.ps1`](031_concurrency_invite_inverse.ps1) (`-Variant reissue`) | 2 admins ativos (`authenticated`), membro pré-resgate (`reemissao.v1@exemplo.com`) com convite aberto v1 (`reemissao.v1@exemplo.com`), sem `church_access` e sem `auth.users`. **Direta:** A reemite v2 → B tenta editar. **Inversa:** B edita v1 primeiro → A reemite v2. | **Inversa observada (12/12/2026):** B (`pid=25807`) commitou primeiro após `WAIT_OBSERVED` (`waiter_pid=25822`, `advisory ExclusiveLock`); A revogou v1 já atualizado (`revoked_v1_recipient=edicao.b@exemplo.com`, `prev_revoked=t`) e emitiu v2 (`open_invite=reemissao.v2@exemplo.com`, `ver_advanced=t`, `receipts_edit=1`, `receipts_issue=2`, `auth_users_intact=2`, **`40P01`: não ocorreu**). | **PASS (direta):** `pid=24018` (`prev_revoked=t`) bloqueou `pid=24033` (`advisory ExclusiveLock`, `role=authenticated`); B recebeu **`P0026`**, `open_invite=reemissao.v2@exemplo.com`, `revoked_prev=1`, `member_ver_preserved=true`, `receipts_edit=0`, `receipts_issue=2`, `auth_users_intact=2`, **`40P01`: não ocorreu**. |
| **V3 — Edição × Resgate** | Direta: [`031_concurrency_invite_redeem_a.sql`](031_concurrency_invite_redeem_a.sql) + [`b.sql`](031_concurrency_invite_redeem_b.sql) · Inversa: [`031_concurrency_invite_inverse.ps1`](031_concurrency_invite_inverse.ps1) (`-Variant redeem`) | **Direta:** conta convidada em `auth.users` + convite aberto; A resgata → B tenta editar. **Inversa (precondição limpa):** `0` contas em `auth.users` para `convidado.limpo@exemplo.com` (confirmado por consulta); **esperado: edição vence; resgate recusado por mudança de destinatário** (B edita e confirma primeiro; A cria conta concorrentemente, bloqueia até o COMMIT de B e é recusado com `42501`). | **Inversa observada (12/12/2026, precondição limpa `auth_users_for_recipient=0`):** **confirmou primeiro:** B (`pid=27109`, `00000`); **esperou por B:** A (`pid=27124`, `pg_blocking_pids={27109}` antes do COMMIT de B → `{}` após o COMMIT, `advisory ExclusiveLock`); A leu o estado novo (`recipient_seen_by_a=editado.antes.resgate@exemplo.com`, `read_new_state=t`) e recebeu **`42501`** (`Convite não associado a esta conta.` — mudança de destinatário, confirmado também no controle sequencial sem concorrência), `redeemed=f`, `access=0`, `ver_advanced=t`, `receipts_edit=1`, `receipts_issue=1`, `receipts_redeem=0`, `auth_email_intact=convidado.limpo@exemplo.com`, **`40P01`: não ocorreu**. | **PASS (direta):** A (`pid=24088`, `access_granted=t`) confirmou primeiro; B (`pid=24103`) esperou por A (`advisory ExclusiveLock`, `role=authenticated`) e recebeu **`P0026`**, `invite_redeemed=true`, `access_active=true`, `member_ver_preserved=true`, `receipts_edit=0`, `receipts_redeem=1`, `auth_email_intact=convidado.resgate@exemplo.com`, **`40P01`: não ocorreu**. |

**Comandos de execução (base descartável `escala_conc_086d` no laboratório local):**
- **Ordem direta (pares `_a.sql` + `_b.sql` em duas sessões independentes, iniciando `_b.sql` após `_a.sql` atingir a barreira):**
  - V1: `psql -U postgres -d escala_conc_086d -v ON_ERROR_STOP=1 -f docs/sql/concurrency/031_concurrency_invite_issue_a.sql` e `..._issue_b.sql`
  - V2: `psql -U postgres -d escala_conc_086d -v ON_ERROR_STOP=1 -f docs/sql/concurrency/031_concurrency_invite_reissue_a.sql` e `..._reissue_b.sql`
  - V3: `psql -U postgres -d escala_conc_086d -v ON_ERROR_STOP=1 -f docs/sql/concurrency/031_concurrency_invite_redeem_a.sql` e `..._redeem_b.sql`
- **Ordem inversa (script executável autônomo versionado, cria base descartável limpa e descarta ao final):**
  - Todas as variantes: `powershell -NoProfile -ExecutionPolicy Bypass -File docs/sql/concurrency/031_concurrency_invite_inverse.ps1 -Variant all`
  - V1 inversa: `powershell -NoProfile -ExecutionPolicy Bypass -File docs/sql/concurrency/031_concurrency_invite_inverse.ps1 -Variant issue`
  - V2 inversa: `powershell -NoProfile -ExecutionPolicy Bypass -File docs/sql/concurrency/031_concurrency_invite_inverse.ps1 -Variant reissue`
  - V3 inversa (precondição limpa): `powershell -NoProfile -ExecutionPolicy Bypass -File docs/sql/concurrency/031_concurrency_invite_inverse.ps1 -Variant redeem`

---

## 4. Barreira de admissão automática (Opção A), isolamento `READ COMMITTED` e ensaios do rollback

### 4.1 Procedimento operacional obrigatório (barreira automática → drenagem → rollback → reabertura no COMMIT)

> **Importante:** consultar `pg_stat_activity` isoladamente **NÃO** fecha a janela contra novos escritores. Ela funciona apenas como **verificação adicional de drenagem** após a suspensão da entrada de novos escritores.

1. **Passo 1 — Suspender a entrada de escritores via inventário automático — Opção A ([`031_rollback_admission_suspend.sql`](031_rollback_admission_suspend.sql)):**
   - **Sem lista fixa:** gera dinamicamente no próprio script o inventário de **todas** as funções `SECURITY DEFINER` de `public` (e de `app_private` quando chamadas por `public`) cujo corpo referencia `INSERT INTO`, `UPDATE` ou `DELETE FROM` em qualquer tabela do escopo (`members`, `access_invitations`, `church_access`, `churches`, `audit_entries`, `command_receipts`, `events`, `event_planning_receipts`, `church_liturgy_leaders`, `member_permission_receipts`, `event_items`, `assignments`, `teams`, `team_memberships`, `team_roles`, `member_qualifications`, `access_requests`, `event_types`, `standard_activities`, `service_templates`, `service_template_activities`, `service_template_parallel_services`, `event_type_activity_receipts`, `service_template_receipts`).
   - Valida cada assinatura via `to_regprocedure()`, revoga `EXECUTE` de **`authenticated` e `anon`**, e revoga `ALL` de `authenticated` e `anon` em todas as tabelas de `app_private` (23 tabelas no baseline com 031).
   - **Cobertura garantida pelo verify (Parte A):** o Passo 9 de [`031_verify_update_church_member_admin.sql`](../031_verify_update_church_member_admin.sql) **falha com `RAISE EXCEPTION`** se existir qualquer função `SECURITY DEFINER` escritora fora do inventário automático.
   - **Caminhos de escrita fora de RPCs (Parte B):** jobs externos, Edge Functions e qualquer conexão com papel de serviço (`service_role`) ou de dono (`postgres`/`supabase_admin`) **NÃO são cobertos** pela revogação de `EXECUTE` de `authenticated`/`anon`. A regra operacional obrigatória é **pausar todas essas integrações antes da drenagem (Passo 2)**. No baseline canônico não há `pg_cron` nem `pgmq` instalados, mas a pausa de jobs externos permanece procedimento obrigatório mesmo sem extensão instalada.
   - **Verificação em outra sessão (executada em F1, 12/12/2026):** `total_inv=42`, `auth_allowed=0`, `anon_allowed=0`, `app_private_tbl_allowed=0`, `effective_role=authenticated`, recusa **`42501`** (`permission denied for function update_church_member_admin`).

2. **Passo 2 — Drenar os escritores já admitidos (verificação adicional via `pg_stat_activity`):**
   ```sql
   select pid, application_name, state, wait_event_type, wait_event, query_start
   from pg_stat_activity
   where datname = current_database()
     and pid <> pg_backend_pid()
     and state in ('active', 'idle in transaction', 'idle in transaction (aborted)');
   ```

3. **Passo 3 — Executar o rollback sob `READ COMMITTED` ([`031_rollback_update_church_member_admin.sql`](../031_rollback_update_church_member_admin.sql)):**
   - Fixa `BEGIN ISOLATION LEVEL READ COMMITTED` e `lock_timeout = '5s'`; reforça `REVOKE` de `authenticated, anon`; adquire locks internos na ordem canônica (`members` → `access_invitations` → `audit_entries` → `command_receipts`); bloqueia com `P0001` se houver dados dependentes; caso vazio, restaura `list_church_members_admin` (018) e dropa objetos da 031 mantendo a suspensão até o `COMMIT`.

4. **Passo 4 — Reabrir admissão após o `COMMIT` ([`031_rollback_admission_reopen.sql`](031_rollback_admission_reopen.sql)) e comprovar com chamada autenticada válida (Parte C):**
   - Reabre `GRANT EXECUTE ... TO authenticated` (nunca `anon`) pelo mesmo inventário automático e valida `has_function_privilege('authenticated', oid, 'EXECUTE') = true` em cada assinatura reaberta.
   - **Prova executada em outra sessão (F1, 12/12/2026 — chamada autenticada válida, sem sonda `28000`):** `REOPEN_031_OK rpcs_reopened=42`; em outra sessão: `has_function_privilege('authenticated') = true` em **42/42** funções (`anon = 0/42`), `effective_role = authenticated` (JWT `sub` de admin ativo), chamada real a `update_church_member_admin` retornou sucesso e persistiu `persisted_name='Membro F1 Reaberto OK'`, `persisted_email='membro.f1.reaberto@exemplo.com'`.

### 4.2 Inventário automático gerado no laboratório (condicional à instalação da SQL 026)

O total de funções `SECURITY DEFINER` escritoras no inventário automático varia conforme a presença da SQL `026_event_program_editing.sql` (`+2`: `update_event_item` e `remove_event_item`) e das migrações 030/031 sobre as **41** escritoras do baseline canônico `escala_rehearsal_086c` (todas as 4 configurações verificadas fisicamente em 12/12/2026 com `0` escritores fora do inventário):

| Configuração na base descartável | Escritoras no inventário (`verify`) | Revogadas na suspensão (`suspend`) | Composição sobre as 41 do baseline |
|---|---:|---:|---|
| **#155 (031) SEM SQL 026** | **42** | **42** | 41 baseline + 1 (`update_church_member_admin`) |
| **#155 (031) COM SQL 026** | **44** | **44** | 41 baseline + 1 (031) + 2 (`update_event_item`, `remove_event_item`) |
| **#154 (030) SEM SQL 026** | **43** | **43** | 41 baseline + 2 (`add/remove_church_liturgy_leader`) |
| **#154 (030) COM SQL 026** | **45** | **45** | 41 baseline + 2 (030) + 2 (026) |
| *Combinação 026 + 030 + 031 (auditoria conjunta)* | *46* | *46* | *41 baseline + 2 (026) + 2 (030) + 1 (031)* |

Lista completa das **42** funções na configuração **#155 sem SQL 026** (confirmadas por `031_verify_update_church_member_admin.sql` e `031_rollback_admission_suspend.sql`, `tables_revoked=23`, `roles=authenticated,anon`), incluindo todas as RPCs de escrita em `audit_entries`, `command_receipts`, `member_permission_receipts`, `event_planning_receipts` e demais tabelas de `app_private`:

1. `public.add_team_member(uuid, uuid, uuid, uuid)`
2. `public.assign_event_liturgy_leader(uuid, uuid, uuid, uuid, integer)`
3. `public.assign_event_participant(uuid, uuid, uuid, uuid, uuid, uuid, uuid, text)`
4. `public.assign_team_leader(uuid, uuid, uuid, uuid, integer)`
5. `public.cancel_church_event(uuid, uuid, uuid, text, integer)`
6. `public.create_church_event(uuid, uuid, text, text, timestamp with time zone, timestamp with time zone, uuid)`
7. `public.create_church_event_edition(uuid, uuid, text, text, timestamp with time zone, timestamp with time zone, uuid, text)`
8. `public.create_church_member(uuid, uuid, text)`
9. `public.create_church_team(uuid, uuid, text, uuid)`
10. `public.create_event_item(uuid, uuid, uuid, text, text, integer, integer, uuid, uuid)`
11. `public.create_event_type(uuid, uuid, text, text)`
12. `public.create_my_church(uuid, text, text, text, text, text, text)`
13. `public.create_service_template(uuid, uuid, uuid, text, text, jsonb, jsonb)`
14. `public.create_standard_activity(uuid, uuid, text, integer, text, text)`
15. `public.create_team_role(uuid, uuid, uuid, text, text)`
16. `public.deactivate_church_member(uuid, uuid, uuid, text)`
17. `public.decide_access_request(uuid, uuid, uuid, text)`
18. `public.delete_event_type(uuid, uuid, uuid)`
19. `public.delete_service_template(uuid, uuid)`
20. `public.delete_standard_activity(uuid, uuid, uuid)`
21. `public.finish_event_service(uuid, uuid, uuid, integer)`
22. `public.grant_member_qualification(uuid, uuid, uuid, uuid, uuid)`
23. `public.issue_church_invitation(uuid, uuid, uuid, text)`
24. `public.manage_church_admin(uuid, uuid, text, uuid)`
25. `public.publish_event_program(uuid, uuid, uuid)`
26. `public.redeem_invitation_confirm_name(uuid, text, text)`
27. `public.redeem_invitation_propose_name(uuid, text, text)`
28. `public.remove_team_member(uuid, uuid, uuid, uuid)`
29. `public.reorder_event_items(uuid, uuid, uuid, uuid[])`
30. `public.replace_event_participant(uuid, uuid, uuid, uuid, text, text)`
31. `public.restore_church_member(uuid, uuid, uuid, text)`
32. `public.revoke_member_qualification(uuid, uuid, uuid, uuid, uuid)`
33. `public.save_event_program_draft(uuid, uuid, uuid)`
34. `public.set_event_duration_policy(uuid, uuid, uuid, text)`
35. `public.start_event_service(uuid, uuid, uuid, integer)`
36. `public.toggle_event_type_status(uuid, uuid, uuid)`
37. `public.toggle_service_template_status(uuid, uuid, boolean)`
38. `public.toggle_standard_activity_status(uuid, uuid, uuid)`
39. `public.update_church_member_admin(uuid, uuid, uuid, text, text, text)`
40. `public.update_event_type(uuid, uuid, uuid, text, text)`
41. `public.update_service_template(uuid, uuid, uuid, text, text, jsonb, jsonb)`
42. `public.update_standard_activity(uuid, uuid, uuid, text, integer, text, text)`

> *Nota sobre `update_event_item` e `remove_event_item` (SQL 026):* não estão instaladas no baseline de laboratório `escala_rehearsal_086c`, mas por gravarem em `event_items`/`audit_entries`/`event_planning_receipts` são capturadas automaticamente pelo inventário dinâmico sempre que a SQL 026 estiver presente no ambiente.

### 4.3 Ensaios do rollback (`031_rollback_update_church_member_admin.sql`) — CONCLUÍDOS NO LAB

1. **Cenário R1 (vazio) e Cenário R2 (com dados → `P0001`):** validados no laboratório local.
2. **Cenário R3a (espera seguida de `P0001` — F5a, `hold=2s`, 12/12/2026):** escritor `pid=23643` segurou lock 2s e commitou; rollback aguardou (`1780ms`), observou os dados sob `READ COMMITTED` e bloqueou com **`P0001`** (`contact_email=1, receipts=1, audit=1`). **`40P01`: não ocorreu.**
3. **Cenário R3b (timeout `55P03` — F5b, `hold=7s`, 12/12/2026):** escritor `pid=23720` segurou lock 7s; rollback abortou por `lock_timeout = '5s'` (`5139ms`) com **`55P03`** (`canceling statement due to lock timeout` na linha 99 `lock table app_private.members in access exclusive mode`), preservando o commit do escritor. **`40P01`: não ocorreu.**

---

## 5. Checklist de testes HTTP / PostgREST (PENDENTE — somente após aprovação do Codex e aplicação autorizada no banco de teste)

Registrar **Status HTTP** e **código/SQLSTATE do corpo da resposta** em colunas separadas e cruzar com o catálogo (`031_verify_update_church_member_admin.sql`):

| # | Cenário HTTP/PostgREST | RPC | Status HTTP esperado | Código / SQLSTATE esperado no corpo | Resultado |
|---|---|---|---|---|---|
| H1 | Listagem e edição com admin da própria igreja (pré-resgate) | `list_church_members_admin`, `update_church_member_admin` | `200` | `00000` (sem erro) | Pendente |
| H2 | Listagem e edição com não-admin da própria igreja | `list_church_members_admin`, `update_church_member_admin` | `403` / `400` (registrar exato) | `42501` | Pendente |
| H3 | Listagem e edição com admin de outra igreja | `list_church_members_admin`, `update_church_member_admin` | `403` / `400` | `42501` | Pendente |
| H4 | Paridade `email_locked = true` na listagem × `P0026` na mutação (pós-resgate, conta Auth sem resgate, destinatário divergente) | Ambas | `200` (lista) / `400` (mutação) | `P0026` | Pendente |
| H5 | Nome isolado (`p_email: null`) e campo em branco (`""` / `"   "`) | `update_church_member_admin` | `200` | `00000` (`email_changed: false`) | Pendente |
| H6 | Versão nula (`null`) ou vazia (`""`) | `update_church_member_admin` | `400` | `22004` | Pendente |
| H7 | Versão obsoleta | `update_church_member_admin` | `400` | `P0019` | Pendente |
| H8 | Replay idempotente antes da revogação de admin | `update_church_member_admin` | `200` | `00000` (sem mutação duplicada) | Pendente |
| H9 | Replay após revogação de admin | `update_church_member_admin` | `403` / `400` | `42501` | Pendente |
| H10 | Duas edições concorrentes do mesmo membro e edição concorrente com emissão/reemissão/resgate | `update_church_member_admin` | `200` / `400` | `00000` / `P0019` ou `P0026` (sem `40P01`) | Pendente |
| H11 | `auth.users` intacto; recibos e auditoria sem e-mail em texto puro; `031_verify` aprovado | Catálogo | — | `00000` | Pendente |

---

## 6. Auditoria isolada automatizada do PR #155 (`run_isolated_pr_audit.ps1`) — OPÇÃO A (13/12/2026)

Script versionado neste repositório: `docs/sql/concurrency/run_isolated_pr_audit.ps1` (SHA-256: `DE9EDD17327BB152FBBD360F3C0A71B55CADF2597AF59577DB068419583674ED`).

### 6.1 Comando de execução e modelo de suspensão/reabertura (Opção A: superfície exposta pela API e `app_private`)

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File "docs/sql/concurrency/run_isolated_pr_audit.ps1" -TargetPR 155 -OutLogPath "docs/sql/concurrency/2026-12-13-auditoria-log-bruto-031.txt"
```

- **Escopo da garantia (`031_rollback_admission_suspend.sql`):** suspensão exaustiva sobre a superfície exposta pela API (`PGRST_DB_SCHEMAS = public`) e sobre `app_private`; objetos de schemas de plataforma (`extensions`, `supabase_functions`, `auth`, `storage`) são listados com justificativa e fora do alcance declarado. Revoga `EXECUTE` de `authenticated`, `anon` e `PUBLIC` em **100% das funções `SECURITY DEFINER`** dos schemas expostos pela API (`PGRST_DB_SCHEMAS = public`) e de `app_private` (`73` funções no universo `026+031`), sem filtro textual de escritoras, além de revogar todos os privilégios de tabelas, views, sequências e colunas (`23` relações).
- **Indisponibilidade de leituras durante a janela:** chamadas autenticadas/anon de leitura também retornam `42501` na janela (decisão aceita pelo responsável em 13/12/2026).
- **Caminhos fora da suspensão:** `service_role`, dono das funções (`postgres`/`supabase_admin`) e integrações externas (jobs, Edge Functions, conexões de dono) não são cobertos pelo `REVOKE` e exigem pausa e drenagem operacional antes da janela.
- **Armazenamento e guarda operacional do snapshot de ACL (sem objeto no banco):**
  1. **Emissão e guarda:** durante a suspensão (`031_rollback_admission_suspend.sql`), após confirmar `PUBLIC_PRECHECK_OK`, o script emite `ACL_SNAPSHOT_B64|<base64>`, `ACL_SNAPSHOT_SHA256|<sha256>` e a âncora externa `OPERATION_ID_ANCHOR|<operation_id>|<pr>|<config>|<suspended_at>`. O operador responsável pela janela deve registrar a âncora e salvar o snapshot/SHA-256 em artefato local fora do banco antes de iniciar a transação de rollback/reabertura.
  2. **Validação fail-closed, concedente e transação única (`031_rollback_admission_reopen.sql`):** executa em uma única transação (`BEGIN ISOLATION LEVEL READ COMMITTED ... COMMIT`): (a) validação fail-closed (âncora externa obrigatória `expected_operation_id` `P00A5`, presença `P00A1`, SHA-256 `P00A2`, base64/JSON `P00A3`, estrutura/tipos/contagens/escopo/âncora `P00A4`) e verificação prévia de concedente (`P00A6` se o papel executor não puder assumir algum `grantor` via `SET LOCAL ROLE`); (b) mudanças do rollback sem nenhum `GRANT` prévio; (c) restauração exata de ACL (funções, relações, todas as colunas inclusive `attacl NULL`, schemas e `default_acls`, com `grantor` via `SET LOCAL ROLE`); (d) comparação final via `aclexplode` + medição de acesso efetivo pré-`COMMIT` (`has_function_privilege`, `has_table_privilege` com `MAINTAIN`, `has_column_privilege`). Testado nos 9 casos negativos (`SNAPSHOT_AUSENTE`, `SNAPSHOT_TRUNCADO`, `SNAPSHOT_ALTERADO`, `JSON_VAZIO_HASH_PROPRIO`, `OUTRA_JANELA_OPID`, `JSON_INCOMPLETO_HASH_PROPRIO`, `ANCORA_ATUAL_SNAP_OUTRA_JANELA`, `SNAP_ATUAL_ANCORA_OUTRA_JANELA`, `SEM_ANCORA`) tanto em modo `aborted` quanto em modo `committed` (rollback desfeito, `acl_unchanged=True` e `priv_unchanged=True`).
  3. **Limitação aceita de concedente (`grantor`):** a restauração de concedente é comprovada apenas no laboratório com `supabase_admin`; em ambiente hospedado, o operador deve executar com papel que consiga assumir os concedentes do snapshot, ou a reabertura recusa antes de qualquer alteração com `P00A6` (comprovado com executor `postgres` -> `exit=3`, `P00A6`, `acl_unchanged=True`, `priv_unchanged=True`). Nada além disso é garantido.
  4. **Regra em caso de perda do snapshot ou da âncora:** **falha fechada (não reabrir)**. Se o snapshot, seu SHA-256 ou a âncora externa forem perdidos, é proibido recalcular permissões pelo corpo das funções ou conceder acesso manualmente sem conferência; o operador deve manter a janela fechada e escalar ao DBA/responsável pelo produto para reconstrução auditada a partir do backup/catálogo. Alternativa considerada e descartada: tabela permanente em `app_private`, evitando qualquer novo objeto de banco.
- **Schemas fora do alcance e `pg_default_acl`:** no laboratório, `PGRST_DB_SCHEMAS = public` (confirmado no contêiner PostgREST `supabase_rest_escala-convites-http-lab` e sem `pgrst.db_schemas` em `pg_settings`/`pg_db_role_setting`). Os objetos de plataforma acessíveis a `authenticated`/`anon`/`PUBLIC` fora de `public` e `app_private` não são alcançáveis pela API e ficam fora do escopo da suspensão: `extensions.pg_stat_statements` e `extensions.pg_stat_statements_info` (views da extensão `pg_stat_statements` `1.11`, dono `supabase_admin`, `SELECT` para `PUBLIC`, somente leitura) e `supabase_functions.http_request()` (função `RETURNS trigger`, dono `supabase_functions_admin`, `EXECUTE` para `anon`/`authenticated`/`service_role`/`postgres`, gatilho de webhooks da plataforma e não invocável como RPC). `auth` e `storage` têm `rel_accessible=0` e `secdef=0`. Em `app_private`, `pg_default_acl` não possui entradas concedendo privilégios a `authenticated`/`anon`/`PUBLIC` (tabelas criadas após reabertura nascem inacessíveis; funções exigem `REVOKE ALL FROM PUBLIC` explícito conforme padrão do repositório).
- **Reabertura exata e Parte F (`031_rollback_admission_reopen.sql`):**
  - **Rollback abortado:** `REOPEN_031_OK mode=aborted fns_restored=73 rels_restored=23 cols_restored=229 defacls_restored=96 fns_dropped_by_rollback=0 acl_mismatches=0` (`PRE_COMMIT_PRIV_MEASUREMENT` == `POST_COMMIT_PRIV_MEASUREMENT`, `priv_hash=8a94c2057437b2aac2e851e8d9d88ec5`).
  - **Bloco 3 (coluna real, `default_acls` e divergência proposital):** `cols_revoked=1`, `defacls_restored=97`, detecção de divergência proposital em coluna (`ACL_COMPARE_DIFF | column | app_private.members.id`) e `default_acls` (`ACL_COMPARE_DIFF | default_acls`).
  - **Guarda de função nova:** `REOPEN_UNEXPECTED_CODE=3 AUTH_HAS_EXEC_ON_NEW_FN=f`.
  - **Transação única com rollback confirmado (`COMMIT`):** falha em `(d)` abortou a transação inteira (`SINGLE_TX_ABORT_TEST code=3 rollback_undone=t`); execução limpa: `REOPEN_031_OK mode=committed fns_restored=72 rels_restored=23 cols_restored=228 defacls_restored=96 fns_dropped_by_rollback=1 acl_mismatches=0` (`PRE_COMMIT_PRIV_MEASUREMENT` == `POST_COMMIT_PRIV_MEASUREMENT`, `priv_hash=4825e110e81a2a5617363aa69c5c48b6`).
  - **Parte F R3a/R3b sobre a suspensão acima:** `R3a` (`hold=2s`, `rb_wait_ms=2272`, `P0001`, sem `40P01`, `REOPEN_POS_P0001=OK`); `R3b` (`hold=7s`, `rb_wait_ms=5152`, `55P03`, sem `40P01`, `REOPEN_POS_55P03=OK`).
  - **Convites ordem direta (`issue`, `reissue`, `redeem`) e inversa (`-Variant all`):** todas aprovadas no mesmo run.

### 6.2 Conjunto monitorado, controle positivo e janela (`026 + 031`, sem `030`)

- `track_counts = on` confirmado antes das provas; **`24` tabelas monitoradas** derivadas do catálogo (`23` em `app_private` + `auth.users`, `0` em `public`).
- **Controle positivo por tabela:**
  - **Antes da janela (`ANTES_DA_JANELA`):** **`24/24` `VALIDADA`**, `flush_wait_ms=273ms` (`polls=1`, `timeout=5000ms`).
  - **Depois da janela (`DEPOIS_DA_JANELA`):** **`24/24` `VALIDADA`**, `flush_wait_ms=281ms` (`polls=1`, `timeout=5000ms`).
- **Chamadas autenticadas durante a janela e integridade de `auth.users`:**
  - **`25/25` funções** previamente chamáveis negadas com **`sqlstate=42501`** e **`d_ins=0, d_upd=0, d_del=0, md5_diff=0`** nas 24 tabelas.
  - **`auth.users`:** `rows=4->4`, `n_tup_ins=4->4 (d=0)`, `n_tup_upd=1->1 (d=0)`, `n_tup_del=0->0 (d=0)`, `md5_before=438bd90493094ca573969a719481edf5`, `md5_after=438bd90493094ca573969a719481edf5`, `intact=True`.
- **Evidência complementar (análise textual):** classificação renomeada para **`removida na suspensao`** (`69` removidas, `4` não chamáveis; `25` não-DML com análise complementar por assinatura aprovada, alcance declarado apenas para chamadas explícitas nos esquemas previstos).
- **Convites ordem inversa (`031_concurrency_invite_inverse.ps1 -Variant all`):** todas as variantes (`issue`, `reissue`, `redeem` com V3 limpa exigindo mensagem `"Convite não associado a esta conta."` e `redeemed_at`/`redeemed_by_user_id`/`revoked_at`/`revoked_by_user_id` `IS NULL`) aprovadas (`V3_INVERSE_EXIT=0`).

### 6.3 Evidência bruta própria do PR #155

- Arquivo UTF-8 (sem BOM): `docs/sql/concurrency/2026-12-13-auditoria-log-bruto-031.txt`
- SHA-256: `F3718A570B871B72471666D96629BC06A3540705C96221A3FA74135A2018887C`
