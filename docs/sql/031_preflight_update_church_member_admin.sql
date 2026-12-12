-- =============================================================================
-- PREFLIGHT AGREGADO E SOMENTE LEITURA — Migration 031 (Issue #147)
-- Revisão corretiva 3 — pós-revisão completa do Codex (12/12/2026)
-- =============================================================================
-- 1. Esta consulta é ESTRITAMENTE SOMENTE LEITURA e retorna apenas contagens
--    agregadas (sem PII, sem e-mails, sem nomes e sem UUIDs individuais).
-- 2. NÃO extrapolar contagem zero no banco de teste (yshmtmjqwwsjrclhaqaf)
--    para o banco piloto (jvpctgqudvjealzileib). Antes de qualquer aplicação
--    no piloto, executar este preflight sob autorização expressa do responsável.
-- 3. Mesmo que qualquer contagem de impacto abaixo seja > 0 em produção/piloto,
--    a migration 031 aplica P0026 (e email_locked = true na listagem) usando
--    exatamente o mesmo predicado de 5 condições.
-- 4. Alinhamento com a RPC (Parte C, Achado #1): os contadores de impacto de
--    divergência aplicam a MESMA condição de não nulidade da RPC
--    (`m.contact_email is not null and btrim(m.contact_email) <> ''`).
--    Contato cadastral NULL NÃO é contado como divergência nem gera P0026;
--    a contagem informativa ampla fica separada e rotulada explicitamente como
--    diagnóstico (`diagnostic_open_invitations_without_contact_email`).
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
  -- [IMPACTO P0026] 1. Convites abertos cujo destinatário já possui conta ativa em auth.users
  (
    select count(*)::bigint
    from open_invitations as oi
    join active_auth_emails as ae
      on ae.norm_email = oi.norm_recipient_email
  ) as open_invitations_linked_to_auth_users,

  -- [IMPACTO P0026] 2. Membros ativos cujo contact_email não nulo possui conta ativa em auth.users,
  --                    mesmo sem vínculo ainda registrado em church_access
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

  -- [IMPACTO P0026] 3. Divergências reais entre members.contact_email (NÃO NULO) e
  --                    access_invitations.recipient_email em convites abertos
  --                    (mesmo predicado de não nulidade da RPC update_church_member_admin)
  (
    select count(distinct (m.church_id, m.id))::bigint
    from app_private.members as m
    join open_invitations as oi
      on oi.church_id = m.church_id
     and oi.member_id = m.id
    where m.contact_email is not null
      and btrim(m.contact_email) <> ''
      and lower(btrim(m.contact_email)) <> oi.norm_recipient_email
  ) as members_with_contact_diverging_from_open_invitation,

  -- [IMPACTO P0026] 4. Convites abertos para membros que já possuem algum registro em church_access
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

  -- [IMPACTO P0026] 5. Membros ativos sem convite resgatado que ficam com email_locked = true / P0026
  --                    pelo predicado exato de 5 condições da migration 031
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
        or (
          m.contact_email is not null
          and btrim(m.contact_email) <> ''
          and exists (
            select 1
            from open_invitations as oi
            where oi.church_id = m.church_id
              and oi.member_id = m.id
              and lower(btrim(m.contact_email)) <> oi.norm_recipient_email
          )
        )
      )
  ) as unredeemed_active_members_locked_by_p0026_guard,

  -- [DIAGNÓSTICO AMPLO — NÃO BLOQUEIA P0026]
  -- Membros ativos com convite aberto e contact_email NULL (estado normal pré-031;
  -- NÃO representa divergência nem ativa P0026).
  (
    select count(distinct (m.church_id, m.id))::bigint
    from app_private.members as m
    join open_invitations as oi
      on oi.church_id = m.church_id
     and oi.member_id = m.id
    where m.status = 'active'
      and (m.contact_email is null or btrim(m.contact_email) = '')
  ) as diagnostic_open_invitations_without_contact_email;
