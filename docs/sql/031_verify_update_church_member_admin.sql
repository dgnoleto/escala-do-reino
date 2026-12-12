-- ============================================================================
-- 031_verify_update_church_member_admin.sql
-- Verificação somente leitura da instalação da migração 031 (Issue #147).
-- ============================================================================

select jsonb_build_object(
  'contact_email_column', (
    select jsonb_build_object(
      'exists', count(*) = 1,
      'data_type', max(data_type),
      'is_nullable', max(is_nullable)
    )
    from information_schema.columns
    where table_schema = 'app_private'
      and table_name = 'members'
      and column_name = 'contact_email'
  ),
  'contact_email_constraint', (
    select coalesce(jsonb_agg(jsonb_build_object('name', conname, 'def', pg_get_constraintdef(oid))), '[]'::jsonb)
    from pg_constraint
    where conrelid = 'app_private.members'::regclass
      and conname = 'members_contact_email_valid'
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
      and p.proname in ('update_church_member_admin', 'list_church_members_admin')
  )
) as verify_031;
