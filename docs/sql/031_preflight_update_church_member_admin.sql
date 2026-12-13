-- =============================================================================
-- PREFLIGHT AGREGADO E SOMENTE LEITURA — Migration 031 (Issue #147)
-- Revisão corretiva 4 — pós-3ª rodada do Codex (12/12/2026)
-- =============================================================================
-- 1. ESTRITAMENTE SOMENTE LEITURA (funciona inclusive sob TRANSACTION READ ONLY)
--    e retorna apenas contagens agregadas (sem PII, sem e-mails, sem nomes e
--    sem UUIDs individuais).
-- 2. EXECUTÁVEL ANTES E DEPOIS DA INSTALAÇÃO DA MIGRAÇÃO 031:
--    - Usa `to_jsonb(m)->>'contact_email'` para ler o contato cadastral sem
--      falhar quando a coluna `app_private.members.contact_email` ainda não
--      existe (estado PRÉ-031).
--    - Informa o estado detectado na coluna `preflight_stage`:
--        * 'PRE_031_SEM_CONTACT_EMAIL'  -> antes da 031 (contagens exclusivas
--          de contact_email retornam NULL para não confundir "indisponível"
--          com zero).
--        * 'POS_031_COM_CONTACT_EMAIL'  -> após a 031 (todas as contagens de
--          impacto e diagnóstico são calculadas com o predicado completo).
-- 3. SEPARAÇÃO EXPLÍCITA DE COLUNAS POR ESTADO:
--    - [PRÉ e PÓS-031 | IMPACTO P0026]:
--        * open_invitations_linked_to_auth_users
--        * open_invitations_with_existing_church_access
--        * unredeemed_active_members_locked_by_p0026_guard
--    - [SOMENTE PÓS-031 | IMPACTO P0026 — NULL em PRÉ-031]:
--        * active_members_contact_linked_to_auth_without_access
--        * members_with_contact_diverging_from_open_invitation
--    - [PRÉ e PÓS-031 | DIAGNÓSTICO AMPLO — NÃO BLOQUEIA P0026]:
--        * diagnostic_open_invitations_without_contact_email
-- 4. NÃO extrapolar contagem zero no banco de teste (yshmtmjqwwsjrclhaqaf)
--    para o banco piloto (jvpctgqudvjealzileib). Antes de qualquer aplicação
--    no piloto, executar este preflight sob autorização expressa do responsável.
-- =============================================================================

with schema_state as (
  select exists (
    select 1
    from information_schema.columns as cols
    where cols.table_schema = 'app_private'
      and cols.table_name = 'members'
      and cols.column_name = 'contact_email'
  ) as has_contact_email_col
),
members_projected as (
  select
    m.id,
    m.church_id,
    m.status,
    case
      when ss.has_contact_email_col then nullif(btrim(to_jsonb(m)->>'contact_email'), '')
      else null::text
    end as contact_email_clean
  from app_private.members as m
  cross join schema_state as ss
),
open_invitations as (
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
  -- Identificação explícita do estado do esquema
  case
    when ss.has_contact_email_col then 'POS_031_COM_CONTACT_EMAIL'
    else 'PRE_031_SEM_CONTACT_EMAIL'
  end as preflight_stage,
  ss.has_contact_email_col as contact_email_available,

  -- [PRÉ e PÓS-031 | IMPACTO P0026] 1. Convites abertos cujo destinatário já possui conta ativa em auth.users
  (
    select count(*)::bigint
    from open_invitations as oi
    join active_auth_emails as ae
      on ae.norm_email = oi.norm_recipient_email
  ) as open_invitations_linked_to_auth_users,

  -- [PRÉ e PÓS-031 | IMPACTO P0026] 2. Convites abertos para membros que já possuem registro em church_access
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

  -- [SOMENTE PÓS-031 | IMPACTO P0026 — NULL antes da 031] 3. Membros ativos cujo contact_email não nulo possui conta ativa em auth.users sem vínculo em church_access
  case
    when ss.has_contact_email_col then (
      select count(*)::bigint
      from members_projected as mp
      join active_auth_emails as ae
        on ae.norm_email = lower(mp.contact_email_clean)
      where mp.status = 'active'
        and mp.contact_email_clean is not null
        and not exists (
          select 1
          from app_private.church_access as ca
          where ca.church_id = mp.church_id
            and ca.member_id = mp.id
        )
    )
    else null::bigint
  end as active_members_contact_linked_to_auth_without_access,

  -- [SOMENTE PÓS-031 | IMPACTO P0026 — NULL antes da 031] 4. Divergências reais entre contact_email não nulo e recipient_email de convite aberto
  case
    when ss.has_contact_email_col then (
      select count(distinct (mp.church_id, mp.id))::bigint
      from members_projected as mp
      join open_invitations as oi
        on oi.church_id = mp.church_id
       and oi.member_id = mp.id
      where mp.contact_email_clean is not null
        and lower(mp.contact_email_clean) <> oi.norm_recipient_email
    )
    else null::bigint
  end as members_with_contact_diverging_from_open_invitation,

  -- [PRÉ e PÓS-031 | IMPACTO P0026] 5. Membros ativos sem convite resgatado que ficam com email_locked = true / P0026
  -- (Em PRÉ-031 avalia as condições já existentes: vínculo church_access ou convite aberto ligado a auth.users;
  --  em PÓS-031 avalia integralmente as 5 condições, incluindo contact_email.)
  (
    select count(*)::bigint
    from members_projected as mp
    where mp.status = 'active'
      and not exists (
        select 1
        from app_private.access_invitations as ai
        where ai.church_id = mp.church_id
          and ai.member_id = mp.id
          and ai.redeemed_at is not null
      )
      and (
        exists (
          select 1
          from app_private.church_access as ca
          where ca.church_id = mp.church_id
            and ca.member_id = mp.id
        )
        or (
          mp.contact_email_clean is not null
          and exists (
            select 1
            from active_auth_emails as ae
            where ae.norm_email = lower(mp.contact_email_clean)
          )
        )
        or exists (
          select 1
          from open_invitations as oi
          join active_auth_emails as ae
            on ae.norm_email = oi.norm_recipient_email
          where oi.church_id = mp.church_id
            and oi.member_id = mp.id
        )
        or (
          mp.contact_email_clean is not null
          and exists (
            select 1
            from open_invitations as oi
            where oi.church_id = mp.church_id
              and oi.member_id = mp.id
              and lower(mp.contact_email_clean) <> oi.norm_recipient_email
          )
        )
      )
  ) as unredeemed_active_members_locked_by_p0026_guard,

  -- [PRÉ e PÓS-031 | DIAGNÓSTICO AMPLO — NÃO BLOQUEIA P0026]
  -- Membros ativos com convite aberto e sem contact_email preenchido (estado normal pré-031).
  (
    select count(distinct (mp.church_id, mp.id))::bigint
    from members_projected as mp
    join open_invitations as oi
      on oi.church_id = mp.church_id
     and oi.member_id = mp.id
    where mp.status = 'active'
      and mp.contact_email_clean is null
  ) as diagnostic_open_invitations_without_contact_email
from schema_state as ss;
