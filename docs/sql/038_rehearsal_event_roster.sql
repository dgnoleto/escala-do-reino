-- ==============================================================================
-- 038_rehearsal_event_roster.sql
-- Ensaio da migração 038 (Issue #31). Só em banco descartável escala_rehearsal_*,
-- depois de aplicar a 038. Dados fictícios. Termina em ROLLBACK, inclusive quando dá certo.
--
--   psql -X -v ON_ERROR_STOP=1 -d escala_rehearsal_<nome> -f docs/sql/038_rehearsal_event_roster.sql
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
$$ select ('03800000-0000-4000-8000-' || lpad(n::text, 12, '0'))::uuid $$;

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

-- 1 admin, 2 líder do culto 30, 3 membro comum, 4 líder do Louvor, 5 e 6 integrantes do Louvor,
-- 7 líder da Mídia, 8 responsável pela etapa 41, 99 admin da igreja B
insert into auth.users (id, email, email_confirmed_at)
select pg_temp.i(n), 'u' || n || '@exemplo.com', clock_timestamp() from unnest(array[1, 2, 3, 4, 5, 6, 7, 8, 99]) as n;

insert into app_private.churches (id, name, timezone, default_duration_policy, status) values
  (pg_temp.i(10), 'Igreja A', 'America/Sao_Paulo', 'warn', 'active'),
  (pg_temp.i(20), 'Igreja B', 'America/Sao_Paulo', 'warn', 'active');

insert into app_private.members (id, church_id, display_name, created_by_user_id, status)
select pg_temp.i(n), pg_temp.i(case when n = 99 then 20 else 10 end), 'Pessoa ' || n, pg_temp.i(n), 'active'
from unnest(array[1, 2, 3, 4, 5, 6, 7, 8, 99]) as n;

insert into app_private.church_access
  (church_id, user_id, member_id, is_admin, status, granted_by_user_id, onboarding_completed_at)
select pg_temp.i(case when n = 99 then 20 else 10 end), pg_temp.i(n), pg_temp.i(n), n in (1, 99), 'active',
  pg_temp.i(1), clock_timestamp()
from unnest(array[1, 2, 3, 4, 5, 6, 7, 8, 99]) as n;

insert into app_private.teams (id, church_id, name, leader_member_id, status) values
  (pg_temp.i(60), pg_temp.i(10), 'Louvor', pg_temp.i(4), 'active'),
  (pg_temp.i(61), pg_temp.i(10), 'Mídia', pg_temp.i(7), 'active');

insert into app_private.team_memberships (church_id, team_id, member_id, status)
select pg_temp.i(10), pg_temp.i(t), pg_temp.i(m), 'active'
from (values (60, 4), (60, 5), (60, 6), (61, 5), (61, 7)) as v(t, m);

insert into app_private.team_roles (id, church_id, team_id, name) values
  (pg_temp.i(70), pg_temp.i(10), pg_temp.i(60), 'Canto'),
  (pg_temp.i(71), pg_temp.i(10), pg_temp.i(60), 'Dança');
insert into app_private.member_qualifications (church_id, member_id, team_id, team_role_id) values
  (pg_temp.i(10), pg_temp.i(5), pg_temp.i(60), pg_temp.i(70));

-- 30: 19h às 21h. 31: 21h às 22h, encostado no 30. 32: 20h às 22h, sobre o 30.
insert into app_private.events
  (id, church_id, title, timezone, planned_start_at, planned_end_at, liturgy_leader_member_id)
select pg_temp.i(n), pg_temp.i(10), 'Culto ' || n, 'America/Sao_Paulo',
  ('2030-01-06 ' || ini || ':00-03')::timestamptz, ('2030-01-06 ' || fim || ':00-03')::timestamptz,
  case when n = 30 then pg_temp.i(2) end
from (values (30, '19:00', '21:00'), (31, '21:00', '22:00'), (32, '20:00', '22:00')) as v(n, ini, fim);

-- No culto 30: etapas 41 (10 min) e 42 e apoio 43, com a mesma posição 1 da etapa 41
insert into app_private.event_items
  (id, church_id, event_id, title, item_nature, sequence_order, planned_duration_seconds, prep_required_minutes, nominal_leader_member_id) values
  (pg_temp.i(41), pg_temp.i(10), pg_temp.i(30), 'Louvor', 'liturgical', 1, 600, 0, pg_temp.i(8)),
  (pg_temp.i(42), pg_temp.i(10), pg_temp.i(30), 'Ofertório', 'liturgical', 2, 600, 0, null),
  (pg_temp.i(43), pg_temp.i(10), pg_temp.i(30), 'Transmissão', 'parallel_support', 1, 7200, 30, null),
  (pg_temp.i(44), pg_temp.i(10), pg_temp.i(31), 'Abertura', 'liturgical', 1, 600, 0, null),
  (pg_temp.i(45), pg_temp.i(10), pg_temp.i(31), 'Som', 'parallel_support', 1, 3600, 0, null),
  (pg_temp.i(46), pg_temp.i(10), pg_temp.i(32), 'Abertura', 'liturgical', 1, 600, 0, null);

create function pg_temp.escala(quem integer, culto integer, item integer, equipe integer, pessoa integer,
  expected text default '00000', funcao integer default null, cmd uuid default gen_random_uuid(), church integer default 10)
returns uuid language sql as $$
  select (pg_temp.r(quem, format(
    'select to_jsonb(r) from public.assign_event_participant(%L, %L, %L, %L, %L, %L, %L) r',
    pg_temp.i(church), cmd, pg_temp.i(culto), pg_temp.i(equipe), pg_temp.i(pessoa), pg_temp.i(item), pg_temp.i(funcao)),
    expected)->>'result_entity_id')::uuid
$$;
create function pg_temp.retira(quem integer, escala uuid, expected text default '00000',
  cmd uuid default gen_random_uuid(), church integer default 10)
returns jsonb language sql as $$
  select pg_temp.r(quem, format('select to_jsonb(r) from public.remove_event_participant(%L, %L, %L) r',
    pg_temp.i(church), cmd, escala), expected)
$$;
create function pg_temp.lista(quem integer, culto integer default 30, church integer default 10) returns jsonb language sql as $$
  select pg_temp.r(quem, format('select assignments from public.list_event_assignments(%L, %L)', pg_temp.i(church), pg_temp.i(culto)))
$$;
create function pg_temp.candidatos(quem integer, item integer, equipe integer, expected text default '00000',
  culto integer default 30, church integer default 10) returns jsonb language sql as $$
  select pg_temp.r(quem, format('select to_jsonb(r) from public.list_event_item_candidates(%L, %L, %L, %L) r',
    pg_temp.i(church), pg_temp.i(culto), pg_temp.i(item), pg_temp.i(equipe)), expected)
$$;
create function pg_temp.conflitos(lista jsonb, pessoa integer) returns jsonb language sql as $$
  select c->'conflicts' from jsonb_array_elements(lista->'candidates') as c where c->>'member_id' = pg_temp.i(pessoa)::text
$$;

-- CA01: quem escala
select pg_temp.escala(p, 30, 41, 60, 5, '42501') from unnest(array[2, 3, 5, 7, 8]) as p;
select pg_temp.candidatos(p, 41, 60, '42501') from unnest(array[2, 3, 5, 7, 8]) as p;
select pg_temp.escala(99, 30, 41, 60, 5, '42501');
select pg_temp.candidatos(99, 41, 60, '42501', 30, 20);
select pg_temp.candidatos(null, 41, 60, '28000');
select pg_temp.candidatos(4, 44, 60, 'P0002');
select pg_temp.ok('só o líder da equipe e o administrador escalam e consultam candidatos', true);
select pg_temp.escala(4, 30, 41, 60, 7, 'P0020');
select pg_temp.ok('quem não integra a equipe não é escalado', true);

select pg_temp.ok('candidatos: integrantes ativos, com funções e aptidões, sem ninguém escalado por isso',
  (select jsonb_array_length(c->'candidates') = 3 and jsonb_array_length(c->'roles') = 2
     and jsonb_path_exists(c, '$.candidates[*] ? (@.name == "Pessoa 5").qualified_role_ids[0]')
     and not jsonb_path_exists(c, '$.candidates[*] ? (@.name == "Pessoa 6").qualified_role_ids[0]')
     and not jsonb_path_exists(c, '$.candidates[*].conflicts[0]')
   from pg_temp.candidatos(4, 41, 60) as c)
  and (select count(*) = 0 from app_private.assignments));

-- Aptidão orienta, sem bloquear
create temp table t as select pg_temp.escala(4, 30, 41, 60, 6, '00000', 70) as seis;
select pg_temp.ok('pessoa da equipe sem aptidão pode ser escalada', (select seis is not null from t));

-- CA02: uma função por pessoa na mesma etapa; outra etapa em sequência é permitida
alter table t add column cinco uuid;
update t set cinco = pg_temp.escala(1, 30, 41, 60, 5, '00000', 71, pg_temp.i(900));
select pg_temp.escala(4, 30, 41, 60, 5, 'P0020', 70);
select pg_temp.ok('quem dança no louvor não canta no mesmo louvor', true);
select pg_temp.ok('repetir o mesmo comando devolve a mesma escala',
  pg_temp.escala(1, 30, 41, 60, 5, '00000', 71, pg_temp.i(900)) = (select cinco from t));
select pg_temp.ok('etapa seguinte, sem incompatibilidade, é permitida',
  pg_temp.escala(4, 30, 42, 60, 5) is not null);

-- CA03 e CA04: o apoio ocupa da preparação ao fim do culto, e o impedimento é explicado
select pg_temp.escala(7, 30, 43, 61, 5, 'P0020');
select pg_temp.ok('o impedimento diz etapa, culto, horário da etapa, equipe e liderança',
  pg_temp.conflitos(pg_temp.candidatos(7, 43, 61), 5) = jsonb_build_array(
    '"Louvor" em "Culto 30", das 06/01 19:00 às 19:10 (equipe Louvor, liderança: Pessoa 4)',
    '"Ofertório" em "Culto 30", das 06/01 19:10 às 19:20 (equipe Louvor, liderança: Pessoa 4)'));
select pg_temp.ok('há candidato sem conflito para o mesmo apoio',
  pg_temp.conflitos(pg_temp.candidatos(7, 43, 61), 7) = '[]'::jsonb);
select pg_temp.escala(7, 30, 43, 61, 7);

-- Entre cultos: sobrepostos conflitam, encostados não, e a preparação do apoio conta
select pg_temp.escala(4, 32, 46, 60, 6, 'P0020');
alter table t add column seis31 uuid;
update t set seis31 = pg_temp.escala(4, 31, 44, 60, 6);
select pg_temp.ok('culto sobreposto é recusado; culto que só encosta é permitido', (select seis31 is not null from t));
select pg_temp.escala(7, 31, 45, 61, 7);
select pg_temp.ok('apoio sem preparação no culto seguinte é permitido', true);

-- CA05: mudar a programação mostra o conflito, sem trocar ninguém
select pg_temp.ok('antes da mudança não há conflito na escala', not jsonb_path_exists(pg_temp.lista(1), '$[*].conflicts[0]'));
update app_private.event_items set prep_required_minutes = 30 where id = pg_temp.i(45);
select pg_temp.ok('a preparação nova aparece como conflito nos dois cultos e a escala continua igual',
  (select bool_and(jsonb_path_exists(pg_temp.lista(1, c), '$[*] ? (@.member_name == "Pessoa 7").conflicts[0]')) from unnest(array[30, 31]) as c)
  and (select count(*) = 2 from app_private.assignments where member_id = pg_temp.i(7) and status = 'active'));

-- Privacidade da leitura
select pg_temp.ok('administração, líder do evento e líderes de equipe veem a escala inteira',
  (select bool_and(jsonb_array_length(pg_temp.lista(p)) = 4) from unnest(array[1, 2, 4, 7]) as p));
select pg_temp.ok('escalado vê só a própria participação, sem conflitos',
  (select jsonb_array_length(l) = 2 and not jsonb_path_exists(l, '$[*] ? (@.member_name != "Pessoa 5")')
     and not jsonb_path_exists(l, '$[*].conflicts[0]') from pg_temp.lista(5) as l));
select pg_temp.ok('responsável pela etapa vê as pessoas dela', (select jsonb_array_length(l) = 2
  and not jsonb_path_exists(l, '$[*] ? (@.item_title != "Louvor")') from pg_temp.lista(8) as l));
select pg_temp.ok('membro comum não recebe a escala de ninguém', pg_temp.lista(3) = '[]'::jsonb);

-- Retirar
select pg_temp.retira(p, (select cinco from t), '42501') from unnest(array[2, 3, 5, 7, 8]) as p;
select pg_temp.retira(99, (select cinco from t), '42501');
select pg_temp.retira(99, (select cinco from t), 'P0002', gen_random_uuid(), 20);
select pg_temp.ok('só o líder da equipe e o administrador retiram', true);
select pg_temp.retira(4, (select cinco from t), '00000', pg_temp.i(901));
select pg_temp.ok('retirar apaga a escala e repetir o comando devolve o mesmo recibo',
  pg_temp.retira(4, (select cinco from t), '00000', pg_temp.i(901))->>'result_entity_id' = (select cinco::text from t)
  and not exists (select 1 from app_private.assignments where id = (select cinco from t)));
select pg_temp.retira(4, (select cinco from t), 'P0002');
select pg_temp.ok('a auditoria guarda a escala apagada', exists (
  select 1 from app_private.audit_entries where action = 'remove_event_participant' and target_id = (select cinco from t)
    and details->>'member_id' = pg_temp.i(5)::text));

-- Repetir comando exige a autoridade atual: o líder que perdeu a equipe não recebe o recibo, nem como líder do evento
create temp table repete (rotulo text, comando text);
insert into repete values
  ('escalar', format('select to_jsonb(r) from public.assign_event_participant(%L, %L, %L, %L, %L, %L) r',
    pg_temp.i(10), pg_temp.i(902), pg_temp.i(30), pg_temp.i(60), pg_temp.i(4), pg_temp.i(42))),
  ('retirar', format('select to_jsonb(r) from public.remove_event_participant(%L, %L, %L) r',
    pg_temp.i(10), pg_temp.i(901), (select cinco from t)));
select pg_temp.r(4, comando) from repete;
update app_private.events set liturgy_leader_member_id = pg_temp.i(4) where id = pg_temp.i(30);
update app_private.teams set leader_member_id = pg_temp.i(6) where id = pg_temp.i(60);
select pg_temp.r(4, comando, '42501') from repete;
update app_private.teams set leader_member_id = pg_temp.i(4), status = 'inactive' where id = pg_temp.i(60);
select pg_temp.r(4, comando, '42501') from repete;
select pg_temp.retira(4, (select id from app_private.assignments where item_id = pg_temp.i(42) and member_id = pg_temp.i(4)), '42501');
update app_private.teams set status = 'active' where id = pg_temp.i(60);
select pg_temp.ok('quem continua autorizado recebe o recibo na repetição',
  (select bool_and(pg_temp.r(p, comando) is not null) from repete, unnest(array[4]) as p));
update app_private.event_items set status = 'in_progress' where id = pg_temp.i(42);
select pg_temp.ok('com a etapa em andamento, a repetição segue o líder do evento',
  pg_temp.r(4, (select comando from repete where rotulo = 'escalar')) is not null);
-- Nos estados em que a operação nova é recusada, a repetição também é, mesmo para o líder do evento
update app_private.teams set leader_member_id = pg_temp.i(6) where id = pg_temp.i(60);
do $$
declare v_status text;
begin
  foreach v_status in array array['completed', 'cancelled'] loop
    begin
      update app_private.event_items set status = v_status where id = pg_temp.i(42);
      perform pg_temp.r(4, (select comando from repete where rotulo = 'escalar'), '42501');
      update app_private.event_items set status = 'in_progress' where id = pg_temp.i(42);
      update app_private.events set status = v_status where id = pg_temp.i(30);
      perform pg_temp.r(4, (select comando from repete where rotulo = 'escalar'), '42501');
      raise exception using errcode = 'ZZ001';
    exception when sqlstate 'ZZ001' then null;
    end;
  end loop;
end $$;
select pg_temp.ok('etapa ou culto encerrado ou cancelado: a repetição é recusada', true);
update app_private.teams set leader_member_id = pg_temp.i(4) where id = pg_temp.i(60);
update app_private.events set liturgy_leader_member_id = pg_temp.i(2) where id = pg_temp.i(30);
select pg_temp.r(4, (select comando from repete where rotulo = 'escalar'), '42501');
update app_private.event_items set status = 'pending' where id = pg_temp.i(42);

-- Equipe inativa: a administração não repete a inclusão, mas continua podendo retirar
create temp table adm as select pg_temp.escala(1, 30, 42, 60, 6, '00000', null, pg_temp.i(904)) as id;
update app_private.teams set status = 'inactive' where id = pg_temp.i(60);
select pg_temp.escala(1, 30, 42, 60, 6, '42501', null, pg_temp.i(904));
select pg_temp.ok('equipe inativa: a administração retira e recebe o recibo na repetição',
  pg_temp.retira(1, (select id from adm), '00000', pg_temp.i(905)) is not null
  and pg_temp.retira(1, (select id from adm), '00000', pg_temp.i(905)) is not null);
update app_private.teams set status = 'active' where id = pg_temp.i(60);

-- Substituir também não exige aptidão, e retirar a substituta leva a substituída junto
alter table t add column troca uuid, add column cmd_troca text;
update app_private.assignments set notes = repeat('ã', 1700) where id = (select seis from t);
update t set cmd_troca = format('select to_jsonb(r) from public.replace_event_participant(%L, %L, %L, %L, %L, %L) r',
  pg_temp.i(10), pg_temp.i(903), seis, pg_temp.i(4), 'Viagem', repeat('é', 1700));
update t set troca = (pg_temp.r(4, cmd_troca)->>'result_entity_id')::uuid;
select pg_temp.retira(4, (select seis from t), 'P0020');
select pg_temp.retira(4, (select troca from t));
select pg_temp.ok('a auditoria guarda a cadeia inteira, com observações longas, ligações e datas',
  (select count(*) filter (where details ? 'notes' and char_length(details->>'notes') = 1700) = 2
      and count(*) filter (where details->>'replacement_assignment_id' = t.troca::text and details ? 'updated_at') = 1
      and count(*) filter (where details->>'replaced_assignment_id' = t.seis::text) = 1
   from app_private.audit_entries, t where action = 'remove_event_participant' and target_id in (t.seis, t.troca)));
select pg_temp.ok('repetir a substituição depois da retirada devolve o recibo a quem lidera a equipe',
  pg_temp.r(4, (select cmd_troca from t))->>'result_entity_id' = (select troca::text from t));
update app_private.teams set leader_member_id = pg_temp.i(6) where id = pg_temp.i(60);
select pg_temp.r(4, (select cmd_troca from t), '42501');
update app_private.teams set leader_member_id = pg_temp.i(4) where id = pg_temp.i(60);
select pg_temp.ok('etapa sem escala nenhuma volta a poder ser excluída',
  not exists (select 1 from app_private.assignments where item_id = pg_temp.i(41))
  and pg_temp.r(1, format('select to_jsonb(r) from public.remove_event_item(%L, %L, %L, %L, %L) r', pg_temp.i(10),
    gen_random_uuid(), pg_temp.i(30), pg_temp.i(41), (select updated_at from app_private.event_items where id = pg_temp.i(41)))) is not null);

-- Depois de começar, não se retira
update app_private.events set status = 'in_progress' where id = pg_temp.i(31);
select pg_temp.retira(p, (select seis31 from t), 'P0020') from unnest(array[1, 4]) as p;
select pg_temp.ok('com o culto em andamento, ninguém retira', true);

select pg_temp.ok('privilégios: authenticated só nas funções públicas; a regra interna não é exposta',
  (select bool_and(has_function_privilege('authenticated', f, 'execute') and not has_function_privilege('anon', f, 'execute'))
   from unnest(array[
     'public.assign_event_participant(uuid,uuid,uuid,uuid,uuid,uuid,uuid,text)',
     'public.replace_event_participant(uuid,uuid,uuid,uuid,text,text)',
     'public.list_event_assignments(uuid,uuid)',
     'public.list_event_item_candidates(uuid,uuid,uuid,uuid)',
     'public.remove_event_participant(uuid,uuid,uuid)']) as f)
  and not has_function_privilege('authenticated', 'app_private.assignment_conflicts(uuid,uuid,uuid,uuid,uuid)', 'execute')
  and not has_function_privilege('authenticated', 'app_private.can_change_roster(uuid,uuid,uuid,uuid,uuid,boolean)', 'execute'));

rollback;
