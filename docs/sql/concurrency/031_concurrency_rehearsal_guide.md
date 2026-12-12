# Concorrência, Rollback e Checklist HTTP/PostgREST — Migration 031 (Issue #147)

Este roteiro define a montagem da **base descartável a partir do baseline canônico**, as provas concorrentes em **duas sessões independentes**, a **pré-condição de quiescência e os ensaios de rollback** e a matriz de **testes HTTP/PostgREST** exigida antes do merge do PR #155.

> **STATUS DE EXECUÇÃO (transparência obrigatória):**
> - **NÃO EXECUTADO FISICAMENTE AINDA (PENDENTE):** provas de duas sessões com `COMMIT` (`031_concurrency_session_a/b.sql`), provas concorrentes do rollback com escritor ativo (`P0001`, `55P03` e observação de `40P01`) e testes HTTP/PostgREST contra `yshmtmjqwwsjrclhaqaf`. Nenhum desses comportamentos é declarado como demonstrado neste documento até a execução autorizada na base descartável e no ambiente de teste.
> - **Nenhuma migração foi aplicada** no banco de teste (`yshmtmjqwwsjrclhaqaf`) ou no piloto (`jvpctgqudvjealzileib`).

---

## 1. Montagem da base descartável (baseline canônico — NUNCA usar banco de teste)

As provas físicas com `COMMIT` devem rodar exclusivamente em uma **base descartável local** (`escala_rehearsal_031`) montada a partir do dump somente-schema do baseline canônico no contêiner de laboratório (ex.: `supabase_db_escala-convites-http-lab`), **nunca** contra o banco de teste (`yshmtmjqwwsjrclhaqaf`) nem contra o piloto (`jvpctgqudvjealzileib`):

1. Obter autorização expressa do responsável para criar e descartar `escala_rehearsal_031`.
2. Produzir dump somente-schema (`pg_dump --schema-only`) do baseline canônico (sem dados, sem senhas/tokens).
3. Criar `escala_rehearsal_031`, restaurar o schema canônico, confirmar 0 registros em `app_private.churches` e instalar `031_update_church_member_admin.sql` + rodar `031_verify_update_church_member_admin.sql`.
4. Provisionar base limpa separada para cada cenário destrutivo/concorrente abaixo; descartar `escala_rehearsal_031` ao final sem `FORCE`.

---

## 2. Pré-requisito de produção/piloto (Preflight agregado)

Antes de qualquer aplicação fora de laboratório, executar [`docs/sql/031_preflight_update_church_member_admin.sql`](../031_preflight_update_church_member_admin.sql) (somente leitura, contagens agregadas sem PII):

- Não extrapolar o resultado zero do banco de teste para o banco piloto.
- Os contadores de impacto aplicam a mesma condição de não nulidade da RPC (`m.contact_email is not null and btrim(m.contact_email) <> ''`); `contact_email IS NULL` não é tratado como divergência e aparece apenas na coluna de diagnóstico amplo (`diagnostic_open_invitations_without_contact_email`).
- Mesmo quando qualquer contagem de impacto for `> 0`, a RPC aplica `P0026` e `list_church_members_admin` retorna `email_locked = true`.

---

## 3. Concorrência em duas sessões independentes (`update_church_member_admin`)

### 3.1 Duas edições concorrentes sobre o mesmo membro (`WAIT_OBSERVED` → `P0019`)

Arquivos executáveis (argumentos nomeados + identificação específica de `escala_conc_031_session_b` + inspeção de `pg_locks`):
- [`031_concurrency_session_a.sql`](031_concurrency_session_a.sql)
- [`031_concurrency_session_b.sql`](031_concurrency_session_b.sql)

Procedimento (pendente de execução autorizada em `escala_rehearsal_031`):
1. Iniciar `031_concurrency_session_a.sql` (`psql -X -v ON_ERROR_STOP=1 ...`). Aguarde `SESSION_A_READY_HOLDING_LOCK`.
2. Iniciar `031_concurrency_session_b.sql` em segunda sessão independente.
3. Registrar na saída, **nesta ordem**:
   - Na Sessão A: `WAIT_OBSERVED session_b_pid=... session_b_app=escala_conc_031_session_b blocked_by_pid=... lock_type=... lock_mode=... lock_target=...` (comprovando qual lock físico bloqueou exatamente a Sessão B) e `PASS_SESSION_A preserved_display_name=Alvo Editado Sessao A`.
   - Na Sessão B: `PASS_SESSION_B_P0019 sqlstate=P0019 final_name=Alvo Editado Sessao A` (preservando integralmente o resultado da Sessão A).

