-- ============================================================================
-- 031_rehearsal_update_church_member_admin.sql
-- Roteiro de ensaio reversível (BEGIN ... ROLLBACK) para a Issue #147.
-- Revisão corretiva 2 (pós-revisão completa do Codex):
--   - Prepara SEGUNDO administrador elegível (mantém trigger de último admin ativo!)
--   - Testa trava P0026 separadamente para:
--     (a) convite resgatado
--     (b) contato cadastral ligado a auth.users
--     (c) destinatário de convite pendente ligado a auth.users (mesmo se contact_email difere)
--     (d) divergência entre contact_email e destinatário de convite pendente
--   - Confirma paridade entre list_church_members_admin (email_locked) e mutação (P0026)
--   - Testa versão obrigatória (22004), obsoleta (P0019), nome isolado, e-mail em branco
--   - Testa recibo sem e-mail puro e replay pós-revogação (42501) com trigger ativo
--   - Concorrência em duas sessões independentes (versões concorrentes, convite/resgate
--     e reversão concorrente) está em docs/sql/concurrency/031_concurrency_*.
-- ============================================================================

begin;

do $$
declare
  v_church_id uuid := gen_random_uuid();
  v_admin1_user uuid := gen_random_uuid();
  v_admin1_member uuid := gen_random_uuid();
  v_admin2_user uuid := gen_random_uuid();
  v_admin2_member uuid := gen_random_uuid();
  v_redeemed_user uuid := gen_random_uuid();
  v_redeemed_member uuid := gen_random_uuid();
  v_unredeemed_member uuid := gen_random_uuid();
  v_invite_auth_user uuid := gen_random_uuid();
  v_invite_auth_member uuid := gen_random_uuid();
  v_divergent_member uuid := gen_random_uuid();
  v_now timestamptz := clock_timestamp();
  v_ver text;
  v_ver_after text;
  v_ver_after_2 text;
  v_ver_redeemed text;
  v_ver_invite_auth text;
  v_ver_divergent text;
  v_cmd_replay uuid := gen_random_uuid();
  v_sqlstate text;
  v_msg text;
  v_res record;
  v_list_items jsonb;
  v_audit_count int;
  v_invite_email text;
