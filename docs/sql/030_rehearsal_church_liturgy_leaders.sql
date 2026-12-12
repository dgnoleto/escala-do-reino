-- ============================================================================
-- 030_rehearsal_church_liturgy_leaders.sql
-- Roteiro de ensaio reversível (BEGIN ... ROLLBACK) para a Issue #150.
-- Revisão corretiva 2 — pós-revisão completa do Codex (12/12/2026):
--   - Prepara DOIS administradores elegíveis ativos (v_admin_user e v_admin2_user)
--     para manter o trigger de continuidade administrativa ativo (sem 23514) ao
--     revogar v_admin_user e testar replay com 42501.
--   - Inclui cobertura completa da RPC legada public.create_church_event
--     (sucesso por líder da lista indicando outro líder da lista, recusa 42501
--      para líder de equipe fora da lista e membro comum, P0020 para alvo fora
--      da lista e replay pós-remoção da lista retornando 42501).
--   - Conflito concorrente de versão em duas sessões independentes fica nos
--     scripts dedicados docs/sql/concurrency/030_concurrency_session_a.sql e
--     030_concurrency_session_b.sql.
-- ============================================================================

begin;

do $$
declare
  v_church_id uuid := gen_random_uuid();
  v_admin_user uuid := gen_random_uuid();
  v_admin_member uuid := gen_random_uuid();
  v_admin2_user uuid := gen_random_uuid();
  v_admin2_member uuid := gen_random_uuid();
  v_team_leader_user uuid := gen_random_uuid();
  v_team_leader_member uuid := gen_random_uuid();
  v_common_user uuid := gen_random_uuid();
  v_common_member uuid := gen_random_uuid();
  v_l1_dom_user uuid := gen_random_uuid();
  v_l1_dom_member uuid := gen_random_uuid();
  v_l2_qua_member uuid := gen_random_uuid();
  v_l3_sab1_member uuid := gen_random_uuid();
  v_l4_sab2_member uuid := gen_random_uuid();
  v_l5_sab3_member uuid := gen_random_uuid();
  v_team_id uuid := gen_random_uuid();
  v_now timestamptz := clock_timestamp();
  v_evt_id uuid;
  v_evt_legacy_id uuid;
  v_count int;
  v_audit_count int;
  v_sqlstate text;
  v_msg text;
  v_cmd_create uuid := gen_random_uuid();
  v_cmd_create_legacy uuid := gen_random_uuid();
  v_cmd_assign uuid := gen_random_uuid();
  v_cmd_remove uuid := gen_random_uuid();
