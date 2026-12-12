-- =============================================================================
-- CONCORRÊNCIA DE CONVITES 031 — VARIANTE 3 (EDIÇÃO x RESGATE) — SESSÃO B
-- Issue #147 (PR #155) — Revisão corretiva 6 (Parte D, 12/12/2026)
-- =============================================================================
-- Executa update_church_member_admin como admin1 (papel efetivo 'authenticated')
-- concorrentemente com o resgate (Sessão A); após COMMIT de A, o convite está
-- resgatado e o vínculo em church_access existe -> B deve falhar com P0026 e
-- auth.users, resgate, vínculo e versão do membro permanecem intactos.
-- =============================================================================

\set ON_ERROR_STOP on
set application_name = 'escala_conc_031_inv_redeem_b';

begin isolation level read committed;
do $$
declare
  v_church_id uuid := '00000000-0000-4000-8314-000000000001';
  v_admin1_uid uuid := '00000000-0000-4000-8314-000000000011';
  v_invitee_uid uuid := '00000000-0000-4000-8314-000000000013';
  v_target_mid uuid := '00000000-0000-4000-8314-000000000031';
  v_ver0 text;
  v_eff_role text;
  v_sqlstate text;
  v_msg text;
  v_member record;
  v_inv record;
  v_access record;
  v_auth_email text;
  v_receipt_edit integer;
  v_receipt_redeem integer;
  v_receipt_issue integer;
begin
  select to_char(updated_at at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US"Z"')
    into v_ver0
  from app_private.members where id = v_target_mid;

  perform set_config('request.jwt.claim.sub', v_admin1_uid::text, true);
  perform set_config('request.jwt.claim.role', 'authenticated', true);
  execute 'set local role authenticated';
  v_eff_role := current_user;

  begin
    perform * from public.update_church_member_admin(
      p_church_id => v_church_id,
      p_command_id => '00000000-0000-4000-8314-000000000902'::uuid,
      p_member_id => v_target_mid,
      p_display_name => 'Alvo Resgate Edit B',
      p_email => 'troca.pos.resgate@exemplo.com',
      p_expected_updated_at => v_ver0
    );
    execute 'reset role';
    raise exception 'FALHA: Sessao B alterou e-mail após resgate concorrente!';
  exception when others then
    v_sqlstate := sqlstate;
    v_msg := sqlerrm;
    execute 'reset role';
    if v_sqlstate <> 'P0026' then
      raise exception 'FALHA: Sessao B esperava P0026 após resgate, obtido % (%).', v_sqlstate, v_msg;
    end if;
  end;

  -- Conferência integral dos invariantes finais da Variante 3
  select display_name, contact_email, to_char(updated_at at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US"Z"') as ver_now
    into v_member
  from app_private.members where id = v_target_mid;

  select recipient_email, redeemed_at, redeemed_by_user_id
    into v_inv
  from app_private.access_invitations
  where church_id = v_church_id and member_id = v_target_mid;

  select user_id, status, onboarding_completed_at
    into v_access
  from app_private.church_access
  where church_id = v_church_id and member_id = v_target_mid;

  select email into v_auth_email from auth.users where id = v_invitee_uid;
  select count(*) into v_receipt_edit from app_private.command_receipts where church_id = v_church_id and action = 'update_church_member_admin';
  select count(*) into v_receipt_redeem from app_private.command_receipts where church_id = v_church_id and action = 'redeem_confirm_name';
  select count(*) into v_receipt_issue from app_private.command_receipts where church_id = v_church_id and action = 'issue_invitation';

  if v_member.display_name <> 'Alvo Resgate 031' or v_member.contact_email is not null or v_member.ver_now <> v_ver0 then
    raise exception 'FALHA INVARIANTE MEMBRO V3: name=% contact=% ver=% (esperado %)', v_member.display_name, v_member.contact_email, v_member.ver_now, v_ver0;
  end if;
  if v_inv.recipient_email <> 'convidado.resgate@exemplo.com' or v_inv.redeemed_at is null or v_inv.redeemed_by_user_id <> v_invitee_uid then
    raise exception 'FALHA INVARIANTE CONVITE V3: recipient=% redeemed=% by=%', v_inv.recipient_email, v_inv.redeemed_at, v_inv.redeemed_by_user_id;
  end if;
  if v_access.user_id <> v_invitee_uid or v_access.status <> 'active' or v_access.onboarding_completed_at is null then
    raise exception 'FALHA INVARIANTE VINCULO V3: uid=% status=% onb=%', v_access.user_id, v_access.status, v_access.onboarding_completed_at;
  end if;
  if v_auth_email <> 'convidado.resgate@exemplo.com' or v_receipt_edit <> 0 or v_receipt_redeem <> 1 or v_receipt_issue <> 1 then
    raise exception 'FALHA INVARIANTE AUTH/RECIBOS V3: auth=% edit_rec=% redeem_rec=% issue_rec=%', v_auth_email, v_receipt_edit, v_receipt_redeem, v_receipt_issue;
  end if;

  raise notice 'PASS_INV_REDEEM_B_P0026 role=% sqlstate=% invite_redeemed=true access_active=true member_ver_preserved=true receipts_edit=0 receipts_redeem=1 auth_email_intact=%',
    v_eff_role, v_sqlstate, v_auth_email;
end;
$$;
rollback;
