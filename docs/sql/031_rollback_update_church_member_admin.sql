-- ============================================================================
-- 031_rollback_update_church_member_admin.sql
-- Reversão transacional segura da migração 031 (Issue #147).
-- Revisão corretiva 3 — pós-revisão completa do Codex (12/12/2026)
--
-- PRÉ-CONDIÇÃO OPERACIONAL OBRIGATÓRIA — QUIESCÊNCIA COMPROVADA:
--   Antes de executar este rollback em ambiente compartilhado, confirmar janela
--   de manutenção sem sessões concorrentes ativas ou 'idle in transaction' em
--   app_private (consulta pg_stat_activity documentada em
--   docs/sql/concurrency/031_concurrency_rehearsal_guide.md). Escritores
--   externos à 031 (ex.: equipes, eventos, permissões) podem gravar em
--   audit_entries/command_receipts por outros caminhos fora da janela de
--   quiescência.
--
-- Regras de segurança:
--   1. Transação única com lock_timeout = '5s' e statement_timeout = '30s'.
--   2. Ordem de travamento alinhada aos escritores canônicos (007/009/011/013/
--      015/016/027/028/031), que sempre gravam audit_entries ANTES de
--      command_receipts:
--      app_private.members (ACCESS EXCLUSIVE) ->
--      app_private.access_invitations (SHARE ROW EXCLUSIVE) ->
--      app_private.audit_entries (SHARE ROW EXCLUSIVE) ->
--      app_private.command_receipts (SHARE ROW EXCLUSIVE).
--      Todos os locks são adquiridos ANTES de contar dados dependentes e
--      mantidos até o COMMIT.
--   3. BLOQUEIA reversão destrutiva (P0001) se existirem dados dependentes
--      (contact_email preenchido, recibos ou auditoria de update_church_member_admin).
--   4. Restaura a definição canônica anterior e as ACLs de
--      public.list_church_members_admin (docs/sql/018_manage_church_admin.sql)
--      na mesma transação.
-- ============================================================================

begin;

set local lock_timeout = '5s';
set local statement_timeout = '30s';

-- Trava escritores concorrentes ANTES de inspecionar dados dependentes (mantida até COMMIT).
-- Ordem alinhada aos escritores canônicos (audit_entries ANTES de command_receipts):
-- members -> access_invitations -> audit_entries -> command_receipts.
lock table app_private.members in access exclusive mode;
lock table app_private.access_invitations in share row exclusive mode;
lock table app_private.audit_entries in share row exclusive mode;
lock table app_private.command_receipts in share row exclusive mode;

do $$
declare
  v_contact_email_count bigint := 0;
  v_receipt_count bigint := 0;
  v_audit_count bigint := 0;
begin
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
