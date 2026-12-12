-- ============================================================================
-- 030_rehearsal_church_liturgy_leaders.sql
-- Roteiro de ensaio reversível (BEGIN ... ROLLBACK) para a Issue #150.
-- Executar somente em banco de laboratório ou teste com autorização expressa.
-- Cobre critérios 1 a 7, incluindo cenário de 5 líderes e recusas 42501.
-- ============================================================================

begin;

do $$
declare
  v_church_id uuid := gen_random_uuid();
  v_admin_user uuid := gen_random_uuid();
  v_admin_member uuid := gen_random_uuid();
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
  v_evt_id uuid;
  v_count int;
  v_audit_count int;
  v_sqlstate text;
  v_cmd uuid;
begin
  -- Setup de fixture isolado sob ROLLBACK
  insert into auth.users (id, email, email_confirmed_at, raw_app_meta_data, raw_user_meta_data, aud, role)
  values
    (v_admin_user, 'ensaio150.admin@exemplo.com', clock_timestamp(), '{}'::jsonb, '{}'::jsonb, 'authenticated', 'authenticated'),
    (v_team_leader_user, 'ensaio150.teamleader@exemplo.com', clock_timestamp(), '{}'::jsonb, '{}'::jsonb, 'authenticated', 'authenticated'),
    (v_common_user, 'ensaio150.common@exemplo.com', clock_timestamp(), '{}'::jsonb, '{}'::jsonb, 'authenticated', 'authenticated'),
    (v_l1_dom_user, 'ensaio150.litdom@exemplo.com', clock_timestamp(), '{}'::jsonb, '{}'::jsonb, 'authenticated', 'authenticated');

  insert into app_private.churches (id, name, timezone, status, created_by_user_id)
  values (v_church_id, 'Igreja Ensaio 150', 'America/Sao_Paulo', 'active', v_admin_user);

  insert into app_private.members (id, church_id, display_name, status, created_by_user_id)
  values
    (v_admin_member, v_church_id, 'Admin Ensaio 150', 'active', v_admin_user),
    (v_team_leader_member, v_church_id, 'Líder Equipe Fora Lista', 'active', v_admin_user),
    (v_common_member, v_church_id, 'Membro Comum Fora Lista', 'active', v_admin_user),
    (v_l1_dom_member, v_church_id, 'Líder Liturgia Domingo', 'active', v_admin_user),
    (v_l2_qua_member, v_church_id, 'Líder Liturgia Quarta', 'active', v_admin_user),
    (v_l3_sab1_member, v_church_id, 'Líder Liturgia Sábado 1', 'active', v_admin_user),
    (v_l4_sab2_member, v_church_id, 'Líder Liturgia Sábado 2', 'active', v_admin_user),
    (v_l5_sab3_member, v_church_id, 'Líder Liturgia Sábado 3', 'active', v_admin_user);

  insert into app_private.church_access (church_id, user_id, member_id, is_admin, status, onboarding_completed_at)
  values
    (v_church_id, v_admin_user, v_admin_member, true, 'active', clock_timestamp()),
    (v_church_id, v_team_leader_user, v_team_leader_member, false, 'active', clock_timestamp()),
    (v_church_id, v_common_user, v_common_member, false, 'active', clock_timestamp()),
    (v_church_id, v_l1_dom_user, v_l1_dom_member, false, 'active', clock_timestamp());

  -- Equipe com líder que NÃO está na lista de liturgia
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

  -- CA3: Líder da lista (não admin) NÃO pode adicionar nem remover (42501)
  perform set_config('request.jwt.claim.sub', v_l1_dom_user::text, true);
  begin
    perform * from public.add_church_liturgy_leader(v_church_id, gen_random_uuid(), v_common_member);
    raise exception 'ERRO: líder da lista conseguiu adicionar membro!';
  exception when others then
    get stacked diagnostics v_sqlstate = returned_sqlstate;
    if v_sqlstate <> '42501' then
      raise exception 'Esperado 42501 em add por não-admin, obtido %', v_sqlstate;
    end if;
  end;

  begin
    perform * from public.remove_church_liturgy_leader(v_church_id, gen_random_uuid(), v_l1_dom_member);
    raise exception 'ERRO: líder da lista conseguiu remover a si mesmo!';
  exception when others then
    get stacked diagnostics v_sqlstate = returned_sqlstate;
    if v_sqlstate <> '42501' then
      raise exception 'Esperado 42501 em remove por não-admin, obtido %', v_sqlstate;
    end if;
  end;

  -- CA5: Membro da lista (não admin) PODE criar evento
  v_cmd := gen_random_uuid();
  select result_entity_id into v_evt_id
  from public.create_church_event_edition(
    v_church_id,
    v_cmd,
    'Culto de Domingo Ensaio 150',
    'Culto',
    '2026-12-20T19:00:00-03:00'::timestamptz,
    '2026-12-20T21:00:00-03:00'::timestamptz,
    v_l1_dom_member,
    'warn'
  );
  if v_evt_id is null then
    raise exception 'Evento não criado por líder da lista.';
  end if;

  -- CA5: Líder de equipe fora da lista (não admin) NÃO pode criar evento (42501)
  perform set_config('request.jwt.claim.sub', v_team_leader_user::text, true);
  begin
    perform * from public.create_church_event_edition(
      v_church_id,
      gen_random_uuid(),
      'Culto Indevido Líder Equipe',
      'Culto',
      '2026-12-21T19:00:00-03:00'::timestamptz,
      '2026-12-21T21:00:00-03:00'::timestamptz,
      null,
      'warn'
    );
    raise exception 'ERRO: líder de equipe fora da lista conseguiu criar evento!';
  exception when others then
    get stacked diagnostics v_sqlstate = returned_sqlstate;
    if v_sqlstate <> '42501' then
      raise exception 'Esperado 42501 para líder de equipe fora da lista, obtido %', v_sqlstate;
    end if;
  end;

  -- CA5: Membro comum fora da lista NÃO pode criar evento (42501)
  perform set_config('request.jwt.claim.sub', v_common_user::text, true);
  begin
    perform * from public.create_church_event_edition(
      v_church_id,
      gen_random_uuid(),
      'Culto Indevido Membro Comum',
      'Culto',
      '2026-12-22T19:00:00-03:00'::timestamptz,
      '2026-12-22T21:00:00-03:00'::timestamptz,
      null,
      'warn'
    );
    raise exception 'ERRO: membro comum conseguiu criar evento!';
  exception when others then
    get stacked diagnostics v_sqlstate = returned_sqlstate;
    if v_sqlstate <> '42501' then
      raise exception 'Esperado 42501 para membro comum, obtido %', v_sqlstate;
    end if;
  end;

  -- CA4: Admin tentando designar membro FORA da lista é recusado (P0020)
  perform set_config('request.jwt.claim.sub', v_admin_user::text, true);
  begin
    perform * from public.assign_event_liturgy_leader(
      v_church_id,
      gen_random_uuid(),
      v_evt_id,
      v_common_member,
      1
    );
    raise exception 'ERRO: admin conseguiu designar membro fora da lista!';
  exception when others then
    get stacked diagnostics v_sqlstate = returned_sqlstate;
    if v_sqlstate <> 'P0020' then
      raise exception 'Esperado P0020 para membro fora da lista em assign_event_liturgy_leader, obtido %', v_sqlstate;
    end if;
  end;

  -- CA1 e CA6: Admin remove um líder e auditorias são gravadas
  perform * from public.remove_church_liturgy_leader(v_church_id, gen_random_uuid(), v_l5_sab3_member);

  select count(*) into v_count from public.list_church_liturgy_leaders(v_church_id);
  if v_count <> 4 then
    raise exception 'Esperados 4 líderes após remoção, obtidos %', v_count;
  end if;

  reset role;
  select count(*) into v_audit_count
  from app_private.audit_entries
  where church_id = v_church_id
    and action in ('add_church_liturgy_leader', 'remove_church_liturgy_leader');
  if v_audit_count <> 6 then
    raise exception 'Esperadas 6 entradas de auditoria (5 add + 1 remove), obtidas %', v_audit_count;
  end if;

  raise notice 'ENSAIO 030 (#150) APROVADO COM SUCESSO!';
end;
$$;

rollback;