### 3.2 Edição concorrente com emissão, reemissão ou resgate de convite

A ordem física global de locks em `031_update_church_member_admin.sql` foi alinhada ao resgate da SQL 028 (`church_admin_continuity` → `auth.users FOR SHARE` → `escala_elegibilidade_email:` ASC → `escala_elegibilidade_usuario:` ASC → linhas de domínio). O comportamento concorrente contra `issue_church_invitation` e `redeem_invitation_confirm_name` deve ser comprovado na base descartável, registrando o SQLSTATE efetivo (`P0026` ou `P0019`) e ausência de `40P01`.

---

## 4. Pré-condição de quiescência e ensaios do rollback (`031_rollback_update_church_member_admin.sql`)

### 4.1 Pré-condição operacional de quiescência

O rollback alinha os locks à ordem dos escritores canônicos (`members` → `access_invitations` → `audit_entries` → `command_receipts`), mas como escritores externos à 031 (ex.: equipes, eventos, permissões) podem gravar em `audit_entries` por outros caminhos, a **quiescência comprovada** é pré-condição operacional antes do rollback em ambiente compartilhado:

```sql
select pid, application_name, state, wait_event_type, wait_event, query_start
from pg_stat_activity
where datname = current_database()
  and pid <> pg_backend_pid()
  and state in ('active', 'idle in transaction', 'idle in transaction (aborted)');
-- Esperado: 0 linhas antes de iniciar o rollback.
```

### 4.2 Cenários de ensaio do rollback (a provar na base descartável com dados reais)

1. **Cenário R1 — Reversão vazia:** sem `contact_email` preenchido nem recibos/auditoria de `update_church_member_admin`. Executar `031_rollback_update_church_member_admin.sql`. Critério: `COMMIT` limpo e `list_church_members_admin` restaurada com ACLs canônicas.
2. **Cenário R2 — Reversão com dados dependentes (bloqueio imediato):** 1 execução commitada de `update_church_member_admin`. Executar `031_rollback_update_church_member_admin.sql`. Critério: falha `P0001` (`ROLLBACK 031 BLOQUEADO`), zero perda de dados.
3. **Cenário R3a — Escritor concorrente commita antes de 5s (espera seguida de `P0001`):**
   - Sessão A (`application_name = 'escala_rb_031_writer'`): `BEGIN; SELECT * FROM public.update_church_member_admin(...);` (segura por ~2s enquanto Sessão B entra).
   - Sessão B: executa `031_rollback_update_church_member_admin.sql`.
   - Sessão A observa Sessão B esperando em `pg_blocking_pids` (`lock_type=relation`, `mode=AccessExclusiveLock` em `app_private.members`), então executa `COMMIT`.
   - **Registrar evidência bruta:** se Sessão B retorna `P0001` após esperar, se ocorre `40P01` (deadlock — deve ser `NÃO`) e contagem de dados preservados.
4. **Cenário R3b — Escritor concorrente segura por > 5s (timeout `55P03`):**
   - Sessão A mantém transação aberta por > 6s; Sessão B executa `031_rollback_update_church_member_admin.sql` (`lock_timeout = '5s'`).
   - **Registrar evidência bruta:** se Sessão B falha com `55P03` (`lock_not_available`), se ocorre `40P01` (deadlock — deve ser `NÃO`) e confirmação de integridade após `COMMIT` de A.

---

## 5. Checklist de testes HTTP / PostgREST (executar somente após aplicação autorizada no banco de teste)

Registrar **Status HTTP** e **código/SQLSTATE do corpo da resposta** em colunas separadas e cruzar com o catálogo (`031_verify_update_church_member_admin.sql`):

| # | Cenário HTTP/PostgREST | RPC | Status HTTP esperado | Código / SQLSTATE esperado no corpo | Resultado (Pendente) |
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
