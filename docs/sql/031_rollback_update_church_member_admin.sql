-- ============================================================================
-- 031_rollback_update_church_member_admin.sql
-- Reversão transacional segura da migração 031 (Issue #147).
-- Revisão corretiva 4 — pós-3ª rodada do Codex (12/12/2026)
--
-- PROCEDIMENTO OPERACIONAL DE BARREIRA DE ADMISSÃO E QUIESCÊNCIA (OBRIGATÓRIO):
--   Consultar `pg_stat_activity` isoladamente NÃO fecha a janela contra novos
--   escritores; ela funciona apenas como verificação adicional de drenagem.
--   Em ambiente compartilhado, executar estritamente nesta ordem (detalhes em
--   docs/sql/concurrency/031_concurrency_rehearsal_guide.md):
--     Passo 1 (Suspender admissão): em transação preparatória curta, revogar
--       EXECUTE de `authenticated` nas RPCs escritoras de membros/convites
--       (`update_church_member_admin`, `issue_church_invitation`,
--       `redeem_invitation_confirm_name`, `redeem_invitation_propose_name`,
--       `decide_access_request`, `deactivate_church_member`,
--       `reactivate_church_member`), impedindo a entrada de novos escritores.
--     Passo 2 (Drenar escritores já admitidos): aguardar conclusão das
--       transações já em voo, usando `pg_stat_activity` apenas como
--       verificação adicional de drenagem.
--     Passo 3 (Executar este rollback): transação única sob `READ COMMITTED`
--       com `lock_timeout = '5s'`; reforça o `REVOKE EXECUTE` em
--       `update_church_member_admin`, adquire os locks na ordem canônica,
--       reconsulta `pg_stat_activity` apenas como diagnóstico adicional,
--       valida ausência de dados dependentes (`P0001`), restaura
--       `list_church_members_admin` (018) e dropa objetos da 031.
--     Passo 4 (Reabrir admissão no COMMIT): a suspensão vigora até o COMMIT
--       do rollback; só após o COMMIT (ou decisão de manter 031 após P0001)
--       restaurar `GRANT EXECUTE` das RPCs canônicas que permanecem ativas.
--
-- ISOLAMENTO EXPLÍCITO (`BEGIN ISOLATION LEVEL READ COMMITTED`):
--   Fixado explicitamente porque sob REPEATABLE READ/SERIALIZABLE o snapshot
--   congelado antes da espera de `LOCK TABLE` omitiria um COMMIT concorrente
--   concluído durante a espera (cenário R3a), podendo apagar dados novos.
--
-- Regras de segurança:
--   1. Transação única `READ COMMITTED` com `lock_timeout = '5s'` e
--      `statement_timeout = '30s'`.
--   2. Ordem de travamento alinhada aos escritores canônicos (007/009/011/013/
--      015/016/027/028/031), que sempre gravam `audit_entries` ANTES de
--      `command_receipts`:
--      `members` (ACCESS EXCLUSIVE) -> `access_invitations` (SHARE ROW EXCLUSIVE)
--      -> `audit_entries` (SHARE ROW EXCLUSIVE) -> `command_receipts` (SHARE ROW EXCLUSIVE).
--   3. BLOQUEIA reversão destrutiva (`P0001`) se existirem dados dependentes
--      (`contact_email` preenchido, recibos ou auditoria de `update_church_member_admin`).
--   4. Restaura a definição canônica anterior e as ACLs de
--      `public.list_church_members_admin` (`docs/sql/018_manage_church_admin.sql`)
--      na mesma transação.
-- ============================================================================

begin isolation level read committed;

set local lock_timeout = '5s';
set local statement_timeout = '30s';

-- Reforço da barreira de admissão dentro da própria transação (mantida até o COMMIT)
do $$
begin
  if current_setting('transaction_isolation') <> 'read committed' then
    raise exception 'ROLLBACK 031 exige isolamento READ COMMITTED para enxergar commits concorrentes após espera.' using errcode = '42501';
  end if;

  if to_regprocedure('public.update_church_member_admin(uuid,uuid,uuid,text,text,text)') is not null then
    revoke execute on function public.update_church_member_admin(uuid, uuid, uuid, text, text, text) from authenticated;
  end if;
end;
$$;

-- Trava escritores concorrentes ANTES de inspecionar dados dependentes (mantida até COMMIT).
-- Ordem alinhada aos escritores canônicos (audit_entries ANTES de command_receipts):
-- members -> access_invitations -> audit_entries -> command_receipts.
lock table app_private.members in access exclusive mode;
lock table app_private.access_invitations in share row exclusive mode;
lock table app_private.audit_entries in share row exclusive mode;
lock table app_private.command_receipts in share row exclusive mode;

do $$
declare
  v_active_other_sessions integer := 0;
  v_contact_email_count bigint := 0;
  v_receipt_count bigint := 0;
  v_audit_count bigint := 0;
begin
  -- Verificação adicional de atividade (NÃO substitui a barreira de admissão prévia)
  select count(*)
  into v_active_other_sessions
  from pg_stat_activity
  where datname = current_database()
    and pid <> pg_backend_pid()
    and state in ('active', 'idle in transaction', 'idle in transaction (aborted)');

  if v_active_other_sessions > 0 then
    raise notice 'ROLLBACK 031 DIAGNÓSTICO: % outra(s) sessão(ões) ativa(s) em pg_stat_activity (verificação adicional; a proteção depende da barreira de admissão prévia + LOCK TABLE).',
      v_active_other_sessions;
  end if;

  if exists (
    select 1
    from information_schema.columns
    where table_schema = 'app_private'
      and table_name = 'members'
      and column_name = 'contact_email'
  ) then
    execute 'select count(*) from app_private.members where contact_email is not null'
      into v_contact_email_count;
  end if;

  select count(*) into v_receipt_count
  from app_private.command_receipts
  where action = 'update_church_member_admin';

  select count(*) into v_audit_count
  from app_private.audit_entries
  where action = 'update_church_member_admin';

  if v_contact_email_count > 0 or v_receipt_count > 0 or v_audit_count > 0 then
    raise exception
      'ROLLBACK 031 BLOQUEADO: existem dados dependentes (contact_email=%, receipts=%, audit=%). Reconcilie explicitamente antes de reverter.',
      v_contact_email_count, v_receipt_count, v_audit_count
      using errcode = 'P0001';
  end if;
end;
$$;

-- Restaura definição canônica anterior de public.list_church_members_admin (docs/sql/018_manage_church_admin.sql)
create or replace function public.list_church_members_admin(
  p_church_id uuid,
  p_status_filter text default 'all',
  p_limit integer default 20,
  p_offset integer default 0
)
returns table (
  items jsonb,
  total_count bigint
)
language plpgsql
stable
security definer
set search_path = ''
set statement_timeout = '5s'
as $function$
declare
  v_user_id uuid;
  v_limit integer;
  v_offset integer;
  v_status text;
  v_total bigint;
  v_items jsonb;
begin
  v_user_id := (select auth.uid());
  if v_user_id is null then
    raise exception 'Não autenticado.' using errcode = '28000';
  end if;

  if p_church_id is null then
    raise exception 'Identificador de igreja obrigatório.' using errcode = '22004';
  end if;

  if not exists (
    select 1
    from app_private.church_access ca
    join auth.users u on u.id = ca.user_id
    join app_private.churches c on c.id = ca.church_id
    join app_private.members m on m.church_id = ca.church_id and m.id = ca.member_id
    where ca.church_id = p_church_id
      and ca.user_id = v_user_id
      and ca.is_admin = true
      and ca.status = 'active'
      and ca.onboarding_completed_at is not null
      and c.status = 'active'
      and m.status = 'active'
      and u.email_confirmed_at is not null
      and u.deleted_at is null
      and not coalesce(u.is_anonymous, false)
      and (u.banned_until is null or u.banned_until <= clock_timestamp())
  ) then
    raise exception 'Acesso administrativo não autorizado nesta igreja.' using errcode = '42501';
  end if;

  v_status := lower(coalesce(trim(p_status_filter), 'all'));
  if v_status not in ('all', 'active', 'inactive') then
    v_status := 'all';
  end if;

  v_limit := greatest(1, least(coalesce(p_limit, 20), 100));
  v_offset := greatest(0, coalesce(p_offset, 0));

  select count(*)
  into v_total
  from app_private.members m
  where m.church_id = p_church_id
    and (
      v_status = 'all'
      or (v_status = 'active' and m.status = 'active')
      or (v_status = 'inactive' and m.status = 'inactive')
    );

  select coalesce(jsonb_agg(item_json), '[]'::jsonb)
  into v_items
  from (
    select jsonb_build_object(
      'member_id', m.id,
      'display_name', m.display_name,
      'status', m.status,
      'created_at', m.created_at,
      'updated_at', to_char(m.updated_at at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US"Z"'),
      'has_active_access', exists (
        select 1 from app_private.church_access ca
        where ca.church_id = p_church_id
          and ca.member_id = m.id
          and ca.status = 'active'
      ),
      'has_church_access', exists (
        select 1 from app_private.church_access ca
        where ca.church_id = p_church_id
          and ca.member_id = m.id
      ),
      'has_revoked_access', exists (
        select 1 from app_private.church_access ca
        where ca.church_id = p_church_id
          and ca.member_id = m.id
          and ca.status = 'revoked'
      ),
      'is_admin', coalesce((
        select ca.is_admin
        from app_private.church_access ca
        where ca.church_id = p_church_id
          and ca.member_id = m.id
          and ca.status = 'active'
      ), false),
      'is_current_user', coalesce((
        select ca.user_id = v_user_id
        from app_private.church_access ca
        where ca.church_id = p_church_id
          and ca.member_id = m.id
          and ca.status = 'active'
      ), false)
    ) as item_json
    from app_private.members m
    where m.church_id = p_church_id
      and (
        v_status = 'all'
        or (v_status = 'active' and m.status = 'active')
        or (v_status = 'inactive' and m.status = 'inactive')
      )
    order by lower(m.display_name) asc, m.id asc
    limit v_limit
    offset v_offset
  ) sub;

  return query select v_items, v_total;
end;
$function$;

alter function public.list_church_members_admin(uuid, text, integer, integer) owner to postgres;
revoke all on function public.list_church_members_admin(uuid, text, integer, integer) from public, anon, service_role;
grant execute on function public.list_church_members_admin(uuid, text, integer, integer) to authenticated;

drop function if exists public.update_church_member_admin(uuid, uuid, uuid, text, text, text);
alter table app_private.members drop constraint if exists members_contact_email_valid;
alter table app_private.members drop column if exists contact_email;

commit;
