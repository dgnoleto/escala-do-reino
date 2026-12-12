-- =============================================================================
-- CONCORRÊNCIA 031 — SESSÃO A (Duas sessões independentes — Conflito P0019)
-- Revisão corretiva 3 — pós-revisão completa do Codex (12/12/2026)
-- =============================================================================
-- Executar EXCLUSIVAMENTE em base descartável montada a partir do baseline
-- canônico com a migration 031 instalada (NUNCA contra o banco de teste
-- yshmtmjqwwsjrclhaqaf nem contra o piloto).
--
-- Esta sessão:
--   1. Define application_name = 'escala_conc_031_session_a'.
--   2. Cria fixtures isoladas respeitando o esquema canônico (churches com
--      timezone e default_duration_policy, 2 admins elegíveis, 1 membro alvo).
--   3. Chama public.update_church_member_admin com ARGUMENTOS NOMEADOS,
--      adquirindo FOR UPDATE em app_private.members.
--   4. Aguarda na barreira especificamente pelo backend da Sessão B
--      (application_name = 'escala_conc_031_session_b', exatamente 1 PID)
--      bloqueado diretamente pelo PID desta sessão via pg_blocking_pids,
--      inspeciona pg_locks para registrar qual lock foi observado e emite
--      WAIT_OBSERVED antes do COMMIT.
--   5. Executa COMMIT preservando 'Alvo Editado Sessao A' e emite PASS_SESSION_A.
-- =============================================================================

\set ON_ERROR_STOP on
set application_name = 'escala_conc_031_session_a';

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
  v_now timestamptz := clock_timestamp();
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

  insert into app_private.churches (id, name, timezone, default_duration_policy, status)
  values (v_church_id, 'Concorrencia 031 Lock', 'America/Sao_Paulo', 'warn', 'active');

  insert into app_private.members (id, church_id, display_name, contact_email, status, created_by_user_id) values
    (v_admin1_mid, v_church_id, 'Admin Conc 1', 'conc031.admin1@exemplo.com', 'active', v_admin1_uid),
    (v_admin2_mid, v_church_id, 'Admin Conc 2', 'conc031.admin2@exemplo.com', 'active', v_admin1_uid),
    (v_target_mid, v_church_id, 'Alvo Conc 031', 'conc031.alvo@exemplo.com', 'active', v_admin1_uid);

  insert into app_private.church_access (
    church_id, user_id, member_id, is_admin, status,
    onboarding_completed_at, granted_by_user_id, granted_at
  ) values
    (v_church_id, v_admin1_uid, v_admin1_mid, true, 'active', v_now, v_admin1_uid, v_now),
    (v_church_id, v_admin2_uid, v_admin2_mid, true, 'active', v_now, v_admin1_uid, v_now);
end;
$$;
commit;

-- 2. Sessão A executa a edição (argumentos nomeados) e retém locks até observar Sessão B específica bloqueada
begin isolation level read committed;
do $$
declare
  v_church_id uuid := '00000000-0000-4000-8310-000000000001';
  v_admin1_uid uuid := '00000000-0000-4000-8310-000000000011';
  v_target_mid uuid := '00000000-0000-4000-8310-000000000031';
  v_initial_ver text;
  v_my_pid integer := pg_backend_pid();
  v_waiter_count integer := 0;
  v_waiter_pid integer;
  v_lock_type text;
  v_lock_mode text;
  v_lock_target text;
  v_attempts integer := 0;
begin
  select to_char(updated_at at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US"Z"')
    into v_initial_ver
  from app_private.members
  where id = v_target_mid;

  perform set_config('request.jwt.claim.sub', v_admin1_uid::text, true);
  perform set_config('request.jwt.claim.role', 'authenticated', true);
  execute 'set local role authenticated';

  perform * from public.update_church_member_admin(
    p_church_id => v_church_id,
    p_command_id => '00000000-0000-4000-8310-000000000901'::uuid,
    p_member_id => v_target_mid,
    p_display_name => 'Alvo Editado Sessao A',
    p_email => null,
    p_expected_updated_at => v_initial_ver
  );

  execute 'reset role';
  raise notice 'SESSION_A_READY_HOLDING_LOCK pid=% app=% version=%',
    v_my_pid, current_setting('application_name'), v_initial_ver;

  -- Aguarda até 30s especificamente pela Sessão B ('escala_conc_031_session_b') bloqueada por este PID
  -- Limpa o snapshot de estatísticas antes de cada consulta (padrão canônico SQL 015)
  loop
    perform pg_stat_clear_snapshot();
    select count(*), min(a.pid)
      into v_waiter_count, v_waiter_pid
    from pg_stat_activity as a
    where a.datname = current_database()
      and a.application_name = 'escala_conc_031_session_b'
      and a.pid <> v_my_pid
      and v_my_pid = any(pg_blocking_pids(a.pid));

    if v_waiter_count > 1 then
      raise exception 'FALHA: múltiplos backends identificados como escala_conc_031_session_b (%).', v_waiter_count;
    end if;

    exit when v_waiter_count = 1;

    v_attempts := v_attempts + 1;
    if v_attempts > 150 then
      raise exception 'TIMEOUT aguardando Sessao B (escala_conc_031_session_b) bloquear no PID %.', v_my_pid;
    end if;
    perform pg_sleep(0.2);
  end loop;

  -- Inspeciona pg_locks para registrar exatamente qual lock bloqueou a Sessão B
  select
    l.locktype,
    l.mode,
    coalesce(
      l.relation::regclass::text,
      case
        when l.locktype = 'advisory' then format('advisory(%s,%s,objsubid=%s)', l.classid, l.objid, l.objsubid)
        when l.locktype = 'transactionid' then format('xid(%s)', l.transactionid)
        else l.locktype
      end
    )
    into v_lock_type, v_lock_mode, v_lock_target
  from pg_locks as l
  where l.pid = v_waiter_pid
    and l.granted = false
  order by l.locktype asc
  limit 1;

  raise notice 'WAIT_OBSERVED session_b_pid=% session_b_app=escala_conc_031_session_b blocked_by_pid=% lock_type=% lock_mode=% lock_target=%',
    v_waiter_pid, v_my_pid, coalesce(v_lock_type, 'unknown'), coalesce(v_lock_mode, 'unknown'), coalesce(v_lock_target, 'unknown');
end;
$$;
commit;

do $$
declare
  v_final_name text;
begin
  select display_name into v_final_name
  from app_private.members
  where id = '00000000-0000-4000-8310-000000000031'::uuid;

  if v_final_name <> 'Alvo Editado Sessao A' then
    raise exception 'FALHA: resultado da Sessao A não preservado após COMMIT: %.', v_final_name;
  end if;

  raise notice 'PASS_SESSION_A preserved_display_name=%', v_final_name;
end;
$$;
