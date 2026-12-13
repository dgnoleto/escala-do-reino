-- =============================================================================
-- BARREIRA DE ADMISSÃO DO ROLLBACK 030 — PASSO 1: SUSPENSÃO EXAUSTIVA + SNAPSHOT DE ACL (OPÇÃO A)
-- Issue #150 (PR #154) — Revisão pós-7ª rodada do Codex (13/12/2026)
-- =============================================================================
-- OPÇÃO A EXAUSTIVA (SEM CLASSIFICAÇÃO TEXTUAL DE ESCRITORAS):
--   1. Universo: TODAS as funções SECURITY DEFINER de todos os schemas expostos
--      pela API (ex.: `public` e qualquer outro em `exposed_schemas`) e de
--      `app_private`, sem filtro por texto, nome ou corpo.
--   2. Verifica antes da suspensão que `PUBLIC` (`grantee = 0`) NÃO possui
--      `EXECUTE` em nenhuma função do universo nem privilégio em nenhuma relação
--      ou coluna do escopo (aborta com P0001 caso contrário).
--   3. Captura snapshot completo de ACL (`aclexplode`, `proacl`, `relacl`,
--      `attacl`, `nspacl`, `defaclacl`) em JSON codificado em base64 na saída
--      (`ACL_SNAPSHOT_B64|...`), sem criar objetos permanentes no banco.
--   4. Revoga `EXECUTE` de `authenticated`, `anon` e `PUBLIC` em 100% do
--      universo e revoga todos os privilégios de tabela, coluna e sequência
--      das relações de `app_private` e dos schemas expostos.
--   5. LEITURAS INDISPONÍVEIS NA JANELA: chamadas de leitura autenticadas/anon
--      também ficam bloqueadas (42501) durante a janela de rollback — decisão
--      expressa e aceita pelo responsável pelo produto.
--   6. CAMINHOS FORA DA SUSPENSÃO: `service_role`, o dono das funções
--      (`postgres`/`supabase_admin`) e integrações externas (jobs, Edge
--      Functions, conexões de dono) NÃO são cobertos por `REVOKE` e exigem
--      pausa e drenagem operacional antes da janela.
--   7. VERIFY EXAUSTIVO DA JANELA: falha com P0001 se restar qualquer função do
--      universo com `EXECUTE` para `authenticated`, `anon` ou `PUBLIC`
--      (inclusive por herança), qualquer relação/coluna de escopo com privilégio
--      para esses papéis, ou qualquer schema exposto não tratado.
-- =============================================================================

\if :{?exposed_schemas}
\else
\set exposed_schemas 'public'
\endif

begin;

select set_config('audit.exposed_schemas', :'exposed_schemas', true);

do $$
declare
  v_exposed_raw text := current_setting('audit.exposed_schemas', true);
  v_exposed_arr text[];
  v_all_schemas text[];
  v_untreated text;
  v_pub_fn_leaks text;
  v_pub_rel_leaks text;
  v_pub_col_leaks text;
  v_fn record;
  v_rel record;
  v_col record;
  v_snap jsonb;
  v_fns_json jsonb;
  v_rels_json jsonb;
  v_cols_json jsonb;
  v_schemas_json jsonb;
  v_defacls_json jsonb;
  v_op_id uuid := gen_random_uuid();
  v_suspended_at timestamptz := clock_timestamp();
  v_snap_b64 text;
  v_snap_sha256 text;
  v_fn_cnt integer := 0;
  v_rel_cnt integer := 0;
  v_col_cnt integer := 0;
  v_rem_fn text;
  v_rem_rel text;
  v_rem_col text;
