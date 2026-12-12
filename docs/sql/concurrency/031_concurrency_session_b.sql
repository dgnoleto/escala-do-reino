-- =============================================================================
-- CONCORRÊNCIA 031 — SESSÃO B (Duas sessões independentes — Conflito P0019)
-- =============================================================================
-- Iniciar imediatamente após a Sessão A exibir SESSION_A_READY_HOLDING_LOCK.
-- Lê o updated_at commitado antes do COMMIT de A, tenta atualizar com a mesma
-- versão sob READ COMMITTED, bloqueia no lock de linha de A e, após o COMMIT
-- de A, deve falhar obrigatoriamente com SQLSTATE P0019 (sem sobrescrita).
-- =============================================================================

\set ON_ERROR_STOP on

begin isolation level read committed;
do $$
declare
  v_church_id uuid := '00000000-0000-4000-8310-000000000001';
  v_admin2_uid uuid := '00000000-0000-4000-8310-000000000012';
  v_target_mid uuid := '00000000-0000-4000-8310-000000000031';
  v_stale_ver text;
  v_sqlstate text;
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
    perform public.update_church_member_admin(
      '00000000-0000-4000-8310-000000000902'::uuid,
      v_church_id,
      v_target_mid,
      'Alvo Editado Sessao B',
      null,
      v_stale_ver
    );
    execute 'reset role';
    raise exception 'FALHA: Sessao B sobrescreveu membro sem detectar P0019.';
  exception
    when others then
      v_sqlstate := sqlstate;
      execute 'reset role';
      if v_sqlstate <> 'P0019' then
        raise exception 'FALHA: Sessao B esperava P0019 mas recebeu % (%).', v_sqlstate, sqlerrm;
      end if;
  end;

  select display_name into v_final_name
  from app_private.members
  where id = v_target_mid;

  if v_final_name <> 'Alvo Editado Sessao A' then
    raise exception 'FALHA: Estado final divergente após P0019: %.', v_final_name;
  end if;

  raise notice 'PASS_SESSION_B_P0019 final_name=%', v_final_name;
end;
$$;
rollback;
