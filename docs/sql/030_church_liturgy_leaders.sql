-- ============================================================================
-- 030_church_liturgy_leaders.sql
-- Issue #150: Lista simples de líderes de liturgia da igreja e filtro de seletores
--
-- Ambiente alvo: teste (yshmtmjqwwsjrclhaqaf) — NÃO aplicar no piloto
-- (jvpctgqudvjealzileib) sem revisão independente do Codex e autorização expressa.
--
-- Escopo:
--   1. Cria tabela app_private.church_liturgy_leaders (RLS + FORCE RLS, sem acesso
--      direto a public/anon/authenticated).
--   2. Cria RPCs SECURITY DEFINER:
--      - public.list_church_liturgy_leaders(uuid)
--      - public.add_church_liturgy_leader(uuid, uuid, uuid)
--      - public.remove_church_liturgy_leader(uuid, uuid, uuid)
--   3. Atualiza RPCs SECURITY DEFINER de eventos para cumprir a regra da #150:
--      - public.create_church_event_edition: permite criação somente a admin ativo
--        ou membro ativo da lista app_private.church_liturgy_leaders; líder de
--        equipe fora da lista é recusado com 42501; quando p_liturgy_leader_member_id
--        é informado, exige membro ativo na lista app_private.church_liturgy_leaders.
--      - public.create_church_event: alinhada à mesma regra de criação e lista.
--      - public.assign_event_liturgy_leader: mantém exclusividade de admin (42501)
--        e exige que p_new_liturgy_leader_member_id esteja ativo na lista
--        app_private.church_liturgy_leaders.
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

alter table app_private.church_liturgy_leaders enable row level security;
alter table app_private.church_liturgy_leaders force row level security;

revoke all on table app_private.church_liturgy_leaders from public, anon, authenticated;

comment on table app_private.church_liturgy_leaders is
  'Lista simples de líderes de liturgia autorizados pela administração da igreja (Issue #150).';

