# Concorrência, Rollback e Checklist HTTP/PostgREST — Migration 031 (Issue #147)

Este roteiro cobre as provas concorrentes em **duas sessões independentes**, os três cenários obrigatórios de **guarda de rollback** e a matriz de **testes HTTP/PostgREST** exigida antes do merge do PR #155.

> **Aviso de escopo:** nenhuma migração foi aplicada no banco de teste (`yshmtmjqwwsjrclhaqaf`) ou no piloto (`jvpctgqudvjealzileib`) durante a preparação destes arquivos. Todas as provas físicas com `COMMIT` devem rodar exclusivamente em banco descartável (`escala_rehearsal_031`) ou, no caso dos testes HTTP/PostgREST, no ambiente de teste **somente após revisão aprovada do Codex e autorização expressa do responsável**.

---

## 1. Pré-requisito de produção/piloto (Preflight agregado)

Antes de qualquer aplicação fora de laboratório, executar [`docs/sql/031_preflight_update_church_member_admin.sql`](../031_preflight_update_church_member_admin.sql) (somente leitura, contagens agregadas sem PII):

- Não extrapolar o resultado zero do banco de teste para o banco piloto.
- Mesmo quando qualquer contagem for `> 0`, a RPC `public.update_church_member_admin` bloqueia com `P0026` e `public.list_church_members_admin` retorna `email_locked = true` usando exatamente o mesmo predicado de 5 condições.

---

## 2. Concorrência em duas sessões independentes (`update_church_member_admin`)

### 2.1 Duas edições concorrentes sobre o mesmo membro (`P0019`)

Arquivos executáveis (em banco descartável com a migration 031 instalada e fixtures limpas):
- [`031_concurrency_session_a.sql`](031_concurrency_session_a.sql)
- [`031_concurrency_session_b.sql`](031_concurrency_session_b.sql)

Procedimento:
1. Iniciar `031_concurrency_session_a.sql` na sessão A (`psql -X -v ON_ERROR_STOP=1 ...`). Ela cria as fixtures isoladas com 2 admins elegíveis e 1 membro pré-resgate, captura `v_initial_updated_at`, abre a transação de edição e retém o lock `FOR UPDATE` em `app_private.members`.
2. Quando a sessão A imprimir `SESSION_A_READY_HOLDING_LOCK`, iniciar `031_concurrency_session_b.sql` na sessão B (em paralelo, sessão independente) usando o mesmo `p_expected_updated_at`.
3. A sessão A observa a sessão B bloqueada diretamente pelo PID da sessão A via `pg_blocking_pids` (`WAIT_OBSERVED`) e só então executa `COMMIT`.
4. A sessão B desbloqueia, reavalia o registro atualizado sob `READ COMMITTED`, detecta divergência em `updated_at` e falha obrigatoriamente com **SQLSTATE `P0019`**.

Critério de aprovação:
- Ambas as sessões saem com código 0 (`PASS_SESSION_A` + `PASS_SESSION_B_P0019`).
- A prova **não pode** ser substituída por execução sequencial na mesma sessão.

### 2.2 Edição concorrente com emissão, reemissão ou resgate de convite

A migration 031 adquire os locks consultivos canônicos da SQL 028 (`church_admin_continuity`, `escala_elegibilidade_email:<email>` em ordem ascendente e `escala_elegibilidade_usuario:<uid>` em ordem ascendente) antes dos row locks (`auth.users` → `churches` → `members` → `church_access` → `access_invitations`):

- **Edição vs Emissão/Reemissão (`issue_church_invitation`):** abrir sessão A com `update_church_member_admin` alterando e-mail e sessão B emitindo/reemitindo convite para o mesmo membro/e-mail. Esperado: serialização sem deadlock (`40P01` proibido); quem entrar segundo vê o estado commitado pelo primeiro.
- **Edição vs Resgate (`redeem_invitation_confirm_name`):** abrir sessão A com `redeem_invitation_confirm_name` (que retém `escala_elegibilidade_email:` e marca `redeemed_at` + cria `church_access`) e sessão B chamando `update_church_member_admin` com troca de e-mail para o mesmo membro. Esperado: sessão B aguarda o `COMMIT` da sessão A (comprovado via `pg_blocking_pids`) e, ao retomar, falha com **`P0026`** (e-mail travado após resgate) ou **`P0019`** (versão alterada), **nunca** alterando e-mail após resgate nem tocando em `auth.users`.

---

## 3. Ensaio dos três cenários de guarda do rollback (`031_rollback_update_church_member_admin.sql`)

Executar em três bases descartáveis limpas com a migration 031 instalada:

