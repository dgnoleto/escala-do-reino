# Concorrência, Barreira de Admissão de Rollback e Checklist HTTP/PostgREST — Migration 031 (Issue #147)

Este roteiro define a montagem da **base descartável a partir do baseline canônico**, as provas concorrentes em **duas sessões independentes**, o **procedimento operacional de barreira de admissão e isolamento `READ COMMITTED` do rollback** e a matriz de **testes HTTP/PostgREST** exigida antes do merge do PR #155.

> **STATUS DE EXECUÇÃO (transparência obrigatória — Parte D):**
> - **EXECUTADO EM ENSAIO REVERSÍVEL (`BEGIN ... ROLLBACK`) NO LABORATÓRIO LOCAL:** preflight pré-031 e pós-031, instalação `031`, `031_verify`, `031_rehearsal` (incluindo múltiplas chamadas no mesmo comando SQL com `P0019`), rollback R1 (vazio) e rollback R2 (bloqueio imediato `P0001` com dados).
> - **PENDENTE DE AUTORIZAÇÃO EXPRESSA DO RESPONSÁVEL PARA CRIAR BASE DESCARTÁVEL (NÃO EXECUTADO COM `COMMIT`):** provas físicas de duas sessões independentes (`031_concurrency_session_a/b.sql`) e provas concorrentes de rollback R3a (espera → `P0001`), R3b (timeout `55P03`) e observação de `40P01` (`031_rollback_concurrency_writer.sql`). Nenhum desses resultados concorrentes é declarado como demonstrado até a execução autorizada.
> - **PENDENTE DE REVISÃO DO CODEX E APLICAÇÃO AUTORIZADA NO BANCO DE TESTE:** testes HTTP/PostgREST em `yshmtmjqwwsjrclhaqaf`.
> - **Nenhuma migração foi aplicada** no banco de teste (`yshmtmjqwwsjrclhaqaf`) ou no piloto (`jvpctgqudvjealzileib`).

---

## 1. Montagem da base descartável (baseline canônico — NUNCA usar banco de teste)

As provas físicas com `COMMIT` da Parte D devem rodar exclusivamente em uma **base descartável local** (`escala_rehearsal_031`) montada a partir do dump somente-schema do baseline canônico no contêiner de laboratório (`supabase_db_escala-convites-http-lab`), **nunca** contra o banco de teste (`yshmtmjqwwsjrclhaqaf`) nem contra o piloto (`jvpctgqudvjealzileib`):

1. Obter autorização expressa do responsável para criar e descartar `escala_rehearsal_031`.
2. Produzir dump somente-schema (`pg_dump --schema-only`) do baseline canônico (sem dados, sem senhas/tokens).
3. Criar `escala_rehearsal_031`, restaurar o schema canônico, confirmar 0 registros em `app_private.churches`, executar `031_preflight_update_church_member_admin.sql` (estado `PRE_031_SEM_CONTACT_EMAIL`), instalar `031_update_church_member_admin.sql`, rodar `031_verify_update_church_member_admin.sql` e rodar `031_preflight_update_church_member_admin.sql` (estado `POS_031_COM_CONTACT_EMAIL`).
4. Provisionar base limpa separada para cada cenário destrutivo/concorrente abaixo; descartar `escala_rehearsal_031` ao final sem `FORCE`.

---

## 2. Pré-requisito de produção/piloto (Preflight agregado pré e pós-031)

Executar [`docs/sql/031_preflight_update_church_member_admin.sql`](../031_preflight_update_church_member_admin.sql) (somente leitura, sem PII, executável inclusive sob `SET TRANSACTION READ ONLY`):

- **Antes da 031 (`preflight_stage = 'PRE_031_SEM_CONTACT_EMAIL'`):** funciona sem depender de `m.contact_email`; colunas exclusivas de `contact_email` retornam `NULL` (indicando indisponibilidade pré-instalação, nunca falso zero).
- **Depois da 031 (`preflight_stage = 'POS_031_COM_CONTACT_EMAIL'`):** calcula todas as 5 condições de impacto `P0026` e separa o diagnóstico amplo (`diagnostic_open_invitations_without_contact_email`).
- Não extrapolar contagem zero do banco de teste para o piloto.

---

## 3. Concorrência em duas sessões independentes (`update_church_member_admin`)

### 3.1 Duas edições concorrentes sobre o mesmo membro (`WAIT_OBSERVED` → `P0019`)

Arquivos executáveis (argumentos nomeados + identificação específica de `escala_conc_031_session_b` + inspeção de `pg_locks`):
- [`031_concurrency_session_a.sql`](031_concurrency_session_a.sql)
- [`031_concurrency_session_b.sql`](031_concurrency_session_b.sql)

Procedimento (pendente de autorização da Parte D em `escala_rehearsal_031`):
1. Iniciar `031_concurrency_session_a.sql` (`psql -X -v ON_ERROR_STOP=1 ...`). Aguardar `SESSION_A_READY_HOLDING_LOCK`.
2. Iniciar `031_concurrency_session_b.sql` em segunda sessão independente.
3. Registrar na saída, **nesta ordem**:
   - Sessão A: `WAIT_OBSERVED session_b_pid=... session_b_app=escala_conc_031_session_b blocked_by_pid=... lock_type=... lock_mode=... lock_target=...` e `PASS_SESSION_A preserved_display_name=Alvo Editado Sessao A`.
   - Sessão B: `PASS_SESSION_B_P0019 sqlstate=P0019 final_name=Alvo Editado Sessao A`.

