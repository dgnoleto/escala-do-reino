-- =============================================================================
-- CONCORRÊNCIA DE CONVITES 031 — VARIANTE 1 (EDIÇÃO x EMISSÃO) — SESSÃO B
-- Issue #147 (PR #155) — Revisão corretiva 6 (Parte D, 12/12/2026)
-- =============================================================================
-- Executa issue_church_invitation como admin2 (papel efetivo 'authenticated')
-- concorrentemente com a Sessão A (edição), bloqueia até COMMIT de A, emite o
-- convite após A commitar e confere todos os invariantes finais:
-- destinatário, estado de resgate, vínculo, versão do membro, recibos e
-- integridade intacta de auth.users.
-- =============================================================================

\set ON_ERROR_STOP on
set application_name = 'escala_conc_031_inv_issue_b';

begin isolation level read committed;
do $$
declare
  v_church_id uuid := '00000000-0000-4000-8312-000000000001';
  v_admin2_uid uuid := '00000000-0000-4000-8312-000000000012';
  v_target_mid uuid := '00000000-0000-4000-8312-000000000031';
  v_eff_role text;
  v_inv_id uuid;
  v_recipient text;
begin
  perform set_config('request.jwt.claim.sub', v_admin2_uid::text, true);
  perform set_config('request.jwt.claim.role', 'authenticated', true);
  execute 'set local role authenticated';
  v_eff_role := current_user;

  select i.invitation_id, i.recipient_email
    into v_inv_id, v_recipient
  from public.issue_church_invitation(
    p_command_id => '00000000-0000-4000-8312-000000000902'::uuid,
    p_church_id => v_church_id,
    p_member_id => v_target_mid,
    p_recipient_email => 'emissao.b@exemplo.com'
  ) as i;

  execute 'reset role';
  raise notice 'INV_ISSUE_B_EXECUTED role=% inv_id=% recipient=%', v_eff_role, v_inv_id, v_recipient;
end;
$$;
commit;

-- Conferência integral dos invariantes finais da Variante 1
do $$
declare
  v_church_id uuid := '00000000-0000-4000-8312-000000000001';
  v_target_mid uuid := '00000000-0000-4000-8312-000000000031';
  v_member record;
  v_inv record;
  v_access_count integer;
  v_receipt_edit integer;
  v_receipt_issue integer;
  v_auth_count integer;
begin
  select display_name, contact_email, created_at, updated_at
    into v_member
  from app_private.members where id = v_target_mid;

  select recipient_email, redeemed_at, revoked_at
    into v_inv
  from app_private.access_invitations
  where church_id = v_church_id and member_id = v_target_mid and revoked_at is null;

  select count(*) into v_access_count from app_private.church_access where church_id = v_church_id and member_id = v_target_mid;
  select count(*) into v_receipt_edit from app_private.command_receipts where church_id = v_church_id and action = 'update_church_member_admin';
  select count(*) into v_receipt_issue from app_private.command_receipts where church_id = v_church_id and action = 'issue_invitation';
  select count(*) into v_auth_count from auth.users where email like 'inv1.%' or email in ('orig.emissao@exemplo.com', 'editado.a@exemplo.com', 'emissao.b@exemplo.com');

  if v_member.display_name <> 'Alvo Emissao Editado A' or v_member.contact_email <> 'editado.a@exemplo.com' or v_member.updated_at <= v_member.created_at then
    raise exception 'FALHA INVARIANTE MEMBRO V1: name=% contact=% updated=% created=%', v_member.display_name, v_member.contact_email, v_member.updated_at, v_member.created_at;
  end if;
  if v_inv.recipient_email <> 'emissao.b@exemplo.com' or v_inv.redeemed_at is not null or v_inv.revoked_at is not null then
    raise exception 'FALHA INVARIANTE CONVITE V1: recipient=% redeemed=% revoked=%', v_inv.recipient_email, v_inv.redeemed_at, v_inv.revoked_at;
  end if;
  if v_access_count <> 0 or v_receipt_edit <> 1 or v_receipt_issue <> 1 or v_auth_count <> 2 then
    raise exception 'FALHA INVARIANTE CONTAGENS V1: access=% edit_rec=% issue_rec=% auth=%', v_access_count, v_receipt_edit, v_receipt_issue, v_auth_count;
  end if;

  raise notice 'PASS_INV_ISSUE_B_VERIFIED member_name=% contact=% invite_recipient=% redeemed=null access=0 receipts_edit=1 receipts_issue=1 auth_users_intact=2',
    v_member.display_name, v_member.contact_email, v_inv.recipient_email;
end;
$$;
