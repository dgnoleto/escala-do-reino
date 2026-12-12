-- ============================================================================
-- 031_update_church_member_admin.sql
-- Issue #147: Editar dados de membro somente para administrador (nome e e-mail)
--
-- Ambiente alvo: teste (yshmtmjqwwsjrclhaqaf) — NÃO aplicar no piloto
-- (jvpctgqudvjealzileib) sem revisão independente obrigatória do Codex e
-- autorização expressa do responsável.
--
-- Regras definidas pelo responsável (12/12/2026):
--   1. Somente administrador ativo da igreja pode editar membro da própria igreja.
--   2. Campos editáveis: nome (obrigatório, 1 a 120 caracteres NFC) e e-mail.
--   3. Membro validado = convite resgatado (app_private.access_invitations.redeemed_at
--      preenchido) E acesso ativo com onboarding concluído
--      (app_private.church_access.onboarding_completed_at preenchido, status = 'active').
--   4. Enquanto NÃO validado: admin pode alterar nome e e-mail.
--      - Atualiza app_private.members.contact_email;
--      - Atualiza recipient_email em convites pendentes (não resgatados e não revogados);
--      - Se houver auth.users vinculado sem onboarding concluído, somente atualiza
--        auth.users.email se a conta NÃO for compartilhada com outra igreja (proteção
--        multi-tenant estrita contra tomada de conta).
--   5. Após validado: e-mail fica TRAVADO (P0026). Admin ainda pode editar o nome
--      (mantendo o e-mail inalterado) ou realizar inativação/exclusão lógica
--      (deactivate_church_member).
--   6. Toda alteração gera registro em app_private.audit_entries.
-- ============================================================================

begin;

-- ----------------------------------------------------------------------------
-- 1. Coluna contact_email em app_private.members (e-mail pré-validação/cadastral)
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
          and position('@' in contact_email) > 1
        )
      );
  end if;
end;
$$;

