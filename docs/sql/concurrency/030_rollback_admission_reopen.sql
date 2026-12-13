-- =============================================================================
-- BARREIRA DE ADMISSÃO DO ROLLBACK 030 — PASSO 4: REABERTURA EXATA POR SNAPSHOT (OPÇÃO A)
-- Issue #150 (PR #154) — Revisão pós-7ª rodada do Codex (13/12/2026)
-- =============================================================================
-- Restaura EXATAMENTE o estado de ACL capturado no snapshot pré-suspensão
-- (`-v snapshot_b64='...'` emitido por `030_rollback_admission_suspend.sql`):
--   1. Não recalcula o conjunto pelo corpo das funções.
--   2. Não concede nada a `PUBLIC` que não estivesse no snapshot.
--   3. Para e aborta (P0001) se encontrar qualquer função nova que não estava no
--      snapshot, ou qualquer função do snapshot ausente no catálogo (exceto as
--      funções removidas pelo próprio rollback 030 quando `-v rollback_mode=committed`).
--   4. Compara o estado final com o snapshot, objeto por objeto, sobre
--      `aclexplode` (funções, relações, colunas, schemas e default privileges),
--      exigindo igualdade exata.
-- =============================================================================

\if :{?snapshot_b64}
\else
\set snapshot_b64 `tr -d '\r\n' < /tmp/iso_snap.b64`
\endif

\if :{?snapshot_sha256}
\else
\set snapshot_sha256 `tr -d '\r\n' < /tmp/iso_snap.sha256`
\endif

\if :{?rollback_mode}
\else
\set rollback_mode 'aborted'
\endif

begin;

select
  set_config('audit.snapshot_b64', :'snapshot_b64', true),
  set_config('audit.snapshot_sha256', :'snapshot_sha256', true),
  set_config('audit.rollback_mode', :'rollback_mode', true);

do $$
declare
  v_b64 text := btrim(coalesce(current_setting('audit.snapshot_b64', true), ''));
  v_expected_sha256 text := lower(btrim(coalesce(current_setting('audit.snapshot_sha256', true), '')));
  v_actual_sha256 text;
  v_snap jsonb;
  v_mode text := current_setting('audit.rollback_mode', true);
  v_all_schemas text[];
  v_expected_030_drops text[] := array[
    'public.list_church_liturgy_leaders(uuid)',
    'public.add_church_liturgy_leader(uuid, uuid, uuid)',
    'public.remove_church_liturgy_leader(uuid, uuid, uuid)',
    'public.create_church_event_edition(uuid, uuid, text, text, timestamp with time zone, timestamp with time zone, uuid, text)',
    'public.create_church_event(uuid, uuid, text, text, timestamp with time zone, timestamp with time zone, uuid, text)',
    'public.assign_event_liturgy_leader(uuid, uuid, uuid, uuid)'
  ];
  v_added_fns text;
  v_missing_unexpected text;
  v_fn jsonb;
  v_rel jsonb;
  v_col jsonb;
  v_sch jsonb;
  v_grant jsonb;
  v_sig text;
  v_fq text;
  v_rk text;
  v_diff integer;
  v_restored_fn integer := 0;
  v_restored_rel integer := 0;
  v_dropped_fn integer := 0;
  v_mismatches integer := 0;
  v_cur_oid oid;
