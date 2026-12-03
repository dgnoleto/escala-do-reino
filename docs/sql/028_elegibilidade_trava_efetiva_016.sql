-- Escala do Reino: issue #85 — trava de elegibilidade nas definições efetivas (016).
-- Reaplica as quatro RPCs efetivas da 016 (issue_church_invitation, redeem_invitation_confirm_name,
-- redeem_invitation_propose_name, decide_access_request) com a mesma assinatura, adicionando as travas
-- por e-mail normalizado e por user_id, tomadas após a continuidade administrativa e antes das linhas de domínio.
-- Ordem global: comando/cota -> continuidade (church_admin_continuity, quando houver) -> e-mail -> usuário -> linhas.
-- Preflight: só aplica se as quatro definições de partida forem exatamente as da 016 (md5 do corpo normalizado sem CR).
-- Reversão: reaplicar as definições da 016 (docs/sql/016_member_lifecycle_effective.sql). Não aplicar sem autorização expressa.
-- Diferenças conhecidas em relação à 011: a 016 não recebe a leitura prévia de autoridade (apenas contenção).
-- STATUS: rascunho não aplicado. Ensaio concorrente em banco descartável autorizado é obrigatório antes do piloto.
begin;
set local lock_timeout = '5s';
set local statement_timeout = '30s';

do $pre$
declare
  v_total integer;
  v_ok integer;
begin
  select count(*) into v_total
  from pg_proc p join pg_namespace n on n.oid = p.pronamespace
  where n.nspname = 'public'
    and p.proname in ('issue_church_invitation','redeem_invitation_confirm_name','redeem_invitation_propose_name','decide_access_request');
  select count(*) into v_ok
  from pg_proc p join pg_namespace n on n.oid = p.pronamespace
  where n.nspname = 'public'
    and (p.proname, md5(replace(p.prosrc, chr(13), ''))) in (
      ('issue_church_invitation', '3bcc6db61e5809ddc832e0a0ed6ff240'),
      ('redeem_invitation_confirm_name', 'ac3f49f6e05eaf2fc212f4792838cd18'),
      ('redeem_invitation_propose_name', 'a8fc4caa9c06dc8d6d010ce598d6d727'),
      ('decide_access_request', '51f41a3d6e20c3615db32cb05d958e21')
    );
  if v_total <> 4 or v_ok <> 4 then
    raise exception 'Preflight 028 recusado: definições de partida não correspondem à 016 (encontradas %, conferidas %).', v_total, v_ok;
  end if;
end
$pre$;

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

rollback; -- ensaio. Trocar por commit somente com autorização expressa para aplicação.
