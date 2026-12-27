-- ==============================================================================
-- 034_assign_event_participant_item_nulo.sql
-- Correção de defeito em public.assign_event_participant (015_liturgical_dependencies)
--
-- Defeito: alocação sem item de cronograma (p_item_id nulo) falhava com
-- "record v_item is not assigned yet". PL/pgSQL avalia os campos de v_item em
-- expressões com AND mesmo quando a primeira parte é falsa, e v_item (record)
-- só era atribuído quando há item.
--
-- Correção mínima: v_item passa a ser rowtype de app_private.event_items, sempre
-- definido (campos nulos sem item), e o select do item carrega a linha inteira.
-- Demais regras, locks, auditoria e recibo permanecem iguais à 015.
--
-- Não aplicar no PILOTO nesta sprint. Aplicar no TESTE somente após autorização
-- expressa e ensaio em transação com ROLLBACK.
-- ==============================================================================

begin;

-- Guarda de codificação (issue #195). Manter idêntica em toda migração, logo após o begin;
-- 1) Trava: em sessão fora de UTF8, deixa pendente uma restrição adiada já violada, e o
--    commit falha. Sobrevive ao ON_ERROR_ROLLBACK do psql, que descartaria apenas o erro
--    do passo 2 e deixaria a migração prosseguir. Em UTF8 não cria nada.
do $trava$
begin
  if current_setting('server_encoding') <> 'UTF8' or pg_client_encoding() <> 'UTF8' then
    create temp table trava_codificacao (
      x integer constraint sessao_fora_de_utf8_nada_foi_gravado unique deferrable initially deferred
    );
    insert into pg_temp.trava_codificacao values (1), (1);
  end if;
end;
$trava$;

-- 2) Aborto com mensagem.
do $preflight$
begin
  if current_setting('server_encoding') <> 'UTF8' or pg_client_encoding() <> 'UTF8' then
    raise exception 'Banco e conexao precisam usar UTF8 (client_encoding=%).', pg_client_encoding();
  end if;
end;
$preflight$;

create or replace function public.assign_event_participant(
  p_church_id uuid,
  p_command_id uuid,
  p_event_id uuid,
  p_team_id uuid,
  p_member_id uuid,
  p_item_id uuid default null,
  p_team_role_id uuid default null,
  p_notes text default null
)
returns table (
  command_id uuid,
  action text,
  church_id uuid,
  result_entity_id uuid,
  result_payload jsonb,
  created_at timestamptz
)
language plpgsql
volatile
security definer
set search_path = ''
set statement_timeout = '5s'
as $function$
declare
  v_user_id uuid;
  v_caller_member_id uuid;
  v_is_admin boolean;
  v_member record;
  v_team record;
  v_event record;
  v_item app_private.event_items%rowtype;
  v_notes_clean text;
  v_params_hash bytea;
  v_existing_receipt record;
  v_asg_id uuid;
  v_payload jsonb;
  v_created_at timestamptz;
  c_action constant text := 'assign_event_participant';
