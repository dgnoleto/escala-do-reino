-- Escala do Reino: issue #85. Pacote de instalação 027 + 028 (uma única transação).
-- Aplica a elegibilidade de criação de igreja (027) e as travas efetivas nas RPCs de convite e solicitação (028).
-- Pré-condição: o catálogo das seis RPCs idêntico ao do piloto: uma sobrecarga, assinatura, retorno, owner postgres,
-- SECURITY DEFINER, proconfig (search_path vazio e statement_timeout 5s), ACL EXECUTE exata (authenticated, postgres),
-- volatilidade e md5 do corpo normalizado sem CR. Divergência em qualquer item recusa a instalação.
-- Reversão: docs/sql/027_028_reversao.sql. Tudo ou nada: falha em qualquer etapa desfaz a transação inteira.
-- Ordem de travas do pacote: comando/cota -> continuidade -> linha da conta (FOR SHARE) -> e-mail -> usuário -> linhas.
-- STATUS: gerado localmente, não aplicado no piloto. Aplicar somente com autorização expressa do responsável.
begin;
set local lock_timeout = '5s';
set local statement_timeout = '30s';

-- PREFLIGHT: catálogo das seis definições de partida
do $pre$
declare
  v_e record;
  v_n integer;
  v_p record;
  v_acl text;
  v_cfg text[];
begin
  for v_e in select * from (values
    ('check_church_creation_eligibility','','TABLE(eligible boolean, reason text, active_admin_church_name text, active_admin_church_id uuid)','e16bfe51ac7c2322470869d9280a8169','s'),
    ('create_my_church','p_command_id uuid, p_name text, p_creator_name text, p_timezone text, p_address text DEFAULT NULL::text, p_google_maps_url text DEFAULT NULL::text, p_default_duration_policy text DEFAULT ''warn''::text','TABLE(church_id uuid, church_name text, member_id uuid, display_name text, timezone text, default_duration_policy text, is_admin boolean, already_existed boolean)','3d10983a8f71f51bdbaf3532707b01f0','v'),
    ('issue_church_invitation','p_command_id uuid, p_church_id uuid, p_member_id uuid, p_recipient_email text','TABLE(invitation_id uuid, church_id uuid, member_id uuid, recipient_email text, raw_token text, expires_at timestamp with time zone, issued_at timestamp with time zone, previous_invitation_revoked boolean, previous_request_cancelled boolean)','3bcc6db61e5809ddc832e0a0ed6ff240','v'),
    ('redeem_invitation_confirm_name','p_command_id uuid, p_raw_token text, p_expected_display_name text','TABLE(church_id uuid, church_name text, member_id uuid, display_name text, access_granted boolean, onboarding_completed_at timestamp with time zone)','ac3f49f6e05eaf2fc212f4792838cd18','v'),
    ('redeem_invitation_propose_name','p_command_id uuid, p_raw_token text, p_proposed_display_name text','TABLE(request_id uuid, church_id uuid, member_id uuid, original_display_name text, proposed_display_name text, status text, expires_at timestamp with time zone, submitted_at timestamp with time zone)','a8fc4caa9c06dc8d6d010ce598d6d727','v'),
    ('decide_access_request','p_command_id uuid, p_church_id uuid, p_request_id uuid, p_decision text','TABLE(request_id uuid, member_id uuid, final_display_name text, decision text, access_granted boolean, decided_at timestamp with time zone, error_code text)','51f41a3d6e20c3615db32cb05d958e21','v')
  ) as t(proname, args, res, md5, vol) loop
    select count(*) into v_n from pg_proc p join pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'public' and p.proname = v_e.proname;
    if v_n <> 1 then
      raise exception 'Preflight: % deve ter exatamente uma sobrecarga, encontrado %', v_e.proname, v_n;
    end if;
    select p.* into v_p from pg_proc p join pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'public' and p.proname = v_e.proname;
    if pg_get_function_arguments(v_p.oid) <> v_e.args
       or pg_get_function_result(v_p.oid) <> v_e.res then
      raise exception 'Preflight: argumentos (com defaults) ou retorno divergentes em %', v_e.proname;
    end if;
    if pg_get_userbyid(v_p.proowner) <> 'postgres' or not v_p.prosecdef then
      raise exception 'Preflight: owner ou SECURITY DEFINER divergente em %', v_e.proname;
    end if;
    if (select l.lanname from pg_language l where l.oid = v_p.prolang) is distinct from 'plpgsql'
       or v_p.proisstrict is distinct from false or v_p.proleakproof is distinct from false
       or v_p.proparallel is distinct from 'u' or v_p.prokind is distinct from 'f' then
      raise exception 'Preflight: linguagem, strict, leakproof, paralelismo ou tipo divergentes em %', v_e.proname;
    end if;
    v_cfg := v_p.proconfig;
    if coalesce(cardinality(v_cfg), 0) <> 2
       or not coalesce('search_path=""' = any(v_cfg), false)
       or not coalesce('statement_timeout=5s' = any(v_cfg), false) then
      raise exception 'Preflight: proconfig divergente em % (esperado exatamente search_path vazio e statement_timeout 5s)', v_e.proname;
    end if;
    select string_agg(pg_get_userbyid(a.grantee) || ':' || a.privilege_type || ':' || a.is_grantable::text || ':' || pg_get_userbyid(a.grantor), ' | ' order by pg_get_userbyid(a.grantee), a.privilege_type) into v_acl
      from aclexplode(v_p.proacl) a;
    if coalesce(v_acl, '') <> 'authenticated:EXECUTE:false:postgres | postgres:EXECUTE:false:postgres' then
      raise exception 'Preflight: ACL divergente em % (grantee, privilégio, delegação ou grantor): %', v_e.proname, coalesce(v_acl, '(nula)');
    end if;
    if has_function_privilege('anon', v_p.oid, 'EXECUTE') or has_function_privilege('service_role', v_p.oid, 'EXECUTE')
       or not has_function_privilege('authenticated', v_p.oid, 'EXECUTE') then
      raise exception 'Preflight: permissão efetiva de EXECUTE divergente em %', v_e.proname;
    end if;
    if md5(replace(v_p.prosrc, chr(13), '')) <> v_e.md5 or v_p.provolatile::text <> v_e.vol then
      raise exception 'Preflight: corpo ou volatilidade divergente em %', v_e.proname;
    end if;
  end loop;
end
$pre$;

-- 027: elegibilidade de criação de igreja

create or replace function public.check_church_creation_eligibility()
returns table (
  eligible boolean,
  reason text,
  active_admin_church_name text,
  active_admin_church_id uuid
)
language plpgsql
security definer
set search_path = ''
set statement_timeout = '5s'
as $function$
declare
  v_user_id uuid;
  v_email_confirmed boolean;
  v_not_deleted boolean;
  v_not_anonymous boolean;
  v_not_banned boolean;
  v_admin_church_id uuid;
  v_admin_church_name text;
