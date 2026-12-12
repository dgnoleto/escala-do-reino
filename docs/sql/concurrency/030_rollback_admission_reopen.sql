-- =============================================================================
-- BARREIRA DE ADMISSÃO DO ROLLBACK 030 — PASSO 4: REABERTURA APÓS COMMIT
-- Issue #150 (PR #154) — Revisão corretiva 5 (pós-4ª rodada do Codex, 12/12/2026)
-- =============================================================================
-- Restaura GRANT EXECUTE para authenticated nas 11 RPCs canônicas do baseline
-- após COMMIT do rollback 030 (ou também em add/remove_church_liturgy_leader
-- caso a migração 030 tenha sido mantida após P0001).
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
  foreach v_sig in array v_reopen_sigs loop
    v_oid := to_regprocedure(v_sig);
    if v_oid is null then
      v_missing := array_append(v_missing, v_sig);
    end if;
  end loop;

  if cardinality(v_missing) > 0 then
    raise exception 'REABERTURA 030 ABORTADA: assinatura(s) ausente(s) no catálogo: %',
      array_to_string(v_missing, ', ')
      using errcode = 'P0001';
  end if;

  foreach v_sig in array v_reopen_sigs loop
    execute format('grant execute on function %s to authenticated', v_sig);
  end loop;

  -- Se a 030 foi mantida (rollback bloqueado por P0001), reabre também as RPCs da lista
  if to_regprocedure('public.add_church_liturgy_leader(uuid,uuid,uuid)') is not null
     and to_regprocedure('public.remove_church_liturgy_leader(uuid,uuid,uuid)') is not null then
    grant execute on function public.add_church_liturgy_leader(uuid, uuid, uuid) to authenticated;
    grant execute on function public.remove_church_liturgy_leader(uuid, uuid, uuid) to authenticated;
    raise notice 'REOPEN_030_OK baseline_rpcs=11 liturgy_list_rpcs=reopened';
  else
    raise notice 'REOPEN_030_OK baseline_rpcs=11 liturgy_list_rpcs=absent_after_rollback';
  end if;
end;
$$;

commit;
