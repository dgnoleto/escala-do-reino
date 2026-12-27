-- ============================================================================
-- 032_verify_manage_church_admin_replay_auth.sql
-- Conferência somente leitura — Migração 032 (Issue #148, 25/12/2026)
-- Valida assinatura, SECURITY DEFINER, search_path, statement_timeout, ACLs
-- e ordem dos blocos (autoridade antes de idempotência) em
-- public.manage_church_admin(uuid, uuid, text, uuid).
-- ============================================================================

do $$
declare
  v_oid oid;
  v_overload_count integer;
  v_secdef boolean;
  v_config text[];
  v_fn_def text;
  v_pos_lock_cmd integer;
  v_pos_lock_cont integer;
  v_pos_auth integer;
  v_pos_42501 integer;
  v_pos_receipt integer;
  v_pos_23505 integer;
  v_pos_1a integer;
  v_block_1a text;
begin
  select count(*)
  into v_overload_count
  from pg_proc p
  join pg_namespace n on n.oid = p.pronamespace
  where n.nspname = 'public'
    and p.proname = 'manage_church_admin';

  if v_overload_count <> 1 then
    raise exception 'VERIFY 032 FALHOU: esperado exatamente 1 sobrecarga de public.manage_church_admin, encontrado %.', v_overload_count;
  end if;

  v_oid := to_regprocedure('public.manage_church_admin(uuid,uuid,text,uuid)');
  if v_oid is null then
    raise exception 'VERIFY 032 FALHOU: assinatura canônica public.manage_church_admin(uuid,uuid,text,uuid) ausente.';
  end if;

  select p.prosecdef, p.proconfig
  into v_secdef, v_config
  from pg_proc p
  where p.oid = v_oid;

  if v_secdef is not true then
    raise exception 'VERIFY 032 FALHOU: public.manage_church_admin não está com SECURITY DEFINER.';
  end if;

  if not ('search_path=""' = any(coalesce(v_config, array[]::text[]))) then
    raise exception 'VERIFY 032 FALHOU: search_path="" ausente em proconfig (%).', v_config;
  end if;

  if not ('statement_timeout=10s' = any(coalesce(v_config, array[]::text[]))) then
    raise exception 'VERIFY 032 FALHOU: statement_timeout=10s ausente em proconfig (%).', v_config;
  end if;

  if not has_function_privilege('authenticated', v_oid, 'EXECUTE') then
    raise exception 'VERIFY 032 FALHOU: role authenticated sem EXECUTE em public.manage_church_admin.';
  end if;

  if has_function_privilege('public', v_oid, 'EXECUTE')
     or has_function_privilege('anon', v_oid, 'EXECUTE')
     or has_function_privilege('service_role', v_oid, 'EXECUTE') then
    raise exception 'VERIFY 032 FALHOU: EXECUTE indevido concedido a public, anon ou service_role.';
  end if;

  v_fn_def := pg_get_functiondef(v_oid);
  v_pos_lock_cmd  := strpos(v_fn_def, 'hashtext(v_uid::text)');
  v_pos_lock_cont := strpos(v_fn_def, 'church_admin_continuity');
  v_pos_auth      := strpos(v_fn_def, 'ca.is_admin = true');
  v_pos_42501     := strpos(v_fn_def, '42501');
  v_pos_receipt   := strpos(v_fn_def, 'from app_private.member_permission_receipts r');
  v_pos_23505     := strpos(v_fn_def, '23505');

  if v_pos_lock_cmd = 0 or v_pos_lock_cont = 0 or v_pos_auth = 0 or v_pos_42501 = 0 or v_pos_receipt = 0 or v_pos_23505 = 0 then
    raise exception 'VERIFY 032 FALHOU: trechos esperados não encontrados no corpo da função.';
  end if;

  if not (v_pos_lock_cmd < v_pos_lock_cont and v_pos_lock_cont < v_pos_auth and v_pos_auth < v_pos_42501 and v_pos_42501 < v_pos_receipt and v_pos_receipt < v_pos_23505) then
    raise exception 'VERIFY 032 FALHOU: ordem dos blocos divergente (lock_cmd=%, lock_cont=%, auth=%, 42501=%, receipt=%, 23505=%).',
      v_pos_lock_cmd, v_pos_lock_cont, v_pos_auth, v_pos_42501, v_pos_receipt, v_pos_23505;
  end if;

  -- Bloco 1a (Opção A): presença, posição entre a trava de continuidade e a autoridade, e filtros essenciais
  v_pos_1a := strpos(v_fn_def, E'-- 1a. Replay de sa\u00EDda volunt\u00E1ria');
  if v_pos_1a = 0 or strpos(v_fn_def, 'from app_private.member_permission_receipts sr') = 0 then
    raise exception 'VERIFY 032 FALHOU: bloco 1a (replay de saída voluntária) ausente.';
  end if;

  if not (v_pos_lock_cont < v_pos_1a and v_pos_1a < v_pos_auth) then
    raise exception 'VERIFY 032 FALHOU: bloco 1a fora da posição esperada (lock_cont=%, 1a=%, auth=%).',
      v_pos_lock_cont, v_pos_1a, v_pos_auth;
  end if;

  v_block_1a := substr(v_fn_def, v_pos_1a, v_pos_auth - v_pos_1a);
  if strpos(v_block_1a, 'if v_action = ''revoke'' then') = 0
     or strpos(v_block_1a, 'sr.user_id = v_uid') = 0
     or strpos(v_block_1a, 'sr.command_id = p_command_id') = 0
     or strpos(v_block_1a, 'sr.church_id = p_church_id') = 0
     or strpos(v_block_1a, 'sr.params = v_params') = 0
     or strpos(v_block_1a, 'sr.params->>''action'' = ''revoke''') = 0
     or strpos(v_block_1a, 'ca.user_id = v_uid') = 0
     or strpos(v_block_1a, 'ca.church_id = p_church_id') = 0
     or strpos(v_block_1a, 'ca.member_id = p_target_member_id') = 0
     or strpos(v_block_1a, 'ca.status = ''active''') = 0 then
    raise exception 'VERIFY 032 FALHOU: filtros essenciais do bloco 1a ausentes (titularidade, command_id, igreja, parâmetros integrais, ação revoke, vínculo operador-alvo ativo).';
  end if;

  raise notice 'VERIFY 032 OK: assinatura, SECURITY DEFINER, search_path, statement_timeout, ACLs e ordem autoridade->idempotência confirmados.';
end;
$$;
