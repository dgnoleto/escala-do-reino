-- ============================================================================
-- 031_update_church_member_admin.sql
-- Issue #147: Editar dados de membro somente para administrador (nome e e-mail)
-- Revisão corretiva pós-parecer do Codex (12/12/2026)
--
-- Ambiente alvo: teste (yshmtmjqwwsjrclhaqaf) — NÃO aplicar no piloto
-- (jvpctgqudvjealzileib) sem revisão independente obrigatória do Codex e
-- autorização expressa do responsável.
--
-- Regras consolidadas pelo responsável (12/12/2026):
--   1. Somente administrador ativo da igreja pode editar membro da própria igreja.
--      Igreja inexistente, inativa ou falta de permissão devolvem a mesma recusa
--      externa (42501), antes de qualquer acesso ao alvo.
--   2. Campos editáveis: nome (obrigatório, 1 a 120 caracteres NFC) e e-mail.
--   3. E-mail em branco/NULL significa explicitamente "sem alteração" (convite exige e-mail).
--   4. O e-mail só pode ser alterado enquanto o convite NÃO tiver sido resgatado
--      (access_invitations.redeemed_at IS NULL) E não houver vínculo de acesso
--      (church_access) nem registro em auth.users associado.
--   5. NUNCA altera auth.users (e-mail global). A troca de e-mail pré-resgate atua
--      exclusivamente em app_private.members.contact_email e nos convites pendentes
--      (app_private.access_invitations.recipient_email).
--   6. Após o resgate (ou se já existir registro em auth.users/church_access), o
--      e-mail fica travado (P0026). A alternativa administrativa é inativar o membro
--      e cadastrá-lo novamente com outro e-mail (sem herdar histórico).
--   7. Precondição otimista de versão (p_expected_updated_at) é OBRIGATÓRIA.
--   8. Ordem global de locks alinhada ao resgate canônico (011) e ciclo de vida (016):
--      advisory(cmd) -> advisory(church_admin_continuity) -> auth.users (conta) ->
--      churches -> members (membro) -> access_invitations (convite) -> church_access (vínculo).
--   9. Recibo e auditoria NÃO armazenam e-mail em texto puro.
-- ============================================================================

begin;

-- ----------------------------------------------------------------------------
-- 1. Coluna contact_email em app_private.members (e-mail pré-resgate/cadastral)
-- ----------------------------------------------------------------------------
alter table app_private.members
  add column if not exists contact_email text;

do $$
begin
  if not exists (
    select 1
    from pg_constraint
    where conrelid = 'app_private.members'::regclass
      and conname = 'members_contact_email_valid'
  ) then
    alter table app_private.members
      add constraint members_contact_email_valid
      check (
        contact_email is null
        or (
          contact_email = lower(btrim(contact_email))
          and char_length(contact_email) between 3 and 254
          and contact_email ~ '^[^@\s]+@[^@\s]+\.[^@\s]+$'
        )
      );
  end if;
end;
$$;

-- ----------------------------------------------------------------------------
-- 2. Atualização de public.list_church_members_admin para expor email,
--    is_validated (convite resgatado / conta vinculada) e email_locked.
--    Mantém todos os campos existentes e a recusa uniforme 42501.
-- ----------------------------------------------------------------------------
create or replace function public.list_church_members_admin(
  p_church_id uuid,
  p_status_filter text default 'all',
  p_limit integer default 20,
  p_offset integer default 0
)
returns table (
  items jsonb,
  total_count bigint
)
language plpgsql
stable
security definer
set search_path = ''
set statement_timeout = '5s'
as $$
declare
  v_user_id uuid;
  v_limit integer;
  v_offset integer;
  v_status text;
  v_total bigint;
  v_items jsonb;
