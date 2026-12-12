-- ============================================================================
-- 030_verify_church_liturgy_leaders.sql
-- Verificação assertiva (allowlist + definições de constraints) — Migration 030 (Issue #150)
-- Revisão corretiva 3 — pós-revisão completa do Codex (12/12/2026)
--
-- ACL APROVADA DO AMBIENTE (conferida com baseline canônico):
--   - Funções RPC em public: `{postgres=X/postgres,authenticated=X/postgres}`
--     (somente dono `postgres` e `authenticated` com EXECUTE sem GRANT OPTION;
--     proibidos PUBLIC/grantee=0, anon, service_role e qualquer outro papel).
--   - Tabela `app_private.church_liturgy_leaders`: ACL aprovada do baseline é
--     somente o dono `postgres` (`{postgres=arwdDxtm/postgres}` após REVOKE
--     explícito de public, anon, authenticated, service_role).
--   - EXCEÇÃO DOCUMENTADA PARA `supabase_admin` NA TABELA:
--     No PostgreSQL gerenciado do Supabase, `supabase_admin` é papel superuser
--     interno da plataforma (sem exposição via PostgREST/API pública e sem
--     vínculo com `anon`, `authenticated` ou `service_role`) que pode receber
--     privilégios administrativos pela camada gerenciada. Por isso a allowlist
--     de `relacl` admite apenas `postgres` e, como exceção documentada de
--     infraestrutura, `supabase_admin` — rejeitando qualquer outro papel e
--     emitindo NOTICE explícito se a exceção estiver presente.
--
-- CONSTRAINTS COMPARADAS POR DEFINIÇÃO EXATA (`pg_get_constraintdef`):
--   - Valida as definições exatas de todas as constraints de
--     `app_private.church_liturgy_leaders` e das constraints canônicas do
--     baseline em `app_private.events` (não apenas a presença).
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
  v_relowner_oid oid;
  v_relacl aclitem[];
  v_effective_relacl aclitem[];
  v_has_supabase_admin_exception boolean := false;
  v_fn_name text;
  v_fn_sig text;
  v_overload_count integer;
  v_unexpected_grants text;
  v_actual_def text;
  v_con record;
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

  -- Verifica pg_class.relacl por allowlist estrita via aclexplode (detecta PUBLIC grantee=0 e papéis extras)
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
     or a.grantee::regrole::text not in ('postgres', 'supabase_admin');

  if v_unexpected_grants is not null then
    raise exception 'VERIFY 030 FALHOU: grants fora da allowlist aprovada em app_private.church_liturgy_leaders (relacl): %', v_unexpected_grants;
  end if;

  select exists (
    select 1
    from aclexplode(v_effective_relacl) a
    where a.grantee <> 0 and a.grantee::regrole::text = 'supabase_admin'
  ) into v_has_supabase_admin_exception;

  if v_has_supabase_admin_exception then
    raise notice 'VERIFY 030 NOTA ACL: exceção documentada supabase_admin presente em app_private.church_liturgy_leaders (papel superuser interno Supabase sem exposição PostgREST).';
  end if;

  -- 2. Definições exatas das constraints (nova tabela + baseline em events) via pg_get_constraintdef(oid)
  for v_con in
    select *
    from (values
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
      ('app_private.events', 'events_church_id_fkey', 'f',
       'FOREIGN KEY (church_id) REFERENCES app_private.churches(id) ON DELETE RESTRICT'),
      ('app_private.events', 'events_church_liturgy_fkey', 'f',
       'FOREIGN KEY (church_id, liturgy_leader_member_id) REFERENCES app_private.members(church_id, id) ON DELETE RESTRICT'),
      ('app_private.events', 'events_dates_order', 'c',
       'CHECK ((planned_end_at > planned_start_at))'),
      ('app_private.events', 'events_status_check', 'c',
       'CHECK ((status = ANY (ARRAY[''scheduled''::text, ''in_progress''::text, ''completed''::text, ''cancelled''::text])))')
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

  if exists (
    select 1
    from pg_constraint
    where conrelid in (
      'app_private.church_liturgy_leaders'::regclass,
      'app_private.events'::regclass
    )
      and contype = 'f'
      and convalidated = false
  ) then
    raise exception 'VERIFY 030 FALHOU: há FK não validada em church_liturgy_leaders ou events.';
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

  raise notice 'VERIFY 030 (#150) APROVADO: tabela, RLS/FORCE RLS, definições de constraints conferidas com baseline, sem sobrecargas extras, dono e allowlist ACL conferidos.';
end;
$$;
