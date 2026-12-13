-- =============================================================================
-- BARREIRA DE ADMISSÃO DO ROLLBACK 030 — TRANSAÇÃO ÚNICA: VALIDAÇÃO + ROLLBACK + REABERTURA + COMPARAÇÃO (OPÇÃO A)
-- Issue #150 (PR #154) — Revisão pós-8ª rodada do Codex (13/12/2026)
-- =============================================================================
-- Executa em uma ÚNICA transação (`BEGIN ISOLATION LEVEL READ COMMITTED` ... `COMMIT`):
--   (a) Validação fail-closed do snapshot (presença, SHA-256, JSON, estrutura, contagens, PR/config e operation_id).
--   (b) Quando `-v rollback_mode=committed`, executa o rollback (`030_rollback_church_liturgy_leaders.sql`, sem GRANT).
--   (c) Reabertura exata de ACL (funções, relações, colunas, schemas e default_acls, com grantor).
--   (d) Comparação exata via `aclexplode` + medição de acesso efetivo pré-COMMIT.
-- Qualquer falha em (a), (b), (c) ou (d) aborta a transação inteira, inclusive o rollback.
-- =============================================================================

\if :{?snapshot_b64}
\else
\set snapshot_b64 `tr -d '\r\n' < /tmp/iso_snap.b64`
\endif

\if :{?snapshot_sha256}
\else
\set snapshot_sha256 `tr -d '\r\n' < /tmp/iso_snap.sha256`
\endif

\if :{?expected_operation_id}
\else
\set expected_operation_id ''
\endif

\if :{?rollback_mode}
\else
\set rollback_mode 'aborted'
\endif

\if :{?test_inject_diff}
\else
\set test_inject_diff 'none'
\endif

\if :{?rollback_include}
\else
\set rollback_include 'docs/sql/030_rollback_church_liturgy_leaders.sql'
\endif

begin isolation level read committed;

set local lock_timeout = '5s';
set local statement_timeout = '30s';

select
  set_config('audit.snapshot_b64', :'snapshot_b64', true),
  set_config('audit.snapshot_sha256', :'snapshot_sha256', true),
  set_config('audit.expected_operation_id', :'expected_operation_id', true),
  set_config('audit.rollback_mode', :'rollback_mode', true),
  set_config('audit.test_inject_diff', :'test_inject_diff', true);

-- =============================================================================
-- (a) VALIDAÇÃO FAIL-CLOSED E ESTRUTURAL DO SNAPSHOT (ANTES DE QUALQUER GRANT/REVOKE/ROLLBACK)
-- =============================================================================
do $$
declare
  v_b64 text := btrim(coalesce(current_setting('audit.snapshot_b64', true), ''));
  v_expected_sha256 text := lower(btrim(coalesce(current_setting('audit.snapshot_sha256', true), '')));
  v_expected_op_id text := btrim(coalesce(current_setting('audit.expected_operation_id', true), ''));
  v_mode text := current_setting('audit.rollback_mode', true);
  v_grantor text;
  v_cur_user text := current_user;
  v_actual_sha256 text;
  v_snap jsonb;
  v_req_keys text[] := array[
    'pr', 'issue', 'config', 'database', 'script_version', 'suspended_at',
    'operation_id', 'function_count', 'relation_count', 'column_count',
    'exposed_schemas', 'scope_schemas', 'functions', 'relations', 'columns',
    'schemas', 'default_acls'
  ];
  v_k text;