begin
  -- A revalidação exige visibilidade de commits ocorridos durante a espera.
  if current_setting('transaction_isolation') <> 'read committed' then
    raise exception 'Contexto transacional não autorizado: utilize READ COMMITTED.' using errcode = '42501';
  end if;

  v_user_id := (select auth.uid());
  if v_user_id is null then
    raise exception 'Não autenticado.' using errcode = '28000';
  end if;

  if p_church_id is null or p_command_id is null or p_event_id is null or p_team_id is null or p_member_id is null then
    raise exception 'Parâmetros obrigatórios ausentes.' using errcode = '22004';
  end if;

  if p_notes is not null then
    v_notes_clean := btrim(normalize(p_notes, NFC));
  end if;

  -- Advisory lock imediato antes de ler autoridade ou recibo
  perform pg_advisory_xact_lock(hashtext(v_user_id::text), hashtext(p_command_id::text));

  select ca.member_id, ca.is_admin
  into v_caller_member_id, v_is_admin
  from app_private.church_access ca
  join auth.users u on u.id = ca.user_id
  join app_private.churches c on c.id = ca.church_id
  join app_private.members m on m.id = ca.member_id and m.church_id = ca.church_id
  where ca.user_id = v_user_id
    and ca.church_id = p_church_id
    and ca.status = 'active'
    and ca.onboarding_completed_at is not null
    and c.status = 'active'
    and m.status = 'active'
    and u.email_confirmed_at is not null
    and u.deleted_at is null
    and not coalesce(u.is_anonymous, false)
    and (u.banned_until is null or u.banned_until <= clock_timestamp());

  if v_caller_member_id is null then
    raise exception 'Acesso não autorizado nesta igreja.' using errcode = '42501';
  end if;

  v_params_hash := pg_catalog.sha256(convert_to(jsonb_build_object(
    'action', c_action,
    'church_id', p_church_id,
    'event_id', p_event_id,
    'team_id', p_team_id,
    'member_id', p_member_id,
    'item_id', p_item_id,
    'team_role_id', p_team_role_id,
    'notes', v_notes_clean
  )::text, 'UTF8'));

  select cr.command_id, cr.action, cr.church_id, cr.result_entity_id, cr.result_payload, cr.created_at, cr.params_hash
  into v_existing_receipt
  from app_private.command_receipts cr
  where cr.user_id = v_user_id
    and cr.command_id = p_command_id;

  if v_existing_receipt.command_id is not null then
    if not coalesce(v_is_admin, false) and not exists (
      select 1 from app_private.teams as t
      where t.church_id = p_church_id and t.id = p_team_id and t.leader_member_id = v_caller_member_id
    ) and not exists (
      select 1 from app_private.events as e
      where e.church_id = p_church_id and e.id = p_event_id and e.liturgy_leader_member_id = v_caller_member_id
    ) then
      raise exception 'Apenas o líder desta equipe, o líder de liturgia ou administrador podem alocar participantes.' using errcode = '42501';
    end if;
    if v_existing_receipt.action <> c_action or v_existing_receipt.church_id <> p_church_id then
      raise exception 'Identificador de comando já utilizado para outra operação.' using errcode = 'P0020';
    end if;
    if v_existing_receipt.params_hash <> v_params_hash then
      raise exception 'Comando já executado com parâmetros divergentes.' using errcode = 'P0020';
    end if;
    return query
    select v_existing_receipt.command_id, v_existing_receipt.action, v_existing_receipt.church_id,
           v_existing_receipt.result_entity_id, v_existing_receipt.result_payload, v_existing_receipt.created_at;
    return;
  end if;

  -- Ordem canônica rigorosa de aquisição de locks (B2-04):
  -- members (FOR UPDATE) -> teams (FOR SHARE) -> events (FOR SHARE) -> event_items (FOR SHARE) -> team_memberships -> member_qualifications

  -- 1) Bloqueia o membro candidato FOR UPDATE para serializar concorrentes com o mesmo membro
  select m.id, m.status
  into v_member
  from app_private.members as m
  where m.church_id = p_church_id and m.id = p_member_id
  for update;

  if v_member.id is null or v_member.status <> 'active' then
    raise exception 'Membro não encontrado ou inativo nesta igreja.' using errcode = 'P0020';
  end if;

  -- 2) Bloqueia a equipe
  select t.id, t.leader_member_id, t.status
  into v_team
  from app_private.teams as t
  where t.church_id = p_church_id and t.id = p_team_id
  for share;

  if v_team.id is null or v_team.status <> 'active' then
    raise exception 'Equipe não encontrada ou inativa nesta igreja.' using errcode = 'P0020';
  end if;

  -- 3) Bloqueia o evento
  select e.id, e.status, e.planned_start_at, e.planned_end_at, e.liturgy_leader_member_id
  into v_event
  from app_private.events as e
  where e.church_id = p_church_id and e.id = p_event_id
  for share;

  if v_event.id is null then
    raise exception 'Evento não encontrado nesta igreja.' using errcode = 'P0020';
  end if;

  if v_event.status not in ('scheduled', 'in_progress') then
    raise exception 'Não é possível alocar participantes em eventos finalizados ou cancelados.' using errcode = 'P0020';
  end if;

  -- 4) Bloqueia o item do cronograma se aplicável
  if p_item_id is not null then
    select ei.*
    into v_item
    from app_private.event_items as ei
    where ei.church_id = p_church_id and ei.event_id = p_event_id and ei.id = p_item_id
    for share;

    if v_item.id is null or v_item.status not in ('pending', 'in_progress') then
      raise exception 'Item do cronograma não pertence a este evento ou já foi finalizado/cancelado.' using errcode = 'P0020';
    end if;
  end if;

  -- 6) Bloqueia e verifica vínculo ativo na equipe
  if not exists (
    select 1
    from app_private.team_memberships as tm
    where tm.church_id = p_church_id and tm.team_id = p_team_id and tm.member_id = p_member_id and tm.status = 'active'
    for share
  ) then
    raise exception 'Membro não integra ativamente esta equipe.' using errcode = 'P0020';
  end if;

  -- 7) Bloqueia e verifica função e aptidão homologada
  if p_team_role_id is not null then
    if not exists (
      select 1
      from app_private.team_roles as tr
      where tr.church_id = p_church_id and tr.team_id = p_team_id and tr.id = p_team_role_id and tr.status = 'active'
      for share
    ) then
      raise exception 'Função técnica não pertence a esta equipe ou está inativa.' using errcode = 'P0020';
    end if;

    if not exists (
      select 1
      from app_private.member_qualifications as mq
      where mq.church_id = p_church_id and mq.team_id = p_team_id and mq.team_role_id = p_team_role_id
        and mq.member_id = p_member_id and mq.status = 'active'
      for share
    ) then
      raise exception 'Membro não possui aptidão ativa homologada para esta função.' using errcode = 'P0020';
    end if;
  end if;

  -- B2-03: Decisão final de autoridade após TODOS os locks explícitos deste caminho.
  -- Em READ COMMITTED, esta consulta VOLATILE vê revogações comitadas durante a espera.
  -- A autorização antecede os efeitos; replay continua validando o contexto atual no preâmbulo.
  select ca.member_id, ca.is_admin
  into v_caller_member_id, v_is_admin
  from app_private.church_access ca
  join auth.users u on u.id = ca.user_id
  join app_private.churches c on c.id = ca.church_id
  join app_private.members m on m.id = ca.member_id and m.church_id = ca.church_id
  where ca.user_id = v_user_id
    and ca.church_id = p_church_id
    and ca.status = 'active'
    and ca.onboarding_completed_at is not null
    and c.status = 'active'
    and m.status = 'active'
    and u.email_confirmed_at is not null
    and u.deleted_at is null
    and not coalesce(u.is_anonymous, false)
    and (u.banned_until is null or u.banned_until <= clock_timestamp());

  if v_caller_member_id is null then
    raise exception 'Acesso não autorizado nesta igreja.' using errcode = '42501';
  end if;

  -- 5) Fronteira de permissão (B2-03):
  -- Para atividades principais de itens litúrgicos: líder da equipe realoca enquanto o item não começou (status = 'pending').
  -- Após o início do item (in_progress), somente o líder de liturgia designado pode alterar.
  -- Para apoios paralelos ou alocações gerais do culto (sem item específico): usa-se o início real do culto.
  if p_item_id is not null and v_item.item_nature = 'liturgical' then
    if v_item.status = 'pending' then
      if not coalesce(v_is_admin, false) and (v_team.leader_member_id is null or v_team.leader_member_id <> v_caller_member_id) then
        raise exception 'Apenas o líder desta equipe ou administrador pode alocar participantes antes do início do item.' using errcode = '42501';
      end if;
    elsif v_item.status = 'in_progress' then
      if v_event.liturgy_leader_member_id is null or v_event.liturgy_leader_member_id <> v_caller_member_id then
        raise exception 'Durante a execução deste item litúrgico, apenas o líder de liturgia designado pode realizar alocações.' using errcode = '42501';
      end if;
    else
      raise exception 'Item do cronograma não permite alterações no estado atual.' using errcode = 'P0020';
    end if;
  else
    if v_event.status = 'scheduled' then
      if not coalesce(v_is_admin, false) and (v_team.leader_member_id is null or v_team.leader_member_id <> v_caller_member_id) then
        raise exception 'Apenas o líder desta equipe ou administrador pode alocar voluntários antes do culto.' using errcode = '42501';
      end if;
    elsif v_event.status = 'in_progress' then
      if v_event.liturgy_leader_member_id is null or v_event.liturgy_leader_member_id <> v_caller_member_id then
        raise exception 'Durante a execução do culto, apenas o líder de liturgia designado pode realizar alocações.' using errcode = '42501';
      end if;
    else
      raise exception 'Evento não permite alterações no estado atual.' using errcode = 'P0020';
    end if;
  end if;

  -- 8) Checagens de conflito (B2-04 / PRD 160):
  -- Conflito no mesmo evento: mesmo escopo OU item simultâneo diferente (mesma sequência ou ambos em andamento)
  if exists (
    select 1
    from app_private.assignments as a
    left join app_private.event_items as ei on ei.id = a.item_id and ei.church_id = a.church_id and ei.event_id = a.event_id
    where a.church_id = p_church_id
      and a.event_id = p_event_id
      and a.member_id = p_member_id
      and a.status = 'active'
      and (
        (a.item_id is not distinct from p_item_id)
        or (
          p_item_id is not null
          and a.item_id is not null
          and a.item_id <> p_item_id
          and (
            ei.sequence_order = v_item.sequence_order
            or (ei.status = 'in_progress' and v_item.status = 'in_progress')
          )
        )
      )
  ) then
    raise exception 'Membro já possui alocação ativa neste escopo ou em item simultâneo.' using errcode = 'P0020';
  end if;

  -- Conflito com outro evento sobreposto no mesmo horário (PRD 160)
  if exists (
    select 1
    from app_private.assignments as a2
    join app_private.events as e2 on e2.id = a2.event_id and e2.church_id = a2.church_id
    where a2.church_id = p_church_id
      and a2.member_id = p_member_id
      and a2.status = 'active'
      and e2.status in ('scheduled', 'in_progress')
      and e2.id <> p_event_id
      and (e2.planned_start_at < v_event.planned_end_at and e2.planned_end_at > v_event.planned_start_at)
  ) then
    raise exception 'Membro possui conflito de escala com outro evento sobreposto.' using errcode = 'P0020';
  end if;

  -- Inserção qualificada
  insert into app_private.assignments as a (
    church_id, event_id, item_id, team_id, team_role_id, member_id, status, notes
  ) values (
    p_church_id, p_event_id, p_item_id, p_team_id, p_team_role_id, p_member_id, 'active', v_notes_clean
  )
  returning a.id, a.created_at into v_asg_id, v_created_at;

  v_payload := jsonb_build_object(
    'assignment_id', v_asg_id,
    'event_id', p_event_id,
    'item_id', p_item_id,
    'team_id', p_team_id,
    'team_role_id', p_team_role_id,
    'member_id', p_member_id,
    'status', 'active',
    'notes', v_notes_clean
  );

  insert into app_private.audit_entries (
    church_id, action, actor_user_id, actor_source, maintenance_operator,
    target_type, target_id, details, occurred_at
  ) values (
    p_church_id, c_action, v_user_id, 'application', null,
    'assignment', v_asg_id, v_payload, v_created_at
  );

  insert into app_private.command_receipts (
    church_id, user_id, command_id, action, params_hash,
    result_member_id, result_entity_id, result_payload, created_at
  ) values (
    p_church_id, v_user_id, p_command_id, c_action, v_params_hash,
    null, v_asg_id, v_payload, v_created_at
  );

  return query
  select p_command_id, c_action, p_church_id, v_asg_id, v_payload, v_created_at;
end;
$function$;

commit;
