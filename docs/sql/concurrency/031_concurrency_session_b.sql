-- =============================================================================
-- CONCORRÊNCIA 031 — SESSÃO B (Duas sessões independentes — Conflito P0019)
-- Revisão corretiva 3 — pós-revisão completa do Codex (12/12/2026)
-- =============================================================================
-- Iniciar imediatamente após a Sessão A exibir SESSION_A_READY_HOLDING_LOCK.
-- Identifica-se com application_name = 'escala_conc_031_session_b', lê o
-- updated_at commitado antes do COMMIT de A, invoca update_church_member_admin
-- com ARGUMENTOS NOMEADOS sob READ COMMITTED, bloqueia até o COMMIT de A
-- (WAIT_OBSERVED registrado por A) e, ao retomar, falha obrigatoriamente com
-- SQLSTATE P0019 preservando o resultado da Sessão A.
-- =============================================================================

\set ON_ERROR_STOP on
set application_name = 'escala_conc_031_session_b';

begin isolation level read committed;
do $$
declare
  v_church_id uuid := '00000000-0000-4000-8310-000000000001';
  v_admin2_uid uuid := '00000000-0000-4000-8310-000000000012';
  v_target_mid uuid := '00000000-0000-4000-8310-000000000031';
  v_stale_ver text;
  v_sqlstate text;
  v_err_msg text;
  v_final_name text;
begin
  -- Lê a versão inicial visível antes do COMMIT de A
  select to_char(updated_at at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US"Z"')
    into v_stale_ver
  from app_private.members
  where id = v_target_mid;

  if v_stale_ver is null then
    raise exception 'Fixture de Sessao A nao encontrada.';
  end if;

  perform set_config('request.jwt.claim.sub', v_admin2_uid::text, true);
  perform set_config('request.jwt.claim.role', 'authenticated', true);
  execute 'set local role authenticated';

  begin
    perform * from public.update_church_member_admin(
      p_church_id => v_church_id,
      p_command_id => '00000000-0000-4000-8310-000000000902'::uuid,
      p_member_id => v_target_mid,
      p_display_name => 'Alvo Editado Sessao B',
      p_email => null,
      p_expected_updated_at => v_stale_ver
    );
    execute 'reset role';
    raise exception 'FALHA: Sessao B sobrescreveu membro sem detectar P0019.';
  exception
    when others then
      v_sqlstate := sqlstate;
      v_err_msg := sqlerrm;
      execute 'reset role';
      if v_sqlstate <> 'P0019' then
        raise exception 'FALHA: Sessao B esperava P0019 mas recebeu % (%).', v_sqlstate, v_err_msg;
      end if;
  end;

  select display_name into v_final_name
  from app_private.members
  where id = v_target_mid;

  if v_final_name <> 'Alvo Editado Sessao A' then
    raise exception 'FALHA: Estado final divergente após P0019 (esperado="Alvo Editado Sessao A", obtido="%").', v_final_name;
  end if;

  raise notice 'PASS_SESSION_B_P0019 sqlstate=% final_name=%', v_sqlstate, v_final_name;
end;
$$;
rollback;
