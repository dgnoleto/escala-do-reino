-- ============================================================================
-- 030_verify_church_liturgy_leaders.sql
-- Verificação assertiva da instalação da migração 030 (Issue #150).
-- FALHA com RAISE EXCEPTION diante de qualquer divergência de assinatura,
-- dono, ACL efetiva, grant direto a PUBLIC (via pg_class.relacl e proacl),
-- REVOKE explícito de service_role, integridade referencial ou RLS/FORCE RLS.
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
  v_relowner text;
  v_relacl text[];
  v_fn_sig text;
  v_expected_sigs text[] := array[
    'public.list_church_liturgy_leaders(uuid)',
    'public.add_church_liturgy_leader(uuid,uuid,uuid)',
    'public.remove_church_liturgy_leader(uuid,uuid,uuid)',
    'public.create_church_event_edition(uuid,uuid,text,text,timestamp with time zone,timestamp with time zone,uuid,text)',
    'public.create_church_event(uuid,uuid,text,text,timestamp with time zone,timestamp with time zone,uuid)',
    'public.assign_event_liturgy_leader(uuid,uuid,uuid,uuid,integer)'
  ];
begin
  -- 1. Tabela app_private.church_liturgy_leaders: existência, dono, RLS, FORCE RLS e relacl
  select pg_get_userbyid(c.relowner), c.relrowsecurity, c.relforcerowsecurity, c.relacl::text[]
  into v_relowner, v_relrowsec, v_relforcerowsec, v_relacl
  from pg_class c
  join pg_namespace n on n.oid = c.relnamespace
  where n.nspname = 'app_private'
    and c.relname = 'church_liturgy_leaders'
    and c.relkind = 'r';

  if not found then
    raise exception 'VERIFY 030 FALHOU: tabela app_private.church_liturgy_leaders não existe.';
  end if;

  if v_relowner <> 'postgres' then
    raise exception 'VERIFY 030 FALHOU: dono da tabela church_liturgy_leaders deve ser postgres, obtido %.', v_relowner;
  end if;

  if not coalesce(v_relrowsec, false) or not coalesce(v_relforcerowsec, false) then
    raise exception 'VERIFY 030 FALHOU: RLS e FORCE RLS são obrigatórios em app_private.church_liturgy_leaders.';
  end if;

  -- Verifica pg_class.relacl diretamente (role_table_grants omite PUBLIC)
  if v_relacl is null then
    raise exception 'VERIFY 030 FALHOU: relacl NULL em app_private.church_liturgy_leaders (exige REVOKE explícito).';
  end if;

  if exists (
    select 1
    from unnest(v_relacl) as acl_entry
    where acl_entry like '=%'
       or acl_entry like 'anon=%'
       or acl_entry like 'authenticated=%'
       or acl_entry like 'service_role=%'
  ) then
    raise exception 'VERIFY 030 FALHOU: app_private.church_liturgy_leaders possui ACL direta indevida: %', v_relacl;
  end if;

  -- 2. Integridade referencial e constraints validadas
  if not exists (
    select 1
    from pg_constraint
    where conrelid = 'app_private.church_liturgy_leaders'::regclass
      and conname = 'church_liturgy_leaders_church_member_fkey'
      and contype = 'f'
      and convalidated = true
  ) then
    raise exception 'VERIFY 030 FALHOU: FK composta church_liturgy_leaders_church_member_fkey ausente ou não validada.';
  end if;

  if not exists (
    select 1
    from pg_constraint
    where conrelid = 'app_private.church_liturgy_leaders'::regclass
      and conname = 'church_liturgy_leaders_church_member_unique'
      and contype = 'u'
  ) then
    raise exception 'VERIFY 030 FALHOU: constraint unique church_liturgy_leaders_church_member_unique ausente.';
  end if;

  if exists (
    select 1
    from pg_constraint
    where conrelid = 'app_private.church_liturgy_leaders'::regclass
      and contype = 'f'
      and convalidated = false
  ) then
    raise exception 'VERIFY 030 FALHOU: há FK não validada em app_private.church_liturgy_leaders.';
  end if;

  -- 3. Assinaturas, dono, SECURITY DEFINER, config e ACL efetiva de todas as 6 RPCs
  foreach v_fn_sig in array v_expected_sigs loop
    begin
      v_oid := v_fn_sig::regprocedure;
    exception when others then
      raise exception 'VERIFY 030 FALHOU: função com assinatura canônica % não encontrada.', v_fn_sig;
    end;

    select pg_get_userbyid(p.proowner), p.prosecdef, p.proconfig, p.proacl::text[]
    into v_owner, v_secdef, v_config, v_proacl
    from pg_proc p
    where p.oid = v_oid;

    if v_owner <> 'postgres' then
      raise exception 'VERIFY 030 FALHOU: dono de % deve ser postgres, obtido %.', v_fn_sig, v_owner;
    end if;

    if not coalesce(v_secdef, false) then
      raise exception 'VERIFY 030 FALHOU: % deve ser SECURITY DEFINER.', v_fn_sig;
    end if;

    if not ('search_path=' = any(coalesce(v_config, array[]::text[]))) then
      raise exception 'VERIFY 030 FALHOU: % sem SET search_path = '''' (config=%).', v_fn_sig, v_config;
    end if;

    if not ('statement_timeout=5s' = any(coalesce(v_config, array[]::text[]))) then
      raise exception 'VERIFY 030 FALHOU: % sem SET statement_timeout = ''5s'' (config=%).', v_fn_sig, v_config;
    end if;

    if v_proacl is null then
      raise exception 'VERIFY 030 FALHOU: proacl NULL em % (concede EXECUTE implícito a PUBLIC).', v_fn_sig;
    end if;

    if has_function_privilege('public', v_oid, 'EXECUTE')
       or exists (select 1 from unnest(v_proacl) a where a like '=%') then
      raise exception 'VERIFY 030 FALHOU: % possui EXECUTE concedido a PUBLIC (proacl=%).', v_fn_sig, v_proacl;
    end if;

    if has_function_privilege('anon', v_oid, 'EXECUTE')
       or exists (select 1 from unnest(v_proacl) a where a like 'anon=%') then
      raise exception 'VERIFY 030 FALHOU: % possui EXECUTE concedido a anon (proacl=%).', v_fn_sig, v_proacl;
    end if;

    if has_function_privilege('service_role', v_oid, 'EXECUTE')
       or exists (select 1 from unnest(v_proacl) a where a like 'service_role=%') then
      raise exception 'VERIFY 030 FALHOU: % possui EXECUTE concedido a service_role (proacl=%).', v_fn_sig, v_proacl;
    end if;

    if not has_function_privilege('authenticated', v_oid, 'EXECUTE') then
      raise exception 'VERIFY 030 FALHOU: % não possui EXECUTE concedido a authenticated.', v_fn_sig;
    end if;
  end loop;

  raise notice 'VERIFY 030 (#150) APROVADO: tabela, RLS/FORCE RLS, FKs, assinaturas, dono e ACL efetiva conferidos.';
end;
$$;
