-- ============================================================================
-- 030_verify_church_liturgy_leaders.sql
-- Verificação assertiva da instalação da migração 030 (Issue #150).
-- Revisão corretiva 2 — pós-revisão completa do Codex (12/12/2026)
--
-- FALHA com RAISE EXCEPTION diante de qualquer divergência de:
--   - sobrecargas inesperadas das funções no esquema public (esperado = 1);
--   - assinatura canônica, dono (postgres), SECURITY DEFINER, search_path=''
--     e statement_timeout='5s';
--   - ACL efetiva por ALLOWLIST ESTRITA via aclexplode(proacl) e aclexplode(relacl),
--     rejeitando PUBLIC (grantee=0), anon, service_role ou qualquer papel extra
--     fora da lista examinada;
--   - integridade referencial validada e RLS / FORCE RLS.
-- ============================================================================

do $$
declare
  v_oid oid;
  v_owner text;
  v_secdef boolean;
  v_config text[];
  v_proacl aclitem[];
  v_relrowsec boolean;
  v_relforcerowsec boolean;
  v_relowner text;
  v_relacl aclitem[];
  v_fn_name text;
  v_fn_sig text;
  v_overload_count integer;
  v_unexpected_grants text;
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
  -- 1. Tabela app_private.church_liturgy_leaders: existência, dono, RLS, FORCE RLS e relacl allowlist
  select pg_get_userbyid(c.relowner), c.relrowsecurity, c.relforcerowsecurity, c.relacl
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

  -- Verifica pg_class.relacl por allowlist estrita via aclexplode (detecta PUBLIC grantee=0 e papéis extras)
  if v_relacl is null then
    raise exception 'VERIFY 030 FALHOU: relacl NULL em app_private.church_liturgy_leaders (exige REVOKE explícito).';
  end if;

  select string_agg(
    case when a.grantee = 0 then 'PUBLIC' else a.grantee::regrole::text end
    || ':' || a.privilege_type,
    ', '
  )
  into v_unexpected_grants
  from aclexplode(coalesce(v_relacl, array[]::aclitem[])) a
  where a.grantee = 0
     or a.grantee::regrole::text not in ('postgres', 'supabase_admin');

  if v_unexpected_grants is not null then
    raise exception 'VERIFY 030 FALHOU: grants fora da allowlist em app_private.church_liturgy_leaders (relacl): %', v_unexpected_grants;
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

  -- 3. Guarda contra sobrecargas inesperadas (exatamente 1 assinatura por nome em public)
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

  -- 4. Assinaturas, dono, SECURITY DEFINER, config e allowlist estrita em proacl de todas as 6 RPCs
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

    if not ('search_path=' = any(coalesce(v_config, array[]::text[]))) then
      raise exception 'VERIFY 030 FALHOU: % sem SET search_path = '''' (config=%).', v_fn_sig, v_config;
    end if;

    if not ('statement_timeout=5s' = any(coalesce(v_config, array[]::text[]))) then
      raise exception 'VERIFY 030 FALHOU: % sem SET statement_timeout = ''5s'' (config=%).', v_fn_sig, v_config;
    end if;

    if v_proacl is null then
      raise exception 'VERIFY 030 FALHOU: proacl NULL em % (concede EXECUTE implícito a PUBLIC).', v_fn_sig;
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
      raise exception 'VERIFY 030 FALHOU: grants fora da allowlist em %: %', v_fn_sig, v_unexpected_grants;
    end if;

    if not has_function_privilege('authenticated', v_oid, 'EXECUTE') then
      raise exception 'VERIFY 030 FALHOU: % não possui EXECUTE concedido a authenticated.', v_fn_sig;
    end if;
  end loop;

  raise notice 'VERIFY 030 (#150) APROVADO: tabela, RLS/FORCE RLS, FKs, sem sobrecargas extras, dono e allowlist ACL conferidos.';
end;
$$;
