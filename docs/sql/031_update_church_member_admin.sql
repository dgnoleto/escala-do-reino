-- ============================================================================
-- 031_update_church_member_admin.sql
-- Issue #147: Editar dados de membro somente para administrador (nome e e-mail)
-- Revisão corretiva 4 — pós-3ª rodada do Codex (12/12/2026)
--
-- Ambiente alvo: teste (yshmtmjqwwsjrclhaqaf) — NÃO aplicar no piloto
-- (jvpctgqudvjealzileib) sem preflight agregado autorizado (031_preflight),
-- revisão independente do Codex e autorização expressa do responsável.
--
-- MECANISMO DE REVISÃO OTIMISTA MONOTÔNICA (justificativa — Parte A, Achado #2):
--   - Escolheu-se avançar estritamente `app_private.members.updated_at` com
--     `greatest(clock_timestamp(), m.updated_at + interval '1 microsecond')`,
--     alinhado ao trigger monotônico já existente da SQL 013
--     (`members_touch_updated_at` -> `app_private.touch_member_updated_at()`),
--     em vez de criar uma segunda coluna de versão incompatível com o contrato
--     `p_expected_updated_at` já consumido pela UI e pelas RPCs 013/016/018.
--   - Essa estratégia NÃO depende de `statement_timestamp()` (que permanece
--     congelado dentro de um bloco `DO` ou comando SQL único com múltiplas
--     chamadas): mesmo em chamadas consecutivas no mesmo comando ou no mesmo
--     microssegundo, `m.updated_at` avança no mínimo +1 µs.
--   - Defesa em profundidade: o avanço monotônico é aplicado no próprio UPDATE,
--     reforçado pelo trigger `members_touch_updated_at` (verificado em `031_verify`),
--     devolvido via `RETURNING m.updated_at INTO v_now`, e protegido por guarda
--     em tempo de execução (`if v_now <= v_target_member.updated_at then raise`).
--
-- ORDEM FÍSICA GLOBAL DE LOCKS (alinhada às SQL 011, 016 e 028):
--   0. Pré-checagem somente leitura de autoridade administrativa (sem locks -> 42501 uniforme)
--   1. pg_advisory_xact_lock(hashtext(v_user_id::text), hashtext(p_command_id::text))          [Comando]
--   2. pg_advisory_xact_lock(hashtext('church_admin_continuity'), hashtext(p_church_id::text)) [Continuidade 016/028]
--   3. auth.users (conta do operador, FOR SHARE)                                                [Conta operador — ANTES dos advisories]
--   4. pg_advisory_xact_lock(hashtextextended('escala_elegibilidade_email:' || email, 0))      [E-mails ASC — SQL 028]
--      (todos os e-mails envolvidos: novo e-mail, contact_email, recipient_email de convites
--       pendentes do membro alvo e e-mail da conta do operador, ordenados lexicograficamente ASC)
--   5. pg_advisory_xact_lock(hashtextextended('escala_elegibilidade_usuario:' || uid, 0))      [Usuários ASC — SQL 028]
--      (v_user_id do operador e eventuais auth.users.id associados aos e-mails, ordenados ASC)
--   6. app_private.churches (igreja ativa, FOR SHARE)                                           [Igreja]
--   7. app_private.members (membro do operador, FOR SHARE ou FOR UPDATE em autoedição)          [Membro operador]
--   8. app_private.church_access (vínculo do operador, FOR SHARE) -> revalidação 42501          [Vínculo operador]
--   9. Verificação de recibo idempotente em app_private.command_receipts (após autoridade)
--  10. app_private.members (membro alvo, FOR UPDATE, se <> operador)                            [Membro alvo]
--  11. app_private.access_invitations (convites do membro alvo, ORDER BY id ASC FOR UPDATE)     [Convites alvo]
--  12. app_private.church_access (vínculos do membro alvo, ORDER BY id ASC FOR SHARE)           [Vínculos alvo]
--
-- JUSTIFICATIVA DE COMPATIBILIDADE DE LOCKS COM O RESGATE DA SQL 028:
--   - Em docs/sql/028_elegibilidade_trava_efetiva_016.sql, redeem_invitation_confirm_name
--     (linhas 557-566) e redeem_invitation_propose_name (linhas 828-837) executam:
--       church_admin_continuity -> auth.users (FOR SHARE) -> escala_elegibilidade_email -> escala_elegibilidade_usuario -> linhas.
--   - Ao adquirir auth.users (FOR SHARE) no Passo 3 (ANTES dos advisories de e-mail e usuário),
--     update_church_member_admin segue exatamente a mesma direção física do resgate da SQL 028:
--       (a) elimina qualquer inversão entre auth.users e os advisories de elegibilidade;
--       (b) impede alteração do e-mail da conta do operador antes da leitura que alimenta o
--           advisory escala_elegibilidade_email;
--       (c) na mesma igreja, ambos já serializam no gate church_admin_continuity (Passo 2);
--       (d) entre igrejas distintas com o mesmo usuário ou contra issue_church_invitation /
--           decide_access_request (SQL 028), auth.users é travado apenas em modo FOR SHARE
--           (mutuamente compatível entre leitores), mantendo a ausência de ciclos.
--
-- PREDICADO UNIFICADO DE TRAVA DE E-MAIL (idêntico na listagem e na mutação):
--   O e-mail é considerado TRAVADO (email_locked = true -> P0026 na mutação) quando
--   QUALQUER UMA das 5 condições abaixo for verdadeira:
--     (a) existe convite resgatado (access_invitations.redeemed_at IS NOT NULL);
--     (b) existe vínculo em app_private.church_access para o membro nesta igreja;
--     (c) app_private.members.contact_email está preenchido E existe conta ativa
--         em auth.users com o mesmo e-mail normalizado (deleted_at IS NULL);
--     (d) existe convite pendente (redeemed_at IS NULL AND revoked_at IS NULL) cujo
--         recipient_email coincide com conta ativa em auth.users (deleted_at IS NULL);
--     (e) app_private.members.contact_email está preenchido E diverge do recipient_email
--         de algum convite pendente (redeemed_at IS NULL AND revoked_at IS NULL).
--   NUNCA altera auth.users. Recibo e auditoria NÃO armazenam e-mail em texto puro.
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
-- 2. public.list_church_members_admin
--    Usa EXATAMENTE o mesmo predicado unificado de 5 condições da mutação para
--    calcular email_locked / is_validated, garantindo que a tela nunca exiba o
--    campo como liberado quando o servidor recusaria com P0026.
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
      'has_church_access', eff.has_any_church_access,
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
        coalesce(
          (
            select lower(btrim(u.email))
            from app_private.church_access ca
            join auth.users u on u.id = ca.user_id
            where ca.church_id = p_church_id
              and ca.member_id = m.id
              and ca.status = 'active'
            limit 1
          ),
          m.contact_email,
          (
            select lower(btrim(ai.recipient_email))
            from app_private.access_invitations ai
            where ai.church_id = p_church_id
              and ai.member_id = m.id
              and ai.redeemed_at is null
              and ai.revoked_at is null
            order by ai.issued_at desc
            limit 1
          )
        ) as effective_email,
        exists (
          select 1 from app_private.access_invitations ai
          where ai.church_id = p_church_id
            and ai.member_id = m.id
            and ai.redeemed_at is not null
        ) as has_redeemed_invitation,
        exists (
          select 1 from app_private.church_access ca
          where ca.church_id = p_church_id
            and ca.member_id = m.id
        ) as has_any_church_access,
        -- PREDICADO UNIFICADO DE 5 CONDIÇÕES (idêntico à update_church_member_admin)
        (
          -- (a) convite resgatado
          exists (
            select 1 from app_private.access_invitations ai
            where ai.church_id = p_church_id
              and ai.member_id = m.id
              and ai.redeemed_at is not null
          )
          -- (b) vínculo em church_access
          or exists (
            select 1 from app_private.church_access ca
            where ca.church_id = p_church_id
              and ca.member_id = m.id
          )
          -- (c) contato cadastral de members ligado a conta auth.users
          or (
            m.contact_email is not null
            and exists (
              select 1 from auth.users u
              where lower(btrim(u.email)) = lower(btrim(m.contact_email))
                and u.deleted_at is null
            )
          )
          -- (d) destinatário de qualquer convite pendente ligado a conta auth.users
          or exists (
            select 1
            from app_private.access_invitations ai
            join auth.users u
              on lower(btrim(u.email)) = lower(btrim(ai.recipient_email))
             and u.deleted_at is null
            where ai.church_id = p_church_id
              and ai.member_id = m.id
              and ai.redeemed_at is null
              and ai.revoked_at is null
          )
          -- (e) divergência entre contato cadastral e destinatário de convite pendente
          or (
            m.contact_email is not null
            and exists (
              select 1
              from app_private.access_invitations ai
              where ai.church_id = p_church_id
                and ai.member_id = m.id
                and ai.redeemed_at is null
                and ai.revoked_at is null
                and lower(btrim(ai.recipient_email)) <> lower(btrim(m.contact_email))
            )
          )
        ) as is_email_locked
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
--    - Precondição otimista p_expected_updated_at obrigatória.
--    - E-mail em branco/NULL = sem alteração.
--    - Predicado unificado de 5 condições para P0026.
--    - Advisories por e-mail e por usuário da SQL 028 incluídos na ordem global.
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
  v_lock_email text;
  v_lock_uid uuid;
  v_caller_member app_private.members%rowtype;
  v_target_member app_private.members%rowtype;
  v_params_hash bytea;
  v_existing_receipt record;
  v_current_updated_at_iso text;
  v_has_redeemed_invite boolean := false;
  v_has_any_church_access boolean := false;
  v_contact_has_auth_user boolean := false;
  v_pending_invite_has_auth_user boolean := false;
  v_contact_diverges_pending_invite boolean := false;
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

  v_expected_ver := btrim(coalesce(p_expected_updated_at, ''));
  if char_length(v_expected_ver) = 0 then
    raise exception 'Precondição de versão (p_expected_updated_at) é obrigatória.' using errcode = '22004';
  end if;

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

  -- [Passo 0] Pré-checagem somente leitura sem locks: igreja inexistente, inativa ou não-admin -> 42501 uniforme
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
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtext(v_user_id::text), pg_catalog.hashtext(p_command_id::text));

  -- [Lock 2] Gate global de continuidade administrativa da igreja (SQL 016 / 028)
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtext('church_admin_continuity'), pg_catalog.hashtext(p_church_id::text));

  -- [Lock 3] Conta Auth do operador (FOR SHARE) ANTES dos advisories de e-mail e usuário
  -- Mesma direção física de redeem_invitation_confirm_name / redeem_invitation_propose_name (SQL 028 linhas 561-566 e 832-837).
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

  -- [Lock 4] Advisories por e-mail normalizado em ordem determinística ASC (SQL 028)
  -- Serializa com issue_church_invitation, redeem_invitation_* e create_my_church ANTES de locks de domínio.
  for v_lock_email in
    select distinct e.email_norm
    from (
      select v_email_clean as email_norm
      where v_email_clean is not null
      union
      select lower(btrim(m.contact_email))
      from app_private.members m
      where m.church_id = p_church_id
        and m.id = p_member_id
        and m.contact_email is not null
      union
      select lower(btrim(ai.recipient_email))
      from app_private.access_invitations ai
      where ai.church_id = p_church_id
        and ai.member_id = p_member_id
        and ai.redeemed_at is null
        and ai.revoked_at is null
      union
      select lower(btrim(u.email))
      from auth.users u
      where u.id = v_user_id
        and u.email is not null
    ) e
    where e.email_norm is not null and char_length(e.email_norm) > 0
    order by e.email_norm asc
  loop
    perform pg_catalog.pg_advisory_xact_lock(
      pg_catalog.hashtextextended('escala_elegibilidade_email:' || v_lock_email, 0)
    );
  end loop;

  -- [Lock 5] Advisories por usuário em ordem determinística ASC (SQL 028)
  for v_lock_uid in
    select distinct uid_set.uid
    from (
      select v_user_id as uid
      union
      select ca.user_id
      from app_private.church_access ca
      where ca.church_id = p_church_id
        and ca.member_id = p_member_id
      union
      select u.id
      from auth.users u
      where u.deleted_at is null
        and lower(btrim(u.email)) in (
          select lower(btrim(m.contact_email))
          from app_private.members m
          where m.church_id = p_church_id and m.id = p_member_id and m.contact_email is not null
          union
          select lower(btrim(ai.recipient_email))
          from app_private.access_invitations ai
          where ai.church_id = p_church_id and ai.member_id = p_member_id
            and ai.redeemed_at is null and ai.revoked_at is null
          union
          select v_email_clean where v_email_clean is not null
        )
    ) uid_set
    where uid_set.uid is not null
    order by uid_set.uid asc
  loop
    perform pg_catalog.pg_advisory_xact_lock(
      pg_catalog.hashtextextended('escala_elegibilidade_usuario:' || v_lock_uid::text, 0)
    );
  end loop;

  -- [Lock 6] Igreja ativa (FOR SHARE)
  perform 1
  from app_private.churches c
  where c.id = p_church_id
    and c.status = 'active'
  for share;

  if not found then
    raise exception '%', c_auth_err using errcode = '42501';
  end if;

  -- Releitura do member_id do operador após o gate administrativo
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

  -- [Lock 7] Membro do operador (membro ANTES do vínculo; FOR UPDATE direto se autoedição)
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

  -- [Lock 8] Vínculo de acesso do operador (FOR SHARE)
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

  -- [Passo 9] Idempotência após confirmação definitiva da autoridade vigente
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

  -- [Lock 10] Membro alvo (somente após autorização e não-replay)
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

  -- [Lock 11] Convites do membro alvo (ORDER BY id ASC FOR UPDATE)
  perform 1
  from app_private.access_invitations ai
  where ai.church_id = p_church_id
    and ai.member_id = p_member_id
  order by ai.id asc
  for update;

  -- [Lock 12] Vínculos de acesso do membro alvo (ORDER BY id ASC FOR SHARE)
  perform 1
  from app_private.church_access ca
  where ca.church_id = p_church_id
    and ca.member_id = p_member_id
  order by ca.id asc
  for share;

  -- PREDICADO UNIFICADO DE 5 CONDIÇÕES (idêntico à list_church_members_admin)
  -- (a) convite resgatado
  select exists (
    select 1 from app_private.access_invitations ai
    where ai.church_id = p_church_id
      and ai.member_id = p_member_id
      and ai.redeemed_at is not null
  ) into v_has_redeemed_invite;

  -- (b) vínculo em church_access
  select exists (
    select 1 from app_private.church_access ca
    where ca.church_id = p_church_id
      and ca.member_id = p_member_id
  ) into v_has_any_church_access;

  -- (c) contato cadastral de members ligado a conta auth.users
  v_contact_has_auth_user := (
    v_target_member.contact_email is not null
    and exists (
      select 1 from auth.users u
      where lower(btrim(u.email)) = lower(btrim(v_target_member.contact_email))
        and u.deleted_at is null
    )
  );

  -- (d) destinatário de QUALQUER convite pendente ligado a conta auth.users
  select exists (
    select 1
    from app_private.access_invitations ai
    join auth.users u
      on lower(btrim(u.email)) = lower(btrim(ai.recipient_email))
     and u.deleted_at is null
    where ai.church_id = p_church_id
      and ai.member_id = p_member_id
      and ai.redeemed_at is null
      and ai.revoked_at is null
  ) into v_pending_invite_has_auth_user;

  -- (e) divergência entre contato cadastral e destinatário de convite pendente
  v_contact_diverges_pending_invite := (
    v_target_member.contact_email is not null
    and exists (
      select 1
      from app_private.access_invitations ai
      where ai.church_id = p_church_id
        and ai.member_id = p_member_id
        and ai.redeemed_at is null
        and ai.revoked_at is null
        and lower(btrim(ai.recipient_email)) <> lower(btrim(v_target_member.contact_email))
    )
  );

  v_email_locked :=
    v_has_redeemed_invite
    or v_has_any_church_access
    or v_contact_has_auth_user
    or v_pending_invite_has_auth_user
    or v_contact_diverges_pending_invite;

  -- Regra explícita: e-mail em branco/NULL (v_email_clean IS NULL) significa "sem alteração".
  -- Se um e-mail não vazio foi fornecido, considera tentativa de alteração quando difere do
  -- contato cadastral OU de qualquer convite pendente (ou quando há divergência cadastral).
  if v_email_clean is not null then
    if coalesce(lower(btrim(v_target_member.contact_email)), '') <> v_email_clean
       or exists (
         select 1
         from app_private.access_invitations ai
         where ai.church_id = p_church_id
           and ai.member_id = p_member_id
           and ai.redeemed_at is null
           and ai.revoked_at is null
           and lower(btrim(ai.recipient_email)) <> v_email_clean
       )
       or v_contact_diverges_pending_invite then
      v_email_changed := true;
    end if;
  end if;

  if v_email_changed then
    if v_email_locked then
      raise exception 'E-mail travado (convite resgatado, conta/vínculo existente ou divergência cadastral). Inative o membro e cadastre-o novamente com o novo e-mail (o histórico não será herdado).' using errcode = 'P0026';
    end if;

    -- Atualiza exclusivamente convites pendentes (não resgatados e não revogados) nesta igreja, sem tocar em auth.users
    update app_private.access_invitations as ai
    set recipient_email = v_email_clean
    where ai.church_id = p_church_id
      and ai.member_id = p_member_id
      and ai.redeemed_at is null
      and ai.revoked_at is null;
    get diagnostics v_pending_invites_updated = row_count;
  end if;

  -- Avanço monotônico estrito da revisão efetiva do membro (independente de statement_timestamp()):
  -- garante que múltiplas chamadas dentro do mesmo comando SQL/bloco DO sempre avancem
  -- updated_at em pelo menos +1 microssegundo, fazendo qualquer reutilização da versão
  -- anterior falhar com P0019.
  update app_private.members as m
  set display_name = v_name_clean,
      contact_email = case
        when v_email_changed then v_email_clean
        else m.contact_email
      end,
      updated_at = greatest(clock_timestamp(), m.updated_at + interval '1 microsecond')
  where m.church_id = p_church_id
    and m.id = p_member_id
  returning m.updated_at into v_now;

  if v_now is null or v_now <= v_target_member.updated_at then
    raise exception 'Falha interna: revisão monotônica updated_at não avançou após atualização.' using errcode = 'P0001';
  end if;

  -- Recibo SEM e-mail em texto puro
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