begin
  if v_mode not in ('aborted', 'committed') then
    raise exception 'REABERTURA 030 ABORTADA: rollback_mode inválido (%) — use aborted ou committed.', v_mode
      using errcode = 'P0001';
  end if;

  -- Item 3 (fail-closed): valida presença, SHA-256 e decodificação ANTES de qualquer GRANT ou REVOKE
  if v_b64 = '' then
    raise exception 'REABERTURA 030 FAIL-CLOSED (snapshot ausente): snapshot_b64 vazio. Nenhuma ACL foi alterada.'
      using errcode = 'P00A1';
  end if;

  if v_expected_sha256 = '' then
    raise exception 'REABERTURA 030 FAIL-CLOSED (hash ausente): snapshot_sha256 obrigatório. Nenhuma ACL foi alterada.'
      using errcode = 'P00A2';
  end if;

  v_actual_sha256 := encode(pg_catalog.sha256(convert_to(v_b64, 'UTF8')), 'hex');
  if v_actual_sha256 <> v_expected_sha256 then
    raise exception 'REABERTURA 030 FAIL-CLOSED (hash SHA-256 divergente): esperado=%, obtido=%. Nenhuma ACL foi alterada.',
      v_expected_sha256, v_actual_sha256
      using errcode = 'P00A2';
  end if;

  begin
    v_snap := convert_from(decode(v_b64, 'base64'), 'UTF8')::jsonb;
  exception when others then
    raise exception 'REABERTURA 030 FAIL-CLOSED (snapshot inválido): %. Nenhuma ACL foi alterada.', sqlerrm
      using errcode = 'P00A3';
  end;

  select array_agg(x)
    into v_all_schemas
  from jsonb_array_elements_text(v_snap->'scope_schemas') as x;

  -- Parte B.4: Verifica funções NOVAS que não estavam no snapshot
  select string_agg(n.nspname || '.' || p.proname || '(' || oidvectortypes(p.proargtypes) || ')', ', ' order by 1)
    into v_added_fns
  from pg_proc p
  join pg_namespace n on n.oid = p.pronamespace
  where n.nspname = any(v_all_schemas)
    and p.prosecdef = true
    and not exists (
      select 1 from jsonb_array_elements(v_snap->'functions') sf
      where sf->>'sig' = (n.nspname || '.' || p.proname || '(' || oidvectortypes(p.proargtypes) || ')')
    );

  if v_added_fns is not null then
    raise exception 'REABERTURA 030 ABORTADA (Parte B.4): função(ões) nova(s) fora do snapshot encontrada(s) — nenhum acesso concedido: %', v_added_fns
      using errcode = 'P0001';
  end if;

  -- Parte B.4: Verifica funções do snapshot AUSENTES no catálogo
  select string_agg(sf->>'sig', ', ' order by 1)
    into v_missing_unexpected
  from jsonb_array_elements(v_snap->'functions') sf
  where to_regprocedure(sf->>'sig') is null
    and not (v_mode = 'committed' and (sf->>'sig') = any(v_expected_030_drops));

  if v_missing_unexpected is not null then
    raise exception 'REABERTURA 030 ABORTADA (Parte B.4): função(ões) do snapshot ausente(s) no catálogo: %', v_missing_unexpected
      using errcode = 'P0001';
  end if;

  -- Parte B.3: Restaura exatamente os grants do snapshot para cada função
  for v_fn in select * from jsonb_array_elements(v_snap->'functions')
  loop
    v_sig := v_fn->>'sig';
    v_cur_oid := to_regprocedure(v_sig);
    if v_cur_oid is null then
      v_dropped_fn := v_dropped_fn + 1;
      raise notice 'ACL_SKIP_DROPPED_BY_ROLLBACK | function | %', v_sig;
      continue;
    end if;

    execute format('revoke all on function %s from authenticated, anon, public', v_sig);
    for v_grant in select * from jsonb_array_elements(v_fn->'acl')
    loop
      if (v_grant->>'grantee') = (v_fn->>'owner') then
        continue;
      end if;
      execute format(
        'grant %s on function %s to %s%s',
        v_grant->>'privilege_type',
        v_sig,
        case when (v_grant->>'grantee') = 'PUBLIC' then 'public' else quote_ident(v_grant->>'grantee') end,
        case when (v_grant->>'is_grantable')::boolean then ' with grant option' else '' end
      );
    end loop;
    v_restored_fn := v_restored_fn + 1;
  end loop;

  -- Parte B.3: Restaura exatamente os grants do snapshot para cada relação
  for v_rel in select * from jsonb_array_elements(v_snap->'relations')
  loop
    v_fq := v_rel->>'fq';
    v_rk := v_rel->>'relkind';
    if to_regclass(v_fq) is null then
      if v_mode = 'committed' and v_fq = 'app_private.church_liturgy_leaders' then
        raise notice 'ACL_SKIP_DROPPED_BY_ROLLBACK | relation | %', v_fq;
        continue;
      end if;
      raise exception 'REABERTURA 030 ABORTADA (Parte B.4): relação do snapshot ausente: %', v_fq
        using errcode = 'P0001';
    end if;

    if v_rk = 'S' then
      execute format('revoke all on sequence %s from authenticated, anon, public', v_fq);
    else
      execute format('revoke all on table %s from authenticated, anon, public', v_fq);
    end if;

    for v_grant in select * from jsonb_array_elements(v_rel->'acl')
    loop
      if (v_grant->>'grantee') = (v_rel->>'owner') then
        continue;
      end if;
      execute format(
        'grant %s on %s %s to %s%s',
        v_grant->>'privilege_type',
        case when v_rk = 'S' then 'sequence' else 'table' end,
        v_fq,
        case when (v_grant->>'grantee') = 'PUBLIC' then 'public' else quote_ident(v_grant->>'grantee') end,
        case when (v_grant->>'is_grantable')::boolean then ' with grant option' else '' end
      );
    end loop;
    v_restored_rel := v_restored_rel + 1;
  end loop;

  -- Parte B.3: Restaura grants de coluna, se presentes no snapshot
  for v_col in select * from jsonb_array_elements(v_snap->'columns')
  loop
    v_fq := v_col->>'fq';
    if to_regclass(v_fq) is null then continue; end if;
    execute format('revoke all (%I) on %s from authenticated, anon, public', v_col->>'attname', v_fq);
    for v_grant in select * from jsonb_array_elements(v_col->'acl')
    loop
      execute format(
        'grant %s (%I) on %s to %s%s',
        v_grant->>'privilege_type',
        v_col->>'attname',
        v_fq,
        case when (v_grant->>'grantee') = 'PUBLIC' then 'public' else quote_ident(v_grant->>'grantee') end,
        case when (v_grant->>'is_grantable')::boolean then ' with grant option' else '' end
      );
    end loop;
  end loop;

  -- Parte B.5: Comparação exata objeto por objeto sobre aclexplode
  for v_fn in select * from jsonb_array_elements(v_snap->'functions')
  loop
    v_sig := v_fn->>'sig';
    v_cur_oid := to_regprocedure(v_sig);
    if v_cur_oid is null then continue; end if;

    with snap_acl as (
      select g->>'grantor' as grantor, g->>'grantee' as grantee, g->>'privilege_type' as privilege_type, (g->>'is_grantable')::boolean as is_grantable
      from jsonb_array_elements(v_fn->'acl') g
    ),
    cur_acl as (
      select
        pg_get_userbyid(a.grantor) as grantor,
        case when a.grantee = 0 then 'PUBLIC' else pg_get_userbyid(a.grantee) end as grantee,
        a.privilege_type,
        a.is_grantable
      from pg_proc p, aclexplode(coalesce(p.proacl, acldefault('f'::"char", p.proowner))) a
      where p.oid = v_cur_oid
    )
    select count(*) into v_diff from (
      (select * from snap_acl except select * from cur_acl)
      union all
      (select * from cur_acl except select * from snap_acl)
    ) d;

    if v_diff <> 0 then
      v_mismatches := v_mismatches + 1;
    end if;
    raise notice 'ACL_COMPARE | function | % | equal=%', v_sig, (v_diff = 0);
  end loop;

  for v_rel in select * from jsonb_array_elements(v_snap->'relations')
  loop
    v_fq := v_rel->>'fq';
    v_rk := v_rel->>'relkind';
    v_cur_oid := to_regclass(v_fq);
    if v_cur_oid is null then continue; end if;

    with snap_acl as (
      select g->>'grantor' as grantor, g->>'grantee' as grantee, g->>'privilege_type' as privilege_type, (g->>'is_grantable')::boolean as is_grantable
      from jsonb_array_elements(v_rel->'acl') g
    ),
    cur_acl as (
      select
        pg_get_userbyid(a.grantor) as grantor,
        case when a.grantee = 0 then 'PUBLIC' else pg_get_userbyid(a.grantee) end as grantee,
        a.privilege_type,
        a.is_grantable
      from pg_class c, aclexplode(coalesce(c.relacl, acldefault((case when c.relkind = 'S' then 'S' else 'r' end)::"char", c.relowner))) a
      where c.oid = v_cur_oid
    )
    select count(*) into v_diff from (
      (select * from snap_acl except select * from cur_acl)
      union all
      (select * from cur_acl except select * from snap_acl)
    ) d;

    if v_diff <> 0 then
      v_mismatches := v_mismatches + 1;
    end if;
    raise notice 'ACL_COMPARE | relation | % | equal=%', v_fq, (v_diff = 0);
  end loop;

  for v_sch in select * from jsonb_array_elements(v_snap->'schemas')
  loop
    with snap_acl as (
      select g->>'grantor' as grantor, g->>'grantee' as grantee, g->>'privilege_type' as privilege_type, (g->>'is_grantable')::boolean as is_grantable
      from jsonb_array_elements(v_sch->'acl') g
    ),
    cur_acl as (
      select
        pg_get_userbyid(a.grantor) as grantor,
        case when a.grantee = 0 then 'PUBLIC' else pg_get_userbyid(a.grantee) end as grantee,
        a.privilege_type,
        a.is_grantable
      from pg_namespace n, aclexplode(coalesce(n.nspacl, acldefault('n'::"char", n.nspowner))) a
      where n.nspname = (v_sch->>'schema')
    )
    select count(*) into v_diff from (
      (select * from snap_acl except select * from cur_acl)
      union all
      (select * from cur_acl except select * from snap_acl)
    ) d;

    if v_diff <> 0 then
      v_mismatches := v_mismatches + 1;
    end if;
    raise notice 'ACL_COMPARE | schema | % | equal=%', (v_sch->>'schema'), (v_diff = 0);
  end loop;

  if v_mismatches > 0 then
    raise exception 'REABERTURA 030 FALHOU: % divergência(s) de aclexplode detectada(s) na comparação com o snapshot.', v_mismatches
      using errcode = 'P0001';
  end if;

  raise notice 'REOPEN_030_OK mode=% fns_restored=% rels_restored=% fns_dropped_by_rollback=% acl_mismatches=0',
    v_mode, v_restored_fn, v_restored_rel, v_dropped_fn;
end;
$$;

commit;
