-- =============================================================================
-- BARREIRA DE ADMISSÃO DO ROLLBACK 030 — PASSO 1: SUSPENSÃO AUTOMÁTICA (OPÇÃO A)
-- Issue #150 (PR #154) — Revisão corretiva 6 (pós-5ª rodada do Codex, 12/12/2026)
-- =============================================================================
-- OPÇÃO A (INVENTÁRIO AUTOMÁTICO — SEM LISTA FIXA):
--   1. Gera dinamicamente no próprio script o inventário de TODAS as funções
--      SECURITY DEFINER em `public` (e em `app_private` quando chamadas por
--      `public`) cujo corpo executa gravação (`INSERT INTO`, `UPDATE` ou
--      `DELETE FROM`) em qualquer tabela do escopo (`members`,
--      `access_invitations`, `church_access`, `churches`, `audit_entries`,
--      `command_receipts`, `events`, `event_planning_receipts`,
--      `church_liturgy_leaders`, `member_permission_receipts`, `event_items`,
--      `assignments`, `teams`, `team_memberships`, `team_roles`,
--      `member_qualifications`, `access_requests`, `event_types`,
--      `standard_activities`, `service_templates`, `service_template_activities`,
--      `service_template_parallel_services`, `event_type_activity_receipts`,
--      `service_template_receipts`).
--   2. Valida cada assinatura encontrada via `to_regprocedure` antes do REVOKE
--      e revoga `EXECUTE` de `authenticated` e `anon`.
--   3. Revoga acessos diretos de `authenticated` e `anon` em TODAS as tabelas
--      de `app_private` (dinamicamente via catálogo).
--   4. CAMINHOS FORA DE RPCs (Parte B): jobs externos, Edge Functions e
--      qualquer conexão com papel de serviço (`service_role`) ou de dono
--      (`postgres`/`supabase_admin`) NÃO são cobertos por `REVOKE EXECUTE` de
--      `authenticated`/`anon`. A regra operacional obrigatória é pausar essas
--      integrações antes da drenagem (Passo 2) — mesmo não havendo `pg_cron`
--      nem `pgmq` instalados no baseline canônico.
-- =============================================================================

begin;

do $$
declare
  v_fn record;
  v_tbl record;
  v_revoked_fn_count integer := 0;
  v_revoked_tbl_count integer := 0;
  v_scope_regex constant text :=
    '(insert[[:space:]]+into|update[[:space:]]+(only[[:space:]]+)?|delete[[:space:]]+from)[[:space:]]*(app_private\.)?(members|access_invitations|church_access|churches|audit_entries|command_receipts|events|event_planning_receipts|church_liturgy_leaders|member_permission_receipts|event_items|assignments|teams|team_memberships|team_roles|member_qualifications|access_requests|event_types|standard_activities|service_templates|service_template_activities|service_template_parallel_services|event_type_activity_receipts|service_template_receipts)\y';
begin
  -- 1. Inventário automático de funções SECURITY DEFINER escritoras (public + app_private chamadas por public)
  for v_fn in
    with public_bodies as (
      select coalesce(string_agg(p.prosrc, E'\n'), '') as all_src
      from pg_proc p
      join pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'public'
    )
    select distinct
      p.oid,
      n.nspname as schema_name,
      (n.nspname || '.' || p.proname || '(' || oidvectortypes(p.proargtypes) || ')') as full_sig
    from pg_proc p
    join pg_namespace n on n.oid = p.pronamespace
    cross join public_bodies pb
    where p.prosecdef = true
      and (
        n.nspname = 'public'
        or (n.nspname = 'app_private' and pb.all_src ~* ('app_private\.' || p.proname || '\y'))
      )
      and p.prosrc ~* v_scope_regex
    order by 3
  loop
    if to_regprocedure(v_fn.full_sig) is null then
      raise exception 'SUSPENSÃO 030 ABORTADA: assinatura do inventário não resolvida por to_regprocedure: %', v_fn.full_sig
        using errcode = 'P0001';
    end if;

    execute format('revoke execute on function %s from authenticated, anon', v_fn.full_sig);
    v_revoked_fn_count := v_revoked_fn_count + 1;
    raise notice 'SUSPEND_030_INV_OK idx=% oid=% sig=%', v_revoked_fn_count, v_fn.oid, v_fn.full_sig;
  end loop;

  if v_revoked_fn_count = 0 then
    raise exception 'SUSPENSÃO 030 ABORTADA: inventário automático retornou 0 funções escritoras.' using errcode = 'P0001';
  end if;

  -- 2. Revoga acessos diretos de authenticated e anon em todas as tabelas de app_private
  for v_tbl in
    select n.nspname || '.' || c.relname as full_tbl
    from pg_class c
    join pg_namespace n on n.oid = c.relnamespace
    where n.nspname = 'app_private'
      and c.relkind = 'r'
    order by 1
  loop
    execute format('revoke all on table %s from authenticated, anon', v_tbl.full_tbl);
    v_revoked_tbl_count := v_revoked_tbl_count + 1;
  end loop;

  raise notice 'SUSPEND_030_COMMIT_READY rpcs_revoked=% tables_revoked=% roles=authenticated,anon',
    v_revoked_fn_count, v_revoked_tbl_count;
end;
$$;

commit;