1. **Cenário R1 — Reversão vazia (sem dados dependentes):**
   - Nenhum recibo ou auditoria de `update_church_member_admin` existe.
   - Executar `031_rollback_update_church_member_admin.sql`.
   - **Esperado:** `COMMIT` com sucesso; `update_church_member_admin` removida; `list_church_members_admin` restaurada para definição canônica 018; ACLs (`REVOKE ALL ... FROM public, anon, service_role` + `GRANT EXECUTE ... TO authenticated`) preservadas na mesma transação.

2. **Cenário R2 — Reversão com dados dependentes (bloqueio obrigatório):**
   - Executar 1 chamada válida de `update_church_member_admin` e commitar (gerando 1 recibo em `command_receipts` e 1 evento em `audit_entries`).
   - Executar `031_rollback_update_church_member_admin.sql`.
   - **Esperado:** erro `P0001` (`ROLLBACK 031 BLOQUEADO`), transação revertida, nenhum dado apagado, função `update_church_member_admin` intacta.

3. **Cenário R3 — Reversão com escritor concorrente ativo:**
   - Sessão A abre transação e executa `update_church_member_admin` (sem `COMMIT` ainda), mantendo lock em `app_private.members`.
   - Sessão B inicia `031_rollback_update_church_member_admin.sql`.
   - **Esperado:** sessão B tenta `LOCK TABLE app_private.members IN ACCESS EXCLUSIVE MODE` sob `lock_timeout = '5s'`:
     - Se a sessão A segurar além de 5s: sessão B falha com **`55P03` (lock_not_available)** — rollback abortado sem apagar dados.
     - Se a sessão A commitar antes de 5s: sessão B adquire os locks após o `COMMIT`, conta os dados recém-gravados por A e falha com **`P0001` (`ROLLBACK 031 BLOQUEADO`)** — **nunca** apaga dados nem deixa estado parcial.

---

## 4. Checklist de testes HTTP / PostgREST (antes do merge)

Executar contra `yshmtmjqwwsjrclhaqaf` **somente após revisão do Codex e autorização expressa de aplicação da 031 no banco de teste**. Registrar **HTTP Status** e **SQLSTATE** separadamente em cada linha, e cruzar o resultado com o catálogo (`031_verify_update_church_member_admin.sql`):

| # | Cenário HTTP/PostgREST (`POST /rest/v1/rpc/update_church_member_admin`) | HTTP esperado | SQLSTATE esperado | Observação / Verificação cruzada |
|---|---|---|---|---|
| H1 | Membro comum / líder não-admin / admin de outra igreja | `403` ou `400` (registrar exato do PostgREST) | `42501` | Mensagem uniforme sem vazar existência/estado da igreja ou alvo |
| H2 | Admin edita nome e e-mail antes do resgate | `200` | `00000` | `auth.users` intacto; recibo e auditoria sem e-mail em texto puro |
| H3 | Admin tenta alterar e-mail após resgate (`redeemed_at IS NOT NULL`) | `400` | `P0026` | `list_church_members_admin` já mostrava `email_locked = true` |
| H4 | Admin tenta alterar e-mail com conta existente em `auth.users` (sem resgate) | `400` | `P0026` | Mesmo predicado em `list_church_members_admin` (`email_locked = true`) |
| H5 | Admin tenta alterar e-mail quando destinatário do convite diverge de `contact_email` | `400` | `P0026` | Mesmo predicado em `list_church_members_admin` (`email_locked = true`) |
| H6 | Admin altera somente o nome de membro travado (`p_email: null`) | `200` | `00000` | Nome atualizado; e-mail inalterado; `email_changed: false` |
| H7 | Admin envia `p_email: ""` ou `"   "` | `200` | `00000` | Tratado explicitamente como "sem alteração"; `email_changed: false` |
| H8 | Admin envia `p_expected_updated_at` ausente (`null`) ou vazio (`""`) | `400` | `22004` | Precondição obrigatória |
| H9 | Admin envia `p_expected_updated_at` obsoleto | `400` | `P0019` | Conflito otimista sem sobrescrita |
| H10 | Duas edições concorrentes do mesmo membro (2 sessões HTTP/SQL independentes) | 1x `200` / 1x `400` | `00000` / `P0019` | Nenhuma sobrescrita silenciosa |
| H11 | Edição concorrente com emissão/reemissão/resgate (2 sessões independentes) | Determinístico sem `40P01` | `P0026` ou `P0019` pós-resgate | `auth.users` intacto; recibos e auditoria não duplicam endereço |
| H12 | Inspeção de catálogo pós-instalação (`031_verify_update_church_member_admin.sql`) | — | `00000` | Sobrecargas = 1, owner `postgres`, allowlist ACL, RLS/FORCE RLS |
