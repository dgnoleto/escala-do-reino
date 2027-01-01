-- ==============================================================================
-- 039_rehearsal_event_list_participation.sql
-- Ensaio da migração 039 (Issue #229). Só em banco descartável escala_rehearsal_*,
-- depois de aplicar a 039. Dados fictícios. Termina em ROLLBACK, inclusive quando dá certo.
--
--   psql -X -v ON_ERROR_STOP=1 -d escala_rehearsal_<nome> -f docs/sql/039_rehearsal_event_list_participation.sql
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
$$ select ('03900000-0000-4000-8000-' || lpad(n::text, 12, '0'))::uuid $$;

create function pg_temp.ok(label text, cond boolean) returns void language plpgsql as $$
begin
  if cond is not true then raise exception 'FALHOU: %', label; end if;
  raise notice 'ok: %', label;
end $$;

-- Lista vista pelo usuário n, com o papel authenticated, exigindo o código de erro esperado.
create function pg_temp.lista(n integer, expected text default '00000', church integer default 10) returns jsonb
language plpgsql as $$
declare
  v_out jsonb;
  v_code text := '00000';
begin
  perform set_config('request.jwt.claim.sub', coalesce(pg_temp.i(n)::text, ''), true);
  begin
    set local role authenticated;
    select r.events into v_out from public.list_church_events(pg_temp.i(church), null, 50, 0) r;
    reset role;
  exception when others then
    get stacked diagnostics v_code = returned_sqlstate;
    reset role;
  end;
  if v_code <> expected then raise exception 'Esperado %, recebido %', expected, v_code; end if;
  return v_out;
end $$;

-- Cultos de que o usuário n participa, pelo que a lista informa
create function pg_temp.participa(n integer) returns text language sql as $$
  select coalesce(string_agg(ev->>'title', ',' order by ev->>'title'), '')
  from jsonb_array_elements(pg_temp.lista(n)) ev where ev->'caller_participates' = 'true'
$$;

-- 1 admin, 2 líder do culto 30, 3 membro comum, 4 líder de equipe, 5 escalado no 30 e no 31,
-- 8 escala substituída, 9 responsável por etapa do 31, 11 responsável por apoio do 30, 99 admin da igreja B
insert into auth.users (id, email, email_confirmed_at)
select pg_temp.i(n), 'u' || n || '@exemplo.com', clock_timestamp() from unnest(array[1, 2, 3, 4, 5, 8, 9, 11, 99]) as n;

insert into app_private.churches (id, name, timezone, default_duration_policy, status) values
  (pg_temp.i(10), 'Igreja A', 'America/Sao_Paulo', 'warn', 'active'),
  (pg_temp.i(20), 'Igreja B', 'America/Sao_Paulo', 'warn', 'active');

insert into app_private.members (id, church_id, display_name, created_by_user_id, status)
select pg_temp.i(n), pg_temp.i(case when n = 99 then 20 else 10 end), 'Pessoa ' || n, pg_temp.i(n), 'active'
from unnest(array[1, 2, 3, 4, 5, 8, 9, 11, 99]) as n;

insert into app_private.church_access
  (church_id, user_id, member_id, is_admin, status, granted_by_user_id, onboarding_completed_at)
select pg_temp.i(case when n = 99 then 20 else 10 end), pg_temp.i(n), pg_temp.i(n), n in (1, 99), 'active',
  pg_temp.i(1), clock_timestamp()
from unnest(array[1, 2, 3, 4, 5, 8, 9, 11, 99]) as n;

insert into app_private.teams (id, church_id, name, leader_member_id, status) values
  (pg_temp.i(60), pg_temp.i(10), 'Louvor', pg_temp.i(4), 'active');

-- O culto 32 não tem líder: líder ausente não pode contar como participação de ninguém
insert into app_private.events
  (id, church_id, title, timezone, planned_start_at, planned_end_at, liturgy_leader_member_id)
select pg_temp.i(n), pg_temp.i(10), n::text, 'America/Sao_Paulo', clock_timestamp() + make_interval(days => n),
  clock_timestamp() + make_interval(days => n, hours => 2), case when n = 30 then pg_temp.i(2) end
from unnest(array[30, 31, 32]) as n;

insert into app_private.assignments (church_id, event_id, team_id, member_id, status) values
  (pg_temp.i(10), pg_temp.i(30), pg_temp.i(60), pg_temp.i(5), 'active'),
  (pg_temp.i(10), pg_temp.i(31), pg_temp.i(60), pg_temp.i(5), 'active'),
  (pg_temp.i(10), pg_temp.i(30), pg_temp.i(60), pg_temp.i(8), 'replaced');

insert into app_private.event_items (id, church_id, event_id, title, item_nature, nominal_leader_member_id) values
  (pg_temp.i(41), pg_temp.i(10), pg_temp.i(31), 'Louvor', 'liturgical', pg_temp.i(9)),
  (pg_temp.i(42), pg_temp.i(10), pg_temp.i(30), 'Som', 'parallel_support', pg_temp.i(11));

select pg_temp.ok('líder do culto, escalado e responsáveis participam só dos próprios cultos',
  pg_temp.participa(2) = '30' and pg_temp.participa(5) = '30,31'
  and pg_temp.participa(9) = '31' and pg_temp.participa(11) = '30');
select pg_temp.ok('administrador, líder de equipe, membro comum e escala substituída não participam',
  (select bool_and(pg_temp.participa(p) = '') from unnest(array[1, 3, 4, 8]) as p));
select pg_temp.ok('todos recebem os mesmos cultos, na mesma ordem, e o campo é sempre verdadeiro ou falso',
  (select bool_and(
     (select string_agg(ev->>'title', ',' order by o) from jsonb_array_elements(l) with ordinality x(ev, o)) = '32,31,30'
     and (select bool_and(jsonb_typeof(ev->'caller_participates') = 'boolean') from jsonb_array_elements(l) ev))
   from (select pg_temp.lista(p) l from unnest(array[1, 2, 3, 4, 5, 8, 9, 11]) as p) s));
select pg_temp.ok('fora do campo novo, a resposta é igual para quem participa e para quem não participa',
  (select jsonb_agg(ev - 'caller_participates') from jsonb_array_elements(pg_temp.lista(5)) ev)
  = (select jsonb_agg(ev - 'caller_participates') from jsonb_array_elements(pg_temp.lista(3)) ev));

select pg_temp.lista(99, '42501');
select pg_temp.lista(5, '42501', 20);
select pg_temp.lista(null, '28000');
select pg_temp.ok('outra igreja e anônimo são recusados, e só authenticated executa',
  has_function_privilege('authenticated', 'public.list_church_events(uuid,text,integer,integer)', 'execute')
  and not has_function_privilege('anon', 'public.list_church_events(uuid,text,integer,integer)', 'execute')
  and not has_function_privilege('service_role', 'public.list_church_events(uuid,text,integer,integer)', 'execute'));

update app_private.assignments set status = 'cancelled' where event_id = pg_temp.i(30) and member_id = pg_temp.i(5);
select pg_temp.ok('sair da escala tira a participação na hora', pg_temp.participa(5) = '31');

rollback;
