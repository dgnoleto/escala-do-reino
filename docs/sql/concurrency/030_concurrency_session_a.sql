-- =============================================================================
-- CONCORRÊNCIA 030 — SESSÃO A (Duas sessões independentes — Conflito P0020)
-- =============================================================================
-- Executar em banco descartável com a migration 030 instalada.
-- Cria fixtures com 2 admins elegíveis (trigger ativo), 2 líderes ativos na
-- lista e 1 evento em version = 1; inicia assign_event_liturgy_leader(v=1),
-- aguarda observar a Sessão B bloqueada pelo próprio PID via pg_blocking_pids,
-- então faz COMMIT e imprime PASS_SESSION_A.
-- =============================================================================

\set ON_ERROR_STOP on

begin;
do $$
declare
  v_church_id uuid := '00000000-0000-4000-8300-000000000001';
  v_admin1_uid uuid := '00000000-0000-4000-8300-000000000011';
  v_admin2_uid uuid := '00000000-0000-4000-8300-000000000012';
  v_admin1_mid uuid := '00000000-0000-4000-8300-000000000021';
  v_admin2_mid uuid := '00000000-0000-4000-8300-000000000022';
  v_lit1_mid uuid := '00000000-0000-4000-8300-000000000031';
  v_lit2_mid uuid := '00000000-0000-4000-8300-000000000032';
  v_event_id uuid := '00000000-0000-4000-8300-000000000041';
  v_now timestamptz := now();
begin
  if exists (select 1 from app_private.churches where id = v_church_id) then
    raise exception 'Base descartável não está limpa para 030_concurrency_session_a.';
  end if;

  insert into auth.users (
    instance_id, id, aud, role, email, encrypted_password,
    email_confirmed_at, raw_app_meta_data, raw_user_meta_data, created_at, updated_at
  ) values
    ('00000000-0000-0000-0000-000000000000', v_admin1_uid, 'authenticated', 'authenticated',
     'conc030.admin1@exemplo.com', 'hash', v_now, '{"provider":"email","providers":["email"]}'::jsonb, '{}'::jsonb, v_now, v_now),
    ('00000000-0000-0000-0000-000000000000', v_admin2_uid, 'authenticated', 'authenticated',
     'conc030.admin2@exemplo.com', 'hash', v_now, '{"provider":"email","providers":["email"]}'::jsonb, '{}'::jsonb, v_now, v_now);

  insert into app_private.churches (id, name, timezone, status, created_by_user_id)
  values (v_church_id, 'Concorrencia 030 Lock', 'America/Sao_Paulo', 'active', v_admin1_uid);

  insert into app_private.members (id, church_id, display_name, status, created_by_user_id) values
    (v_admin1_mid, v_church_id, 'Admin Conc 030 - 1', 'active', v_admin1_uid),
    (v_admin2_mid, v_church_id, 'Admin Conc 030 - 2', 'active', v_admin1_uid),
    (v_lit1_mid, v_church_id, 'Líder Liturgia Conc 1', 'active', v_admin1_uid),
    (v_lit2_mid, v_church_id, 'Líder Liturgia Conc 2', 'active', v_admin1_uid);

  insert into app_private.church_access (
    church_id, user_id, member_id, is_admin, status,
    onboarding_completed_at, granted_by_user_id, granted_at
  ) values
    (v_church_id, v_admin1_uid, v_admin1_mid, true, 'active', v_now, v_admin1_uid, v_now),
    (v_church_id, v_admin2_uid, v_admin2_mid, true, 'active', v_now, v_admin1_uid, v_now);

  insert into app_private.church_liturgy_leaders (church_id, member_id, status, added_by_user_id) values
    (v_church_id, v_lit1_mid, 'active', v_admin1_uid),
    (v_church_id, v_lit2_mid, 'active', v_admin1_uid);

  insert into app_private.events (
    id, church_id, title, event_type, timezone, status,
    planned_start_at, planned_end_at, liturgy_leader_member_id, version
  ) values (
    v_event_id, v_church_id, 'Culto Concorrencia 030', 'Culto', 'America/Sao_Paulo', 'scheduled',
    '2026-12-25T19:00:00-03:00'::timestamptz, '2026-12-25T21:00:00-03:00'::timestamptz, null, 1
  );
end;
$$;
commit;

begin isolation level read committed;
do $$
declare
  v_church_id uuid := '00000000-0000-4000-8300-000000000001';
  v_admin1_uid uuid := '00000000-0000-4000-8300-000000000011';
  v_lit1_mid uuid := '00000000-0000-4000-8300-000000000031';
  v_event_id uuid := '00000000-0000-4000-8300-000000000041';
  v_my_pid integer := pg_backend_pid();
  v_waiter_pid integer;
  v_attempts integer := 0;
begin
  perform set_config('request.jwt.claim.sub', v_admin1_uid::text, true);
  perform set_config('request.jwt.claim.role', 'authenticated', true);
  execute 'set local role authenticated';

  perform * from public.assign_event_liturgy_leader(
    v_church_id,
    '00000000-0000-4000-8300-000000000901'::uuid,
    v_event_id,
    v_lit1_mid,
    1
  );

  execute 'reset role';
  raise notice 'SESSION_A_READY_HOLDING_LOCK pid=% event=%', v_my_pid, v_event_id;

  loop
    select a.pid
      into v_waiter_pid
    from pg_stat_activity as a
    where a.datname = current_database()
      and a.pid <> v_my_pid
      and v_my_pid = any(pg_blocking_pids(a.pid))
    limit 1;

    exit when v_waiter_pid is not null;

    v_attempts := v_attempts + 1;
    if v_attempts > 150 then
      raise exception 'TIMEOUT aguardando Sessao B bloquear no PID %.', v_my_pid;
    end if;
    perform pg_sleep(0.2);
  end loop;

  raise notice 'WAIT_OBSERVED session_b_pid=% blocked_by_pid=%', v_waiter_pid, v_my_pid;
end;
$$;
commit;

do $$
begin
  raise notice 'PASS_SESSION_A';
end;
$$;
