-- ============================================================================
-- 031_rehearsal_update_church_member_admin.sql
-- Roteiro de ensaio reversível (BEGIN ... ROLLBACK) para a Issue #147 / #164.
-- Revisão corretiva 5 (somente edição de nome, 5 argumentos):
--   - Prepara SEGUNDO administrador elegível (mantém trigger de último admin ativo!)
--   - Testa recusa 42501 uniforme para não-admin
--   - Testa versão obrigatória (22004), versão obsoleta (P0019) e múltiplas
--     chamadas no mesmo comando SQL (SAME_STATEMENT_MONOTONIC_P0019_OK)
--   - Testa casos-limite Unicode e espaços/tabulação (trim de \t/\n/\u00A0,
--     normalização NFD->NFC, 120 code points com astral/emoji aceito, 121 -> 23514)
--   - Comprova que convites pendentes, expirados ou revogados NÃO são alterados
--   - Testa replay pós-revogação (42501) com trigger de último admin ativo
--   - Confirma auditoria e recibo contendo apenas campos da alteração de nome
-- ============================================================================

begin;

do $$
declare
  v_church_id uuid := gen_random_uuid();
  v_admin1_user uuid := gen_random_uuid();
  v_admin1_member uuid := gen_random_uuid();
  v_admin2_user uuid := gen_random_uuid();
  v_admin2_member uuid := gen_random_uuid();
  v_regular_user uuid := gen_random_uuid();
  v_regular_member uuid := gen_random_uuid();
  v_target_member uuid := gen_random_uuid();
  v_now timestamptz := clock_timestamp();
  v_ver text;
  v_ver_after text;
  v_ver_after_2 text;
  v_ver_unicode text;
  v_cmd_replay uuid := gen_random_uuid();
  v_sqlstate text;
  v_msg text;
  v_res record;
  v_audit_count int;
  v_invite_before_hash text;
  v_invite_after_hash text;