begin
  v_user_id := (select auth.uid());
  if v_user_id is null then
    raise exception 'Não autenticado.' using errcode = '28000';
  end if;

  select
    (u.email_confirmed_at is not null and coalesce(pg_catalog.btrim(u.email), '') <> ''),
    u.deleted_at is null,
    not coalesce(u.is_anonymous, false),
    (u.banned_until is null or u.banned_until <= statement_timestamp())
  into v_email_confirmed, v_not_deleted, v_not_anonymous, v_not_banned
  from auth.users u
  where u.id = v_user_id;

  if v_email_confirmed is null then
    return query select false, 'user_not_found'::text, null::text, null::uuid;
    return;
  end if;

  if not v_email_confirmed then
    return query select false, 'email_not_confirmed'::text, null::text, null::uuid;
    return;
  end if;

  if not v_not_banned then
    return query select false, 'account_blocked'::text, null::text, null::uuid;
    return;
  end if;

  if not v_not_anonymous then
    return query select false, 'anonymous_not_allowed'::text, null::text, null::uuid;
    return;
  end if;

  if not v_not_deleted then
    return query select false, 'account_deleted'::text, null::text, null::uuid;
    return;
  end if;

  -- Consulta se já possui administração ativa em alguma igreja
  select ca.church_id, c.name
  into v_admin_church_id, v_admin_church_name
  from app_private.church_access ca
  join app_private.churches c on c.id = ca.church_id
  where ca.user_id = v_user_id
    and ca.is_admin = true
    and ca.status = 'active'
  limit 1;

  if v_admin_church_id is not null then
    return query select false, 'already_admin'::text, v_admin_church_name, v_admin_church_id;
    return;
  end if;

  -- Decisão 02/12/2026 (#85): conta com vínculo ativo em qualquer igreja não é elegível para criar igreja
  if exists (
    select 1
    from app_private.church_access ca
    join app_private.churches c on c.id = ca.church_id and c.status = 'active'
    join app_private.members m on m.church_id = ca.church_id and m.id = ca.member_id and m.status = 'active'
    where ca.user_id = v_user_id
      and ca.status = 'active'
  ) then
    return query select false, 'active_member'::text, null::text, null::uuid;
    return;
  end if;

  -- Decisão 02/12/2026 (#85): convite de acesso aberto (não resgatado, não revogado, não expirado) ao e-mail da conta
  if exists (
    select 1
    from app_private.access_invitations ai
    join app_private.churches c on c.id = ai.church_id and c.status = 'active'
    join app_private.members m on m.church_id = ai.church_id and m.id = ai.member_id and m.status = 'active'
    where lower(pg_catalog.btrim(ai.recipient_email)) = (
            select lower(pg_catalog.btrim(u.email)) from auth.users u where u.id = v_user_id
          )
      and ai.redeemed_at is null
      and ai.revoked_at is null
      and ai.expires_at > clock_timestamp()
  ) then
    return query select false, 'pending_invitation'::text, null::text, null::uuid;
    return;
  end if;

  -- Decisão 02/12/2026 (#85, achado do Antigravity confirmado): solicitação de nome pendente conta como convite em andamento
  if exists (
    select 1
    from app_private.access_requests ar
    join app_private.churches c on c.id = ar.church_id and c.status = 'active'
    join app_private.members m on m.church_id = ar.church_id and m.id = ar.member_id and m.status = 'active'
    where ar.requester_user_id = v_user_id
      and ar.status = 'pending'
      and ar.expires_at > clock_timestamp()
  ) then
    return query select false, 'pending_access_request'::text, null::text, null::uuid;
    return;
  end if;

  return query select true, 'eligible'::text, null::text, null::uuid;
end;
$function$;

-- 4. Endpoint atômico para criação de igreja com idempotência, auditoria e salvaguardas
create or replace function public.create_my_church(
  p_command_id uuid,
  p_name text,
  p_creator_name text,
  p_timezone text,
  p_address text default null,
  p_google_maps_url text default null,
  p_default_duration_policy text default 'warn'
)
returns table (
  church_id uuid,
  church_name text,
  member_id uuid,
  display_name text,
  timezone text,
  default_duration_policy text,
  is_admin boolean,
  already_existed boolean
)
language plpgsql
security definer
set search_path = ''
set statement_timeout = '5s'
as $function$
declare
  v_user_id uuid;
  v_clean_name text;
  v_clean_creator_name text;
  v_clean_timezone text;
  v_clean_address text;
  v_clean_maps_url text;
  v_params_json jsonb;
  v_params_hash bytea;
  v_existing_hash bytea;
  v_existing_church_id uuid;
  v_existing_member_id uuid;
  v_existing_action text;
  v_email_confirmed boolean;
  v_not_deleted boolean;
  v_not_anonymous boolean;
  v_not_banned boolean;
  v_new_church_id uuid;
  v_new_member_id uuid;
  v_recent_creations integer;
begin
  if pg_catalog.current_setting('transaction_isolation') <> 'read committed' then
    raise exception 'Nível de isolamento não suportado: exige READ COMMITTED.' using errcode = '42501';
  end if;
  v_user_id := (select auth.uid());
  if v_user_id is null then
    raise exception 'Não autenticado.' using errcode = '28000';
  end if;

  if p_command_id is null then
    raise exception 'Identificador de comando obrigatório.' using errcode = '22004';
  end if;

  if p_name is null then
    raise exception 'Nome da igreja obrigatório.' using errcode = '22004';
  end if;

  if p_creator_name is null then
    raise exception 'Nome do criador obrigatório.' using errcode = '22004';
  end if;

  if p_timezone is null then
    raise exception 'Fuso horário obrigatório.' using errcode = '22004';
  end if;

  if p_default_duration_policy is null then
    raise exception 'Política de duração obrigatória.' using errcode = '22004';
  end if;

  -- Normalização em NFC e sanitização de limites
  v_clean_name := pg_catalog.btrim(pg_catalog.normalize(p_name, 'NFC'));
  if char_length(v_clean_name) < 1 or char_length(v_clean_name) > 160 then
    raise exception 'Nome da igreja deve ter entre 1 e 160 caracteres.' using errcode = '23514';
  end if;

  v_clean_creator_name := pg_catalog.btrim(pg_catalog.normalize(p_creator_name, 'NFC'));
  if char_length(v_clean_creator_name) < 1 or char_length(v_clean_creator_name) > 120 then
    raise exception 'Nome do criador deve ter entre 1 e 120 caracteres.' using errcode = '23514';
  end if;

  v_clean_timezone := pg_catalog.btrim(p_timezone);
  if not exists (
    select 1 from pg_catalog.pg_timezone_names as t where t.name = v_clean_timezone
  ) then
    raise exception 'Identificador de fuso horário inválido.' using errcode = '23514';
  end if;

  v_clean_address := case when p_address is not null then pg_catalog.btrim(p_address) else null end;
  if v_clean_address = '' then
    v_clean_address := null;
  end if;
  if v_clean_address is not null and char_length(v_clean_address) > 500 then
    raise exception 'Endereço deve ter no máximo 500 caracteres.' using errcode = '23514';
  end if;

  v_clean_maps_url := case when p_google_maps_url is not null then pg_catalog.btrim(p_google_maps_url) else null end;
  if v_clean_maps_url = '' then
    v_clean_maps_url := null;
  end if;
  if v_clean_maps_url is not null and not (
    v_clean_maps_url ~* '^https://(maps\.app\.goo\.gl/|goo\.gl/maps/|(www\.)?google\.(com(\.[a-z]{2})?|[a-z]{2})/maps|maps\.google\.(com(\.[a-z]{2})?|[a-z]{2})/)'
  ) then
    raise exception 'Link do Google Maps deve ser uma URL válida de compartilhamento do Google Maps.' using errcode = '23514';
  end if;

  if p_default_duration_policy not in ('warn', 'block') then
    raise exception 'Política de duração deve ser warn ou block.' using errcode = '23514';
  end if;

  -- Resumo criptográfico estruturado e determinístico dos parâmetros incluindo a ação
  v_params_json := jsonb_build_object(
    'action', 'create_church',
    'name', v_clean_name,
    'creator_name', v_clean_creator_name,
    'timezone', v_clean_timezone,
    'address', v_clean_address,
    'google_maps_url', v_clean_maps_url,
    'default_duration_policy', p_default_duration_policy
  );
  v_params_hash := pg_catalog.sha256(convert_to(v_params_json::text, 'UTF8'));

  -- Bloqueio consultivo transacional serializa criações concorrentes da mesma conta
  perform pg_catalog.pg_advisory_xact_lock(hashtext('create_my_church_quota'), hashtext(v_user_id::text));

  -- Trava por e-mail normalizado: mesma chave da emissão de convite (011, 01) e dos resgates/aprovações que concedem vínculo (011, 03 e 08).
  -- Assim a checagem de elegibilidade abaixo enxerga o efeito de qualquer operação concorrente já confirmada.
  -- Linha da conta bloqueada (FOR SHARE) antes da validação do e-mail: o e-mail não muda até o fim da transação.
  perform 1 from auth.users u where u.id = v_user_id for share;
  if coalesce(pg_catalog.btrim((select u.email from auth.users u where u.id = v_user_id)), '') = '' then
    raise exception 'Conta sem e-mail válido.' using errcode = '42501';
  end if;
  perform pg_catalog.pg_advisory_xact_lock(hashtextextended('escala_elegibilidade_email:' || ((select pg_catalog.lower(pg_catalog.btrim(u.email)) from auth.users u where u.id = v_user_id for share)), 0));

  -- Trava complementar por user_id (imutável): cobre escritores que conhecem a conta mas não o e-mail
  -- (resgate, aprovação e proposta de nome). Ordem: cota -> e-mail -> usuário -> linhas de domínio.
  perform pg_catalog.pg_advisory_xact_lock(hashtextextended('escala_elegibilidade_usuario:' || v_user_id::text, 0));

  -- Verificação de status da conta em auth.users
  select
    (u.email_confirmed_at is not null and coalesce(pg_catalog.btrim(u.email), '') <> ''),
    u.deleted_at is null,
    not coalesce(u.is_anonymous, false),
    (u.banned_until is null or u.banned_until <= statement_timestamp())
  into v_email_confirmed, v_not_deleted, v_not_anonymous, v_not_banned
  from auth.users u
  where u.id = v_user_id;

  -- 1) Verificação prioritária de recibo existente: recupera resultado original
  select cr.params_hash, cr.church_id, cr.result_member_id, cr.action
  into v_existing_hash, v_existing_church_id, v_existing_member_id, v_existing_action
  from app_private.command_receipts cr
  where cr.user_id = v_user_id and cr.command_id = p_command_id;

  if v_existing_hash is not null then
    if v_existing_action <> 'create_church' then
      raise exception 'Identificador de comando já utilizado para outra operação.' using errcode = '23505';
    end if;

    if v_existing_hash <> v_params_hash then
      raise exception 'Comando já executado com parâmetros diferentes.' using errcode = '23505';
    end if;

    -- Revalida autorização da conta: conta bloqueada/inelegível não obtém confirmação de acesso
    if v_email_confirmed is null or not v_email_confirmed or not v_not_deleted or not v_not_anonymous or not v_not_banned then
      raise exception 'Conta inelegível ou bloqueada.' using errcode = '42501';
    end if;

    -- Revalida o acesso atual à igreja criada: não restaura nem devolve admin se revogado ou inativo
    if not exists (
      select 1
      from app_private.churches c
      join app_private.members m on m.id = v_existing_member_id and m.church_id = c.id
      join app_private.church_access ca on ca.church_id = c.id and ca.user_id = v_user_id and ca.member_id = m.id
      where c.id = v_existing_church_id
        and c.status = 'active'
        and m.status = 'active'
        and ca.status = 'active'
        and ca.is_admin = true
    ) then
      raise exception 'Acesso administrativo à igreja criada não é mais válido ou foi revogado.' using errcode = '42501';
    end if;

    return query
    select
      c.id as church_id,
      c.name as church_name,
      m.id as member_id,
      m.display_name,
      c.timezone,
      c.default_duration_policy,
      true as is_admin,
      true as already_existed
    from app_private.churches c
    join app_private.members m on m.id = v_existing_member_id and m.church_id = c.id
    where c.id = v_existing_church_id;
    return;
  end if;

  -- 2) Revalidação estrita de elegibilidade da conta para nova criação
  if v_email_confirmed is null or not v_email_confirmed or not v_not_deleted or not v_not_anonymous or not v_not_banned then
    raise exception 'Conta inelegível para criar igreja.' using errcode = '42501';
  end if;

  -- Validação do limite de 1 administração ativa por conta Auth
  if exists (
    select 1 from app_private.church_access ca
    where ca.user_id = v_user_id
      and ca.is_admin = true
      and ca.status = 'active'
  ) then
    raise exception 'Conta já possui administração ativa em outra igreja.' using errcode = '42501';
  end if;

  -- Decisão 02/12/2026 (#85): membro ativo ou convidado não cria igreja (mesma regra de check_church_creation_eligibility)
  if exists (
    select 1
    from app_private.church_access ca
    join app_private.churches c on c.id = ca.church_id and c.status = 'active'
    join app_private.members m on m.church_id = ca.church_id and m.id = ca.member_id and m.status = 'active'
    where ca.user_id = v_user_id
      and ca.status = 'active'
  ) then
    raise exception 'Conta com vínculo ativo a uma igreja não pode criar nova igreja.' using errcode = '42501';
  end if;

  if exists (
    select 1
    from app_private.access_invitations ai
    join app_private.churches c on c.id = ai.church_id and c.status = 'active'
    join app_private.members m on m.church_id = ai.church_id and m.id = ai.member_id and m.status = 'active'
    where lower(pg_catalog.btrim(ai.recipient_email)) = (
            select lower(pg_catalog.btrim(u.email)) from auth.users u where u.id = v_user_id
          )
      and ai.redeemed_at is null
      and ai.revoked_at is null
      and ai.expires_at > clock_timestamp()
  ) then
    raise exception 'Conta com convite de acesso pendente não pode criar nova igreja.' using errcode = '42501';
  end if;

  if exists (
    select 1
    from app_private.access_requests ar
    join app_private.churches c on c.id = ar.church_id and c.status = 'active'
    join app_private.members m on m.church_id = ar.church_id and m.id = ar.member_id and m.status = 'active'
    where ar.requester_user_id = v_user_id
      and ar.status = 'pending'
      and ar.expires_at > clock_timestamp()
  ) then
    raise exception 'Conta com solicitação de nome pendente não pode criar nova igreja.' using errcode = '42501';
  end if;

  -- Limite técnico de taxa compartilhada para criação de igrejas (10 por dia)
  select count(*) into v_recent_creations
  from app_private.command_receipts cr
  where cr.user_id = v_user_id
    and cr.action = 'create_church'
    and cr.created_at >= statement_timestamp() - interval '24 hours';

  if v_recent_creations >= 10 then
    raise exception 'Limite de requisições excedido. Aguarde antes de criar uma nova igreja.' using errcode = 'P0004';
  end if;

  -- 3) Criação atômica em transação única
  v_new_church_id := gen_random_uuid();
  v_new_member_id := gen_random_uuid();

  insert into app_private.churches (
    id, name, timezone, address, google_maps_url, default_duration_policy, status,
    created_at, updated_at
  ) values (
    v_new_church_id, v_clean_name, v_clean_timezone, v_clean_address, v_clean_maps_url,
    p_default_duration_policy, 'active', statement_timestamp(), statement_timestamp()
  );

  insert into app_private.members (
    id, church_id, display_name, status, created_by_user_id,
    created_at, updated_at
  ) values (
    v_new_member_id, v_new_church_id, v_clean_creator_name, 'active', v_user_id,
    statement_timestamp(), statement_timestamp()
  );

  insert into app_private.church_access (
    id, church_id, user_id, member_id, status, is_admin,
    onboarding_completed_at, granted_by_user_id, granted_at,
    created_at, updated_at
  ) values (
    gen_random_uuid(), v_new_church_id, v_user_id, v_new_member_id, 'active', true,
    statement_timestamp(), v_user_id, statement_timestamp(),
    statement_timestamp(), statement_timestamp()
  );

  insert into app_private.audit_entries (
    church_id, action, actor_user_id, actor_source, maintenance_operator,
    target_type, target_id, details, occurred_at
  ) values (
    v_new_church_id, 'create_church', v_user_id, 'application', null,
    'church', v_new_church_id,
    jsonb_build_object(
      'command_id', p_command_id,
      'church_name', v_clean_name,
      'creator_member_id', v_new_member_id,
      'creator_display_name', v_clean_creator_name,
      'timezone', v_clean_timezone,
      'default_duration_policy', p_default_duration_policy
    ),
    statement_timestamp()
  );

  insert into app_private.command_receipts (
    church_id, user_id, command_id, action, params_hash, result_member_id, created_at
  ) values (
    v_new_church_id, v_user_id, p_command_id, 'create_church', v_params_hash, v_new_member_id,
    statement_timestamp()
  );

  return query
  select
    v_new_church_id,
    v_clean_name,
    v_new_member_id,
    v_clean_creator_name,
    v_clean_timezone,
    p_default_duration_policy,
    true as is_admin,
    false as already_existed;
end;
$function$;


-- 028: travas efetivas nas RPCs de convite e solicitação

create or replace function public.issue_church_invitation(
  p_command_id uuid,
  p_church_id uuid,
  p_member_id uuid,
  p_recipient_email text
)
returns table (
  invitation_id uuid,
  church_id uuid,
  member_id uuid,
  recipient_email text,
  raw_token text,
  expires_at timestamptz,
  issued_at timestamptz,
  previous_invitation_revoked boolean,
  previous_request_cancelled boolean
)
language plpgsql
security definer
set search_path = ''
set statement_timeout = '5s'
as $function$
declare
  v_user_id uuid;
  v_clean_email text;
  v_params_json jsonb;
  v_params_hash bytea;
  v_existing_action text;
  v_existing_hash bytea;
  v_existing_payload jsonb;
  v_church_id uuid;
  v_access_id uuid;
  v_target_member_id uuid;
  v_prev_invitation_id uuid;
  v_prev_request_id uuid;
  v_prev_request_expires timestamptz;
  v_crypto_ns text;
  v_raw_bytes bytea;
  v_raw_token text;
  v_token_digest bytea;
  v_now timestamptz;
  v_expires_at timestamptz;
  v_new_invitation_id uuid;
  v_result_payload jsonb;
  v_prev_inv_revoked boolean := false;
  v_prev_req_cancelled boolean := false;
begin
  -- 016: decisões após espera exigem snapshots novos por instrução.
  if current_setting('transaction_isolation') <> 'read committed' then
    raise exception 'Esta operação exige READ COMMITTED.' using errcode = '42501';
  end if;
  v_user_id := (select auth.uid());
  if v_user_id is null then
    raise exception 'Não autenticado.' using errcode = '28000';
  end if;

  if p_command_id is null or p_church_id is null or p_member_id is null or p_recipient_email is null then
    raise exception 'Parâmetros obrigatórios incompletos.' using errcode = '22004';
  end if;

  v_clean_email := pg_catalog.lower(pg_catalog.btrim(p_recipient_email));
  if char_length(v_clean_email) < 3 or char_length(v_clean_email) > 254
     or v_clean_email !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' then
    raise exception 'Endereço de e-mail inválido.' using errcode = '23514';
  end if;

  v_params_json := jsonb_build_object(
    'v', 2,
    'action', 'issue_invitation',
    'church_id', p_church_id,
    'member_id', p_member_id,
    'recipient_email', v_clean_email
  );
  v_params_hash := pg_catalog.sha256(pg_catalog.convert_to(v_params_json::text, 'UTF8'));

  -- Serialização transacional do comando por (auth.uid(), command_id) antes de bloqueios de domínio
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtext(v_user_id::text), pg_catalog.hashtext(p_command_id::text));

  -- 028 (#85, item 5): pré-checagem de autoridade (precedência da 016 preservada).
  -- Pré-checagem de autoridade por leitura simples, ANTES da trava compartilhada (sem trava).
  -- Preserva a precedência da 016: sem recibo deste comando, o impedimento de existência/estado (P0002) vem antes de 42501.
  -- Com recibo, a colisão e o replay decidem, como na 016.
  if not exists (select 1 from app_private.command_receipts cr where cr.user_id = v_user_id and cr.command_id = p_command_id) then
    if not exists (select 1 from app_private.churches c where c.id = p_church_id and c.status = 'active') then
      raise exception 'Igreja não encontrada ou inativa.' using errcode = 'P0002';
    end if;
    if not exists (
      select 1
      from app_private.church_access ca
      join auth.users u on u.id = ca.user_id
      join app_private.churches c on c.id = ca.church_id
      join app_private.members m on m.church_id = ca.church_id and m.id = ca.member_id
      where ca.church_id = p_church_id
        and ca.user_id = v_user_id
        and ca.is_admin = true
        and ca.status = 'active'
        and ca.onboarding_completed_at is not null
        and c.status = 'active'
        and m.status = 'active'
        and u.email_confirmed_at is not null
        and u.deleted_at is null
        and not coalesce(u.is_anonymous, false)
        and (u.banned_until is null or u.banned_until <= clock_timestamp())
    ) then
      raise exception 'Acesso administrativo não autorizado nesta igreja.' using errcode = '42501';
    end if;
  end if;

  -- 016: antes de qualquer lock de linha, inclusive do operador.
  perform pg_catalog.pg_advisory_xact_lock(hashtext('church_admin_continuity'), hashtext(p_church_id::text));

  -- 028 (#85): trava por e-mail normalizado após a continuidade administrativa e antes das linhas de domínio.
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('escala_elegibilidade_email:' || pg_catalog.lower(pg_catalog.btrim(v_clean_email)), 0));


  -- Reconsulta de recibo existente
  select cr.action, cr.params_hash, cr.result_payload
  into v_existing_action, v_existing_hash, v_existing_payload
  from app_private.command_receipts cr
  where cr.user_id = v_user_id and cr.command_id = p_command_id;

  if v_existing_hash is not null then
    if v_existing_action <> 'issue_invitation' or v_existing_hash <> v_params_hash then
      raise exception 'Comando já executado com parâmetros diferentes.' using errcode = '23505';
    end if;

    -- Revalidação estrita da autorização administrativa atual antes do replay
    if not exists (
      select 1
      from app_private.church_access ca
      join auth.users u on u.id = ca.user_id
      join app_private.churches c on c.id = ca.church_id
      join app_private.members m on m.church_id = ca.church_id and m.id = ca.member_id
      where ca.church_id = p_church_id
        and ca.user_id = v_user_id
        and ca.is_admin = true
        and ca.status = 'active'
        and ca.onboarding_completed_at is not null
        and c.status = 'active'
        and m.status = 'active'
        and u.email_confirmed_at is not null
        and u.deleted_at is null
        and not coalesce(u.is_anonymous, false)
        and (u.banned_until is null or u.banned_until <= clock_timestamp())
    ) then
      raise exception 'Acesso administrativo não autorizado nesta igreja.' using errcode = '42501';
    end if;

    -- Replay de emissão: raw_token não recuperável por segurança
    return query
    select
      (v_existing_payload->>'invitation_id')::uuid,
      (v_existing_payload->>'church_id')::uuid,
      (v_existing_payload->>'member_id')::uuid,
      (v_existing_payload->>'recipient_email')::text,
      null::text,
      (v_existing_payload->>'expires_at')::timestamptz,
      (v_existing_payload->>'issued_at')::timestamptz,
      coalesce((v_existing_payload->>'previous_invitation_revoked')::boolean, false),
      coalesce((v_existing_payload->>'previous_request_cancelled')::boolean, false);
    return;
  end if;

  -- Bloqueios de domínio na ordem canônica:
  -- 1) Igreja SHARE
  select c.id into v_church_id
  from app_private.churches c
  where c.id = p_church_id and c.status = 'active'
  for share;

  if v_church_id is null then
    raise exception 'Igreja não encontrada ou inativa.' using errcode = 'P0002';
  end if;

  -- 2) Operador SHARE
  select ca.id into v_access_id
  from app_private.church_access ca
  join auth.users u on u.id = ca.user_id
  join app_private.members m on m.church_id = ca.church_id and m.id = ca.member_id
  where ca.church_id = p_church_id
    and ca.user_id = v_user_id
    and ca.is_admin = true
    and ca.status = 'active'
    and ca.onboarding_completed_at is not null
    and m.status = 'active'
    and u.email_confirmed_at is not null
    and u.deleted_at is null
    and not coalesce(u.is_anonymous, false)
    and (u.banned_until is null or u.banned_until <= clock_timestamp())
  for share;

  if v_access_id is null then
    raise exception 'Acesso administrativo não autorizado nesta igreja.' using errcode = '42501';
  end if;

  -- 3) Membro Alvo FOR UPDATE
  select m.id into v_target_member_id
  from app_private.members m
  where m.church_id = p_church_id and m.id = p_member_id and m.status = 'active'
  for update;

  if v_target_member_id is null then
    raise exception 'Membro não encontrado ou inativo.' using errcode = 'P0002';
  end if;

  -- Revalida ausência de vínculo ativo para o membro
  if exists (
    select 1 from app_private.church_access ca
    where ca.church_id = p_church_id and ca.member_id = p_member_id and ca.status = 'active'
  ) then
    raise exception 'Membro já possui acesso ativo na igreja.' using errcode = '23505';
  end if;

  -- Proibição de bypass de revogação
  if exists (
    select 1 from app_private.church_access ca
    where ca.church_id = p_church_id and ca.member_id = p_member_id and ca.status = 'revoked'
  ) then
    raise exception 'Membro possui vínculo anterior revogado. Convite não pode reativar vínculo revogado.' using errcode = '42501';
  end if;

  -- 4) Finalização de convite aberto anterior
  select ai.id into v_prev_invitation_id
  from app_private.access_invitations ai
  where ai.church_id = p_church_id and ai.member_id = p_member_id
    and ai.redeemed_at is null and ai.revoked_at is null
  for update;

  if v_prev_invitation_id is not null then
    update app_private.access_invitations
    set revoked_at = clock_timestamp(),
        revoked_by_user_id = v_user_id
    where id = v_prev_invitation_id;

    v_prev_inv_revoked := true;

    insert into app_private.audit_entries (
      church_id, action, actor_user_id, actor_source, maintenance_operator,
      target_type, target_id, details, occurred_at
    ) values (
      p_church_id, 'revoke_access_invitation', v_user_id, 'application', null,
      'access_invitations', v_prev_invitation_id,
      jsonb_build_object('reason', 'reissued_by_admin', 'member_id', p_member_id),
      clock_timestamp()
    );
  end if;

  -- 5) Se houver solicitação de alteração de nome pendente para este membro
  select ar.id, ar.expires_at into v_prev_request_id, v_prev_request_expires
  from app_private.access_requests ar
  where ar.church_id = p_church_id and ar.member_id = p_member_id and ar.status = 'pending'
  for update;

  if v_prev_request_id is not null then
    v_now := clock_timestamp();
    if v_now < v_prev_request_expires then
      update app_private.access_requests
      set status = 'cancelled',
          decided_at = v_now,
          decided_by_user_id = v_user_id
      where id = v_prev_request_id;

      v_prev_req_cancelled := true;

      insert into app_private.audit_entries (
        church_id, action, actor_user_id, actor_source, maintenance_operator,
        target_type, target_id, details, occurred_at
      ) values (
        p_church_id, 'cancel_access_request', v_user_id, 'application', null,
        'access_requests', v_prev_request_id,
        jsonb_build_object('reason', 'cancelled_due_to_invitation_reissue', 'member_id', p_member_id),
        v_now
      );
    else
      update app_private.access_requests
      set status = 'expired',
          decided_at = v_now,
          decided_by_user_id = null
      where id = v_prev_request_id;

      insert into app_private.audit_entries (
        church_id, action, actor_user_id, actor_source, maintenance_operator,
        target_type, target_id, details, occurred_at
      ) values (
        p_church_id, 'expire_access_request', v_user_id, 'application', null,
        'access_requests', v_prev_request_id,
        jsonb_build_object('reason', 'expired_without_decision', 'member_id', p_member_id),
        v_now
      );
    end if;
  end if;

  -- Geração CSPRNG estrita de 32 bytes (256 bits) sem fallbacks fracos
  select n.nspname into v_crypto_ns
  from pg_catalog.pg_proc p
  join pg_catalog.pg_namespace n on n.oid = p.pronamespace
  left join pg_catalog.pg_depend d on d.classid = 'pg_proc'::regclass and d.objid = p.oid and d.deptype = 'e'
  left join pg_catalog.pg_extension ext on ext.oid = d.refobjid
  where p.proname = 'gen_random_bytes'
    and n.nspname in ('extensions', 'public', 'pg_catalog')
    and p.pronargs = 1
    and p.proargtypes[0] = 'integer'::regtype
    and p.prorettype = 'bytea'::regtype
    and (n.nspname = 'pg_catalog' or ext.extname = 'pgcrypto')
  order by case when n.nspname = 'extensions' then 1 when n.nspname = 'public' then 2 else 3 end
  limit 1;

  if v_crypto_ns is null then
    raise exception 'Função gen_random_bytes(integer) não disponível no ambiente.' using errcode = '0A000';
  end if;

  execute format('select %I.gen_random_bytes(32)', v_crypto_ns) into v_raw_bytes;

  if v_raw_bytes is null or octet_length(v_raw_bytes) <> 32 then
    raise exception 'Falha na geração de entropia criptográfica.' using errcode = 'XX000';
  end if;

  v_raw_token := pg_catalog.rtrim(
    pg_catalog.replace(
      pg_catalog.replace(
        pg_catalog.replace(
          pg_catalog.encode(v_raw_bytes, 'base64'),
          '+', '-'
        ),
        '/', '_'
      ),
      E'\n', ''
    ),
    '='
  );

  v_token_digest := pg_catalog.sha256(pg_catalog.convert_to(v_raw_token, 'UTF8'));

  -- Captura do relógio no instante exato pós-bloqueios para cumprimento da restrição física de 72h
  v_now := clock_timestamp();
  v_expires_at := v_now + interval '72 hours';
  v_new_invitation_id := gen_random_uuid();

  insert into app_private.access_invitations (
    id, church_id, member_id, recipient_email, token_digest,
    issued_by_user_id, issued_at, expires_at
  ) values (
    v_new_invitation_id, p_church_id, p_member_id, v_clean_email, v_token_digest,
    v_user_id, v_now, v_expires_at
  );

  insert into app_private.audit_entries (
    church_id, action, actor_user_id, actor_source, maintenance_operator,
    target_type, target_id, details, occurred_at
  ) values (
    p_church_id, 'issue_access_invitation', v_user_id, 'application', null,
    'access_invitations', v_new_invitation_id,
    jsonb_build_object(
      'member_id', p_member_id,
      'expires_at', v_expires_at,
      'reissue', (v_prev_inv_revoked or v_prev_req_cancelled)
    ),
    v_now
  );

  v_result_payload := jsonb_build_object(
    'invitation_id', v_new_invitation_id,
    'church_id', p_church_id,
    'member_id', p_member_id,
    'recipient_email', v_clean_email,
    'expires_at', v_expires_at,
    'issued_at', v_now,
    'previous_invitation_revoked', v_prev_inv_revoked,
    'previous_request_cancelled', v_prev_req_cancelled,
    'link_unrecoverable', true
  );

  insert into app_private.command_receipts (
    church_id, user_id, command_id, action, params_hash,
    result_member_id, result_entity_id, result_payload, created_at
  ) values (
    p_church_id, v_user_id, p_command_id, 'issue_invitation', v_params_hash,
    p_member_id, v_new_invitation_id, v_result_payload, v_now
  );

  return query
  select
    v_new_invitation_id,
    p_church_id,
    p_member_id,
    v_clean_email,
    v_raw_token,
    v_expires_at,
    v_now,
    v_prev_inv_revoked,
    v_prev_req_cancelled;
