-- Versões de 80a159c de 4 funções do 021 (reconstituição do estado do piloto para o ensaio)
begin;
create or replace function app_private.is_event_type_used(p_church_id uuid, p_type_id uuid, p_type_name text)
returns boolean
language plpgsql stable security definer set search_path = '' set statement_timeout = '5s'
as $function$
declare
  v_used boolean := false;
begin
  if to_regclass('app_private.events') is not null then
    select exists (
      select 1 from app_private.events e
      where e.church_id = p_church_id
        and (lower(btrim(e.event_type)) = lower(btrim(p_type_name))
             or lower(btrim(e.title)) = lower(btrim(p_type_name)))
    ) into v_used;
    if v_used then return true; end if;
  end if;

  return false;
end;
$function$;

create or replace function app_private.is_standard_activity_used(p_church_id uuid, p_activity_id uuid, p_activity_name text)
returns boolean
language plpgsql stable security definer set search_path = '' set statement_timeout = '5s'
as $function$
declare
  v_used boolean := false;
begin
  if to_regclass('app_private.event_items') is not null then
    select exists (
      select 1 from app_private.event_items ei
      where ei.church_id = p_church_id
        and lower(btrim(ei.title)) = lower(btrim(p_activity_name))
    ) into v_used;
    if v_used then return true; end if;
  end if;

  return false;
end;
$function$;

create or replace function public.delete_event_type(
  p_command_id uuid,
  p_church_id uuid,
  p_type_id uuid
)
returns jsonb
language plpgsql security definer set search_path = '' set statement_timeout = '5s'
as $function$
declare
  v_uid uuid := (select auth.uid());
  v_name text;
  v_receipt app_private.event_type_activity_receipts%rowtype;
  v_result jsonb;
begin
  if v_uid is null then
    raise exception 'Não autenticado.' using errcode = '28000';
  end if;

  if p_command_id is null or p_type_id is null then
    raise exception 'command_id e type_id obrigatórios.' using errcode = '22023';
  end if;

  select * into v_receipt from app_private.event_type_activity_receipts
  where user_id = v_uid and command_id = p_command_id;
  if found then
    return v_receipt.result;
  end if;

  if not app_private.has_church_settings_access(p_church_id, true) then
    raise exception 'Permissão insuficiente. Apenas administradores podem excluir tipos de evento.' using errcode = '42501';
  end if;

  select name into v_name
  from app_private.event_types
  where id = p_type_id and church_id = p_church_id;

  if not found then
    raise exception 'Tipo de evento não encontrado.' using errcode = 'P0002';
  end if;

  if app_private.is_event_type_used(p_church_id, p_type_id, v_name) then
    raise exception 'Este tipo de evento já foi utilizado em cultos históricos e não pode ser excluído fisicamente. Desative-o para que não seja mais selecionado em novos planejamentos.' using errcode = '23503';
  end if;

  delete from app_private.event_types
  where id = p_type_id and church_id = p_church_id;

  insert into app_private.audit_entries (church_id, action, actor_user_id, actor_source, target_type, target_id, details)
  values (
    p_church_id,
    'delete_event_type',
    v_uid,
    'application',
    'event_type',
    p_type_id,
    jsonb_build_object('event_type_id', p_type_id, 'name', v_name)
  );

  v_result := jsonb_build_object(
    'status', 'ok',
    'id', p_type_id,
    'deleted', true
  );

  insert into app_private.event_type_activity_receipts (user_id, command_id, church_id, action, params, result)
  values (
    v_uid,
    p_command_id,
    p_church_id,
    'delete_event_type',
    jsonb_build_object('type_id', p_type_id),
    v_result
  );

  return v_result;
end;
$function$;

create or replace function public.delete_standard_activity(
  p_command_id uuid,
  p_church_id uuid,
  p_activity_id uuid
)
returns jsonb
language plpgsql security definer set search_path = '' set statement_timeout = '5s'
as $function$
declare
  v_uid uuid := (select auth.uid());
  v_name text;
  v_receipt app_private.event_type_activity_receipts%rowtype;
  v_result jsonb;
begin
  if v_uid is null then
    raise exception 'Não autenticado.' using errcode = '28000';
  end if;

  if p_command_id is null or p_activity_id is null then
    raise exception 'command_id e activity_id obrigatórios.' using errcode = '22023';
  end if;

  select * into v_receipt from app_private.event_type_activity_receipts
  where user_id = v_uid and command_id = p_command_id;
  if found then
    return v_receipt.result;
  end if;

  if not app_private.has_church_settings_access(p_church_id, true) then
    raise exception 'Permissão insuficiente. Apenas administradores podem excluir atividades padrão.' using errcode = '42501';
  end if;

  select name into v_name
  from app_private.standard_activities
  where id = p_activity_id and church_id = p_church_id;

  if not found then
    raise exception 'Atividade padrão não encontrada.' using errcode = 'P0002';
  end if;

  if app_private.is_standard_activity_used(p_church_id, p_activity_id, v_name) then
    raise exception 'Esta atividade padrão já foi utilizada em cultos históricos e não pode ser excluída fisicamente. Desative-a para que não seja mais selecionada em novos planejamentos.' using errcode = '23503';
  end if;

  delete from app_private.standard_activities
  where id = p_activity_id and church_id = p_church_id;

  insert into app_private.audit_entries (church_id, action, actor_user_id, actor_source, target_type, target_id, details)
  values (
    p_church_id,
    'delete_standard_activity',
    v_uid,
    'application',
    'standard_activity',
    p_activity_id,
    jsonb_build_object('activity_id', p_activity_id, 'name', v_name)
  );

  v_result := jsonb_build_object(
    'status', 'ok',
    'id', p_activity_id,
    'deleted', true
  );

  insert into app_private.event_type_activity_receipts (user_id, command_id, church_id, action, params, result)
  values (
    v_uid,
    p_command_id,
    p_church_id,
    'delete_standard_activity',
    jsonb_build_object('activity_id', p_activity_id),
    v_result
  );

  return v_result;
end;
$function$;

commit;
