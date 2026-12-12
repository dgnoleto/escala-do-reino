-- ============================================================================
-- 030_verify_church_liturgy_leaders.sql
-- Verificação somente leitura da instalação da migração 030 (Issue #150).
-- ============================================================================

select jsonb_build_object(
  'table_rls', (
    select jsonb_build_object(
      'exists', count(*) = 1,
      'rowsecurity', bool_and(c.relrowsecurity),
      'forcerowsecurity', bool_and(c.relforcerowsecurity),
      'owner', max(pg_get_userbyid(c.relowner))
    )
    from pg_class c
    join pg_namespace n on n.oid = c.relnamespace
    where n.nspname = 'app_private'
      and c.relname = 'church_liturgy_leaders'
  ),
  'table_privs_exposed', (
    select coalesce(jsonb_agg(jsonb_build_object('grantee', grantee, 'privilege', privilege_type)), '[]'::jsonb)
    from information_schema.role_table_grants
    where table_schema = 'app_private'
      and table_name = 'church_liturgy_leaders'
      and grantee in ('PUBLIC', 'anon', 'authenticated')
  ),
  'functions', (
    select jsonb_agg(jsonb_build_object(
      'name', p.proname,
      'args', pg_get_function_identity_arguments(p.oid),
      'secdef', p.prosecdef,
      'owner', pg_get_userbyid(p.proowner),
      'config', p.proconfig,
      'exec_public', has_function_privilege('public', p.oid, 'EXECUTE'),
      'exec_anon', has_function_privilege('anon', p.oid, 'EXECUTE'),
      'exec_service_role', has_function_privilege('service_role', p.oid, 'EXECUTE'),
      'exec_authenticated', has_function_privilege('authenticated', p.oid, 'EXECUTE')
    ) order by p.proname)
    from pg_proc p
    join pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'public'
      and p.proname in (
        'list_church_liturgy_leaders',
        'add_church_liturgy_leader',
        'remove_church_liturgy_leader',
        'create_church_event_edition',
        'create_church_event',
        'assign_event_liturgy_leader'
      )
  )
) as verify_030;
