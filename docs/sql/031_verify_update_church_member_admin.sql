-- ============================================================================
-- 031_verify_update_church_member_admin.sql
-- Verificação assertiva (allowlist + definições de constraints) — Migration 031 (Issue #147)
-- Revisão corretiva 3 — pós-revisão completa do Codex (12/12/2026)
--
-- ACL APROVADA DO AMBIENTE (conferida com baseline canônico):
--   - Funções RPC em public: `{postgres=X/postgres,authenticated=X/postgres}`
--     (somente dono `postgres` e `authenticated` com EXECUTE sem GRANT OPTION;
--     proibidos PUBLIC/grantee=0, anon, service_role e qualquer outro papel).
--   - Tabela `app_private.members`: ACL aprovada do baseline é somente o dono
--     `postgres` (`{postgres=arwdDxtm/postgres}` ou `relacl IS NULL` ->
--     `acldefault('r', relowner)` = `postgres`).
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
--   - Valida a definição exata da nova constraint `members_contact_email_valid`
--     e das constraints canônicas do baseline em `app_private.members`,
--     `app_private.access_invitations` e `app_private.church_access` (não apenas
--     a presença).
-- ============================================================================

do $$
declare
  v_oid oid;
  v_owner text;
  v_secdef boolean;
  v_config text[];
  v_proacl aclitem[];
  v_relrowsec boolean;
  v_relowner_oid oid;
  v_relacl aclitem[];
  v_effective_relacl aclitem[];
  v_has_supabase_admin_exception boolean := false;
  v_overload_count integer;
  v_unexpected_grants text;
  v_actual_def text;
  v_fn_name text;
  v_fn_sig text;
  v_con record;
  v_expected_names text[] := array[
    'update_church_member_admin',
    'list_church_members_admin'
  ];
  v_expected_sigs text[] := array[
    'public.update_church_member_admin(uuid,uuid,uuid,text,text,text)',
    'public.list_church_members_admin(uuid,text,integer,integer)'
  ];
begin
  -- 1. Coluna contact_email em app_private.members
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

  -- 2. Definições exatas das constraints (nova + baseline) via pg_get_constraintdef(oid)
  for v_con in
    select *
    from (values
      ('app_private.members', 'members_contact_email_valid', 'c',
       'CHECK (((contact_email IS NULL) OR ((contact_email = lower(btrim(contact_email))) AND ((char_length(contact_email) >= 3) AND (char_length(contact_email) <= 254)) AND (contact_email ~ ''^[^@\s]+@[^@\s]+\.[^@\s]+$''::text))))'),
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
      ('app_private.access_invitations', 'access_invitations_church_id_fkey', 'f',
       'FOREIGN KEY (church_id) REFERENCES app_private.churches(id) ON DELETE RESTRICT'),
      ('app_private.access_invitations', 'access_invitations_member_fk', 'f',
       'FOREIGN KEY (church_id, member_id) REFERENCES app_private.members(church_id, id) ON DELETE RESTRICT'),
      ('app_private.access_invitations', 'access_invitations_expiration', 'c',
       'CHECK ((expires_at = (issued_at + ''72:00:00''::interval)))'),
      ('app_private.access_invitations', 'access_invitations_recipient_valid', 'c',
       'CHECK (((recipient_email = btrim(recipient_email)) AND ((char_length(recipient_email) >= 3) AND (char_length(recipient_email) <= 254))))'),
      ('app_private.access_invitations', 'access_invitations_redemption_pair', 'c',
       'CHECK ((((redeemed_at IS NULL) AND (redeemed_by_user_id IS NULL)) OR ((redeemed_at IS NOT NULL) AND (redeemed_by_user_id IS NOT NULL))))'),
      ('app_private.access_invitations', 'access_invitations_revocation_pair', 'c',
       'CHECK ((((revoked_at IS NULL) AND (revoked_by_user_id IS NULL)) OR ((revoked_at IS NOT NULL) AND (revoked_by_user_id IS NOT NULL))))'),
      ('app_private.access_invitations', 'access_invitations_terminal_state', 'c',
       'CHECK ((NOT ((redeemed_at IS NOT NULL) AND (revoked_at IS NOT NULL))))'),
      ('app_private.church_access', 'church_access_church_id_fkey', 'f',
       'FOREIGN KEY (church_id) REFERENCES app_private.churches(id) ON DELETE RESTRICT'),
      ('app_private.church_access', 'church_access_member_fk', 'f',
       'FOREIGN KEY (church_id, member_id) REFERENCES app_private.members(church_id, id) ON DELETE RESTRICT'),
      ('app_private.church_access', 'church_access_user_unique', 'u',
       'UNIQUE (church_id, user_id)'),
      ('app_private.church_access', 'church_access_member_unique', 'u',
       'UNIQUE (church_id, member_id)'),
      ('app_private.church_access', 'church_access_onboarding_required', 'c',
       'CHECK (((status <> ''active''::text) OR (onboarding_completed_at IS NOT NULL)))'),
      ('app_private.church_access', 'church_access_revocation_state', 'c',
       'CHECK ((((status = ''active''::text) AND (revoked_at IS NULL) AND (revoked_by_user_id IS NULL)) OR ((status = ''revoked''::text) AND (revoked_at IS NOT NULL) AND (revoked_by_user_id IS NOT NULL))))')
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
      raise exception 'VERIFY 031 FALHOU: constraint %.% (tipo %) ausente ou não validada.',
        v_con.tbl_name, v_con.con_name, v_con.con_type;
    end if;

    if v_actual_def <> v_con.expected_def then
      raise exception 'VERIFY 031 FALHOU: definição divergente em %.%. Esperado=[%] Obtido=[%].',
        v_con.tbl_name, v_con.con_name, v_con.expected_def, v_actual_def;
    end if;
  end loop;

  -- 3. RLS e ACL efetiva por allowlist em app_private.members
  select c.relowner, c.relrowsecurity, c.relacl
  into v_relowner_oid, v_relrowsec, v_relacl
  from pg_class c
  join pg_namespace n on n.oid = c.relnamespace
  where n.nspname = 'app_private'
    and c.relname = 'members';

  if pg_get_userbyid(v_relowner_oid) <> 'postgres' then
    raise exception 'VERIFY 031 FALHOU: dono de app_private.members deve ser postgres, obtido %.', pg_get_userbyid(v_relowner_oid);
  end if;

  if not coalesce(v_relrowsec, false) then
    raise exception 'VERIFY 031 FALHOU: RLS não habilitado em app_private.members.';
  end if;

  v_effective_relacl := coalesce(v_relacl, pg_catalog.acldefault('r', v_relowner_oid));

  select string_agg(
    case when a.grantee = 0 then 'PUBLIC' else a.grantee::regrole::text end || ':' || a.privilege_type,
    ', '
  )
  into v_unexpected_grants
  from aclexplode(v_effective_relacl) a
  where a.grantee = 0
     or a.grantee::regrole::text not in ('postgres', 'supabase_admin');

  if v_unexpected_grants is not null then
    raise exception 'VERIFY 031 FALHOU: grants fora da allowlist aprovada em app_private.members (relacl): %', v_unexpected_grants;
  end if;

  select exists (
    select 1
    from aclexplode(v_effective_relacl) a
    where a.grantee <> 0 and a.grantee::regrole::text = 'supabase_admin'
  ) into v_has_supabase_admin_exception;

  if v_has_supabase_admin_exception then
    raise notice 'VERIFY 031 NOTA ACL: exceção documentada supabase_admin presente em app_private.members (papel superuser interno Supabase sem exposição PostgREST).';
  end if;

  -- 4. Integridade referencial global (nenhuma FK não validada)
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

  -- 5. Guarda contra sobrecargas inesperadas (exatamente 1 assinatura por nome em public)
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

  -- 6. Assinatura exata, dono, SECURITY DEFINER, config e allowlist estrita em proacl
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

    if not exists (
      select 1
      from unnest(coalesce(v_config, array[]::text[])) as cfg
      where cfg in ('search_path=""', 'search_path=')
    ) then
      raise exception 'VERIFY 031 FALHOU: % sem SET search_path = '''' (config=%).', v_fn_sig, v_config;
    end if;

    if not ('statement_timeout=5s' = any(coalesce(v_config, array[]::text[]))) then
      raise exception 'VERIFY 031 FALHOU: % sem SET statement_timeout = ''5s'' (config=%).', v_fn_sig, v_config;
    end if;

    if v_proacl is null then
      raise exception 'VERIFY 031 FALHOU: proacl NULL em % (concede EXECUTE implícito a PUBLIC).', v_fn_sig;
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
      raise exception 'VERIFY 031 FALHOU: grants fora da allowlist aprovada em %: %', v_fn_sig, v_unexpected_grants;
    end if;

    if not has_function_privilege('authenticated', v_oid, 'EXECUTE') then
      raise exception 'VERIFY 031 FALHOU: % não possui EXECUTE concedido a authenticated.', v_fn_sig;
    end if;
  end loop;

  -- 7. Confirma ausência absoluta de UPDATE auth.users no corpo
  if pg_get_functiondef('public.update_church_member_admin(uuid,uuid,uuid,text,text,text)'::regprocedure) ~* 'update\s+auth\.users' then
    raise exception 'VERIFY 031 FALHOU: update_church_member_admin não pode conter UPDATE auth.users.';
  end if;

  raise notice 'VERIFY 031 (#147) APROVADO: definições de constraints conferidas com baseline, sem sobrecargas extras, allowlist ACL estrita e RLS conferidos.';
end;
$$;