-- ----------------------------------------------------------------------------
-- 2. public.list_church_liturgy_leaders(p_church_id uuid)
--    Leitura disponível a qualquer membro ativo e autenticado da igreja
--    (sem exposição de e-mails/PII; permite filtrar seletores e verificar
--    autoridade de criação de evento na tela).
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
--    Exclusiva de administrador ativo. Não exige que o membro seja líder de equipe.
--    Revalida autoridade antes de qualquer replay. Gera auditoria obrigatória.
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
  v_expected_member_ids uuid[];
  v_member_rec app_private.members%rowtype;
  v_caller_member app_private.members%rowtype;
  v_target_member app_private.members%rowtype;
  v_params_hash bytea;
  v_existing_receipt record;
  v_existing_row app_private.church_liturgy_leaders%rowtype;
  v_leader_row_id uuid;
  v_reactivated boolean := false;
  v_now timestamptz;
  v_payload jsonb;
  c_action constant text := 'add_church_liturgy_leader';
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

  -- [Lock 1] Advisory lock de idempotência por usuário/comando
  perform pg_catalog.pg_advisory_xact_lock(hashtext(v_user_id::text), hashtext(p_command_id::text));

  -- [Lock 2] Igreja ativa
  perform 1
  from app_private.churches c
  where c.id = p_church_id
    and c.status = 'active'
  for share;

  if not found then
    raise exception 'Igreja inativa ou inexistente.' using errcode = '42501';
  end if;

  -- [Lock 3] Vínculo de acesso do operador (estritamente administrador ativo)
  select ca.member_id, coalesce(ca.is_admin, false)
  into v_caller_member_id, v_is_admin
  from app_private.church_access ca
  where ca.church_id = p_church_id
    and ca.user_id = v_user_id
    and ca.status = 'active'
    and ca.onboarding_completed_at is not null
  for share;

  if v_caller_member_id is null or not v_is_admin then
    raise exception 'Apenas administradores ativos podem adicionar líderes de liturgia.' using errcode = '42501';
  end if;

  -- [Lock 4] Aquisição determinística em app_private.members (UUID ASC)
  v_expected_member_ids := array[v_caller_member_id];
  if p_member_id <> v_caller_member_id then
    v_expected_member_ids := array_append(v_expected_member_ids, p_member_id);
  end if;

  v_caller_member := null;
  v_target_member := null;

  for v_member_rec in
    select m.*
    from app_private.members m
    where m.church_id = p_church_id
      and m.id = any(v_expected_member_ids)
    order by m.id asc
    for share
  loop
    if v_member_rec.id = v_caller_member_id then
      v_caller_member := v_member_rec;
    end if;
    if v_member_rec.id = p_member_id then
      v_target_member := v_member_rec;
    end if;
  end loop;

  if v_caller_member.id is null or v_caller_member.status <> 'active' then
    raise exception 'Operador inativo ou inexistente nesta igreja.' using errcode = '42501';
  end if;

  -- [Lock 5] Conta Auth do operador
  perform 1
  from auth.users u
  where u.id = v_user_id
    and u.email_confirmed_at is not null
    and u.deleted_at is null
    and not coalesce(u.is_anonymous, false)
    and (u.banned_until is null or u.banned_until <= clock_timestamp())
  for share;

  if not found then
    raise exception 'Conta de usuário inativa, não confirmada ou suspensa.' using errcode = '42501';
  end if;

  -- Idempotência após plena confirmação da autoridade vigente do operador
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

  -- Validação do membro alvo (ativo na mesma igreja; NÃO exige liderança de equipe)
  if v_target_member.id is null or v_target_member.status <> 'active' then
    raise exception 'Membro não encontrado ou inativo nesta igreja.' using errcode = 'P0020';
  end if;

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
--    Exclusiva de administrador ativo (inclusive para saída voluntária de um líder).
--    Revalida autoridade antes de qualquer replay. Gera auditoria obrigatória.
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
  v_expected_member_ids uuid[];
  v_member_rec app_private.members%rowtype;
  v_caller_member app_private.members%rowtype;
  v_target_member app_private.members%rowtype;
  v_params_hash bytea;
  v_existing_receipt record;
  v_existing_row app_private.church_liturgy_leaders%rowtype;
  v_now timestamptz;
  v_payload jsonb;
  c_action constant text := 'remove_church_liturgy_leader';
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

  -- [Lock 1] Advisory lock de idempotência por usuário/comando
  perform pg_catalog.pg_advisory_xact_lock(hashtext(v_user_id::text), hashtext(p_command_id::text));

  -- [Lock 2] Igreja ativa
  perform 1
  from app_private.churches c
  where c.id = p_church_id
    and c.status = 'active'
  for share;

  if not found then
    raise exception 'Igreja inativa ou inexistente.' using errcode = '42501';
  end if;

  -- [Lock 3] Vínculo de acesso do operador (estritamente administrador ativo)
  select ca.member_id, coalesce(ca.is_admin, false)
  into v_caller_member_id, v_is_admin
  from app_private.church_access ca
  where ca.church_id = p_church_id
    and ca.user_id = v_user_id
    and ca.status = 'active'
    and ca.onboarding_completed_at is not null
  for share;

  if v_caller_member_id is null or not v_is_admin then
    raise exception 'Apenas administradores ativos podem remover líderes de liturgia.' using errcode = '42501';
  end if;

  -- [Lock 4] Aquisição determinística em app_private.members (UUID ASC)
  v_expected_member_ids := array[v_caller_member_id];
  if p_member_id <> v_caller_member_id then
    v_expected_member_ids := array_append(v_expected_member_ids, p_member_id);
  end if;

  v_caller_member := null;
  v_target_member := null;

  for v_member_rec in
    select m.*
    from app_private.members m
    where m.church_id = p_church_id
      and m.id = any(v_expected_member_ids)
    order by m.id asc
    for share
  loop
    if v_member_rec.id = v_caller_member_id then
      v_caller_member := v_member_rec;
    end if;
    if v_member_rec.id = p_member_id then
      v_target_member := v_member_rec;
    end if;
  end loop;

  if v_caller_member.id is null or v_caller_member.status <> 'active' then
    raise exception 'Operador inativo ou inexistente nesta igreja.' using errcode = '42501';
  end if;

  -- [Lock 5] Conta Auth do operador
  perform 1
  from auth.users u
  where u.id = v_user_id
    and u.email_confirmed_at is not null
    and u.deleted_at is null
    and not coalesce(u.is_anonymous, false)
    and (u.banned_until is null or u.banned_until <= clock_timestamp())
  for share;

  if not found then
    raise exception 'Conta de usuário inativa, não confirmada ou suspensa.' using errcode = '42501';
  end if;

  -- Idempotência após plena confirmação da autoridade vigente do operador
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
-- 5. Atualização de public.create_church_event_edition (Issue #150 CA4 e CA5)
--    - Quem cria evento: administrador ativo OU membro ativo em
--      app_private.church_liturgy_leaders. Líder de equipe fora da lista é recusado (42501).
--    - Quando p_liturgy_leader_member_id é informado, o membro alvo deve estar
--      ativo em app_private.members E ativo em app_private.church_liturgy_leaders.
--    - Autoridade do chamador validada ANTES da devolução de recibo no replay.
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
  v_is_replay                boolean := false;
  v_expected_member_ids      uuid[];
  v_member_record            app_private.members%rowtype;
  v_caller_member            app_private.members%rowtype;
  v_leader_member            app_private.members%rowtype;
  v_liturgy_record           app_private.church_liturgy_leaders%rowtype;
  c_action constant          text := 'create_church_event_edition';
begin
  -- 1. Delimitação estrita de isolamento transacional
  if current_setting('transaction_isolation') <> 'read committed' then
    raise exception 'Esta operação exige READ COMMITTED.' using errcode = '42501';
  end if;

  -- 2. Autenticação obrigatória
  v_user_id := (select auth.uid());
  if v_user_id is null then
    raise exception 'Não autenticado.' using errcode = '28000';
  end if;

  -- 3. Parâmetros obrigatórios e integridade sintática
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

  -- 4. Canonicalização de parâmetros
  v_params_canonical := jsonb_build_object(
    'title', v_title_clean,
    'event_type', v_type_clean,
    'planned_start_at', btrim(to_char(p_planned_start_at at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US"Z" BC')),
    'planned_end_at', btrim(to_char(p_planned_end_at at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US"Z" BC')),
    'liturgy_leader_member_id', p_liturgy_leader_member_id,
    'duration_policy', v_policy_clean
  );

  -- 5. [Lock 1] Advisory lock de comando
  perform pg_catalog.pg_advisory_xact_lock(hashtext(v_user_id::text), hashtext(p_command_id::text));

  -- 6. [Lock 2] Igreja ativa
  select coalesce(c.timezone, 'America/Sao_Paulo') into v_timezone
  from app_private.churches c
  where c.id = p_church_id and c.status = 'active'
  for share;

  if not found then
    raise exception 'Igreja inativa ou inexistente.' using errcode = '42501';
  end if;

  -- 7. [Lock 3] Vínculo de acesso do chamador
  select ca.member_id, coalesce(ca.is_admin, false)
  into v_caller_member_id, v_is_admin
  from app_private.church_access ca
  where ca.church_id = p_church_id
    and ca.user_id = v_user_id
    and ca.status = 'active'
    and ca.onboarding_completed_at is not null
  for share;

  if v_caller_member_id is null then
    raise exception 'Usuário sem vínculo de acesso ativo nesta igreja.' using errcode = '42501';
  end if;

  -- 8. [Lock 4] Aquisição determinística em app_private.members (UUID ASC)
  v_expected_member_ids := array[v_caller_member_id];
  if p_liturgy_leader_member_id is not null and p_liturgy_leader_member_id <> v_caller_member_id then
    v_expected_member_ids := array_append(v_expected_member_ids, p_liturgy_leader_member_id);
  end if;

  v_caller_member := null;
  v_leader_member := null;

  for v_member_record in
    select m.*
    from app_private.members m
    where m.church_id = p_church_id
      and m.id = any(v_expected_member_ids)
    order by m.id asc
    for share
  loop
    if v_member_record.id = v_caller_member_id then
      v_caller_member := v_member_record;
    end if;
    if p_liturgy_leader_member_id is not null and v_member_record.id = p_liturgy_leader_member_id then
      v_leader_member := v_member_record;
    end if;
  end loop;

  if v_caller_member.id is null or v_caller_member.status <> 'active' then
    raise exception 'Membro chamador inativo ou inexistente nesta igreja.' using errcode = '42501';
  end if;

  -- 9. [Lock 5] Conta Auth do chamador
  perform 1
  from auth.users u
  where u.id = v_user_id
    and u.email_confirmed_at is not null
    and u.deleted_at is null
    and not coalesce(u.is_anonymous, false)
    and (u.banned_until is null or u.banned_until <= clock_timestamp())
  for share;

  if not found then
    raise exception 'Conta de usuário inativa, não confirmada ou suspensa.' using errcode = '42501';
  end if;

  -- 10. [Lock 6] Lista de líderes de liturgia da igreja em ordem determinística (member_id ASC)
  for v_liturgy_record in
    select cll.*
    from app_private.church_liturgy_leaders cll
    where cll.church_id = p_church_id
      and cll.member_id = any(v_expected_member_ids)
      and cll.status = 'active'
    order by cll.member_id asc
    for share
  loop
    if v_liturgy_record.member_id = v_caller_member_id then
      v_caller_is_liturgy_leader := true;
    end if;
    if p_liturgy_leader_member_id is not null and v_liturgy_record.member_id = p_liturgy_leader_member_id then
      v_target_is_liturgy_leader := true;
    end if;
  end loop;

  -- Autoridade de criação (Issue #150 CA5): somente admin ativo ou membro ativo da lista de líderes de liturgia
  if not v_is_admin and not v_caller_is_liturgy_leader then
    raise exception 'Criação de evento restrita a administradores ou líderes de liturgia ativos desta igreja.' using errcode = '42501';
  end if;

  -- 11. Verificação de idempotência após revalidação completa da autoridade vigente
  select r.* into v_existing_receipt
  from app_private.event_planning_receipts r
  where r.user_id = v_user_id and r.command_id = p_command_id;

  if found then
    if v_existing_receipt.church_id <> p_church_id
       or v_existing_receipt.action <> c_action
       or v_existing_receipt.params <> v_params_canonical then
      raise exception 'Comando já utilizado com outros parâmetros ou ação divergente.' using errcode = '23505';
    end if;
    v_is_replay := true;
  end if;

  if v_is_replay then
    return query select
      p_command_id,
      c_action,
      p_church_id,
      (v_existing_receipt.result->>'event_id')::uuid,
      v_existing_receipt.result,
      v_existing_receipt.created_at;
    return;
  end if;

  -- 12. Validação do líder de liturgia indicado no evento (Issue #150 CA4)
  if p_liturgy_leader_member_id is not null then
    if v_leader_member.id is null or v_leader_member.status <> 'active' then
      raise exception 'Membro designado como líder da liturgia não existe ou está inativo.' using errcode = '23503';
    end if;
    if not v_target_is_liturgy_leader then
      raise exception 'Membro designado como líder da liturgia não está ativo na lista de líderes de liturgia desta igreja.' using errcode = '23503';
    end if;
  end if;

  -- 13. Escrita transacional atômica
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
-- 6. Alinhamento da RPC legada public.create_church_event (evita bypass da CA5)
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
  v_target_is_liturgy_leader boolean := false;
  v_timezone text;
  v_title_clean text;
  v_type_clean text;
  v_params_hash bytea;
  v_existing_receipt record;
  v_event_id uuid;
  v_payload jsonb;
  v_created_at timestamptz;
  v_expected_member_ids uuid[];
  v_member_record app_private.members%rowtype;
  v_caller_member app_private.members%rowtype;
  v_leader_member app_private.members%rowtype;
  v_liturgy_record app_private.church_liturgy_leaders%rowtype;
  c_action constant text := 'create_church_event';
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

  perform pg_catalog.pg_advisory_xact_lock(hashtext(v_user_id::text), hashtext(p_command_id::text));

  select c.timezone
  into v_timezone
  from app_private.churches as c
  where c.id = p_church_id and c.status = 'active'
  for share;

  if v_timezone is null then
    raise exception 'Igreja não encontrada, inativa ou sem fuso horário configurado.' using errcode = '42501';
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
    raise exception 'Acesso não autorizado nesta igreja.' using errcode = '42501';
  end if;

  v_expected_member_ids := array[v_caller_member_id];
  if p_liturgy_leader_member_id is not null and p_liturgy_leader_member_id <> v_caller_member_id then
    v_expected_member_ids := array_append(v_expected_member_ids, p_liturgy_leader_member_id);
  end if;

  v_caller_member := null;
  v_leader_member := null;

  for v_member_record in
    select m.*
    from app_private.members m
    where m.church_id = p_church_id
      and m.id = any(v_expected_member_ids)
    order by m.id asc
    for share
  loop
    if v_member_record.id = v_caller_member_id then
      v_caller_member := v_member_record;
    end if;
    if p_liturgy_leader_member_id is not null and v_member_record.id = p_liturgy_leader_member_id then
      v_leader_member := v_member_record;
    end if;
  end loop;

  if v_caller_member.id is null or v_caller_member.status <> 'active' then
    raise exception 'Acesso não autorizado nesta igreja.' using errcode = '42501';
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
    raise exception 'Conta de usuário inativa, não confirmada ou suspensa.' using errcode = '42501';
  end if;

  for v_liturgy_record in
    select cll.*
    from app_private.church_liturgy_leaders cll
    where cll.church_id = p_church_id
      and cll.member_id = any(v_expected_member_ids)
      and cll.status = 'active'
    order by cll.member_id asc
    for share
  loop
    if v_liturgy_record.member_id = v_caller_member_id then
      v_caller_is_liturgy_leader := true;
    end if;
    if p_liturgy_leader_member_id is not null and v_liturgy_record.member_id = p_liturgy_leader_member_id then
      v_target_is_liturgy_leader := true;
    end if;
  end loop;

  if not v_is_admin and not v_caller_is_liturgy_leader then
    raise exception 'Apenas administradores ou líderes de liturgia ativos podem criar eventos.' using errcode = '42501';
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

  if p_liturgy_leader_member_id is not null then
    if v_leader_member.id is null or v_leader_member.status <> 'active' then
      raise exception 'Líder de liturgia indicado não encontrado ou inativo nesta igreja.' using errcode = 'P0020';
    end if;
    if not v_target_is_liturgy_leader then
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
-- 7. Atualização de public.assign_event_liturgy_leader (Issue #150 CA4)
--    Mantém exclusividade de admin e exige que o membro designado esteja
--    ativo na lista app_private.church_liturgy_leaders.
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
begin
  v_user_id := (select auth.uid());
  if v_user_id is null then
    raise exception 'Não autenticado.' using errcode = '28000';
  end if;

  if p_church_id is null or p_command_id is null or p_event_id is null or p_new_liturgy_leader_member_id is null then
    raise exception 'Parâmetros obrigatórios ausentes.' using errcode = '22004';
  end if;

  perform pg_catalog.pg_advisory_xact_lock(hashtext(v_user_id::text), hashtext(p_command_id::text));

  select ca.member_id, ca.is_admin
  into v_caller_member_id, v_is_admin
  from app_private.church_access ca
  join auth.users u on u.id = ca.user_id
  join app_private.churches c on c.id = ca.church_id
  join app_private.members m on m.id = ca.member_id and m.church_id = ca.church_id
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

  if v_caller_member_id is null or not coalesce(v_is_admin, false) then
    raise exception 'Apenas administradores ativos podem designar a liderança da liturgia.' using errcode = '42501';
  end if;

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
    if not coalesce(v_is_admin, false) then
      raise exception 'Apenas administradores ativos podem designar a liderança da liturgia.' using errcode = '42501';
    end if;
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

  perform 1 from app_private.members as m
  where m.church_id = p_church_id and m.id = p_new_liturgy_leader_member_id and m.status = 'active'
  for share;

  if not found then
    raise exception 'Novo líder de liturgia não encontrado ou inativo nesta igreja.' using errcode = 'P0020';
  end if;

  -- Issue #150 CA4: novo líder de liturgia deve estar ativo na lista da igreja
  perform 1 from app_private.church_liturgy_leaders as cll
  where cll.church_id = p_church_id
    and cll.member_id = p_new_liturgy_leader_member_id
    and cll.status = 'active'
  for share;

  if not found then
    raise exception 'Novo líder de liturgia não está ativo na lista de líderes de liturgia desta igreja.' using errcode = 'P0020';
  end if;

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

  -- Revalidação da autoridade do operador após espera por locks
  select ca.member_id, ca.is_admin
  into v_caller_member_id, v_is_admin
  from app_private.church_access ca
  join auth.users u on u.id = ca.user_id
  join app_private.churches c on c.id = ca.church_id
  join app_private.members m on m.id = ca.member_id and m.church_id = ca.church_id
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

  if v_caller_member_id is null or not coalesce(v_is_admin, false) then
    raise exception 'Apenas administradores ativos podem designar a liderança da liturgia.' using errcode = '42501';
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
