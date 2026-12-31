-- ==============================================================================
-- 036_rehearsal_event_item_musics.sql
-- Ensaio da migração 036 (Issue #218). Só em banco descartável escala_rehearsal_*,
-- depois de aplicar a 036. Dados fictícios. Termina em ROLLBACK, inclusive quando dá certo.
--
--   psql -X -v ON_ERROR_STOP=1 -d escala_rehearsal_<nome> -f docs/sql/036_rehearsal_event_item_musics.sql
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
$$ select ('03600000-0000-4000-8000-' || lpad(n::text, 12, '0'))::uuid $$;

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

create function pg_temp.music(n integer, extra jsonb default '{}'::jsonb) returns jsonb language sql as
$$ select jsonb_build_object('id', pg_temp.i(n), 'name', 'Música ' || n) || extra $$;

insert into auth.users (id, email, email_confirmed_at)
select pg_temp.i(n), 'u' || n || '@exemplo.com', clock_timestamp() from unnest(array[1, 2, 3, 99]) as n;

insert into app_private.churches (id, name, timezone, default_duration_policy, status) values
  (pg_temp.i(10), 'Igreja A', 'America/Sao_Paulo', 'warn', 'active'),
  (pg_temp.i(20), 'Igreja B', 'America/Sao_Paulo', 'warn', 'active');

insert into app_private.members (id, church_id, display_name, created_by_user_id, status) values
  (pg_temp.i(1), pg_temp.i(10), 'Administrador', pg_temp.i(1), 'active'),
  (pg_temp.i(2), pg_temp.i(10), 'Líder da liturgia', pg_temp.i(1), 'active'),
  (pg_temp.i(3), pg_temp.i(10), 'Membro comum', pg_temp.i(1), 'active'),
  (pg_temp.i(99), pg_temp.i(20), 'Administrador B', pg_temp.i(99), 'active');

insert into app_private.church_access
  (church_id, user_id, member_id, is_admin, status, granted_by_user_id, onboarding_completed_at) values
  (pg_temp.i(10), pg_temp.i(1), pg_temp.i(1), true, 'active', pg_temp.i(1), clock_timestamp()),
  (pg_temp.i(10), pg_temp.i(2), pg_temp.i(2), false, 'active', pg_temp.i(1), clock_timestamp()),
  (pg_temp.i(10), pg_temp.i(3), pg_temp.i(3), false, 'active', pg_temp.i(1), clock_timestamp()),
  (pg_temp.i(20), pg_temp.i(99), pg_temp.i(99), true, 'active', pg_temp.i(99), clock_timestamp());

insert into app_private.events
  (id, church_id, title, timezone, planned_start_at, planned_end_at, liturgy_leader_member_id) values
  (pg_temp.i(30), pg_temp.i(10), 'Culto', 'America/Sao_Paulo', clock_timestamp() + interval '7 days',
   clock_timestamp() + interval '7 days 2 hours', pg_temp.i(2));

insert into app_private.event_items (id, church_id, event_id, title, item_nature, sequence_order, updated_at) values
  (pg_temp.i(41), pg_temp.i(10), pg_temp.i(30), 'Louvor', 'liturgical', 1, '2026-01-01 00:00:00+00'),
  (pg_temp.i(42), pg_temp.i(10), pg_temp.i(30), 'Palavra', 'liturgical', 2, '2026-01-01 00:00:00+00'),
  (pg_temp.i(43), pg_temp.i(10), pg_temp.i(30), 'Som', 'parallel_support', 1, '2026-01-01 00:00:00+00');

-- Monta a chamada. O padrão de "expected" é o updated_at atual da etapa.
create function pg_temp.q(
  item integer, musics jsonb, church integer default 10,
  cmd uuid default gen_random_uuid(), expected timestamptz default null
) returns text language sql as $$
  select format('select to_jsonb(r) from public.set_event_item_musics(%L, %L, %L, %L, %L, %L) r',
    pg_temp.i(church), cmd, pg_temp.i(30), pg_temp.i(item), musics,
    coalesce(expected, (select updated_at from app_private.event_items where id = pg_temp.i(item))))
$$;

create function pg_temp.saved(item integer) returns jsonb language sql as $$
  select x.value->'musics'
  from jsonb_array_elements(pg_temp.r(1, format(
    'select to_jsonb(r)->''items'' from public.get_event_program(%L, %L) r', pg_temp.i(10), pg_temp.i(30)))) as x(value)
  where x.value->>'id' = pg_temp.i(item)::text
$$;

create function pg_temp.ok(label text, cond boolean) returns void language plpgsql as $$
begin
  if cond is not true then raise exception 'FALHOU: %', label; end if;
  raise notice 'ok: %', label;
end $$;

-- As asserções ficam em comandos separados porque updated_at usa a hora do comando.
select pg_temp.ok('etapa nasce sem músicas', pg_temp.saved(41) = '[]');

-- CA01 e CA08
select pg_temp.r(1, pg_temp.q(41, jsonb_build_array(
  pg_temp.music(51, '{"artist":" Isaías Saad ","key":"G","youtube_url":"https://youtu.be/dQw4w9WgXcQ","notes":"Entrar suave","outra":"x"}'),
  pg_temp.music(52, '{"key":""}'), pg_temp.music(53))));
select pg_temp.ok('CA01: grava todos os dados, limpa espaços e ignora chave desconhecida',
  pg_temp.saved(41)->0 = pg_temp.music(51, '{"artist":"Isaías Saad","key":"G","youtube_url":"https://youtu.be/dQw4w9WgXcQ","notes":"Entrar suave"}'));
select pg_temp.ok('CA08: tom é opcional', jsonb_typeof(pg_temp.saved(41)->1->'key') = 'null');

-- CA02
select pg_temp.r(1, format('select to_jsonb(r) from public.reorder_event_items(%L, %L, %L, %L::uuid[]) r',
  pg_temp.i(10), gen_random_uuid(), pg_temp.i(30), array[pg_temp.i(42), pg_temp.i(41)]));
select pg_temp.r(1, format(
  'select to_jsonb(r) from public.update_event_item(%L, %L, %L, %L, %L, 600, 0, null, null, %L) r',
  pg_temp.i(10), gen_random_uuid(), pg_temp.i(30), pg_temp.i(41), 'Louvor editado',
  (select updated_at from app_private.event_items where id = pg_temp.i(41))));
select pg_temp.ok('CA02: reordenar e editar a etapa preservam as músicas',
  jsonb_array_length(pg_temp.saved(41)) = 3 and pg_temp.saved(42) = '[]');

-- CA03, pelo líder da liturgia
select pg_temp.r(2, pg_temp.q(41, jsonb_build_array(pg_temp.music(53), pg_temp.music(51))));
select pg_temp.ok('CA03: exclui e reordena',
  (select array_agg(x.value->>'name' order by x.ord) from jsonb_array_elements(pg_temp.saved(41)) with ordinality as x(value, ord))
  = array['Música 53', 'Música 51']);

-- CA05
select pg_temp.r(3, pg_temp.q(41, '[]'), '42501');
select pg_temp.r(99, pg_temp.q(41, '[]'), '42501');
select pg_temp.r(99, pg_temp.q(41, '[]', 20), 'P0002');
select pg_temp.r(null, pg_temp.q(41, '[]'), '28000');
select pg_temp.ok('CA05: membro comum, outra igreja e anônimo são recusados', jsonb_array_length(pg_temp.saved(41)) = 2);
select pg_temp.ok('CA05: só authenticated executa',
  has_function_privilege('authenticated', 'public.set_event_item_musics(uuid,uuid,uuid,uuid,jsonb,timestamptz)', 'execute')
  and not has_function_privilege('anon', 'public.set_event_item_musics(uuid,uuid,uuid,uuid,jsonb,timestamptz)', 'execute'));

-- CA07 e repetição do mesmo comando
select pg_temp.r(1, pg_temp.q(41, '[]', 10, gen_random_uuid(), '2026-01-01 00:00:00+00'), '40001');
select pg_temp.ok('CA07: quem tem a versão antiga é recusado e nada se perde', jsonb_array_length(pg_temp.saved(41)) = 2);

create temp table replay as
select pg_temp.q(41, jsonb_build_array(pg_temp.music(54)), 10, pg_temp.i(700)) as q;
select pg_temp.r(1, q) from replay;
select pg_temp.r(1, q) from replay;
select pg_temp.ok('repetir o mesmo comando não grava de novo',
  (select count(*) from app_private.audit_entries where details->>'command_id' = pg_temp.i(700)::text) = 1);
select pg_temp.r(1, pg_temp.q(41, '[]', 10, pg_temp.i(700)), '23505');

-- Dados inválidos
select pg_temp.r(1, pg_temp.q(41, v), '22000') from unnest(array[
  '{}'::jsonb, '["x"]'::jsonb,
  jsonb_build_array(pg_temp.music(1, '{"name":"  "}')),
  jsonb_build_array(pg_temp.music(1, '{"id":"m-1"}')),
  jsonb_build_array(pg_temp.music(1), pg_temp.music(1)),
  jsonb_build_array(pg_temp.music(1, '{"name":{"a":1}}')),
  jsonb_build_array(pg_temp.music(1, '{"name":123}')),
  jsonb_build_array(pg_temp.music(1, '{"notes":["a"]}')),
  jsonb_build_array(pg_temp.music(1, jsonb_build_object('notes', repeat('a', 501)))),
  (select jsonb_agg(pg_temp.music(n)) from generate_series(1, 31) as n)
]) as v;
select pg_temp.r(1, pg_temp.q(41, jsonb_build_array(pg_temp.music(1, jsonb_build_object('youtube_url', v)))), '22000')
from unnest(array[
  'javascript:alert(1)', 'http://www.youtube.com/watch?v=dQw4w9WgXcQ', 'https://exemplo.com/watch?v=dQw4w9WgXcQ',
  'https://youtube.com.exemplo.com/watch?v=dQw4w9WgXcQ', 'https://youtube.com@exemplo.com/watch?v=dQw4w9WgXcQ',
  'https://exemplo.com/https://youtu.be/dQw4w9WgXcQ', 'https://www.youtube.com/', 'https://www.youtube.com/watch?v=curto',
  'https://youtu.be/dQw4w9WgXcQlongo', 'https://youtu.be/dQw4w9WgXcQ?a=1 b', 'https://youtu.be/', 'https://'
]) as v;
select pg_temp.r(1, pg_temp.q(43, '[]'), '22000');
select pg_temp.ok('dados inválidos e apoio paralelo são recusados', jsonb_array_length(pg_temp.saved(41)) = 1);

select pg_temp.r(1, pg_temp.q(41, jsonb_build_array(pg_temp.music(1, jsonb_build_object('youtube_url', v)))))
from unnest(array[
  'https://www.youtube.com/watch?v=dQw4w9WgXcQ', 'https://m.youtube.com/watch?app=desktop&v=dQw4w9WgXcQ&t=10s',
  'https://music.youtube.com/watch?v=dQw4w9WgXcQ', 'https://youtube.com/shorts/dQw4w9WgXcQ?si=x',
  'https://www.youtube.com/live/dQw4w9WgXcQ', 'https://youtu.be/dQw4w9WgXcQ?si=abc'
]) as v;
select pg_temp.ok('formatos comuns de link do YouTube são aceitos',
  pg_temp.saved(41)->0->>'youtube_url' like 'https://%');

-- Lista no limite: a auditoria aceita até 4096 bytes
select pg_temp.r(1, pg_temp.q(42, (select jsonb_agg(pg_temp.music(n, jsonb_build_object(
  'name', repeat('a', 200), 'artist', repeat('b', 200), 'notes', repeat('c', 500)))) from generate_series(1, 30) as n)));
select pg_temp.ok('30 músicas no tamanho máximo são gravadas', jsonb_array_length(pg_temp.saved(42)) = 30);

-- CA06
update app_private.event_items set status = 'in_progress', actual_start_at = clock_timestamp() where id = pg_temp.i(41);
select pg_temp.r(1, pg_temp.q(41, '[]'), 'P0020');
update app_private.events set program_status = 'published' where id = pg_temp.i(30);
select pg_temp.r(1, pg_temp.q(42, '[]'), 'P0020');
update app_private.events set program_status = 'draft', status = 'completed',
  actual_start_at = clock_timestamp(), actual_end_at = clock_timestamp() + interval '1 hour' where id = pg_temp.i(30);
select pg_temp.r(1, pg_temp.q(42, '[]'), 'P0020');
select pg_temp.ok('CA06: etapa iniciada, programa publicado ou culto encerrado não mudam',
  (select sum(jsonb_array_length(musics)) from app_private.event_items) = 31);

rollback;