### 3.2 Edição concorrente com emissão, reemissão ou resgate de convite

A ordem física global de locks em `031_update_church_member_admin.sql` segue a mesma direção do resgate da SQL 028 (`church_admin_continuity` → `auth.users FOR SHARE` → `escala_elegibilidade_email:` ASC → `escala_elegibilidade_usuario:` ASC → linhas de domínio). A prova física contra `issue_church_invitation` e `redeem_invitation_confirm_name` permanece pendente de execução na base descartável (registrar SQLSTATE efetivo `P0026`/`P0019` e ausência de `40P01`).

---

## 4. Barreira de admissão, isolamento `READ COMMITTED` e ensaios do rollback (`031_rollback_update_church_member_admin.sql`)

### 4.1 Procedimento operacional obrigatório (barreira de admissão → drenagem → rollback → reabertura no COMMIT)

> **Importante:** consultar `pg_stat_activity` isoladamente **NÃO** fecha a janela contra novos escritores. Ela deve ser usada apenas como **verificação adicional de drenagem** depois que a entrada de novos escritores já foi suspensa.

Executar estritamente nesta ordem em ambiente compartilhado:

1. **Passo 1 — Suspender a entrada de escritores (transação preparatória curta):**
   ```sql
   begin;
   revoke execute on function public.update_church_member_admin(uuid, uuid, uuid, text, text, text) from authenticated;
   revoke execute on function public.issue_church_invitation(uuid, uuid, uuid, text) from authenticated;
   revoke execute on function public.redeem_invitation_confirm_name(uuid, text, text) from authenticated;
   revoke execute on function public.redeem_invitation_propose_name(uuid, text, text) from authenticated;
   revoke execute on function public.decide_access_request(uuid, uuid, uuid, text, text) from authenticated;
   revoke execute on function public.deactivate_church_member(uuid, uuid, uuid, text) from authenticated;
   revoke execute on function public.reactivate_church_member(uuid, uuid, uuid, text) from authenticated;
   commit;
   ```
   A partir desse `COMMIT`, nenhuma nova chamada `authenticated` entra nas RPCs escritoras de membros/convites.

2. **Passo 2 — Drenar os escritores já admitidos (verificação adicional via `pg_stat_activity`):**
   ```sql
   select pid, application_name, state, wait_event_type, wait_event, query_start
   from pg_stat_activity
   where datname = current_database()
     and pid <> pg_backend_pid()
     and state in ('active', 'idle in transaction', 'idle in transaction (aborted)');
   -- Aguardar até 0 linhas de escritores ativos/em transação (verificação complementar à Fase 1).
   ```

3. **Passo 3 — Executar o rollback sob `READ COMMITTED` (`031_rollback_update_church_member_admin.sql`):**
   - Fixa explicitamente `BEGIN ISOLATION LEVEL READ COMMITTED` (impede snapshot congelado antes da espera de lock, que esconderia um commit concorrente no cenário R3a).
   - Reforça o `REVOKE EXECUTE` dentro da própria transação, trava `members` → `access_invitations` → `audit_entries` → `command_receipts` (`lock_timeout = '5s'`), executa `pg_stat_activity` apenas como diagnóstico adicional, bloqueia com `P0001` se houver dados dependentes, restaura `list_church_members_admin` (018) e dropa os objetos da 031 mantendo a suspensão até o `COMMIT`.

4. **Passo 4 — Reabrir admissão das RPCs canônicas somente após o `COMMIT`:**
   - Após o `COMMIT` bem-sucedido do rollback, restaurar `GRANT EXECUTE ... TO authenticated` nas RPCs canônicas anteriores (excluindo `update_church_member_admin`, já removida).
   - Se o rollback falhar com `P0001` e a decisão for manter a 031, restaurar `GRANT EXECUTE ... TO authenticated` incluindo `update_church_member_admin`.

### 4.2 Cenários de ensaio do rollback (Parte D — R3a/R3b/40P01 PENDENTES de autorização de base descartável)

1. **Cenário R1 (vazio) e Cenário R2 (com dados → `P0001`):** já validados em ensaio reversível (`BEGIN ... ROLLBACK`) no laboratório local.
2. **Cenário R3a (espera seguida de `P0001`) — PENDENTE:**
   - Sessão A: `psql -X -v ON_ERROR_STOP=1 -c "set escala.hold_seconds='2';" -f 031_rollback_concurrency_writer.sql`
   - Sessão B (iniciar ao ver `RB_WRITER_READY`): `PGAPPNAME=escala_rb_031_runner psql -X -v ON_ERROR_STOP=1 -f ../031_rollback_update_church_member_admin.sql`
   - Registrar evidência bruta: `RB_WAIT_OBSERVED`, SQLSTATE da Sessão B (esperado `P0001`), se ocorreu `40P01` (deadlock — registrar explicitamente `SIM/NÃO`) e preservação dos dados.
3. **Cenário R3b (timeout `55P03`) — PENDENTE:**
   - Repetir com `set escala.hold_seconds='7';` (acima de `lock_timeout = '5s'`).
   - Registrar evidência bruta: `RB_WAIT_OBSERVED`, SQLSTATE da Sessão B (esperado `55P03`), se ocorreu `40P01` (registrar explicitamente `SIM/NÃO`) e integridade após `RB_WRITER_COMMITTED`.

---

## 5. Checklist de testes HTTP / PostgREST (PENDENTE — somente após aplicação autorizada no banco de teste)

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
