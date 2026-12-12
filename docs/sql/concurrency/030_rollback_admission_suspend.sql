-- =============================================================================
-- BARREIRA DE ADMISSÃO DO ROLLBACK 030 — PASSO 1: SUSPENDER ENTRADA DE ESCRITORES
-- Issue #150 (PR #154) — Revisão corretiva 5 (pós-4ª rodada do Codex, 12/12/2026)
-- =============================================================================
-- Escopo da suspensão (mantida durante toda a janela até o COMMIT do rollback
-- e reabertura explícita por 030_rollback_admission_reopen.sql):
--   1. Confere CADA assinatura canônica via to_regprocedure() ANTES de qualquer
--      REVOKE; aborta com mensagem clara se alguma não existir no catálogo.
--   2. Revoga EXECUTE de authenticated nas 13 RPCs escritoras de lista, eventos
--      e programação que tocam church_liturgy_leaders, events,
--      event_planning_receipts, audit_entries ou command_receipts.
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
    'public.add_church_liturgy_leader(uuid,uuid,uuid)',
    'public.remove_church_liturgy_leader(uuid,uuid,uuid)',
    'public.create_church_event_edition(uuid,uuid,text,text,timestamp with time zone,timestamp with time zone,uuid,text)',
    'public.create_church_event(uuid,uuid,text,text,timestamp with time zone,timestamp with time zone,uuid)',
    'public.assign_event_liturgy_leader(uuid,uuid,uuid,uuid,integer)',
    'public.cancel_church_event(uuid,uuid,uuid,text,integer)',
    'public.start_event_service(uuid,uuid,uuid,integer)',
    'public.finish_event_service(uuid,uuid,uuid,integer)',
    'public.set_event_duration_policy(uuid,uuid,uuid,text)',
    'public.publish_event_program(uuid,uuid,uuid)',
    'public.save_event_program_draft(uuid,uuid,uuid)',
    'public.create_event_item(uuid,uuid,uuid,text,text,integer,integer,uuid,uuid)',
    'public.reorder_event_items(uuid,uuid,uuid,uuid[])'
  ];
begin
  -- 1. Validação prévia obrigatória de TODAS as assinaturas antes de qualquer REVOKE
  foreach v_sig in array v_writer_sigs loop
    v_oid := to_regprocedure(v_sig);
    if v_oid is null then
      v_missing := array_append(v_missing, v_sig);
    else
      raise notice 'SUSPEND_030_SIG_OK sig=% oid=%', v_sig, v_oid;
    end if;
  end loop;

  if cardinality(v_missing) > 0 then
    raise exception 'SUSPENSÃO 030 ABORTADA: assinatura(s) ausente(s) no catálogo antes do REVOKE: %',
      array_to_string(v_missing, ', ')
      using errcode = 'P0001';
  end if;

  -- 2. Revoga EXECUTE de authenticated nas 13 RPCs escritoras validadas
  foreach v_sig in array v_writer_sigs loop
    execute format('revoke execute on function %s from authenticated', v_sig);
  end loop;

  -- 3. Revoga acessos diretos de authenticated nas tabelas envolvidas
  revoke all on table
    app_private.church_liturgy_leaders,
    app_private.events,
    app_private.event_planning_receipts,
    app_private.audit_entries,
    app_private.command_receipts
  from authenticated;

  raise notice 'SUSPEND_030_COMMIT_READY rpcs_revoked=% tables_revoked=5', cardinality(v_writer_sigs);
end;
$$;

commit;
