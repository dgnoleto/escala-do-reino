-- ==============================================================================
-- 035_service_template_church_validation.sql
-- Migração 035 — Issue #170 (26/12/2026)
-- Validar pertencimento à igreja (church_id) das referências event_type_id e
-- standard_activity_id nas RPCs de modelos de culto.
--
-- Decisões vigentes (26/12/2026):
-- 1. Validação somente nas RPCs (não altera FKs nem migrações 022/024).
-- 2. Escopo: create_service_template, update_service_template,
--    instantiate_service_template, list_service_templates e get_service_template.
-- 3. Referência de outra igreja ou inexistente em create/update: erro P0002
--    ("não encontrado nesta igreja"), sem revelar existência em outra igreja.
-- 4. Referências inativas (active = false) são aceitas, desde que pertençam à igreja.
--
-- Controle transacional próprio (BEGIN/COMMIT internos) desde a issue #195: a
-- migração é aplicada por inteiro ou não é aplicada.
-- ATENÇÃO: não envolver este arquivo em BEGIN ... ROLLBACK para ensaiar. O COMMIT
-- interno encerraria a transação externa e a aplicação seria definitiva. Ensaiar
-- em banco descartável.
-- NÃO executar em TESTE ou PILOTO sem revisão do Codex e autorização expressa.
-- ==============================================================================

begin;

-- Guarda de codificação (issue #195). Manter idêntica em toda migração, logo após o begin;
-- 1) Trava: em sessão fora de UTF8, deixa pendente uma restrição adiada já violada, e o
--    commit falha. Sobrevive ao ON_ERROR_ROLLBACK do psql, que descartaria apenas o erro
--    do passo 2 e deixaria a migração prosseguir. Em UTF8 não cria nada.
do $trava$
begin
  if current_setting('server_encoding') <> 'UTF8' or pg_client_encoding() <> 'UTF8' then
    create temp table trava_codificacao (
      x integer constraint sessao_fora_de_utf8_nada_foi_gravado unique deferrable initially deferred
    );
    insert into pg_temp.trava_codificacao values (1), (1);
  end if;
end;
$trava$;

-- 2) Aborto com mensagem.
do $preflight$
begin
  if current_setting('server_encoding') <> 'UTF8' or pg_client_encoding() <> 'UTF8' then
    raise exception 'Banco e conexao precisam usar UTF8 (client_encoding=%).', pg_client_encoding();
  end if;
end;
$preflight$;

set local lock_timeout = '5s';

-- ------------------------------------------------------------------------------
-- 1. public.list_service_templates (base: 022)
-- Alteração: LEFT JOIN com app_private.event_types exige et.church_id = st.church_id
-- e projeta et.id como event_type_id, preservando o retorno do modelo com
-- event_type_id e event_type_name nulos caso a referência seja de outra igreja.
-- ------------------------------------------------------------------------------
create or replace function public.list_service_templates(
  p_church_id uuid,
  p_only_active boolean default false,
  p_event_type_id uuid default null
)
returns table(
  id uuid,
  event_type_id uuid,
  event_type_name text,
  name text,
  description text,
  active boolean,
  activities_count bigint,
  parallel_services_count bigint,
  total_duration_minutes bigint,
  used_in_history boolean,
  created_at timestamptz,
  updated_at timestamptz
)
language plpgsql stable security definer set search_path = '' set statement_timeout = '5s'
as $function$
declare
  v_uid uuid := (select auth.uid());
begin
  if v_uid is null then
    raise exception 'Não autenticado.' using errcode = '28000';
  end if;

  if not app_private.has_church_settings_access(p_church_id, false) then
    raise exception 'Acesso negado à igreja especificada.' using errcode = '42501';
  end if;

  return query
  select
    st.id,
    et.id as event_type_id,
    et.name as event_type_name,
    st.name,
    st.description,
    st.active,
    count(distinct sta.id) as activities_count,
    count(distinct stps.id) as parallel_services_count,
    coalesce(sum(sta.planned_duration_minutes), 0)::bigint as total_duration_minutes,
    app_private.is_service_template_used(p_church_id, st.id, st.name) as used_in_history,
    st.created_at,
    st.updated_at
  from app_private.service_templates st
  left join app_private.event_types et
    on et.id = st.event_type_id
   and et.church_id = st.church_id
  left join app_private.service_template_activities sta on sta.template_id = st.id
  left join app_private.service_template_parallel_services stps on stps.template_id = st.id
  where st.church_id = p_church_id
    and (not p_only_active or st.active = true)
    and (p_event_type_id is null or et.id = p_event_type_id)
  group by st.id, et.id, et.name, st.name, st.description, st.active, st.created_at, st.updated_at
  order by st.active desc, st.name asc;