begin
  v_user_id := (select auth.uid());
  if v_user_id is null then
    raise exception 'Não autenticado.' using errcode = '28000';
  end if;

  if p_church_id is null then
    raise exception 'Identificador de igreja obrigatório.' using errcode = '22004';
  end if;

  -- Validação estrita e uniforme de autorização administrativa nesta igreja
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

  v_status := lower(coalesce(trim(p_status_filter), 'all'));
  if v_status not in ('all', 'active', 'inactive') then
    v_status := 'all';
  end if;

  v_limit := greatest(1, least(coalesce(p_limit, 20), 100));
  v_offset := greatest(0, coalesce(p_offset, 0));

  select count(*)
  into v_total
  from app_private.members m
  where m.church_id = p_church_id
    and (
      v_status = 'all'
      or (v_status = 'active' and m.status = 'active')
      or (v_status = 'inactive' and m.status = 'inactive')
    );

  select coalesce(jsonb_agg(item_json), '[]'::jsonb)
  into v_items
  from (
    select jsonb_build_object(
      'member_id', m.id,
      'display_name', m.display_name,
      'email', eff.effective_email,
      'status', m.status,
      'created_at', m.created_at,
      'updated_at', to_char(m.updated_at at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US"Z"'),
      'is_validated', eff.is_email_locked,
      'email_locked', eff.is_email_locked,
      'has_redeemed_invitation', eff.has_redeemed_invitation,
      'has_active_access', exists (
        select 1 from app_private.church_access ca
        where ca.church_id = p_church_id
          and ca.member_id = m.id
          and ca.status = 'active'
      ),
      'has_church_access', exists (
        select 1 from app_private.church_access ca
        where ca.church_id = p_church_id
          and ca.member_id = m.id
      ),
      'has_revoked_access', exists (
        select 1 from app_private.church_access ca
        where ca.church_id = p_church_id
          and ca.member_id = m.id
          and ca.status = 'revoked'
      ),
      'is_admin', coalesce((
        select ca.is_admin
        from app_private.church_access ca
        where ca.church_id = p_church_id
          and ca.member_id = m.id
          and ca.status = 'active'
      ), false),
      'is_current_user', coalesce((
        select ca.user_id = v_user_id
        from app_private.church_access ca
        where ca.church_id = p_church_id
          and ca.member_id = m.id
          and ca.status = 'active'
      ), false)
    ) as item_json
    from app_private.members m
    cross join lateral (
      select
        v_email.val as effective_email,
        (
          exists (
            select 1 from app_private.access_invitations ai
            where ai.church_id = p_church_id
              and ai.member_id = m.id
              and ai.redeemed_at is not null
          )
        ) as has_redeemed_invitation,
        (
          exists (
            select 1 from app_private.access_invitations ai
            where ai.church_id = p_church_id
              and ai.member_id = m.id
              and ai.redeemed_at is not null
          )
          or exists (
            select 1 from app_private.church_access ca
            where ca.church_id = p_church_id
              and ca.member_id = m.id
          )
          or (
            v_email.val is not null
            and exists (
              select 1 from auth.users u
              where lower(u.email) = v_email.val
                and u.deleted_at is null
            )
          )
        ) as is_email_locked
      from (
        select coalesce(
          (
            select lower(u.email)
            from app_private.church_access ca
            join auth.users u on u.id = ca.user_id
            where ca.church_id = p_church_id
              and ca.member_id = m.id
              and ca.status = 'active'
            limit 1
          ),
          m.contact_email,
          (
            select lower(ai.recipient_email)
            from app_private.access_invitations ai
            where ai.church_id = p_church_id
              and ai.member_id = m.id
              and ai.revoked_at is null
            order by ai.issued_at desc
            limit 1
          )
        ) as val
      ) v_email
    ) eff
    where m.church_id = p_church_id
      and (
        v_status = 'all'
        or (v_status = 'active' and m.status = 'active')
        or (v_status = 'inactive' and m.status = 'inactive')
      )
    order by lower(m.display_name) asc, m.id asc
    limit v_limit
    offset v_offset
  ) sub;

  return query select v_items, v_total;
end;
$$;

alter function public.list_church_members_admin(uuid, text, integer, integer) owner to postgres;
revoke all on function public.list_church_members_admin(uuid, text, integer, integer) from public, anon, service_role;
grant execute on function public.list_church_members_admin(uuid, text, integer, integer) to authenticated;

-- ----------------------------------------------------------------------------
-- 3. public.update_church_member_admin(...)
--    Edição de nome e e-mail exclusiva de administrador ativo da igreja.
--    - Nunca altera auth.users.
--    - p_expected_updated_at é obrigatório.
--    - p_email em branco ou NULL = sem alteração de e-mail.
--    - Recibo e auditoria sem e-mail em texto puro.
-- ----------------------------------------------------------------------------
create or replace function public.update_church_member_admin(
  p_church_id uuid,
  p_command_id uuid,
  p_member_id uuid,
  p_display_name text,
  p_email text,
  p_expected_updated_at text
)
returns table (
  command_id uuid,
  action text,
  church_id uuid,
  result_member_id uuid,
  result_payload jsonb,
  created_at timestamptz
)
language plpgsql
security definer
set search_path = ''
set statement_timeout = '5s'
as $$
declare
  v_user_id uuid;
  v_caller_member_id uuid;
  v_caller_access_ok boolean := false;
  v_name_clean text;
  v_email_clean text;
  v_expected_ver text;
  v_caller_member app_private.members%rowtype;
  v_target_member app_private.members%rowtype;
  v_params_hash bytea;
  v_existing_receipt record;
  v_current_updated_at_iso text;
  v_has_redeemed_invite boolean := false;
  v_has_any_church_access boolean := false;
  v_has_auth_user_for_email boolean := false;
  v_current_effective_email text;
  v_email_locked boolean := false;
  v_email_changed boolean := false;
  v_pending_invites_updated integer := 0;
  v_now timestamptz;
  v_payload jsonb;
  c_action constant text := 'update_church_member_admin';
  c_auth_err constant text := 'Acesso administrativo não autorizado nesta igreja.';
begin
  if current_setting('transaction_isolation') <> 'read committed' then
    raise exception 'Esta operação exige READ COMMITTED.' using errcode = '42501';
  end if;

  v_user_id := (select auth.uid());
  if v_user_id is null then
    raise exception 'Não autenticado.' using errcode = '28000';
  end if;

  if p_church_id is null or p_command_id is null or p_member_id is null or p_display_name is null then
    raise exception 'Parâmetros obrigatórios ausentes.' using errcode = '22004';
  end if;

  -- Precondição de versão obrigatória (evita sobrescrita silenciosa)
  v_expected_ver := btrim(coalesce(p_expected_updated_at, ''));
  if char_length(v_expected_ver) = 0 then
    raise exception 'Precondição de versão (p_expected_updated_at) é obrigatória.' using errcode = '22004';
  end if;

  -- Validação do nome: obrigatório, 1 a 120 caracteres (NFC)
  v_name_clean := btrim(normalize(p_display_name, NFC));
  if char_length(v_name_clean) < 1 or char_length(v_name_clean) > 120 then
    raise exception 'O nome do membro deve ter entre 1 e 120 caracteres.' using errcode = '23514';
  end if;

  -- E-mail em branco ou NULL significa explicitamente "sem alteração"
  if p_email is not null and char_length(btrim(p_email)) > 0 then
    v_email_clean := lower(btrim(p_email));
    if char_length(v_email_clean) > 254
       or v_email_clean !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' then
      raise exception 'Formato de e-mail inválido.' using errcode = '22000';
    end if;
  else
    v_email_clean := null;
  end if;

  -- Pré-checagem sem locks de linha: igreja inexistente, inativa ou operador sem permissão -> mesma recusa 42501
  select ca.member_id
  into v_caller_member_id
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
    and (u.banned_until is null or u.banned_until <= clock_timestamp());

  if v_caller_member_id is null then
    raise exception '%', c_auth_err using errcode = '42501';
  end if;

  -- [Lock 1] Advisory lock de idempotência do comando
  perform pg_catalog.pg_advisory_xact_lock(hashtext(v_user_id::text), hashtext(p_command_id::text));

  -- [Lock 2] Gate global de continuidade administrativa da igreja (mesmo gate de 016)
  perform pg_catalog.pg_advisory_xact_lock(hashtext('church_admin_continuity'), hashtext(p_church_id::text));

  -- [Lock 3] Conta Auth do operador (conta ANTES do membro e do vínculo, alinhado ao resgate 011)
  perform 1
  from auth.users u
  where u.id = v_user_id
    and u.email_confirmed_at is not null
    and u.deleted_at is null
    and not coalesce(u.is_anonymous, false)
    and (u.banned_until is null or u.banned_until <= clock_timestamp())
  for share;

  if not found then
    raise exception '%', c_auth_err using errcode = '42501';
  end if;

  -- [Lock 4] Igreja ativa
  perform 1
  from app_private.churches c
  where c.id = p_church_id
    and c.status = 'active'
  for share;

  if not found then
    raise exception '%', c_auth_err using errcode = '42501';
  end if;

  -- Releitura do member_id do operador após aguardar o gate administrativo
  select ca.member_id
  into v_caller_member_id
  from app_private.church_access ca
  where ca.church_id = p_church_id
    and ca.user_id = v_user_id
    and ca.is_admin = true
    and ca.status = 'active'
    and ca.onboarding_completed_at is not null;

  if v_caller_member_id is null then
    raise exception '%', c_auth_err using errcode = '42501';
  end if;

  -- [Lock 5] Membro do operador (membro ANTES do vínculo)
  -- Em autoedição (p_member_id = v_caller_member_id), adquire diretamente FOR UPDATE para evitar upgrade de lock.
  if p_member_id = v_caller_member_id then
    select m.* into v_caller_member
    from app_private.members m
    where m.church_id = p_church_id
      and m.id = v_caller_member_id
    for update;
  else
    select m.* into v_caller_member
    from app_private.members m
    where m.church_id = p_church_id
      and m.id = v_caller_member_id
    for share;
  end if;

  if v_caller_member.id is null or v_caller_member.status <> 'active' then
    raise exception '%', c_auth_err using errcode = '42501';
  end if;

  -- [Lock 6] Vínculo de acesso do operador (depois do membro, alinhado ao protocolo)
  select true
  into v_caller_access_ok
  from app_private.church_access ca
  where ca.church_id = p_church_id
    and ca.user_id = v_user_id
    and ca.member_id = v_caller_member_id
    and ca.is_admin = true
    and ca.status = 'active'
    and ca.onboarding_completed_at is not null
  for share;

  if not coalesce(v_caller_access_ok, false) then
    raise exception '%', c_auth_err using errcode = '42501';
  end if;

  -- Idempotência: executada SOMENTE após plena confirmação da autoridade vigente do operador
  v_params_hash := pg_catalog.sha256(convert_to(jsonb_build_object(
    'action', c_action,
    'church_id', p_church_id,
    'member_id', p_member_id,
    'display_name', v_name_clean,
    'email', v_email_clean,
    'expected_updated_at', v_expected_ver
  )::text, 'UTF8'));

  select cr.command_id, cr.action, cr.church_id, cr.result_member_id, cr.result_payload, cr.created_at, cr.params_hash
  into v_existing_receipt
  from app_private.command_receipts cr
  where cr.user_id = v_user_id
    and cr.command_id = p_command_id;

  if v_existing_receipt.command_id is not null then
    if v_existing_receipt.action <> c_action
       or v_existing_receipt.church_id <> p_church_id
       or v_existing_receipt.params_hash <> v_params_hash then
      raise exception 'Comando já utilizado com parâmetros diferentes.' using errcode = '23505';
    end if;

    return query
    select v_existing_receipt.command_id,
           v_existing_receipt.action,
           v_existing_receipt.church_id,
           v_existing_receipt.result_member_id,
           v_existing_receipt.result_payload,
           v_existing_receipt.created_at;
    return;
  end if;

  -- [Lock 7] Acesso ao ALVO somente após decisão definitiva de autorização e confirmação de não-replay
  if p_member_id = v_caller_member_id then
    v_target_member := v_caller_member;
  else
    select m.* into v_target_member
    from app_private.members m
    where m.church_id = p_church_id
      and m.id = p_member_id
    for update;
  end if;

  if v_target_member.id is null then
    raise exception 'Membro não encontrado nesta igreja.' using errcode = 'P0002';
  end if;

  if v_target_member.status <> 'active' then
    raise exception 'Não é possível editar um membro inativo. Restaure-o antes de editar.' using errcode = 'P0019';
  end if;

  -- Controle de concorrência otimista obrigatório
  v_current_updated_at_iso := to_char(v_target_member.updated_at at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US"Z"');
  if v_current_updated_at_iso <> v_expected_ver then
    raise exception 'Cadastro do membro foi modificado por outro operador. Recarregue a lista antes de salvar.' using errcode = 'P0019';
  end if;

  -- [Lock 8] Convites do membro alvo em ordem determinística (após membro, antes do vínculo)
  perform 1
  from app_private.access_invitations ai
  where ai.church_id = p_church_id
    and ai.member_id = p_member_id
  order by ai.id asc
  for update;

  select exists (
    select 1
    from app_private.access_invitations ai
    where ai.church_id = p_church_id
      and ai.member_id = p_member_id
      and ai.redeemed_at is not null
  ) into v_has_redeemed_invite;

  -- [Lock 9] Vínculos de acesso do membro alvo (depois do membro e dos convites)
  perform 1
  from app_private.church_access ca
  where ca.church_id = p_church_id
    and ca.member_id = p_member_id
  order by ca.id asc
  for share;

  select exists (
    select 1
    from app_private.church_access ca
    where ca.church_id = p_church_id
      and ca.member_id = p_member_id
  ) into v_has_any_church_access;

  v_current_effective_email := coalesce(
    (
      select lower(u.email)
      from app_private.church_access ca
      join auth.users u on u.id = ca.user_id
      where ca.church_id = p_church_id
        and ca.member_id = p_member_id
        and ca.status = 'active'
      limit 1
    ),
    v_target_member.contact_email,
    (
      select lower(ai.recipient_email)
      from app_private.access_invitations ai
      where ai.church_id = p_church_id
        and ai.member_id = p_member_id
        and ai.revoked_at is null
      order by ai.issued_at desc
      limit 1
    )
  );

  -- Verifica se já existe conta auth.users associada ao e-mail atual (mesmo com convite não resgatado)
  if v_current_effective_email is not null then
    select exists (
      select 1
      from auth.users u
      where lower(u.email) = v_current_effective_email
        and u.deleted_at is null
    ) into v_has_auth_user_for_email;
  end if;

  v_email_locked := v_has_redeemed_invite or v_has_any_church_access or v_has_auth_user_for_email;

  -- Regra explícita: e-mail em branco (v_email_clean IS NULL) significa "sem alteração".
  if v_email_clean is not null and coalesce(v_current_effective_email, '') <> v_email_clean then
    v_email_changed := true;
  end if;

  if v_email_changed then
    if v_has_redeemed_invite then
      raise exception 'E-mail travado após resgate do convite. Inative o membro e cadastre-o novamente com o novo e-mail (o histórico não será herdado).' using errcode = 'P0026';
    end if;

    if v_has_any_church_access or v_has_auth_user_for_email then
      raise exception 'Já existe conta de usuário associada a este membro/e-mail. Inative o membro e cadastre-o novamente com o novo e-mail (o histórico não será herdado).' using errcode = 'P0026';
    end if;

    -- Atualiza exclusivamente o convite não resgatado/não revogado nesta igreja (sem tocar em auth.users)
    update app_private.access_invitations
    set recipient_email = v_email_clean
    where church_id = p_church_id
      and member_id = p_member_id
      and redeemed_at is null
      and revoked_at is null;
    get diagnostics v_pending_invites_updated = row_count;
  end if;

  v_now := clock_timestamp();

  update app_private.members
  set display_name = v_name_clean,
      contact_email = case
        when v_email_changed then v_email_clean
        else contact_email
      end,
      updated_at = v_now
  where church_id = p_church_id
    and id = p_member_id;

  -- Recibo SEM e-mail em texto puro (somente identificadores, versão e indicadores de replay)
  v_payload := jsonb_build_object(
    'member_id', p_member_id,
    'display_name', v_name_clean,
    'email_changed', v_email_changed,
    'pending_invitations_updated', v_pending_invites_updated,
    'email_locked', v_email_locked,
    'status', v_target_member.status,
    'updated_at', to_char(v_now at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US"Z"')
  );

  insert into app_private.audit_entries (
    church_id,
    action,
    actor_user_id,
    actor_source,
    maintenance_operator,
    target_type,
    target_id,
    details,
    occurred_at
  ) values (
    p_church_id,
    c_action,
    v_user_id,
    'application',
    null,
    'member',
    p_member_id,
    jsonb_build_object(
      'member_id', p_member_id,
      'previous_display_name', v_target_member.display_name,
      'new_display_name', v_name_clean,
      'email_changed', v_email_changed,
      'pending_invitations_updated', v_pending_invites_updated,
      'email_locked', v_email_locked,
      'updated_at', to_char(v_now at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US"Z"')
    ),
    v_now
  );

  insert into app_private.command_receipts (
    church_id,
    user_id,
    command_id,
    action,
    params_hash,
    result_member_id,
    result_entity_id,
    result_payload,
    created_at
  ) values (
    p_church_id,
    v_user_id,
    p_command_id,
    c_action,
    v_params_hash,
    p_member_id,
    p_member_id,
    v_payload,
    v_now
  );

  return query
  select p_command_id, c_action, p_church_id, p_member_id, v_payload, v_now;
end;
$$;

alter function public.update_church_member_admin(uuid, uuid, uuid, text, text, text) owner to postgres;
revoke all on function public.update_church_member_admin(uuid, uuid, uuid, text, text, text) from public, anon, service_role;
grant execute on function public.update_church_member_admin(uuid, uuid, uuid, text, text, text) to authenticated;

commit;
