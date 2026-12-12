-- =============================================================================
-- PREFLIGHT AGREGADO E SOMENTE LEITURA — Migration 031 (Issue #147)
-- =============================================================================
-- Condição para produção/piloto (Revisão Codex 12/12/2026 — Parte A, Achado #7):
--
-- 1. Esta consulta é ESTRITAMENTE SOMENTE LEITURA e retorna apenas contagens
--    agregadas (sem PII, sem e-mails, sem nomes e sem UUIDs individuais).
-- 2. NÃO extrapolar contagem zero no banco de teste (yshmtmjqwwsjrclhaqaf)
--    para o banco piloto (jvpctgqudvjealzileib). Antes de qualquer aplicação
--    no piloto, executar este preflight sob autorização expressa do responsável.
-- 3. Mesmo que qualquer contagem abaixo seja > 0 em produção/piloto, o código
--    da migration 031 aplica P0026 (e email_locked = true na listagem) sobre
--    todos esses casos usando o mesmo predicado unificado de 5 condições.
-- =============================================================================

with open_invitations as (
  select
    ai.id,
    ai.church_id,
    ai.member_id,
    lower(btrim(ai.recipient_email)) as norm_recipient_email
  from app_private.access_invitations as ai
  where ai.redeemed_at is null
    and ai.revoked_at is null
),
active_auth_emails as (
  select distinct lower(btrim(u.email)) as norm_email
  from auth.users as u
  where u.deleted_at is null
    and u.email is not null
    and btrim(u.email) <> ''
)
select
  -- 1. Convites abertos cujo destinatário já possui conta ativa em auth.users
  (
    select count(*)::bigint
    from open_invitations as oi
    join active_auth_emails as ae
      on ae.norm_email = oi.norm_recipient_email
  ) as open_invitations_linked_to_auth_users,

  -- 2. Membros ativos cujo contact_email possui conta ativa em auth.users,
  --    mesmo sem vínculo ainda registrado em church_access
  (
    select count(*)::bigint
    from app_private.members as m
    join active_auth_emails as ae
      on ae.norm_email = lower(btrim(m.contact_email))
    where m.status = 'active'
      and m.contact_email is not null
      and btrim(m.contact_email) <> ''
      and not exists (
        select 1
        from app_private.church_access as ca
        where ca.church_id = m.church_id
          and ca.member_id = m.id
      )
  ) as active_members_contact_linked_to_auth_without_access,

  -- 3. Divergências entre members.contact_email e access_invitations.recipient_email
  --    em convites abertos (não resgatados e não revogados)
  (
    select count(distinct (m.church_id, m.id))::bigint
    from app_private.members as m
    join open_invitations as oi
      on oi.church_id = m.church_id
     and oi.member_id = m.id
    where lower(btrim(coalesce(m.contact_email, ''))) <> oi.norm_recipient_email
  ) as members_with_contact_diverging_from_open_invitation,

  -- 4. Convites abertos para membros que já possuem algum registro em church_access
  (
    select count(*)::bigint
    from open_invitations as oi
    where exists (
      select 1
      from app_private.church_access as ca
      where ca.church_id = oi.church_id
        and ca.member_id = oi.member_id
    )
  ) as open_invitations_with_existing_church_access,

  -- 5. Membros ativos sem convite resgatado que ficariam com email_locked = true
  --    pelo predicado estrito de 5 condições da migration 031
  (
    select count(*)::bigint
    from app_private.members as m
    where m.status = 'active'
      and not exists (
        select 1
        from app_private.access_invitations as ai
        where ai.church_id = m.church_id
          and ai.member_id = m.id
          and ai.redeemed_at is not null
      )
      and (
        exists (
          select 1
          from app_private.church_access as ca
          where ca.church_id = m.church_id
            and ca.member_id = m.id
        )
        or (
          m.contact_email is not null
          and btrim(m.contact_email) <> ''
          and exists (
            select 1
            from active_auth_emails as ae
            where ae.norm_email = lower(btrim(m.contact_email))
          )
        )
        or exists (
          select 1
          from open_invitations as oi
          join active_auth_emails as ae
            on ae.norm_email = oi.norm_recipient_email
          where oi.church_id = m.church_id
            and oi.member_id = m.id
        )
        or exists (
          select 1
          from open_invitations as oi
          where oi.church_id = m.church_id
            and oi.member_id = m.id
            and lower(btrim(coalesce(m.contact_email, ''))) <> oi.norm_recipient_email
        )
      )
  ) as unredeemed_active_members_locked_by_p0026_guard;
