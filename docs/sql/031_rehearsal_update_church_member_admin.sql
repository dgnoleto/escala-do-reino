-- ============================================================================
-- 031_rehearsal_update_church_member_admin.sql
-- Roteiro de ensaio reversível (BEGIN ... ROLLBACK) para a Issue #147.
-- Respeita todas as constraints (granted_by_user_id, expiração 72h) e cobre:
--   - Recusa uniforme 42501 (não-admin, igreja inexistente)
--   - Precondição de versão obrigatória (22004) e concorrência (P0019)
--   - Edição pré-resgate (sem tocar em auth.users)
--   - E-mail em branco = sem alteração
--   - Trava P0026 após resgate e quando já existir auth.users associado
--   - Recibo sem e-mail em texto puro
--   - Replay idempotente para admin vigente e recusa 42501 após revogação
-- ============================================================================

begin;

do $$
declare
  v_church_id uuid := gen_random_uuid();
  v_admin_user uuid := gen_random_uuid();
  v_admin_member uuid := gen_random_uuid();
  v_redeemed_user uuid := gen_random_uuid();
  v_redeemed_member uuid := gen_random_uuid();
  v_unredeemed_member uuid := gen_random_uuid();
  v_auth_collision_user uuid := gen_random_uuid();
  v_auth_collision_member uuid := gen_random_uuid();
  v_now timestamptz := clock_timestamp();
  v_ver text;
  v_ver_after text;
  v_ver_redeemed text;
  v_ver_collision text;
  v_cmd_replay uuid := gen_random_uuid();
  v_sqlstate text;
  v_msg text;
  v_res record;
  v_audit_count int;
  v_invite_email text;