end;
$function$;

create or replace function public.redeem_invitation_confirm_name(
  p_command_id uuid,
  p_raw_token text,
  p_expected_display_name text
)
returns table (
  church_id uuid,
  church_name text,
  member_id uuid,
  display_name text,
  access_granted boolean,
  onboarding_completed_at timestamptz
)
language plpgsql
security definer
set search_path = ''
set statement_timeout = '5s'
as $function$
declare
  v_user_id uuid;
  v_user_email text;
  v_clean_expected_name text;
  v_token_digest bytea;
  v_params_json jsonb;
  v_params_hash bytea;
  v_existing_action text;
  v_existing_hash bytea;
  v_existing_payload jsonb;
  v_invitation_id uuid;
  v_church_id uuid;
  v_church_name text;
  v_member_id uuid;
  v_recipient_email text;
  v_expires_at timestamptz;
  v_issuer_id uuid;
  v_redeemed_at timestamptz;
  v_revoked_at timestamptz;
  v_locked_church_id uuid;
  v_locked_member_id uuid;
  v_current_display_name text;
  v_locked_inv_id uuid;
  v_locked_expires_at timestamptz;
  v_now timestamptz;
  v_new_access_id uuid;
  v_result_payload jsonb;
begin
  -- 016: decisões após espera exigem snapshots novos por instrução.
  if current_setting('transaction_isolation') <> 'read committed' then
    raise exception 'Esta operação exige READ COMMITTED.' using errcode = '42501';
  end if;
  v_user_id := (select auth.uid());
  if v_user_id is null then
    raise exception 'Não autenticado.' using errcode = '28000';
  end if;

  if p_command_id is null or p_raw_token is null or p_expected_display_name is null then
    raise exception 'Parâmetros obrigatórios incompletos.' using errcode = '22004';
  end if;

  if char_length(p_raw_token) not between 43 and 44 or p_raw_token !~ '^[A-Za-z0-9_-]+$' then
    raise exception 'Token de convite em formato inválido.' using errcode = '23514';
  end if;

  v_clean_expected_name := pg_catalog.btrim(pg_catalog.normalize(p_expected_display_name, 'NFC'));
  v_token_digest := pg_catalog.sha256(pg_catalog.convert_to(p_raw_token, 'UTF8'));

  v_params_json := jsonb_build_object(
    'v', 2,
    'action', 'redeem_confirm_name',
    'token_digest', pg_catalog.encode(v_token_digest, 'hex'),
    'expected_display_name', v_clean_expected_name
  );
  v_params_hash := pg_catalog.sha256(pg_catalog.convert_to(v_params_json::text, 'UTF8'));

  -- Serialização transacional do comando por (auth.uid(), command_id) antes de bloqueios de domínio
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtext(v_user_id::text), pg_catalog.hashtext(p_command_id::text));

  -- Reconsulta de recibo existente
  select cr.action, cr.params_hash, cr.result_payload
  into v_existing_action, v_existing_hash, v_existing_payload
  from app_private.command_receipts cr
  where cr.user_id = v_user_id and cr.command_id = p_command_id;

  if v_existing_hash is not null then
    if v_existing_action <> 'redeem_confirm_name' or v_existing_hash <> v_params_hash then
      raise exception 'Comando já executado com parâmetros diferentes.' using errcode = '23505';
    end if;

    -- Revalidação estrita da conta atual antes da entrega do replay
    if not exists (
      select 1 from auth.users u
      where u.id = v_user_id
        and u.email_confirmed_at is not null
        and u.deleted_at is null
        and not coalesce(u.is_anonymous, false)
        and (u.banned_until is null or u.banned_until <= clock_timestamp())
    ) then
      raise exception 'Conta inelegível ou e-mail não confirmado.' using errcode = '42501';
    end if;

    return query
    select
      (v_existing_payload->>'church_id')::uuid,
      (v_existing_payload->>'church_name')::text,
      (v_existing_payload->>'member_id')::uuid,
      (v_existing_payload->>'display_name')::text,
      coalesce((v_existing_payload->>'access_granted')::boolean, true),
      (v_existing_payload->>'onboarding_completed_at')::timestamptz;
    return;
  end if;

  -- Localização prévia do convite pelo digest para ordenação canônica de bloqueios
  select ai.id, ai.church_id, ai.member_id, ai.recipient_email, ai.expires_at,
         ai.issued_by_user_id, ai.redeemed_at, ai.revoked_at
  into v_invitation_id, v_church_id, v_member_id, v_recipient_email, v_expires_at,
       v_issuer_id, v_redeemed_at, v_revoked_at
  from app_private.access_invitations ai
  where ai.token_digest = v_token_digest;

  if v_invitation_id is null or v_revoked_at is not null or v_redeemed_at is not null
     or clock_timestamp() >= v_expires_at then
    raise exception 'Convite inválido, revogado ou expirado.' using errcode = 'P0002';
  end if;

  -- 016: antes de qualquer lock de linha, inclusive do operador.
  perform pg_catalog.pg_advisory_xact_lock(hashtext('church_admin_continuity'), hashtext(v_church_id::text));

  -- 028 (#85): travas por e-mail e por user_id da conta, após a continuidade e antes das linhas de domínio.
  -- Linha da conta bloqueada (FOR SHARE) antes da validação do e-mail: o e-mail não muda até o fim da transação.
  perform 1 from auth.users u where u.id = v_user_id for share;
  if coalesce(pg_catalog.btrim((select u.email from auth.users u where u.id = v_user_id)), '') = '' then
    raise exception 'Conta sem e-mail válido.' using errcode = '42501';
  end if;
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('escala_elegibilidade_email:' || ((select pg_catalog.lower(pg_catalog.btrim(u.email)) from auth.users u where u.id = v_user_id for share)), 0));
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('escala_elegibilidade_usuario:' || v_user_id::text, 0));

  -- Bloqueios de domínio na ordem canônica:
  -- 1) Igreja SHARE
  select c.id, c.name into v_locked_church_id, v_church_name
  from app_private.churches c
  where c.id = v_church_id and c.status = 'active'
  for share;

  if v_locked_church_id is null then
    raise exception 'Igreja inativa ou não encontrada.' using errcode = 'P0002';
  end if;

  -- 2) Membro Alvo UPDATE
  select m.id, m.display_name into v_locked_member_id, v_current_display_name
  from app_private.members m
  where m.church_id = v_church_id and m.id = v_member_id and m.status = 'active'
  for update;

  if v_locked_member_id is null then
    raise exception 'Membro inativo ou não encontrado.' using errcode = 'P0002';
  end if;

  -- 3) Convite UPDATE
  select ai.id, ai.expires_at, ai.recipient_email into v_locked_inv_id, v_locked_expires_at, v_recipient_email
  from app_private.access_invitations ai
  where ai.id = v_invitation_id and ai.redeemed_at is null and ai.revoked_at is null
  for update;

  if v_locked_inv_id is null then
    raise exception 'Convite não está mais aberto.' using errcode = 'P0002';
  end if;

  -- Revalidações estritas no instante pós-bloqueio no relógio atual
  v_now := clock_timestamp();
  if v_now >= v_locked_expires_at then
    raise exception 'Convite expirado.' using errcode = 'P0004';
  end if;

  -- Releitura da conta Auth no instante final pós-locks
  select u.email into v_user_email
  from auth.users u
  where u.id = v_user_id
    and u.email_confirmed_at is not null
    and u.deleted_at is null
    and not coalesce(u.is_anonymous, false)
    and (u.banned_until is null or u.banned_until <= v_now);

  if v_user_email is null then
    raise exception 'Conta inelegível ou e-mail não confirmado.' using errcode = '42501';
  end if;

  if pg_catalog.lower(pg_catalog.btrim(v_user_email)) <> pg_catalog.lower(pg_catalog.btrim(v_recipient_email)) then
    raise exception 'Convite não associado a esta conta.' using errcode = '42501';
  end if;

  if exists (
    select 1 from app_private.church_access ca
    where ca.church_id = v_church_id and ca.user_id = v_user_id and ca.status = 'active'
  ) then
    raise exception 'Usuário já possui acesso ativo nesta igreja.' using errcode = '23505';
  end if;

  if exists (
    select 1 from app_private.church_access ca
    where ca.church_id = v_church_id and ca.member_id = v_member_id and ca.status = 'active'
  ) then
    raise exception 'Membro já vinculado a outro acesso ativo.' using errcode = '23505';
  end if;

  -- Proibição de bypass de revogação
  if exists (
    select 1 from app_private.church_access ca
    where ca.church_id = v_church_id and (ca.user_id = v_user_id or ca.member_id = v_member_id)
      and ca.status = 'revoked'
  ) then
    raise exception 'Vínculo anterior revogado detectado. Resgate não pode reativar acesso revogado.' using errcode = '42501';
  end if;

  if v_current_display_name <> v_clean_expected_name then
    raise exception 'Nome do membro foi alterado antes da confirmação.' using errcode = 'P0005';
  end if;

  -- Consumo atômico do convite
  update app_private.access_invitations
  set redeemed_at = v_now,
      redeemed_by_user_id = v_user_id
  where id = v_invitation_id;

  v_new_access_id := gen_random_uuid();

  insert into app_private.church_access (
    id, church_id, user_id, member_id, status, is_admin,
    onboarding_completed_at, granted_by_user_id, granted_at, created_at, updated_at
  ) values (
    v_new_access_id, v_church_id, v_user_id, v_member_id, 'active', false,
    v_now, v_issuer_id, v_now, v_now, v_now
  );

  insert into app_private.audit_entries (
    church_id, action, actor_user_id, actor_source, maintenance_operator,
    target_type, target_id, details, occurred_at
  ) values (
    v_church_id, 'redeem_invitation_confirm_name', v_user_id, 'application', null,
    'church_access', v_new_access_id,
    jsonb_build_object('invitation_id', v_invitation_id, 'member_id', v_member_id),
    v_now
  );

  v_result_payload := jsonb_build_object(
    'church_id', v_church_id,
    'church_name', v_church_name,
    'member_id', v_member_id,
    'display_name', v_current_display_name,
    'access_granted', true,
    'onboarding_completed_at', v_now
  );

  insert into app_private.command_receipts (
    church_id, user_id, command_id, action, params_hash,
    result_member_id, result_entity_id, result_payload, created_at
  ) values (
    v_church_id, v_user_id, p_command_id, 'redeem_confirm_name', v_params_hash,
    v_member_id, v_new_access_id, v_result_payload, v_now
  );

  return query
  select v_church_id, v_church_name, v_member_id, v_current_display_name, true, v_now;