begin
  if v_mode not in ('aborted', 'committed') then
    raise exception 'REABERTURA 030 ABORTADA: rollback_mode inválido (%) — use aborted ou committed.', v_mode
      using errcode = 'P0001';
  end if;

  if v_expected_op_id = '' then
    raise exception 'REABERTURA 030 FAIL-CLOSED (âncora ausente): expected_operation_id obrigatório. Nenhuma ACL foi alterada.'
      using errcode = 'P00A5';
  end if;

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

  if jsonb_typeof(v_snap) <> 'object' then
    raise exception 'REABERTURA 030 FAIL-CLOSED (estrutura inválida): raiz JSON não é objeto.'
      using errcode = 'P00A4';
  end if;

  foreach v_k in array v_req_keys loop
    if not (v_snap ? v_k) or (v_snap->v_k) = 'null'::jsonb then
      raise exception 'REABERTURA 030 FAIL-CLOSED (estrutura inválida): campo obrigatório ausente ou nulo (%).', v_k
        using errcode = 'P00A4';
    end if;
  end loop;

  if jsonb_typeof(v_snap->'pr') <> 'string'
     or jsonb_typeof(v_snap->'issue') <> 'string'
     or jsonb_typeof(v_snap->'config') <> 'string'
     or jsonb_typeof(v_snap->'database') <> 'string'
     or jsonb_typeof(v_snap->'script_version') <> 'string'
     or jsonb_typeof(v_snap->'suspended_at') <> 'string'
     or jsonb_typeof(v_snap->'operation_id') <> 'string'
     or jsonb_typeof(v_snap->'function_count') <> 'number'
     or jsonb_typeof(v_snap->'relation_count') <> 'number'
     or jsonb_typeof(v_snap->'column_count') <> 'number'
     or jsonb_typeof(v_snap->'exposed_schemas') <> 'array'
     or jsonb_typeof(v_snap->'scope_schemas') <> 'array'
     or jsonb_typeof(v_snap->'functions') <> 'array'
     or jsonb_typeof(v_snap->'relations') <> 'array'
     or jsonb_typeof(v_snap->'columns') <> 'array'
     or jsonb_typeof(v_snap->'schemas') <> 'array'
     or jsonb_typeof(v_snap->'default_acls') <> 'array' then
    raise exception 'REABERTURA 030 FAIL-CLOSED (estrutura inválida): tipo(s) de campo incorreto(s) no snapshot.'
      using errcode = 'P00A4';
  end if;

  if (v_snap->>'pr') <> '154' or (v_snap->>'issue') <> '150' or (v_snap->>'config') <> '026 + 030' then
    raise exception 'REABERTURA 030 FAIL-CLOSED (escopo divergente): esperado pr=154/issue=150/config=026 + 030, obtido pr=%/issue=%/config=%.',
      (v_snap->>'pr'), (v_snap->>'issue'), (v_snap->>'config')
      using errcode = 'P00A4';
  end if;

  if (v_snap->>'database') <> current_database() then
    raise exception 'REABERTURA 030 FAIL-CLOSED (base divergente): esperado=%, snapshot=%.',
      current_database(), (v_snap->>'database')
      using errcode = 'P00A4';
  end if;

  if (v_snap->>'operation_id') <> v_expected_op_id then
    raise exception 'REABERTURA 030 FAIL-CLOSED (âncora divergente): expected_operation_id=%, snapshot=%.',
      v_expected_op_id, (v_snap->>'operation_id')
      using errcode = 'P00A4';
  end if;

  if (v_snap->>'function_count')::integer <> jsonb_array_length(v_snap->'functions')
     or (v_snap->>'relation_count')::integer <> jsonb_array_length(v_snap->'relations')
     or (v_snap->>'column_count')::integer <> jsonb_array_length(v_snap->'columns') then
    raise exception 'REABERTURA 030 FAIL-CLOSED (contagem inconsistente): fn=%/%, rel=%/%, col=%/%.',
      (v_snap->>'function_count'), jsonb_array_length(v_snap->'functions'),
      (v_snap->>'relation_count'), jsonb_array_length(v_snap->'relations'),
      (v_snap->>'column_count'), jsonb_array_length(v_snap->'columns')
      using errcode = 'P00A4';
  end if;

  raise notice 'SNAPSHOT_STRUCTURAL_OK pr=% issue=% config=% operation_id=% fns=% rels=% cols=%',
    (v_snap->>'pr'), (v_snap->>'issue'), (v_snap->>'config'), (v_snap->>'operation_id'),
    (v_snap->>'function_count'), (v_snap->>'relation_count'), (v_snap->>'column_count');

  -- Item 3.1: Verificação prévia de concedente (grantor) ANTES de qualquer GRANT/REVOKE/rollback
  for v_grantor in
    select distinct grantor from (
      select g->>'grantor' as grantor
      from jsonb_array_elements(v_snap->'functions') obj, jsonb_array_elements(obj->'acl') g
      where (g->>'grantee') <> (obj->>'owner')
      union
      select g->>'grantor' as grantor
      from jsonb_array_elements(v_snap->'relations') obj, jsonb_array_elements(obj->'acl') g
      where (g->>'grantee') <> (obj->>'owner')
      union
      select g->>'grantor' as grantor
      from jsonb_array_elements(v_snap->'columns') obj, jsonb_array_elements(obj->'acl') g
      union
      select g->>'grantor' as grantor
      from jsonb_array_elements(v_snap->'schemas') obj, jsonb_array_elements(obj->'acl') g
      where (g->>'grantee') <> (obj->>'owner')
      union
      select g->>'grantor' as grantor
      from jsonb_array_elements(v_snap->'default_acls') obj, jsonb_array_elements(obj->'acl') g
    ) t
    where grantor is not null and grantor <> v_cur_user
    order by 1
  loop
    if not pg_has_role(v_cur_user, v_grantor, 'SET') then
      raise exception 'REABERTURA 030 FAIL-CLOSED (concedente inassumível): papel executor (%) não pode assumir grantor=% para restaurar ACL. Nenhuma ACL foi alterada.',
        v_cur_user, v_grantor
        using errcode = 'P00A6';
    end if;
  end loop;
  raise notice 'GRANTOR_PRECHECK_OK executor=%', v_cur_user;
