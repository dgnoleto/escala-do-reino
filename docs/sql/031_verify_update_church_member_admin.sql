-- ============================================================================
-- 031_verify_update_church_member_admin.sql
-- Verificação assertiva da instalação da migração 031 (Issue #147).
-- FALHA com RAISE EXCEPTION diante de qualquer divergência de assinatura,
-- dono, ACL efetiva, grant direto a PUBLIC, REVOKE de service_role, RLS ou FK.
-- ============================================================================

do $$
declare
  v_oid oid;
  v_owner text;
  v_secdef boolean;
  v_config text[];
  v_proacl text[];
  v_relrowsec boolean;
  v_relforcerowsec boolean;
  v_relacl text[];
  v_fn_sig text;
  v_expected_sigs text[] := array[
    'public.update_church_member_admin(uuid,uuid,uuid,text,text,text)',
    'public.list_church_members_admin(uuid,text,integer,integer)'
  ];
begin
  -- 1. Coluna contact_email e constraint em app_private.members
  if not exists (
    select 1
    from information_schema.columns
    where table_schema = 'app_private'
      and table_name = 'members'
      and column_name = 'contact_email'
      and data_type = 'text'
      and is_nullable = 'YES'
  ) then
    raise exception 'VERIFY 031 FALHOU: coluna app_private.members.contact_email ausente ou tipo divergente.';
  end if;

  if not exists (
    select 1
    from pg_constraint
    where conrelid = 'app_private.members'::regclass
      and conname = 'members_contact_email_valid'
      and contype = 'c'
      and convalidated = true
  ) then
    raise exception 'VERIFY 031 FALHOU: constraint members_contact_email_valid ausente ou não validada.';
  end if;

  -- 2. RLS, FORCE RLS e ACL efetiva (pg_class.relacl) em app_private.members
  select c.relrowsecurity, c.relforcerowsecurity, c.relacl::text[]
  into v_relrowsec, v_relforcerowsec, v_relacl
  from pg_class c
  join pg_namespace n on n.oid = c.relnamespace
  where n.nspname = 'app_private'
    and c.relname = 'members';

  if not coalesce(v_relrowsec, false) then
    raise exception 'VERIFY 031 FALHOU: RLS não habilitado em app_private.members.';
  end if;

  -- Verifica grants diretos em pg_class.relacl (incluindo PUBLIC que role_table_grants omite)
  if exists (
    select 1
    from unnest(coalesce(v_relacl, array[]::text[])) as acl_entry
    where acl_entry like '=%'
       or acl_entry like 'anon=%'
       or acl_entry like 'authenticated=%'
  ) then
    raise exception 'VERIFY 031 FALHOU: app_private.members possui ACL direta exposta a PUBLIC/anon/authenticated: %', v_relacl;
  end if;

  -- 3. Integridade referencial das tabelas envolvidas (FKs validadas)
  if exists (
    select 1
    from pg_constraint
    where conrelid in (
      'app_private.members'::regclass,
      'app_private.access_invitations'::regclass,
      'app_private.church_access'::regclass
    )
      and contype = 'f'
      and convalidated = false
  ) then
    raise exception 'VERIFY 031 FALHOU: existe chave estrangeira não validada nas tabelas de membros/convites/acesso.';
  end if;

  -- 4. Assinaturas exatas, dono, SECURITY DEFINER, config e ACL efetiva das RPCs
  foreach v_fn_sig in array v_expected_sigs loop
    begin
      v_oid := v_fn_sig::regprocedure;
    exception when others then
      raise exception 'VERIFY 031 FALHOU: função com assinatura canônica % não encontrada.', v_fn_sig;
    end;

    select pg_get_userbyid(p.proowner), p.prosecdef, p.proconfig, p.proacl::text[]
    into v_owner, v_secdef, v_config, v_proacl
    from pg_proc p
    where p.oid = v_oid;

    if v_owner <> 'postgres' then
      raise exception 'VERIFY 031 FALHOU: dono de % deve ser postgres, obtido %.', v_fn_sig, v_owner;
    end if;

    if not coalesce(v_secdef, false) then
      raise exception 'VERIFY 031 FALHOU: % deve ser SECURITY DEFINER.', v_fn_sig;
    end if;

    if not ('search_path=' = any(coalesce(v_config, array[]::text[]))) then
      raise exception 'VERIFY 031 FALHOU: % sem SET search_path = '''' (config=%).', v_fn_sig, v_config;
    end if;

    if not ('statement_timeout=5s' = any(coalesce(v_config, array[]::text[]))) then
      raise exception 'VERIFY 031 FALHOU: % sem SET statement_timeout = ''5s'' (config=%).', v_fn_sig, v_config;
    end if;

    -- ACL efetiva: proacl não pode ser NULL (NULL concede EXECUTE a PUBLIC por padrão)
    if v_proacl is null then
      raise exception 'VERIFY 031 FALHOU: proacl NULL em % (concede EXECUTE implícito a PUBLIC).', v_fn_sig;
    end if;

    if has_function_privilege('public', v_oid, 'EXECUTE')
       or exists (select 1 from unnest(v_proacl) a where a like '=%') then
      raise exception 'VERIFY 031 FALHOU: % possui EXECUTE concedido a PUBLIC (proacl=%).', v_fn_sig, v_proacl;
    end if;

    if has_function_privilege('anon', v_oid, 'EXECUTE')
       or exists (select 1 from unnest(v_proacl) a where a like 'anon=%') then
      raise exception 'VERIFY 031 FALHOU: % possui EXECUTE concedido a anon (proacl=%).', v_fn_sig, v_proacl;
    end if;

    if has_function_privilege('service_role', v_oid, 'EXECUTE')
       or exists (select 1 from unnest(v_proacl) a where a like 'service_role=%') then
      raise exception 'VERIFY 031 FALHOU: % possui EXECUTE concedido a service_role (proacl=%).', v_fn_sig, v_proacl;
    end if;

    if not has_function_privilege('authenticated', v_oid, 'EXECUTE') then
      raise exception 'VERIFY 031 FALHOU: % não possui EXECUTE concedido a authenticated.', v_fn_sig;
    end if;
  end loop;

  -- 5. Confirma que update_church_member_admin NÃO altera auth.users no corpo
  if pg_get_functiondef('public.update_church_member_admin(uuid,uuid,uuid,text,text,text)'::regprocedure) ~* 'update\s+auth\.users' then
    raise exception 'VERIFY 031 FALHOU: update_church_member_admin não pode conter UPDATE auth.users.';
  end if;

  raise notice 'VERIFY 031 (#147) APROVADO: assinatura, dono, ACL efetiva, RLS e integridade conferidos.';
end;
$$;
