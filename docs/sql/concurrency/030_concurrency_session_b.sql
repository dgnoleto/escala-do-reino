-- =============================================================================
-- CONCORRÊNCIA 030 — SESSÃO B (Duas sessões independentes — Conflito P0020)
-- =============================================================================
-- Iniciar imediatamente após a Sessão A exibir SESSION_A_READY_HOLDING_LOCK.
-- Tenta designar v_lit2_mid com p_expected_version = 1 sob READ COMMITTED,
-- bloqueia no lock FOR UPDATE de app_private.events detido por A e, após o
-- COMMIT de A, deve falhar obrigatoriamente com SQLSTATE P0020 preservando
-- v_lit1_mid e version = 2.
-- =============================================================================

\set ON_ERROR_STOP on

begin isolation level read committed;
do $$
declare
  v_church_id uuid := '00000000-0000-4000-8300-000000000001';
  v_admin2_uid uuid := '00000000-0000-4000-8300-000000000012';
  v_lit1_mid uuid := '00000000-0000-4000-8300-000000000031';
  v_lit2_mid uuid := '00000000-0000-4000-8300-000000000032';
  v_event_id uuid := '00000000-0000-4000-8300-000000000041';
  v_sqlstate text;
  v_final_leader uuid;
  v_final_version integer;
begin
  perform set_config('request.jwt.claim.sub', v_admin2_uid::text, true);
  perform set_config('request.jwt.claim.role', 'authenticated', true);
  execute 'set local role authenticated';

  begin
    perform * from public.assign_event_liturgy_leader(
      v_church_id,
      '00000000-0000-4000-8300-000000000902'::uuid,
      v_event_id,
      v_lit2_mid,
      1
    );
    execute 'reset role';
    raise exception 'FALHA: Sessao B sobrescreveu designacao sem detectar P0020.';
  exception
    when others then
      v_sqlstate := sqlstate;
      execute 'reset role';
      if v_sqlstate <> 'P0020' then
        raise exception 'FALHA: Sessao B esperava P0020 mas recebeu % (%).', v_sqlstate, sqlerrm;
      end if;
  end;

  select liturgy_leader_member_id, version
    into v_final_leader, v_final_version
  from app_private.events
  where id = v_event_id;

  if v_final_leader <> v_lit1_mid or v_final_version <> 2 then
    raise exception 'FALHA: Estado final divergente após P0020 (leader=%, version=%).', v_final_leader, v_final_version;
  end if;

  raise notice 'PASS_SESSION_B_P0020 final_leader=% version=%', v_final_leader, v_final_version;
end;
$$;
rollback;
