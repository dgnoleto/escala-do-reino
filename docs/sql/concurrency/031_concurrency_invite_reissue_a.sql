-- =============================================================================
-- CONCORRÊNCIA DE CONVITES 031 — VARIANTE 2 (EDIÇÃO x REEMISSÃO) — SESSÃO A
-- Issue #147 (PR #155) — Revisão corretiva 6 (Parte D, 12/12/2026)
-- =============================================================================
-- Condições iniciais:
--   - Igreja 00000000-0000-4000-8313-000000000001, 2 admins elegíveis (admin1, admin2).
--   - Membro alvo pré-resgate (contact_email = 'reemissao.v1@exemplo.com') com
--     1 convite aberto inicial emitido via issue_church_invitation para
--     'reemissao.v1@exemplo.com', sem vínculo em church_access e sem auth.users.
-- Ordem controlada:
--   - Sessão A (admin1, papel efetivo 'authenticated') reemite convite para
--     'reemissao.v2@exemplo.com' (revogando v1), aguarda observar Sessão B
--     ('escala_conc_031_inv_reissue_b') bloqueada, então executa COMMIT.
--   - Sessão B (admin2, papel efetivo 'authenticated') tenta update_church_member_admin
--     alterando e-mail para 'edicao.b@exemplo.com' -> após COMMIT de A, detecta
--     divergência entre contact_email ('reemissao.v1') e convite aberto v2
--     ('reemissao.v2') e falha obrigatoriamente com P0026.
-- =============================================================================

\set ON_ERROR_STOP on
set application_name = 'escala_conc_031_inv_reissue_a';

begin;
do $$
declare
  v_church_id uuid := '00000000-0000-4000-8313-000000000001';
  v_admin1_uid uuid := '00000000-0000-4000-8313-000000000011';
  v_admin2_uid uuid := '00000000-0000-4000-8313-000000000012';
  v_admin1_mid uuid := '00000000-0000-4000-8313-000000000021';
  v_admin2_mid uuid := '00000000-0000-4000-8313-000000000022';
  v_target_mid uuid := '00000000-0000-4000-8313-000000000031';
  v_now timestamptz := clock_timestamp();
begin
  if exists (select 1 from app_private.churches where id = v_church_id) then
    raise exception 'Base descartável não está limpa para Variante 2 (Edição x Reemissão).';
  end if;

  insert into auth.users (
    instance_id, id, aud, role, email, encrypted_password,
    email_confirmed_at, raw_app_meta_data, raw_user_meta_data, created_at, updated_at
  ) values
    ('00000000-0000-0000-0000-000000000000', v_admin1_uid, 'authenticated', 'authenticated',
     'inv2.admin1@exemplo.com', 'hash', v_now, '{"provider":"email","providers":["email"]}'::jsonb, '{}'::jsonb, v_now, v_now),
    ('00000000-0000-0000-0000-000000000000', v_admin2_uid, 'authenticated', 'authenticated',
     'inv2.admin2@exemplo.com', 'hash', v_now, '{"provider":"email","providers":["email"]}'::jsonb, '{}'::jsonb, v_now, v_now);

  insert into app_private.churches (id, name, timezone, default_duration_policy, status)
  values (v_church_id, 'Variante 2 Edicao x Reemissao', 'America/Sao_Paulo', 'warn', 'active');

  insert into app_private.members (id, church_id, display_name, contact_email, status, created_by_user_id) values
    (v_admin1_mid, v_church_id, 'Admin V2 - 1', null, 'active', v_admin1_uid),
    (v_admin2_mid, v_church_id, 'Admin V2 - 2', null, 'active', v_admin1_uid),
    (v_target_mid, v_church_id, 'Alvo Reemissao 031', 'reemissao.v1@exemplo.com', 'active', v_admin1_uid);

  insert into app_private.church_access (
    church_id, user_id, member_id, is_admin, status,
    onboarding_completed_at, granted_by_user_id, granted_at
  ) values
    (v_church_id, v_admin1_uid, v_admin1_mid, true, 'active', v_now, v_admin1_uid, v_now),
    (v_church_id, v_admin2_uid, v_admin2_mid, true, 'active', v_now, v_admin1_uid, v_now);

  -- Emite convite inicial v1
  perform set_config('request.jwt.claim.sub', v_admin1_uid::text, true);
  perform set_config('request.jwt.claim.role', 'authenticated', true);
  execute 'set local role authenticated';
  perform * from public.issue_church_invitation(
    p_command_id => '00000000-0000-4000-8313-000000000900'::uuid,
    p_church_id => v_church_id,
    p_member_id => v_target_mid,
    p_recipient_email => 'reemissao.v1@exemplo.com'
  );
  execute 'reset role';
end;
$$;
commit;

begin isolation level read committed;
do $$
declare
  v_church_id uuid := '00000000-0000-4000-8313-000000000001';
  v_admin1_uid uuid := '00000000-0000-4000-8313-000000000011';
  v_target_mid uuid := '00000000-0000-4000-8313-000000000031';
  v_my_pid integer := pg_backend_pid();
  v_waiter_count integer := 0;
  v_waiter_pid integer;
  v_lock_type text;
  v_lock_mode text;
  v_lock_target text;
  v_eff_role text;
  v_prev_revoked boolean;
  v_attempts integer := 0;
begin
  perform set_config('request.jwt.claim.sub', v_admin1_uid::text, true);
  perform set_config('request.jwt.claim.role', 'authenticated', true);
  execute 'set local role authenticated';
  v_eff_role := current_user;

  select i.previous_invitation_revoked
    into v_prev_revoked
  from public.issue_church_invitation(
    p_command_id => '00000000-0000-4000-8313-000000000901'::uuid,
    p_church_id => v_church_id,
    p_member_id => v_target_mid,
    p_recipient_email => 'reemissao.v2@exemplo.com'
  ) as i;

  execute 'reset role';
  if not coalesce(v_prev_revoked, false) then
    raise exception 'FALHA: reemissão não revogou convite anterior!';
  end if;

  raise notice 'INV_REISSUE_A_READY pid=% role=% prev_revoked=%', v_my_pid, v_eff_role, v_prev_revoked;

  loop
    perform pg_stat_clear_snapshot();
    select count(*), min(a.pid)
      into v_waiter_count, v_waiter_pid
    from pg_stat_activity as a
    where a.datname = current_database()
      and a.application_name = 'escala_conc_031_inv_reissue_b'
      and a.pid <> v_my_pid
      and v_my_pid = any(pg_blocking_pids(a.pid));

    if v_waiter_count > 1 then
      raise exception 'FALHA: múltiplos backends escala_conc_031_inv_reissue_b (%).', v_waiter_count;
    end if;
    exit when v_waiter_count = 1;
    v_attempts := v_attempts + 1;
    if v_attempts > 150 then
      raise exception 'TIMEOUT aguardando escala_conc_031_inv_reissue_b bloquear no PID %.', v_my_pid;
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

  raise notice 'WAIT_OBSERVED variant=edit_x_reissue session_b_pid=% blocked_by_pid=% lock_type=% lock_mode=% lock_target=%',
    v_waiter_pid, v_my_pid, coalesce(v_lock_type, 'unknown'), coalesce(v_lock_mode, 'unknown'), coalesce(v_lock_target, 'unknown');
end;
$$;
commit;

do $$
begin
  raise notice 'PASS_INV_REISSUE_A_COMMITTED';
end;
$$;