end;
$$;

-- =============================================================================
-- (b) MUDANÇAS DO ROLLBACK NA MESMA TRANSAÇÃO (APENAS SE rollback_mode = 'committed')
-- =============================================================================
select (:'rollback_mode' = 'committed') as is_committed \gset
\if :is_committed
\set skip_tx_wrapper 1
\i :rollback_include
\endif

-- =============================================================================
-- (c) REABERTURA EXATA + (d) COMPARAÇÃO FINAL + MEDIÇÃO PRÉ-COMMIT
-- =============================================================================
do $$
declare
  v_b64 text := btrim(coalesce(current_setting('audit.snapshot_b64', true), ''));
  v_snap jsonb := convert_from(decode(v_b64, 'base64'), 'UTF8')::jsonb;
  v_mode text := current_setting('audit.rollback_mode', true);
  v_inject text := current_setting('audit.test_inject_diff', true);
  v_all_schemas text[];
  v_expected_030_drops text[] := array[
    'public.list_church_liturgy_leaders(uuid)',
    'public.add_church_liturgy_leader(uuid, uuid, uuid)',
    'public.remove_church_liturgy_leader(uuid, uuid, uuid)',
    'public.create_church_event_edition(uuid, uuid, text, text, timestamp with time zone, timestamp with time zone, uuid, text)',
    'public.create_church_event(uuid, uuid, text, text, timestamp with time zone, timestamp with time zone, uuid, text)',
    'public.assign_event_liturgy_leader(uuid, uuid, uuid, uuid, integer)'
  ];
  v_added_fns text;
  v_missing_unexpected text;
  v_fn jsonb;
  v_rel jsonb;
  v_col jsonb;
  v_sch jsonb;
  v_da jsonb;
  v_da_rec record;
  v_grant jsonb;
  v_sig text;
  v_fq text;
  v_rk text;
  v_grantor text;
  v_grantee text;
  v_obj_kw text;
  v_cur_user text := current_user;
  v_diff integer;
  v_restored_fn integer := 0;
  v_restored_rel integer := 0;
  v_restored_col integer := 0;
  v_restored_da integer := 0;
  v_dropped_fn integer := 0;
  v_mismatches integer := 0;
  v_cur_oid oid;
  v_priv_unexpected integer := 0;
  v_priv_lines text := '';
  v_priv_fn_cnt integer := 0;
  v_priv_rel_cnt integer := 0;
  v_priv_col_cnt integer := 0;
  v_role text;
  v_exp_exec boolean;
  v_act_exec boolean;
  v_exp_rel boolean;
  v_act_rel boolean;
  v_exp_col boolean;
  v_act_col boolean;
