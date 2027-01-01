-- ==============================================================================
-- 039_event_list_participation.sql
-- Migração 039 — Issue #229
-- A lista de cultos informa de quais deles participa quem está consultando.
--
-- public.list_church_events (base: 026) ganha, em cada evento, o campo booleano
-- caller_participates: a pessoa é líder do culto, responsável por etapa ou apoio, ou está na
-- escala ativa dele. São os vínculos com o próprio evento que dão leitura na 037.
-- Assinatura, filtro, ordem, paginação, autorização e os demais campos não mudam.
--
-- Só leitura: nenhuma tabela, dado ou permissão muda.
--
-- Aplicação, em sessão nova e a partir da raiz do checkout, com PGCLIENTENCODING=UTF8:
--   psql -X -v ON_ERROR_STOP=1 "<conexão>" -f docs/sql/039_event_list_participation.sql
--
-- ATENÇÃO: tem COMMIT próprio. Não envolver em BEGIN ... ROLLBACK para ensaiar.
-- Ensaio em banco descartável: 039_rehearsal_event_list_participation.sql, depois desta migração.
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

-- Pré-condição: list_church_events precisa ter o corpo da 026. Se tiver sido alterada por fora,
-- parar em vez de sobrescrever. chr(13) é ignorado para não depender do fim de linha.
do $base$
declare
  v_hash text;
begin
  select md5(replace(p.prosrc, chr(13), '')) into v_hash
  from pg_catalog.pg_proc p
  where p.oid = to_regprocedure('public.list_church_events(uuid, text, integer, integer)');

  if v_hash is distinct from 'aa727aef39092da1336bc284453dc359' then
    raise exception 'public.list_church_events ausente ou diferente da 026 (md5=%). Parar e conferir.', v_hash;
  end if;
end;
$base$;

create or replace function public.list_church_events(
  p_church_id uuid,
  p_status_filter text default 'all',
  p_limit integer default 20,
  p_offset integer default 0
)
returns table (
  events jsonb,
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
  v_caller_member_id uuid;
  v_is_admin boolean;
  v_status text;
  v_limit integer;
  v_offset integer;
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

  if v_caller_member_id is null then
    raise exception 'Acesso não autorizado nesta igreja.' using errcode = '42501';
  end if;

  v_status := lower(coalesce(btrim(p_status_filter), 'all'));
  if v_status not in ('all', 'scheduled', 'in_progress', 'completed', 'cancelled') then
    raise exception 'Filtro de status inválido.' using errcode = '22000';
  end if;

  v_limit := greatest(1, least(coalesce(p_limit, 20), 100));
  v_offset := greatest(0, coalesce(p_offset, 0));

  select count(*)
  into v_total
  from app_private.events as e
  where e.church_id = p_church_id
    and (v_status = 'all' or e.status = v_status);

  select coalesce(
    jsonb_agg(
      jsonb_build_object(
        'id', e.id,
        'church_id', e.church_id,
        'title', e.title,
        'event_type', e.event_type,
        'timezone', e.timezone,
        'status', e.status,
        'planned_start_at', e.planned_start_at,
        'planned_end_at', e.planned_end_at,
        'actual_start_at', e.actual_start_at,
        'actual_end_at', e.actual_end_at,
        'liturgy_leader_member_id', e.liturgy_leader_member_id,
        'liturgy_leader_name', m.display_name,
        'version', e.version,
        'cancel_reason', e.cancel_reason,
        'created_at', e.created_at,
        'updated_at', e.updated_at,
        'program_status', e.program_status,
        'duration_policy', e.duration_policy,
        'program_version', e.program_version,
        'published_at', e.published_at,
        'items_count', (
          select count(*)::integer
          from app_private.event_items ei
          where ei.church_id = e.church_id and ei.event_id = e.id
        ),
        -- Issue #229: participação de quem consulta, com as mesmas regras de leitura da 037
        'caller_participates', (
          coalesce(e.liturgy_leader_member_id = v_caller_member_id, false)
          or exists (
            select 1 from app_private.event_items ei
            where ei.church_id = e.church_id
              and ei.event_id = e.id
              and ei.nominal_leader_member_id = v_caller_member_id
          )
          or exists (
            select 1 from app_private.assignments a
            where a.church_id = e.church_id
              and a.event_id = e.id
              and a.member_id = v_caller_member_id
              and a.status = 'active'
          )
        )
      ) order by e.planned_start_at desc, e.id desc
    ),
    '[]'::jsonb
  )
  into v_items
  from (
    select e.*
    from app_private.events as e
    where e.church_id = p_church_id
      and (v_status = 'all' or e.status = v_status)
    order by e.planned_start_at desc, e.id desc
    limit v_limit
    offset v_offset
  ) as e
  left join app_private.members as m on m.id = e.liturgy_leader_member_id and m.church_id = e.church_id;

  return query select v_items, v_total;
end;
$function$;

commit;
