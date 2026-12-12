-- =============================================================================
-- BARREIRA DE ADMISSÃO DO ROLLBACK 031 — PASSO 1: SUSPENDER ENTRADA DE ESCRITORES
-- Issue #147 (PR #155) — Revisão corretiva 5 (pós-4ª rodada do Codex, 12/12/2026)
-- =============================================================================
-- Escopo da suspensão (mantida durante toda a janela até o COMMIT do rollback
-- e reabertura explícita por 031_rollback_admission_reopen.sql):
--   1. Confere CADA assinatura canônica via to_regprocedure() ANTES de qualquer
--      REVOKE; aborta com mensagem clara se alguma não existir no catálogo.
--   2. Revoga EXECUTE de authenticated nas 10 RPCs escritoras que tocam
--      members, access_invitations, church_access, audit_entries ou command_receipts
--      (incluindo decide_access_request com 4 parâmetros da SQL 028 e
--      restore_church_member da SQL 016).
--   3. Revoga quaisquer acessos diretos de authenticated nas 5 tabelas envolvidas.
--   4. Jobs/caminhos externos: no baseline atual não há pg_cron/pgmq instalados;
--      qualquer job externo ou Edge Function de manutenção deve ser pausado
--      antes da drenagem (Passo 2).
-- =============================================================================

begin;

do $$
declare
  v_sig text;
  v_oid oid;
  v_missing text[] := array[]::text[];
  v_writer_sigs text[] := array[
    'public.update_church_member_admin(uuid,uuid,uuid,text,text,text)',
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
  -- 1. Validação prévia obrigatória de TODAS as assinaturas antes de qualquer REVOKE
  foreach v_sig in array v_writer_sigs loop
    v_oid := to_regprocedure(v_sig);
    if v_oid is null then
      v_missing := array_append(v_missing, v_sig);
    else
      raise notice 'SUSPEND_031_SIG_OK sig=% oid=%', v_sig, v_oid;
    end if;
  end loop;

  if cardinality(v_missing) > 0 then
    raise exception 'SUSPENSÃO 031 ABORTADA: assinatura(s) ausente(s) no catálogo antes do REVOKE: %',
      array_to_string(v_missing, ', ')
      using errcode = 'P0001';
  end if;

  -- 2. Revoga EXECUTE de authenticated nas 10 RPCs escritoras validadas
  foreach v_sig in array v_writer_sigs loop
    execute format('revoke execute on function %s from authenticated', v_sig);
  end loop;

  -- 3. Revoga acessos diretos de authenticated nas tabelas envolvidas
  revoke all on table
    app_private.members,
    app_private.access_invitations,
    app_private.church_access,
    app_private.audit_entries,
    app_private.command_receipts
  from authenticated;

  raise notice 'SUSPEND_031_COMMIT_READY rpcs_revoked=% tables_revoked=5', cardinality(v_writer_sigs);
end;
$$;

commit;
