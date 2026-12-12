-- ============================================================================
-- 031_rollback_update_church_member_admin.sql
-- Reversão da migração 031 (Issue #147).
-- ATENÇÃO: após executar este rollback, reaplicar a definição anterior de
-- public.list_church_members_admin (docs/sql/018_manage_church_admin.sql).
-- ============================================================================

begin;

drop function if exists public.update_church_member_admin(uuid, uuid, uuid, text, text, text);
alter table app_private.members drop constraint if exists members_contact_email_valid;
alter table app_private.members drop column if exists contact_email;

commit;
