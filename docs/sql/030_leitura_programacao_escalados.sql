-- 030: leitura da programação por escalados e líderes de equipe; lista de responsáveis para o dirigente.
-- Decisão do responsável (07/12/2026):
--   * Administrador e dirigente de liturgia do evento: leem toda a programação (regra existente).
--   * Escalado no evento (assignment ativo): lê a programação.
--   * Líder de equipe ativa de qualquer equipe da igreja: lê a programação, mesmo não escalado.
--   * Demais membros: não leem a programação.
--   * Dirigente de liturgia do evento e administrador: listam membros ativos para escolher o responsável
--     pela direção no altar. Demais usuários não recebem essa lista.
--
-- Revisão 2 (após parecer Rejeitado do Codex sobre 61bda1a, 07/12/2026):
--   * get_event_program: P0002 (evento inexistente) só para administrador. Para os demais, evento inexistente
--     e evento sem autorização recebem o mesmo 42501. Mudança de contrato em relação à SQL 026, registrada aqui.
--   * list_event_selectable_members: exige evento existente na igreja antes de listar. Sem evento válido ou sem
--     autorização, não devolve membros; o administrador recebe P0002 apenas quando o evento não existe.
--   * get_my_planning_read_access: inclui o dirigente de liturgia designado em algum evento da igreja.
--
-- Não altera: list_church_members_for_team (lista de nomes usada para compor equipes), tabelas ou dados.
-- Ensaiar no projeto de teste antes de qualquer aplicação. Não aplicar no piloto sem autorização expressa.

begin;

-- 1. get_event_program: mesma assinatura e retorno; autorização ampliada; sem vazamento de existência.
create or replace function public.get_event_program(p_church_id uuid, p_event_id uuid)
returns table(event jsonb, items jsonb)
language plpgsql
stable
security definer
set search_path to ''
set statement_timeout to '5s'
as $function$
declare
  v_user_id uuid;
  v_caller_member_id uuid;
  v_is_admin boolean;
  v_event app_private.events%rowtype;
  v_liturgy_leader_name text;
  v_is_team_leader boolean;
  v_is_scheduled boolean;
  v_event_json jsonb;
  v_items_json jsonb;
begin
  v_user_id := (select auth.uid());
  if v_user_id is null then
    raise exception 'Não autenticado.' using errcode = '28000';
  end if;

  if p_church_id is null or p_event_id is null then
    raise exception 'Parâmetros obrigatórios ausentes.' using errcode = '22004';
  end if;

  select ca.member_id, coalesce(ca.is_admin, false)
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

  if v_caller_member_id is null then
    raise exception 'Usuário sem vínculo ativo com a igreja.' using errcode = '42501';
  end if;

  select e.*
  into v_event
  from app_private.events e
  where e.church_id = p_church_id
    and e.id = p_event_id;

  -- Evento inexistente: só o administrador recebe P0002. Os demais recebem a mesma negativa de sem permissão,
  -- para não revelar a existência do evento.
  if v_event.id is null then
    if coalesce(v_is_admin, false) then
      raise exception 'Evento não encontrado.' using errcode = 'P0002';
    end if;
    raise exception 'Permissão insuficiente para visualizar a programação deste evento.' using errcode = '42501';
  end if;

  select m.display_name
  into v_liturgy_leader_name
  from app_private.members m
  where m.id = v_event.liturgy_leader_member_id
    and m.church_id = v_event.church_id;

  select exists (
    select 1 from app_private.teams t
    where t.church_id = p_church_id
      and t.leader_member_id = v_caller_member_id
      and t.status = 'active'
  ) into v_is_team_leader;

  select exists (
    select 1 from app_private.assignments a
    where a.church_id = p_church_id
      and a.event_id = p_event_id
      and a.member_id = v_caller_member_id
      and a.status = 'active'
  ) into v_is_scheduled;

  if not (
    coalesce(v_is_admin, false) = true
    or (
      v_event.liturgy_leader_member_id is not null
      and v_event.liturgy_leader_member_id = v_caller_member_id
    )
    or coalesce(v_is_team_leader, false)
    or coalesce(v_is_scheduled, false)
  ) then
    raise exception 'Permissão insuficiente para visualizar a programação deste evento.' using errcode = '42501';
  end if;

  v_event_json := jsonb_build_object(
    'id', v_event.id,
    'church_id', v_event.church_id,
    'title', v_event.title,
    'event_type', v_event.event_type,
    'timezone', v_event.timezone,
    'status', v_event.status,
    'planned_start_at', v_event.planned_start_at,
    'planned_end_at', v_event.planned_end_at,
    'actual_start_at', v_event.actual_start_at,
    'actual_end_at', v_event.actual_end_at,
    'liturgy_leader_member_id', v_event.liturgy_leader_member_id,
    'liturgy_leader_name', v_liturgy_leader_name,
    'version', v_event.version,
    'cancel_reason', v_event.cancel_reason,
    'duration_policy', v_event.duration_policy,
    'program_status', v_event.program_status,
    'program_version', v_event.program_version,
    'published_at', v_event.published_at,
    'published_by_member_id', v_event.published_by_member_id,
    'created_at', v_event.created_at,
    'updated_at', v_event.updated_at
  );

  select coalesce(
    jsonb_agg(
      jsonb_build_object(
        'id', ei.id,
        'church_id', ei.church_id,
        'event_id', ei.event_id,
        'title', ei.title,
        'item_nature', ei.item_nature,
        'sequence_order', ei.sequence_order,
        'planned_duration_seconds', ei.planned_duration_seconds,
        'prep_required_minutes', ei.prep_required_minutes,
        'status', ei.status,
        'designated_team_id', ei.designated_team_id,
        'designated_team_name', t.name,
        'nominal_leader_member_id', ei.nominal_leader_member_id,
        'nominal_leader_name', m.display_name,
        'actual_start_at', ei.actual_start_at,
        'actual_end_at', ei.actual_end_at,
        'cancel_reason', ei.cancel_reason,
        'created_at', ei.created_at,
        'updated_at', ei.updated_at
      )
      order by
        case when ei.item_nature = 'liturgical' then 1 else 2 end,
        ei.sequence_order asc,
        ei.created_at asc,
        ei.id asc
    ),
    '[]'::jsonb
  )
  into v_items_json
  from app_private.event_items ei
  left join app_private.teams t on t.id = ei.designated_team_id and t.church_id = ei.church_id
  left join app_private.members m on m.id = ei.nominal_leader_member_id and m.church_id = ei.church_id
  where ei.church_id = p_church_id
    and ei.event_id = p_event_id;

  return query select v_event_json, v_items_json;
