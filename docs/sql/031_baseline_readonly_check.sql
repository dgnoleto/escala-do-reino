-- ============================================================================
-- 031_baseline_readonly_check.sql
-- Conferência de baseline estritamente somente leitura — ANTES do run_031.sql
-- Migration 031 (Issue #147 / #164 — edição exclusiva de nome de membro)
-- ============================================================================
-- 1. ESTRITAMENTE SOMENTE LEITURA: apenas SELECT em pg_catalog e bloco de
--    verificação sem DDL, sem DML, sem troca de papel e sem chamada a função
--    que escreva (compatível com TRANSACTION READ ONLY).
-- 2. Retorna uma linha por check com (nome, resultado, detalhe), onde
--    resultado é 'OK' ou 'FALHA'.
-- 3. Ao final, se qualquer check retornar 'FALHA', encerra com RAISE EXCEPTION
--    para que o psql interrompa imediatamente com ON_ERROR_STOP=1.
-- 4. HASHES CANÔNICOS DAS FUNÇÕES PRESERVADAS:
--    - Normalização aplicada sobre pg_get_functiondef(oid):
--        1) remove CR (replace(..., E'\r', ''));
--        2) substitui sequências de espaços em branco por um único espaço
--           (regexp_replace(..., '[[:space:]]+', ' ', 'g'));
--        3) remove espaços nas bordas (btrim(...));
--        4) calcula md5(...) da string normalizada.
--    - Referências obtidas em laboratório PostgreSQL 17.12 (cadeia canônica
--      pré-031, com dados fictícios):
--        * app_private.touch_member_updated_at()
--          origem: docs/sql/013_member_lifecycle.sql (linha 70)
--          md5 normalizado: ce35bcc53e5842fff32bf07f2d7215c8
--        * public.list_church_members_admin(uuid,text,integer,integer)
--          origem: docs/sql/018_manage_church_admin.sql (linha 38)
--          md5 normalizado: 170b64dec27d70d63d9431513cee1e17
--    - AVISO: estes hashes vêm exclusivamente do laboratório. A conferência
--      no PILOTO exige leitura somente leitura com autorização específica do
--      responsável, ainda não concedida.
-- 5. Schemas expostos no PostgREST dependem da configuração do serviço
--    PostgREST (não apenas do catálogo PostgreSQL) e permanecem conferidos no
--    verify pós-migração.
-- 6. Sem dados reais, senhas, tokens ou identificadores de ambiente de produção.
-- ============================================================================

\set ON_ERROR_STOP on

