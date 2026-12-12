-- ============================================================================
-- 031_rehearsal_update_church_member_admin.sql
-- Roteiro de ensaio reversível (BEGIN ... ROLLBACK) para a Issue #147.
-- Executar somente em banco de laboratório ou teste com autorização expressa.
-- ============================================================================

begin;

do $$
declare
  v_church_id uuid := gen_random_uuid();
  v_admin_user uuid := gen_random_uuid();
  v_admin_member uuid := gen_random_uuid();
  v_validated_user uuid := gen_random_uuid();
  v_validated_member uuid := gen_random_uuid();
  v_unvalidated_member uuid := gen_random_uuid();
  v_sqlstate text;
  v_res record;
  v_audit_count int;
begin
  insert into auth.users (id, email, email_confirmed_at, raw_app_meta_data, raw_user_meta_data, aud, role)
  values
    (v_admin_user, 'ensaio147.admin@exemplo.com', clock_timestamp(), '{}'::jsonb, '{}'::jsonb, 'authenticated', 'authenticated'),
    (v_validated_user, 'ensaio147.validado@exemplo.com', clock_timestamp(), '{}'::jsonb, '{}'::jsonb, 'authenticated', 'authenticated');

  insert into app_private.churches (id, name, timezone, status, created_by_user_id)
  values (v_church_id, 'Igreja Ensaio 147', 'America/Sao_Paulo', 'active', v_admin_user);

  insert into app_private.members (id, church_id, display_name, contact_email, status, created_by_user_id)
  values
    (v_admin_member, v_church_id, 'Admin Ensaio 147', null, 'active', v_admin_user),
    (v_validated_member, v_church_id, 'Membro Validado', null, 'active', v_admin_user),
    (v_unvalidated_member, v_church_id, 'Membro Pendente', 'pendente.antigo@exemplo.com', 'active', v_admin_user);

  insert into app_private.church_access (church_id, user_id, member_id, is_admin, status, onboarding_completed_at)
  values
    (v_church_id, v_admin_user, v_admin_member, true, 'active', clock_timestamp()),
    (v_church_id, v_validated_user, v_validated_member, false, 'active', clock_timestamp());

  -- Convite resgatado para o membro validado
  insert into app_private.access_invitations (church_id, member_id, recipient_email, token_digest, issued_by_user_id, expires_at, redeemed_by_user_id, redeemed_at)
  values (v_church_id, v_validated_member, 'ensaio147.validado@exemplo.com', pg_catalog.sha256('tok1'::bytea), v_admin_user, clock_timestamp() + interval '7 days', v_validated_user, clock_timestamp());

  -- Convite pendente para o membro não validado
  insert into app_private.access_invitations (church_id, member_id, recipient_email, token_digest, issued_by_user_id, expires_at)
  values (v_church_id, v_unvalidated_member, 'pendente.antigo@exemplo.com', pg_catalog.sha256('tok2'::bytea), v_admin_user, clock_timestamp() + interval '7 days');

  -- 1. Não-admin tenta editar -> 42501
  perform set_config('request.jwt.claim.sub', v_validated_user::text, true);
  perform set_config('role', 'authenticated', true);
  begin
    perform * from public.update_church_member_admin(v_church_id, gen_random_uuid(), v_unvalidated_member, 'Tentativa Indevida', null, null);
    raise exception 'ERRO: não-admin conseguiu editar membro!';
  exception when others then
    get stacked diagnostics v_sqlstate = returned_sqlstate;
    if v_sqlstate <> '42501' then
      raise exception 'Esperado 42501 para não-admin, obtido %', v_sqlstate;
    end if;
  end;

  -- 2. Admin edita nome e e-mail de membro NÃO validado -> sucesso
  perform set_config('request.jwt.claim.sub', v_admin_user::text, true);
  select * into v_res
  from public.update_church_member_admin(
    v_church_id,
    gen_random_uuid(),
    v_unvalidated_member,
    'Membro Pendente Editado',
    'pendente.novo@exemplo.com',
    null
  );
  if v_res.result_payload->>'display_name' <> 'Membro Pendente Editado'
     or v_res.result_payload->>'email' <> 'pendente.novo@exemplo.com' then
    raise exception 'Payload divergente na edição pré-validação: %', v_res.result_payload;
  end if;

  -- 3. Nome vazio ou > 120 chars -> 23514
  begin
    perform * from public.update_church_member_admin(v_church_id, gen_random_uuid(), v_unvalidated_member, repeat('a', 121), null, null);
    raise exception 'ERRO: aceitou nome > 120 chars!';
  exception when others then
    get stacked diagnostics v_sqlstate = returned_sqlstate;
    if v_sqlstate <> '23514' then
      raise exception 'Esperado 23514 para nome > 120 chars, obtido %', v_sqlstate;
    end if;
  end;

  -- 4. Admin tenta alterar e-mail de membro VALIDADO -> travado (P0026)
  begin
    perform * from public.update_church_member_admin(
      v_church_id,
      gen_random_uuid(),
      v_validated_member,
      'Membro Validado Renomeado',
      'troca.bloqueada@exemplo.com',
      null
    );
    raise exception 'ERRO: permitiu trocar e-mail de membro validado!';
  exception when others then
    get stacked diagnostics v_sqlstate = returned_sqlstate;
    if v_sqlstate <> 'P0026' then
      raise exception 'Esperado P0026 para troca de e-mail em membro validado, obtido %', v_sqlstate;
    end if;
  end;

  -- 5. Admin edita apenas o NOME de membro validado (mantendo e-mail) -> sucesso
  select * into v_res
  from public.update_church_member_admin(
    v_church_id,
    gen_random_uuid(),
    v_validated_member,
    'Membro Validado Renomeado',
    'ensaio147.validado@exemplo.com',
    null
  );
  if v_res.result_payload->>'display_name' <> 'Membro Validado Renomeado'
     or (v_res.result_payload->>'email_changed')::boolean <> false then
    raise exception 'Edição de nome em membro validado falhou: %', v_res.result_payload;
  end if;

  -- 6. Verifica auditoria gravada (2 edições bem-sucedidas)
  reset role;
  select count(*) into v_audit_count
  from app_private.audit_entries
  where church_id = v_church_id
    and action = 'update_church_member_admin';
  if v_audit_count <> 2 then
    raise exception 'Esperadas 2 entradas de auditoria, obtidas %', v_audit_count;
  end if;

  raise notice 'ENSAIO 031 (#147) APROVADO COM SUCESSO!';
end;
$$;

rollback;