end;
$function$;

create or replace function public.redeem_invitation_propose_name(
  p_command_id uuid,
  p_raw_token text,
  p_proposed_display_name text
)
returns table (
  request_id uuid,
  church_id uuid,
  member_id uuid,
  original_display_name text,
  proposed_display_name text,
  status text,
  expires_at timestamptz,
  submitted_at timestamptz
)
language plpgsql
security definer
set search_path = ''
set statement_timeout = '5s'
as $function$
declare
  v_user_id uuid;
  v_user_email text;
  v_clean_proposed_name text;
  v_token_digest bytea;
  v_params_json jsonb;
  v_params_hash bytea;
  v_existing_action text;
  v_existing_hash bytea;
  v_existing_payload jsonb;
  v_invitation_id uuid;
  v_church_id uuid;
  v_member_id uuid;
  v_recipient_email text;
  v_expires_at timestamptz;
  v_redeemed_at timestamptz;
  v_revoked_at timestamptz;
  v_locked_church_id uuid;
  v_locked_member_id uuid;
  v_current_display_name text;
  v_locked_inv_id uuid;
  v_locked_expires_at timestamptz;
  v_now timestamptz;
  v_new_request_id uuid;
  v_result_payload jsonb;
begin
  -- 016: decisões após espera exigem snapshots novos por instrução.
  if current_setting('transaction_isolation') <> 'read committed' then
    raise exception 'Esta operação exige READ COMMITTED.' using errcode = '42501';
  end if;
  v_user_id := (select auth.uid());
  if v_user_id is null then
    raise exception 'Não autenticado.' using errcode = '28000';
  end if;

  if p_command_id is null or p_raw_token is null or p_proposed_display_name is null then
    raise exception 'Parâmetros obrigatórios incompletos.' using errcode = '22004';
  end if;

  if char_length(p_raw_token) not between 43 and 44 or p_raw_token !~ '^[A-Za-z0-9_-]+$' then
    raise exception 'Token de convite em formato inválido.' using errcode = '23514';
  end if;

  v_clean_proposed_name := pg_catalog.btrim(pg_catalog.normalize(p_proposed_display_name, 'NFC'));
  if char_length(v_clean_proposed_name) < 1 or char_length(v_clean_proposed_name) > 120 then
    raise exception 'Nome proposto deve ter entre 1 e 120 caracteres.' using errcode = '23514';
  end if;

  v_token_digest := pg_catalog.sha256(pg_catalog.convert_to(p_raw_token, 'UTF8'));

  v_params_json := jsonb_build_object(
    'v', 2,
    'action', 'redeem_propose_name',
    'token_digest', pg_catalog.encode(v_token_digest, 'hex'),
    'proposed_display_name', v_clean_proposed_name
  );
  v_params_hash := pg_catalog.sha256(pg_catalog.convert_to(v_params_json::text, 'UTF8'));

  -- Serialização transacional do comando por (auth.uid(), command_id) antes de bloqueios de domínio
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtext(v_user_id::text), pg_catalog.hashtext(p_command_id::text));

  -- Reconsulta de recibo existente
  select cr.action, cr.params_hash, cr.result_payload
  into v_existing_action, v_existing_hash, v_existing_payload
  from app_private.command_receipts cr
  where cr.user_id = v_user_id and cr.command_id = p_command_id;

  if v_existing_hash is not null then
    if v_existing_action <> 'redeem_propose_name' or v_existing_hash <> v_params_hash then
      raise exception 'Comando já executado com parâmetros diferentes.' using errcode = '23505';
    end if;

    -- Revalidação estrita da conta atual antes da entrega do replay
    if not exists (
      select 1 from auth.users u
      where u.id = v_user_id
        and u.email_confirmed_at is not null
        and u.deleted_at is null
        and not coalesce(u.is_anonymous, false)
        and (u.banned_until is null or u.banned_until <= clock_timestamp())
    ) then
      raise exception 'Conta inelegível ou e-mail não confirmado.' using errcode = '42501';
    end if;

    return query
    select
      (v_existing_payload->>'request_id')::uuid,
      (v_existing_payload->>'church_id')::uuid,
      (v_existing_payload->>'member_id')::uuid,
      (v_existing_payload->>'original_display_name')::text,
      (v_existing_payload->>'proposed_display_name')::text,
      (v_existing_payload->>'status')::text,
      (v_existing_payload->>'expires_at')::timestamptz,
      (v_existing_payload->>'submitted_at')::timestamptz;
    return;
  end if;

  -- Localização prévia do convite pelo digest
  select ai.id, ai.church_id, ai.member_id, ai.recipient_email, ai.expires_at,
         ai.redeemed_at, ai.revoked_at
  into v_invitation_id, v_church_id, v_member_id, v_recipient_email, v_expires_at,
       v_redeemed_at, v_revoked_at
  from app_private.access_invitations ai
  where ai.token_digest = v_token_digest;

  if v_invitation_id is null or v_revoked_at is not null or v_redeemed_at is not null
     or clock_timestamp() >= v_expires_at then
    raise exception 'Convite inválido, revogado ou expirado.' using errcode = 'P0002';
  end if;

  -- 016: antes de qualquer lock de linha, inclusive do operador.
  perform pg_catalog.pg_advisory_xact_lock(hashtext('church_admin_continuity'), hashtext(v_church_id::text));

  -- 028 (#85): travas por e-mail e por user_id da conta, após a continuidade e antes das linhas de domínio.
  -- Linha da conta bloqueada (FOR SHARE) antes da validação do e-mail: o e-mail não muda até o fim da transação.
  perform 1 from auth.users u where u.id = v_user_id for share;
  if coalesce(pg_catalog.btrim((select u.email from auth.users u where u.id = v_user_id)), '') = '' then
    raise exception 'Conta sem e-mail válido.' using errcode = '42501';
  end if;
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('escala_elegibilidade_email:' || ((select pg_catalog.lower(pg_catalog.btrim(u.email)) from auth.users u where u.id = v_user_id for share)), 0));
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('escala_elegibilidade_usuario:' || v_user_id::text, 0));

  -- Bloqueios de domínio na ordem canônica:
  -- 1) Igreja SHARE
  select c.id into v_locked_church_id
  from app_private.churches c
  where c.id = v_church_id and c.status = 'active'
  for share;

  if v_locked_church_id is null then
    raise exception 'Igreja inativa ou não encontrada.' using errcode = 'P0002';
  end if;

  -- 2) Membro Alvo UPDATE
  select m.id, m.display_name into v_locked_member_id, v_current_display_name
  from app_private.members m
  where m.church_id = v_church_id and m.id = v_member_id and m.status = 'active'
  for update;

  if v_locked_member_id is null then
    raise exception 'Membro inativo ou não encontrado.' using errcode = 'P0002';
  end if;

  -- 3) Convite UPDATE
  select ai.id, ai.expires_at, ai.recipient_email into v_locked_inv_id, v_locked_expires_at, v_recipient_email
  from app_private.access_invitations ai
  where ai.id = v_invitation_id and ai.redeemed_at is null and ai.revoked_at is null
  for update;

  if v_locked_inv_id is null then
    raise exception 'Convite não está mais aberto.' using errcode = 'P0002';
  end if;

  -- Revalidações estritas no instante pós-bloqueio no relógio atual
  v_now := clock_timestamp();
  if v_now >= v_locked_expires_at then
    raise exception 'Convite expirado.' using errcode = 'P0004';
  end if;

  -- Releitura da conta Auth no instante final pós-locks
  select u.email into v_user_email
  from auth.users u
  where u.id = v_user_id
    and u.email_confirmed_at is not null
    and u.deleted_at is null
    and not coalesce(u.is_anonymous, false)
    and (u.banned_until is null or u.banned_until <= v_now);

  if v_user_email is null then
    raise exception 'Conta inelegível ou e-mail não confirmado.' using errcode = '42501';
  end if;

  if pg_catalog.lower(pg_catalog.btrim(v_user_email)) <> pg_catalog.lower(pg_catalog.btrim(v_recipient_email)) then
    raise exception 'Convite não associado a esta conta.' using errcode = '42501';
  end if;

  if exists (
    select 1 from app_private.church_access ca
    where ca.church_id = v_church_id and ca.user_id = v_user_id and ca.status = 'active'
  ) then
    raise exception 'Usuário já possui acesso ativo nesta igreja.' using errcode = '23505';
  end if;

  if exists (
    select 1 from app_private.church_access ca
    where ca.church_id = v_church_id and ca.member_id = v_member_id and ca.status = 'active'
  ) then
    raise exception 'Membro já vinculado a outro acesso ativo.' using errcode = '23505';
  end if;

  -- Proibição de bypass de revogação
  if exists (
    select 1 from app_private.church_access ca
    where ca.church_id = v_church_id and (ca.user_id = v_user_id or ca.member_id = v_member_id)
      and ca.status = 'revoked'
  ) then
    raise exception 'Vínculo anterior revogado detectado. Proposta de acesso não permitida.' using errcode = '42501';
  end if;

  if v_clean_proposed_name = v_current_display_name then
    raise exception 'Nome proposto deve ser diferente do nome atualmente cadastrado.' using errcode = '23514';
  end if;

  -- Consumo do convite primeiro (para satisfazer a FK requests_consumed_invitation_fk)
  update app_private.access_invitations
  set redeemed_at = v_now,
      redeemed_by_user_id = v_user_id
  where id = v_invitation_id;

  v_new_request_id := gen_random_uuid();

  insert into app_private.access_requests (
    id, church_id, member_id, invitation_id, requester_user_id,
    original_display_name, proposed_display_name, submitted_at, expires_at,
    status, created_at, updated_at
  ) values (
    v_new_request_id, v_church_id, v_member_id, v_invitation_id, v_user_id,
    v_current_display_name, v_clean_proposed_name, v_now, v_locked_expires_at,
    'pending', v_now, v_now
  );

  insert into app_private.audit_entries (
    church_id, action, actor_user_id, actor_source, maintenance_operator,
    target_type, target_id, details, occurred_at
  ) values (
    v_church_id, 'redeem_invitation_propose_name', v_user_id, 'application', null,
    'access_requests', v_new_request_id,
    jsonb_build_object('invitation_id', v_invitation_id, 'member_id', v_member_id),
    v_now
  );

  v_result_payload := jsonb_build_object(
    'request_id', v_new_request_id,
    'church_id', v_church_id,
    'member_id', v_member_id,
    'original_display_name', v_current_display_name,
    'proposed_display_name', v_clean_proposed_name,
    'status', 'pending',
    'expires_at', v_locked_expires_at,
    'submitted_at', v_now
  );

  insert into app_private.command_receipts (
    church_id, user_id, command_id, action, params_hash,
    result_member_id, result_entity_id, result_payload, created_at
  ) values (
    v_church_id, v_user_id, p_command_id, 'redeem_propose_name', v_params_hash,
    v_member_id, v_new_request_id, v_result_payload, v_now
  );

  return query
  select v_new_request_id, v_church_id, v_member_id, v_current_display_name, v_clean_proposed_name,
         'pending'::text, v_locked_expires_at, v_now;
