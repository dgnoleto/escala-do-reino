-- =============================================================================
-- PREFLIGHT AGREGADO E SOMENTE LEITURA — Migration 031 (Issue #147 / #164)
-- Revisão corretiva 5 — somente edição de nome de membro (sem alteração de
-- e-mail nem de convites).
-- =============================================================================
-- 1. ESTRITAMENTE SOMENTE LEITURA (funciona inclusive sob TRANSACTION READ ONLY)
--    e retorna apenas contagens agregadas e indicadores de catálogo (sem PII,
--    sem e-mails, sem nomes e sem UUIDs individuais).
-- 2. EXECUTÁVEL ANTES E DEPOIS DA INSTALAÇÃO DA MIGRAÇÃO 031:
--    - Confere presença da baseline exigida pela 031:
--        * trigger `members_touch_updated_at` e função `app_private.touch_member_updated_at()`
--        * função `public.list_church_members_admin(uuid,text,integer,integer)`
--        * estado da assinatura de `public.update_church_member_admin`
--    - Informa contagens agregadas de membros ativos/inativos e administradores
--      ativos elegíveis.
-- 3. NÃO extrapolar contagem do banco de teste (yshmtmjqwwsjrclhaqaf)
--    para o banco piloto (jvpctgqudvjealzileib). Antes de qualquer aplicação
--    no piloto, executar este preflight sob autorização expressa do responsável.
-- =============================================================================

select
  case
    when to_regprocedure('public.update_church_member_admin(uuid,uuid,uuid,text,text)') is not null
      then 'POS_031_ASSINATURA_5_ARGS'
    when to_regprocedure('public.update_church_member_admin(uuid,uuid,uuid,text,text,text)') is not null
      then 'PRE_031_LEGADO_6_ARGS'
    else 'PRE_031_SEM_FUNCAO'
  end as preflight_stage,

  (to_regprocedure('app_private.touch_member_updated_at()') is not null) as has_monotonic_trigger_fn,

  exists (
    select 1
    from pg_trigger tg
    where tg.tgrelid = 'app_private.members'::regclass
      and tg.tgname = 'members_touch_updated_at'
      and tg.tgenabled = 'O'
      and not tg.tgisinternal
  ) as has_active_monotonic_trigger,

  (to_regprocedure('public.list_church_members_admin(uuid,text,integer,integer)') is not null) as has_list_members_admin_rpc,

  (
    select count(*)::bigint
    from app_private.members m
    where m.status = 'active'
  ) as active_members_count,

  (
    select count(*)::bigint
    from app_private.members m
    where m.status = 'inactive'
  ) as inactive_members_count,

  (
    select count(*)::bigint
    from app_private.church_access ca
    join app_private.churches c on c.id = ca.church_id
    join app_private.members m on m.church_id = ca.church_id and m.id = ca.member_id
    where ca.is_admin = true
      and ca.status = 'active'
      and ca.onboarding_completed_at is not null
      and c.status = 'active'
      and m.status = 'active'
  ) as active_church_admins_count;