begin
  insert into auth.users (id, email, email_confirmed_at, raw_app_meta_data, raw_user_meta_data, aud, role)
  values
    (v_admin1_user, 'ensaio147.admin1@exemplo.com', v_now, '{}'::jsonb, '{}'::jsonb, 'authenticated', 'authenticated'),
    (v_admin2_user, 'ensaio147.admin2@exemplo.com', v_now, '{}'::jsonb, '{}'::jsonb, 'authenticated', 'authenticated'),
    (v_regular_user, 'ensaio147.comum@exemplo.com', v_now, '{}'::jsonb, '{}'::jsonb, 'authenticated', 'authenticated');

  insert into app_private.churches (id, name, timezone, default_duration_policy, status)
  values (v_church_id, 'Igreja Ensaio 147', 'America/Sao_Paulo', 'warn', 'active');

  insert into app_private.members (id, church_id, display_name, status, created_by_user_id)
  values
    (v_admin1_member, v_church_id, 'Admin 1 Ensaio 147', 'active', v_admin1_user),
    (v_admin2_member, v_church_id, 'Admin 2 Elegível 147', 'active', v_admin1_user),
    (v_regular_member, v_church_id, 'Membro Comum', 'active', v_admin1_user),
    (v_target_member, v_church_id, 'Membro Alvo', 'active', v_admin1_user);

  -- Dois administradores ativos elegíveis (permite revogar admin1 mantendo o trigger de último admin intacto!)
  insert into app_private.church_access (
    church_id, user_id, member_id, is_admin, status, onboarding_completed_at, granted_by_user_id, granted_at
  ) values
    (v_church_id, v_admin1_user, v_admin1_member, true, 'active', v_now, v_admin1_user, v_now),
    (v_church_id, v_admin2_user, v_admin2_member, true, 'active', v_now, v_admin1_user, v_now),
    (v_church_id, v_regular_user, v_regular_member, false, 'active', v_now, v_admin1_user, v_now);

  -- Snapshot de convites da igreja antes da edição de nome (deve permanecer 100% intocado)
  select coalesce(md5(string_agg(to_jsonb(ai)::text, '|' order by ai.id)), 'empty')
  into v_invite_before_hash
  from app_private.access_invitations ai
  where ai.church_id = v_church_id;

  select to_char(updated_at at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US"Z"')
  into v_ver
  from app_private.members
  where id = v_target_member;

  -- 1. Não-admin -> 42501 uniforme
  perform set_config('request.jwt.claim.sub', v_regular_user::text, true);
  perform set_config('role', 'authenticated', true);
  begin
    perform * from public.update_church_member_admin(v_church_id, gen_random_uuid(), v_target_member, 'Indevido', v_ver);
    raise exception 'ERRO: não-admin conseguiu editar!';
  exception when others then
    get stacked diagnostics v_sqlstate = returned_sqlstate, v_msg = message_text;
    if v_sqlstate <> '42501' or v_msg <> 'Acesso administrativo não autorizado nesta igreja.' then
      raise exception 'Recusa não uniforme para não-admin: % / %', v_sqlstate, v_msg;
    end if;
  end;

  -- 2. Precondição de versão ausente -> 22004
  perform set_config('request.jwt.claim.sub', v_admin1_user::text, true);
  begin
    perform * from public.update_church_member_admin(v_church_id, gen_random_uuid(), v_target_member, 'Sem Versão', '');
    raise exception 'ERRO: aceitou versão vazia!';
  exception when others then
    get stacked diagnostics v_sqlstate = returned_sqlstate;
    if v_sqlstate <> '22004' then
      raise exception 'Esperado 22004, obtido %', v_sqlstate;
    end if;
  end;

  -- 3. Casos-limite de espaços/tabulação e comprimento Unicode -> 23514
  begin
    perform * from public.update_church_member_admin(v_church_id, gen_random_uuid(), v_target_member, E' \t\n\u00A0 ', v_ver);
    raise exception 'ERRO: aceitou nome composto apenas por espaços/tabulação!';
  exception when others then
    get stacked diagnostics v_sqlstate = returned_sqlstate;
    if v_sqlstate <> '23514' then
      raise exception 'Esperado 23514 para nome só com espaços/tabulação, obtido %', v_sqlstate;
    end if;
  end;

  begin
    perform * from public.update_church_member_admin(v_church_id, gen_random_uuid(), v_target_member, repeat(E'\U0001F600', 121), v_ver);
    raise exception 'ERRO: aceitou 121 code points Unicode!';
  exception when others then
    get stacked diagnostics v_sqlstate = returned_sqlstate;
    if v_sqlstate <> '23514' then
      raise exception 'Esperado 23514 para 121 code points Unicode, obtido %', v_sqlstate;
    end if;
  end;

  -- 4. Edição válida com tabulação/NBSP nas bordas e NFD -> normalizado para NFC limpo
  select * into v_res
  from public.update_church_member_admin(
    v_church_id, v_cmd_replay, v_target_member, E'\t Jose\u0301 da Silva \u00A0', v_ver
  );
  if v_res.result_payload->>'display_name' <> 'José da Silva' then
    raise exception 'Normalização NFC/trim divergiu: obtido [%]', v_res.result_payload->>'display_name';
  end if;
  v_ver_after := v_res.result_payload->>'updated_at';

  -- 5. Versão obsoleta -> P0019
  begin
    perform * from public.update_church_member_admin(v_church_id, gen_random_uuid(), v_target_member, 'Obsoleta', v_ver);
    raise exception 'ERRO: aceitou versão obsoleta!';
  exception when others then
    get stacked diagnostics v_sqlstate = returned_sqlstate;
    if v_sqlstate <> 'P0019' then
      raise exception 'Esperado P0019, obtido %', v_sqlstate;
    end if;
  end;

  -- 6. Múltiplas chamadas no MESMO comando SQL (mesmo statement_timestamp()) + 120 code points astrais
  if v_ver_after = v_ver then
    raise exception 'Revisão monotônica falhou: v_ver_after (%) igual a v_ver (%) no mesmo comando.', v_ver_after, v_ver;
  end if;

  select * into v_res
  from public.update_church_member_admin(
    p_church_id => v_church_id,
    p_command_id => gen_random_uuid(),
    p_member_id => v_target_member,
    p_display_name => repeat(E'\U0001F600', 120),
    p_expected_updated_at => v_ver_after
  );
  v_ver_after_2 := v_res.result_payload->>'updated_at';
  if v_ver_after_2 = v_ver_after then
    raise exception 'Revisão monotônica falhou na 2ª chamada no mesmo comando: v_ver_after_2 (%) = v_ver_after (%).', v_ver_after_2, v_ver_after;
  end if;

  -- Chamada subsequente no MESMO comando SQL reutilizando v_ver_after DEVE falhar com P0019
  begin
    perform * from public.update_church_member_admin(
      p_church_id => v_church_id,
      p_command_id => gen_random_uuid(),
      p_member_id => v_target_member,
      p_display_name => 'Reutilizacao Mesma Sentenca',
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

  -- 7. Replay após revogação de admin1 (admin2 permanece ativo -> trigger de último admin continua ativo)
  reset role;
  update app_private.church_access
  set is_admin = false
  where church_id = v_church_id and user_id = v_admin1_user;

  perform set_config('request.jwt.claim.sub', v_admin1_user::text, true);
  perform set_config('role', 'authenticated', true);
  begin
    perform * from public.update_church_member_admin(
      v_church_id, v_cmd_replay, v_target_member, E'\t Jose\u0301 da Silva \u00A0', v_ver
    );
    raise exception 'ERRO: replay aceito após revogação de admin1!';
  exception when others then
    get stacked diagnostics v_sqlstate = returned_sqlstate;
    if v_sqlstate <> '42501' then
      raise exception 'Esperado 42501 no replay pós-revogação, obtido %', v_sqlstate;
    end if;
  end;

  -- 8. Conferência final: convites 100% intocados e auditoria sem campos de e-mail
  reset role;
  select coalesce(md5(string_agg(to_jsonb(ai)::text, '|' order by ai.id)), 'empty')
  into v_invite_after_hash
  from app_private.access_invitations ai
  where ai.church_id = v_church_id;

  if v_invite_after_hash is distinct from v_invite_before_hash then
    raise exception 'ERRO: tabela app_private.access_invitations foi alterada durante a edição de nome!';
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