begin
  select array_agg(distinct btrim(s))
    into v_exposed_arr
  from unnest(string_to_array(coalesce(v_exposed_raw, 'public'), ',')) as s
  where btrim(s) <> '';

  if v_exposed_arr is null or array_length(v_exposed_arr, 1) = 0 then
    v_exposed_arr := array['public'];
  end if;

  select array_agg(distinct s order by s)
    into v_all_schemas
  from unnest(v_exposed_arr || array['app_private']) as s;

  -- Verifica se todo schema exposto existe no catálogo
  select string_agg(s, ', ')
    into v_untreated
  from unnest(v_exposed_arr) as s
  where not exists (select 1 from pg_namespace n where n.nspname = s);

  if v_untreated is not null then
    raise exception 'SUSPENSÃO 030 ABORTADA: schema(s) exposto(s) ausente(s) no catálogo: %', v_untreated
      using errcode = 'P0001';
  end if;

  raise notice 'SUSPEND_030_SCHEMAS exposed=% scope_all=%', array_to_string(v_exposed_arr, ','), array_to_string(v_all_schemas, ',');

  -- Parte B.6: Verifica antes da suspensão que PUBLIC (grantee = 0) não tem EXECUTE nem privilégio em relações/colunas
  select string_agg(n.nspname || '.' || p.proname || '(' || oidvectortypes(p.proargtypes) || ')', ', ' order by 1)
    into v_pub_fn_leaks
  from pg_proc p
  join pg_namespace n on n.oid = p.pronamespace
  where n.nspname = any(v_all_schemas)
    and p.prosecdef = true
    and exists (
      select 1 from aclexplode(coalesce(p.proacl, acldefault('f'::"char", p.proowner))) a
      where a.grantee = 0
    );

  if v_pub_fn_leaks is not null then
    raise exception 'SUSPENSÃO 030 ABORTADA (Parte B.6): PUBLIC possui EXECUTE prévio em funções do universo: %', v_pub_fn_leaks
      using errcode = 'P0001';
  end if;

  select string_agg(n.nspname || '.' || c.relname, ', ' order by 1)
    into v_pub_rel_leaks
  from pg_class c
  join pg_namespace n on n.oid = c.relnamespace
  where n.nspname = any(v_all_schemas)
    and c.relkind in ('r', 'p', 'v', 'm', 'S', 'f')
    and c.relname not like '\_audit\_%' escape '\'
    and exists (
      select 1 from aclexplode(coalesce(c.relacl, acldefault((case when c.relkind = 'S' then 'S' else 'r' end)::"char", c.relowner))) a
      where a.grantee = 0
    );

  if v_pub_rel_leaks is not null then
    raise exception 'SUSPENSÃO 030 ABORTADA (Parte B.6): PUBLIC possui privilégio prévio em relações do escopo: %', v_pub_rel_leaks
      using errcode = 'P0001';
  end if;

  select string_agg(n.nspname || '.' || c.relname || '.' || att.attname, ', ' order by 1)
    into v_pub_col_leaks
  from pg_attribute att
  join pg_class c on c.oid = att.attrelid
  join pg_namespace n on n.oid = c.relnamespace
  where n.nspname = any(v_all_schemas)
    and c.relkind in ('r', 'p', 'v', 'm', 'f')
    and c.relname not like '\_audit\_%' escape '\'
    and att.attnum > 0 and not att.attisdropped
    and att.attacl is not null
    and exists (select 1 from aclexplode(att.attacl) a where a.grantee = 0);

  if v_pub_col_leaks is not null then
    raise exception 'SUSPENSÃO 030 ABORTADA (Parte B.6): PUBLIC possui privilégio prévio em colunas: %', v_pub_col_leaks
      using errcode = 'P0001';
  end if;

  raise notice 'PUBLIC_PRECHECK_OK public_fn_leaks=0 public_rel_leaks=0 public_col_leaks=0';

  -- Parte B.1: Snapshot completo de ACL antes de qualquer revogação (sem criar objeto no banco)
  select coalesce(jsonb_agg(jsonb_build_object(
      'sig', n.nspname || '.' || p.proname || '(' || oidvectortypes(p.proargtypes) || ')',
      'schema', n.nspname,
      'owner', pg_get_userbyid(p.proowner),
      'proacl', p.proacl::text[],
      'acl', coalesce((
        select jsonb_agg(jsonb_build_object(
          'grantor', pg_get_userbyid(a.grantor),
          'grantee', case when a.grantee = 0 then 'PUBLIC' else pg_get_userbyid(a.grantee) end,
          'privilege_type', a.privilege_type,
          'is_grantable', a.is_grantable
        ) order by a.grantee, a.privilege_type)
        from aclexplode(coalesce(p.proacl, acldefault('f'::"char", p.proowner))) a
      ), '[]'::jsonb)
    ) order by 1), '[]'::jsonb)
  into v_fns_json
  from pg_proc p
  join pg_namespace n on n.oid = p.pronamespace
  where n.nspname = any(v_all_schemas)
    and p.prosecdef = true;

  select coalesce(jsonb_agg(jsonb_build_object(
      'fq', n.nspname || '.' || c.relname,
      'schema', n.nspname,
      'relkind', c.relkind,
      'owner', pg_get_userbyid(c.relowner),
      'relacl', c.relacl::text[],
      'acl', coalesce((
        select jsonb_agg(jsonb_build_object(
          'grantor', pg_get_userbyid(a.grantor),
          'grantee', case when a.grantee = 0 then 'PUBLIC' else pg_get_userbyid(a.grantee) end,
          'privilege_type', a.privilege_type,
          'is_grantable', a.is_grantable
        ) order by a.grantee, a.privilege_type)
        from aclexplode(coalesce(c.relacl, acldefault((case when c.relkind = 'S' then 'S' else 'r' end)::"char", c.relowner))) a
      ), '[]'::jsonb)
    ) order by 1), '[]'::jsonb)
  into v_rels_json
  from pg_class c
  join pg_namespace n on n.oid = c.relnamespace
  where n.nspname = any(v_all_schemas)
    and c.relkind in ('r', 'p', 'v', 'm', 'S', 'f')
    and c.relname not like '\_audit\_%' escape '\';

  select coalesce(jsonb_agg(jsonb_build_object(
      'fq', n.nspname || '.' || c.relname,
      'attname', att.attname,
      'attacl', att.attacl::text[],
      'acl', coalesce((
        select jsonb_agg(jsonb_build_object(
          'grantor', pg_get_userbyid(a.grantor),
          'grantee', case when a.grantee = 0 then 'PUBLIC' else pg_get_userbyid(a.grantee) end,
          'privilege_type', a.privilege_type,
          'is_grantable', a.is_grantable
        ) order by a.grantee, a.privilege_type)
        from aclexplode(att.attacl) a
      ), '[]'::jsonb)
    ) order by 1, 2), '[]'::jsonb)
  into v_cols_json
  from pg_attribute att
  join pg_class c on c.oid = att.attrelid
  join pg_namespace n on n.oid = c.relnamespace
  where n.nspname = any(v_all_schemas)
    and c.relkind in ('r', 'p', 'v', 'm', 'f')
    and c.relname not like '\_audit\_%' escape '\'
    and att.attnum > 0 and not att.attisdropped;

  select coalesce(jsonb_agg(jsonb_build_object(
      'schema', n.nspname,
      'owner', pg_get_userbyid(n.nspowner),
      'nspacl', n.nspacl::text[],
      'acl', coalesce((
        select jsonb_agg(jsonb_build_object(
          'grantor', pg_get_userbyid(a.grantor),
          'grantee', case when a.grantee = 0 then 'PUBLIC' else pg_get_userbyid(a.grantee) end,
          'privilege_type', a.privilege_type,
          'is_grantable', a.is_grantable
        ) order by a.grantee, a.privilege_type)
        from aclexplode(coalesce(n.nspacl, acldefault('n'::"char", n.nspowner))) a
      ), '[]'::jsonb)
    ) order by n.nspname), '[]'::jsonb)
  into v_schemas_json
  from pg_namespace n
  where n.nspname = any(v_all_schemas);

  select coalesce(jsonb_agg(jsonb_build_object(
      'schema', n.nspname,
      'role', pg_get_userbyid(d.defaclrole),
      'objtype', d.defaclobjtype,
      'defaclacl', d.defaclacl::text[],
      'acl', coalesce((
        select jsonb_agg(jsonb_build_object(
          'grantor', pg_get_userbyid(a.grantor),
          'grantee', case when a.grantee = 0 then 'PUBLIC' else pg_get_userbyid(a.grantee) end,
          'privilege_type', a.privilege_type,
          'is_grantable', a.is_grantable
        ) order by a.grantee, a.privilege_type)
        from aclexplode(d.defaclacl) a
      ), '[]'::jsonb)
    ) order by 1, 2, 3), '[]'::jsonb)
  into v_defacls_json
  from pg_default_acl d
  join pg_namespace n on n.oid = d.defaclnamespace
  where n.nspname = any(v_all_schemas);

  v_snap := jsonb_build_object(
    'pr', '154',
    'issue', '150',
    'config', '026 + 030',
    'database', current_database(),
    'script_version', 'v2-single-tx-2026-12-13',
    'suspended_at', v_suspended_at,
    'captured_at', v_suspended_at,
    'operation_id', v_op_id::text,
    'function_count', jsonb_array_length(v_fns_json),
    'relation_count', jsonb_array_length(v_rels_json),
    'column_count', jsonb_array_length(v_cols_json),
    'exposed_schemas', to_jsonb(v_exposed_arr),
    'scope_schemas', to_jsonb(v_all_schemas),
    'functions', v_fns_json,
    'relations', v_rels_json,
    'columns', v_cols_json,
    'schemas', v_schemas_json,
    'default_acls', v_defacls_json
  );

  v_snap_b64 := replace(encode(convert_to(v_snap::text, 'UTF8'), 'base64'), E'\n', '');
  v_snap_sha256 := encode(pg_catalog.sha256(convert_to(v_snap_b64, 'UTF8')), 'hex');
  raise notice 'ACL_OPERATION_ID|%', v_op_id;
  raise notice 'OPERATION_ID_ANCHOR|%|154|026 + 030|%', v_op_id, to_char(v_suspended_at at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US"Z"');
  raise notice 'ACL_SNAPSHOT_B64|%', v_snap_b64;
  raise notice 'ACL_SNAPSHOT_SHA256|%', v_snap_sha256;

  -- Parte A.1 + A.2: Revoga EXECUTE de authenticated, anon e PUBLIC em 100% do universo SECURITY DEFINER
  for v_fn in
    select p.oid, (n.nspname || '.' || p.proname || '(' || oidvectortypes(p.proargtypes) || ')') as full_sig
    from pg_proc p
    join pg_namespace n on n.oid = p.pronamespace
    where n.nspname = any(v_all_schemas)
      and p.prosecdef = true
    order by 2
  loop
    if to_regprocedure(v_fn.full_sig) is null then
      raise exception 'SUSPENSÃO 030 ABORTADA: assinatura não resolvida por to_regprocedure: %', v_fn.full_sig
        using errcode = 'P0001';
    end if;
    execute format('revoke execute on function %s from authenticated, anon, public', v_fn.full_sig);
    v_fn_cnt := v_fn_cnt + 1;
    raise notice 'SUSPEND_030_FN_REVOKED idx=% sig=%', v_fn_cnt, v_fn.full_sig;
  end loop;

  if v_fn_cnt = 0 then
    raise exception 'SUSPENSÃO 030 ABORTADA: universo SECURITY DEFINER retornou 0 funções.' using errcode = 'P0001';
  end if;

  -- Parte A.3a: Revoga privilégios em nível de coluna ANTES do REVOKE ON TABLE (que limpa attacl)
  for v_col in
    select n.nspname || '.' || c.relname as fq, att.attname
    from pg_attribute att
    join pg_class c on c.oid = att.attrelid
    join pg_namespace n on n.oid = c.relnamespace
    where n.nspname = any(v_all_schemas)
      and c.relkind in ('r', 'p', 'v', 'm', 'f')
      and c.relname not like '\_audit\_%' escape '\'
      and att.attnum > 0 and not att.attisdropped
      and att.attacl is not null
    order by 1, 2
  loop
    execute format('revoke all (%I) on %s from authenticated, anon, public', v_col.attname, v_col.fq);
    v_col_cnt := v_col_cnt + 1;
  end loop;

  -- Parte A.3b: Revoga todos os privilégios de relações (tabelas, views, matviews, sequências)
  for v_rel in
    select c.oid, n.nspname || '.' || c.relname as fq, c.relkind
    from pg_class c
    join pg_namespace n on n.oid = c.relnamespace
    where n.nspname = any(v_all_schemas)
      and c.relkind in ('r', 'p', 'v', 'm', 'S', 'f')
      and c.relname not like '\_audit\_%' escape '\'
    order by 2
  loop
    if v_rel.relkind = 'S' then
      execute format('revoke all on sequence %s from authenticated, anon, public', v_rel.fq);
    else
      execute format('revoke all on table %s from authenticated, anon, public', v_rel.fq);
    end if;
    v_rel_cnt := v_rel_cnt + 1;
    raise notice 'SUSPEND_030_REL_REVOKED idx=% rel=% kind=%', v_rel_cnt, v_rel.fq, v_rel.relkind;
  end loop;

  -- Parte A.5: Verify exaustivo na própria janela de suspensão
  select string_agg(n.nspname || '.' || p.proname || '(' || oidvectortypes(p.proargtypes) || ')', ', ' order by 1)
    into v_rem_fn
  from pg_proc p
  join pg_namespace n on n.oid = p.pronamespace
  where n.nspname = any(v_all_schemas)
    and p.prosecdef = true
    and (
      has_function_privilege('authenticated', p.oid, 'EXECUTE')
      or has_function_privilege('anon', p.oid, 'EXECUTE')
      or has_function_privilege('public', p.oid, 'EXECUTE')
    );

  if v_rem_fn is not null then
    raise exception 'VERIFY JANELA 030 FALHOU: função(ões) com EXECUTE remanescente para authenticated/anon/PUBLIC: %', v_rem_fn
      using errcode = 'P0001';
  end if;

  select string_agg(n.nspname || '.' || c.relname, ', ' order by 1)
    into v_rem_rel
  from pg_class c
  join pg_namespace n on n.oid = c.relnamespace
  where n.nspname = any(v_all_schemas)
    and c.relkind in ('r', 'p', 'v', 'm', 'S', 'f')
    and c.relname not like '\_audit\_%' escape '\'
    and (
      case when c.relkind = 'S' then
        has_sequence_privilege('authenticated', c.oid, 'USAGE, SELECT, UPDATE')
        or has_sequence_privilege('anon', c.oid, 'USAGE, SELECT, UPDATE')
        or has_sequence_privilege('public', c.oid, 'USAGE, SELECT, UPDATE')
      else
        has_table_privilege('authenticated', c.oid, 'SELECT, INSERT, UPDATE, DELETE, TRUNCATE, REFERENCES, TRIGGER, MAINTAIN')
        or has_table_privilege('anon', c.oid, 'SELECT, INSERT, UPDATE, DELETE, TRUNCATE, REFERENCES, TRIGGER, MAINTAIN')
        or has_table_privilege('public', c.oid, 'SELECT, INSERT, UPDATE, DELETE, TRUNCATE, REFERENCES, TRIGGER, MAINTAIN')
      end
    );

  if v_rem_rel is not null then
    raise exception 'VERIFY JANELA 030 FALHOU: relação(ões) com privilégio remanescente para authenticated/anon/PUBLIC: %', v_rem_rel
      using errcode = 'P0001';
  end if;

  select string_agg(n.nspname || '.' || c.relname || '.' || att.attname, ', ' order by 1)
    into v_rem_col
  from pg_attribute att
  join pg_class c on c.oid = att.attrelid
  join pg_namespace n on n.oid = c.relnamespace
  where n.nspname = any(v_all_schemas)
    and c.relkind in ('r', 'p', 'v', 'm', 'f')
    and c.relname not like '\_audit\_%' escape '\'
    and att.attnum > 0 and not att.attisdropped
    and (
      has_column_privilege('authenticated', c.oid, att.attname, 'SELECT, INSERT, UPDATE, REFERENCES')
      or has_column_privilege('anon', c.oid, att.attname, 'SELECT, INSERT, UPDATE, REFERENCES')
      or has_column_privilege('public', c.oid, att.attname, 'SELECT, INSERT, UPDATE, REFERENCES')
    );

  if v_rem_col is not null then
    raise exception 'VERIFY JANELA 030 FALHOU: coluna(s) com privilégio remanescente para authenticated/anon/PUBLIC: %', v_rem_col
      using errcode = 'P0001';
  end if;

  raise notice 'SUSPEND_030_COMMIT_READY rpcs_revoked=% relations_revoked=% cols_revoked=% roles=authenticated,anon,PUBLIC window_verify=PASS',
    v_fn_cnt, v_rel_cnt, v_col_cnt;
end;
$$;

commit;
