-- ============================================================================
-- 031_rehearsal_update_church_member_admin.sql
-- Roteiro de ensaio reversível (BEGIN ... ROLLBACK) para a Issue #147 / #164.
-- Revisão corretiva 6 (somente edição de nome, 5 argumentos):
--   - Prepara SEGUNDO administrador elegível (mantém trigger de último admin ativo!)
--   - Cria 3 convites sintéticos antes da edição (1 pendente, 1 expirado, 1 revogado)
--     e comprova antes/depois que os 3 existem e que recipient_email e todas as
--     demais colunas permanecem 100% intocadas
--   - Testa recusa 42501 uniforme para não-admin
--   - Testa versão obrigatória (22004), versão obsoleta (P0019) e múltiplas
--     chamadas no mesmo comando SQL (SAME_STATEMENT_MONOTONIC_P0019_OK)
--   - Testa casos-limite Unicode e espaços/tabulação (trim de \t/\n/\u000B/\u00A0,
--     nome só com \u000B -> 23514, \u000B nas bordas, letra 'v' literal nas bordas
--     preservada, normalização NFD->NFC, 120 code points aceito, 121 -> 23514),
--     conferindo em cada caso o display_name persistido em app_private.members
--   - Testa replay pós-revogação (42501) com trigger de último admin ativo
--   - Confirma que as chaves dos payloads de auditoria e recibo não contêm e-mail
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
  v_target_member_exp uuid := gen_random_uuid();
  v_inv_pending_id uuid := gen_random_uuid();
  v_inv_expired_id uuid := gen_random_uuid();
  v_inv_revoked_id uuid := gen_random_uuid();
  v_now timestamptz := clock_timestamp();
  v_ver text;
  v_ver_after text;
  v_ver_vtab text;
  v_ver_literal_v text;
  v_ver_after_2 text;
  v_ver_exp text;
  v_cmd_replay uuid := gen_random_uuid();
  v_sqlstate text;
  v_msg text;
  v_res record;
  v_persisted_name text;
  v_audit_count int;
  v_receipt_count int;
  v_bad_audit_keys text;
  v_bad_receipt_keys text;
  v_invite_count_before int;
  v_invite_count_after int;
  v_invite_before_hash text;
  v_invite_after_hash text;
  v_invite_emails_before text;
  v_invite_emails_after text;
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
    (v_target_member, v_church_id, 'Membro Alvo', 'active', v_admin1_user),
    (v_target_member_exp, v_church_id, 'Membro Alvo Expirado', 'active', v_admin1_user);

  -- Dois administradores ativos elegíveis (permite revogar admin1 mantendo o trigger de último admin intacto!)
  insert into app_private.church_access (
    church_id, user_id, member_id, is_admin, status, onboarding_completed_at, granted_by_user_id, granted_at
  ) values
    (v_church_id, v_admin1_user, v_admin1_member, true, 'active', v_now, v_admin1_user, v_now),
    (v_church_id, v_admin2_user, v_admin2_member, true, 'active', v_now, v_admin1_user, v_now),
    (v_church_id, v_regular_user, v_regular_member, false, 'active', v_now, v_admin1_user, v_now);

  -- Três convites sintéticos antes da edição: pendente, expirado e revogado.
  -- Nota: o índice parcial access_invitations_one_open_per_member permite no máximo
  -- um convite aberto (redeemed_at IS NULL AND revoked_at IS NULL) por membro; por isso
  -- o convite pendente e o revogado ficam em v_target_member e o expirado aberto em
  -- v_target_member_exp (ambos os membros-alvo são editados neste ensaio).
  insert into app_private.access_invitations (
    id, church_id, member_id, recipient_email, token_digest,
    issued_by_user_id, issued_at, expires_at,
    redeemed_by_user_id, redeemed_at, revoked_by_user_id, revoked_at
  ) values
    -- 1. Pendente (aberto e dentro do prazo de 72h)
    (
      v_inv_pending_id, v_church_id, v_target_member, 'pendente.147@exemplo.com',
      pg_catalog.sha256(convert_to('ensaio-147-token-pendente-' || v_inv_pending_id::text, 'UTF8')),
      v_admin1_user, v_now, v_now + interval '72 hours',
      null, null, null, null
    ),
    -- 2. Revogado (cancelado explicitamente antes do vencimento)
    (
      v_inv_revoked_id, v_church_id, v_target_member, 'revogado.147@exemplo.com',
      pg_catalog.sha256(convert_to('ensaio-147-token-revogado-' || v_inv_revoked_id::text, 'UTF8')),
      v_admin1_user, v_now - interval '2 hours', v_now + interval '70 hours',
      null, null, v_admin1_user, v_now - interval '1 hour'
    ),
    -- 3. Expirado (aberto mas com expires_at no passado, respeitando expires_at = issued_at + 72h)
    (
      v_inv_expired_id, v_church_id, v_target_member_exp, 'expirado.147@exemplo.com',
      pg_catalog.sha256(convert_to('ensaio-147-token-expirado-' || v_inv_expired_id::text, 'UTF8')),
      v_admin1_user, v_now - interval '100 hours', v_now - interval '28 hours',
      null, null, null, null
    );

  -- Conferência ANTES da edição: os 3 convites existem e registramos snapshot completo + recipient_email
  select
    count(*),
    md5(string_agg(to_jsonb(ai)::text, '|' order by ai.id)),
    string_agg(ai.id::text || '=' || ai.recipient_email, ',' order by ai.id)
  into v_invite_count_before, v_invite_before_hash, v_invite_emails_before
  from app_private.access_invitations ai
  where ai.church_id = v_church_id
    and ai.id in (v_inv_pending_id, v_inv_revoked_id, v_inv_expired_id);

  if v_invite_count_before <> 3 then
    raise exception 'ERRO: esperados 3 convites sintéticos antes da edição, obtidos %.', v_invite_count_before;
  end if;

  select to_char(updated_at at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US"Z"')
  into v_ver
  from app_private.members
  where id = v_target_member;

  select to_char(updated_at at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US"Z"')
  into v_ver_exp
  from app_private.members
  where id = v_target_member_exp;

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

  -- 3. Casos-limite rejeitados com 23514 (espaços/tabulação, só U+000B e 121 code points)
  begin
    perform * from public.update_church_member_admin(v_church_id, gen_random_uuid(), v_target_member, E' \t\n\u00A0 ', v_ver);
    raise exception 'ERRO: aceitou nome composto apenas por espaços/tabulação!';
  exception when others then
    get stacked diagnostics v_sqlstate = returned_sqlstate;
    if v_sqlstate <> '23514' then
      raise exception 'Esperado 23514 para nome só com espaços/tabulação, obtido %', v_sqlstate;
    end if;
  end;

  -- 3b. Nome formado apenas por tabulação vertical U+000B -> 23514
  begin
    perform * from public.update_church_member_admin(v_church_id, gen_random_uuid(), v_target_member, E'\u000B\u000B', v_ver);
    raise exception 'ERRO: aceitou nome formado apenas por U+000B!';
  exception when others then
    get stacked diagnostics v_sqlstate = returned_sqlstate;
    if v_sqlstate <> '23514' then
      raise exception 'Esperado 23514 para nome só com U+000B, obtido %', v_sqlstate;
    end if;
  end;

  -- 3c. 121 code points BMP e 121 code points astrais -> 23514
  begin
    perform * from public.update_church_member_admin(v_church_id, gen_random_uuid(), v_target_member, repeat('A', 121), v_ver);
    raise exception 'ERRO: aceitou 121 code points BMP!';
  exception when others then
    get stacked diagnostics v_sqlstate = returned_sqlstate;
    if v_sqlstate <> '23514' then
      raise exception 'Esperado 23514 para 121 code points BMP, obtido %', v_sqlstate;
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

  -- Confirma que o nome persistido permaneceu inalterado após todas as rejeições
  reset role;
  select m.display_name into v_persisted_name from app_private.members m where m.id = v_target_member;
  if v_persisted_name <> 'Membro Alvo' then
    raise exception 'Nome persistido mudou após rejeição: esperado [Membro Alvo], obtido [%]', v_persisted_name;
  end if;
  perform set_config('request.jwt.claim.sub', v_admin1_user::text, true);
  perform set_config('role', 'authenticated', true);

  -- 4. Edição válida com tabulação/NBSP nas bordas e NFD -> normalizado para NFC limpo
  select * into v_res
  from public.update_church_member_admin(
    v_church_id, v_cmd_replay, v_target_member, E'\t Jose\u0301 da Silva \u00A0', v_ver
  );
  if v_res.result_payload->>'display_name' <> 'José da Silva' then
    raise exception 'Normalização NFC/trim divergiu na resposta: obtido [%]', v_res.result_payload->>'display_name';
  end if;
  reset role;
  select m.display_name into v_persisted_name from app_private.members m where m.id = v_target_member;
  if v_persisted_name <> 'José da Silva' then
    raise exception 'Normalização NFC/trim divergiu no banco: obtido [%]', v_persisted_name;
  end if;
  perform set_config('request.jwt.claim.sub', v_admin1_user::text, true);
  perform set_config('role', 'authenticated', true);
  v_ver_after := v_res.result_payload->>'updated_at';

  -- 4b. Edição válida com tabulação vertical U+000B nas bordas -> U+000B removido na resposta e no banco
  select * into v_res
  from public.update_church_member_admin(
    v_church_id, gen_random_uuid(), v_target_member, E'\u000BMaria Clara\u000B', v_ver_after
  );
  if v_res.result_payload->>'display_name' <> 'Maria Clara' then
    raise exception 'Trim de U+000B divergiu na resposta: obtido [%]', v_res.result_payload->>'display_name';
  end if;
  reset role;
  select m.display_name into v_persisted_name from app_private.members m where m.id = v_target_member;
  if v_persisted_name <> 'Maria Clara' then
    raise exception 'Trim de U+000B divergiu no banco: obtido [%]', v_persisted_name;
  end if;
  perform set_config('request.jwt.claim.sub', v_admin1_user::text, true);
  perform set_config('role', 'authenticated', true);
  v_ver_vtab := v_res.result_payload->>'updated_at';

  -- 4c. Edição válida com letra 'v' literal nas bordas -> preservada intacta na resposta e no banco
  select * into v_res
  from public.update_church_member_admin(
    v_church_id, gen_random_uuid(), v_target_member, 'vVivianv', v_ver_vtab
  );
  if v_res.result_payload->>'display_name' <> 'vVivianv' then
    raise exception 'Letra v literal nas bordas foi alterada na resposta: obtido [%]', v_res.result_payload->>'display_name';
  end if;
  reset role;
  select m.display_name into v_persisted_name from app_private.members m where m.id = v_target_member;
  if v_persisted_name <> 'vVivianv' then
    raise exception 'Letra v literal nas bordas foi alterada no banco: obtido [%]', v_persisted_name;
  end if;
  perform set_config('request.jwt.claim.sub', v_admin1_user::text, true);
  perform set_config('role', 'authenticated', true);
  v_ver_literal_v := v_res.result_payload->>'updated_at';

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
    p_expected_updated_at => v_ver_literal_v
  );
  if v_res.result_payload->>'display_name' <> repeat(E'\U0001F600', 120)
     or char_length(v_res.result_payload->>'display_name') <> 120 then
    raise exception 'Nome com 120 code points divergiu na resposta (len=%).', char_length(v_res.result_payload->>'display_name');
  end if;
  reset role;
  select m.display_name into v_persisted_name from app_private.members m where m.id = v_target_member;
  if v_persisted_name <> repeat(E'\U0001F600', 120) or char_length(v_persisted_name) <> 120 then
    raise exception 'Nome com 120 code points divergiu no banco (len=%).', char_length(v_persisted_name);
  end if;
  perform set_config('request.jwt.claim.sub', v_admin1_user::text, true);
  perform set_config('role', 'authenticated', true);

  v_ver_after_2 := v_res.result_payload->>'updated_at';
  if v_ver_after_2 = v_ver_literal_v then
    raise exception 'Revisão monotônica falhou na chamada seguinte no mesmo comando: v_ver_after_2 (%) = v_ver_literal_v (%).', v_ver_after_2, v_ver_literal_v;
  end if;

  -- Chamada subsequente no MESMO comando SQL reutilizando v_ver_literal_v DEVE falhar com P0019
  begin
    perform * from public.update_church_member_admin(
      p_church_id => v_church_id,
      p_command_id => gen_random_uuid(),
      p_member_id => v_target_member,
      p_display_name => 'Reutilizacao Mesma Sentenca',
      p_expected_updated_at => v_ver_literal_v
    );
    raise exception 'ERRO: segunda chamada no mesmo comando reutilizando versão anterior não retornou P0019!';
  exception when others then
    get stacked diagnostics v_sqlstate = returned_sqlstate;
    if v_sqlstate <> 'P0019' then
      raise exception 'Esperado P0019 ao reutilizar versão anterior no mesmo comando, obtido %', v_sqlstate;
    end if;
  end;

  raise notice 'SAME_STATEMENT_MONOTONIC_P0019_OK ver0=% ver1=% ver2=%', v_ver, v_ver_literal_v, v_ver_after_2;

  -- 6b. Edição do segundo membro-alvo (com convite expirado aberto) -> persiste nome sem tocar no convite
  select * into v_res
  from public.update_church_member_admin(
    v_church_id, gen_random_uuid(), v_target_member_exp, 'Membro Expirado Editado', v_ver_exp
  );
  if v_res.result_payload->>'display_name' <> 'Membro Expirado Editado' then
    raise exception 'Edição do membro com convite expirado divergiu na resposta: [%]', v_res.result_payload->>'display_name';
  end if;
  reset role;
  select m.display_name into v_persisted_name from app_private.members m where m.id = v_target_member_exp;
  if v_persisted_name <> 'Membro Expirado Editado' then
    raise exception 'Edição do membro com convite expirado divergiu no banco: [%]', v_persisted_name;
  end if;

  -- 7. Replay após revogação de admin1 (admin2 permanece ativo -> trigger de último admin continua ativo)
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

  -- 8. Conferência final: os 3 convites (pendente, expirado e revogado) continuam existindo
  --    com recipient_email e todas as demais colunas 100% intocadas
  reset role;
  select
    count(*),
    md5(string_agg(to_jsonb(ai)::text, '|' order by ai.id)),
    string_agg(ai.id::text || '=' || ai.recipient_email, ',' order by ai.id)
  into v_invite_count_after, v_invite_after_hash, v_invite_emails_after
  from app_private.access_invitations ai
  where ai.church_id = v_church_id
    and ai.id in (v_inv_pending_id, v_inv_revoked_id, v_inv_expired_id);

  if v_invite_count_after <> 3 then
    raise exception 'ERRO: esperados 3 convites sintéticos após as edições, obtidos %.', v_invite_count_after;
  end if;
  if v_invite_emails_after is distinct from v_invite_emails_before then
    raise exception 'ERRO: recipient_email dos convites mudou (antes=[%] depois=[%])!', v_invite_emails_before, v_invite_emails_after;
  end if;
  if v_invite_after_hash is distinct from v_invite_before_hash then
    raise exception 'ERRO: tabela app_private.access_invitations foi alterada durante a edição de nome!';
  end if;

  -- 9. Conferência das chaves dos payloads de auditoria e do recibo (nenhuma chave de e-mail)
  select count(*) into v_audit_count
  from app_private.audit_entries
  where church_id = v_church_id and action = 'update_church_member_admin';
  if v_audit_count <> 5 then
    raise exception 'Esperadas 5 entradas de auditoria, obtidas %', v_audit_count;
  end if;

  select string_agg(distinct k, ', ' order by k)
  into v_bad_audit_keys
  from app_private.audit_entries ae,
       jsonb_object_keys(ae.details) as k
  where ae.church_id = v_church_id
    and ae.action = 'update_church_member_admin'
    and (
      k not in ('member_id', 'previous_display_name', 'new_display_name', 'updated_at')
      or k ilike '%email%'
    );
  if v_bad_audit_keys is not null then
    raise exception 'ERRO: payload de auditoria contém chave inesperada ou de e-mail: %', v_bad_audit_keys;
  end if;

  select count(*) into v_receipt_count
  from app_private.command_receipts
  where church_id = v_church_id and action = 'update_church_member_admin';
  if v_receipt_count <> 5 then
    raise exception 'Esperados 5 recibos de comando, obtidos %', v_receipt_count;
  end if;

  select string_agg(distinct k, ', ' order by k)
  into v_bad_receipt_keys
  from app_private.command_receipts cr,
       jsonb_object_keys(cr.result_payload) as k
  where cr.church_id = v_church_id
    and cr.action = 'update_church_member_admin'
    and (
      k not in ('member_id', 'display_name', 'status', 'updated_at')
      or k ilike '%email%'
    );
  if v_bad_receipt_keys is not null then
    raise exception 'ERRO: payload de recibo contém chave inesperada ou de e-mail: %', v_bad_receipt_keys;
  end if;

  raise notice 'ENSAIO 031 (#147) APROVADO COM SUCESSO! (3 convites intocados, U+000B/v/120/121 conferidos no banco, 5 auditorias e 5 recibos sem e-mail)';
end;
$$;

rollback;