end;
$function$;

-- 2. list_event_selectable_members: exige evento válido na igreja antes de listar membros.
create or replace function public.list_event_selectable_members(p_church_id uuid, p_event_id uuid)
returns table(member_id uuid, display_name text)
language plpgsql
stable
security definer
set search_path to ''
set statement_timeout to '5s'
as $function$
declare
  v_user_id uuid;
  v_caller_member_id uuid;
  v_is_admin boolean;
  v_event_found boolean;
  v_liturgy_leader_member_id uuid;
begin
  v_user_id := (select auth.uid());
  if v_user_id is null then
    raise exception 'Não autenticado.' using errcode = '28000';
  end if;

  if p_church_id is null or p_event_id is null then
    raise exception 'Parâmetros obrigatórios ausentes.' using errcode = '22004';
  end if;

  select ca.member_id, coalesce(ca.is_admin, false)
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

  if v_caller_member_id is null then
    raise exception 'Acesso não autorizado nesta igreja.' using errcode = '42501';
  end if;

  select true, e.liturgy_leader_member_id
  into v_event_found, v_liturgy_leader_member_id
  from app_private.events e
  where e.church_id = p_church_id and e.id = p_event_id;

  if not coalesce(v_event_found, false) then
    if coalesce(v_is_admin, false) then
      raise exception 'Evento não encontrado.' using errcode = 'P0002';
    end if;
    raise exception 'Apenas administrador ou dirigente de liturgia do evento pode listar responsáveis.' using errcode = '42501';
  end if;

  if not (
    coalesce(v_is_admin, false) = true
    or (v_liturgy_leader_member_id is not null and v_liturgy_leader_member_id = v_caller_member_id)
  ) then
    raise exception 'Apenas administrador ou dirigente de liturgia do evento pode listar responsáveis.' using errcode = '42501';
  end if;

  return query
  select m.id, m.display_name
  from app_private.members m
  where m.church_id = p_church_id
    and m.status = 'active'
  order by lower(m.display_name) asc, m.id asc;
end;
$function$;

revoke all on function public.list_event_selectable_members(uuid, uuid) from public, anon;
grant execute on function public.list_event_selectable_members(uuid, uuid) to authenticated;

-- 3. get_my_planning_read_access: indica se o usuário pode ler algum planejamento.
-- Inclui o dirigente de liturgia designado em algum evento da igreja.
create or replace function public.get_my_planning_read_access(p_church_id uuid)
returns boolean
language plpgsql
stable
security definer
set search_path to ''
set statement_timeout to '5s'
as $function$
declare
  v_user_id uuid;
  v_caller_member_id uuid;
  v_is_admin boolean;
begin
  v_user_id := (select auth.uid());
  if v_user_id is null then
    raise exception 'Não autenticado.' using errcode = '28000';
  end if;

  if p_church_id is null then
    raise exception 'Parâmetros obrigatórios ausentes.' using errcode = '22004';
  end if;

  select ca.member_id, coalesce(ca.is_admin, false)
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

  if v_caller_member_id is null then
    return false;
  end if;

  return coalesce(v_is_admin, false)
    or exists (
      select 1 from app_private.teams t
      where t.church_id = p_church_id and t.leader_member_id = v_caller_member_id and t.status = 'active'
    )
    or exists (
      select 1 from app_private.assignments a
      where a.church_id = p_church_id and a.member_id = v_caller_member_id and a.status = 'active'
    )
    or exists (
      select 1 from app_private.events e
      where e.church_id = p_church_id and e.liturgy_leader_member_id = v_caller_member_id
    );
end;
$function$;

revoke all on function public.get_my_planning_read_access(uuid) from public, anon;
grant execute on function public.get_my_planning_read_access(uuid) to authenticated;

commit;
