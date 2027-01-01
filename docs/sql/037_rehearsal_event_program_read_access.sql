-- ==============================================================================
-- 037_rehearsal_event_program_read_access.sql
-- Ensaio da migração 037 (Issue #87). Só em banco descartável escala_rehearsal_*,
-- depois de aplicar a 037. Dados fictícios. Termina em ROLLBACK, inclusive quando dá certo.
--
--   psql -X -v ON_ERROR_STOP=1 -d escala_rehearsal_<nome> -f docs/sql/037_rehearsal_event_program_read_access.sql
-- ==============================================================================
begin;

do $guard$
begin
  if current_database() not like 'escala_rehearsal_%' then
    raise exception 'RECUSADO: este ensaio só pode executar em banco descartável escala_rehearsal_*.';
  end if;
end;
$guard$;

create function pg_temp.i(n integer) returns uuid language sql immutable as
$$ select ('03700000-0000-4000-8000-' || lpad(n::text, 12, '0'))::uuid $$;

-- Executa como o usuário n, com o papel authenticated, e exige o código de erro esperado.
create function pg_temp.r(n integer, q text, expected text default '00000') returns jsonb
language plpgsql as $$
declare
  v_out jsonb;
  v_code text := '00000';
  v_msg text;
begin
  perform set_config('request.jwt.claim.sub', coalesce(pg_temp.i(n)::text, ''), true);
  begin
    set local role authenticated;
    execute q into v_out;
    reset role;
  exception when others then
    get stacked diagnostics v_code = returned_sqlstate, v_msg = message_text;
    reset role;
  end;
  if v_code <> expected then
    raise exception 'Esperado %, recebido %: % [%]', expected, v_code, v_msg, q;
  end if;
  return v_out;
end $$;

create function pg_temp.ok(label text, cond boolean) returns void language plpgsql as $$
begin
  if cond is not true then raise exception 'FALHOU: %', label; end if;
  raise notice 'ok: %', label;
end $$;

-- 1 admin, 2 líder do culto 30, 3 membro comum, 4 líder de equipe, 5 escalado no culto 30,
-- 6 na lista de líderes de liturgia, 7 líder de equipe inativa, 8 escala substituída,
-- 9 responsável por etapa do culto 30, 11 responsável por apoio do culto 30, 99 admin da igreja B
insert into auth.users (id, email, email_confirmed_at)
select pg_temp.i(n), 'u' || n || '@exemplo.com', clock_timestamp() from unnest(array[1, 2, 3, 4, 5, 6, 7, 8, 9, 11, 99]) as n;

insert into app_private.churches (id, name, timezone, default_duration_policy, status) values
  (pg_temp.i(10), 'Igreja A', 'America/Sao_Paulo', 'warn', 'active'),
  (pg_temp.i(20), 'Igreja B', 'America/Sao_Paulo', 'warn', 'active');

insert into app_private.members (id, church_id, display_name, created_by_user_id, status)
select pg_temp.i(n), pg_temp.i(case when n = 99 then 20 else 10 end), 'Pessoa ' || n, pg_temp.i(n), 'active'
from unnest(array[1, 2, 3, 4, 5, 6, 7, 8, 9, 11, 99]) as n;

insert into app_private.church_access
  (church_id, user_id, member_id, is_admin, status, granted_by_user_id, onboarding_completed_at)
select pg_temp.i(case when n = 99 then 20 else 10 end), pg_temp.i(n), pg_temp.i(n), n in (1, 99), 'active',
  pg_temp.i(1), clock_timestamp()
from unnest(array[1, 2, 3, 4, 5, 6, 7, 8, 9, 11, 99]) as n;

insert into app_private.teams (id, church_id, name, leader_member_id, status) values
  (pg_temp.i(60), pg_temp.i(10), 'Louvor', pg_temp.i(4), 'active'),
  (pg_temp.i(61), pg_temp.i(10), 'Dança', pg_temp.i(7), 'inactive');

insert into app_private.church_liturgy_leaders (church_id, member_id, added_by_user_id) values
  (pg_temp.i(10), pg_temp.i(6), pg_temp.i(1));

insert into app_private.events
  (id, church_id, title, timezone, planned_start_at, planned_end_at, liturgy_leader_member_id)
select pg_temp.i(n), pg_temp.i(10), 'Culto ' || n, 'America/Sao_Paulo', clock_timestamp() + interval '7 days',
  clock_timestamp() + interval '7 days 2 hours', case when n = 30 then pg_temp.i(2) end
from unnest(array[30, 31]) as n;

insert into app_private.assignments (church_id, event_id, team_id, member_id, status) values
  (pg_temp.i(10), pg_temp.i(30), pg_temp.i(60), pg_temp.i(5), 'active'),
  (pg_temp.i(10), pg_temp.i(30), pg_temp.i(60), pg_temp.i(8), 'replaced');

insert into app_private.event_items (id, church_id, event_id, title, item_nature, nominal_leader_member_id) values
  (pg_temp.i(41), pg_temp.i(10), pg_temp.i(30), 'Louvor', 'liturgical', pg_temp.i(9)),
  (pg_temp.i(42), pg_temp.i(10), pg_temp.i(30), 'Som', 'parallel_support', pg_temp.i(11));

create function pg_temp.le(pessoa integer, culto integer, expected text default '00000', church integer default 10)
returns jsonb language sql as $$
  select pg_temp.r(pessoa, format('select to_jsonb(r) from public.get_event_program(%L, %L) r',
    pg_temp.i(church), pg_temp.i(culto)), expected)
$$;
create function pg_temp.abre(pessoa integer, expected text default '00000', church integer default 10)
returns jsonb language sql as $$
  select pg_temp.r(pessoa, format('select to_jsonb(public.can_open_event_planning(%L))', pg_temp.i(church)), expected)
$$;

-- Programação
select pg_temp.ok('administrador e líder de equipe leem qualquer culto, mesmo sem escala',
  (select bool_and(pg_temp.le(p, c)->'event'->>'id' = pg_temp.i(c)::text)
   from unnest(array[1, 4]) as p, unnest(array[30, 31]) as c));
select pg_temp.ok('líder do culto, responsável por etapa ou apoio e escalado leem o próprio culto',
  (select bool_and(pg_temp.le(p, 30)->'event'->>'id' = pg_temp.i(30)::text) from unnest(array[2, 5, 9, 11]) as p));
select pg_temp.le(p, 31, '42501') from unnest(array[2, 5, 9, 11]) as p;
select pg_temp.le(p, c, '42501') from unnest(array[3, 6, 7, 8]) as p, unnest(array[30, 31]) as c;
select pg_temp.ok('líder do culto, responsável e escalado não leem outro culto; os demais membros não leem nenhum', true);
select pg_temp.le(99, 30, '42501');
select pg_temp.le(99, 30, 'P0002', 20);
select pg_temp.le(4, 30, '42501', 20);
select pg_temp.le(null, 30, '28000');
select pg_temp.ok('outra igreja e anônimo são recusados', true);

do $marker$
declare
  v_detail text;
begin
  perform set_config('request.jwt.claim.sub', pg_temp.i(3)::text, true);
  begin
    perform * from public.get_event_program(pg_temp.i(10), pg_temp.i(30));
  exception when insufficient_privilege then
    get stacked diagnostics v_detail = pg_exception_detail;
  end;
  perform pg_temp.ok('a recusa de leitura leva o marcador que a tela reconhece', v_detail = 'EVENT_PROGRAM_READ_DENIED');
end;
$marker$;

-- Tela inicial
select pg_temp.ok('o atalho aparece para quem lê algum culto ou pode criar',
  (select bool_and(pg_temp.abre(p) = 'true') from unnest(array[1, 2, 4, 5, 6, 9, 11]) as p));
select pg_temp.ok('o atalho não aparece para os demais membros',
  (select bool_and(pg_temp.abre(p) = 'false') from unnest(array[3, 7, 8]) as p));
select pg_temp.abre(99, '42501');
select pg_temp.abre(null, '28000');
select pg_temp.ok('só authenticated executa as duas funções',
  (select bool_and(has_function_privilege('authenticated', f, 'execute') and not has_function_privilege('anon', f, 'execute'))
   from unnest(array['public.get_event_program(uuid,uuid)', 'public.can_open_event_planning(uuid)']) as f));

-- Ler não dá poder de alterar
select pg_temp.r(p, format(
  'select to_jsonb(r) from public.create_event_item(%L, %L, %L, %L) r',
  pg_temp.i(10), gen_random_uuid(), pg_temp.i(30), 'Etapa'), '42501') from unnest(array[4, 5, 9, 11]) as p;
select pg_temp.ok('líder de equipe, responsável e escalado continuam sem alterar a programação',
  (select count(*) from app_private.event_items) = 2);

-- Perder o papel tira o acesso na hora
update app_private.teams set leader_member_id = null where id = pg_temp.i(60);
update app_private.assignments set status = 'cancelled' where member_id = pg_temp.i(5);
update app_private.event_items set nominal_leader_member_id = null;
select pg_temp.le(p, 30, '42501') from unnest(array[4, 5, 9, 11]) as p;
select pg_temp.ok('quem deixa a liderança, a etapa ou a escala perde a leitura e o atalho',
  (select bool_and(pg_temp.abre(p) = 'false') from unnest(array[4, 5, 9, 11]) as p));

rollback;
