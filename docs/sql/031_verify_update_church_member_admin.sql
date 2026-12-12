-- ============================================================================
-- 031_verify_update_church_member_admin.sql
-- Verificação assertiva (allowlist) da instalação da migração 031 (Issue #147).
-- FALHA com RAISE EXCEPTION diante de:
--   - sobrecargas inesperadas das funções no esquema public;
--   - divergência de assinatura, dono, SECURITY DEFINER ou config;
--   - qualquer grant em proacl ou relacl para papéis fora da allowlist
--     (incluindo PUBLIC/grantee=0, anon, service_role ou papéis extras);
--   - ausência de RLS, constraint ou FK não validada;
--   - qualquer ocorrência de UPDATE auth.users no corpo da função.
-- ============================================================================

do $$
declare
  v_oid oid;
  v_owner text;
  v_secdef boolean;
  v_config text[];
  v_proacl aclitem[];
  v_relrowsec boolean;
  v_relacl aclitem[];
  v_overload_count integer;
  v_unexpected_grants text;
  v_fn_name text;
  v_fn_sig text;
  v_expected_names text[] := array[
    'update_church_member_admin',
    'list_church_members_admin'
  ];
  v_expected_sigs text[] := array[
    'public.update_church_member_admin(uuid,uuid,uuid,text,text,text)',
    'public.list_church_members_admin(uuid,text,integer,integer)'
  ];
begin
  -- 1. Coluna contact_email e constraint validada em app_private.members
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

  -- 2. RLS e ACL efetiva por allowlist em app_private.members (aclexplode pega PUBLIC grantee=0 e papéis extras)
  select c.relrowsecurity, c.relacl
  into v_relrowsec, v_relacl
  from pg_class c
  join pg_namespace n on n.oid = c.relnamespace
  where n.nspname = 'app_private'
    and c.relname = 'members';

  if not coalesce(v_relrowsec, false) then
    raise exception 'VERIFY 031 FALHOU: RLS não habilitado em app_private.members.';
  end if;

  select string_agg(
    coalesce(nullif(a.grantee::regrole::text, '-'), 'PUBLIC') || ':' || a.privilege_type,
    ', '
  )
  into v_unexpected_grants
  from aclexplode(coalesce(v_relacl, array[]::aclitem[])) a
  where a.grantee = 0
     or a.grantee::regrole::text not in ('postgres', 'supabase_admin');

  if v_unexpected_grants is not null then
    raise exception 'VERIFY 031 FALHOU: grants inesperados em app_private.members (relacl): %', v_unexpected_grants;
  end if;

  -- 3. Integridade referencial das tabelas envolvidas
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

  -- 4. Guarda contra sobrecargas inesperadas (exatamente 1 assinatura por nome em public)
  foreach v_fn_name in array v_expected_names loop
    select count(*)
    into v_overload_count
    from pg_proc p
    join pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'public'
      and p.proname = v_fn_name;

    if v_overload_count <> 1 then
      raise exception 'VERIFY 031 FALHOU: quantidade de sobrecargas inesperada para public.% (esperado=1, obtido=%).', v_fn_name, v_overload_count;
    end if;
  end loop;

  -- 5. Assinatura exata, dono, SECURITY DEFINER, config e allowlist estrita em proacl
  foreach v_fn_sig in array v_expected_sigs loop
    begin
      v_oid := v_fn_sig::regprocedure;
    exception when others then
      raise exception 'VERIFY 031 FALHOU: assinatura canônica % não encontrada.', v_fn_sig;
    end;

    select pg_get_userbyid(p.proowner), p.prosecdef, p.proconfig, p.proacl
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

    if v_proacl is null then
      raise exception 'VERIFY 031 FALHOU: proacl NULL em % (concede EXECUTE implícito a PUBLIC).', v_fn_sig;
    end if;

    -- Allowlist estrita: SOMENTE postgres (dono) e authenticated (EXECUTE sem GRANT OPTION)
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
      raise exception 'VERIFY 031 FALHOU: grants fora da allowlist em %: %', v_fn_sig, v_unexpected_grants;
    end if;

    if not has_function_privilege('authenticated', v_oid, 'EXECUTE') then
      raise exception 'VERIFY 031 FALHOU: % não possui EXECUTE concedido a authenticated.', v_fn_sig;
    end if;
  end loop;

  -- 6. Confirma ausência absoluta de UPDATE auth.users no corpo
  if pg_get_functiondef('public.update_church_member_admin(uuid,uuid,uuid,text,text,text)'::regprocedure) ~* 'update\s+auth\.users' then
    raise exception 'VERIFY 031 FALHOU: update_church_member_admin não pode conter UPDATE auth.users.';
  end if;

  raise notice 'VERIFY 031 (#147) APROVADO: sem sobrecargas extras, allowlist ACL estrita, RLS e integridade conferidos.';
end;
$$;
