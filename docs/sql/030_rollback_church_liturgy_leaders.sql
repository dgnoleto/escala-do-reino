-- ============================================================================
-- 030_rollback_church_liturgy_leaders.sql
-- Script de reversão da migração 030 (Issue #150).
-- ATENÇÃO: antes de aplicar, confirmar que não há registros de produção
-- dependentes de app_private.church_liturgy_leaders e restaurar as versões
-- canônicas anteriores de create_church_event_edition (025), create_church_event
-- e assign_event_liturgy_leader (015/016).
-- ============================================================================

begin;

drop function if exists public.remove_church_liturgy_leader(uuid, uuid, uuid);
drop function if exists public.add_church_liturgy_leader(uuid, uuid, uuid);
drop function if exists public.list_church_liturgy_leaders(uuid);
drop table if exists app_private.church_liturgy_leaders;

-- Após este rollback, reaplicar as definições canônicas anteriores de:
--   - public.create_church_event_edition (docs/sql/025_event_planning_security_hardening.sql)
--   - public.create_church_event (docs/sql/015_liturgical_dependencies.sql / 016)
--   - public.assign_event_liturgy_leader (docs/sql/015_liturgical_dependencies.sql / 016)

commit;
