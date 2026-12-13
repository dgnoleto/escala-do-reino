-- ============================================================================
-- 031_verify_update_church_member_admin.sql
-- Verificação assertiva (allowlist + conjunto completo de constraints do escopo)
-- Migration 031 (Issue #147) — Revisão corretiva 4 (pós-3ª rodada do Codex, 12/12/2026)
--
-- DELIMITAÇÃO EXPLÍCITA DE ESCOPO COBERTO POR ESTE VERIFY:
--   Cobre 100% dos objetos alterados ou diretamente dependentes da migração 031:
--     1. Coluna `app_private.members.contact_email` (tipo `text`, nullable).
--     2. Conjunto COMPLETO de constraints (contagem exata + `pg_get_constraintdef`)
--        nas 3 tabelas tocadas pela 031:
--        - `app_private.members`: 7/7 constraints (6 baseline + `members_contact_email_valid`);
--        - `app_private.access_invitations`: 16/16 constraints (incluindo
--          `access_invitations_redemption_time` e `access_invitations_revocation_time`);
--        - `app_private.church_access`: 12/12 constraints (incluindo
--          `church_access_revocation_time`).
--     3. Trigger monotônico `members_touch_updated_at` (`tgenabled = 'O'`) e função
--        `app_private.touch_member_updated_at()` garantindo avanço de `updated_at`
--        independente de `statement_timestamp()`.
--     4. RLS e `relacl` de `app_private.members` sob allowlist ESTRITA `('postgres')`
--        — confirmada no catálogo do laboratório (`escala_rehearsal_086c`), onde
--        `supabase_admin` é superuser (`rolsuper = t`) e NÃO possui grant direto em
--        `relacl` (`relacl` efetivo = `{postgres=arwdDxtm/postgres}`). Nenhuma exceção
--        não confirmada para `supabase_admin` é aceita silenciosamente.
--     5. Conjunto completo das 2 RPCs da 031 (`update_church_member_admin`,
--        `list_church_members_admin`): sobrecargas = 1, assinatura canônica, dono
--        `postgres`, `SECURITY DEFINER`, `search_path=""`, `statement_timeout=5s`,
--        `proacl` exato `{postgres=X/postgres,authenticated=X/postgres}` (allowlist
--        `postgres` + `authenticated` EXECUTE sem GRANT OPTION) e ausência absoluta
--        de `UPDATE auth.users`.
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
  v_relowner_oid oid;
  v_relacl aclitem[];
  v_effective_relacl aclitem[];
  v_overload_count integer;
  v_unexpected_grants text;
  v_actual_def text;
  v_actual_count integer;
  v_expected_count integer;
  v_expected_tgfoid oid;
  v_actual_tgtype smallint;
  v_actual_tgfoid oid;
  v_actual_tgdef text;
  v_trigger_fn_def text;
  v_inventory_count integer := 0;
  v_uncovered_writers text;
  v_scope_regex constant text :=
    '(insert[[:space:]]+into|update[[:space:]]+(only[[:space:]]+)?|delete[[:space:]]+from)[[:space:]]*(app_private\.)?(members|access_invitations|church_access|churches|audit_entries|command_receipts|events|event_planning_receipts|church_liturgy_leaders|member_permission_receipts|event_items|assignments|teams|team_memberships|team_roles|member_qualifications|access_requests|event_types|standard_activities|service_templates|service_template_activities|service_template_parallel_services|event_type_activity_receipts|service_template_receipts)\y';
  v_fn_name text;
  v_fn_sig text;
  v_con record;
  v_tbl_count record;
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

  -- 2. Contagem total de constraints por tabela (garante 100% de cobertura sem constraints extras não auditadas)
  for v_tbl_count in
    select * from (values
      ('app_private.members', 7),
      ('app_private.access_invitations', 16),
      ('app_private.church_access', 12)
    ) as tc(tbl_name, expected_total)
  loop
    select count(*) into v_actual_count
    from pg_constraint
    where conrelid = v_tbl_count.tbl_name::regclass;

    if v_actual_count <> v_tbl_count.expected_total then
      raise exception 'VERIFY 031 FALHOU: contagem de constraints divergente em % (esperado=%, obtido=%).',
        v_tbl_count.tbl_name, v_tbl_count.expected_total, v_actual_count;
    end if;
  end loop;

  -- 3. Definições exatas de TODAS as 35 constraints (7 members + 16 access_invitations + 12 church_access)
  for v_con in
    select *
    from (values
      -- app_private.members (7/7)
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
      ('app_private.members', 'members_contact_email_valid', 'c',
       'CHECK (((contact_email IS NULL) OR ((contact_email = lower(btrim(contact_email))) AND ((char_length(contact_email) >= 3) AND (char_length(contact_email) <= 254)) AND (contact_email ~ ''^[^@\s]+@[^@\s]+\.[^@\s]+$''::text))))'),
      -- app_private.access_invitations (16/16)
      ('app_private.access_invitations', 'access_invitations_pkey', 'p',
       'PRIMARY KEY (id)'),
      ('app_private.access_invitations', 'access_invitations_church_id_fkey', 'f',
       'FOREIGN KEY (church_id) REFERENCES app_private.churches(id) ON DELETE RESTRICT'),
      ('app_private.access_invitations', 'access_invitations_issued_by_user_id_fkey', 'f',
       'FOREIGN KEY (issued_by_user_id) REFERENCES auth.users(id) ON DELETE RESTRICT'),
      ('app_private.access_invitations', 'access_invitations_member_fk', 'f',
       'FOREIGN KEY (church_id, member_id) REFERENCES app_private.members(church_id, id) ON DELETE RESTRICT'),
      ('app_private.access_invitations', 'access_invitations_redeemed_by_user_id_fkey', 'f',
       'FOREIGN KEY (redeemed_by_user_id) REFERENCES auth.users(id) ON DELETE RESTRICT'),
      ('app_private.access_invitations', 'access_invitations_revoked_by_user_id_fkey', 'f',
       'FOREIGN KEY (revoked_by_user_id) REFERENCES auth.users(id) ON DELETE RESTRICT'),
      ('app_private.access_invitations', 'access_invitations_token_digest_key', 'u',
       'UNIQUE (token_digest)'),
      ('app_private.access_invitations', 'invitations_request_reference_unique', 'u',
       'UNIQUE (church_id, member_id, id, redeemed_by_user_id, expires_at)'),
      ('app_private.access_invitations', 'access_invitations_expiration', 'c',
       'CHECK ((expires_at = (issued_at + ''72:00:00''::interval)))'),
      ('app_private.access_invitations', 'access_invitations_recipient_valid', 'c',
       'CHECK (((recipient_email = btrim(recipient_email)) AND ((char_length(recipient_email) >= 3) AND (char_length(recipient_email) <= 254))))'),
      ('app_private.access_invitations', 'access_invitations_redemption_pair', 'c',
       'CHECK ((((redeemed_at IS NULL) AND (redeemed_by_user_id IS NULL)) OR ((redeemed_at IS NOT NULL) AND (redeemed_by_user_id IS NOT NULL))))'),
      ('app_private.access_invitations', 'access_invitations_redemption_time', 'c',
       'CHECK (((redeemed_at >= issued_at) AND (redeemed_at < expires_at)))'),
      ('app_private.access_invitations', 'access_invitations_revocation_pair', 'c',
       'CHECK ((((revoked_at IS NULL) AND (revoked_by_user_id IS NULL)) OR ((revoked_at IS NOT NULL) AND (revoked_by_user_id IS NOT NULL))))'),
      ('app_private.access_invitations', 'access_invitations_revocation_time', 'c',
       'CHECK ((revoked_at >= issued_at))'),
      ('app_private.access_invitations', 'access_invitations_terminal_state', 'c',
       'CHECK ((NOT ((redeemed_at IS NOT NULL) AND (revoked_at IS NOT NULL))))'),
      ('app_private.access_invitations', 'access_invitations_token_digest_check', 'c',
       'CHECK ((octet_length(token_digest) = 32))'),
      -- app_private.church_access (12/12)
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

  -- 4. Trigger monotônico members_touch_updated_at:
  --    Confere BEFORE UPDATE FOR EACH ROW (tgtype = 19), tgenabled = 'O',
  --    ligação exata de tgfoid à função canônica app_private.touch_member_updated_at() (SQL 013),
  --    definição exata de pg_get_triggerdef e corpo monotônico com clock_timestamp().
  v_expected_tgfoid := to_regprocedure('app_private.touch_member_updated_at()');
  if v_expected_tgfoid is null then
    raise exception 'VERIFY 031 FALHOU: função canônica app_private.touch_member_updated_at() ausente no catálogo.';
  end if;

  select tg.tgtype, tg.tgfoid, pg_get_triggerdef(tg.oid)
  into v_actual_tgtype, v_actual_tgfoid, v_actual_tgdef
  from pg_trigger tg
  where tg.tgrelid = 'app_private.members'::regclass
    and tg.tgname = 'members_touch_updated_at'
    and tg.tgenabled = 'O'
    and not tg.tgisinternal;

  if not found then
    raise exception 'VERIFY 031 FALHOU: trigger members_touch_updated_at ausente ou desabilitado em app_private.members.';
  end if;

  if v_actual_tgtype <> 19 then
    raise exception 'VERIFY 031 FALHOU: trigger members_touch_updated_at não é BEFORE UPDATE FOR EACH ROW (tgtype esperado=19, obtido=%).', v_actual_tgtype;
  end if;

  if v_actual_tgfoid <> v_expected_tgfoid then
    raise exception 'VERIFY 031 FALHOU: trigger members_touch_updated_at ligado a função divergente (tgfoid esperado=% [%], obtido=% [%]).',
      v_expected_tgfoid, v_expected_tgfoid::regprocedure, v_actual_tgfoid, v_actual_tgfoid::regprocedure;
  end if;

  if v_actual_tgdef <> 'CREATE TRIGGER members_touch_updated_at BEFORE UPDATE ON app_private.members FOR EACH ROW EXECUTE FUNCTION app_private.touch_member_updated_at()' then
    raise exception 'VERIFY 031 FALHOU: definição divergente do trigger members_touch_updated_at: %', v_actual_tgdef;
  end if;

  select pg_get_functiondef(v_expected_tgfoid) into v_trigger_fn_def;
  if v_trigger_fn_def !~* 'greatest\(clock_timestamp\(\),\s*old\.updated_at\s*\+\s*interval\s*''1 microsecond''\)' then
    raise exception 'VERIFY 031 FALHOU: app_private.touch_member_updated_at() não aplica avanço monotônico estrito com clock_timestamp().';
  end if;

  -- 5. RLS e ACL efetiva sob allowlist ESTRITA ('postgres') em app_private.members
  -- (Confirmado no catálogo do laboratório: relacl efetivo contém somente o dono postgres;
  --  nenhuma exceção não confirmada para supabase_admin é admitida silenciosamente.)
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
     or a.grantee::regrole::text <> 'postgres';

  if v_unexpected_grants is not null then
    raise exception 'VERIFY 031 FALHOU: grants fora da allowlist estrita (somente postgres) em app_private.members (relacl): %', v_unexpected_grants;
  end if;

  -- 6. Guarda contra sobrecargas inesperadas (exatamente 1 assinatura por nome em public)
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

  -- 7. Assinatura exata, dono, SECURITY DEFINER, config e allowlist estrita em proacl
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

  -- 8. Confirma ausência absoluta de UPDATE auth.users no corpo
  if pg_get_functiondef('public.update_church_member_admin(uuid,uuid,uuid,text,text,text)'::regprocedure) ~* 'update\s+auth\.users' then
    raise exception 'VERIFY 031 FALHOU: update_church_member_admin não pode conter UPDATE auth.users.';
  end if;

  -- 9. Cobertura 100% do universo SECURITY DEFINER (Opção A exaustiva, sem filtro textual):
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
    raise exception 'VERIFY 031 FALHOU: função(ões) SECURITY DEFINER com proacl NULL ou EXECUTE para PUBLIC: %', v_uncovered_writers;
  end if;

  if v_inventory_count = 0 then
    raise exception 'VERIFY 031 FALHOU: universo SECURITY DEFINER retornou 0 funções.';
  end if;

  -- 10. Bloco 4.1 & 4.2: MAINTAIN em relações, padrão escapado '\_audit\_%' e schemas expostos vs PostgREST
  if not (('a_b_c' not like '\_audit\_%' escape '\') and not ('_audit_tmp' not like '\_audit\_%' escape '\')) then
    raise exception 'VERIFY 031 FALHOU: filtro escapado \_audit\_%% falhou no autoteste com underscore.';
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
      raise exception 'VERIFY 031 FALHOU: schemas expostos divergem do PostgREST (esperado=%, obtido=%).',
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
      raise exception 'VERIFY 031 FALHOU: privilégio indevido (incl. MAINTAIN) em relação(ões) de app_private: %', v_rel_priv_leaks;
    end if;
  end;

  raise notice 'VERIFY 031 (#147) APROVADO: 35/35 constraints conferidas por definição, trigger monotônico (tgfoid+tgtype=19), sobrecargas=1, allowlist ACL estrita, RLS, MAINTAIN/escape/PostgREST e universo SECURITY DEFINER (% funções, 0 com PUBLIC/NULL) conferidos.', v_inventory_count;
end;
$$;
