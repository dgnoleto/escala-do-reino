-- =============================================================================
-- BARREIRA DE ADMISSÃO DO ROLLBACK 030 — PASSO 4: REABERTURA AUTOMÁTICA (OPÇÃO A)
-- Issue #150 (PR #154) — Revisão corretiva 6 (pós-5ª rodada do Codex, 12/12/2026)
-- =============================================================================
-- Reabre `GRANT EXECUTE ... TO authenticated` (nunca `anon`) para todas as
-- funções SECURITY DEFINER escritoras do schema `public` geradas pelo mesmo
-- inventário automático da suspensão. Se o rollback 030 foi concluído com
-- COMMIT, `add_church_liturgy_leader` e `remove_church_liturgy_leader` já foram
-- removidas e não aparecem no inventário; se a 030 foi mantida após P0001, elas
-- são reabertas automaticamente.
-- Confere `has_function_privilege('authenticated', oid, 'EXECUTE') = true`
-- para cada assinatura reaberta. Acessos diretos às tabelas `app_private.*`
-- permanecem revogados para `authenticated` e `anon`.
-- =============================================================================

begin;

do $$
declare
  v_fn record;
  v_reopened_count integer := 0;
  v_scope_regex constant text :=
    '(insert[[:space:]]+into|update[[:space:]]+(only[[:space:]]+)?|delete[[:space:]]+from)[[:space:]]*(app_private\.)?(members|access_invitations|church_access|churches|audit_entries|command_receipts|events|event_planning_receipts|church_liturgy_leaders|member_permission_receipts|event_items|assignments|teams|team_memberships|team_roles|member_qualifications|access_requests|event_types|standard_activities|service_templates|service_template_activities|service_template_parallel_services|event_type_activity_receipts|service_template_receipts)\y';
begin
  for v_fn in
    select distinct
      p.oid,
      (n.nspname || '.' || p.proname || '(' || oidvectortypes(p.proargtypes) || ')') as full_sig
    from pg_proc p
    join pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'public'
      and p.prosecdef = true
      and p.prosrc ~* v_scope_regex
    order by 2
  loop
    if to_regprocedure(v_fn.full_sig) is null then
      raise exception 'REABERTURA 030 ABORTADA: assinatura ausente no catálogo: %', v_fn.full_sig
        using errcode = 'P0001';
    end if;

    execute format('grant execute on function %s to authenticated', v_fn.full_sig);

    if not has_function_privilege('authenticated', v_fn.oid, 'EXECUTE') then
      raise exception 'REABERTURA 030 FALHOU: has_function_privilege(authenticated) permaneceu false em %', v_fn.full_sig
        using errcode = 'P0001';
    end if;

    v_reopened_count := v_reopened_count + 1;
  end loop;

  if v_reopened_count = 0 then
    raise exception 'REABERTURA 030 ABORTADA: inventário automático retornou 0 funções.' using errcode = 'P0001';
  end if;

  raise notice 'REOPEN_030_OK rpcs_reopened=% liturgy_list_rpcs_present=%',
    v_reopened_count,
    (to_regprocedure('public.add_church_liturgy_leader(uuid,uuid,uuid)') is not null
     and to_regprocedure('public.remove_church_liturgy_leader(uuid,uuid,uuid)') is not null);
end;
$$;

commit;
