-- =============================================================================
-- CONCORRÊNCIA DE CONVITES 031 — VARIANTE 2 (EDIÇÃO x REEMISSÃO) — SESSÃO B
-- Issue #147 (PR #155) — Revisão corretiva 6 (Parte D, 12/12/2026)
-- =============================================================================
-- Executa update_church_member_admin como admin2 (papel efetivo 'authenticated')
-- concorrentemente com a reemissão (Sessão A); após COMMIT de A, o convite v2
-- ('reemissao.v2@exemplo.com') diverge de contact_email ('reemissao.v1@exemplo.com'),
-- e B deve falhar obrigatoriamente com P0026 preservando v2 e a versão do membro.
-- =============================================================================

\set ON_ERROR_STOP on
set application_name = 'escala_conc_031_inv_reissue_b';

begin isolation level read committed;
do $$
declare
  v_church_id uuid := '00000000-0000-4000-8313-000000000001';
  v_admin2_uid uuid := '00000000-0000-4000-8313-000000000012';
  v_target_mid uuid := '00000000-0000-4000-8313-000000000031';
  v_ver0 text;
  v_eff_role text;
  v_sqlstate text;
  v_msg text;
  v_member record;
  v_open_recipient text;
  v_revoked_count integer;
  v_access_count integer;
  v_receipt_edit integer;
  v_receipt_issue integer;
  v_auth_count integer;
begin
  select to_char(updated_at at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US"Z"')
    into v_ver0
  from app_private.members where id = v_target_mid;

  perform set_config('request.jwt.claim.sub', v_admin2_uid::text, true);
  perform set_config('request.jwt.claim.role', 'authenticated', true);
  execute 'set local role authenticated';
  v_eff_role := current_user;

  begin
    perform * from public.update_church_member_admin(
      p_church_id => v_church_id,
      p_command_id => '00000000-0000-4000-8313-000000000902'::uuid,
      p_member_id => v_target_mid,
      p_display_name => 'Alvo Reemissao B',
      p_email => 'edicao.b@exemplo.com',
      p_expected_updated_at => v_ver0
    );
    execute 'reset role';
    raise exception 'FALHA: Sessao B alterou e-mail apesar da reemissão divergente!';
  exception when others then
    v_sqlstate := sqlstate;
    v_msg := sqlerrm;
    execute 'reset role';
    if v_sqlstate <> 'P0026' then
      raise exception 'FALHA: Sessao B esperava P0026 após reemissão, obtido % (%).', v_sqlstate, v_msg;
    end if;
  end;

  -- Conferência integral dos invariantes finais da Variante 2
  select display_name, contact_email, to_char(updated_at at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US"Z"') as ver_now
    into v_member
  from app_private.members where id = v_target_mid;

  select recipient_email into v_open_recipient
  from app_private.access_invitations
  where church_id = v_church_id and member_id = v_target_mid and revoked_at is null and redeemed_at is null;

  select count(*) into v_revoked_count from app_private.access_invitations where church_id = v_church_id and member_id = v_target_mid and revoked_at is not null;
  select count(*) into v_access_count from app_private.church_access where church_id = v_church_id and member_id = v_target_mid;
  select count(*) into v_receipt_edit from app_private.command_receipts where church_id = v_church_id and action = 'update_church_member_admin';
  select count(*) into v_receipt_issue from app_private.command_receipts where church_id = v_church_id and action = 'issue_invitation';
  select count(*) into v_auth_count from auth.users where email like 'inv2.%' or email in ('reemissao.v1@exemplo.com', 'reemissao.v2@exemplo.com', 'edicao.b@exemplo.com');

  if v_member.display_name <> 'Alvo Reemissao 031' or v_member.contact_email <> 'reemissao.v1@exemplo.com' or v_member.ver_now <> v_ver0 then
    raise exception 'FALHA INVARIANTE MEMBRO V2: name=% contact=% ver=% (esperado %)', v_member.display_name, v_member.contact_email, v_member.ver_now, v_ver0;
  end if;
  if v_open_recipient <> 'reemissao.v2@exemplo.com' or v_revoked_count <> 1 or v_access_count <> 0 or v_receipt_edit <> 0 or v_receipt_issue <> 2 or v_auth_count <> 2 then
    raise exception 'FALHA INVARIANTE CONTAGENS V2: open=% revoked=% access=% edit_rec=% issue_rec=% auth=%',
      v_open_recipient, v_revoked_count, v_access_count, v_receipt_edit, v_receipt_issue, v_auth_count;
  end if;

  raise notice 'PASS_INV_REISSUE_B_P0026 role=% sqlstate=% open_invite=% revoked_prev=1 member_ver_preserved=true receipts_edit=0 receipts_issue=2 auth_users_intact=2',
    v_eff_role, v_sqlstate, v_open_recipient;
end;
$$;
rollback;