with expected_constraints(ord, tbl_name, con_name, con_type, expected_def) as (
  values
    -- app_private.members (6/6 — baseline intacta)
    (10, 'app_private.members', 'members_pkey', 'p',
     'PRIMARY KEY (id)'),
    (11, 'app_private.members', 'members_church_id_fkey', 'f',
     'FOREIGN KEY (church_id) REFERENCES app_private.churches(id) ON DELETE RESTRICT'),
    (12, 'app_private.members', 'members_church_id_id_unique', 'u',
     'UNIQUE (church_id, id)'),
    (13, 'app_private.members', 'members_created_by_user_id_fkey', 'f',
     'FOREIGN KEY (created_by_user_id) REFERENCES auth.users(id) ON DELETE RESTRICT'),
    (14, 'app_private.members', 'members_display_name_valid', 'c',
     'CHECK (((display_name = btrim(display_name)) AND ((char_length(display_name) >= 1) AND (char_length(display_name) <= 120))))'),
    (15, 'app_private.members', 'members_status_check', 'c',
     'CHECK ((status = ANY (ARRAY[''active''::text, ''inactive''::text])))'),
    -- app_private.church_access (12/12)
    (20, 'app_private.church_access', 'church_access_pkey', 'p',
     'PRIMARY KEY (id)'),
    (21, 'app_private.church_access', 'church_access_church_id_fkey', 'f',
     'FOREIGN KEY (church_id) REFERENCES app_private.churches(id) ON DELETE RESTRICT'),
    (22, 'app_private.church_access', 'church_access_granted_by_user_id_fkey', 'f',
     'FOREIGN KEY (granted_by_user_id) REFERENCES auth.users(id) ON DELETE RESTRICT'),
    (23, 'app_private.church_access', 'church_access_member_fk', 'f',
     'FOREIGN KEY (church_id, member_id) REFERENCES app_private.members(church_id, id) ON DELETE RESTRICT'),
    (24, 'app_private.church_access', 'church_access_revoked_by_user_id_fkey', 'f',
     'FOREIGN KEY (revoked_by_user_id) REFERENCES auth.users(id) ON DELETE RESTRICT'),
    (25, 'app_private.church_access', 'church_access_user_id_fkey', 'f',
     'FOREIGN KEY (user_id) REFERENCES auth.users(id) ON DELETE RESTRICT'),
    (26, 'app_private.church_access', 'church_access_member_unique', 'u',
     'UNIQUE (church_id, member_id)'),
    (27, 'app_private.church_access', 'church_access_user_unique', 'u',
     'UNIQUE (church_id, user_id)'),
    (28, 'app_private.church_access', 'church_access_onboarding_required', 'c',
     'CHECK (((status <> ''active''::text) OR (onboarding_completed_at IS NOT NULL)))'),
    (29, 'app_private.church_access', 'church_access_revocation_state', 'c',
     'CHECK ((((status = ''active''::text) AND (revoked_at IS NULL) AND (revoked_by_user_id IS NULL)) OR ((status = ''revoked''::text) AND (revoked_at IS NOT NULL) AND (revoked_by_user_id IS NOT NULL))))'),
    (30, 'app_private.church_access', 'church_access_revocation_time', 'c',
     'CHECK ((revoked_at >= granted_at))'),
    (31, 'app_private.church_access', 'church_access_status_check', 'c',
     'CHECK ((status = ANY (ARRAY[''active''::text, ''revoked''::text])))')
),
constraint_count_checks as (
  select
    tc.ord,
    tc.check_name as nome,
    case
      when to_regclass(tc.tbl_name) is not null and coalesce(cnt.actual_count, 0) = tc.expected_total then 'OK'
      else 'FALHA'
    end as resultado,
    case
      when to_regclass(tc.tbl_name) is null then format('tabela %s ausente', tc.tbl_name)
      else format('tabela=%s esperado=%s obtido=%s', tc.tbl_name, tc.expected_total, coalesce(cnt.actual_count, 0))
    end as detalhe
  from (
    values
      (1, 'constraints_count_members', 'app_private.members', 6),
      (2, 'constraints_count_church_access', 'app_private.church_access', 12)
  ) as tc(ord, check_name, tbl_name, expected_total)
  left join lateral (
    select count(*)::integer as actual_count
    from pg_constraint c
    where c.conrelid = to_regclass(tc.tbl_name)
  ) cnt on true
),
constraint_def_checks as (
  select
    ec.ord,
    'constraint_' || ec.con_name as nome,
    case
      when actual.actual_def = ec.expected_def then 'OK'
      else 'FALHA'
    end as resultado,
    case
      when to_regclass(ec.tbl_name) is null then format('tabela %s ausente', ec.tbl_name)
      when actual.actual_def is null then format('%s.%s (tipo %s) ausente ou nao validada', ec.tbl_name, ec.con_name, ec.con_type)
      when actual.actual_def = ec.expected_def then format('%s.%s conforme (%s)', ec.tbl_name, ec.con_name, ec.con_type)
      else format('%s.%s divergente: esperado=[%s] obtido=[%s]', ec.tbl_name, ec.con_name, ec.expected_def, actual.actual_def)
    end as detalhe
  from expected_constraints ec
  left join lateral (
    select pg_get_constraintdef(c.oid) as actual_def
    from pg_constraint c
    where c.conrelid = to_regclass(ec.tbl_name)
      and c.conname = ec.con_name
      and c.contype = ec.con_type
      and c.convalidated = true
    limit 1
  ) actual on true
),
trigger_check as (
  select
    40 as ord,
    'trigger_members_touch_updated_at' as nome,
    case
      when tg.oid is not null
        and tg.tgenabled = 'O'
        and tg.tgtype = 19
        and tg.tgfoid = to_regprocedure('app_private.touch_member_updated_at()')
        and pg_get_triggerdef(tg.oid) = 'CREATE TRIGGER members_touch_updated_at BEFORE UPDATE ON app_private.members FOR EACH ROW EXECUTE FUNCTION app_private.touch_member_updated_at()'
      then 'OK'
      else 'FALHA'
    end as resultado,
    case
      when to_regclass('app_private.members') is null then 'tabela app_private.members ausente'
      when to_regprocedure('app_private.touch_member_updated_at()') is null then 'funcao app_private.touch_member_updated_at() ausente'
      when tg.oid is null then 'trigger members_touch_updated_at ausente em app_private.members'
      else format(
        'tgenabled=%s tgtype=%s tgfoid=%s def=[%s]',
        tg.tgenabled,
        tg.tgtype,
        tg.tgfoid::regprocedure,
        pg_get_triggerdef(tg.oid)
      )
    end as detalhe
  from (select 1) s
  left join pg_trigger tg
    on tg.tgrelid = to_regclass('app_private.members')
   and tg.tgname = 'members_touch_updated_at'
   and not tg.tgisinternal
),
overload_checks as (
  select
    ov.ord,
    ov.check_name as nome,
    case
      when cnt.actual_count = ov.expected_count then 'OK'
      else 'FALHA'
    end as resultado,
    format(
      '%s.%s sobrecargas esperado=%s obtido=%s%s',
      ov.nsp_name,
      ov.fn_name,
      ov.expected_count,
      cnt.actual_count,
      case when cnt.sigs is not null then ' [' || cnt.sigs || ']' else '' end
    ) as detalhe
  from (
    values
      (50, 'overloads_update_church_member_admin', 'public', 'update_church_member_admin', 0),
      (51, 'overloads_list_church_members_admin', 'public', 'list_church_members_admin', 1),
      (52, 'overloads_touch_member_updated_at', 'app_private', 'touch_member_updated_at', 1)
  ) as ov(ord, check_name, nsp_name, fn_name, expected_count)
  cross join lateral (
    select
      count(*)::integer as actual_count,
      string_agg(n.nspname || '.' || p.proname || '(' || pg_get_function_identity_arguments(p.oid) || ')', ', ' order by 1) as sigs
    from pg_proc p
    join pg_namespace n on n.oid = p.pronamespace
    where n.nspname = ov.nsp_name
      and p.proname = ov.fn_name
  ) cnt
),
acl_members_check as (
  select
    60 as ord,
    'acl_members_table' as nome,
    case
      when m.oid is not null
        and pg_get_userbyid(m.relowner) = 'postgres'
        and coalesce(m.relrowsecurity, false) = true
        and m.unexpected_grants is null
      then 'OK'
      else 'FALHA'
    end as resultado,
    case
      when m.oid is null then 'tabela app_private.members ausente'
      else format(
        'owner=%s rls=%s grants_fora_allowlist=%s',
        pg_get_userbyid(m.relowner),
        coalesce(m.relrowsecurity, false),
        coalesce(m.unexpected_grants, 'nenhum')
      )
    end as detalhe
  from (select 1) s
  left join lateral (
    select
      c.oid,
      c.relowner,
      c.relrowsecurity,
      (
        select string_agg(
          case when a.grantee = 0 then 'PUBLIC' else a.grantee::regrole::text end || ':' || a.privilege_type,
          ', ' order by 1
        )
        from aclexplode(coalesce(c.relacl, pg_catalog.acldefault('r', c.relowner))) a
        where a.grantee = 0
           or a.grantee::regrole::text <> 'postgres'
      ) as unexpected_grants
    from pg_class c
    join pg_namespace n on n.oid = c.relnamespace
    where n.nspname = 'app_private'
      and c.relname = 'members'
    limit 1
  ) m on true
),
acl_app_private_relations_check as (
  select
    61 as ord,
    'acl_app_private_relations' as nome,
    case
      when r.total_relations > 0 and r.rel_priv_leaks is null then 'OK'
      else 'FALHA'
    end as resultado,
    format(
      'total_relacoes_app_private=%s vazamentos_incl_maintain=%s',
      r.total_relations,
      coalesce(r.rel_priv_leaks, 'nenhum')
    ) as detalhe
  from (
    select
      count(*)::integer as total_relations,
      string_agg(n.nspname || '.' || c.relname, ', ' order by 1) filter (
        where has_table_privilege('public', c.oid, 'SELECT, INSERT, UPDATE, DELETE, TRUNCATE, REFERENCES, TRIGGER, MAINTAIN')
           or has_table_privilege('anon', c.oid, 'SELECT, INSERT, UPDATE, DELETE, TRUNCATE, REFERENCES, TRIGGER, MAINTAIN')
           or has_table_privilege('authenticated', c.oid, 'SELECT, INSERT, UPDATE, DELETE, TRUNCATE, REFERENCES, TRIGGER, MAINTAIN')
           or has_table_privilege('service_role', c.oid, 'SELECT, INSERT, UPDATE, DELETE, TRUNCATE, REFERENCES, TRIGGER, MAINTAIN')
      ) as rel_priv_leaks
    from pg_class c
    join pg_namespace n on n.oid = c.relnamespace
    where n.nspname = 'app_private'
      and c.relkind in ('r', 'p', 'v', 'm', 'f')
  ) r
),
acl_list_fn_check as (
  select
    62 as ord,
    'acl_list_church_members_admin' as nome,
    case
      when f.oid is not null
        and f.proacl is not null
        and f.unexpected_grants is null
        and has_function_privilege('authenticated', f.oid, 'EXECUTE')
      then 'OK'
      else 'FALHA'
    end as resultado,
    case
      when f.oid is null then 'funcao public.list_church_members_admin(uuid,text,integer,integer) ausente'
      when f.proacl is null then 'proacl NULL (concede EXECUTE implicito a PUBLIC)'
      else format(
        'auth_execute=%s grants_fora_allowlist=%s',
        has_function_privilege('authenticated', f.oid, 'EXECUTE'),
        coalesce(f.unexpected_grants, 'nenhum')
      )
    end as detalhe
  from (select 1) s
  left join lateral (
    select
      p.oid,
      p.proacl,
      (
        select string_agg(
          case when a.grantee = 0 then 'PUBLIC' else a.grantee::regrole::text end
          || ':' || a.privilege_type
          || case when a.is_grantable then '(GRANTABLE)' else '' end,
          ', ' order by 1
        )
        from aclexplode(p.proacl) a
        where a.grantee = 0
           or a.grantee::regrole::text not in ('postgres', 'authenticated')
           or (a.grantee::regrole::text = 'authenticated' and (a.privilege_type <> 'EXECUTE' or a.is_grantable))
      ) as unexpected_grants
    from pg_proc p
    where p.oid = to_regprocedure('public.list_church_members_admin(uuid,text,integer,integer)')
  ) f on true
),
acl_secdef_universe_check as (
  select
    63 as ord,
    'acl_security_definer_universe' as nome,
    case
      when u.total_count > 0 and u.public_or_null_fns is null then 'OK'
      else 'FALHA'
    end as resultado,
    format(
      'total_secdef=%s com_public_ou_null=%s',
      u.total_count,
      coalesce(u.public_or_null_fns, 'nenhuma')
    ) as detalhe
  from (
    select
      count(*)::integer as total_count,
      string_agg(
        n.nspname || '.' || p.proname || '(' || pg_get_function_identity_arguments(p.oid) || ')',
        ', ' order by 1
      ) filter (
        where p.proacl is null
           or exists (select 1 from aclexplode(p.proacl) a where a.grantee = 0)
      ) as public_or_null_fns
    from pg_proc p
    join pg_namespace n on n.oid = p.pronamespace
    where n.nspname in ('public', 'app_private')
      and p.prosecdef = true
  ) u
),
preserved_fn_hash_checks as (
  select
    ef.ord,
    ef.check_name as nome,
    case
      when f.oid is not null
        and pg_get_userbyid(f.proowner) = 'postgres'
        and f.actual_md5 = ef.expected_md5
      then 'OK'
      else 'FALHA'
    end as resultado,
    case
      when f.oid is null then format('funcao %s ausente', ef.fn_sig)
      else format(
        'owner=%s md5_esperado=%s md5_obtido=%s',
        pg_get_userbyid(f.proowner),
        ef.expected_md5,
        f.actual_md5
      )
    end as detalhe
  from (
    values
      (70, 'preserved_fn_touch_member_updated_at',
       'app_private.touch_member_updated_at()',
       'ce35bcc53e5842fff32bf07f2d7215c8'),
      (71, 'preserved_fn_list_church_members_admin',
       'public.list_church_members_admin(uuid,text,integer,integer)',
       '170b64dec27d70d63d9431513cee1e17')
  ) as ef(ord, check_name, fn_sig, expected_md5)
  left join lateral (
    select
      p.oid,
      p.proowner,
      md5(btrim(regexp_replace(replace(pg_get_functiondef(p.oid), E'\r', ''), '[[:space:]]+', ' ', 'g'))) as actual_md5
    from pg_proc p
    where p.oid = to_regprocedure(ef.fn_sig)
  ) f on true
),
all_checks as (
  select * from constraint_count_checks
  union all select * from constraint_def_checks
  union all select * from trigger_check
  union all select * from overload_checks
  union all select * from acl_members_check
  union all select * from acl_app_private_relations_check
  union all select * from acl_list_fn_check
  union all select * from acl_secdef_universe_check
  union all select * from preserved_fn_hash_checks
)
select nome, resultado, detalhe
from all_checks
order by ord, nome;

