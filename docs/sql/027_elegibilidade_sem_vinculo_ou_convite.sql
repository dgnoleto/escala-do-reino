-- Escala do Reino: issue #85. Opção "Criar minha igreja" restrita a contas sem vínculo ativo e sem convite pendente.
-- Decisão do responsável (02/12/2026): membro ativo e convidado não veem a opção; a regra também vale no servidor.
-- Evolui check_church_creation_eligibility (novos motivos 'active_member' e 'pending_invitation')
-- e a revalidação de nova criação em create_my_church (mesma regra, após o replay de recibo existente).
-- Assinaturas, retornos e grants mantidos; CREATE OR REPLACE preserva os privilégios de 009.
-- STATUS: rascunho não aplicado. Exige ensaio em banco descartável com PASS, revisão independente do Codex
-- (SECURITY DEFINER, seção 3 item 1 do AGENTS) e autorização expressa para aplicação no piloto.
-- Ensaio: manter o ROLLBACK final até decisão expressa de instalação.
begin;
set local lock_timeout = '5s';
set local statement_timeout = '30s';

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

rollback; -- ensaio. Trocar por commit somente com autorização expressa para instalação.