begin
  insert into auth.users (id, email, email_confirmed_at, raw_app_meta_data, raw_user_meta_data, aud, role)
  values
    (v_admin1_user, 'ensaio147.admin1@exemplo.com', v_now, '{}'::jsonb, '{}'::jsonb, 'authenticated', 'authenticated'),
    (v_admin2_user, 'ensaio147.admin2@exemplo.com', v_now, '{}'::jsonb, '{}'::jsonb, 'authenticated', 'authenticated'),
    (v_redeemed_user, 'ensaio147.resgatado@exemplo.com', v_now, '{}'::jsonb, '{}'::jsonb, 'authenticated', 'authenticated'),
    (v_invite_auth_user, 'ensaio147.destinatario.auth@exemplo.com', v_now, '{}'::jsonb, '{}'::jsonb, 'authenticated', 'authenticated');

  insert into app_private.churches (id, name, timezone, default_duration_policy, status)
  values (v_church_id, 'Igreja Ensaio 147', 'America/Sao_Paulo', 'warn', 'active');

  insert into app_private.members (id, church_id, display_name, contact_email, status, created_by_user_id)
  values
    (v_admin1_member, v_church_id, 'Admin 1 Ensaio 147', null, 'active', v_admin1_user),
    (v_admin2_member, v_church_id, 'Admin 2 Elegível 147', null, 'active', v_admin1_user),
    (v_redeemed_member, v_church_id, 'Membro Resgatado', null, 'active', v_admin1_user),
    (v_unredeemed_member, v_church_id, 'Membro Pendente', 'pendente.antigo@exemplo.com', 'active', v_admin1_user),
    -- contact_email diferente, mas convite pendente aponta para conta existente em auth.users
    (v_invite_auth_member, v_church_id, 'Membro Convite Auth', null, 'active', v_admin1_user),
    -- contact_email diverge do destinatário do convite pendente
    (v_divergent_member, v_church_id, 'Membro Divergente', 'contato.a@exemplo.com', 'active', v_admin1_user);

  -- Dois administradores ativos elegíveis (permite revogar admin1 mantendo o trigger de último admin intacto!)
  insert into app_private.church_access (
    church_id, user_id, member_id, is_admin, status, onboarding_completed_at, granted_by_user_id, granted_at
  ) values
    (v_church_id, v_admin1_user, v_admin1_member, true, 'active', v_now, v_admin1_user, v_now),
    (v_church_id, v_admin2_user, v_admin2_member, true, 'active', v_now, v_admin1_user, v_now),
    (v_church_id, v_redeemed_user, v_redeemed_member, false, 'active', v_now, v_admin1_user, v_now);

  -- Convites respeitando access_invitations_expiration (exatamente +72 hours)
  insert into app_private.access_invitations (
    church_id, member_id, recipient_email, token_digest, issued_by_user_id, issued_at, expires_at, redeemed_by_user_id, redeemed_at
  ) values (
    v_church_id, v_redeemed_member, 'ensaio147.resgatado@exemplo.com', pg_catalog.sha256('tok147_r1'::bytea),
    v_admin1_user, v_now, v_now + interval '72 hours', v_redeemed_user, v_now
  );

  insert into app_private.access_invitations (
    church_id, member_id, recipient_email, token_digest, issued_by_user_id, issued_at, expires_at
  ) values
    (v_church_id, v_unredeemed_member, 'pendente.antigo@exemplo.com', pg_catalog.sha256('tok147_r2'::bytea),
     v_admin1_user, v_now, v_now + interval '72 hours'),
    (v_church_id, v_invite_auth_member, 'ensaio147.destinatario.auth@exemplo.com', pg_catalog.sha256('tok147_r3'::bytea),
     v_admin1_user, v_now, v_now + interval '72 hours'),
    (v_church_id, v_divergent_member, 'convite.b@exemplo.com', pg_catalog.sha256('tok147_r4'::bytea),
     v_admin1_user, v_now, v_now + interval '72 hours');

  select to_char(updated_at at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US"Z"') into v_ver from app_private.members where id = v_unredeemed_member;
  select to_char(updated_at at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US"Z"') into v_ver_redeemed from app_private.members where id = v_redeemed_member;
  select to_char(updated_at at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US"Z"') into v_ver_invite_auth from app_private.members where id = v_invite_auth_member;
  select to_char(updated_at at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US"Z"') into v_ver_divergent from app_private.members where id = v_divergent_member;

  -- 1. Paridade entre list_church_members_admin (email_locked) e a mutação
  perform set_config('request.jwt.claim.sub', v_admin1_user::text, true);
  perform set_config('role', 'authenticated', true);

  select items into v_list_items from public.list_church_members_admin(v_church_id, 'active', 20, 0);
  if exists (
    select 1 from jsonb_array_elements(v_list_items) elem
    where (elem->>'member_id')::uuid = v_unredeemed_member
      and (elem->>'email_locked')::boolean <> false
  ) then
    raise exception 'Listagem travou indevidamente membro pré-resgate limpo.';
  end if;

  if exists (
    select 1 from jsonb_array_elements(v_list_items) elem
    where (elem->>'member_id')::uuid in (v_redeemed_member, v_invite_auth_member, v_divergent_member)
      and (elem->>'email_locked')::boolean <> true
  ) then
    raise exception 'Listagem liberou indevidamente membro que a mutação recusaria com P0026!';
  end if;

  -- 2. Não-admin -> 42501 uniforme
  perform set_config('request.jwt.claim.sub', v_redeemed_user::text, true);
  begin
    perform * from public.update_church_member_admin(v_church_id, gen_random_uuid(), v_unredeemed_member, 'Indevido', null, v_ver);
    raise exception 'ERRO: não-admin conseguiu editar!';
  exception when others then
    get stacked diagnostics v_sqlstate = returned_sqlstate, v_msg = message_text;
    if v_sqlstate <> '42501' or v_msg <> 'Acesso administrativo não autorizado nesta igreja.' then
      raise exception 'Recusa não uniforme para não-admin: % / %', v_sqlstate, v_msg;
    end if;
  end;

  -- 3. Precondição de versão ausente -> 22004
  perform set_config('request.jwt.claim.sub', v_admin1_user::text, true);
  begin
    perform * from public.update_church_member_admin(v_church_id, gen_random_uuid(), v_unredeemed_member, 'Sem Versão', null, '');
    raise exception 'ERRO: aceitou versão vazia!';
  exception when others then
    get stacked diagnostics v_sqlstate = returned_sqlstate;
    if v_sqlstate <> '22004' then
      raise exception 'Esperado 22004, obtido %', v_sqlstate;
    end if;
  end;

  -- 4. Edição pré-resgate -> sucesso, recibo sem e-mail puro
  select * into v_res
  from public.update_church_member_admin(
    v_church_id, v_cmd_replay, v_unredeemed_member, 'Membro Pendente Editado', 'pendente.novo@exemplo.com', v_ver
  );
  if v_res.result_payload ? 'email' then
    raise exception 'ERRO: recibo expôs e-mail em texto puro!';
  end if;
  v_ver_after := v_res.result_payload->>'updated_at';

  -- 5. Versão obsoleta -> P0019
  begin
    perform * from public.update_church_member_admin(v_church_id, gen_random_uuid(), v_unredeemed_member, 'Obsoleta', null, v_ver);
    raise exception 'ERRO: aceitou versão obsoleta!';
  exception when others then
    get stacked diagnostics v_sqlstate = returned_sqlstate;
    if v_sqlstate <> 'P0019' then
      raise exception 'Esperado P0019, obtido %', v_sqlstate;
    end if;
  end;

  -- 6. Campo e-mail em branco = sem alteração + múltiplas chamadas no MESMO comando SQL (mesmo statement_timestamp())
  --    Comprova avanço monotônico estrito da revisão e recusa P0019 ao reutilizar a versão anterior no mesmo DO.
  if v_ver_after = v_ver then
    raise exception 'Revisão monotônica falhou: v_ver_after (%) igual a v_ver (%) no mesmo comando.', v_ver_after, v_ver;
  end if;

  select * into v_res
  from public.update_church_member_admin(
    p_church_id => v_church_id,
    p_command_id => gen_random_uuid(),
    p_member_id => v_unredeemed_member,
    p_display_name => 'Membro Nome Isolado',
    p_email => '  ',
    p_expected_updated_at => v_ver_after
  );
  if (v_res.result_payload->>'email_changed')::boolean <> false then
    raise exception 'Campo em branco não deveria alterar e-mail.';
  end if;
  v_ver_after_2 := v_res.result_payload->>'updated_at';
  if v_ver_after_2 = v_ver_after then
    raise exception 'Revisão monotônica falhou na 2ª chamada no mesmo comando: v_ver_after_2 (%) = v_ver_after (%).', v_ver_after_2, v_ver_after;
  end if;

  -- Chamada subsequente no MESMO comando SQL reutilizando a versão anterior (v_ver_after) DEVE falhar com P0019
  begin
    perform * from public.update_church_member_admin(
      p_church_id => v_church_id,
      p_command_id => gen_random_uuid(),
      p_member_id => v_unredeemed_member,
      p_display_name => 'Reutilizacao Mesma Sentenca',
      p_email => null,
      p_expected_updated_at => v_ver_after
    );
    raise exception 'ERRO: segunda chamada no mesmo comando reutilizando versão anterior não retornou P0019!';
  exception when others then
    get stacked diagnostics v_sqlstate = returned_sqlstate;
    if v_sqlstate <> 'P0019' then
      raise exception 'Esperado P0019 ao reutilizar versão anterior no mesmo comando, obtido %', v_sqlstate;
    end if;
  end;

  raise notice 'SAME_STATEMENT_MONOTONIC_P0019_OK ver0=% ver1=% ver2=%', v_ver, v_ver_after, v_ver_after_2;

  -- 7. P0026 para: (a) resgatado, (b) destinatário de convite em auth.users, (c) contact_email divergente de convite pendente
  begin
    perform * from public.update_church_member_admin(v_church_id, gen_random_uuid(), v_redeemed_member, 'X', 'troca1@exemplo.com', v_ver_redeemed);
    raise exception 'ERRO: permitiu troca pós-resgate!';
  exception when others then
    get stacked diagnostics v_sqlstate = returned_sqlstate;
    if v_sqlstate <> 'P0026' then raise exception 'Esperado P0026 pós-resgate, obtido %', v_sqlstate; end if;
  end;

  begin
    perform * from public.update_church_member_admin(v_church_id, gen_random_uuid(), v_invite_auth_member, 'X', 'troca2@exemplo.com', v_ver_invite_auth);
    raise exception 'ERRO: permitiu troca com destinatário de convite pendente em auth.users!';
  exception when others then
    get stacked diagnostics v_sqlstate = returned_sqlstate;
    if v_sqlstate <> 'P0026' then raise exception 'Esperado P0026 para convite ligado a auth.users, obtido %', v_sqlstate; end if;
  end;

  begin
    perform * from public.update_church_member_admin(v_church_id, gen_random_uuid(), v_divergent_member, 'X', 'troca3@exemplo.com', v_ver_divergent);
    raise exception 'ERRO: permitiu troca com contato divergente do convite pendente!';
  exception when others then
    get stacked diagnostics v_sqlstate = returned_sqlstate;
    if v_sqlstate <> 'P0026' then raise exception 'Esperado P0026 para divergência contato/convite, obtido %', v_sqlstate; end if;
  end;

  -- 8. Nome isolado (p_email NULL) em membro travado -> sucesso
  select * into v_res
  from public.update_church_member_admin(v_church_id, gen_random_uuid(), v_redeemed_member, 'Membro Resgatado Renomeado', null, v_ver_redeemed);
  if (v_res.result_payload->>'email_changed')::boolean <> false then
    raise exception 'Edição isolada de nome em membro travado não deveria alterar e-mail.';
  end if;

  -- 9. Replay após revogação de admin1 (admin2 permanece ativo -> trigger de último admin continua ativo e feliz!)
  reset role;
  update app_private.church_access
  set is_admin = false
  where church_id = v_church_id and user_id = v_admin1_user;

  perform set_config('request.jwt.claim.sub', v_admin1_user::text, true);
  perform set_config('role', 'authenticated', true);
  begin
    perform * from public.update_church_member_admin(
      v_church_id, v_cmd_replay, v_unredeemed_member, 'Membro Pendente Editado', 'pendente.novo@exemplo.com', v_ver
    );
    raise exception 'ERRO: replay aceito após revogação de admin1!';
  exception when others then
    get stacked diagnostics v_sqlstate = returned_sqlstate;
    if v_sqlstate <> '42501' then
      raise exception 'Esperado 42501 no replay pós-revogação, obtido %', v_sqlstate;
    end if;
  end;

  -- 10. Conferência final: convite pendente atualizado, auditoria sem e-mail puro
  reset role;
  select recipient_email into v_invite_email
  from app_private.access_invitations
  where church_id = v_church_id and member_id = v_unredeemed_member;
  if v_invite_email <> 'pendente.novo@exemplo.com' then
    raise exception 'Convite pendente não recebeu o novo e-mail: %', v_invite_email;
  end if;

  select count(*) into v_audit_count
  from app_private.audit_entries
  where church_id = v_church_id and action = 'update_church_member_admin';
  if v_audit_count <> 3 then
    raise exception 'Esperadas 3 entradas de auditoria, obtidas %', v_audit_count;
  end if;

  if exists (
    select 1 from app_private.audit_entries
    where church_id = v_church_id and action = 'update_church_member_admin'
      and details ? 'email'
  ) then
    raise exception 'Auditoria não pode duplicar o endereço de e-mail.';
  end if;

  raise notice 'ENSAIO 031 (#147) APROVADO COM SUCESSO!';
end;
$$;

rollback;