do $$
declare
  v_total_count integer;
  v_fail_count integer;
  v_failed_summary text;
begin
  with expected_constraints(tbl_name, con_name, con_type, expected_def) as (
    values
      ('app_private.members', 'members_pkey', 'p',
       'PRIMARY KEY (id)'),
      ('app_private.members', 'members_church_id_fkey', 'f',
       'FOREIGN KEY (church_id) REFERENCES app_private.churches(id) ON DELETE RESTRICT'),
      ('app_private.members', 'members_church_id_id_unique', 'u',
       'UNIQUE (church_id, id)'),
      ('app_private.members', 'members_created_by_user_id_fkey', 'f',
       'FOREIGN KEY (created_by_user_id) REFERENCES auth.users(id) ON DELETE RESTRICT'),
      ('app_private.members', 'members_display_name_valid', 'c',
       'CHECK (((display_name = btrim(display_name)) AND ((char_length(display_name) >= 1) AND (char_length(display_name) <= 120))))'),
      ('app_private.members', 'members_status_check', 'c',
       'CHECK ((status = ANY (ARRAY[''active''::text, ''inactive''::text])))'),
      ('app_private.church_access', 'church_access_pkey', 'p',
       'PRIMARY KEY (id)'),
      ('app_private.church_access', 'church_access_church_id_fkey', 'f',
       'FOREIGN KEY (church_id) REFERENCES app_private.churches(id) ON DELETE RESTRICT'),
      ('app_private.church_access', 'church_access_granted_by_user_id_fkey', 'f',
       'FOREIGN KEY (granted_by_user_id) REFERENCES auth.users(id) ON DELETE RESTRICT'),
      ('app_private.church_access', 'church_access_member_fk', 'f',
       'FOREIGN KEY (church_id, member_id) REFERENCES app_private.members(church_id, id) ON DELETE RESTRICT'),
      ('app_private.church_access', 'church_access_revoked_by_user_id_fkey', 'f',
       'FOREIGN KEY (revoked_by_user_id) REFERENCES auth.users(id) ON DELETE RESTRICT'),
      ('app_private.church_access', 'church_access_user_id_fkey', 'f',
       'FOREIGN KEY (user_id) REFERENCES auth.users(id) ON DELETE RESTRICT'),
      ('app_private.church_access', 'church_access_member_unique', 'u',
       'UNIQUE (church_id, member_id)'),
      ('app_private.church_access', 'church_access_user_unique', 'u',
       'UNIQUE (church_id, user_id)'),
      ('app_private.church_access', 'church_access_onboarding_required', 'c',
       'CHECK (((status <> ''active''::text) OR (onboarding_completed_at IS NOT NULL)))'),
      ('app_private.church_access', 'church_access_revocation_state', 'c',
       'CHECK ((((status = ''active''::text) AND (revoked_at IS NULL) AND (revoked_by_user_id IS NULL)) OR ((status = ''revoked''::text) AND (revoked_at IS NOT NULL) AND (revoked_by_user_id IS NOT NULL))))'),
      ('app_private.church_access', 'church_access_revocation_time', 'c',
       'CHECK ((revoked_at >= granted_at))'),
      ('app_private.church_access', 'church_access_status_check', 'c',
       'CHECK ((status = ANY (ARRAY[''active''::text, ''revoked''::text])))')
  ),
  all_checks as (
    select
      tc.check_name as nome,
      (to_regclass(tc.tbl_name) is not null and coalesce(cnt.actual_count, 0) = tc.expected_total) as passed
    from (
      values
        ('constraints_count_members', 'app_private.members', 6),
        ('constraints_count_church_access', 'app_private.church_access', 12)
    ) as tc(check_name, tbl_name, expected_total)
    left join lateral (
      select count(*)::integer as actual_count
      from pg_constraint c
      where c.conrelid = to_regclass(tc.tbl_name)
    ) cnt on true

    union all

    select
      'constraint_' || ec.con_name as nome,
      coalesce(actual.actual_def = ec.expected_def, false) as passed
    from expected_constraints ec
    left join lateral (
      select pg_get_constraintdef(c.oid) as actual_def
      from pg_constraint c
      where c.conrelid = to_regclass(ec.tbl_name)
        and c.conname = ec.con_name
        and c.contype = ec.con_type
        and c.convalidated = true
      limit 1
    ) actual on true

    union all

    select
      'trigger_members_touch_updated_at' as nome,
      coalesce(
        tg.oid is not null
        and tg.tgenabled = 'O'
        and tg.tgtype = 19
        and tg.tgfoid = to_regprocedure('app_private.touch_member_updated_at()')
        and pg_get_triggerdef(tg.oid) = 'CREATE TRIGGER members_touch_updated_at BEFORE UPDATE ON app_private.members FOR EACH ROW EXECUTE FUNCTION app_private.touch_member_updated_at()',
        false
      ) as passed
    from (select 1) s
    left join pg_trigger tg
      on tg.tgrelid = to_regclass('app_private.members')
     and tg.tgname = 'members_touch_updated_at'
     and not tg.tgisinternal

    union all

    select
      ov.check_name as nome,
      (cnt.actual_count = ov.expected_count) as passed
    from (
      values
        ('overloads_update_church_member_admin', 'public', 'update_church_member_admin', 0),
        ('overloads_list_church_members_admin', 'public', 'list_church_members_admin', 1),
        ('overloads_touch_member_updated_at', 'app_private', 'touch_member_updated_at', 1)
    ) as ov(check_name, nsp_name, fn_name, expected_count)
    cross join lateral (
      select count(*)::integer as actual_count
      from pg_proc p
      join pg_namespace n on n.oid = p.pronamespace
      where n.nspname = ov.nsp_name
        and p.proname = ov.fn_name
    ) cnt

    union all

    select
      'acl_members_table' as nome,
      coalesce(
        m.oid is not null
        and pg_get_userbyid(m.relowner) = 'postgres'
        and coalesce(m.relrowsecurity, false) = true
        and m.unexpected_grants is null,
        false
      ) as passed
    from (select 1) s
    left join lateral (
      select
        c.oid,
        c.relowner,
        c.relrowsecurity,
        (
          select string_agg(a.grantee::text, ',')
          from aclexplode(coalesce(c.relacl, pg_catalog.acldefault('r', c.relowner))) a
          where a.grantee = 0
             or a.grantee::regrole::text <> 'postgres'
        ) as unexpected_grants
      from pg_class c
      join pg_namespace n on n.oid = c.relnamespace
      where n.nspname = 'app_private'
        and c.relname = 'members'
      limit 1
    ) m on true

    union all

    select
      'acl_app_private_relations' as nome,
      (r.total_relations > 0 and r.leak_count = 0) as passed
    from (
      select
        count(*)::integer as total_relations,
        count(*) filter (
          where has_table_privilege('public', c.oid, 'SELECT, INSERT, UPDATE, DELETE, TRUNCATE, REFERENCES, TRIGGER, MAINTAIN')
             or has_table_privilege('anon', c.oid, 'SELECT, INSERT, UPDATE, DELETE, TRUNCATE, REFERENCES, TRIGGER, MAINTAIN')
             or has_table_privilege('authenticated', c.oid, 'SELECT, INSERT, UPDATE, DELETE, TRUNCATE, REFERENCES, TRIGGER, MAINTAIN')
             or has_table_privilege('service_role', c.oid, 'SELECT, INSERT, UPDATE, DELETE, TRUNCATE, REFERENCES, TRIGGER, MAINTAIN')
        )::integer as leak_count
      from pg_class c
      join pg_namespace n on n.oid = c.relnamespace
      where n.nspname = 'app_private'
        and c.relkind in ('r', 'p', 'v', 'm', 'f')
    ) r

    union all

    select
      'acl_list_church_members_admin' as nome,
      coalesce(
        f.oid is not null
        and f.proacl is not null
        and f.unexpected_grants is null
        and has_function_privilege('authenticated', f.oid, 'EXECUTE'),
        false
      ) as passed
    from (select 1) s
    left join lateral (
      select
        p.oid,
        p.proacl,
        (
          select string_agg(a.grantee::text, ',')
          from aclexplode(p.proacl) a
          where a.grantee = 0
             or a.grantee::regrole::text not in ('postgres', 'authenticated')
             or (a.grantee::regrole::text = 'authenticated' and (a.privilege_type <> 'EXECUTE' or a.is_grantable))
        ) as unexpected_grants
      from pg_proc p
      where p.oid = to_regprocedure('public.list_church_members_admin(uuid,text,integer,integer)')
    ) f on true

    union all

    select
      'acl_security_definer_universe' as nome,
      (u.total_count > 0 and u.public_or_null_count = 0) as passed
    from (
      select
        count(*)::integer as total_count,
        count(*) filter (
          where p.proacl is null
             or exists (select 1 from aclexplode(p.proacl) a where a.grantee = 0)
        )::integer as public_or_null_count
      from pg_proc p
      join pg_namespace n on n.oid = p.pronamespace
      where n.nspname in ('public', 'app_private')
        and p.prosecdef = true
    ) u

    union all

    select
      ef.check_name as nome,
      coalesce(
        f.oid is not null
        and pg_get_userbyid(f.proowner) = 'postgres'
        and f.actual_md5 = ef.expected_md5,
        false
      ) as passed
    from (
      values
        ('preserved_fn_touch_member_updated_at',
         'app_private.touch_member_updated_at()',
         'ce35bcc53e5842fff32bf07f2d7215c8'),
        ('preserved_fn_list_church_members_admin',
         'public.list_church_members_admin(uuid,text,integer,integer)',
         '170b64dec27d70d63d9431513cee1e17')
    ) as ef(check_name, fn_sig, expected_md5)
    left join lateral (
      select
        p.oid,
        p.proowner,
        md5(btrim(regexp_replace(replace(pg_get_functiondef(p.oid), E'\r', ''), '[[:space:]]+', ' ', 'g'))) as actual_md5
      from pg_proc p
      where p.oid = to_regprocedure(ef.fn_sig)
    ) f on true
  )
  select
    count(*)::integer,
    count(*) filter (where not passed)::integer,
    string_agg(nome, ', ' order by nome) filter (where not passed)
  into v_total_count, v_fail_count, v_failed_summary
  from all_checks;

  if v_fail_count > 0 then
    raise exception 'BASELINE 031 FALHOU (%/% checks com divergência): %',
      v_fail_count, v_total_count, v_failed_summary;
  end if;

  raise notice 'BASELINE 031 APROVADO: %/% checks retornaram OK (18 constraints, trigger monotônico, ausência de sobrecargas, ACLs incl. MAINTAIN/PUBLIC e hashes das funções preservadas).',
    v_total_count, v_total_count;
end;
$$;