-- ----------------------------------------------------------------------------
-- 2. Atualização de public.list_church_members_admin para expor email,
--    is_validated e email_locked sem quebrar os campos existentes.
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

  -- Validação estrita de autorização administrativa nesta igreja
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
      'email', coalesce(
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
      ),
      'status', m.status,
      'created_at', m.created_at,
      'updated_at', to_char(m.updated_at at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US"Z"'),
      'is_validated', (
        exists (
          select 1 from app_private.access_invitations ai
          where ai.church_id = p_church_id
            and ai.member_id = m.id
            and ai.redeemed_at is not null
        )
        and exists (
          select 1 from app_private.church_access ca
          where ca.church_id = p_church_id
            and ca.member_id = m.id
            and ca.status = 'active'
            and ca.onboarding_completed_at is not null
        )
      ),
      'email_locked', (
        exists (
          select 1 from app_private.access_invitations ai
          where ai.church_id = p_church_id
            and ai.member_id = m.id
            and ai.redeemed_at is not null
        )
        and exists (
          select 1 from app_private.church_access ca
          where ca.church_id = p_church_id
            and ca.member_id = m.id
            and ca.status = 'active'
            and ca.onboarding_completed_at is not null
        )
      ),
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
--    Requer revisão obrigatória do Codex (SECURITY DEFINER + auth.users).
-- ----------------------------------------------------------------------------
create or replace function public.update_church_member_admin(
  p_church_id uuid,
  p_command_id uuid,
  p_member_id uuid,
  p_display_name text,
  p_email text default null,
  p_expected_updated_at text default null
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
  v_is_admin boolean;
  v_name_clean text;
  v_email_clean text;
  v_expected_member_ids uuid[];
  v_member_rec app_private.members%rowtype;
  v_caller_member app_private.members%rowtype;
  v_target_member app_private.members%rowtype;
  v_params_hash bytea;
  v_existing_receipt record;
  v_current_updated_at_iso text;
  v_has_redeemed_invite boolean := false;
  v_has_completed_access boolean := false;
  v_is_validated boolean := false;
  v_linked_user_id uuid;
  v_linked_user_email text;
  v_current_effective_email text;
  v_email_changed boolean := false;
  v_auth_email_updated boolean := false;
  v_pending_invites_updated integer := 0;
  v_now timestamptz;
  v_payload jsonb;
  c_action constant text := 'update_church_member_admin';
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

  -- Validação do nome: obrigatório, 1 a 120 caracteres (NFC, igual create_church_member)
  v_name_clean := btrim(normalize(p_display_name, NFC));
  if char_length(v_name_clean) < 1 or char_length(v_name_clean) > 120 then
    raise exception 'O nome do membro deve ter entre 1 e 120 caracteres.' using errcode = '23514';
  end if;

  -- Normalização e validação sintática do e-mail (quando informado)
  if p_email is not null and char_length(btrim(p_email)) > 0 then
    v_email_clean := lower(btrim(p_email));
    if char_length(v_email_clean) > 254
       or v_email_clean !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' then
      raise exception 'Formato de e-mail inválido.' using errcode = '22000';
    end if;
  else
    v_email_clean := null;
  end if;

  -- [Lock 1] Advisory lock de idempotência
  perform pg_catalog.pg_advisory_xact_lock(hashtext(v_user_id::text), hashtext(p_command_id::text));

  -- [Lock 2] Igreja ativa
  perform 1
  from app_private.churches c
  where c.id = p_church_id
    and c.status = 'active'
  for share;

  if not found then
    raise exception 'Igreja não encontrada ou inativa.' using errcode = '42501';
  end if;

  -- [Lock 3] Vínculo administrativo do operador (42501 antes de qualquer replay ou leitura do alvo)
  select ca.member_id, coalesce(ca.is_admin, false)
  into v_caller_member_id, v_is_admin
  from app_private.church_access ca
  where ca.church_id = p_church_id
    and ca.user_id = v_user_id
    and ca.status = 'active'
    and ca.onboarding_completed_at is not null
  for share;

  if v_caller_member_id is null or not v_is_admin then
    raise exception 'Apenas administradores ativos desta igreja podem editar membros.' using errcode = '42501';
  end if;

  -- [Lock 4] Aquisição determinística em app_private.members (UUID ASC)
  v_expected_member_ids := array[v_caller_member_id];
  if p_member_id <> v_caller_member_id then
    v_expected_member_ids := array_append(v_expected_member_ids, p_member_id);
  end if;

  v_caller_member := null;
  v_target_member := null;

  for v_member_rec in
    select m.*
    from app_private.members m
    where m.church_id = p_church_id
      and m.id = any(v_expected_member_ids)
    order by m.id asc
    for update
  loop
    if v_member_rec.id = v_caller_member_id then
      v_caller_member := v_member_rec;
    end if;
    if v_member_rec.id = p_member_id then
      v_target_member := v_member_rec;
    end if;
  end loop;

  if v_caller_member.id is null or v_caller_member.status <> 'active' then
    raise exception 'Operador inativo ou inexistente nesta igreja.' using errcode = '42501';
  end if;

  -- [Lock 5] Conta Auth do operador
  perform 1
  from auth.users u
  where u.id = v_user_id
    and u.email_confirmed_at is not null
    and u.deleted_at is null
    and not coalesce(u.is_anonymous, false)
    and (u.banned_until is null or u.banned_until <= clock_timestamp())
  for share;

  if not found then
    raise exception 'Conta de usuário inativa, não confirmada ou suspensa.' using errcode = '42501';
  end if;

  -- Idempotência (somente após revalidação completa da autoridade administrativa vigente)
  v_params_hash := pg_catalog.sha256(convert_to(jsonb_build_object(
    'action', c_action,
    'church_id', p_church_id,
    'member_id', p_member_id,
    'display_name', v_name_clean,
    'email', v_email_clean,
    'expected_updated_at', p_expected_updated_at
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

  -- Validação de existência e estado do membro alvo
  if v_target_member.id is null then
    raise exception 'Membro não encontrado nesta igreja.' using errcode = 'P0002';
  end if;

  if v_target_member.status <> 'active' then
    raise exception 'Não é possível editar um membro inativo. Restaure-o antes de editar.' using errcode = 'P0019';
  end if;

  -- Controle de concorrência otimista
  v_current_updated_at_iso := to_char(v_target_member.updated_at at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US"Z"');
  if p_expected_updated_at is not null and btrim(p_expected_updated_at) <> '' then
    if v_current_updated_at_iso <> btrim(p_expected_updated_at) then
      raise exception 'Cadastro do membro foi modificado por outro operador. Recarregue a lista antes de salvar.' using errcode = 'P0019';
    end if;
  end if;

  -- Definição canônica de "membro validado" (decisão do responsável em 12/12/2026):
  -- convite resgatado (access_invitations.redeemed_at IS NOT NULL)
  -- E acesso ativo com onboarding concluído (church_access.onboarding_completed_at IS NOT NULL, status = 'active').
  select exists (
    select 1
    from app_private.access_invitations ai
    where ai.church_id = p_church_id
      and ai.member_id = p_member_id
      and ai.redeemed_at is not null
  ) into v_has_redeemed_invite;

  select ca.user_id, (ca.onboarding_completed_at is not null)
  into v_linked_user_id, v_has_completed_access
  from app_private.church_access ca
  where ca.church_id = p_church_id
    and ca.member_id = p_member_id
    and ca.status = 'active'
  for update
  limit 1;

  v_is_validated := coalesce(v_has_redeemed_invite, false) and coalesce(v_has_completed_access, false);

  if v_linked_user_id is not null then
    select lower(u.email)
    into v_linked_user_email
    from auth.users u
    where u.id = v_linked_user_id
    for update;
  end if;

  v_current_effective_email := coalesce(
    v_linked_user_email,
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

  -- Avalia se houve tentativa de alteração de e-mail
  if v_email_clean is not null and coalesce(v_current_effective_email, '') <> v_email_clean then
    v_email_changed := true;
  elsif p_email is not null and v_email_clean is null and v_current_effective_email is not null then
    -- Limpar e-mail existente também conta como tentativa de alteração
    v_email_changed := true;
  end if;

  if v_email_changed then
    if v_is_validated then
      raise exception 'E-mail travado após confirmação do convite e conclusão do onboarding. Apenas inativação ou exclusão lógica é permitida.' using errcode = 'P0026';
    end if;

    -- Se houver conta auth.users vinculada em estado pré-validação, proteger isolamento multi-tenant
    if v_linked_user_id is not null then
      if v_email_clean is null then
        raise exception 'E-mail não pode ser removido enquanto houver conta de acesso vinculada.' using errcode = '22000';
      end if;

      if exists (
        select 1
        from app_private.church_access other_ca
        where other_ca.user_id = v_linked_user_id
          and other_ca.church_id <> p_church_id
          and other_ca.status = 'active'
      ) then
        raise exception 'Não é permitido alterar o e-mail de login de uma conta compartilhada com outra igreja.' using errcode = '42501';
      end if;

      if exists (
        select 1
        from auth.users other_u
        where lower(other_u.email) = v_email_clean
          and other_u.id <> v_linked_user_id
          and other_u.deleted_at is null
      ) then
        raise exception 'Já existe outra conta cadastrada com este e-mail.' using errcode = '23505';
      end if;

      update auth.users
      set email = v_email_clean,
          updated_at = clock_timestamp()
      where id = v_linked_user_id;

      v_auth_email_updated := true;
    end if;

    -- Atualiza convites pendentes (não resgatados e não revogados) do membro nesta igreja
    if v_email_clean is not null then
      update app_private.access_invitations
      set recipient_email = v_email_clean
      where church_id = p_church_id
        and member_id = p_member_id
        and redeemed_at is null
        and revoked_at is null;
      get diagnostics v_pending_invites_updated = row_count;
    end if;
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

  v_payload := jsonb_build_object(
    'member_id', p_member_id,
    'previous_display_name', v_target_member.display_name,
    'display_name', v_name_clean,
    'email', case when v_email_changed then v_email_clean else v_current_effective_email end,
    'email_changed', v_email_changed,
    'auth_email_updated', v_auth_email_updated,
    'pending_invitations_updated', v_pending_invites_updated,
    'is_validated', v_is_validated,
    'status', v_target_member.status,
    'updated_at', to_char(v_now at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US"Z"')
  );

  -- Auditoria sem duplicar texto bruto de e-mail em logs (minimização LGPD)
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
      'auth_email_updated', v_auth_email_updated,
      'pending_invitations_updated', v_pending_invites_updated,
      'is_validated', v_is_validated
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
