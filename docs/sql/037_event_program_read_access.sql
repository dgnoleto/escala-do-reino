-- ==============================================================================
-- 037_event_program_read_access.sql
-- Migração 037 — Issue #87 (decisões do responsável de 07/12/2026 e 01/01/2027)
-- Quem pode ler a programação do culto.
--
-- 1. public.get_event_program (base: 036) passa a aceitar também o líder ativo de qualquer
--    equipe da igreja, o responsável por etapa ou apoio do evento e a pessoa com escala ativa
--    nele. Só o bloco de autorização muda, e a recusa ganha um marcador em detail.
-- 2. public.can_open_event_planning (nova) diz à tela inicial se ela deve oferecer o
--    Planejamento: quem lê ao menos um evento, ou está na lista de líderes de liturgia (030)
--    e por isso pode criar cultos.
--
-- Só leitura: nenhuma tabela, dado ou permissão de escrita muda.
--
-- Aplicação, em sessão nova e a partir da raiz do checkout, com PGCLIENTENCODING=UTF8:
--   psql -X -v ON_ERROR_STOP=1 "<conexão>" -f docs/sql/037_event_program_read_access.sql
--
-- ATENÇÃO: tem COMMIT próprio. Não envolver em BEGIN ... ROLLBACK para ensaiar.
-- Ensaio em banco descartável: 037_rehearsal_event_program_read_access.sql, depois desta migração.
-- NÃO executar em TESTE ou PILOTO sem revisão do Codex e autorização expressa.
-- ==============================================================================

begin;

-- Guarda de codificação (issue #195): aborta a transação antes de qualquer escrita.
do $preflight$
begin
  if current_setting('server_encoding') <> 'UTF8' or pg_client_encoding() <> 'UTF8' then
    raise exception 'Banco e conexao precisam usar UTF8 (client_encoding=%).', pg_client_encoding();
  end if;
end;
$preflight$;

set local lock_timeout = '5s';

-- Pré-condição: get_event_program precisa ter o corpo da 036. Se tiver sido alterada por fora,
-- parar em vez de sobrescrever. chr(13) é ignorado para não depender do fim de linha.
do $base$
declare
  v_hash text;
begin
  select md5(replace(p.prosrc, chr(13), '')) into v_hash
  from pg_catalog.pg_proc p
  where p.oid = to_regprocedure('public.get_event_program(uuid, uuid)');

  if v_hash is distinct from '9b5a8aa371200ffe401be759c71b81a9' then
    raise exception 'public.get_event_program ausente ou diferente da 036 (md5=%). Parar e conferir.', v_hash;
  end if;
end;
$base$;

-- ------------------------------------------------------------------------------
-- 1. Leitura: public.get_event_program
-- ------------------------------------------------------------------------------
create or replace function public.get_event_program(
  p_church_id uuid,
  p_event_id uuid
)
returns table (
  event jsonb,
  items jsonb
)
language plpgsql
stable
security definer
set search_path = ''
set statement_timeout = '5s'
as $function$
declare
  v_user_id uuid;
  v_caller_member_id uuid;
  v_is_admin boolean;
  v_event app_private.events%rowtype;
  v_liturgy_leader_name text;
  v_event_json jsonb;
  v_items_json jsonb;
begin
  -- 1. Autenticação obrigatória
  v_user_id := (select auth.uid());
  if v_user_id is null then
    raise exception 'Não autenticado.' using errcode = '28000';
  end if;

  -- 2. Parâmetros obrigatórios
  if p_church_id is null or p_event_id is null then
    raise exception 'Parâmetros obrigatórios ausentes.' using errcode = '22004';
  end if;

  -- 3. Verificação de vínculo ativo do chamador na igreja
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

  -- 4. Busca do evento com isolamento estrito por church_id
  select e.*
  into v_event
  from app_private.events e
  where e.church_id = p_church_id
    and e.id = p_event_id;

  if v_event.id is null then
    raise exception 'Evento não encontrado.' using errcode = 'P0002';
  end if;

  -- 4.1 Nome do dirigente de liturgia, consultado somente após o evento existir
  select m.display_name
  into v_liturgy_leader_name
  from app_private.members m
  where m.id = v_event.liturgy_leader_member_id
    and m.church_id = v_event.church_id;

  -- 5. Autorização de leitura (#87): administrador, líder de liturgia deste evento,
  --    líder ativo de qualquer equipe da igreja, responsável por etapa ou apoio deste evento
  --    ou pessoa escalada nele
  if not (
    coalesce(v_is_admin, false) = true
    or (
      v_event.liturgy_leader_member_id is not null
      and v_event.liturgy_leader_member_id = v_caller_member_id
    )
    or exists (
      select 1 from app_private.teams t
      where t.church_id = p_church_id
        and t.leader_member_id = v_caller_member_id
        and t.status = 'active'
    )
    or exists (
      select 1 from app_private.event_items ei
      where ei.church_id = p_church_id
        and ei.event_id = p_event_id
        and ei.nominal_leader_member_id = v_caller_member_id
    )
    or exists (
      select 1 from app_private.assignments a
      where a.church_id = p_church_id
        and a.event_id = p_event_id
        and a.member_id = v_caller_member_id
        and a.status = 'active'
    )
  ) then
    -- O detail é o marcador que a tela usa para separar esta recusa de outros 42501
    raise exception 'Permissão insuficiente para visualizar a programação deste evento.'
      using errcode = '42501', detail = 'EVENT_PROGRAM_READ_DENIED';
  end if;

  -- 6. Construção do objeto do evento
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

  -- 7. Construção dos itens ordenados por natureza (liturgical primeiro), ordem, criação e id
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
        'musics', ei.musics,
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

-- ------------------------------------------------------------------------------
-- 2. Tela inicial: public.can_open_event_planning
-- ------------------------------------------------------------------------------
create or replace function public.can_open_event_planning(
  p_church_id uuid
)
returns boolean
language plpgsql
stable
security definer
set search_path = ''
set statement_timeout = '5s'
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
    raise exception 'Usuário sem vínculo ativo com a igreja.' using errcode = '42501';
  end if;

  return v_is_admin
    or exists (
      select 1 from app_private.teams t
      where t.church_id = p_church_id
        and t.leader_member_id = v_caller_member_id
        and t.status = 'active'
    )
    or exists (
      select 1 from app_private.church_liturgy_leaders l
      where l.church_id = p_church_id
        and l.member_id = v_caller_member_id
        and l.status = 'active'
    )
    or exists (
      select 1 from app_private.events e
      where e.church_id = p_church_id
        and e.liturgy_leader_member_id = v_caller_member_id
    )
    or exists (
      select 1 from app_private.event_items ei
      where ei.church_id = p_church_id
        and ei.nominal_leader_member_id = v_caller_member_id
    )
    or exists (
      select 1 from app_private.assignments a
      where a.church_id = p_church_id
        and a.member_id = v_caller_member_id
        and a.status = 'active'
    );
end;
$function$;

revoke all on function public.can_open_event_planning(uuid) from public, anon, service_role;
grant execute on function public.can_open_event_planning(uuid) to authenticated;
alter function public.can_open_event_planning(uuid) owner to postgres;

commit;
