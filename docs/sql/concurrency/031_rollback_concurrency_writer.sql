-- =============================================================================
-- ENSAIO DE ROLLBACK CONCORRENTE 031 — SESSÃO ESCRITORA (R3a / R3b / 40P01)
-- =============================================================================
-- PARTE D — PREPARADO, PENDENTE DE AUTORIZAÇÃO EXPRESSA DO RESPONSÁVEL PARA
-- CRIAÇÃO DE BASE DESCARTÁVEL NO LABORATÓRIO. NÃO EXECUTAR EM TESTE NEM PILOTO.
--
-- Uso previsto após autorização (em base descartável limpa com 031 instalada):
--   - Cenário R3a (espera seguida de P0001): -v hold_seconds=2
--   - Cenário R3b (timeout 55P03):           -v hold_seconds=7
--
-- Sessão A (este arquivo) executa update_church_member_admin, aguarda observar
-- a Sessão B (executando 031_rollback_update_church_member_admin.sql) bloqueada
-- via pg_blocking_pids, segura pelo tempo definido e faz COMMIT.
-- Registrar no relatório se Sessão B retornou P0001 (R3a), 55P03 (R3b) e se
-- ocorreu qualquer 40P01 (deadlock).
-- =============================================================================

\set ON_ERROR_STOP on
set application_name = 'escala_rb_031_writer';

-- 1. Fixture isolada mínima (COMMIT para ficar visível antes do rollback)
begin;
do $$
declare
  v_church_id uuid := '00000000-0000-4000-8311-000000000001';
  v_admin1_uid uuid := '00000000-0000-4000-8311-000000000011';
  v_admin2_uid uuid := '00000000-0000-4000-8311-000000000012';
  v_admin1_mid uuid := '00000000-0000-4000-8311-000000000021';
  v_admin2_mid uuid := '00000000-0000-4000-8311-000000000022';
  v_target_mid uuid := '00000000-0000-4000-8311-000000000031';
  v_now timestamptz := clock_timestamp();
begin
  if exists (select 1 from app_private.churches where id = v_church_id) then
    raise exception 'Base descartável não está limpa para 031_rollback_concurrency_writer.';
  end if;

  insert into auth.users (
    instance_id, id, aud, role, email, encrypted_password,
    email_confirmed_at, raw_app_meta_data, raw_user_meta_data, created_at, updated_at
  ) values
    ('00000000-0000-0000-0000-000000000000', v_admin1_uid, 'authenticated', 'authenticated',
     'rb031.admin1@exemplo.com', 'hash', v_now, '{"provider":"email","providers":["email"]}'::jsonb, '{}'::jsonb, v_now, v_now),
    ('00000000-0000-0000-0000-000000000000', v_admin2_uid, 'authenticated', 'authenticated',
     'rb031.admin2@exemplo.com', 'hash', v_now, '{"provider":"email","providers":["email"]}'::jsonb, '{}'::jsonb, v_now, v_now);

  insert into app_private.churches (id, name, timezone, default_duration_policy, status)
  values (v_church_id, 'Rollback Conc 031', 'America/Sao_Paulo', 'warn', 'active');

  insert into app_private.members (id, church_id, display_name, contact_email, status, created_by_user_id) values
    (v_admin1_mid, v_church_id, 'Admin RB 031 - 1', null, 'active', v_admin1_uid),
    (v_admin2_mid, v_church_id, 'Admin RB 031 - 2', null, 'active', v_admin1_uid),
    (v_target_mid, v_church_id, 'Alvo RB 031', null, 'active', v_admin1_uid);

  insert into app_private.church_access (
    church_id, user_id, member_id, is_admin, status,
    onboarding_completed_at, granted_by_user_id, granted_at
  ) values
    (v_church_id, v_admin1_uid, v_admin1_mid, true, 'active', v_now, v_admin1_uid, v_now),
    (v_church_id, v_admin2_uid, v_admin2_mid, true, 'active', v_now, v_admin1_uid, v_now);
end;
$$;
commit;

-- 2. Escritor abre transação, grava dado dependente e aguarda sessão de rollback bloquear
begin isolation level read committed;
do $$
declare
  v_church_id uuid := '00000000-0000-4000-8311-000000000001';
  v_admin1_uid uuid := '00000000-0000-4000-8311-000000000011';
  v_target_mid uuid := '00000000-0000-4000-8311-000000000031';
  v_ver text;
  v_my_pid integer := pg_backend_pid();
  v_rb_pid integer;
  v_lock_mode text;
  v_lock_rel text;
  v_attempts integer := 0;
  v_hold_sec numeric := coalesce(nullif(current_setting('escala.hold_seconds', true), ''), '2')::numeric;
begin
  select to_char(updated_at at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US"Z"')
    into v_ver
  from app_private.members
  where id = v_target_mid;

  perform set_config('request.jwt.claim.sub', v_admin1_uid::text, true);
  perform set_config('request.jwt.claim.role', 'authenticated', true);
  execute 'set local role authenticated';

  perform * from public.update_church_member_admin(
    p_church_id => v_church_id,
    p_command_id => '00000000-0000-4000-8311-000000000901'::uuid,
    p_member_id => v_target_mid,
    p_display_name => 'Alvo RB 031 Gravado',
    p_email => 'rb031.gravado@exemplo.com',
    p_expected_updated_at => v_ver
  );

  execute 'reset role';
  raise notice 'RB_WRITER_READY pid=% hold_sec=%', v_my_pid, v_hold_sec;

  loop
    perform pg_stat_clear_snapshot();
    select a.pid
      into v_rb_pid
    from pg_stat_activity as a
    where a.datname = current_database()
      and a.application_name = 'escala_rb_031_runner'
      and a.pid <> v_my_pid
      and v_my_pid = any(pg_blocking_pids(a.pid))
    limit 1;

    exit when v_rb_pid is not null;
    v_attempts := v_attempts + 1;
    if v_attempts > 150 then
      raise exception 'TIMEOUT aguardando escala_rb_031_runner bloquear no PID %.', v_my_pid;
    end if;
    perform pg_sleep(0.2);
  end loop;

  select l.mode, coalesce(l.relation::regclass::text, l.locktype)
    into v_lock_mode, v_lock_rel
  from pg_locks as l
  where l.pid = v_rb_pid and l.granted = false
  limit 1;

  raise notice 'RB_WAIT_OBSERVED runner_pid=% blocked_by_pid=% lock_mode=% lock_target=%',
    v_rb_pid, v_my_pid, coalesce(v_lock_mode, 'unknown'), coalesce(v_lock_rel, 'unknown');

  perform pg_sleep(v_hold_sec);
end;
$$;
commit;

do $$
begin
  raise notice 'RB_WRITER_COMMITTED';
end;
$$;