begin
  select array_agg(x)
    into v_all_schemas
  from jsonb_array_elements_text(v_snap->'scope_schemas') as x;

  -- Verifica funções NOVAS que não estavam no snapshot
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

  -- Verifica funções do snapshot AUSENTES no catálogo
  select string_agg(sf->>'sig', ', ' order by 1)
    into v_missing_unexpected
  from jsonb_array_elements(v_snap->'functions') sf
  where to_regprocedure(sf->>'sig') is null
    and not (v_mode = 'committed' and (sf->>'sig') = any(v_expected_030_drops));

  if v_missing_unexpected is not null then
    raise exception 'REABERTURA 030 ABORTADA (Parte B.4): função(ões) do snapshot ausente(s) no catálogo: %', v_missing_unexpected
      using errcode = 'P0001';
  end if;

  -- Restaura funções com o mesmo concedente (grantor)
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
      v_grantee := v_grant->>'grantee';
      v_grantor := v_grant->>'grantor';
      if v_grantee = (v_fn->>'owner') then
        continue;
      end if;
      if v_grantor <> v_cur_user then
        if pg_has_role(v_cur_user, v_grantor, 'SET') then
          execute format('set local role %I', v_grantor);
        else
          raise exception 'REABERTURA 030 ABORTADA: sessão (%) sem permissão SET ROLE para restaurar grantor=% em %.',
            v_cur_user, v_grantor, v_sig using errcode = 'P0001';
        end if;
      end if;
      execute format(
        'grant %s on function %s to %s%s',
        v_grant->>'privilege_type',
        v_sig,
        case when v_grantee = 'PUBLIC' then 'public' else quote_ident(v_grantee) end,
        case when (v_grant->>'is_grantable')::boolean then ' with grant option' else '' end
      );
      if v_grantor <> v_cur_user then
        execute 'reset role';
      end if;
    end loop;
    v_restored_fn := v_restored_fn + 1;
  end loop;

  -- Restaura relações com o mesmo concedente (grantor)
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
      v_grantee := v_grant->>'grantee';
      v_grantor := v_grant->>'grantor';
      if v_grantee = (v_rel->>'owner') then
        continue;
      end if;
      if v_grantor <> v_cur_user then
        if pg_has_role(v_cur_user, v_grantor, 'SET') then
          execute format('set local role %I', v_grantor);
        else
          raise exception 'REABERTURA 030 ABORTADA: sessão (%) sem permissão SET ROLE para restaurar grantor=% em %.',
            v_cur_user, v_grantor, v_fq using errcode = 'P0001';
        end if;
      end if;
      execute format(
        'grant %s on %s %s to %s%s',
        v_grant->>'privilege_type',
        case when v_rk = 'S' then 'sequence' else 'table' end,
        v_fq,
        case when v_grantee = 'PUBLIC' then 'public' else quote_ident(v_grantee) end,
        case when (v_grant->>'is_grantable')::boolean then ' with grant option' else '' end
      );
      if v_grantor <> v_cur_user then
        execute 'reset role';
      end if;
    end loop;
    v_restored_rel := v_restored_rel + 1;
  end loop;

  -- Restaura colunas (todas as colunas do snapshot, inclusive attacl NULL) com grantor
  for v_col in select * from jsonb_array_elements(v_snap->'columns')
  loop
    v_fq := v_col->>'fq';
    if to_regclass(v_fq) is null then
      if v_mode = 'committed' and v_fq = 'app_private.church_liturgy_leaders' then
        continue;
      end if;
      raise exception 'REABERTURA 030 ABORTADA: relação de coluna ausente: %', v_fq using errcode = 'P0001';
    end if;
    execute format('revoke all (%I) on %s from authenticated, anon, public', v_col->>'attname', v_fq);
    for v_grant in select * from jsonb_array_elements(v_col->'acl')
    loop
      v_grantee := v_grant->>'grantee';
      v_grantor := v_grant->>'grantor';
      if v_grantor <> v_cur_user then
        if pg_has_role(v_cur_user, v_grantor, 'SET') then
          execute format('set local role %I', v_grantor);
        else
          raise exception 'REABERTURA 030 ABORTADA: sessão (%) sem permissão SET ROLE para restaurar grantor=% em coluna %.%.',
            v_cur_user, v_grantor, v_fq, (v_col->>'attname') using errcode = 'P0001';
        end if;
      end if;
      execute format(
        'grant %s (%I) on %s to %s%s',
        v_grant->>'privilege_type',
        v_col->>'attname',
        v_fq,
        case when v_grantee = 'PUBLIC' then 'public' else quote_ident(v_grantee) end,
        case when (v_grant->>'is_grantable')::boolean then ' with grant option' else '' end
      );
      if v_grantor <> v_cur_user then
        execute 'reset role';
      end if;
    end loop;
    v_restored_col := v_restored_col + 1;
  end loop;

  -- Restaura default_acls (pg_default_acl) nos schemas de escopo com grantor
  for v_da_rec in
    select n.nspname as schema, pg_get_userbyid(d.defaclrole) as role, d.defaclobjtype as objtype,
      case when a.grantee = 0 then 'PUBLIC' else pg_get_userbyid(a.grantee) end as grantee,
      pg_get_userbyid(a.grantor) as grantor,
      a.privilege_type
    from pg_default_acl d
    join pg_namespace n on n.oid = d.defaclnamespace
    cross join lateral aclexplode(d.defaclacl) a
    where n.nspname = any(v_all_schemas)
  loop
    v_obj_kw := case v_da_rec.objtype
      when 'r' then 'tables'
      when 'S' then 'sequences'
      when 'f' then 'functions'
      when 'T' then 'types'
      when 'n' then 'schemas'
      else null
    end;
    if v_obj_kw is not null then
      if v_da_rec.grantor <> v_cur_user and pg_has_role(v_cur_user, v_da_rec.grantor, 'SET') then
        execute format('set local role %I', v_da_rec.grantor);
      end if;
      execute format(
        'alter default privileges for role %I in schema %I revoke %s on %s from %s',
        v_da_rec.role, v_da_rec.schema, v_da_rec.privilege_type, v_obj_kw,
        case when v_da_rec.grantee = 'PUBLIC' then 'public' else quote_ident(v_da_rec.grantee) end
      );
      if v_da_rec.grantor <> v_cur_user then
        execute 'reset role';
      end if;
    end if;
  end loop;

  for v_da in select * from jsonb_array_elements(v_snap->'default_acls')
  loop
    v_obj_kw := case (v_da->>'objtype')
      when 'r' then 'tables'
      when 'S' then 'sequences'
      when 'f' then 'functions'
      when 'T' then 'types'
      when 'n' then 'schemas'
      else null
    end;
    for v_grant in select * from jsonb_array_elements(v_da->'acl')
    loop
      v_grantee := v_grant->>'grantee';
      v_grantor := v_grant->>'grantor';
      if v_grantor <> v_cur_user then
        if pg_has_role(v_cur_user, v_grantor, 'SET') then
          execute format('set local role %I', v_grantor);
        else
          raise exception 'REABERTURA 030 ABORTADA: sessão (%) sem permissão SET ROLE para restaurar grantor=% em default_acl.',
            v_cur_user, v_grantor using errcode = 'P0001';
        end if;
      end if;
      execute format(
        'alter default privileges for role %I in schema %I grant %s on %s to %s%s',
        (v_da->>'role'), (v_da->>'schema'),
        (v_grant->>'privilege_type'), v_obj_kw,
        case when v_grantee = 'PUBLIC' then 'public' else quote_ident(v_grantee) end,
        case when (v_grant->>'is_grantable')::boolean then ' with grant option' else '' end
      );
      if v_grantor <> v_cur_user then
        execute 'reset role';
      end if;
      v_restored_da := v_restored_da + 1;
    end loop;
  end loop;

  -- Injeção proposital para prova de detecção (Bloco 3.6; default 'none')
  if v_inject = 'col' then
    execute 'grant select (id) on app_private.members to authenticated';
  elsif v_inject = 'defacl' then
    execute 'alter default privileges in schema app_private grant select on tables to authenticated';
  end if;

  -- (d) Comparação exata objeto por objeto sobre aclexplode (funções, relações, colunas, schemas, default_acls)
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
      select pg_get_userbyid(a.grantor) as grantor,
        case when a.grantee = 0 then 'PUBLIC' else pg_get_userbyid(a.grantee) end as grantee,
        a.privilege_type, a.is_grantable
      from pg_proc p, aclexplode(coalesce(p.proacl, acldefault('f'::"char", p.proowner))) a
      where p.oid = v_cur_oid
    )
    select count(*) into v_diff from ((select * from snap_acl except select * from cur_acl) union all (select * from cur_acl except select * from snap_acl)) d;
    if v_diff <> 0 then v_mismatches := v_mismatches + 1; end if;
    raise notice 'ACL_COMPARE | function | % | equal=%', v_sig, (v_diff = 0);
  end loop;

  for v_rel in select * from jsonb_array_elements(v_snap->'relations')
  loop
    v_fq := v_rel->>'fq';
    v_cur_oid := to_regclass(v_fq);
    if v_cur_oid is null then continue; end if;

    with snap_acl as (
      select g->>'grantor' as grantor, g->>'grantee' as grantee, g->>'privilege_type' as privilege_type, (g->>'is_grantable')::boolean as is_grantable
      from jsonb_array_elements(v_rel->'acl') g
    ),
    cur_acl as (
      select pg_get_userbyid(a.grantor) as grantor,
        case when a.grantee = 0 then 'PUBLIC' else pg_get_userbyid(a.grantee) end as grantee,
        a.privilege_type, a.is_grantable
      from pg_class c, aclexplode(coalesce(c.relacl, acldefault((case when c.relkind = 'S' then 'S' else 'r' end)::"char", c.relowner))) a
      where c.oid = v_cur_oid
    )
    select count(*) into v_diff from ((select * from snap_acl except select * from cur_acl) union all (select * from cur_acl except select * from snap_acl)) d;
    if v_diff <> 0 then v_mismatches := v_mismatches + 1; end if;
    raise notice 'ACL_COMPARE | relation | % | equal=%', v_fq, (v_diff = 0);
  end loop;

  for v_col in select * from jsonb_array_elements(v_snap->'columns')
  loop
    v_fq := v_col->>'fq';
    v_cur_oid := to_regclass(v_fq);
    if v_cur_oid is null then continue; end if;

    with snap_acl as (
      select g->>'grantor' as grantor, g->>'grantee' as grantee, g->>'privilege_type' as privilege_type, (g->>'is_grantable')::boolean as is_grantable
      from jsonb_array_elements(v_col->'acl') g
    ),
    cur_acl as (
      select pg_get_userbyid(a.grantor) as grantor,
        case when a.grantee = 0 then 'PUBLIC' else pg_get_userbyid(a.grantee) end as grantee,
        a.privilege_type, a.is_grantable
      from pg_attribute att, aclexplode(att.attacl) a
      where att.attrelid = v_cur_oid and att.attname = (v_col->>'attname') and not att.attisdropped
    )
    select count(*) into v_diff from ((select * from snap_acl except select * from cur_acl) union all (select * from cur_acl except select * from snap_acl)) d;
    if v_diff <> 0 then
      v_mismatches := v_mismatches + 1;
      raise notice 'ACL_COMPARE_DIFF | column | %.% | diff=%', v_fq, (v_col->>'attname'), v_diff;
    end if;
  end loop;

  for v_sch in select * from jsonb_array_elements(v_snap->'schemas')
  loop
    with snap_acl as (
      select g->>'grantor' as grantor, g->>'grantee' as grantee, g->>'privilege_type' as privilege_type, (g->>'is_grantable')::boolean as is_grantable
      from jsonb_array_elements(v_sch->'acl') g
    ),
    cur_acl as (
      select pg_get_userbyid(a.grantor) as grantor,
        case when a.grantee = 0 then 'PUBLIC' else pg_get_userbyid(a.grantee) end as grantee,
        a.privilege_type, a.is_grantable
      from pg_namespace n, aclexplode(coalesce(n.nspacl, acldefault('n'::"char", n.nspowner))) a
      where n.nspname = (v_sch->>'schema')
    )
    select count(*) into v_diff from ((select * from snap_acl except select * from cur_acl) union all (select * from cur_acl except select * from snap_acl)) d;
    if v_diff <> 0 then v_mismatches := v_mismatches + 1; end if;
    raise notice 'ACL_COMPARE | schema | % | equal=%', (v_sch->>'schema'), (v_diff = 0);
  end loop;

  with snap_da as (
    select d->>'schema' as schema, d->>'role' as role, d->>'objtype' as objtype,
      g->>'grantor' as grantor, g->>'grantee' as grantee, g->>'privilege_type' as privilege_type, (g->>'is_grantable')::boolean as is_grantable
    from jsonb_array_elements(v_snap->'default_acls') d,
         jsonb_array_elements(d->'acl') g
  ),
  cur_da as (
    select n.nspname as schema, pg_get_userbyid(d.defaclrole) as role, d.defaclobjtype::text as objtype,
      pg_get_userbyid(a.grantor) as grantor,
      case when a.grantee = 0 then 'PUBLIC' else pg_get_userbyid(a.grantee) end as grantee,
      a.privilege_type, a.is_grantable
    from pg_default_acl d
    join pg_namespace n on n.oid = d.defaclnamespace
    cross join lateral aclexplode(d.defaclacl) a
    where n.nspname = any(v_all_schemas)
  )
  select count(*) into v_diff from ((select * from snap_da except select * from cur_da) union all (select * from cur_da except select * from snap_da)) x;
  if v_diff <> 0 then
    v_mismatches := v_mismatches + 1;
    raise notice 'ACL_COMPARE_DIFF | default_acls | diff=%', v_diff;
  end if;
  raise notice 'ACL_COMPARE | default_acls | all | equal=%', (v_diff = 0);

  if v_mismatches > 0 then
    raise exception 'REABERTURA 030 FALHOU: % divergência(s) de aclexplode detectada(s) na comparação com o snapshot (transação abortada).', v_mismatches
      using errcode = 'P0001';
  end if;

  -- Medição de acesso efetivo ANTES do COMMIT (Bloco 1.3)
  for v_fn in select * from jsonb_array_elements(v_snap->'functions')
  loop
    v_sig := v_fn->>'sig';
    v_cur_oid := to_regprocedure(v_sig);
    if v_cur_oid is null then continue; end if;
    v_priv_fn_cnt := v_priv_fn_cnt + 1;
    foreach v_role in array array['authenticated', 'anon', 'public'] loop
      v_exp_exec := exists (
        select 1 from jsonb_array_elements(v_fn->'acl') g
        where lower(g->>'grantee') = v_role and (g->>'privilege_type') = 'EXECUTE'
      ) or (v_role <> 'public' and exists (
        select 1 from jsonb_array_elements(v_fn->'acl') g
        where (g->>'grantee') = 'PUBLIC' and (g->>'privilege_type') = 'EXECUTE'
      ));
      v_act_exec := has_function_privilege(v_role, v_cur_oid, 'EXECUTE');
      if v_act_exec <> v_exp_exec then
        v_priv_unexpected := v_priv_unexpected + 1;
      end if;
      v_priv_lines := v_priv_lines || format(E'fn|%s|%s|%s\n', v_sig, v_role, v_act_exec);
    end loop;
  end loop;

  for v_rel in select * from jsonb_array_elements(v_snap->'relations')
  loop
    v_fq := v_rel->>'fq';
    v_rk := v_rel->>'relkind';
    v_cur_oid := to_regclass(v_fq);
    if v_cur_oid is null then continue; end if;
    v_priv_rel_cnt := v_priv_rel_cnt + 1;
    foreach v_role in array array['authenticated', 'anon', 'public'] loop
      v_exp_rel := exists (
        select 1 from jsonb_array_elements(v_rel->'acl') g
        where lower(g->>'grantee') = v_role or (v_role <> 'public' and (g->>'grantee') = 'PUBLIC')
      );
      if v_rk = 'S' then
        v_act_rel := has_sequence_privilege(v_role, v_cur_oid, 'USAGE, SELECT, UPDATE');
      else
        v_act_rel := has_table_privilege(v_role, v_cur_oid, 'SELECT, INSERT, UPDATE, DELETE, TRUNCATE, REFERENCES, TRIGGER, MAINTAIN');
      end if;
      if v_act_rel <> v_exp_rel then
        v_priv_unexpected := v_priv_unexpected + 1;
      end if;
      v_priv_lines := v_priv_lines || format(E'rel|%s|%s|%s\n', v_fq, v_role, v_act_rel);
    end loop;
  end loop;

  for v_col in select * from jsonb_array_elements(v_snap->'columns')
  loop
    v_fq := v_col->>'fq';
    v_cur_oid := to_regclass(v_fq);
    if v_cur_oid is null then continue; end if;
    v_priv_col_cnt := v_priv_col_cnt + 1;
    foreach v_role in array array['authenticated', 'anon', 'public'] loop
      v_act_col := has_column_privilege(v_role, v_cur_oid, (v_col->>'attname'), 'SELECT, INSERT, UPDATE, REFERENCES');
      v_exp_col := exists (
        select 1 from jsonb_array_elements(v_col->'acl') g
        where lower(g->>'grantee') = v_role or (v_role <> 'public' and (g->>'grantee') = 'PUBLIC')
      ) or exists (
        select 1 from jsonb_array_elements(v_snap->'relations') r, jsonb_array_elements(r->'acl') g
        where (r->>'fq') = v_fq
          and (g->>'privilege_type') in ('SELECT', 'INSERT', 'UPDATE', 'REFERENCES')
          and (lower(g->>'grantee') = v_role or (v_role <> 'public' and (g->>'grantee') = 'PUBLIC'))
      );
      if v_act_col <> v_exp_col then
        v_priv_unexpected := v_priv_unexpected + 1;
      end if;
      v_priv_lines := v_priv_lines || format(E'col|%s.%s|%s|%s\n', v_fq, (v_col->>'attname'), v_role, v_act_col);
    end loop;
  end loop;

  if v_priv_unexpected > 0 then
    raise exception 'REABERTURA 030 FALHOU: % acesso(s) efetivo(s) inesperado(s) na medição pré-COMMIT.', v_priv_unexpected
      using errcode = 'P0001';
  end if;

  raise notice 'PRE_COMMIT_PRIV_MEASUREMENT mode=% fns=% rels=% cols=% unexpected=0 priv_hash=%',
    v_mode, v_priv_fn_cnt, v_priv_rel_cnt, v_priv_col_cnt, md5(v_priv_lines);
  raise notice 'REOPEN_030_OK mode=% fns_restored=% rels_restored=% cols_restored=% defacls_restored=% fns_dropped_by_rollback=% acl_mismatches=0',
    v_mode, v_restored_fn, v_restored_rel, v_restored_col, v_restored_da, v_dropped_fn;
end;
$$;

commit;
