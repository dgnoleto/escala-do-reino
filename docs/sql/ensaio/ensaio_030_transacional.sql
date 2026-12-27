-- ============================================================================
-- ensaio_030_transacional.sql
-- Ensaio transacional da migração 030 (#150/#167), somente para execução com
-- autorização expressa do responsável, sem COMMIT (encerra em ROLLBACK).
-- Origens concatenadas (sem alteração, exceto remoção de begin;/commit; de topo da 030):
--   * docs/sql/030_church_liturgy_leaders.sql
--     SHA-256: 099CFDAADAB9C4471412C44F06C67C72ADDA87F6A94811990675B2F40145D133
--   * docs/sql/030_verify_church_liturgy_leaders.sql
--     SHA-256: 81CD0BDD97018BDCC482FC9C277539E7C30B58C7BBFACFD9C1D25D7C175D9206
--   * docs/sql/030_manifesto_teste.sql
--     SHA-256: C46ECDD4DCF7EE70AAD1C0B6DCB3F430D6EA61A7555ECCFFCBE5502F722C7993
--   * docs/sql/030_comparacao_manifesto.sql
--     SHA-256: 07E0D8512B7A4C0F95071DEBCD31A78D6D0F2369D6AB524E386F623C5D2987A9
--   * docs/sql/run_030.sql
--     SHA-256: BF44A11817B27291EC3AF30BA25188D4D412CD99B2A8F8E7AA7CD2C43D72610C
-- ============================================================================

begin;

do $$
declare
  v_user text := current_user;
  v_search_path text := current_setting('search_path');
begin
  if v_user <> 'postgres' then
    raise exception 'Papel executor inesperado: current_user=% (esperado: postgres). Abortando antes de qualquer alteracao.', v_user;
  end if;

  if 'auth' = any(current_schemas(false)) or not ('public' = any(current_schemas(false))) then
    raise exception 'search_path incompativel na conexao executora: search_path=% (esperado: incluir public e nao incluir auth). Abortando antes de qualquer alteracao.', v_search_path;
  end if;
end
$$;

-- ============================================================================
-- 030_church_liturgy_leaders.sql
-- Issue #150: Lista simples de líderes de liturgia da igreja e filtro de seletores
-- Revisão corretiva 2 — pós-revisão completa do Codex (12/12/2026)
--
-- Ambiente alvo: teste (yshmtmjqwwsjrclhaqaf) — NÃO aplicar no piloto
-- (jvpctgqudvjealzileib) sem revisão independente obrigatória do Codex e
-- autorização expressa do responsável.
--
-- Referências de origem das RPCs evoluídas:
--   - public.create_church_event_edition: docs/sql/023b_event_creation_security_hardening.sql
--     (incorporada pelo instalador docs/sql/025_atomic_event_planning_installer.sql)
--   - public.create_church_event e public.assign_event_liturgy_leader:
--     docs/sql/016_member_lifecycle_effective.sql
--
-- Correções incorporadas:
--   1. Recusas uniformes (42501) para igreja inexistente, inativa ou falta de
--      permissão em todas as RPCs; nenhum dado do alvo é acessado ou bloqueado
--      antes da decisão definitiva de autorização.
--   2. Ordem de locks alinhada à SQL 015 / 023b (via 025) (evita ciclos com demais escritores):
--      advisory(cmd) -> [advisory(church_admin_continuity)] -> churches ->
--      church_access(caller) -> members(caller) -> auth.users(caller) ->
--      [church_liturgy_leaders(caller)] -> (replay) ->
--      members(target) -> church_liturgy_leaders(target) -> events(target).
--   3. Autoridade vigente protegida e validada ANTES de qualquer devolução de
--      recibo ou erro dependente do alvo (P0020 não vaza para não autorizado).
--   4. Contrato confirmado pelo responsável (12/12/2026): membro ativo da lista
--      pode indicar outro membro ativo da lista ao criar evento.
-- ============================================================================


-- ----------------------------------------------------------------------------
-- 1. Tabela app_private.church_liturgy_leaders
-- ----------------------------------------------------------------------------
create table if not exists app_private.church_liturgy_leaders (
  id uuid primary key default gen_random_uuid(),
  church_id uuid not null references app_private.churches(id) on delete restrict,
  member_id uuid not null,
  status text not null default 'active' check (status in ('active', 'inactive')),
  added_by_user_id uuid not null references auth.users(id) on delete restrict,
  created_at timestamptz not null default clock_timestamp(),
  updated_at timestamptz not null default clock_timestamp(),
  constraint church_liturgy_leaders_church_member_unique unique (church_id, member_id),
  constraint church_liturgy_leaders_church_member_fkey
    foreign key (church_id, member_id)
    references app_private.members(church_id, id)
    on delete restrict
);

create index if not exists church_liturgy_leaders_church_active_idx
  on app_private.church_liturgy_leaders (church_id, member_id)
  where status = 'active';

alter table app_private.church_liturgy_leaders owner to postgres;
alter table app_private.church_liturgy_leaders enable row level security;
alter table app_private.church_liturgy_leaders force row level security;

revoke all on table app_private.church_liturgy_leaders from public, anon, authenticated, service_role;

comment on table app_private.church_liturgy_leaders is
  'Lista simples de líderes de liturgia autorizados pela administração da igreja (Issue #150).';

-- ----------------------------------------------------------------------------
-- 2. public.list_church_liturgy_leaders(p_church_id uuid)
--    Leitura para membro ativo da igreja; recusa uniforme 42501.
-- ----------------------------------------------------------------------------
create or replace function public.list_church_liturgy_leaders(
  p_church_id uuid
)
returns table (
  member_id uuid,
  display_name text,
  created_at timestamptz,
  updated_at timestamptz
)
language plpgsql
stable
security definer
set search_path = ''
set statement_timeout = '5s'
as $$
declare
  v_user_id uuid;
  v_caller_member_id uuid;
begin
  v_user_id := (select auth.uid());
  if v_user_id is null then
    raise exception 'Não autenticado.' using errcode = '28000';
  end if;

  if p_church_id is null then
    raise exception 'Identificador da igreja obrigatório.' using errcode = '22004';
  end if;

  select ca.member_id
  into v_caller_member_id
  from app_private.church_access ca
  join app_private.churches c on c.id = ca.church_id
  join app_private.members m on m.id = ca.member_id and m.church_id = ca.church_id
  join auth.users u on u.id = ca.user_id
  where ca.user_id = v_user_id
    and ca.church_id = p_church_id
    and ca.status = 'active'
    and ca.onboarding_completed_at is not null
    and c.status = 'active'
    and m.status = 'active'
    and u.email_confirmed_at is not null
    and u.deleted_at is null
    and not coalesce(u.is_anonymous, false)
    and (u.banned_until is null or u.banned_until <= clock_timestamp());

  if v_caller_member_id is null then
    raise exception 'Acesso não autorizado nesta igreja.' using errcode = '42501';
  end if;

  return query
  select
    cll.member_id,
    m.display_name,
    cll.created_at,
    cll.updated_at
  from app_private.church_liturgy_leaders cll
  join app_private.members m
    on m.church_id = cll.church_id
   and m.id = cll.member_id
  where cll.church_id = p_church_id
    and cll.status = 'active'
    and m.status = 'active'
  order by lower(m.display_name) asc, cll.member_id asc;
end;
$$;

alter function public.list_church_liturgy_leaders(uuid) owner to postgres;
revoke all on function public.list_church_liturgy_leaders(uuid) from public, anon, service_role;
grant execute on function public.list_church_liturgy_leaders(uuid) to authenticated;

-- ----------------------------------------------------------------------------
-- 3. public.add_church_liturgy_leader(p_church_id, p_command_id, p_member_id)
--    Exclusiva de administrador ativo. Não exige liderança de equipe.
--    Recusa uniforme 42501 antes de tocar no alvo ou devolver recibo.
-- ----------------------------------------------------------------------------
create or replace function public.add_church_liturgy_leader(
  p_church_id uuid,
  p_command_id uuid,
  p_member_id uuid
)
returns table (
  command_id uuid,
  action text,
  church_id uuid,
  result_entity_id uuid,
  result_payload jsonb,
  created_at timestamptz
)
language plpgsql
security definer
set search_path = ''
set statement_timeout = '5s'
as $$
declare
  v_user_id uuid;
  v_caller_member_id uuid;
  v_is_admin boolean;
  v_target_member app_private.members%rowtype;
  v_params_hash bytea;
  v_existing_receipt record;
  v_existing_row app_private.church_liturgy_leaders%rowtype;
  v_leader_row_id uuid;
  v_reactivated boolean := false;
  v_now timestamptz;
  v_payload jsonb;
  c_action constant text := 'add_church_liturgy_leader';
  c_auth_err constant text := 'Acesso administrativo não autorizado nesta igreja.';
begin
  if current_setting('transaction_isolation') <> 'read committed' then
    raise exception 'Esta operação exige READ COMMITTED.' using errcode = '42501';
  end if;

  v_user_id := (select auth.uid());
  if v_user_id is null then
    raise exception 'Não autenticado.' using errcode = '28000';
  end if;

  if p_church_id is null or p_command_id is null or p_member_id is null then
    raise exception 'Parâmetros obrigatórios ausentes.' using errcode = '22004';
  end if;

  -- Pré-checagem sem locks: igreja inexistente, inativa ou não-admin -> mesma recusa 42501
  if not exists (
    select 1
    from app_private.church_access ca
    join app_private.churches c on c.id = ca.church_id
    join app_private.members m on m.church_id = ca.church_id and m.id = ca.member_id
    join auth.users u on u.id = ca.user_id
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
    raise exception '%', c_auth_err using errcode = '42501';
  end if;

  -- [Lock 1] Advisory lock de idempotência do comando
  perform pg_catalog.pg_advisory_xact_lock(hashtext(v_user_id::text), hashtext(p_command_id::text));

  -- [Lock 2] Gate de continuidade administrativa da igreja (alinhado ao 016)
  perform pg_catalog.pg_advisory_xact_lock(hashtext('church_admin_continuity'), hashtext(p_church_id::text));

  -- [Lock 3] Igreja ativa (FOR SHARE)
  perform 1
  from app_private.churches c
  where c.id = p_church_id
    and c.status = 'active'
  for share;

  if not found then
    raise exception '%', c_auth_err using errcode = '42501';
  end if;

  -- [Lock 4] Vínculo de acesso do operador (FOR SHARE)
  select ca.member_id, coalesce(ca.is_admin, false)
  into v_caller_member_id, v_is_admin
  from app_private.church_access ca
  where ca.church_id = p_church_id
    and ca.user_id = v_user_id
    and ca.status = 'active'
    and ca.onboarding_completed_at is not null
  for share;

  if v_caller_member_id is null or not v_is_admin then
    raise exception '%', c_auth_err using errcode = '42501';
  end if;

  -- [Lock 5] Membro do operador (FOR SHARE — sem tocar no alvo ainda)
  perform 1
  from app_private.members m
  where m.church_id = p_church_id
    and m.id = v_caller_member_id
    and m.status = 'active'
  for share;

  if not found then
    raise exception '%', c_auth_err using errcode = '42501';
  end if;

  -- [Lock 6] Conta Auth do operador (FOR SHARE)
  perform 1
  from auth.users u
  where u.id = v_user_id
    and u.email_confirmed_at is not null
    and u.deleted_at is null
    and not coalesce(u.is_anonymous, false)
    and (u.banned_until is null or u.banned_until <= clock_timestamp())
  for share;

  if not found then
    raise exception '%', c_auth_err using errcode = '42501';
  end if;

  -- Idempotência após decisão definitiva de autorização vigente
  v_params_hash := pg_catalog.sha256(convert_to(jsonb_build_object(
    'action', c_action,
    'church_id', p_church_id,
    'member_id', p_member_id
  )::text, 'UTF8'));

  select cr.command_id, cr.action, cr.church_id, cr.result_entity_id, cr.result_payload, cr.created_at, cr.params_hash
  into v_existing_receipt
  from app_private.command_receipts cr
  where cr.user_id = v_user_id
    and cr.command_id = p_command_id;

  if v_existing_receipt.command_id is not null then
    if v_existing_receipt.action <> c_action
       or v_existing_receipt.church_id <> p_church_id
       or v_existing_receipt.params_hash <> v_params_hash then
      raise exception 'Comando já utilizado com outros parâmetros ou ação divergente.' using errcode = '23505';
    end if;

    return query
    select v_existing_receipt.command_id,
           v_existing_receipt.action,
           v_existing_receipt.church_id,
           v_existing_receipt.result_entity_id,
           v_existing_receipt.result_payload,
           v_existing_receipt.created_at;
    return;
  end if;

  -- [Lock 7] Membro alvo (somente após autorização e não-replay; NÃO exige liderança de equipe)
  select m.*
  into v_target_member
  from app_private.members m
  where m.church_id = p_church_id
    and m.id = p_member_id
    and m.status = 'active'
  for share;

  if v_target_member.id is null then
    raise exception 'Membro não encontrado ou inativo nesta igreja.' using errcode = 'P0020';
  end if;

  -- [Lock 8] Linha da lista de líderes de liturgia (depois de members, alinhado à SQL 015)
  v_now := clock_timestamp();

  select cll.*
  into v_existing_row
  from app_private.church_liturgy_leaders cll
  where cll.church_id = p_church_id
    and cll.member_id = p_member_id
  for update;

  if found then
    if v_existing_row.status = 'active' then
      raise exception 'Membro já está ativo na lista de líderes de liturgia desta igreja.' using errcode = 'P0020';
    end if;

    v_reactivated := true;
    update app_private.church_liturgy_leaders
    set status = 'active',
        added_by_user_id = v_user_id,
        updated_at = v_now
    where id = v_existing_row.id
    returning id into v_leader_row_id;
  else
    insert into app_private.church_liturgy_leaders (
      church_id,
      member_id,
      status,
      added_by_user_id,
      created_at,
      updated_at
    ) values (
      p_church_id,
      p_member_id,
      'active',
      v_user_id,
      v_now,
      v_now
    )
    returning id into v_leader_row_id;
  end if;

  v_payload := jsonb_build_object(
    'liturgy_leader_entry_id', v_leader_row_id,
    'member_id', p_member_id,
    'display_name', v_target_member.display_name,
    'status', 'active',
    'reactivated', v_reactivated
  );

  insert into app_private.audit_entries (
    church_id,
    action,
    actor_user_id,
    actor_source,
    maintenance_operator,
    target_type,
    target_id,
    details,
    occurred_at
  ) values (
    p_church_id,
    c_action,
    v_user_id,
    'application',
    null,
    'church_liturgy_leader',
    v_leader_row_id,
    v_payload,
    v_now
  );

  insert into app_private.command_receipts (
    church_id,
    user_id,
    command_id,
    action,
    params_hash,
    result_member_id,
    result_entity_id,
    result_payload,
    created_at
  ) values (
    p_church_id,
    v_user_id,
    p_command_id,
    c_action,
    v_params_hash,
    p_member_id,
    v_leader_row_id,
    v_payload,
    v_now
  );

  return query
  select p_command_id, c_action, p_church_id, v_leader_row_id, v_payload, v_now;
end;
$$;

alter function public.add_church_liturgy_leader(uuid, uuid, uuid) owner to postgres;
revoke all on function public.add_church_liturgy_leader(uuid, uuid, uuid) from public, anon, service_role;
grant execute on function public.add_church_liturgy_leader(uuid, uuid, uuid) to authenticated;

-- ----------------------------------------------------------------------------
-- 4. public.remove_church_liturgy_leader(p_church_id, p_command_id, p_member_id)
--    Exclusiva de administrador ativo (inclusive saída voluntária).
--    Recusa uniforme 42501 antes de tocar no alvo ou devolver recibo.
-- ----------------------------------------------------------------------------
create or replace function public.remove_church_liturgy_leader(
  p_church_id uuid,
  p_command_id uuid,
  p_member_id uuid
)
returns table (
  command_id uuid,
  action text,
  church_id uuid,
  result_entity_id uuid,
  result_payload jsonb,
  created_at timestamptz
)
language plpgsql
security definer
set search_path = ''
set statement_timeout = '5s'
as $$
declare
  v_user_id uuid;
  v_caller_member_id uuid;
  v_is_admin boolean;
  v_target_member app_private.members%rowtype;
  v_params_hash bytea;
  v_existing_receipt record;
  v_existing_row app_private.church_liturgy_leaders%rowtype;
  v_now timestamptz;
  v_payload jsonb;
  c_action constant text := 'remove_church_liturgy_leader';
  c_auth_err constant text := 'Acesso administrativo não autorizado nesta igreja.';
begin
  if current_setting('transaction_isolation') <> 'read committed' then
    raise exception 'Esta operação exige READ COMMITTED.' using errcode = '42501';
  end if;

  v_user_id := (select auth.uid());
  if v_user_id is null then
    raise exception 'Não autenticado.' using errcode = '28000';
  end if;

  if p_church_id is null or p_command_id is null or p_member_id is null then
    raise exception 'Parâmetros obrigatórios ausentes.' using errcode = '22004';
  end if;

  -- Pré-checagem sem locks: igreja inexistente, inativa ou não-admin -> mesma recusa 42501
  if not exists (
    select 1
    from app_private.church_access ca
    join app_private.churches c on c.id = ca.church_id
    join app_private.members m on m.church_id = ca.church_id and m.id = ca.member_id
    join auth.users u on u.id = ca.user_id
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
    raise exception '%', c_auth_err using errcode = '42501';
  end if;

  -- [Lock 1] Advisory lock de idempotência do comando
  perform pg_catalog.pg_advisory_xact_lock(hashtext(v_user_id::text), hashtext(p_command_id::text));

  -- [Lock 2] Gate de continuidade administrativa da igreja
  perform pg_catalog.pg_advisory_xact_lock(hashtext('church_admin_continuity'), hashtext(p_church_id::text));

  -- [Lock 3] Igreja ativa (FOR SHARE)
  perform 1
  from app_private.churches c
  where c.id = p_church_id
    and c.status = 'active'
  for share;

  if not found then
    raise exception '%', c_auth_err using errcode = '42501';
  end if;

  -- [Lock 4] Vínculo de acesso do operador (FOR SHARE)
  select ca.member_id, coalesce(ca.is_admin, false)
  into v_caller_member_id, v_is_admin
  from app_private.church_access ca
  where ca.church_id = p_church_id
    and ca.user_id = v_user_id
    and ca.status = 'active'
    and ca.onboarding_completed_at is not null
  for share;

  if v_caller_member_id is null or not v_is_admin then
    raise exception '%', c_auth_err using errcode = '42501';
  end if;

  -- [Lock 5] Membro do operador (FOR SHARE)
  perform 1
  from app_private.members m
  where m.church_id = p_church_id
    and m.id = v_caller_member_id
    and m.status = 'active'
  for share;

  if not found then
    raise exception '%', c_auth_err using errcode = '42501';
  end if;

  -- [Lock 6] Conta Auth do operador (FOR SHARE)
  perform 1
  from auth.users u
  where u.id = v_user_id
    and u.email_confirmed_at is not null
    and u.deleted_at is null
    and not coalesce(u.is_anonymous, false)
    and (u.banned_until is null or u.banned_until <= clock_timestamp())
  for share;

  if not found then
    raise exception '%', c_auth_err using errcode = '42501';
  end if;

  -- Idempotência após decisão definitiva de autorização vigente
  v_params_hash := pg_catalog.sha256(convert_to(jsonb_build_object(
    'action', c_action,
    'church_id', p_church_id,
    'member_id', p_member_id
  )::text, 'UTF8'));

  select cr.command_id, cr.action, cr.church_id, cr.result_entity_id, cr.result_payload, cr.created_at, cr.params_hash
  into v_existing_receipt
  from app_private.command_receipts cr
  where cr.user_id = v_user_id
    and cr.command_id = p_command_id;

  if v_existing_receipt.command_id is not null then
    if v_existing_receipt.action <> c_action
       or v_existing_receipt.church_id <> p_church_id
       or v_existing_receipt.params_hash <> v_params_hash then
      raise exception 'Comando já utilizado com outros parâmetros ou ação divergente.' using errcode = '23505';
    end if;

    return query
    select v_existing_receipt.command_id,
           v_existing_receipt.action,
           v_existing_receipt.church_id,
           v_existing_receipt.result_entity_id,
           v_existing_receipt.result_payload,
           v_existing_receipt.created_at;
    return;
  end if;

  -- [Lock 7] Membro alvo (FOR SHARE — somente após autorização e não-replay)
  select m.*
  into v_target_member
  from app_private.members m
  where m.church_id = p_church_id
    and m.id = p_member_id
  for share;

  -- [Lock 8] Linha da lista de líderes de liturgia (FOR UPDATE — após members)
  select cll.*
  into v_existing_row
  from app_private.church_liturgy_leaders cll
  where cll.church_id = p_church_id
    and cll.member_id = p_member_id
  for update;

  if not found or v_existing_row.status <> 'active' then
    raise exception 'Membro não está ativo na lista de líderes de liturgia desta igreja.' using errcode = 'P0020';
  end if;

  v_now := clock_timestamp();

  update app_private.church_liturgy_leaders
  set status = 'inactive',
      updated_at = v_now
  where id = v_existing_row.id;

  v_payload := jsonb_build_object(
    'liturgy_leader_entry_id', v_existing_row.id,
    'member_id', p_member_id,
    'display_name', coalesce(v_target_member.display_name, ''),
    'previous_status', v_existing_row.status,
    'status', 'inactive'
  );

  insert into app_private.audit_entries (
    church_id,
    action,
    actor_user_id,
    actor_source,
    maintenance_operator,
    target_type,
    target_id,
    details,
    occurred_at
  ) values (
    p_church_id,
    c_action,
    v_user_id,
    'application',
    null,
    'church_liturgy_leader',
    v_existing_row.id,
    v_payload,
    v_now
  );

  insert into app_private.command_receipts (
    church_id,
    user_id,
    command_id,
    action,
    params_hash,
    result_member_id,
    result_entity_id,
    result_payload,
    created_at
  ) values (
    p_church_id,
    v_user_id,
    p_command_id,
    c_action,
    v_params_hash,
    p_member_id,
    v_existing_row.id,
    v_payload,
    v_now
  );

  return query
  select p_command_id, c_action, p_church_id, v_existing_row.id, v_payload, v_now;
end;
$$;

alter function public.remove_church_liturgy_leader(uuid, uuid, uuid) owner to postgres;
revoke all on function public.remove_church_liturgy_leader(uuid, uuid, uuid) from public, anon, service_role;
grant execute on function public.remove_church_liturgy_leader(uuid, uuid, uuid) to authenticated;

-- ----------------------------------------------------------------------------
-- 5. public.create_church_event_edition (Issue #150 CA4, CA5 + contrato confirmado)
--    Origem pré-030: docs/sql/023b_event_creation_security_hardening.sql
--    (incorporada pelo instalador docs/sql/025_atomic_event_planning_installer.sql).
--    - Somente admin ativo ou membro ativo da lista pode criar evento.
--    - Membro da lista pode indicar outro membro ativo da lista ao criar evento.
--    - Recusa uniforme 42501 antes de bloquear/ler membro alvo ou lista do alvo.
-- ----------------------------------------------------------------------------
create or replace function public.create_church_event_edition(
  p_church_id uuid,
  p_command_id uuid,
  p_title text,
  p_event_type text,
  p_planned_start_at timestamptz,
  p_planned_end_at timestamptz,
  p_liturgy_leader_member_id uuid default null,
  p_duration_policy text default 'warn'
)
returns table (
  command_id uuid,
  action text,
  church_id uuid,
  result_entity_id uuid,
  result_payload jsonb,
  created_at timestamptz
)
language plpgsql
security definer
set search_path = ''
set statement_timeout = '5s'
as $$
declare
  v_user_id                  uuid;
  v_caller_member_id         uuid;
  v_is_admin                 boolean;
  v_caller_is_liturgy_leader boolean := false;
  v_target_is_liturgy_leader boolean := false;
  v_timezone                 text;
  v_title_clean              text;
  v_type_clean               text;
  v_policy_clean             text;
  v_existing_receipt         app_private.event_planning_receipts%rowtype;
  v_event_id                 uuid;
  v_payload                  jsonb;
  v_created_at               timestamptz;
  v_params_canonical         jsonb;
  v_leader_member            app_private.members%rowtype;
  c_action constant          text := 'create_church_event_edition';
  c_auth_err constant        text := 'Acesso não autorizado nesta igreja.';
begin
  if current_setting('transaction_isolation') <> 'read committed' then
    raise exception 'Esta operação exige READ COMMITTED.' using errcode = '42501';
  end if;

  v_user_id := (select auth.uid());
  if v_user_id is null then
    raise exception 'Não autenticado.' using errcode = '28000';
  end if;

  if p_church_id is null or p_command_id is null or p_title is null
     or p_planned_start_at is null or p_planned_end_at is null then
    raise exception 'Parâmetros obrigatórios ausentes.' using errcode = '22004';
  end if;

  v_title_clean := btrim(normalize(p_title, NFC));
  if char_length(v_title_clean) < 1 or char_length(v_title_clean) > 200 then
    raise exception 'Título do evento deve ter entre 1 e 200 caracteres.' using errcode = '22000';
  end if;

  v_type_clean := btrim(normalize(coalesce(p_event_type, 'Culto'), NFC));
  if char_length(v_type_clean) < 1 then
    raise exception 'Tipo do evento não pode ser vazio.' using errcode = '22000';
  end if;

  v_policy_clean := lower(btrim(coalesce(p_duration_policy, 'warn')));
  if v_policy_clean not in ('warn', 'block') then
    raise exception 'Política de duração inválida. Opções: warn ou block.' using errcode = '22000';
  end if;

  if p_planned_end_at <= p_planned_start_at then
    raise exception 'Data/hora de término planejada deve ser posterior ao início.' using errcode = '22000';
  end if;

  -- Pré-checagem sem locks: igreja inexistente, inativa ou operador sem permissão -> mesma recusa 42501
  if not exists (
    select 1
    from app_private.church_access ca
    join app_private.churches c on c.id = ca.church_id
    join app_private.members m on m.church_id = ca.church_id and m.id = ca.member_id
    join auth.users u on u.id = ca.user_id
    where ca.church_id = p_church_id
      and ca.user_id = v_user_id
      and ca.status = 'active'
      and ca.onboarding_completed_at is not null
      and c.status = 'active'
      and m.status = 'active'
      and u.email_confirmed_at is not null
      and u.deleted_at is null
      and not coalesce(u.is_anonymous, false)
      and (u.banned_until is null or u.banned_until <= clock_timestamp())
      and (
        coalesce(ca.is_admin, false)
        or exists (
          select 1 from app_private.church_liturgy_leaders cll
          where cll.church_id = p_church_id
            and cll.member_id = ca.member_id
            and cll.status = 'active'
        )
      )
  ) then
    raise exception '%', c_auth_err using errcode = '42501';
  end if;

  v_params_canonical := jsonb_build_object(
    'title', v_title_clean,
    'event_type', v_type_clean,
    'planned_start_at', btrim(to_char(p_planned_start_at at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US"Z" BC')),
    'planned_end_at', btrim(to_char(p_planned_end_at at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US"Z" BC')),
    'liturgy_leader_member_id', p_liturgy_leader_member_id,
    'duration_policy', v_policy_clean
  );

  -- [Lock 1] Advisory lock de comando
  perform pg_catalog.pg_advisory_xact_lock(hashtext(v_user_id::text), hashtext(p_command_id::text));

  -- [Lock 2] Igreja ativa (FOR SHARE)
  select coalesce(c.timezone, 'America/Sao_Paulo') into v_timezone
  from app_private.churches c
  where c.id = p_church_id and c.status = 'active'
  for share;

  if not found then
    raise exception '%', c_auth_err using errcode = '42501';
  end if;

  -- [Lock 3] Vínculo de acesso do chamador (FOR SHARE)
  select ca.member_id, coalesce(ca.is_admin, false)
  into v_caller_member_id, v_is_admin
  from app_private.church_access ca
  where ca.church_id = p_church_id
    and ca.user_id = v_user_id
    and ca.status = 'active'
    and ca.onboarding_completed_at is not null
  for share;

  if v_caller_member_id is null then
    raise exception '%', c_auth_err using errcode = '42501';
  end if;

  -- [Lock 4] Membro do chamador (FOR SHARE — sem tocar no alvo ainda)
  perform 1
  from app_private.members m
  where m.church_id = p_church_id
    and m.id = v_caller_member_id
    and m.status = 'active'
  for share;

  if not found then
    raise exception '%', c_auth_err using errcode = '42501';
  end if;

  -- [Lock 5] Conta Auth do chamador (FOR SHARE)
  perform 1
  from auth.users u
  where u.id = v_user_id
    and u.email_confirmed_at is not null
    and u.deleted_at is null
    and not coalesce(u.is_anonymous, false)
    and (u.banned_until is null or u.banned_until <= clock_timestamp())
  for share;

  if not found then
    raise exception '%', c_auth_err using errcode = '42501';
  end if;

  -- [Lock 6] Verificação protegida da participação do chamador na lista de líderes de liturgia
  if not v_is_admin then
    perform 1
    from app_private.church_liturgy_leaders cll
    where cll.church_id = p_church_id
      and cll.member_id = v_caller_member_id
      and cll.status = 'active'
    for share;

    v_caller_is_liturgy_leader := found;
  end if;

  if not v_is_admin and not v_caller_is_liturgy_leader then
    raise exception '%', c_auth_err using errcode = '42501';
  end if;

  -- Idempotência após confirmação definitiva da autoridade vigente
  select r.* into v_existing_receipt
  from app_private.event_planning_receipts r
  where r.user_id = v_user_id and r.command_id = p_command_id;

  if found then
    if v_existing_receipt.church_id <> p_church_id
       or v_existing_receipt.action <> c_action
       or v_existing_receipt.params <> v_params_canonical then
      raise exception 'Comando já utilizado com outros parâmetros ou ação divergente.' using errcode = '23505';
    end if;
    return query select
      p_command_id,
      c_action,
      p_church_id,
      (v_existing_receipt.result->>'event_id')::uuid,
      v_existing_receipt.result,
      v_existing_receipt.created_at;
    return;
  end if;

  -- [Lock 7 & 8] Somente após decisão de autorização e não-replay: membro alvo -> lista do alvo
  if p_liturgy_leader_member_id is not null then
    select m.* into v_leader_member
    from app_private.members m
    where m.church_id = p_church_id
      and m.id = p_liturgy_leader_member_id
      and m.status = 'active'
    for share;

    if v_leader_member.id is null then
      raise exception 'Membro designado como líder da liturgia não existe ou está inativo.' using errcode = '23503';
    end if;

    perform 1
    from app_private.church_liturgy_leaders cll
    where cll.church_id = p_church_id
      and cll.member_id = p_liturgy_leader_member_id
      and cll.status = 'active'
    for share;

    v_target_is_liturgy_leader := found;

    if not v_target_is_liturgy_leader then
      raise exception 'Membro designado como líder da liturgia não está ativo na lista de líderes de liturgia desta igreja.' using errcode = '23503';
    end if;
  end if;

  v_event_id := gen_random_uuid();
  v_created_at := clock_timestamp();

  insert into app_private.events (
    id,
    church_id,
    title,
    event_type,
    timezone,
    status,
    planned_start_at,
    planned_end_at,
    liturgy_leader_member_id,
    duration_policy,
    program_status,
    program_version,
    created_at,
    updated_at
  ) values (
    v_event_id,
    p_church_id,
    v_title_clean,
    v_type_clean,
    v_timezone,
    'scheduled',
    p_planned_start_at,
    p_planned_end_at,
    p_liturgy_leader_member_id,
    v_policy_clean,
    'draft',
    1,
    v_created_at,
    v_created_at
  );

  v_payload := jsonb_build_object(
    'event_id', v_event_id,
    'title', v_title_clean,
    'timezone', v_timezone,
    'planned_start_at', p_planned_start_at,
    'planned_end_at', p_planned_end_at,
    'duration_policy', v_policy_clean,
    'program_status', 'draft',
    'status', 'scheduled'
  );

  insert into app_private.event_planning_receipts (
    user_id, command_id, church_id, action, params, result, created_at
  ) values (
    v_user_id, p_command_id, p_church_id, c_action, v_params_canonical, v_payload, v_created_at
  );

  insert into app_private.audit_entries (
    church_id, action, actor_user_id, actor_source, target_type, target_id, details
  ) values (
    p_church_id, c_action, v_user_id, 'application', 'events', v_event_id, v_payload
  );

  return query select
    p_command_id,
    c_action,
    p_church_id,
    v_event_id,
    v_payload,
    v_created_at;
end;
$$;

alter function public.create_church_event_edition(uuid, uuid, text, text, timestamptz, timestamptz, uuid, text) owner to postgres;
revoke all on function public.create_church_event_edition(uuid, uuid, text, text, timestamptz, timestamptz, uuid, text) from public, anon, service_role;
grant execute on function public.create_church_event_edition(uuid, uuid, text, text, timestamptz, timestamptz, uuid, text) to authenticated;

-- ----------------------------------------------------------------------------
-- 6. public.create_church_event (legada — alinhada às mesmas garantias)
-- ----------------------------------------------------------------------------
create or replace function public.create_church_event(
  p_church_id uuid,
  p_command_id uuid,
  p_title text,
  p_event_type text,
  p_planned_start_at timestamptz,
  p_planned_end_at timestamptz,
  p_liturgy_leader_member_id uuid default null
)
returns table (
  command_id uuid,
  action text,
  church_id uuid,
  result_entity_id uuid,
  result_payload jsonb,
  created_at timestamptz
)
language plpgsql
security definer
set search_path = ''
set statement_timeout = '5s'
as $$
declare
  v_user_id uuid;
  v_caller_member_id uuid;
  v_is_admin boolean;
  v_caller_is_liturgy_leader boolean := false;
  v_timezone text;
  v_title_clean text;
  v_type_clean text;
  v_params_hash bytea;
  v_existing_receipt record;
  v_event_id uuid;
  v_payload jsonb;
  v_created_at timestamptz;
  c_action constant text := 'create_church_event';
  c_auth_err constant text := 'Acesso não autorizado nesta igreja.';
begin
  if current_setting('transaction_isolation') <> 'read committed' then
    raise exception 'Esta operação exige READ COMMITTED.' using errcode = '42501';
  end if;

  v_user_id := (select auth.uid());
  if v_user_id is null then
    raise exception 'Não autenticado.' using errcode = '28000';
  end if;

  if p_church_id is null or p_command_id is null or p_title is null or p_planned_start_at is null or p_planned_end_at is null then
    raise exception 'Parâmetros obrigatórios ausentes.' using errcode = '22004';
  end if;

  v_title_clean := btrim(normalize(p_title, NFC));
  if char_length(v_title_clean) < 1 or char_length(v_title_clean) > 200 then
    raise exception 'Título do evento deve ter entre 1 e 200 caracteres.' using errcode = '22000';
  end if;

  v_type_clean := lower(btrim(coalesce(p_event_type, 'culto')));

  if p_planned_end_at <= p_planned_start_at then
    raise exception 'Data/hora de término planejada deve ser posterior ao início.' using errcode = '22000';
  end if;

  if not exists (
    select 1
    from app_private.church_access ca
    join app_private.churches c on c.id = ca.church_id
    join app_private.members m on m.church_id = ca.church_id and m.id = ca.member_id
    join auth.users u on u.id = ca.user_id
    where ca.church_id = p_church_id
      and ca.user_id = v_user_id
      and ca.status = 'active'
      and ca.onboarding_completed_at is not null
      and c.status = 'active'
      and m.status = 'active'
      and u.email_confirmed_at is not null
      and u.deleted_at is null
      and not coalesce(u.is_anonymous, false)
      and (u.banned_until is null or u.banned_until <= clock_timestamp())
      and (
        coalesce(ca.is_admin, false)
        or exists (
          select 1 from app_private.church_liturgy_leaders cll
          where cll.church_id = p_church_id
            and cll.member_id = ca.member_id
            and cll.status = 'active'
        )
      )
  ) then
    raise exception '%', c_auth_err using errcode = '42501';
  end if;

  perform pg_catalog.pg_advisory_xact_lock(hashtext(v_user_id::text), hashtext(p_command_id::text));

  select coalesce(c.timezone, 'America/Sao_Paulo')
  into v_timezone
  from app_private.churches as c
  where c.id = p_church_id and c.status = 'active'
  for share;

  if not found then
    raise exception '%', c_auth_err using errcode = '42501';
  end if;

  select ca.member_id, coalesce(ca.is_admin, false)
  into v_caller_member_id, v_is_admin
  from app_private.church_access ca
  where ca.user_id = v_user_id
    and ca.church_id = p_church_id
    and ca.status = 'active'
    and ca.onboarding_completed_at is not null
  for share;

  if v_caller_member_id is null then
    raise exception '%', c_auth_err using errcode = '42501';
  end if;

  perform 1
  from app_private.members m
  where m.church_id = p_church_id
    and m.id = v_caller_member_id
    and m.status = 'active'
  for share;

  if not found then
    raise exception '%', c_auth_err using errcode = '42501';
  end if;

  perform 1
  from auth.users u
  where u.id = v_user_id
    and u.email_confirmed_at is not null
    and u.deleted_at is null
    and not coalesce(u.is_anonymous, false)
    and (u.banned_until is null or u.banned_until <= clock_timestamp())
  for share;

  if not found then
    raise exception '%', c_auth_err using errcode = '42501';
  end if;

  if not v_is_admin then
    perform 1
    from app_private.church_liturgy_leaders cll
    where cll.church_id = p_church_id
      and cll.member_id = v_caller_member_id
      and cll.status = 'active'
    for share;

    v_caller_is_liturgy_leader := found;
  end if;

  if not v_is_admin and not v_caller_is_liturgy_leader then
    raise exception '%', c_auth_err using errcode = '42501';
  end if;

  v_params_hash := pg_catalog.sha256(convert_to(jsonb_build_object(
    'action', c_action,
    'church_id', p_church_id,
    'title', v_title_clean,
    'event_type', v_type_clean,
    'planned_start_at', to_jsonb(p_planned_start_at),
    'planned_end_at', to_jsonb(p_planned_end_at),
    'liturgy_leader_member_id', p_liturgy_leader_member_id
  )::text, 'UTF8'));

  select cr.command_id, cr.action, cr.church_id, cr.result_entity_id, cr.result_payload, cr.created_at, cr.params_hash
  into v_existing_receipt
  from app_private.command_receipts cr
  where cr.user_id = v_user_id
    and cr.command_id = p_command_id;

  if v_existing_receipt.command_id is not null then
    if v_existing_receipt.action <> c_action or v_existing_receipt.church_id <> p_church_id then
      raise exception 'Identificador de comando já utilizado para outra operação.' using errcode = 'P0020';
    end if;
    if v_existing_receipt.params_hash <> v_params_hash then
      raise exception 'Comando já executado com parâmetros divergentes.' using errcode = 'P0020';
    end if;
    return query
    select v_existing_receipt.command_id, v_existing_receipt.action, v_existing_receipt.church_id,
           v_existing_receipt.result_entity_id, v_existing_receipt.result_payload, v_existing_receipt.created_at;
    return;
  end if;

  -- Alvo acessado somente após autorização e não-replay
  if p_liturgy_leader_member_id is not null then
    perform 1 from app_private.members as m
    where m.church_id = p_church_id and m.id = p_liturgy_leader_member_id and m.status = 'active'
    for share;
    if not found then
      raise exception 'Líder de liturgia indicado não encontrado ou inativo nesta igreja.' using errcode = 'P0020';
    end if;

    perform 1 from app_private.church_liturgy_leaders as cll
    where cll.church_id = p_church_id and cll.member_id = p_liturgy_leader_member_id and cll.status = 'active'
    for share;
    if not found then
      raise exception 'Líder de liturgia indicado não está ativo na lista de líderes de liturgia desta igreja.' using errcode = 'P0020';
    end if;
  end if;

  insert into app_private.events as e (
    church_id, title, event_type, timezone, status,
    planned_start_at, planned_end_at, liturgy_leader_member_id
  ) values (
    p_church_id, v_title_clean, v_type_clean, v_timezone, 'scheduled',
    p_planned_start_at, p_planned_end_at, p_liturgy_leader_member_id
  )
  returning e.id, e.created_at into v_event_id, v_created_at;

  v_payload := jsonb_build_object(
    'event_id', v_event_id,
    'title', v_title_clean,
    'event_type', v_type_clean,
    'timezone', v_timezone,
    'status', 'scheduled',
    'planned_start_at', p_planned_start_at,
    'planned_end_at', p_planned_end_at,
    'liturgy_leader_member_id', p_liturgy_leader_member_id
  );

  insert into app_private.audit_entries (
    church_id, action, actor_user_id, actor_source, maintenance_operator,
    target_type, target_id, details, occurred_at
  ) values (
    p_church_id, c_action, v_user_id, 'application', null,
    'event', v_event_id, v_payload, v_created_at
  );

  insert into app_private.command_receipts (
    church_id, user_id, command_id, action, params_hash,
    result_member_id, result_entity_id, result_payload, created_at
  ) values (
    p_church_id, v_user_id, p_command_id, c_action, v_params_hash,
    null, v_event_id, v_payload, v_created_at
  );

  return query
  select p_command_id, c_action, p_church_id, v_event_id, v_payload, v_created_at;
end;
$$;

alter function public.create_church_event(uuid, uuid, text, text, timestamptz, timestamptz, uuid) owner to postgres;
revoke all on function public.create_church_event(uuid, uuid, text, text, timestamptz, timestamptz, uuid) from public, anon, service_role;
grant execute on function public.create_church_event(uuid, uuid, text, text, timestamptz, timestamptz, uuid) to authenticated;

-- ----------------------------------------------------------------------------
-- 7. public.assign_event_liturgy_leader (Issue #150 CA4 + correções Codex)
--    - Protege TODAS as linhas que sustentam a autoridade do operador (churches,
--      church_access, members, auth.users) com FOR SHARE ANTES de consultar
--      recibo, alvo ou evento (P0020 nunca vaza para não autorizado).
--    - Ordem de locks alinhada à SQL 015: members -> church_liturgy_leaders -> events.
-- ----------------------------------------------------------------------------
create or replace function public.assign_event_liturgy_leader(
  p_church_id uuid,
  p_command_id uuid,
  p_event_id uuid,
  p_new_liturgy_leader_member_id uuid,
  p_expected_version integer default null
)
returns table (
  command_id uuid,
  action text,
  church_id uuid,
  result_entity_id uuid,
  result_payload jsonb,
  created_at timestamptz
)
language plpgsql
security definer
set search_path = ''
set statement_timeout = '5s'
as $$
declare
  v_user_id uuid;
  v_caller_member_id uuid;
  v_is_admin boolean;
  v_event record;
  v_params_hash bytea;
  v_existing_receipt record;
  v_payload jsonb;
  v_created_at timestamptz;
  c_action constant text := 'assign_event_liturgy_leader';
  c_auth_err constant text := 'Acesso administrativo não autorizado nesta igreja.';
begin
  if current_setting('transaction_isolation') <> 'read committed' then
    raise exception 'Esta operação exige READ COMMITTED.' using errcode = '42501';
  end if;

  v_user_id := (select auth.uid());
  if v_user_id is null then
    raise exception 'Não autenticado.' using errcode = '28000';
  end if;

  if p_church_id is null or p_command_id is null or p_event_id is null or p_new_liturgy_leader_member_id is null then
    raise exception 'Parâmetros obrigatórios ausentes.' using errcode = '22004';
  end if;

  -- Pré-checagem sem locks: igreja inexistente, inativa ou não-admin -> recusa uniforme 42501
  if not exists (
    select 1
    from app_private.church_access ca
    join app_private.churches c on c.id = ca.church_id
    join app_private.members m on m.church_id = ca.church_id and m.id = ca.member_id
    join auth.users u on u.id = ca.user_id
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
    raise exception '%', c_auth_err using errcode = '42501';
  end if;

  -- [Lock 1] Advisory lock de idempotência do comando
  perform pg_catalog.pg_advisory_xact_lock(hashtext(v_user_id::text), hashtext(p_command_id::text));

  -- [Lock 2] Igreja ativa (FOR SHARE)
  perform 1
  from app_private.churches c
  where c.id = p_church_id
    and c.status = 'active'
  for share;

  if not found then
    raise exception '%', c_auth_err using errcode = '42501';
  end if;

  -- [Lock 3] Vínculo de acesso do operador (FOR SHARE)
  select ca.member_id, coalesce(ca.is_admin, false)
  into v_caller_member_id, v_is_admin
  from app_private.church_access ca
  where ca.church_id = p_church_id
    and ca.user_id = v_user_id
    and ca.status = 'active'
    and ca.onboarding_completed_at is not null
  for share;

  if v_caller_member_id is null or not v_is_admin then
    raise exception '%', c_auth_err using errcode = '42501';
  end if;

  -- [Lock 4] Membro do operador (FOR SHARE)
  perform 1
  from app_private.members m
  where m.church_id = p_church_id
    and m.id = v_caller_member_id
    and m.status = 'active'
  for share;

  if not found then
    raise exception '%', c_auth_err using errcode = '42501';
  end if;

  -- [Lock 5] Conta Auth do operador (FOR SHARE)
  perform 1
  from auth.users u
  where u.id = v_user_id
    and u.email_confirmed_at is not null
    and u.deleted_at is null
    and not coalesce(u.is_anonymous, false)
    and (u.banned_until is null or u.banned_until <= clock_timestamp())
  for share;

  if not found then
    raise exception '%', c_auth_err using errcode = '42501';
  end if;

  -- Idempotência: somente após todas as linhas que sustentam a autoridade estarem bloqueadas e confirmadas
  v_params_hash := pg_catalog.sha256(convert_to(jsonb_build_object(
    'action', c_action,
    'church_id', p_church_id,
    'event_id', p_event_id,
    'new_liturgy_leader_member_id', p_new_liturgy_leader_member_id,
    'expected_version', p_expected_version
  )::text, 'UTF8'));

  select cr.command_id, cr.action, cr.church_id, cr.result_entity_id, cr.result_payload, cr.created_at, cr.params_hash
  into v_existing_receipt
  from app_private.command_receipts cr
  where cr.user_id = v_user_id
    and cr.command_id = p_command_id;

  if v_existing_receipt.command_id is not null then
    if v_existing_receipt.action <> c_action or v_existing_receipt.church_id <> p_church_id then
      raise exception 'Identificador de comando já utilizado para outra operação.' using errcode = 'P0020';
    end if;
    if v_existing_receipt.params_hash <> v_params_hash then
      raise exception 'Comando já executado com parâmetros divergentes.' using errcode = 'P0020';
    end if;
    return query
    select v_existing_receipt.command_id, v_existing_receipt.action, v_existing_receipt.church_id,
           v_existing_receipt.result_entity_id, v_existing_receipt.result_payload, v_existing_receipt.created_at;
    return;
  end if;

  -- [Lock 6] Membro alvo (FOR SHARE — somente após decisão definitiva de autorização)
  perform 1 from app_private.members as m
  where m.church_id = p_church_id and m.id = p_new_liturgy_leader_member_id and m.status = 'active'
  for share;

  if not found then
    raise exception 'Novo líder de liturgia não encontrado ou inativo nesta igreja.' using errcode = 'P0020';
  end if;

  -- [Lock 7] Lista de líderes de liturgia (FOR SHARE — após members, antes de events)
  perform 1 from app_private.church_liturgy_leaders as cll
  where cll.church_id = p_church_id
    and cll.member_id = p_new_liturgy_leader_member_id
    and cll.status = 'active'
  for share;

  if not found then
    raise exception 'Novo líder de liturgia não está ativo na lista de líderes de liturgia desta igreja.' using errcode = 'P0020';
  end if;

  -- [Lock 8] Evento alvo (FOR UPDATE — último na hierarquia, alinhado à SQL 015)
  select e.id, e.liturgy_leader_member_id, e.version, e.status
  into v_event
  from app_private.events as e
  where e.church_id = p_church_id and e.id = p_event_id
  for update;

  if v_event.id is null then
    raise exception 'Evento não encontrado nesta igreja.' using errcode = 'P0020';
  end if;

  if v_event.status in ('completed', 'cancelled') then
    raise exception 'Não é possível alterar a liturgia de um evento finalizado ou cancelado.' using errcode = 'P0020';
  end if;

  if p_expected_version is not null and v_event.version <> p_expected_version then
    raise exception 'Versão esperada divergente da versão atual do evento.' using errcode = 'P0020';
  end if;

  update app_private.events as e
  set liturgy_leader_member_id = p_new_liturgy_leader_member_id,
      version = e.version + 1,
      updated_at = clock_timestamp()
  where e.church_id = p_church_id and e.id = p_event_id
  returning e.updated_at into v_created_at;

  v_payload := jsonb_build_object(
    'event_id', p_event_id,
    'previous_liturgy_leader_member_id', v_event.liturgy_leader_member_id,
    'new_liturgy_leader_member_id', p_new_liturgy_leader_member_id,
    'version', v_event.version + 1
  );

  insert into app_private.audit_entries (
    church_id, action, actor_user_id, actor_source, maintenance_operator,
    target_type, target_id, details, occurred_at
  ) values (
    p_church_id, c_action, v_user_id, 'application', null,
    'event', p_event_id, v_payload, v_created_at
  );

  insert into app_private.command_receipts (
    church_id, user_id, command_id, action, params_hash,
    result_member_id, result_entity_id, result_payload, created_at
  ) values (
    p_church_id, v_user_id, p_command_id, c_action, v_params_hash,
    null, p_event_id, v_payload, v_created_at
  );

  return query
  select p_command_id, c_action, p_church_id, p_event_id, v_payload, v_created_at;
end;
$$;

alter function public.assign_event_liturgy_leader(uuid, uuid, uuid, uuid, integer) owner to postgres;
revoke all on function public.assign_event_liturgy_leader(uuid, uuid, uuid, uuid, integer) from public, anon, service_role;
grant execute on function public.assign_event_liturgy_leader(uuid, uuid, uuid, uuid, integer) to authenticated;

-- ============================================================================
-- 030_verify_church_liturgy_leaders.sql
-- Verificação assertiva (allowlist + conjunto completo de constraints + universo SECURITY DEFINER)
-- Migration 030 (Issue #150)
--
-- DELIMITAÇÃO EXPLÍCITA DE ESCOPO COBERTO POR ESTE VERIFY:
--   Cobre 100% dos objetos criados, alterados ou diretamente dependentes da 030:
--     1. Tabela `app_private.church_liturgy_leaders`: dono `postgres`, zero policies, RLS +
--        FORCE RLS habilitados e `relacl` sob allowlist ESTRITA `('postgres')`
--        — confirmada no catálogo do laboratório (`escala_rehearsal_086c`), onde
--        `supabase_admin` é superuser (`rolsuper = t`) e NÃO possui grant direto
--        em `relacl` (`relacl` efetivo = `{postgres=arwdDxtm/postgres}`). Nenhuma
--        exceção não confirmada para `supabase_admin` é aceita silenciosamente.
--     2. Conjunto COMPLETO de constraints (contagem exata + `pg_get_constraintdef`)
--        nas 2 tabelas do escopo da 030:
--        - `app_private.church_liturgy_leaders`: 6/6 constraints;
--        - `app_private.events`: 11/11 constraints (incluindo
--          `events_church_id_id_unique`).
--     3. Conjunto completo das 6 RPCs da 030 (`list_church_liturgy_leaders`,
--        `add_church_liturgy_leader`, `remove_church_liturgy_leader`,
--        `create_church_event_edition`, `create_church_event`,
--        `assign_event_liturgy_leader`): sobrecargas = 1, assinatura canônica,
--        dono `postgres`, `SECURITY DEFINER`, `search_path=""`,
--        `statement_timeout=5s` e `proacl` exato
--        `{postgres=X/postgres,authenticated=X/postgres}` (allowlist `postgres` +
--        `authenticated` EXECUTE sem GRANT OPTION).
--     4. Cobertura 100% do universo SECURITY DEFINER em `public` e
--        `app_private`: falha se existir qualquer função SECURITY DEFINER
--        com `proacl` NULL ou com `EXECUTE` concedido a `PUBLIC`
--        (`grantee = 0`).
--     5. Privilégios de tabela em `app_private` para `authenticated`, `anon`,
--        `public` e `service_role` (incluindo `MAINTAIN`). Os schemas expostos
--        na API são conferidos manualmente no painel, fora deste verify
--        (ver `docs/sql/DEPLOY_PROCEDURE_030.md`).
--   Fora do escopo deste verify: tabelas e RPCs de outros módulos (cobertos pelos
--   respectivos scripts de verify do baseline e pelo preflight de catálogo #58).
-- ============================================================================

do $$
declare
  v_oid oid;
  v_owner text;
  v_secdef boolean;
  v_config text[];
  v_proacl aclitem[];
  v_relrowsec boolean;
  v_relforcerowsec boolean;
  v_policy_count integer;
  v_relowner_oid oid;
  v_relacl aclitem[];
  v_effective_relacl aclitem[];
  v_fn_name text;
  v_fn_sig text;
  v_overload_count integer;
  v_unexpected_grants text;
  v_actual_def text;
  v_actual_count integer;
  v_con record;
  v_tbl_count record;
  v_inventory_count integer := 0;
  v_uncovered_writers text;
  v_scope_regex constant text :=
    '(insert[[:space:]]+into|update[[:space:]]+(only[[:space:]]+)?|delete[[:space:]]+from)[[:space:]]*(app_private\.)?(members|access_invitations|church_access|churches|audit_entries|command_receipts|events|event_planning_receipts|church_liturgy_leaders|member_permission_receipts|event_items|assignments|teams|team_memberships|team_roles|member_qualifications|access_requests|event_types|standard_activities|service_templates|service_template_activities|service_template_parallel_services|event_type_activity_receipts|service_template_receipts)\y';
  v_expected_names text[] := array[
    'list_church_liturgy_leaders',
    'add_church_liturgy_leader',
    'remove_church_liturgy_leader',
    'create_church_event_edition',
    'create_church_event',
    'assign_event_liturgy_leader'
  ];
  v_expected_sigs text[] := array[
    'public.list_church_liturgy_leaders(uuid)',
    'public.add_church_liturgy_leader(uuid,uuid,uuid)',
    'public.remove_church_liturgy_leader(uuid,uuid,uuid)',
    'public.create_church_event_edition(uuid,uuid,text,text,timestamp with time zone,timestamp with time zone,uuid,text)',
    'public.create_church_event(uuid,uuid,text,text,timestamp with time zone,timestamp with time zone,uuid)',
    'public.assign_event_liturgy_leader(uuid,uuid,uuid,uuid,integer)'
  ];
begin
  -- 1. Tabela app_private.church_liturgy_leaders: existência, dono, RLS, FORCE RLS e relacl allowlist ESTRITA ('postgres')
  select c.relowner, c.relrowsecurity, c.relforcerowsecurity, c.relacl
  into v_relowner_oid, v_relrowsec, v_relforcerowsec, v_relacl
  from pg_class c
  join pg_namespace n on n.oid = c.relnamespace
  where n.nspname = 'app_private'
    and c.relname = 'church_liturgy_leaders'
    and c.relkind = 'r';

  if not found then
    raise exception 'VERIFY 030 FALHOU: tabela app_private.church_liturgy_leaders não existe.';
  end if;

  if pg_get_userbyid(v_relowner_oid) <> 'postgres' then
    raise exception 'VERIFY 030 FALHOU: dono da tabela church_liturgy_leaders deve ser postgres, obtido %.', pg_get_userbyid(v_relowner_oid);
  end if;

  if not coalesce(v_relrowsec, false) or not coalesce(v_relforcerowsec, false) then
    raise exception 'VERIFY 030 FALHOU: RLS e FORCE RLS são obrigatórios em app_private.church_liturgy_leaders.';
  end if;

  -- Zero policies: a 030 não cria policy alguma. Com FORCE RLS, uma policy presente
  -- mudaria o comportamento de acesso sem que nenhuma outra checagem acusasse.
  select count(*)
  into v_policy_count
  from pg_policy pol
  where pol.polrelid = 'app_private.church_liturgy_leaders'::regclass;

  if v_policy_count <> 0 then
    raise exception 'VERIFY 030 FALHOU: app_private.church_liturgy_leaders deve ter zero policies, obtido %.', v_policy_count;
  end if;

  -- Verifica pg_class.relacl por allowlist estrita (somente postgres; sem exceção não confirmada para supabase_admin)
  if v_relacl is null then
    raise exception 'VERIFY 030 FALHOU: relacl NULL em app_private.church_liturgy_leaders (exige REVOKE explícito).';
  end if;

  v_effective_relacl := coalesce(v_relacl, pg_catalog.acldefault('r', v_relowner_oid));

  select string_agg(
    case when a.grantee = 0 then 'PUBLIC' else a.grantee::regrole::text end
    || ':' || a.privilege_type,
    ', '
  )
  into v_unexpected_grants
  from aclexplode(v_effective_relacl) a
  where a.grantee = 0
     or a.grantee::regrole::text <> 'postgres';

  if v_unexpected_grants is not null then
    raise exception 'VERIFY 030 FALHOU: grants fora da allowlist estrita (somente postgres) em app_private.church_liturgy_leaders (relacl): %', v_unexpected_grants;
  end if;

  -- 2. Contagem total de constraints por tabela (100% de cobertura sem constraints extras não auditadas)
  for v_tbl_count in
    select * from (values
      ('app_private.church_liturgy_leaders', 6),
      ('app_private.events', 11)
    ) as tc(tbl_name, expected_total)
  loop
    select count(*) into v_actual_count
    from pg_constraint
    where conrelid = v_tbl_count.tbl_name::regclass;

    if v_actual_count <> v_tbl_count.expected_total then
      raise exception 'VERIFY 030 FALHOU: contagem de constraints divergente em % (esperado=%, obtido=%).',
        v_tbl_count.tbl_name, v_tbl_count.expected_total, v_actual_count;
    end if;
  end loop;

  -- 3. Definições exatas de TODAS as 17 constraints (6 church_liturgy_leaders + 11 events)
  for v_con in
    select *
    from (values
      -- app_private.church_liturgy_leaders (6/6)
      ('app_private.church_liturgy_leaders', 'church_liturgy_leaders_pkey', 'p',
       'PRIMARY KEY (id)'),
      ('app_private.church_liturgy_leaders', 'church_liturgy_leaders_church_id_fkey', 'f',
       'FOREIGN KEY (church_id) REFERENCES app_private.churches(id) ON DELETE RESTRICT'),
      ('app_private.church_liturgy_leaders', 'church_liturgy_leaders_added_by_user_id_fkey', 'f',
       'FOREIGN KEY (added_by_user_id) REFERENCES auth.users(id) ON DELETE RESTRICT'),
      ('app_private.church_liturgy_leaders', 'church_liturgy_leaders_church_member_fkey', 'f',
       'FOREIGN KEY (church_id, member_id) REFERENCES app_private.members(church_id, id) ON DELETE RESTRICT'),
      ('app_private.church_liturgy_leaders', 'church_liturgy_leaders_church_member_unique', 'u',
       'UNIQUE (church_id, member_id)'),
      ('app_private.church_liturgy_leaders', 'church_liturgy_leaders_status_check', 'c',
       'CHECK ((status = ANY (ARRAY[''active''::text, ''inactive''::text])))'),
      -- app_private.events (11/11)
      ('app_private.events', 'events_pkey', 'p',
       'PRIMARY KEY (id)'),
      ('app_private.events', 'events_church_id_id_unique', 'u',
       'UNIQUE (church_id, id)'),
      ('app_private.events', 'events_church_id_fkey', 'f',
       'FOREIGN KEY (church_id) REFERENCES app_private.churches(id) ON DELETE RESTRICT'),
      ('app_private.events', 'events_church_liturgy_fkey', 'f',
       'FOREIGN KEY (church_id, liturgy_leader_member_id) REFERENCES app_private.members(church_id, id) ON DELETE RESTRICT'),
      ('app_private.events', 'events_published_by_member_id_fkey', 'f',
       'FOREIGN KEY (published_by_member_id) REFERENCES app_private.members(id) ON DELETE SET NULL'),
      ('app_private.events', 'events_dates_order', 'c',
       'CHECK ((planned_end_at > planned_start_at))'),
      ('app_private.events', 'events_duration_policy_check', 'c',
       'CHECK ((duration_policy = ANY (ARRAY[''warn''::text, ''block''::text])))'),
      ('app_private.events', 'events_program_status_check', 'c',
       'CHECK ((program_status = ANY (ARRAY[''draft''::text, ''published''::text])))'),
      ('app_private.events', 'events_status_check', 'c',
       'CHECK ((status = ANY (ARRAY[''scheduled''::text, ''in_progress''::text, ''completed''::text, ''cancelled''::text])))'),
      ('app_private.events', 'events_timezone_clean', 'c',
       'CHECK (((timezone = btrim(timezone)) AND ((char_length(timezone) >= 1) AND (char_length(timezone) <= 80))))'),
      ('app_private.events', 'events_title_clean', 'c',
       'CHECK (((title = btrim(title)) AND ((char_length(title) >= 1) AND (char_length(title) <= 200))))')
    ) as t(tbl_name, con_name, con_type, expected_def)
  loop
    select pg_get_constraintdef(c.oid)
    into v_actual_def
    from pg_constraint c
    where c.conrelid = v_con.tbl_name::regclass
      and c.conname = v_con.con_name
      and c.contype = v_con.con_type
      and c.convalidated = true;

    if v_actual_def is null then
      raise exception 'VERIFY 030 FALHOU: constraint %.% (tipo %) ausente ou não validada.',
        v_con.tbl_name, v_con.con_name, v_con.con_type;
    end if;

    if v_actual_def <> v_con.expected_def then
      raise exception 'VERIFY 030 FALHOU: definição divergente em %.%. Esperado=[%] Obtido=[%].',
        v_con.tbl_name, v_con.con_name, v_con.expected_def, v_actual_def;
    end if;
  end loop;

  -- 4. Guarda contra sobrecargas inesperadas (exatamente 1 assinatura por nome em public)
  foreach v_fn_name in array v_expected_names loop
    select count(*)
    into v_overload_count
    from pg_proc p
    join pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'public'
      and p.proname = v_fn_name;

    if v_overload_count <> 1 then
      raise exception 'VERIFY 030 FALHOU: quantidade de sobrecargas inesperada para public.% (esperado=1, obtido=%).', v_fn_name, v_overload_count;
    end if;
  end loop;

  -- 5. Assinaturas, dono, SECURITY DEFINER, config e allowlist estrita em proacl de todas as 6 RPCs
  foreach v_fn_sig in array v_expected_sigs loop
    begin
      v_oid := v_fn_sig::regprocedure;
    exception when others then
      raise exception 'VERIFY 030 FALHOU: função com assinatura canônica % não encontrada.', v_fn_sig;
    end;

    select pg_get_userbyid(p.proowner), p.prosecdef, p.proconfig, p.proacl
    into v_owner, v_secdef, v_config, v_proacl
    from pg_proc p
    where p.oid = v_oid;

    if v_owner <> 'postgres' then
      raise exception 'VERIFY 030 FALHOU: dono de % deve ser postgres, obtido %.', v_fn_sig, v_owner;
    end if;

    if not coalesce(v_secdef, false) then
      raise exception 'VERIFY 030 FALHOU: % deve ser SECURITY DEFINER.', v_fn_sig;
    end if;

    if not exists (
      select 1
      from unnest(coalesce(v_config, array[]::text[])) as cfg
      where cfg in ('search_path=""', 'search_path=')
    ) then
      raise exception 'VERIFY 030 FALHOU: % sem SET search_path = '''' (config=%).', v_fn_sig, v_config;
    end if;

    if not ('statement_timeout=5s' = any(coalesce(v_config, array[]::text[]))) then
      raise exception 'VERIFY 030 FALHOU: % sem SET statement_timeout = ''5s'' (config=%).', v_fn_sig, v_config;
    end if;

    if v_proacl is null then
      raise exception 'VERIFY 030 FALHOU: proacl NULL em % (concede EXECUTE implícito a PUBLIC).', v_fn_sig;
    end if;

    -- Allowlist estrita comparada com ACL aprovada do ambiente: {postgres=X/postgres,authenticated=X/postgres}
    select string_agg(
      case when a.grantee = 0 then 'PUBLIC' else a.grantee::regrole::text end
      || ':' || a.privilege_type
      || case when a.is_grantable then '(GRANTABLE)' else '' end,
      ', '
    )
    into v_unexpected_grants
    from aclexplode(v_proacl) a
    where a.grantee = 0
       or a.grantee::regrole::text not in ('postgres', 'authenticated')
       or (a.grantee::regrole::text = 'authenticated' and (a.privilege_type <> 'EXECUTE' or a.is_grantable));

    if v_unexpected_grants is not null then
      raise exception 'VERIFY 030 FALHOU: grants fora da allowlist aprovada em %: %', v_fn_sig, v_unexpected_grants;
    end if;

    if not has_function_privilege('authenticated', v_oid, 'EXECUTE') then
      raise exception 'VERIFY 030 FALHOU: % não possui EXECUTE concedido a authenticated.', v_fn_sig;
    end if;
  end loop;

  -- 6. Cobertura 100% do universo SECURITY DEFINER (exaustiva, sem filtro textual):
  --    Garante que nenhuma função SECURITY DEFINER em public ou app_private possui
  --    proacl NULL ou EXECUTE concedido a PUBLIC (grantee = 0).
  select
    count(*),
    string_agg(n.nspname || '.' || p.proname || '(' || pg_get_function_identity_arguments(p.oid) || ')', ', ' order by 1)
      filter (where p.proacl is null or exists (select 1 from aclexplode(p.proacl) a where a.grantee = 0))
  into v_inventory_count, v_uncovered_writers
  from pg_proc p
  join pg_namespace n on n.oid = p.pronamespace
  where n.nspname in ('public', 'app_private')
    and p.prosecdef = true;

  if v_uncovered_writers is not null then
    raise exception 'VERIFY 030 FALHOU: função(ões) SECURITY DEFINER com proacl NULL ou EXECUTE para PUBLIC: %', v_uncovered_writers;
  end if;

  if v_inventory_count = 0 then
    raise exception 'VERIFY 030 FALHOU: universo SECURITY DEFINER retornou 0 funções.';
  end if;

  -- 7. Bloco 4.1 & 4.2: MAINTAIN e privilégios de tabela em app_private (incluindo service_role). Schemas expostos são conferidos manualmente no painel (DEPLOY_PROCEDURE_030.md).
  declare
    v_rel_priv_leaks text;
  begin
    select string_agg(n.nspname || '.' || c.relname, ', ' order by 1)
      into v_rel_priv_leaks
    from pg_class c
    join pg_namespace n on n.oid = c.relnamespace
    where n.nspname = 'app_private'
      and c.relkind in ('r', 'p', 'v', 'm', 'f')
      and (
        has_table_privilege('authenticated', c.oid, 'SELECT, INSERT, UPDATE, DELETE, TRUNCATE, REFERENCES, TRIGGER, MAINTAIN')
        or has_table_privilege('anon', c.oid, 'SELECT, INSERT, UPDATE, DELETE, TRUNCATE, REFERENCES, TRIGGER, MAINTAIN')
        or has_table_privilege('public', c.oid, 'SELECT, INSERT, UPDATE, DELETE, TRUNCATE, REFERENCES, TRIGGER, MAINTAIN')
        or has_table_privilege('service_role', c.oid, 'SELECT, INSERT, UPDATE, DELETE, TRUNCATE, REFERENCES, TRIGGER, MAINTAIN')
      );

    if v_rel_priv_leaks is not null then
      raise exception 'VERIFY 030 FALHOU: privilégio indevido (incl. MAINTAIN) em relação(ões) de app_private: %', v_rel_priv_leaks;
    end if;
  end;

  raise notice 'VERIFY 030 (#150) APROVADO: 17/17 constraints conferidas por definição, RLS/FORCE RLS, zero policies, sobrecargas=1, dono, allowlist ACL estrita (postgres / authenticated), MAINTAIN e privilégios de tabela (incluindo service_role) e universo SECURITY DEFINER (% funções, 0 com PUBLIC/NULL) conferidos.', v_inventory_count;
end;
$$;

-- ============================================================================
-- 030_manifesto_teste.sql
-- Manifesto do estado homologado da 030 no ambiente de TESTE
-- (yshmtmjqwwsjrclhaqaf), lido em 2026-12-26 por consulta somente leitura do
-- catálogo, com search_path = public.
--
-- Uso: carregado dentro do ensaio transacional, antes da comparação. Cria a
-- tabela temporária _manifesto_030 com os pares (chave, valor) esperados e não
-- altera nenhum objeto permanente.
--
-- O search_path consta como chave do próprio manifesto porque
-- pg_get_constraintdef renderiza chaves estrangeiras de forma diferente
-- conforme o caminho de busca (ver docs/sql/concurrency/2026-12-13-diagnostico-preflight-026.txt).
-- ============================================================================

create temporary table _manifesto_030 (
  chave text primary key,
  valor text not null
) on commit drop;

insert into _manifesto_030 (chave, valor) values
  ('meta.search_path', 'public'),
  ('meta.server_version_major', '17'),
  ('rpc.add_church_liturgy_leader.args', 'p_church_id uuid, p_command_id uuid, p_member_id uuid'),
  ('rpc.add_church_liturgy_leader.config', 'search_path="",statement_timeout=5s'),
  ('rpc.add_church_liturgy_leader.dono', 'postgres'),
  ('rpc.add_church_liturgy_leader.md5', '61a107ae8b105c5ed58376fe428bfcf8'),
  ('rpc.add_church_liturgy_leader.proacl', 'postgres=X/postgres,authenticated=X/postgres'),
  ('rpc.add_church_liturgy_leader.secdef', 'true'),
  ('rpc.assign_event_liturgy_leader.args', 'p_church_id uuid, p_command_id uuid, p_event_id uuid, p_new_liturgy_leader_member_id uuid, p_expected_version integer'),
  ('rpc.assign_event_liturgy_leader.config', 'search_path="",statement_timeout=5s'),
  ('rpc.assign_event_liturgy_leader.dono', 'postgres'),
  ('rpc.assign_event_liturgy_leader.md5', '84eff43fab5463e95ad4426794237a8b'),
  ('rpc.assign_event_liturgy_leader.proacl', 'postgres=X/postgres,authenticated=X/postgres'),
  ('rpc.assign_event_liturgy_leader.secdef', 'true'),
  ('rpc.create_church_event.args', 'p_church_id uuid, p_command_id uuid, p_title text, p_event_type text, p_planned_start_at timestamp with time zone, p_planned_end_at timestamp with time zone, p_liturgy_leader_member_id uuid'),
  ('rpc.create_church_event.config', 'search_path="",statement_timeout=5s'),
  ('rpc.create_church_event.dono', 'postgres'),
  ('rpc.create_church_event.md5', '9f175180c38b1acb8dd581a96283b2af'),
  ('rpc.create_church_event.proacl', 'postgres=X/postgres,authenticated=X/postgres'),
  ('rpc.create_church_event.secdef', 'true'),
  ('rpc.create_church_event_edition.args', 'p_church_id uuid, p_command_id uuid, p_title text, p_event_type text, p_planned_start_at timestamp with time zone, p_planned_end_at timestamp with time zone, p_liturgy_leader_member_id uuid, p_duration_policy text'),
  ('rpc.create_church_event_edition.config', 'search_path="",statement_timeout=5s'),
  ('rpc.create_church_event_edition.dono', 'postgres'),
  ('rpc.create_church_event_edition.md5', '6d620723e90f5f3d7f6569cf1a096e3b'),
  ('rpc.create_church_event_edition.proacl', 'postgres=X/postgres,authenticated=X/postgres'),
  ('rpc.create_church_event_edition.secdef', 'true'),
  ('rpc.list_church_liturgy_leaders.args', 'p_church_id uuid'),
  ('rpc.list_church_liturgy_leaders.config', 'search_path="",statement_timeout=5s'),
  ('rpc.list_church_liturgy_leaders.dono', 'postgres'),
  ('rpc.list_church_liturgy_leaders.md5', '744907e8280a6b3d639c314dbcaf4e72'),
  ('rpc.list_church_liturgy_leaders.proacl', 'postgres=X/postgres,authenticated=X/postgres'),
  ('rpc.list_church_liturgy_leaders.secdef', 'true'),
  ('rpc.remove_church_liturgy_leader.args', 'p_church_id uuid, p_command_id uuid, p_member_id uuid'),
  ('rpc.remove_church_liturgy_leader.config', 'search_path="",statement_timeout=5s'),
  ('rpc.remove_church_liturgy_leader.dono', 'postgres'),
  ('rpc.remove_church_liturgy_leader.md5', '5de722a1fbc11869644a9b0415a85725'),
  ('rpc.remove_church_liturgy_leader.proacl', 'postgres=X/postgres,authenticated=X/postgres'),
  ('rpc.remove_church_liturgy_leader.secdef', 'true'),
  ('tabela.coluna.added_by_user_id', 'uuid|ordem=5|notnull=true|default=(none)'),
  ('tabela.coluna.church_id', 'uuid|ordem=2|notnull=true|default=(none)'),
  ('tabela.coluna.created_at', 'timestamp with time zone|ordem=6|notnull=true|default=clock_timestamp()'),
  ('tabela.coluna.id', 'uuid|ordem=1|notnull=true|default=gen_random_uuid()'),
  ('tabela.coluna.member_id', 'uuid|ordem=3|notnull=true|default=(none)'),
  ('tabela.coluna.status', 'text|ordem=4|notnull=true|default=''active''::text'),
  ('tabela.coluna.updated_at', 'timestamp with time zone|ordem=7|notnull=true|default=clock_timestamp()'),
  ('tabela.constraint.church_liturgy_leaders_added_by_user_id_fkey', 'FOREIGN KEY (added_by_user_id) REFERENCES auth.users(id) ON DELETE RESTRICT'),
  ('tabela.constraint.church_liturgy_leaders_church_id_fkey', 'FOREIGN KEY (church_id) REFERENCES app_private.churches(id) ON DELETE RESTRICT'),
  ('tabela.constraint.church_liturgy_leaders_church_member_fkey', 'FOREIGN KEY (church_id, member_id) REFERENCES app_private.members(church_id, id) ON DELETE RESTRICT'),
  ('tabela.constraint.church_liturgy_leaders_church_member_unique', 'UNIQUE (church_id, member_id)'),
  ('tabela.constraint.church_liturgy_leaders_pkey', 'PRIMARY KEY (id)'),
  ('tabela.constraint.church_liturgy_leaders_status_check', 'CHECK ((status = ANY (ARRAY[''active''::text, ''inactive''::text])))'),
  ('tabela.dono', 'postgres'),
  ('tabela.force_rls', 'true'),
  ('tabela.indice.church_liturgy_leaders_church_active_idx', 'CREATE INDEX church_liturgy_leaders_church_active_idx ON app_private.church_liturgy_leaders USING btree (church_id, member_id) WHERE (status = ''active''::text)'),
  ('tabela.indice.church_liturgy_leaders_church_member_unique', 'CREATE UNIQUE INDEX church_liturgy_leaders_church_member_unique ON app_private.church_liturgy_leaders USING btree (church_id, member_id)'),
  ('tabela.indice.church_liturgy_leaders_pkey', 'CREATE UNIQUE INDEX church_liturgy_leaders_pkey ON app_private.church_liturgy_leaders USING btree (id)'),
  ('tabela.policies.count', '0'),
  ('tabela.relacl', 'postgres=arwdDxtm/postgres'),
  ('tabela.rls', 'true');

-- ============================================================================
-- 030_comparacao_manifesto.sql
-- Compara o estado do alvo com o manifesto homologado do TESTE
-- (docs/sql/030_manifesto_teste.sql), que precisa ter sido carregado antes na
-- mesma transação.
--
-- Usado em dois momentos: dentro do ensaio transacional, antes do ROLLBACK, e
-- depois da aplicação, por docs/sql/030_comparacao_posaplicacao.sql. Não altera
-- nenhum objeto permanente: cria apenas a tabela temporária _observado_030.
--
-- O search_path é fixado em `public` porque o manifesto foi lido com esse
-- mesmo valor e pg_get_constraintdef depende dele.
-- ============================================================================

set local search_path = public;

create temporary table _observado_030 on commit drop as
with alvo_tabela as (
  select c.oid, c.relowner, c.relrowsecurity, c.relforcerowsecurity, c.relacl
  from pg_class c
  join pg_namespace n on n.oid = c.relnamespace
  where n.nspname = 'app_private' and c.relname = 'church_liturgy_leaders'
),
rpcs as (
  select p.oid, p.proname, p.proowner, p.prosecdef, p.proconfig, p.proacl
  from pg_proc p
  join pg_namespace n on n.oid = p.pronamespace
  where n.nspname = 'public'
    and p.proname in (
      'list_church_liturgy_leaders', 'add_church_liturgy_leader', 'remove_church_liturgy_leader',
      'create_church_event_edition', 'create_church_event', 'assign_event_liturgy_leader'
    )
)
select chave, valor from (
  select 'meta.search_path'::text as chave, current_setting('search_path')::text as valor
  union all
  select 'meta.server_version_major'::text, (current_setting('server_version_num')::int / 10000)::text
  union all
  select 'tabela.dono'::text, pg_get_userbyid(t.relowner)::text from alvo_tabela t
  union all
  select 'tabela.rls'::text, t.relrowsecurity::text from alvo_tabela t
  union all
  select 'tabela.force_rls'::text, t.relforcerowsecurity::text from alvo_tabela t
  union all
  select 'tabela.relacl'::text, coalesce(array_to_string(t.relacl::text[], ','), '(null)')::text from alvo_tabela t
  union all
  select 'tabela.policies.count'::text, (select count(*) from pg_policy pol where pol.polrelid = t.oid)::text from alvo_tabela t
  union all
  select ('tabela.coluna.' || a.attname)::text,
         (format_type(a.atttypid, a.atttypmod) || '|ordem=' || a.attnum::text
          || '|notnull=' || a.attnotnull::text
          || '|default=' || coalesce(pg_get_expr(d.adbin, d.adrelid), '(none)'))::text
  from pg_attribute a
  join alvo_tabela t on t.oid = a.attrelid
  left join pg_attrdef d on d.adrelid = a.attrelid and d.adnum = a.attnum
  where a.attnum > 0 and not a.attisdropped
  union all
  select ('tabela.constraint.' || con.conname)::text, pg_get_constraintdef(con.oid)::text
  from pg_constraint con join alvo_tabela t on t.oid = con.conrelid
  union all
  select ('tabela.indice.' || i.relname)::text, pg_get_indexdef(x.indexrelid)::text
  from pg_index x
  join pg_class i on i.oid = x.indexrelid
  join alvo_tabela t on t.oid = x.indrelid
  union all
  select ('rpc.' || r.proname || '.args')::text, pg_get_function_identity_arguments(r.oid)::text from rpcs r
  union all
  select ('rpc.' || r.proname || '.dono')::text, pg_get_userbyid(r.proowner)::text from rpcs r
  union all
  select ('rpc.' || r.proname || '.secdef')::text, r.prosecdef::text from rpcs r
  union all
  select ('rpc.' || r.proname || '.config')::text, coalesce(array_to_string(r.proconfig, ','), '(null)')::text from rpcs r
  union all
  select ('rpc.' || r.proname || '.proacl')::text, coalesce(array_to_string(r.proacl::text[], ','), '(null)')::text from rpcs r
  union all
  select ('rpc.' || r.proname || '.md5')::text,
         md5(btrim(regexp_replace(replace(pg_get_functiondef(r.oid), E'\r', ''), '[[:space:]]+', ' ', 'g')))::text
  from rpcs r
) s;

-- Relatório visível da comparação (alvo x manifesto do TESTE)
select
  coalesce(m.chave, o.chave) as chave,
  m.valor as esperado_teste,
  o.valor as obtido_alvo,
  case
    when m.chave is null then 'EXTRA NO ALVO'
    when o.chave is null then 'AUSENTE NO ALVO'
    when m.valor is distinct from o.valor then 'DIVERGENTE'
    else 'OK'
  end as situacao
from _manifesto_030 m
full join _observado_030 o on o.chave = m.chave
order by 4, 1;

do $$
declare
  v_diffs text;
  v_total integer;
begin
  select count(*) into v_total from _manifesto_030;
  if v_total <> 59 then
    raise exception 'COMPARACAO 030 FALHOU: manifesto do TESTE com % chaves (esperado=59).', v_total;
  end if;

  if exists (select 1 from _observado_030 where valor is null) then
    raise exception 'COMPARACAO 030 FALHOU: estado observado com chave de valor nulo.';
  end if;

  if (select count(*) from _observado_030) <> (select count(distinct chave) from _observado_030) then
    raise exception 'COMPARACAO 030 FALHOU: chaves duplicadas no estado observado.';
  end if;

  select string_agg(
    format('%s [esperado=%s | obtido=%s]',
           coalesce(m.chave, o.chave),
           coalesce(m.valor, '(ausente)'),
           coalesce(o.valor, '(ausente)')),
    E'\n  ' order by coalesce(m.chave, o.chave)
  )
  into v_diffs
  from _manifesto_030 m
  full join _observado_030 o on o.chave = m.chave
  where m.chave is null or o.chave is null or m.valor is distinct from o.valor;

  if v_diffs is not null then
    raise exception E'COMPARACAO 030 FALHOU: divergencias entre o alvo e o manifesto do TESTE:\n  %', v_diffs;
  end if;
end
$$;

select 'ENSAIO_030_VERIFY_E_HASHES_APROVADOS_ANTES_DO_ROLLBACK' as resultado;

rollback;
