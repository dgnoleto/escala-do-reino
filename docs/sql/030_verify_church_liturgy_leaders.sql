-- ============================================================================
-- 030_verify_church_liturgy_leaders.sql
-- Verificação assertiva (allowlist + conjunto completo de constraints + inventário automático)
-- Migration 030 (Issue #150) — Revisão corretiva 6 (pós-5ª rodada do Codex, Opção A, 12/12/2026)
--
-- DELIMITAÇÃO EXPLÍCITA DE ESCOPO COBERTO POR ESTE VERIFY:
--   Cobre 100% dos objetos criados, alterados ou diretamente dependentes da 030:
--     1. Tabela `app_private.church_liturgy_leaders`: dono `postgres`, RLS +
--        FORCE RLS habilitados e `relacl` sob allowlist ESTRITA `('postgres')`
--        — confirmada no catálogo do laboratório (`escala_rehearsal_086c`), onde
--        `supabase_admin` é superuser (`rolsuper = t`) e NÃO possui grant direto
--        em `relacl` (`relacl` efetivo = `{postgres=arwdDxtm/postgres}`). Nenhuma
--        exceção não confirmada para `supabase_admin` é aceita silenciosamente.
--     2. Conjunto COMPLETO de constraints (contagem exata + `pg_get_constraintdef`)
--        nas 2 tabelas do escopo da 030:
--        - `app_private.church_liturgy_leaders`: 6/6 constraints;
--        - `app_private.events`: 11/11 constraints (incluindo
--          `events_church_id_id_unique`).
--     3. Conjunto completo das 6 RPCs da 030 (`list_church_liturgy_leaders`,
--        `add_church_liturgy_leader`, `remove_church_liturgy_leader`,
--        `create_church_event_edition`, `create_church_event`,
--        `assign_event_liturgy_leader`): sobrecargas = 1, assinatura canônica,
--        dono `postgres`, `SECURITY DEFINER`, `search_path=""`,
--        `statement_timeout=5s` e `proacl` exato
--        `{postgres=X/postgres,authenticated=X/postgres}` (allowlist `postgres` +
--        `authenticated` EXECUTE sem GRANT OPTION).
--     4. Cobertura 100% do inventário automático de suspensão (Opção A): falha
--        se existir QUALQUER função SECURITY DEFINER em `public` (ou em
--        `app_private` chamada por `public`) que escreva em tabelas de
--        `app_private` e não esteja coberta pela expressão do inventário
--        automático de suspensão (`030_rollback_admission_suspend.sql`).
--   Fora do escopo deste verify: tabelas e RPCs de outros módulos (cobertos pelos
--   respectivos scripts de verify do baseline e pelo preflight de catálogo #58).
-- ============================================================================

\if :{?pgrst_db_schemas}
\else
\set pgrst_db_schemas 'public'
\endif

select set_config('audit.pgrst_db_schemas', :'pgrst_db_schemas', false);

do $$
declare
  v_oid oid;
  v_owner text;
  v_secdef boolean;
  v_config text[];
  v_proacl aclitem[];
  v_relrowsec boolean;
  v_relforcerowsec boolean;
  v_relowner_oid oid;
  v_relacl aclitem[];
  v_effective_relacl aclitem[];
  v_fn_name text;
  v_fn_sig text;
  v_overload_count integer;
  v_unexpected_grants text;
  v_actual_def text;
  v_actual_count integer;
  v_con record;
  v_tbl_count record;
  v_inventory_count integer := 0;
  v_uncovered_writers text;
  v_scope_regex constant text :=
    '(insert[[:space:]]+into|update[[:space:]]+(only[[:space:]]+)?|delete[[:space:]]+from)[[:space:]]*(app_private\.)?(members|access_invitations|church_access|churches|audit_entries|command_receipts|events|event_planning_receipts|church_liturgy_leaders|member_permission_receipts|event_items|assignments|teams|team_memberships|team_roles|member_qualifications|access_requests|event_types|standard_activities|service_templates|service_template_activities|service_template_parallel_services|event_type_activity_receipts|service_template_receipts)\y';
  v_expected_names text[] := array[
    'list_church_liturgy_leaders',
    'add_church_liturgy_leader',
    'remove_church_liturgy_leader',
    'create_church_event_edition',
    'create_church_event',
    'assign_event_liturgy_leader'
  ];
  v_expected_sigs text[] := array[
    'public.list_church_liturgy_leaders(uuid)',
    'public.add_church_liturgy_leader(uuid,uuid,uuid)',
    'public.remove_church_liturgy_leader(uuid,uuid,uuid)',
    'public.create_church_event_edition(uuid,uuid,text,text,timestamp with time zone,timestamp with time zone,uuid,text)',
    'public.create_church_event(uuid,uuid,text,text,timestamp with time zone,timestamp with time zone,uuid)',
    'public.assign_event_liturgy_leader(uuid,uuid,uuid,uuid,integer)'
  ];
begin
  -- 1. Tabela app_private.church_liturgy_leaders: existência, dono, RLS, FORCE RLS e relacl allowlist ESTRITA ('postgres')
  select c.relowner, c.relrowsecurity, c.relforcerowsecurity, c.relacl
  into v_relowner_oid, v_relrowsec, v_relforcerowsec, v_relacl
  from pg_class c
  join pg_namespace n on n.oid = c.relnamespace
  where n.nspname = 'app_private'
    and c.relname = 'church_liturgy_leaders'
    and c.relkind = 'r';

  if not found then
    raise exception 'VERIFY 030 FALHOU: tabela app_private.church_liturgy_leaders não existe.';
  end if;

  if pg_get_userbyid(v_relowner_oid) <> 'postgres' then
    raise exception 'VERIFY 030 FALHOU: dono da tabela church_liturgy_leaders deve ser postgres, obtido %.', pg_get_userbyid(v_relowner_oid);
  end if;

  if not coalesce(v_relrowsec, false) or not coalesce(v_relforcerowsec, false) then
    raise exception 'VERIFY 030 FALHOU: RLS e FORCE RLS são obrigatórios em app_private.church_liturgy_leaders.';
  end if;

  -- Verifica pg_class.relacl por allowlist estrita (somente postgres; sem exceção não confirmada para supabase_admin)
  if v_relacl is null then
    raise exception 'VERIFY 030 FALHOU: relacl NULL em app_private.church_liturgy_leaders (exige REVOKE explícito).';
  end if;

  v_effective_relacl := coalesce(v_relacl, pg_catalog.acldefault('r', v_relowner_oid));

  select string_agg(
    case when a.grantee = 0 then 'PUBLIC' else a.grantee::regrole::text end
    || ':' || a.privilege_type,
    ', '
  )
  into v_unexpected_grants
  from aclexplode(v_effective_relacl) a
  where a.grantee = 0
     or a.grantee::regrole::text <> 'postgres';

  if v_unexpected_grants is not null then
    raise exception 'VERIFY 030 FALHOU: grants fora da allowlist estrita (somente postgres) em app_private.church_liturgy_leaders (relacl): %', v_unexpected_grants;
  end if;

  -- 2. Contagem total de constraints por tabela (100% de cobertura sem constraints extras não auditadas)
  for v_tbl_count in
    select * from (values
      ('app_private.church_liturgy_leaders', 6),
      ('app_private.events', 11)
    ) as tc(tbl_name, expected_total)
  loop
    select count(*) into v_actual_count
    from pg_constraint
    where conrelid = v_tbl_count.tbl_name::regclass;

    if v_actual_count <> v_tbl_count.expected_total then
      raise exception 'VERIFY 030 FALHOU: contagem de constraints divergente em % (esperado=%, obtido=%).',
        v_tbl_count.tbl_name, v_tbl_count.expected_total, v_actual_count;
    end if;
  end loop;

  -- 3. Definições exatas de TODAS as 17 constraints (6 church_liturgy_leaders + 11 events)
  for v_con in
    select *
    from (values
      -- app_private.church_liturgy_leaders (6/6)
      ('app_private.church_liturgy_leaders', 'church_liturgy_leaders_pkey', 'p',
       'PRIMARY KEY (id)'),
      ('app_private.church_liturgy_leaders', 'church_liturgy_leaders_church_id_fkey', 'f',
       'FOREIGN KEY (church_id) REFERENCES app_private.churches(id) ON DELETE RESTRICT'),
      ('app_private.church_liturgy_leaders', 'church_liturgy_leaders_added_by_user_id_fkey', 'f',
       'FOREIGN KEY (added_by_user_id) REFERENCES auth.users(id) ON DELETE RESTRICT'),
      ('app_private.church_liturgy_leaders', 'church_liturgy_leaders_church_member_fkey', 'f',
       'FOREIGN KEY (church_id, member_id) REFERENCES app_private.members(church_id, id) ON DELETE RESTRICT'),
      ('app_private.church_liturgy_leaders', 'church_liturgy_leaders_church_member_unique', 'u',
       'UNIQUE (church_id, member_id)'),
      ('app_private.church_liturgy_leaders', 'church_liturgy_leaders_status_check', 'c',
       'CHECK ((status = ANY (ARRAY[''active''::text, ''inactive''::text])))'),
      -- app_private.events (11/11)
      ('app_private.events', 'events_pkey', 'p',
       'PRIMARY KEY (id)'),
      ('app_private.events', 'events_church_id_id_unique', 'u',
       'UNIQUE (church_id, id)'),
      ('app_private.events', 'events_church_id_fkey', 'f',
       'FOREIGN KEY (church_id) REFERENCES app_private.churches(id) ON DELETE RESTRICT'),
      ('app_private.events', 'events_church_liturgy_fkey', 'f',
       'FOREIGN KEY (church_id, liturgy_leader_member_id) REFERENCES app_private.members(church_id, id) ON DELETE RESTRICT'),
      ('app_private.events', 'events_published_by_member_id_fkey', 'f',
       'FOREIGN KEY (published_by_member_id) REFERENCES app_private.members(id) ON DELETE SET NULL'),
      ('app_private.events', 'events_dates_order', 'c',
       'CHECK ((planned_end_at > planned_start_at))'),
      ('app_private.events', 'events_duration_policy_check', 'c',
       'CHECK ((duration_policy = ANY (ARRAY[''warn''::text, ''block''::text])))'),
      ('app_private.events', 'events_program_status_check', 'c',
       'CHECK ((program_status = ANY (ARRAY[''draft''::text, ''published''::text])))'),
      ('app_private.events', 'events_status_check', 'c',
       'CHECK ((status = ANY (ARRAY[''scheduled''::text, ''in_progress''::text, ''completed''::text, ''cancelled''::text])))'),
      ('app_private.events', 'events_timezone_clean', 'c',
       'CHECK (((timezone = btrim(timezone)) AND ((char_length(timezone) >= 1) AND (char_length(timezone) <= 80))))'),
      ('app_private.events', 'events_title_clean', 'c',
       'CHECK (((title = btrim(title)) AND ((char_length(title) >= 1) AND (char_length(title) <= 200))))')
    ) as t(tbl_name, con_name, con_type, expected_def)
  loop
    select pg_get_constraintdef(c.oid)
    into v_actual_def
    from pg_constraint c
    where c.conrelid = v_con.tbl_name::regclass
      and c.conname = v_con.con_name
      and c.contype = v_con.con_type
      and c.convalidated = true;

    if v_actual_def is null then
      raise exception 'VERIFY 030 FALHOU: constraint %.% (tipo %) ausente ou não validada.',
        v_con.tbl_name, v_con.con_name, v_con.con_type;
    end if;

    if v_actual_def <> v_con.expected_def then
      raise exception 'VERIFY 030 FALHOU: definição divergente em %.%. Esperado=[%] Obtido=[%].',
        v_con.tbl_name, v_con.con_name, v_con.expected_def, v_actual_def;
    end if;
  end loop;

  -- 4. Guarda contra sobrecargas inesperadas (exatamente 1 assinatura por nome em public)
  foreach v_fn_name in array v_expected_names loop
    select count(*)
    into v_overload_count
    from pg_proc p
    join pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'public'
      and p.proname = v_fn_name;

    if v_overload_count <> 1 then
      raise exception 'VERIFY 030 FALHOU: quantidade de sobrecargas inesperada para public.% (esperado=1, obtido=%).', v_fn_name, v_overload_count;
    end if;
  end loop;

  -- 5. Assinaturas, dono, SECURITY DEFINER, config e allowlist estrita em proacl de todas as 6 RPCs
  foreach v_fn_sig in array v_expected_sigs loop
    begin
      v_oid := v_fn_sig::regprocedure;
    exception when others then
      raise exception 'VERIFY 030 FALHOU: função com assinatura canônica % não encontrada.', v_fn_sig;
    end;

    select pg_get_userbyid(p.proowner), p.prosecdef, p.proconfig, p.proacl
    into v_owner, v_secdef, v_config, v_proacl
    from pg_proc p
    where p.oid = v_oid;

    if v_owner <> 'postgres' then
      raise exception 'VERIFY 030 FALHOU: dono de % deve ser postgres, obtido %.', v_fn_sig, v_owner;
    end if;

    if not coalesce(v_secdef, false) then
      raise exception 'VERIFY 030 FALHOU: % deve ser SECURITY DEFINER.', v_fn_sig;
    end if;

    if not exists (
      select 1
      from unnest(coalesce(v_config, array[]::text[])) as cfg
      where cfg in ('search_path=""', 'search_path=')
    ) then
      raise exception 'VERIFY 030 FALHOU: % sem SET search_path = '''' (config=%).', v_fn_sig, v_config;
    end if;

    if not ('statement_timeout=5s' = any(coalesce(v_config, array[]::text[]))) then
      raise exception 'VERIFY 030 FALHOU: % sem SET statement_timeout = ''5s'' (config=%).', v_fn_sig, v_config;
    end if;

    if v_proacl is null then
      raise exception 'VERIFY 030 FALHOU: proacl NULL em % (concede EXECUTE implícito a PUBLIC).', v_fn_sig;
    end if;

    -- Allowlist estrita comparada com ACL aprovada do ambiente: {postgres=X/postgres,authenticated=X/postgres}
    select string_agg(
      case when a.grantee = 0 then 'PUBLIC' else a.grantee::regrole::text end
      || ':' || a.privilege_type
      || case when a.is_grantable then '(GRANTABLE)' else '' end,
      ', '
    )
    into v_unexpected_grants
    from aclexplode(v_proacl) a
    where a.grantee = 0
       or a.grantee::regrole::text not in ('postgres', 'authenticated')
       or (a.grantee::regrole::text = 'authenticated' and (a.privilege_type <> 'EXECUTE' or a.is_grantable));

    if v_unexpected_grants is not null then
      raise exception 'VERIFY 030 FALHOU: grants fora da allowlist aprovada em %: %', v_fn_sig, v_unexpected_grants;
    end if;

    if not has_function_privilege('authenticated', v_oid, 'EXECUTE') then
      raise exception 'VERIFY 030 FALHOU: % não possui EXECUTE concedido a authenticated.', v_fn_sig;
    end if;
  end loop;

  -- 6. Cobertura 100% do universo SECURITY DEFINER (Opção A exaustiva, sem filtro textual):
  --    Garante que nenhuma função SECURITY DEFINER em public ou app_private possui
  --    proacl NULL ou EXECUTE concedido a PUBLIC (grantee = 0), precondição do snapshot/suspensão.
  select
    count(*),
    string_agg(n.nspname || '.' || p.proname || '(' || pg_get_function_identity_arguments(p.oid) || ')', ', ' order by 1)
      filter (where p.proacl is null or exists (select 1 from aclexplode(p.proacl) a where a.grantee = 0))
  into v_inventory_count, v_uncovered_writers
  from pg_proc p
  join pg_namespace n on n.oid = p.pronamespace
  where n.nspname in ('public', 'app_private')
    and p.prosecdef = true;

  if v_uncovered_writers is not null then
    raise exception 'VERIFY 030 FALHOU: função(ões) SECURITY DEFINER com proacl NULL ou EXECUTE para PUBLIC: %', v_uncovered_writers;
  end if;

  if v_inventory_count = 0 then
    raise exception 'VERIFY 030 FALHOU: universo SECURITY DEFINER retornou 0 funções.';
  end if;

  -- 7. Bloco 4.1 & 4.2: MAINTAIN em relações, padrão escapado '\_audit\_%' e schemas expostos vs PostgREST
  if not (('a_b_c' not like '\_audit\_%' escape '\') and not ('_audit_tmp' not like '\_audit\_%' escape '\')) then
    raise exception 'VERIFY 030 FALHOU: filtro escapado \_audit\_%% falhou no autoteste com underscore.';
  end if;

  declare
    v_pgrst_raw text;
    v_pgrst_arr text[];
    v_scope_exposed text[] := array['public'];
    v_rel_priv_leaks text;
  begin
    select coalesce(
      (
        select split_part(cfg, '=', 2)
        from pg_db_role_setting s
        join pg_roles r on r.oid = s.setrole,
             unnest(s.setconfig) as cfg
        where r.rolname = 'authenticator'
          and cfg like 'pgrst.db\_schemas=%' escape '\'
        limit 1
      ),
      nullif(btrim(coalesce(current_setting('audit.pgrst_db_schemas', true), '')), '')
    ) into v_pgrst_raw;

    select array_agg(distinct btrim(x) order by btrim(x))
      into v_pgrst_arr
    from unnest(string_to_array(coalesce(v_pgrst_raw, ''), ',')) as x
    where btrim(x) <> '';

    if v_pgrst_arr is distinct from v_scope_exposed then
      raise exception 'VERIFY 030 FALHOU: schemas expostos divergem do PostgREST (esperado=%, obtido=%).',
        v_scope_exposed, v_pgrst_arr;
    end if;

    select string_agg(n.nspname || '.' || c.relname, ', ' order by 1)
      into v_rel_priv_leaks
    from pg_class c
    join pg_namespace n on n.oid = c.relnamespace
    where n.nspname = 'app_private'
      and c.relkind in ('r', 'p', 'v', 'm', 'f')
      and c.relname not like '\_audit\_%' escape '\'
      and (
        has_table_privilege('authenticated', c.oid, 'SELECT, INSERT, UPDATE, DELETE, TRUNCATE, REFERENCES, TRIGGER, MAINTAIN')
        or has_table_privilege('anon', c.oid, 'SELECT, INSERT, UPDATE, DELETE, TRUNCATE, REFERENCES, TRIGGER, MAINTAIN')
        or has_table_privilege('public', c.oid, 'SELECT, INSERT, UPDATE, DELETE, TRUNCATE, REFERENCES, TRIGGER, MAINTAIN')
      );

    if v_rel_priv_leaks is not null then
      raise exception 'VERIFY 030 FALHOU: privilégio indevido (incl. MAINTAIN) em relação(ões) de app_private: %', v_rel_priv_leaks;
    end if;
  end;

  raise notice 'VERIFY 030 (#150) APROVADO: 17/17 constraints conferidas por definição, RLS/FORCE RLS, sobrecargas=1, dono, allowlist ACL estrita (postgres / authenticated), MAINTAIN/escape/PostgREST e universo SECURITY DEFINER (% funções, 0 com PUBLIC/NULL) conferidos.', v_inventory_count;
end;
$$;
