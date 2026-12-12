-- =============================================================================
-- BARREIRA DE ADMISSÃO DO ROLLBACK 031 — PASSO 4: REABERTURA APÓS COMMIT
-- Issue #147 (PR #155) — Revisão corretiva 5 (pós-4ª rodada do Codex, 12/12/2026)
-- =============================================================================
-- Restaura GRANT EXECUTE para authenticated nas 9 RPCs canônicas do baseline
-- após COMMIT do rollback 031 (ou também em update_church_member_admin caso
-- a migração 031 tenha sido mantida após P0001).
-- Confere todas as assinaturas via to_regprocedure() antes de conceder GRANT.
-- Acesso direto às tabelas app_private.* permanece REVOGADO para authenticated.
-- =============================================================================

begin;

do $$
declare
  v_sig text;
  v_oid oid;
  v_missing text[] := array[]::text[];
  v_reopen_sigs text[] := array[
    'public.create_church_member(uuid,uuid,text)',
    'public.create_my_church(uuid,text,text,text,text,text,text)',
    'public.deactivate_church_member(uuid,uuid,uuid,text)',
    'public.restore_church_member(uuid,uuid,uuid,text)',
    'public.issue_church_invitation(uuid,uuid,uuid,text)',
    'public.redeem_invitation_confirm_name(uuid,text,text)',
    'public.redeem_invitation_propose_name(uuid,text,text)',
    'public.decide_access_request(uuid,uuid,uuid,text)',
    'public.manage_church_admin(uuid,uuid,text,uuid)'
  ];
begin
  foreach v_sig in array v_reopen_sigs loop
    v_oid := to_regprocedure(v_sig);
    if v_oid is null then
      v_missing := array_append(v_missing, v_sig);
    end if;
  end loop;

  if cardinality(v_missing) > 0 then
    raise exception 'REABERTURA 031 ABORTADA: assinatura(s) ausente(s) no catálogo: %',
      array_to_string(v_missing, ', ')
      using errcode = 'P0001';
  end if;

  foreach v_sig in array v_reopen_sigs loop
    execute format('grant execute on function %s to authenticated', v_sig);
  end loop;

  -- Se a 031 foi mantida (rollback bloqueado por P0001), reabre também update_church_member_admin
  if to_regprocedure('public.update_church_member_admin(uuid,uuid,uuid,text,text,text)') is not null then
    grant execute on function public.update_church_member_admin(uuid, uuid, uuid, text, text, text) to authenticated;
    raise notice 'REOPEN_031_OK baseline_rpcs=9 update_church_member_admin=reopened';
  else
    raise notice 'REOPEN_031_OK baseline_rpcs=9 update_church_member_admin=absent_after_rollback';
  end if;
end;
$$;

commit;