end;
$function$;

-- ------------------------------------------------------------------------------
-- 2. public.get_service_template (base: 022)
-- Alteração: leitura de event_type_id (et.id) e event_type_name (et.name) via
-- LEFT JOIN com app_private.event_types exigindo et.church_id = st.church_id
-- (retorna ambos nulos se a referência pertencer a outra igreja).
-- ------------------------------------------------------------------------------
create or replace function public.get_service_template(
  p_template_id uuid
)
returns jsonb
language plpgsql stable security definer set search_path = '' set statement_timeout = '5s'
as $function$
declare
  v_uid uuid := (select auth.uid());
  v_st app_private.service_templates%rowtype;
  v_et_id uuid;
  v_et_name text;
  v_activities jsonb;
  v_parallel_services jsonb;
begin
  if v_uid is null then
    raise exception 'Não autenticado.' using errcode = '28000';
  end if;

  select * into v_st from app_private.service_templates where id = p_template_id;
  if not found then
    raise exception 'Modelo de culto não encontrado.' using errcode = 'P0002';
  end if;

  if not app_private.has_church_settings_access(v_st.church_id, false) then
    raise exception 'Acesso negado à igreja do modelo.' using errcode = '42501';
  end if;

  select et.id, et.name
  into v_et_id, v_et_name
  from app_private.service_templates st
  left join app_private.event_types et
    on et.id = st.event_type_id
   and et.church_id = st.church_id
  where st.id = v_st.id;

  select coalesce(jsonb_agg(
    jsonb_build_object(
      'id', sta.id,
      'standard_activity_id', sta.standard_activity_id,
      'title', sta.title,
      'category', sta.category,
      'planned_duration_minutes', sta.planned_duration_minutes,
      'display_order', sta.display_order,
      'notes', sta.notes,
      'requires_playback', sta.requires_playback
    ) order by sta.display_order asc
  ), '[]'::jsonb)
  into v_activities
  from app_private.service_template_activities sta
  where sta.template_id = p_template_id;

  select coalesce(jsonb_agg(
    jsonb_build_object(
      'id', stps.id,
      'team_id', stps.team_id,
      'service_name', stps.service_name,
      'prep_required_minutes', stps.prep_required_minutes,
      'is_default_active', stps.is_default_active,
      'display_order', stps.display_order
    ) order by stps.display_order asc
  ), '[]'::jsonb)
  into v_parallel_services
  from app_private.service_template_parallel_services stps
  where stps.template_id = p_template_id;

  return jsonb_build_object(
    'id', v_st.id,
    'church_id', v_st.church_id,
    'event_type_id', v_et_id,
    'event_type_name', v_et_name,
    'name', v_st.name,
    'description', v_st.description,
    'active', v_st.active,
    'activities', v_activities,
    'parallel_services', v_parallel_services,
    'created_at', v_st.created_at,
    'updated_at', v_st.updated_at
  );
end;
$function$;

-- ------------------------------------------------------------------------------
-- 3. public.create_service_template (base: 022)
-- Alteração: valida pertencimento à igreja (p_church_id) de p_event_type_id e de
-- cada standard_activity_id não nulo em p_activities; levanta P0002 se não existir
-- nesta igreja (sem revelar existência em outra igreja). Aceita active = false.
-- ------------------------------------------------------------------------------
create or replace function public.create_service_template(
  p_command_id uuid,
  p_church_id uuid,
  p_event_type_id uuid,
  p_name text,
  p_description text default null,
  p_activities jsonb default '[]'::jsonb,
  p_parallel_services jsonb default '[]'::jsonb
)
returns jsonb
language plpgsql security definer set search_path = '' set statement_timeout = '10s'
as $function$
declare
  v_uid uuid := (select auth.uid());
  v_clean_name text;
  v_clean_desc text;
  v_template_id uuid;
  v_receipt app_private.service_template_receipts%rowtype;
  v_result jsonb;
  v_act jsonb;
  v_serv jsonb;
  v_std_activity_id uuid;
  v_order int := 1;