begin
  insert into auth.users (id, email, email_confirmed_at, raw_app_meta_data, raw_user_meta_data, aud, role)
  values
    (v_admin_user, 'ensaio147.admin@exemplo.com', v_now, '{}'::jsonb, '{}'::jsonb, 'authenticated', 'authenticated'),
    (v_redeemed_user, 'ensaio147.resgatado@exemplo.com', v_now, '{}'::jsonb, '{}'::jsonb, 'authenticated', 'authenticated'),
    (v_auth_collision_user, 'ensaio147.jaconta@exemplo.com', v_now, '{}'::jsonb, '{}'::jsonb, 'authenticated', 'authenticated');

  insert into app_private.churches (id, name, timezone, status, created_by_user_id)
  values (v_church_id, 'Igreja Ensaio 147', 'America/Sao_Paulo', 'active', v_admin_user);

  insert into app_private.members (id, church_id, display_name, contact_email, status, created_by_user_id)
  values
    (v_admin_member, v_church_id, 'Admin Ensaio 147', null, 'active', v_admin_user),
    (v_redeemed_member, v_church_id, 'Membro Resgatado', null, 'active', v_admin_user),
    (v_unredeemed_member, v_church_id, 'Membro Pendente', 'pendente.antigo@exemplo.com', 'active', v_admin_user),
    (v_auth_collision_member, v_church_id, 'Membro Com Conta Auth', 'ensaio147.jaconta@exemplo.com', 'active', v_admin_user);

  insert into app_private.church_access (
    church_id, user_id, member_id, is_admin, status, onboarding_completed_at, granted_by_user_id, granted_at
  ) values
    (v_church_id, v_admin_user, v_admin_member, true, 'active', v_now, v_admin_user, v_now),
    (v_church_id, v_redeemed_user, v_redeemed_member, false, 'active', v_now, v_admin_user, v_now);

  -- Convite resgatado (validade exata de 72 horas conforme access_invitations_expiration)
  insert into app_private.access_invitations (
    church_id, member_id, recipient_email, token_digest, issued_by_user_id, issued_at, expires_at, redeemed_by_user_id, redeemed_at
  ) values (
    v_church_id, v_redeemed_member, 'ensaio147.resgatado@exemplo.com', pg_catalog.sha256('tok147_1'::bytea),
    v_admin_user, v_now, v_now + interval '72 hours', v_redeemed_user, v_now
  );

  -- Convite pendente (não resgatado, validade 72 horas)
  insert into app_private.access_invitations (
    church_id, member_id, recipient_email, token_digest, issued_by_user_id, issued_at, expires_at
  ) values (
    v_church_id, v_unredeemed_member, 'pendente.antigo@exemplo.com', pg_catalog.sha256('tok147_2'::bytea),
    v_admin_user, v_now, v_now + interval '72 hours'
  );

  -- Convite pendente cujo e-mail já existe em auth.users
  insert into app_private.access_invitations (
    church_id, member_id, recipient_email, token_digest, issued_by_user_id, issued_at, expires_at
  ) values (
    v_church_id, v_auth_collision_member, 'ensaio147.jaconta@exemplo.com', pg_catalog.sha256('tok147_3'::bytea),
    v_admin_user, v_now, v_now + interval '72 hours'
  );

  select to_char(updated_at at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US"Z"')
    into v_ver from app_private.members where id = v_unredeemed_member;
  select to_char(updated_at at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US"Z"')
    into v_ver_redeemed from app_private.members where id = v_redeemed_member;
  select to_char(updated_at at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US"Z"')
    into v_ver_collision from app_private.members where id = v_auth_collision_member;

  -- 1. Não-admin tenta editar -> 42501 uniforme
  perform set_config('request.jwt.claim.sub', v_redeemed_user::text, true);
  perform set_config('role', 'authenticated', true);
  begin
    perform * from public.update_church_member_admin(v_church_id, gen_random_uuid(), v_unredeemed_member, 'Indevido', null, v_ver);
    raise exception 'ERRO: não-admin conseguiu editar membro!';
  exception when others then
    get stacked diagnostics v_sqlstate = returned_sqlstate, v_msg = message_text;
    if v_sqlstate <> '42501' or v_msg <> 'Acesso administrativo não autorizado nesta igreja.' then
      raise exception 'Recusa não uniforme para não-admin: % / %', v_sqlstate, v_msg;
    end if;
  end;

  -- 2. Igreja inexistente -> mesma recusa externa 42501
  perform set_config('request.jwt.claim.sub', v_admin_user::text, true);
  begin
    perform * from public.update_church_member_admin(gen_random_uuid(), gen_random_uuid(), v_unredeemed_member, 'Indevido', null, v_ver);
    raise exception 'ERRO: aceitou igreja inexistente!';
  exception when others then
    get stacked diagnostics v_sqlstate = returned_sqlstate, v_msg = message_text;
    if v_sqlstate <> '42501' or v_msg <> 'Acesso administrativo não autorizado nesta igreja.' then
      raise exception 'Recusa não uniforme para igreja inexistente: % / %', v_sqlstate, v_msg;
    end if;
  end;

  -- 3. Precondição de versão ausente -> 22004
  begin
    perform * from public.update_church_member_admin(v_church_id, gen_random_uuid(), v_unredeemed_member, 'Sem Versão', null, null);
    raise exception 'ERRO: aceitou chamada sem p_expected_updated_at!';
  exception when others then
    get stacked diagnostics v_sqlstate = returned_sqlstate;
    if v_sqlstate <> '22004' then
      raise exception 'Esperado 22004 sem p_expected_updated_at, obtido %', v_sqlstate;
    end if;
  end;

  -- 4. Admin edita nome e e-mail pré-resgate (recibo NÃO deve conter e-mail em texto puro)
  select * into v_res
  from public.update_church_member_admin(
    v_church_id,
    v_cmd_replay,
    v_unredeemed_member,
    'Membro Pendente Editado',
    'pendente.novo@exemplo.com',
    v_ver
  );
  if v_res.result_payload ? 'email' then
    raise exception 'ERRO: recibo não pode armazenar e-mail em texto puro!';
  end if;
  if v_res.result_payload->>'display_name' <> 'Membro Pendente Editado'
     or (v_res.result_payload->>'email_changed')::boolean <> true then
    raise exception 'Payload divergente na edição pré-resgate: %', v_res.result_payload;
  end if;
  v_ver_after := v_res.result_payload->>'updated_at';

  -- 5. Concorrência: versão antiga (v_ver) agora deve falhar com P0019
  begin
    perform * from public.update_church_member_admin(
      v_church_id, gen_random_uuid(), v_unredeemed_member, 'Conflito', null, v_ver
    );
    raise exception 'ERRO: aceitou versão obsoleta!';
  exception when others then
    get stacked diagnostics v_sqlstate = returned_sqlstate;
    if v_sqlstate <> 'P0019' then
      raise exception 'Esperado P0019 em conflito de versão, obtido %', v_sqlstate;
    end if;
  end;

  -- 6. E-mail em branco significa "sem alteração" (mantém pendente.novo@exemplo.com)
  select * into v_res
  from public.update_church_member_admin(
    v_church_id, gen_random_uuid(), v_unredeemed_member, 'Membro Pendente Mantendo Email', '   ', v_ver_after
  );
  if (v_res.result_payload->>'email_changed')::boolean <> false then
    raise exception 'E-mail em branco não deveria sinalizar alteração.';
  end if;

  -- 7. Trava P0026 para convite resgatado
  begin
    perform * from public.update_church_member_admin(
      v_church_id, gen_random_uuid(), v_redeemed_member, 'Resgatado', 'bloqueado@exemplo.com', v_ver_redeemed
    );
    raise exception 'ERRO: permitiu trocar e-mail após resgate!';
  exception when others then
    get stacked diagnostics v_sqlstate = returned_sqlstate;
    if v_sqlstate <> 'P0026' then
      raise exception 'Esperado P0026 após resgate, obtido %', v_sqlstate;
    end if;
  end;

  -- 8. Trava P0026 quando existe registro em auth.users mesmo com convite não resgatado
  begin
    perform * from public.update_church_member_admin(
      v_church_id, gen_random_uuid(), v_auth_collision_member, 'Colisão Auth', 'outro@exemplo.com', v_ver_collision
    );
    raise exception 'ERRO: permitiu trocar e-mail com conta auth.users existente!';
  exception when others then
    get stacked diagnostics v_sqlstate = returned_sqlstate;
    if v_sqlstate <> 'P0026' then
      raise exception 'Esperado P0026 com conta auth.users existente, obtido %', v_sqlstate;
    end if;
  end;

  -- 9. Replay idempotente para admin vigente
  select * into v_res
  from public.update_church_member_admin(
    v_church_id, v_cmd_replay, v_unredeemed_member, 'Membro Pendente Editado', 'pendente.novo@exemplo.com', v_ver
  );
  if v_res.command_id <> v_cmd_replay then
    raise exception 'Replay idempotente falhou para admin vigente.';
  end if;

  -- 10. Replay após revogação da autoridade administrativa -> 42501
  reset role;
  update app_private.church_access
  set is_admin = false
  where church_id = v_church_id and user_id = v_admin_user;

  perform set_config('request.jwt.claim.sub', v_admin_user::text, true);
  perform set_config('role', 'authenticated', true);
  begin
    perform * from public.update_church_member_admin(
      v_church_id, v_cmd_replay, v_unredeemed_member, 'Membro Pendente Editado', 'pendente.novo@exemplo.com', v_ver
    );
    raise exception 'ERRO: replay aceito após revogação de admin!';
  exception when others then
    get stacked diagnostics v_sqlstate = returned_sqlstate;
    if v_sqlstate <> '42501' then
      raise exception 'Esperado 42501 no replay após revogação, obtido %', v_sqlstate;
    end if;
  end;

  -- 11. Verifica que o convite pendente recebeu o novo e-mail e auditoria gravou 2 edições
  reset role;
  select recipient_email into v_invite_email
  from app_private.access_invitations
  where church_id = v_church_id and member_id = v_unredeemed_member;
  if v_invite_email <> 'pendente.novo@exemplo.com' then
    raise exception 'Convite pendente não foi atualizado: %', v_invite_email;
  end if;

  select count(*) into v_audit_count
  from app_private.audit_entries
  where church_id = v_church_id and action = 'update_church_member_admin';
  if v_audit_count <> 2 then
    raise exception 'Esperadas 2 entradas de auditoria, obtidas %', v_audit_count;
  end if;

  raise notice 'ENSAIO 031 (#147) APROVADO COM SUCESSO!';
end;
$$;

rollback;