end;
$function$;

create or replace function public.decide_access_request(
  p_command_id uuid,
  p_church_id uuid,
  p_request_id uuid,
  p_decision text
)
returns table (
  request_id uuid,
  member_id uuid,
  final_display_name text,
  decision text,
  access_granted boolean,
  decided_at timestamptz,
  error_code text
)
language plpgsql
security definer
set search_path = ''
set statement_timeout = '5s'
as $function$
declare
  v_user_id uuid;
  v_params_json jsonb;
  v_params_hash bytea;
  v_existing_action text;
  v_existing_hash bytea;
  v_existing_payload jsonb;
  v_church_id uuid;
  v_access_id uuid;
  v_target_member_id uuid;
  v_current_display_name text;
  v_req_id uuid;
  v_original_name text;
  v_proposed_name text;
  v_requester_user_id uuid;
  v_req_expires_at timestamptz;
  v_req_status text;
  v_invitation_id uuid;
  v_inv_id uuid;
  v_inv_recipient_email text;
  v_inv_redeemed_at timestamptz;
  v_inv_redeemed_by uuid;
  v_inv_revoked_at timestamptz;
  v_requester_email text;
  v_now timestamptz;
  v_new_access_id uuid;
  v_result_payload jsonb;
begin
  -- 016: decisões após espera exigem snapshots novos por instrução.
  if current_setting('transaction_isolation') <> 'read committed' then
    raise exception 'Esta operação exige READ COMMITTED.' using errcode = '42501';
  end if;
  v_user_id := (select auth.uid());
  if v_user_id is null then
    raise exception 'Não autenticado.' using errcode = '28000';
  end if;

  if p_command_id is null or p_church_id is null or p_request_id is null or p_decision is null then
    raise exception 'Parâmetros obrigatórios incompletos.' using errcode = '22004';
  end if;

  if p_decision not in ('approve', 'reject') then
    raise exception 'Decisão deve ser approve ou reject.' using errcode = '23514';
  end if;

  v_params_json := jsonb_build_object(
    'v', 2,
    'action', 'decide_access_request',
    'church_id', p_church_id,
    'request_id', p_request_id,
    'decision', p_decision
  );
  v_params_hash := pg_catalog.sha256(pg_catalog.convert_to(v_params_json::text, 'UTF8'));

  -- Serialização transacional do comando por (auth.uid(), command_id) antes de bloqueios de domínio
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtext(v_user_id::text), pg_catalog.hashtext(p_command_id::text));

  -- 028 (#85, item 5): pré-checagem de autoridade (precedência da 016 preservada).
  -- Pré-checagem de autoridade por leitura simples, ANTES da trava compartilhada (sem trava).
  -- Preserva a precedência da 016: sem recibo deste comando, o impedimento de existência/estado (P0002) vem antes de 42501.
  -- Com recibo, a colisão e o replay decidem, como na 016.
  if not exists (select 1 from app_private.command_receipts cr where cr.user_id = v_user_id and cr.command_id = p_command_id) then
    if not exists (select 1 from app_private.access_requests ar where ar.id = p_request_id and ar.church_id = p_church_id) then
      raise exception 'Solicitação não encontrada nesta igreja.' using errcode = 'P0002';
    end if;
    if not exists (select 1 from app_private.churches c where c.id = p_church_id and c.status = 'active') then
      raise exception 'Igreja não encontrada ou inativa.' using errcode = 'P0002';
    end if;
    if not exists (
      select 1
      from app_private.church_access ca
      join auth.users u on u.id = ca.user_id
      join app_private.members m on m.church_id = ca.church_id and m.id = ca.member_id
      where ca.church_id = p_church_id
        and ca.user_id = v_user_id
        and ca.is_admin = true
        and ca.status = 'active'
        and ca.onboarding_completed_at is not null
        and m.status = 'active'
        and u.email_confirmed_at is not null
        and u.deleted_at is null
        and not coalesce(u.is_anonymous, false)
        and (u.banned_until is null or u.banned_until <= clock_timestamp())
    ) then
      raise exception 'Acesso administrativo não autorizado nesta igreja.' using errcode = '42501';
    end if;
  end if;

  -- 016: antes de qualquer lock de linha, inclusive do operador.
  perform pg_catalog.pg_advisory_xact_lock(hashtext('church_admin_continuity'), hashtext(p_church_id::text));

  -- 028 (#85): travas por e-mail do convite original e por user_id do solicitante, após a continuidade e antes das linhas de domínio.
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('escala_elegibilidade_email:' || ((select pg_catalog.lower(pg_catalog.btrim(ai.recipient_email)) from app_private.access_requests ar join app_private.access_invitations ai on ai.id = ar.invitation_id where ar.id = p_request_id and ar.church_id = p_church_id)), 0));
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('escala_elegibilidade_usuario:' || ((select ar.requester_user_id::text from app_private.access_requests ar where ar.id = p_request_id and ar.church_id = p_church_id)), 0));


  -- Reconsulta de recibo existente
  select cr.action, cr.params_hash, cr.result_payload
  into v_existing_action, v_existing_hash, v_existing_payload
  from app_private.command_receipts cr
  where cr.user_id = v_user_id and cr.command_id = p_command_id;

  if v_existing_hash is not null then
    if v_existing_action <> 'decide_access_request' or v_existing_hash <> v_params_hash then
      raise exception 'Comando já executado com parâmetros diferentes.' using errcode = '23505';
    end if;

    -- Revalida autorização administrativa atual antes da entrega do replay
    if not exists (
      select 1
      from app_private.church_access ca
      join auth.users u on u.id = ca.user_id
      join app_private.churches c on c.id = ca.church_id
      join app_private.members m on m.church_id = ca.church_id and m.id = ca.member_id
      where ca.church_id = p_church_id
        and ca.user_id = v_user_id
        and ca.is_admin = true
        and ca.status = 'active'
        and ca.onboarding_completed_at is not null
        and c.status = 'active'
        and m.status = 'active'
        and u.email_confirmed_at is not null
        and u.deleted_at is null
        and not coalesce(u.is_anonymous, false)
        and (u.banned_until is null or u.banned_until <= clock_timestamp())
    ) then
      raise exception 'Acesso administrativo não autorizado nesta igreja.' using errcode = '42501';
    end if;

    return query
    select
      (v_existing_payload->>'request_id')::uuid,
      (v_existing_payload->>'member_id')::uuid,
      (v_existing_payload->>'final_display_name')::text,
      (v_existing_payload->>'decision')::text,
      coalesce((v_existing_payload->>'access_granted')::boolean, false),
      (v_existing_payload->>'decided_at')::timestamptz,
      (v_existing_payload->>'error_code')::text;
    return;
  end if;

  -- Localização prévia da solicitação para identificar member_id e invitation_id
  select ar.member_id, ar.invitation_id
  into v_target_member_id, v_invitation_id
  from app_private.access_requests ar
  where ar.id = p_request_id and ar.church_id = p_church_id;

  if v_target_member_id is null or v_invitation_id is null then
    raise exception 'Solicitação não encontrada nesta igreja.' using errcode = 'P0002';
  end if;

  -- Bloqueios de domínio na ordem canônica estrita:
  -- 1) Igreja SHARE
  select c.id into v_church_id
  from app_private.churches c
  where c.id = p_church_id and c.status = 'active'
  for share;

  if v_church_id is null then
    raise exception 'Igreja não encontrada ou inativa.' using errcode = 'P0002';
  end if;

  -- 2) Operador SHARE
  select ca.id into v_access_id
  from app_private.church_access ca
  join auth.users u on u.id = ca.user_id
  join app_private.members m on m.church_id = ca.church_id and m.id = ca.member_id
  where ca.church_id = p_church_id
    and ca.user_id = v_user_id
    and ca.is_admin = true
    and ca.status = 'active'
    and ca.onboarding_completed_at is not null
    and m.status = 'active'
    and u.email_confirmed_at is not null
    and u.deleted_at is null
    and not coalesce(u.is_anonymous, false)
    and (u.banned_until is null or u.banned_until <= clock_timestamp())
  for share;

  if v_access_id is null then
    raise exception 'Acesso administrativo não autorizado nesta igreja.' using errcode = '42501';
  end if;

  -- 3) Membro Alvo UPDATE
  select m.id, m.display_name into v_target_member_id, v_current_display_name
  from app_private.members m
  where m.church_id = p_church_id and m.id = v_target_member_id and m.status = 'active'
  for update;

  if v_target_member_id is null then
    raise exception 'Membro inativo ou não encontrado.' using errcode = 'P0002';
  end if;

  -- 4) Convite Original Consumido UPDATE (adquirido e revalidado antes da solicitação)
  select ai.id, ai.recipient_email, ai.redeemed_at, ai.redeemed_by_user_id, ai.revoked_at
  into v_inv_id, v_inv_recipient_email, v_inv_redeemed_at, v_inv_redeemed_by, v_inv_revoked_at
  from app_private.access_invitations ai
  where ai.id = v_invitation_id and ai.church_id = p_church_id and ai.member_id = v_target_member_id
  for update;

  if v_inv_id is null then
    raise exception 'Convite original associado não encontrado.' using errcode = 'P0002';
  end if;

  -- 5) Solicitação UPDATE
  select ar.id, ar.original_display_name, ar.proposed_display_name, ar.requester_user_id,
         ar.expires_at, ar.status
  into v_req_id, v_original_name, v_proposed_name, v_requester_user_id,
       v_req_expires_at, v_req_status
  from app_private.access_requests ar
  where ar.id = p_request_id and ar.church_id = p_church_id
  for update;

  if v_req_status <> 'pending' then
    raise exception 'Solicitação já foi decidida anteriormente.' using errcode = '23505';
  end if;

  v_now := clock_timestamp();

  -- Validação de expiração no instante pós-bloqueio: retorno estruturado com finalização persistida
  if v_now >= v_req_expires_at then
    update app_private.access_requests
    set status = 'expired',
        decided_at = v_now,
        decided_by_user_id = null
    where id = p_request_id;

    insert into app_private.audit_entries (
      church_id, action, actor_user_id, actor_source, maintenance_operator,
      target_type, target_id, details, occurred_at
    ) values (
      p_church_id, 'expire_access_request', v_user_id, 'application', null,
      'access_requests', p_request_id,
      jsonb_build_object('member_id', v_target_member_id, 'reason', 'expired_without_decision'),
      v_now
    );

    v_result_payload := jsonb_build_object(
      'request_id', p_request_id,
      'member_id', v_target_member_id,
      'final_display_name', v_current_display_name,
      'decision', 'expired',
      'access_granted', false,
      'decided_at', v_now,
      'error_code', 'REQUEST_EXPIRED'
    );

    insert into app_private.command_receipts (
      church_id, user_id, command_id, action, params_hash,
      result_member_id, result_entity_id, result_payload, created_at
    ) values (
      p_church_id, v_user_id, p_command_id, 'decide_access_request', v_params_hash,
      v_target_member_id, p_request_id, v_result_payload, v_now
    );

    return query
    select p_request_id, v_target_member_id, v_current_display_name, 'expired'::text, false, v_now, 'REQUEST_EXPIRED'::text;
    return;
  end if;

  -- Ramo APROVAÇÃO
  if p_decision = 'approve' then
    -- Revalida convite original: consumido pelo solicitante e não revogado
    if v_inv_redeemed_at is null or v_inv_redeemed_by <> v_requester_user_id or v_inv_revoked_at is not null then
      raise exception 'Convite original não está em estado consumido válido para aprovação.' using errcode = 'P0002';
    end if;

    -- Comparação obrigatória do nome original: impede sobrescrita silenciosa em modificação concorrente
    if v_current_display_name <> v_original_name then
      raise exception 'Cadastro do membro foi modificado concorrentemente durante a análise da solicitação.' using errcode = 'P0005';
    end if;

    -- Revalida conta do solicitante no instante final pós-locks
    select u.email into v_requester_email
    from auth.users u
    where u.id = v_requester_user_id
      and u.email_confirmed_at is not null
      and u.deleted_at is null
      and not coalesce(u.is_anonymous, false)
      and (u.banned_until is null or u.banned_until <= v_now);

    if v_requester_email is null then
      raise exception 'Conta do solicitante inelegível ou e-mail não confirmado.' using errcode = '42501';
    end if;

    -- Correspondência estrita de e-mail atual do solicitante com recipient_email do convite original
    if pg_catalog.lower(pg_catalog.btrim(v_requester_email)) <> pg_catalog.lower(pg_catalog.btrim(v_inv_recipient_email)) then
      raise exception 'E-mail atual do solicitante não corresponde mais ao convite original.' using errcode = '42501';
    end if;

    -- Revalida ausência de vínculo ativo
    if exists (
      select 1 from app_private.church_access ca
      where ca.church_id = p_church_id and ca.user_id = v_requester_user_id and ca.status = 'active'
    ) then
      raise exception 'Solicitante já possui acesso ativo nesta igreja.' using errcode = '23505';
    end if;

    if exists (
      select 1 from app_private.church_access ca
      where ca.church_id = p_church_id and ca.member_id = v_target_member_id and ca.status = 'active'
    ) then
      raise exception 'Membro já vinculado a outro acesso ativo.' using errcode = '23505';
    end if;

    -- Proibição de bypass de revogação
    if exists (
      select 1 from app_private.church_access ca
      where ca.church_id = p_church_id
        and (ca.user_id = v_requester_user_id or ca.member_id = v_target_member_id)
        and ca.status = 'revoked'
    ) then
      raise exception 'Vínculo anterior revogado detectado. Aprovação não pode reativar acesso revogado.' using errcode = '42501';
    end if;

    -- Atualização do cadastro do membro com o nome proposto aprovado
    update app_private.members
    set display_name = v_proposed_name,
        updated_at = v_now
    where id = v_target_member_id;

    v_new_access_id := gen_random_uuid();

    insert into app_private.church_access (
      id, church_id, user_id, member_id, status, is_admin,
      onboarding_completed_at, granted_by_user_id, granted_at, created_at, updated_at
    ) values (
      v_new_access_id, p_church_id, v_requester_user_id, v_target_member_id, 'active', false,
      v_now, v_user_id, v_now, v_now, v_now
    );

    update app_private.access_requests
    set status = 'approved',
        decided_at = v_now,
        decided_by_user_id = v_user_id
    where id = p_request_id;

    insert into app_private.audit_entries (
      church_id, action, actor_user_id, actor_source, maintenance_operator,
      target_type, target_id, details, occurred_at
    ) values (
      p_church_id, 'approve_access_request', v_user_id, 'application', null,
      'access_requests', p_request_id,
      jsonb_build_object('member_id', v_target_member_id, 'access_id', v_new_access_id),
      v_now
    );

    v_result_payload := jsonb_build_object(
      'request_id', p_request_id,
      'member_id', v_target_member_id,
      'final_display_name', v_proposed_name,
      'decision', 'approved',
      'access_granted', true,
      'decided_at', v_now,
      'error_code', null
    );

    insert into app_private.command_receipts (
      church_id, user_id, command_id, action, params_hash,
      result_member_id, result_entity_id, result_payload, created_at
    ) values (
      p_church_id, v_user_id, p_command_id, 'decide_access_request', v_params_hash,
      v_target_member_id, p_request_id, v_result_payload, v_now
    );

    return query
    select p_request_id, v_target_member_id, v_proposed_name, 'approved'::text, true, v_now, null::text;
    return;
  end if;

  -- Ramo REJEIÇÃO
  -- A rejeição encerra definitivamente a tentativa sem alterar membro e sem conceder acesso
  update app_private.access_requests
  set status = 'rejected',
      decided_at = v_now,
      decided_by_user_id = v_user_id
  where id = p_request_id;

  insert into app_private.audit_entries (
    church_id, action, actor_user_id, actor_source, maintenance_operator,
    target_type, target_id, details, occurred_at
  ) values (
    p_church_id, 'reject_access_request', v_user_id, 'application', null,
    'access_requests', p_request_id,
    jsonb_build_object('member_id', v_target_member_id),
    v_now
  );

  v_result_payload := jsonb_build_object(
    'request_id', p_request_id,
    'member_id', v_target_member_id,
    'final_display_name', v_current_display_name,
    'decision', 'rejected',
    'access_granted', false,
    'decided_at', v_now,
    'error_code', null
  );

  insert into app_private.command_receipts (
    church_id, user_id, command_id, action, params_hash,
    result_member_id, result_entity_id, result_payload, created_at
  ) values (
    p_church_id, v_user_id, p_command_id, 'decide_access_request', v_params_hash,
    v_target_member_id, p_request_id, v_result_payload, v_now
  );

  return query
  select p_request_id, v_target_member_id, v_current_display_name, 'rejected'::text, false, v_now, null::text;