begin
  if v_uid is null then
    raise exception 'Não autenticado.' using errcode = '28000';
  end if;

  if p_command_id is null then
    raise exception 'command_id obrigatório.' using errcode = '22023';
  end if;

  select * into v_receipt from app_private.service_template_receipts
  where user_id = v_uid and command_id = p_command_id;
  if found then
    return v_receipt.result;
  end if;

  if not app_private.has_church_settings_access(p_church_id, true) then
    raise exception 'Permissão insuficiente. Apenas administradores podem cadastrar modelos de culto.' using errcode = '42501';
  end if;

  v_clean_name := normalize(btrim(coalesce(p_name, '')), nfc);
  if char_length(v_clean_name) < 1 or char_length(v_clean_name) > 100 then
    raise exception 'Nome do modelo deve ter entre 1 e 100 caracteres.' using errcode = '22023';
  end if;

  if p_description is not null then
    v_clean_desc := normalize(btrim(p_description), nfc);
    if char_length(v_clean_desc) > 255 then
      raise exception 'Descrição não pode exceder 255 caracteres.' using errcode = '22023';
    end if;
    if v_clean_desc = '' then
      v_clean_desc := null;
    end if;
  end if;

  if exists (
    select 1 from app_private.service_templates
    where church_id = p_church_id and lower(name) = lower(v_clean_name)
  ) then
    raise exception 'Já existe um modelo de culto com este nome nesta congregação.' using errcode = '23505';
  end if;

  -- Validação de pertencimento à igreja para event_type_id (Issue #170)
  if p_event_type_id is not null then
    if not exists (
      select 1
      from app_private.event_types et
      where et.id = p_event_type_id
        and et.church_id = p_church_id
    ) then
      raise exception 'Tipo de evento não encontrado nesta igreja.' using errcode = 'P0002';
    end if;
  end if;

  insert into app_private.service_templates (church_id, event_type_id, name, description, active)
  values (p_church_id, p_event_type_id, v_clean_name, v_clean_desc, true)
  returning id into v_template_id;

  -- Inserir Atividades Principais (sem pessoas, CA03)
  if p_activities is not null and jsonb_typeof(p_activities) = 'array' then
    v_order := 1;
    for v_act in select * from jsonb_array_elements(p_activities)
    loop
      v_std_activity_id := (v_act->>'standard_activity_id')::uuid;

      -- Validação de pertencimento à igreja para standard_activity_id (Issue #170)
      if v_std_activity_id is not null then
        if not exists (
          select 1
          from app_private.standard_activities sa
          where sa.id = v_std_activity_id
            and sa.church_id = p_church_id
        ) then
          raise exception 'Atividade padrão não encontrada nesta igreja.' using errcode = 'P0002';
        end if;
      end if;

      insert into app_private.service_template_activities (
        church_id,
        template_id,
        standard_activity_id,
        title,
        category,
        planned_duration_minutes,
        display_order,
        notes,
        requires_playback
      ) values (
        p_church_id,
        v_template_id,
        v_std_activity_id,
        normalize(btrim(coalesce(v_act->>'title', 'Etapa')), nfc),
        normalize(btrim(coalesce(v_act->>'category', 'Liturgia')), nfc),
        greatest(1, least(720, coalesce((v_act->>'planned_duration_minutes')::int, 10))),
        coalesce((v_act->>'display_order')::int, v_order),
        case when v_act->>'notes' is not null then normalize(btrim(v_act->>'notes'), nfc) else null end,
        coalesce((v_act->>'requires_playback')::boolean, false)
      );
      v_order := v_order + 1;
    end loop;
  end if;

  -- Inserir Serviços Paralelos Padrão (sem pessoas, CA03)
  if p_parallel_services is not null and jsonb_typeof(p_parallel_services) = 'array' then
    v_order := 1;
    for v_serv in select * from jsonb_array_elements(p_parallel_services)
    loop
      insert into app_private.service_template_parallel_services (
        church_id,
        template_id,
        team_id,
        service_name,
        prep_required_minutes,
        is_default_active,
        display_order
      ) values (
        p_church_id,
        v_template_id,
        normalize(btrim(coalesce(v_serv->>'team_id', 'apoio')), nfc),
        normalize(btrim(coalesce(v_serv->>'service_name', 'Serviço de Apoio')), nfc),
        greatest(0, least(180, coalesce((v_serv->>'prep_required_minutes')::int, 0))),
        coalesce((v_serv->>'is_default_active')::boolean, true),
        coalesce((v_serv->>'display_order')::int, v_order)
      );
      v_order := v_order + 1;
    end loop;
  end if;

  -- Auditoria
  insert into app_private.audit_entries (church_id, action, actor_user_id, actor_source, target_type, target_id, details)
  values (
    p_church_id,
    'create_service_template',
    v_uid,
    'application',
    'service_template',
    v_template_id,
    jsonb_build_object(
      'template_id', v_template_id,
      'name', v_clean_name,
      'event_type_id', p_event_type_id
    )
  );

  v_result := jsonb_build_object('success', true, 'template_id', v_template_id, 'name', v_clean_name);

  insert into app_private.service_template_receipts (user_id, command_id, church_id, action, params, result)
  values (
    v_uid,
    p_command_id,
    p_church_id,
    'create_service_template',
    jsonb_build_object('name', v_clean_name, 'event_type_id', p_event_type_id),
    v_result
  );

  return v_result;
end;
$function$;

-- ------------------------------------------------------------------------------
-- 4. public.update_service_template (base: 022)
-- Alteração: valida pertencimento à igreja do modelo (v_st.church_id) de
-- p_event_type_id e de cada standard_activity_id não nulo em p_activities;
-- levanta P0002 se não existir nesta igreja. Aceita active = false.
-- ------------------------------------------------------------------------------
create or replace function public.update_service_template(
  p_command_id uuid,
  p_template_id uuid,
  p_event_type_id uuid,
  p_name text,
  p_description text default null,
  p_activities jsonb default null,
  p_parallel_services jsonb default null
)
returns jsonb
language plpgsql security definer set search_path = '' set statement_timeout = '10s'
as $function$
declare
  v_uid uuid := (select auth.uid());
  v_st app_private.service_templates%rowtype;
  v_clean_name text;
  v_clean_desc text;
  v_receipt app_private.service_template_receipts%rowtype;
  v_result jsonb;
  v_act jsonb;
  v_serv jsonb;
  v_std_activity_id uuid;
  v_order int;
begin
  if v_uid is null then
    raise exception 'Não autenticado.' using errcode = '28000';
  end if;

  if p_command_id is null then
    raise exception 'command_id obrigatório.' using errcode = '22023';
  end if;

  select * into v_receipt from app_private.service_template_receipts
  where user_id = v_uid and command_id = p_command_id;
  if found then
    return v_receipt.result;
  end if;

  select * into v_st from app_private.service_templates where id = p_template_id;
  if not found then
    raise exception 'Modelo de culto não encontrado.' using errcode = 'P0002';
  end if;

  if not app_private.has_church_settings_access(v_st.church_id, true) then
    raise exception 'Permissão insuficiente. Apenas administradores podem atualizar modelos de culto.' using errcode = '42501';
  end if;

  v_clean_name := normalize(btrim(coalesce(p_name, '')), nfc);
  if char_length(v_clean_name) < 1 or char_length(v_clean_name) > 100 then
    raise exception 'Nome do modelo deve ter entre 1 e 100 caracteres.' using errcode = '22023';
  end if;

  if p_description is not null then
    v_clean_desc := normalize(btrim(p_description), nfc);
    if char_length(v_clean_desc) > 255 then
      raise exception 'Descrição não pode exceder 255 caracteres.' using errcode = '22023';
    end if;
    if v_clean_desc = '' then
      v_clean_desc := null;
    end if;
  end if;

  if exists (
    select 1 from app_private.service_templates
    where church_id = v_st.church_id and lower(name) = lower(v_clean_name) and id <> p_template_id
  ) then
    raise exception 'Já existe outro modelo de culto com este nome nesta congregação.' using errcode = '23505';
  end if;

  -- Validação de pertencimento à igreja do modelo para event_type_id (Issue #170)
  if p_event_type_id is not null then
    if not exists (
      select 1
      from app_private.event_types et
      where et.id = p_event_type_id
        and et.church_id = v_st.church_id
    ) then
      raise exception 'Tipo de evento não encontrado nesta igreja.' using errcode = 'P0002';
    end if;
  end if;

  update app_private.service_templates
  set
    event_type_id = p_event_type_id,
    name = v_clean_name,
    description = v_clean_desc,
    updated_at = clock_timestamp()
  where id = p_template_id;

  -- Se fornecidas novas atividades, substituir atividades do modelo
  if p_activities is not null and jsonb_typeof(p_activities) = 'array' then
    delete from app_private.service_template_activities where template_id = p_template_id;
    v_order := 1;
    for v_act in select * from jsonb_array_elements(p_activities)
    loop
      v_std_activity_id := (v_act->>'standard_activity_id')::uuid;

      -- Validação de pertencimento à igreja do modelo para standard_activity_id (Issue #170)
      if v_std_activity_id is not null then
        if not exists (
          select 1
          from app_private.standard_activities sa
          where sa.id = v_std_activity_id
            and sa.church_id = v_st.church_id
        ) then
          raise exception 'Atividade padrão não encontrada nesta igreja.' using errcode = 'P0002';
        end if;
      end if;

      insert into app_private.service_template_activities (
        church_id,
        template_id,
        standard_activity_id,
        title,
        category,
        planned_duration_minutes,
        display_order,
        notes,
        requires_playback
      ) values (
        v_st.church_id,
        p_template_id,
        v_std_activity_id,
        normalize(btrim(coalesce(v_act->>'title', 'Etapa')), nfc),
        normalize(btrim(coalesce(v_act->>'category', 'Liturgia')), nfc),
        greatest(1, least(720, coalesce((v_act->>'planned_duration_minutes')::int, 10))),
        coalesce((v_act->>'display_order')::int, v_order),
        case when v_act->>'notes' is not null then normalize(btrim(v_act->>'notes'), nfc) else null end,
        coalesce((v_act->>'requires_playback')::boolean, false)
      );
      v_order := v_order + 1;
    end loop;
  end if;

  -- Se fornecidos novos serviços paralelos, substituir
  if p_parallel_services is not null and jsonb_typeof(p_parallel_services) = 'array' then
    delete from app_private.service_template_parallel_services where template_id = p_template_id;
    v_order := 1;
    for v_serv in select * from jsonb_array_elements(p_parallel_services)
    loop
      insert into app_private.service_template_parallel_services (
        church_id,
        template_id,
        team_id,
        service_name,
        prep_required_minutes,
        is_default_active,
        display_order
      ) values (
        v_st.church_id,
        p_template_id,
        normalize(btrim(coalesce(v_serv->>'team_id', 'apoio')), nfc),
        normalize(btrim(coalesce(v_serv->>'service_name', 'Serviço de Apoio')), nfc),
        greatest(0, least(180, coalesce((v_serv->>'prep_required_minutes')::int, 0))),
        coalesce((v_serv->>'is_default_active')::boolean, true),
        coalesce((v_serv->>'display_order')::int, v_order)
      );
      v_order := v_order + 1;
    end loop;
  end if;

  -- Auditoria
  insert into app_private.audit_entries (church_id, action, actor_user_id, actor_source, target_type, target_id, details)
  values (
    v_st.church_id,
    'update_service_template',
    v_uid,
    'application',
    'service_template',
    p_template_id,
    jsonb_build_object(
      'template_id', p_template_id,
      'previous_name', v_st.name,
      'new_name', v_clean_name,
      'previous_event_type_id', v_st.event_type_id,
      'new_event_type_id', p_event_type_id
    )
  );

  v_result := jsonb_build_object('success', true, 'template_id', p_template_id, 'name', v_clean_name);

  insert into app_private.service_template_receipts (user_id, command_id, church_id, action, params, result)
  values (
    v_uid,
    p_command_id,
    v_st.church_id,
    'update_service_template',
    jsonb_build_object('template_id', p_template_id, 'name', v_clean_name),
    v_result
  );

  return v_result;
end;
$function$;

-- ------------------------------------------------------------------------------
-- 5. public.instantiate_service_template (base: 024)
-- Alteração: valida se v_st.event_type_id (quando não nulo) pertence a p_church_id.
-- Caso pertença a outra igreja ou não exista nesta igreja, levanta P0002.
-- ------------------------------------------------------------------------------
create or replace function public.instantiate_service_template(
  p_command_id uuid,
  p_church_id uuid,
  p_template_id uuid
)
returns jsonb
language plpgsql stable security definer set search_path = '' set statement_timeout = '5s'
as $function$
declare
  v_uid uuid := (select auth.uid());
  v_st app_private.service_templates%rowtype;
  v_activities jsonb;
  v_parallel_services jsonb;
begin
  -- 1. Autenticação obrigatória
  if v_uid is null then
    raise exception 'Não autenticado.' using errcode = '28000';
  end if;

  -- 2. Verificação estrita de autorização de vínculo com a igreja (PRD §3.2 & #27)
  if not app_private.has_church_settings_access(p_church_id, false) then
    raise exception 'Acesso negado à igreja especificada.' using errcode = '42501';
  end if;

  -- 3. Existência do modelo no escopo da igreja informada
  select * into v_st from app_private.service_templates
  where id = p_template_id and church_id = p_church_id;

  if not found then
    raise exception 'Modelo de culto não encontrado na igreja especificada.' using errcode = 'P0002';
  end if;

  if v_st.active is not true then
    raise exception 'Modelo de culto desativado não pode ser aplicado a novos planejamentos.' using errcode = '23514';
  end if;

  -- 3b. Validação de pertencimento à igreja para event_type_id (Issue #170)
  if v_st.event_type_id is not null then
    if not exists (
      select 1
      from app_private.event_types et
      where et.id = v_st.event_type_id
        and et.church_id = p_church_id
    ) then
      raise exception 'Tipo de evento não encontrado nesta igreja.' using errcode = 'P0002';
    end if;
  end if;

  -- 4. Atividades como cópia independente e sem alocação nominal de pessoas (CA03)
  select coalesce(jsonb_agg(
    jsonb_build_object(
      'id', 'act-' || gen_random_uuid(),
      'title', sta.title,
      'category', sta.category,
      'plannedDurationMinutes', sta.planned_duration_minutes,
      'status', 'pendente',
      'responsibleMemberId', null,
      'responsibleTeamId', null,
      'notes', sta.notes,
      'requiresPlayback', sta.requires_playback,
      'musics', '[]'::jsonb,
      'roster', '[]'::jsonb
    ) order by sta.display_order asc
  ), '[]'::jsonb)
  into v_activities
  from app_private.service_template_activities sta
  where sta.template_id = p_template_id;

  -- 5. Serviços paralelos como cópia independente e sem voluntários escalados (CA03)
  select coalesce(jsonb_agg(
    jsonb_build_object(
      'id', 'serv-' || gen_random_uuid(),
      'name', stps.service_name,
      'teamId', stps.team_id,
      'leaderId', null,
      'volunteers', '[]'::jsonb,
      'status', 'Aguardando culto',
      'prepRequiredMinutes', stps.prep_required_minutes
    ) order by stps.display_order asc
  ), '[]'::jsonb)
  into v_parallel_services
  from app_private.service_template_parallel_services stps
  where stps.template_id = p_template_id and stps.is_default_active = true;

  return jsonb_build_object(
    'success', true,
    'template_id', v_st.id,
    'template_name', v_st.name,
    'event_type_id', v_st.event_type_id,
    'activities', v_activities,
    'parallelServices', v_parallel_services
  );
end;
$function$;

-- ------------------------------------------------------------------------------
-- Privilégios de Execução e Ownership fiéis aos SQL 022 e 024
-- ------------------------------------------------------------------------------
revoke all on function public.list_service_templates(uuid, boolean, uuid) from public, anon, service_role;
grant execute on function public.list_service_templates(uuid, boolean, uuid) to authenticated;
alter function public.list_service_templates(uuid, boolean, uuid) owner to postgres;

revoke all on function public.get_service_template(uuid) from public, anon, service_role;
grant execute on function public.get_service_template(uuid) to authenticated;
alter function public.get_service_template(uuid) owner to postgres;

revoke all on function public.create_service_template(uuid, uuid, uuid, text, text, jsonb, jsonb) from public, anon, service_role;
grant execute on function public.create_service_template(uuid, uuid, uuid, text, text, jsonb, jsonb) to authenticated;
alter function public.create_service_template(uuid, uuid, uuid, text, text, jsonb, jsonb) owner to postgres;

revoke all on function public.update_service_template(uuid, uuid, uuid, text, text, jsonb, jsonb) from public, anon, service_role;
grant execute on function public.update_service_template(uuid, uuid, uuid, text, text, jsonb, jsonb) to authenticated;
alter function public.update_service_template(uuid, uuid, uuid, text, text, jsonb, jsonb) owner to postgres;

revoke all on function public.instantiate_service_template(uuid, uuid, uuid) from public, anon, service_role;
grant execute on function public.instantiate_service_template(uuid, uuid, uuid) to authenticated;
alter function public.instantiate_service_template(uuid, uuid, uuid) owner to postgres;

notify pgrst, 'reload schema';

commit;
