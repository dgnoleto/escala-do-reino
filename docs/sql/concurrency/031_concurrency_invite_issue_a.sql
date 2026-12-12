-- =============================================================================
-- CONCORRÊNCIA DE CONVITES 031 — VARIANTE 1 (EDIÇÃO x EMISSÃO) — SESSÃO A
-- Issue #147 (PR #155) — Revisão corretiva 6 (Parte D, 12/12/2026)
-- =============================================================================
-- Condições iniciais:
--   - Igreja 00000000-0000-4000-8312-000000000001, 2 admins elegíveis (admin1, admin2).
--   - Membro alvo pré-resgate (contact_email = 'orig.emissao@exemplo.com'), SEM convite
--     aberto, SEM vínculo em church_access, SEM conta em auth.users.
-- Ordem controlada:
--   - Sessão A (admin1, papel efetivo 'authenticated') executa update_church_member_admin
--     alterando nome e e-mail para 'editado.a@exemplo.com', retém lock e aguarda
--     Sessão B ('escala_conc_031_inv_issue_b') bloquear via pg_blocking_pids, então COMMIT.
--   - Sessão B (admin2, papel efetivo 'authenticated') emite convite para
--     'emissao.b@exemplo.com' após o COMMIT de A.
-- =============================================================================

\set ON_ERROR_STOP on
set application_name = 'escala_conc_031_inv_issue_a';

begin;
do $$
declare
  v_church_id uuid := '00000000-0000-4000-8312-000000000001';
  v_admin1_uid uuid := '00000000-0000-4000-8312-000000000011';
  v_admin2_uid uuid := '00000000-0000-4000-8312-000000000012';
  v_admin1_mid uuid := '00000000-0000-4000-8312-000000000021';
  v_admin2_mid uuid := '00000000-0000-4000-8312-000000000022';
  v_target_mid uuid := '00000000-0000-4000-8312-000000000031';
  v_now timestamptz := clock_timestamp();
begin
  if exists (select 1 from app_private.churches where id = v_church_id) then
    raise exception 'Base descartável não está limpa para Variante 1 (Edição x Emissão).';
  end if;

  insert into auth.users (
    instance_id, id, aud, role, email, encrypted_password,
    email_confirmed_at, raw_app_meta_data, raw_user_meta_data, created_at, updated_at
  ) values
    ('00000000-0000-0000-0000-000000000000', v_admin1_uid, 'authenticated', 'authenticated',
     'inv1.admin1@exemplo.com', 'hash', v_now, '{"provider":"email","providers":["email"]}'::jsonb, '{}'::jsonb, v_now, v_now),
    ('00000000-0000-0000-0000-000000000000', v_admin2_uid, 'authenticated', 'authenticated',
     'inv1.admin2@exemplo.com', 'hash', v_now, '{"provider":"email","providers":["email"]}'::jsonb, '{}'::jsonb, v_now, v_now);

  insert into app_private.churches (id, name, timezone, default_duration_policy, status)
  values (v_church_id, 'Variante 1 Edicao x Emissao', 'America/Sao_Paulo', 'warn', 'active');

  insert into app_private.members (id, church_id, display_name, contact_email, status, created_by_user_id) values
    (v_admin1_mid, v_church_id, 'Admin V1 - 1', null, 'active', v_admin1_uid),
    (v_admin2_mid, v_church_id, 'Admin V1 - 2', null, 'active', v_admin1_uid),
    (v_target_mid, v_church_id, 'Alvo Emissao 031', 'orig.emissao@exemplo.com', 'active', v_admin1_uid);

  insert into app_private.church_access (
    church_id, user_id, member_id, is_admin, status,
    onboarding_completed_at, granted_by_user_id, granted_at
  ) values
    (v_church_id, v_admin1_uid, v_admin1_mid, true, 'active', v_now, v_admin1_uid, v_now),
    (v_church_id, v_admin2_uid, v_admin2_mid, true, 'active', v_now, v_admin1_uid, v_now);
end;
$$;
commit;

begin isolation level read committed;
do $$
declare
  v_church_id uuid := '00000000-0000-4000-8312-000000000001';
  v_admin1_uid uuid := '00000000-0000-4000-8312-000000000011';
  v_target_mid uuid := '00000000-0000-4000-8312-000000000031';
  v_ver0 text;
  v_my_pid integer := pg_backend_pid();
  v_waiter_count integer := 0;
  v_waiter_pid integer;
  v_lock_type text;
  v_lock_mode text;
  v_lock_target text;
  v_eff_role text;
  v_attempts integer := 0;
begin
  select to_char(updated_at at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US"Z"')
    into v_ver0
  from app_private.members where id = v_target_mid;

  perform set_config('request.jwt.claim.sub', v_admin1_uid::text, true);
  perform set_config('request.jwt.claim.role', 'authenticated', true);
  execute 'set local role authenticated';
  v_eff_role := current_user;

  perform * from public.update_church_member_admin(
    p_church_id => v_church_id,
    p_command_id => '00000000-0000-4000-8312-000000000901'::uuid,
    p_member_id => v_target_mid,
    p_display_name => 'Alvo Emissao Editado A',
    p_email => 'editado.a@exemplo.com',
    p_expected_updated_at => v_ver0
  );

  execute 'reset role';
  raise notice 'INV_ISSUE_A_READY pid=% role=% ver0=%', v_my_pid, v_eff_role, v_ver0;

  loop
    perform pg_stat_clear_snapshot();
    select count(*), min(a.pid)
      into v_waiter_count, v_waiter_pid
    from pg_stat_activity as a
    where a.datname = current_database()
      and a.application_name = 'escala_conc_031_inv_issue_b'
      and a.pid <> v_my_pid
      and v_my_pid = any(pg_blocking_pids(a.pid));

    if v_waiter_count > 1 then
      raise exception 'FALHA: múltiplos backends escala_conc_031_inv_issue_b (%).', v_waiter_count;
    end if;
    exit when v_waiter_count = 1;
    v_attempts := v_attempts + 1;
    if v_attempts > 150 then
      raise exception 'TIMEOUT aguardando escala_conc_031_inv_issue_b bloquear no PID %.', v_my_pid;
    end if;
    perform pg_sleep(0.2);
  end loop;

  select l.locktype, l.mode,
    coalesce(l.relation::regclass::text, format('advisory(%s,%s,objsubid=%s)', l.classid, l.objid, l.objsubid))
    into v_lock_type, v_lock_mode, v_lock_target
  from pg_locks as l
  where l.pid = v_waiter_pid and l.granted = false
  order by l.locktype asc
  limit 1;

  raise notice 'WAIT_OBSERVED variant=edit_x_issue session_b_pid=% blocked_by_pid=% lock_type=% lock_mode=% lock_target=%',
    v_waiter_pid, v_my_pid, coalesce(v_lock_type, 'unknown'), coalesce(v_lock_mode, 'unknown'), coalesce(v_lock_target, 'unknown');
end;
$$;
commit;

do $$
begin
  raise notice 'PASS_INV_ISSUE_A_COMMITTED';
end;
$$;