end;
$function$;


-- PÓS-CHECK: catálogo das seis definições novas
do $post$
declare
  v_e record;
  v_n integer;
  v_p record;
  v_acl text;
  v_cfg text[];
begin
  for v_e in select * from (values
    ('check_church_creation_eligibility','','TABLE(eligible boolean, reason text, active_admin_church_name text, active_admin_church_id uuid)','edab8f8f6c05a1cfad03a39afd47363b','v'),
    ('create_my_church','p_command_id uuid, p_name text, p_creator_name text, p_timezone text, p_address text DEFAULT NULL::text, p_google_maps_url text DEFAULT NULL::text, p_default_duration_policy text DEFAULT ''warn''::text','TABLE(church_id uuid, church_name text, member_id uuid, display_name text, timezone text, default_duration_policy text, is_admin boolean, already_existed boolean)','d049790db1702fe54358296115433ebb','v'),
    ('issue_church_invitation','p_command_id uuid, p_church_id uuid, p_member_id uuid, p_recipient_email text','TABLE(invitation_id uuid, church_id uuid, member_id uuid, recipient_email text, raw_token text, expires_at timestamp with time zone, issued_at timestamp with time zone, previous_invitation_revoked boolean, previous_request_cancelled boolean)','c3337d308f82b8b18eaa7cb0ef26ea70','v'),
    ('redeem_invitation_confirm_name','p_command_id uuid, p_raw_token text, p_expected_display_name text','TABLE(church_id uuid, church_name text, member_id uuid, display_name text, access_granted boolean, onboarding_completed_at timestamp with time zone)','3586b7b5a0349e13bd3c222ea4b45f23','v'),
    ('redeem_invitation_propose_name','p_command_id uuid, p_raw_token text, p_proposed_display_name text','TABLE(request_id uuid, church_id uuid, member_id uuid, original_display_name text, proposed_display_name text, status text, expires_at timestamp with time zone, submitted_at timestamp with time zone)','96eeb2e76cff97febf2f43ccbb474c65','v'),
    ('decide_access_request','p_command_id uuid, p_church_id uuid, p_request_id uuid, p_decision text','TABLE(request_id uuid, member_id uuid, final_display_name text, decision text, access_granted boolean, decided_at timestamp with time zone, error_code text)','b9e1b19e87cd28bfd561d352fb4df940','v')
  ) as t(proname, args, res, md5, vol) loop
    select count(*) into v_n from pg_proc p join pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'public' and p.proname = v_e.proname;
    if v_n <> 1 then
      raise exception 'Pós-check: % deve ter exatamente uma sobrecarga, encontrado %', v_e.proname, v_n;
    end if;
    select p.* into v_p from pg_proc p join pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'public' and p.proname = v_e.proname;
    if pg_get_function_arguments(v_p.oid) <> v_e.args
       or pg_get_function_result(v_p.oid) <> v_e.res then
      raise exception 'Pós-check: argumentos (com defaults) ou retorno divergentes em %', v_e.proname;
    end if;
    if pg_get_userbyid(v_p.proowner) <> 'postgres' or not v_p.prosecdef then
      raise exception 'Pós-check: owner ou SECURITY DEFINER divergente em %', v_e.proname;
    end if;
    if (select l.lanname from pg_language l where l.oid = v_p.prolang) is distinct from 'plpgsql'
       or v_p.proisstrict is distinct from false or v_p.proleakproof is distinct from false
       or v_p.proparallel is distinct from 'u' or v_p.prokind is distinct from 'f' then
      raise exception 'Pós-check: linguagem, strict, leakproof, paralelismo ou tipo divergentes em %', v_e.proname;
    end if;
    v_cfg := v_p.proconfig;
    if coalesce(cardinality(v_cfg), 0) <> 2
       or not coalesce('search_path=""' = any(v_cfg), false)
       or not coalesce('statement_timeout=5s' = any(v_cfg), false) then
      raise exception 'Pós-check: proconfig divergente em % (esperado exatamente search_path vazio e statement_timeout 5s)', v_e.proname;
    end if;
    select string_agg(pg_get_userbyid(a.grantee) || ':' || a.privilege_type || ':' || a.is_grantable::text || ':' || pg_get_userbyid(a.grantor), ' | ' order by pg_get_userbyid(a.grantee), a.privilege_type) into v_acl
      from aclexplode(v_p.proacl) a;
    if coalesce(v_acl, '') <> 'authenticated:EXECUTE:false:postgres | postgres:EXECUTE:false:postgres' then
      raise exception 'Pós-check: ACL divergente em % (grantee, privilégio, delegação ou grantor): %', v_e.proname, coalesce(v_acl, '(nula)');
    end if;
    if has_function_privilege('anon', v_p.oid, 'EXECUTE') or has_function_privilege('service_role', v_p.oid, 'EXECUTE')
       or not has_function_privilege('authenticated', v_p.oid, 'EXECUTE') then
      raise exception 'Pós-check: permissão efetiva de EXECUTE divergente em %', v_e.proname;
    end if;
    if md5(replace(v_p.prosrc, chr(13), '')) <> v_e.md5 or v_p.provolatile::text <> v_e.vol then
      raise exception 'Pós-check: corpo ou volatilidade divergente em %', v_e.proname;
    end if;
  end loop;
end
$post$;

commit;