begin
  insert into auth.users (id, email, email_confirmed_at, raw_app_meta_data, raw_user_meta_data, aud, role)
  values
    (v_admin_user, 'ensaio150.admin1@exemplo.com', v_now, '{}'::jsonb, '{}'::jsonb, 'authenticated', 'authenticated'),
    (v_admin2_user, 'ensaio150.admin2@exemplo.com', v_now, '{}'::jsonb, '{}'::jsonb, 'authenticated', 'authenticated'),
    (v_team_leader_user, 'ensaio150.teamleader@exemplo.com', v_now, '{}'::jsonb, '{}'::jsonb, 'authenticated', 'authenticated'),
    (v_common_user, 'ensaio150.common@exemplo.com', v_now, '{}'::jsonb, '{}'::jsonb, 'authenticated', 'authenticated'),
    (v_l1_dom_user, 'ensaio150.litdom@exemplo.com', v_now, '{}'::jsonb, '{}'::jsonb, 'authenticated', 'authenticated');

  insert into app_private.churches (id, name, timezone, status, created_by_user_id)
  values (v_church_id, 'Igreja Ensaio 150', 'America/Sao_Paulo', 'active', v_admin_user);

  insert into app_private.members (id, church_id, display_name, status, created_by_user_id)
  values
    (v_admin_member, v_church_id, 'Admin Ensaio 150 - 1', 'active', v_admin_user),
    (v_admin2_member, v_church_id, 'Admin Ensaio 150 - 2', 'active', v_admin_user),
    (v_team_leader_member, v_church_id, 'Líder Equipe Fora Lista', 'active', v_admin_user),
    (v_common_member, v_church_id, 'Membro Comum Fora Lista', 'active', v_admin_user),
    (v_l1_dom_member, v_church_id, 'Líder Liturgia Domingo', 'active', v_admin_user),
    (v_l2_qua_member, v_church_id, 'Líder Liturgia Quarta', 'active', v_admin_user),
    (v_l3_sab1_member, v_church_id, 'Líder Liturgia Sábado 1', 'active', v_admin_user),
    (v_l4_sab2_member, v_church_id, 'Líder Liturgia Sábado 2', 'active', v_admin_user),
    (v_l5_sab3_member, v_church_id, 'Líder Liturgia Sábado 3', 'active', v_admin_user);

  -- Dois admins elegíveis ativos para permitir revogação de v_admin_user mantendo trigger ativo
  insert into app_private.church_access (
    church_id, user_id, member_id, is_admin, status, onboarding_completed_at, granted_by_user_id, granted_at
  ) values
    (v_church_id, v_admin_user, v_admin_member, true, 'active', v_now, v_admin_user, v_now),
    (v_church_id, v_admin2_user, v_admin2_member, true, 'active', v_now, v_admin_user, v_now),
    (v_church_id, v_team_leader_user, v_team_leader_member, false, 'active', v_now, v_admin_user, v_now),
    (v_church_id, v_common_user, v_common_member, false, 'active', v_now, v_admin_user, v_now),
    (v_church_id, v_l1_dom_user, v_l1_dom_member, false, 'active', v_now, v_admin_user, v_now);

  insert into app_private.teams (id, church_id, name, leader_member_id, status)
  values (v_team_id, v_church_id, 'Louvor Ensaio', v_team_leader_member, 'active');

  -- CA1, CA2, CA6, CA7: Admin adiciona 5 líderes (nenhum precisa ser líder de equipe)
  perform set_config('request.jwt.claim.sub', v_admin_user::text, true);
  perform set_config('role', 'authenticated', true);

  perform * from public.add_church_liturgy_leader(v_church_id, gen_random_uuid(), v_l1_dom_member);
  perform * from public.add_church_liturgy_leader(v_church_id, gen_random_uuid(), v_l2_qua_member);
  perform * from public.add_church_liturgy_leader(v_church_id, gen_random_uuid(), v_l3_sab1_member);
  perform * from public.add_church_liturgy_leader(v_church_id, gen_random_uuid(), v_l4_sab2_member);
  perform * from public.add_church_liturgy_leader(v_church_id, gen_random_uuid(), v_l5_sab3_member);

  select count(*) into v_count from public.list_church_liturgy_leaders(v_church_id);
  if v_count <> 5 then
    raise exception 'Esperados 5 líderes na lista, obtidos %', v_count;
  end if;

  -- Recusa uniforme 42501 para igreja inexistente
  begin
    perform * from public.add_church_liturgy_leader(gen_random_uuid(), gen_random_uuid(), v_common_member);
    raise exception 'ERRO: aceitou igreja inexistente!';
  exception when others then
    get stacked diagnostics v_sqlstate = returned_sqlstate, v_msg = message_text;
    if v_sqlstate <> '42501' or v_msg <> 'Acesso administrativo não autorizado nesta igreja.' then
      raise exception 'Recusa não uniforme para igreja inexistente: % / %', v_sqlstate, v_msg;
    end if;
  end;

  -- CA3: Líder da lista (não admin) NÃO pode adicionar nem remover (42501 uniforme)
  perform set_config('request.jwt.claim.sub', v_l1_dom_user::text, true);
  begin
    perform * from public.add_church_liturgy_leader(v_church_id, gen_random_uuid(), v_common_member);
    raise exception 'ERRO: líder da lista conseguiu adicionar!';
  exception when others then
    get stacked diagnostics v_sqlstate = returned_sqlstate, v_msg = message_text;
    if v_sqlstate <> '42501' or v_msg <> 'Acesso administrativo não autorizado nesta igreja.' then
      raise exception 'Esperado 42501 uniforme em add, obtido % / %', v_sqlstate, v_msg;
    end if;
  end;

  begin
    perform * from public.remove_church_liturgy_leader(v_church_id, gen_random_uuid(), v_l1_dom_member);
    raise exception 'ERRO: líder da lista conseguiu remover a si mesmo!';
  exception when others then
    get stacked diagnostics v_sqlstate = returned_sqlstate, v_msg = message_text;
    if v_sqlstate <> '42501' or v_msg <> 'Acesso administrativo não autorizado nesta igreja.' then
      raise exception 'Esperado 42501 uniforme em remove, obtido % / %', v_sqlstate, v_msg;
    end if;
  end;

  -- CA5 + Contrato confirmado (RPC principal): membro da lista cria edição indicando OUTRO membro da lista
  select result_entity_id into v_evt_id
  from public.create_church_event_edition(
    v_church_id,
    v_cmd_create,
    'Culto Quarta Criado por Líder Domingo',
    'Culto',
    '2026-12-20T19:00:00-03:00'::timestamptz,
    '2026-12-20T21:00:00-03:00'::timestamptz,
    v_l2_qua_member,
    'warn'
  );
  if v_evt_id is null then
    raise exception 'Evento não criado via create_church_event_edition por líder da lista.';
  end if;

  -- CA5 + Contrato confirmado (RPC legada create_church_event): membro da lista cria evento indicando OUTRO membro da lista
  select result_entity_id into v_evt_legacy_id
  from public.create_church_event(
    v_church_id,
    v_cmd_create_legacy,
    'Culto Legado Criado por Líder Domingo',
    'culto',
    '2026-12-22T19:00:00-03:00'::timestamptz,
    '2026-12-22T21:00:00-03:00'::timestamptz,
    v_l2_qua_member
  );
  if v_evt_legacy_id is null then
    raise exception 'Evento não criado via RPC legada create_church_event por líder da lista.';
  end if;

  -- RPC legada create_church_event: indicar membro FORA da lista -> P0020
  begin
    perform * from public.create_church_event(
      v_church_id, gen_random_uuid(), 'Legado Alvo Fora Lista', 'culto',
      '2026-12-23T19:00:00-03:00'::timestamptz, '2026-12-23T21:00:00-03:00'::timestamptz, v_common_member
    );
    raise exception 'ERRO: create_church_event aceitou membro fora da lista!';
  exception when others then
    get stacked diagnostics v_sqlstate = returned_sqlstate;
    if v_sqlstate <> 'P0020' then
      raise exception 'Esperado P0020 em create_church_event com alvo fora da lista, obtido %', v_sqlstate;
    end if;
  end;

  -- Não autorizado tentando assign_event_liturgy_leader com alvo/evento inexistente -> 42501 (P0020 NÃO vaza!)
  begin
    perform * from public.assign_event_liturgy_leader(v_church_id, gen_random_uuid(), gen_random_uuid(), gen_random_uuid(), 99);
    raise exception 'ERRO: não-admin conseguiu designar!';
  exception when others then
    get stacked diagnostics v_sqlstate = returned_sqlstate;
    if v_sqlstate <> '42501' then
      raise exception 'P0020 vazou para não-admin em assign_event_liturgy_leader! Obtido: %', v_sqlstate;
    end if;
  end;

  -- CA5: Líder de equipe fora da lista NÃO cria evento em NENHUMA das duas RPCs (42501)
  perform set_config('request.jwt.claim.sub', v_team_leader_user::text, true);
  begin
    perform * from public.create_church_event_edition(
      v_church_id, gen_random_uuid(), 'Indevido Equipe Edition', 'Culto',
      '2026-12-21T19:00:00-03:00'::timestamptz, '2026-12-21T21:00:00-03:00'::timestamptz, null, 'warn'
    );
    raise exception 'ERRO: líder de equipe fora da lista conseguiu criar via create_church_event_edition!';
  exception when others then
    get stacked diagnostics v_sqlstate = returned_sqlstate;
    if v_sqlstate <> '42501' then
      raise exception 'Esperado 42501 em create_church_event_edition para líder de equipe fora da lista, obtido %', v_sqlstate;
    end if;
  end;

  begin
    perform * from public.create_church_event(
      v_church_id, gen_random_uuid(), 'Indevido Equipe Legado', 'culto',
      '2026-12-21T19:00:00-03:00'::timestamptz, '2026-12-21T21:00:00-03:00'::timestamptz, null
    );
    raise exception 'ERRO: líder de equipe fora da lista conseguiu criar via create_church_event!';
  exception when others then
    get stacked diagnostics v_sqlstate = returned_sqlstate;
    if v_sqlstate <> '42501' then
      raise exception 'Esperado 42501 em create_church_event para líder de equipe fora da lista, obtido %', v_sqlstate;
    end if;
  end;

  -- CA5: Membro comum NÃO cria evento via RPC legada create_church_event (42501)
  perform set_config('request.jwt.claim.sub', v_common_user::text, true);
  begin
    perform * from public.create_church_event(
      v_church_id, gen_random_uuid(), 'Indevido Comum Legado', 'culto',
      '2026-12-21T19:00:00-03:00'::timestamptz, '2026-12-21T21:00:00-03:00'::timestamptz, null
    );
    raise exception 'ERRO: membro comum conseguiu criar via create_church_event!';
  exception when others then
    get stacked diagnostics v_sqlstate = returned_sqlstate;
    if v_sqlstate <> '42501' then
      raise exception 'Esperado 42501 em create_church_event para membro comum, obtido %', v_sqlstate;
    end if;
  end;

  -- CA4: Admin designa membro da lista (v1 -> v2) e rejeita versão obsoleta (v1 -> P0020)
  -- (A prova concorrente real em 2 sessões independentes está em 030_concurrency_session_a/b.sql)
  perform set_config('request.jwt.claim.sub', v_admin_user::text, true);
  perform * from public.assign_event_liturgy_leader(v_church_id, v_cmd_assign, v_evt_id, v_l3_sab1_member, 1);

  begin
    perform * from public.assign_event_liturgy_leader(v_church_id, gen_random_uuid(), v_evt_id, v_l4_sab2_member, 1);
    raise exception 'ERRO: versão obsoleta aceita em assign_event_liturgy_leader!';
  exception when others then
    get stacked diagnostics v_sqlstate = returned_sqlstate;
    if v_sqlstate <> 'P0020' then
      raise exception 'Esperado P0020 em versão obsoleta, obtido %', v_sqlstate;
    end if;
  end;

  -- Admin remove v_l5_sab3_member e v_l1_dom_member da lista
  perform * from public.remove_church_liturgy_leader(v_church_id, v_cmd_remove, v_l5_sab3_member);
  perform * from public.remove_church_liturgy_leader(v_church_id, gen_random_uuid(), v_l1_dom_member);

  -- Replay após revogação na criação de edição E na RPC legada (v_l1_dom_user removido da lista -> 42501!)
  perform set_config('request.jwt.claim.sub', v_l1_dom_user::text, true);
  begin
    perform * from public.create_church_event_edition(
      v_church_id, v_cmd_create, 'Culto Quarta Criado por Líder Domingo', 'Culto',
      '2026-12-20T19:00:00-03:00'::timestamptz, '2026-12-20T21:00:00-03:00'::timestamptz, v_l2_qua_member, 'warn'
    );
    raise exception 'ERRO: replay de create_church_event_edition aceito após remoção da lista!';
  exception when others then
    get stacked diagnostics v_sqlstate = returned_sqlstate;
    if v_sqlstate <> '42501' then
      raise exception 'Esperado 42501 no replay pós-remoção (edition), obtido %', v_sqlstate;
    end if;
  end;

  begin
    perform * from public.create_church_event(
      v_church_id, v_cmd_create_legacy, 'Culto Legado Criado por Líder Domingo', 'culto',
      '2026-12-22T19:00:00-03:00'::timestamptz, '2026-12-22T21:00:00-03:00'::timestamptz, v_l2_qua_member
    );
    raise exception 'ERRO: replay de create_church_event aceito após remoção da lista!';
  exception when others then
    get stacked diagnostics v_sqlstate = returned_sqlstate;
    if v_sqlstate <> '42501' then
      raise exception 'Esperado 42501 no replay pós-remoção (legada), obtido %', v_sqlstate;
    end if;
  end;

  -- Replay após revogação de admin (v_admin2_user segue ativo -> trigger de último admin continua ATIVO!)
  reset role;
  update app_private.church_access set is_admin = false where church_id = v_church_id and user_id = v_admin_user;

  perform set_config('request.jwt.claim.sub', v_admin_user::text, true);
  perform set_config('role', 'authenticated', true);

  begin
    perform * from public.assign_event_liturgy_leader(v_church_id, v_cmd_assign, v_evt_id, v_l3_sab1_member, 1);
    raise exception 'ERRO: replay de assign_event_liturgy_leader aceito após revogação de admin!';
  exception when others then
    get stacked diagnostics v_sqlstate = returned_sqlstate;
    if v_sqlstate <> '42501' then
      raise exception 'Esperado 42501 no replay de designação pós-revogação, obtido %', v_sqlstate;
    end if;
  end;

  begin
    perform * from public.remove_church_liturgy_leader(v_church_id, v_cmd_remove, v_l5_sab3_member);
    raise exception 'ERRO: replay de remove_church_liturgy_leader aceito após revogação de admin!';
  exception when others then
    get stacked diagnostics v_sqlstate = returned_sqlstate;
    if v_sqlstate <> '42501' then
      raise exception 'Esperado 42501 no replay de remoção pós-revogação, obtido %', v_sqlstate;
    end if;
  end;

  reset role;
  select count(*) into v_audit_count
  from app_private.audit_entries
  where church_id = v_church_id
    and action in ('add_church_liturgy_leader', 'remove_church_liturgy_leader');
  if v_audit_count <> 7 then
    raise exception 'Esperadas 7 entradas de auditoria (5 add + 2 remove), obtidas %', v_audit_count;
  end if;

  raise notice 'ENSAIO 030 (#150) APROVADO COM SUCESSO!';
end;
$$;

rollback;
