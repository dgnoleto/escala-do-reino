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

begin;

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

commit;
