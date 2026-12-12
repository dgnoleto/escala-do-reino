-- =============================================================================
-- CONCORRÊNCIA 031 — SESSÃO A (Duas sessões independentes — Conflito P0019)
-- =============================================================================
-- Executar em banco descartável com a migration 031 instalada.
-- Esta sessão:
--   1. Cria fixtures isoladas (igreja, 2 admins elegíveis, 1 membro pré-resgate).
--   2. Salva o identificador e o updated_at inicial em tabela temporária
--      compartilhada de coordenação (pg_temp não é visível entre sessões, então
--      usa marcador determinístico no nome da igreja 'Concorrencia 031 Lock').
--   3. Abre transação, executa update_church_member_admin (adquirindo FOR UPDATE
--      no membro) e aguarda até observar a Sessão B bloqueada pelo próprio PID
--      via pg_blocking_pids.
--   4. Executa COMMIT e imprime PASS_SESSION_A.
-- =============================================================================

\set ON_ERROR_STOP on

-- 1. Fixtures isoladas (COMMIT para ficarem visíveis à Sessão B)
begin;
do $$
declare
  v_church_id uuid := '00000000-0000-4000-8310-000000000001';
  v_admin1_uid uuid := '00000000-0000-4000-8310-000000000011';
  v_admin2_uid uuid := '00000000-0000-4000-8310-000000000012';
  v_admin1_mid uuid := '00000000-0000-4000-8310-000000000021';
  v_admin2_mid uuid := '00000000-0000-4000-8310-000000000022';
  v_target_mid uuid := '00000000-0000-4000-8310-000000000031';
  v_now timestamptz := now();
begin
  if exists (select 1 from app_private.churches where id = v_church_id) then
    raise exception 'Base descartável não está limpa para 031_concurrency_session_a.';
  end if;

  insert into auth.users (
    instance_id, id, aud, role, email, encrypted_password,
    email_confirmed_at, raw_app_meta_data, raw_user_meta_data, created_at, updated_at
  ) values
    ('00000000-0000-0000-0000-000000000000', v_admin1_uid, 'authenticated', 'authenticated',
     'conc031.admin1@exemplo.com', 'hash', v_now, '{"provider":"email","providers":["email"]}'::jsonb, '{}'::jsonb, v_now, v_now),
    ('00000000-0000-0000-0000-000000000000', v_admin2_uid, 'authenticated', 'authenticated',
     'conc031.admin2@exemplo.com', 'hash', v_now, '{"provider":"email","providers":["email"]}'::jsonb, '{}'::jsonb, v_now, v_now);

  insert into app_private.churches (id, name, status, created_by_user_id)
  values (v_church_id, 'Concorrencia 031 Lock', 'active', v_admin1_uid);

  insert into app_private.members (id, church_id, display_name, contact_email, status, created_by_user_id) values
    (v_admin1_mid, v_church_id, 'Admin Conc 1', 'conc031.admin1@exemplo.com', 'active', v_admin1_uid),
    (v_admin2_mid, v_church_id, 'Admin Conc 2', 'conc031.admin2@exemplo.com', 'active', v_admin1_uid),
    (v_target_mid, v_church_id, 'Alvo Conc 031', 'conc031.alvo@exemplo.com', 'active', v_admin1_uid);

  insert into app_private.church_access (
    church_id, user_id, member_id, is_admin, status,
    onboarding_completed_at, granted_by_user_id
  ) values
    (v_church_id, v_admin1_uid, v_admin1_mid, true, 'active', v_now, v_admin1_uid),
    (v_church_id, v_admin2_uid, v_admin2_mid, true, 'active', v_now, v_admin1_uid);
end;
$$;
commit;

-- 2. Sessão A executa a edição e retém o lock até observar Sessão B bloqueada
begin;
do $$
declare
  v_church_id uuid := '00000000-0000-4000-8310-000000000001';
  v_admin1_uid uuid := '00000000-0000-4000-8310-000000000011';
  v_target_mid uuid := '00000000-0000-4000-8310-000000000031';
  v_initial_ver text;
  v_my_pid integer := pg_backend_pid();
  v_waiter_pid integer;
  v_attempts integer := 0;
begin
  select to_char(updated_at at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US"Z"')
    into v_initial_ver
  from app_private.members
  where id = v_target_mid;

  perform set_config('request.jwt.claim.sub', v_admin1_uid::text, true);
  perform set_config('request.jwt.claim.role', 'authenticated', true);
  execute 'set local role authenticated';

  perform public.update_church_member_admin(
    '00000000-0000-4000-8310-000000000901'::uuid,
    v_church_id,
    v_target_mid,
    'Alvo Editado Sessao A',
    null,
    v_initial_ver
  );

  execute 'reset role';
  raise notice 'SESSION_A_READY_HOLDING_LOCK pid=% version=%', v_my_pid, v_initial_ver;

  -- Aguarda até 30s pela Sessão B bloqueada diretamente por este PID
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
