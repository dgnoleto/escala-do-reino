-- ==============================================================================
-- 038_event_roster.sql
-- Migração 038 — Issue #31
-- Montar a escala do culto pela tela, com conflitos verificados no servidor.
--
-- 1. app_private.assignment_conflicts (nova): regra única de conflito de escala.
-- 2. public.assign_event_participant (base: 034) e 3. public.replace_event_participant (base: 015):
--    a) usam a regra única; b) deixam de exigir aptidão: ela orienta a escolha, sem bloquear
--    (decisão do responsável de 10/12/2026); c) a repetição de comando exige a mesma autoridade da
--    operação nova (app_private.can_change_roster). Locks, recibo e auditoria seguem a base; a
--    substituição passa a recusar com P0020 a escala retirada durante a espera pelos locks.
-- 4. public.list_event_assignments (base: 015): a escala inteira só vai para administração, líder do
--    evento e líderes ativos de equipe; os demais recebem a própria participação e as pessoas da
--    etapa pela qual respondem (PRD 10.1). Cada escala ativa traz seus conflitos atuais.
-- 5. public.list_event_item_candidates (nova): integrantes da equipe, aptidões e conflitos.
-- 6. public.remove_event_participant (nova): retira a pessoa antes de o culto e a etapa começarem.
--
-- Nenhuma tabela ou dado existente muda.
--
-- Aplicação, em sessão nova e a partir da raiz do checkout, com PGCLIENTENCODING=UTF8:
--   psql -X -v ON_ERROR_STOP=1 "<conexão>" -f docs/sql/038_event_roster.sql
--
-- ATENÇÃO: tem COMMIT próprio. Não envolver em BEGIN ... ROLLBACK para ensaiar.
-- Ensaio em banco descartável: 038_rehearsal_event_roster.sql, depois desta migração.
-- NÃO executar em TESTE ou PILOTO sem revisão do Codex e autorização expressa.
-- ==============================================================================

begin;

-- Guarda de codificação (issue #195): aborta a transação antes de qualquer escrita.
do $preflight$
begin
  if current_setting('server_encoding') <> 'UTF8' or pg_client_encoding() <> 'UTF8' then
    raise exception 'Banco e conexao precisam usar UTF8 (client_encoding=%).', pg_client_encoding();
  end if;
end;
$preflight$;

set local lock_timeout = '5s';

-- Pré-condição: as três funções substituídas precisam ter o corpo conhecido. Se alguma tiver sido
-- alterada por fora, parar em vez de sobrescrever. chr(13) é ignorado para não depender do fim de linha.
do $base$
declare
  v_base record;
  v_hash text;
begin
  for v_base in
    select * from (values
      ('public.assign_event_participant(uuid, uuid, uuid, uuid, uuid, uuid, uuid, text)', 'c028987027dd3dd268f1f8bd35abfc97'),
      ('public.replace_event_participant(uuid, uuid, uuid, uuid, text, text)', '5b6f40d0731ef82769da7fde4e04811a'),
      ('public.list_event_assignments(uuid, uuid)', '3d96ed2f7a61499f7b65b2f5b7c20c73')
    ) as t(assinatura, esperado)
  loop
    select md5(replace(p.prosrc, chr(13), '')) into v_hash
    from pg_catalog.pg_proc p
    where p.oid = to_regprocedure(v_base.assinatura);

    if v_hash is distinct from v_base.esperado then
      raise exception '% ausente ou diferente da versão esperada (md5=%). Parar e conferir.', v_base.assinatura, v_hash;
    end if;
  end loop;
end;
$base$;

-- ------------------------------------------------------------------------------
-- 1. Regra única de conflito: app_private.assignment_conflicts
--
-- Descreve cada escala ativa da pessoa incompatível com o destino (culto e etapa ou apoio).
-- Lista vazia = sem conflito conhecido. Não prova disponibilidade nem aceite.
--
-- No mesmo culto:
--   - a mesma etapa ou apoio: uma pessoa exerce uma só função nela (cantar, tocar ou dançar no louvor);
--   - apoio com qualquer outra etapa ou apoio: o apoio ocupa a pessoa da preparação ao fim do culto;
--   - etapas da mesma posição, ou duas em execução. Etapas em sequência não conflitam.
-- Em outro culto agendado ou em execução: períodos sobrepostos. O período vai do início, menos a
-- preparação do apoio, até o fim previsto do culto. Períodos que só se encostam não conflitam.
--
-- Sem checagem de acesso: só as funções públicas abaixo a executam, depois de autorizar.
-- ------------------------------------------------------------------------------
create function app_private.assignment_conflicts(
  p_church_id uuid,
  p_event_id uuid,
  p_item_id uuid,
  p_member_id uuid,
  p_ignore_assignment_id uuid default null
)
returns text[]
language sql
stable
set search_path = ''
as $function$
  with target as (
    select
      e.planned_start_at - case when i.item_nature = 'parallel_support'
        then make_interval(mins => coalesce(i.prep_required_minutes, 0)) else interval '0' end as starts_at,
      e.planned_end_at as ends_at,
      i.item_nature,
      i.sequence_order,
      i.status
    from app_private.events as e
    left join app_private.event_items as i
      on i.church_id = e.church_id and i.event_id = e.id and i.id = p_item_id
    where e.church_id = p_church_id and e.id = p_event_id
  ),
  busy as (
    select
      a.event_id, a.item_id, e.title as event_title, e.timezone, e.status as event_status,
      i.title as item_title, i.item_nature, i.sequence_order, i.status as item_status,
      t.name as team_name, l.display_name as leader_name,
      e.planned_start_at - case when i.item_nature = 'parallel_support'
        then make_interval(mins => coalesce(i.prep_required_minutes, 0)) else interval '0' end as starts_at,
      e.planned_end_at as ends_at,
      -- Horário previsto da etapa: início do culto mais as etapas anteriores
      e.planned_start_at + make_interval(secs => coalesce((
        select sum(p.planned_duration_seconds) from app_private.event_items as p
        where p.church_id = i.church_id and p.event_id = i.event_id and p.item_nature = 'liturgical'
          and p.status <> 'cancelled' and p.sequence_order < i.sequence_order
      ), 0)) as step_start,
      i.planned_duration_seconds
    from app_private.assignments as a
    join app_private.events as e on e.church_id = a.church_id and e.id = a.event_id
    join app_private.teams as t on t.church_id = a.church_id and t.id = a.team_id
    left join app_private.members as l on l.church_id = t.church_id and l.id = t.leader_member_id
    left join app_private.event_items as i
      on i.church_id = a.church_id and i.event_id = a.event_id and i.id = a.item_id
    where a.church_id = p_church_id
      and a.member_id = p_member_id
      and a.status = 'active'
      and a.id is distinct from p_ignore_assignment_id
  ),
  shown as (
    -- No mesmo culto, a etapa aparece com o horário dela; no mais, com o período em que a pessoa está ocupada
    select b.*,
      case when b.event_id = p_event_id and b.item_nature = 'liturgical' then b.step_start else b.starts_at end as shown_start,
      case when b.event_id = p_event_id and b.item_nature = 'liturgical'
        then b.step_start + make_interval(secs => b.planned_duration_seconds) else b.ends_at end as shown_end
    from busy as b
  )
  select coalesce(
    array_agg(
      format('%s em "%s", das %s às %s (equipe %s, liderança: %s)',
        coalesce('"' || b.item_title || '"', 'escala geral'),
        b.event_title,
        to_char(b.shown_start at time zone b.timezone, 'DD/MM HH24:MI'),
        to_char(b.shown_end at time zone b.timezone, 'HH24:MI'),
        b.team_name,
        coalesce(b.leader_name, 'sem líder'))
      order by b.shown_start, b.event_title, b.item_title
    ),
    '{}'::text[]
  )
  from shown as b
  cross join target as g
  where (
      b.event_id = p_event_id
      and (
        b.item_id is not distinct from p_item_id
        or (
          b.item_id is not null
          and p_item_id is not null
          and (
            b.item_nature = 'parallel_support'
            or g.item_nature = 'parallel_support'
            or b.sequence_order = g.sequence_order
            or (b.item_status = 'in_progress' and g.status = 'in_progress')
          )
        )
      )
    )
    or (
      b.event_id <> p_event_id
      and b.event_status in ('scheduled', 'in_progress')
      and b.starts_at < g.ends_at
      and b.ends_at > g.starts_at
    );
$function$;

-- Quem pode escalar ou substituir agora, usada na repetição de comando. Mesmas condições da operação nova:
-- equipe ativa, culto agendado ou em execução e etapa pendente ou em execução. Antes do início, só
-- administrador ou líder da equipe; depois, só o líder do evento. Etapa litúrgica segue o próprio início;
-- apoio e escala sem etapa seguem o início do culto.
create function app_private.can_change_roster(
  p_church_id uuid,
  p_event_id uuid,
  p_item_id uuid,
  p_team_id uuid,
  p_member_id uuid,
  p_is_admin boolean
)
returns boolean
language sql
stable
set search_path = ''
as $function$
  select exists (
    select 1
    from app_private.events as e
    join app_private.teams as t on t.church_id = e.church_id and t.id = p_team_id and t.status = 'active'
    left join app_private.event_items as ei
      on ei.church_id = e.church_id and ei.event_id = e.id and ei.id = p_item_id
    where e.church_id = p_church_id
      and e.id = p_event_id
      and e.status in ('scheduled', 'in_progress')
      and (p_item_id is null or ei.status in ('pending', 'in_progress'))
      and case
        when case when ei.item_nature = 'liturgical' then ei.status = 'pending' else e.status = 'scheduled' end
        then coalesce(p_is_admin, false) or t.leader_member_id = p_member_id
        else e.liturgy_leader_member_id = p_member_id
      end
  );
$function$;

-- ------------------------------------------------------------------------------
-- 2. Escalar: public.assign_event_participant (base: 034)
-- ------------------------------------------------------------------------------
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
  v_conflicts text[];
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
    if not app_private.can_change_roster(p_church_id, p_event_id, p_item_id, p_team_id, v_caller_member_id, v_is_admin) then
      raise exception 'Você não pode mais alterar esta escala.' using errcode = '42501';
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
  -- members (FOR UPDATE) -> teams (FOR SHARE) -> events (FOR SHARE) -> event_items (FOR SHARE) -> team_memberships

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

  -- 7) Bloqueia e verifica a função. A aptidão orienta a escolha na tela e não bloqueia (decisão de 10/12/2026)
  if p_team_role_id is not null then
    if not exists (
      select 1
      from app_private.team_roles as tr
      where tr.church_id = p_church_id and tr.team_id = p_team_id and tr.id = p_team_role_id and tr.status = 'active'
      for share
    ) then
      raise exception 'Função técnica não pertence a esta equipe ou está inativa.' using errcode = 'P0020';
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

  -- 8) Conflito de escala: regra única em app_private.assignment_conflicts (#31)
  v_conflicts := app_private.assignment_conflicts(p_church_id, p_event_id, p_item_id, p_member_id);
  if cardinality(v_conflicts) > 0 then
    raise exception 'Pessoa já escalada em horário ou atividade incompatível: %', array_to_string(v_conflicts, '; ')
      using errcode = 'P0020', detail = 'ASSIGNMENT_CONFLICT';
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

-- ------------------------------------------------------------------------------
-- 3. Substituir: public.replace_event_participant (base: 015)
-- ------------------------------------------------------------------------------
create or replace function public.replace_event_participant(
  p_church_id uuid,
  p_command_id uuid,
  p_assignment_id uuid,
  p_replacement_member_id uuid,
  p_reason text,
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
  v_orig_member_id uuid;
  v_team_id uuid;
  v_event_id uuid;
  v_item_id uuid;
  v_role_id uuid;
  v_orig_status text;
  v_event record;
  v_team record;
  v_item record;
  v_current_asg_status text;
  v_rows_updated integer;
  v_reason_clean text;
  v_notes_clean text;
  v_conflicts text[];
  v_params_hash bytea;
  v_existing_receipt record;
  v_new_asg_id uuid;
  v_payload jsonb;
  v_created_at timestamptz;
  c_action constant text := 'replace_event_participant';
begin
  -- A revalidação exige visibilidade de commits ocorridos durante a espera.
  if current_setting('transaction_isolation') <> 'read committed' then
    raise exception 'Contexto transacional não autorizado: utilize READ COMMITTED.' using errcode = '42501';
  end if;

  v_user_id := (select auth.uid());
  if v_user_id is null then
    raise exception 'Não autenticado.' using errcode = '28000';
  end if;

  if p_church_id is null or p_command_id is null or p_assignment_id is null or p_replacement_member_id is null or p_reason is null then
    raise exception 'Parâmetros obrigatórios ausentes.' using errcode = '22004';
  end if;

  v_reason_clean := btrim(normalize(p_reason, NFC));
  if char_length(v_reason_clean) < 1 then
    raise exception 'Motivo de substituição obrigatório.' using errcode = '22000';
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
    'assignment_id', p_assignment_id,
    'replacement_member_id', p_replacement_member_id,
    'reason', v_reason_clean,
    'notes', v_notes_clean
  )::text, 'UTF8'));

  select cr.command_id, cr.action, cr.church_id, cr.result_entity_id, cr.result_payload, cr.created_at, cr.params_hash
  into v_existing_receipt
  from app_private.command_receipts cr
  where cr.user_id = v_user_id
    and cr.command_id = p_command_id;

  if v_existing_receipt.command_id is not null then
    -- A escala pode ter sido retirada depois: nesse caso, culto, etapa e equipe vêm do recibo
    select a.event_id, a.item_id, a.team_id
    into v_event_id, v_item_id, v_team_id
    from app_private.assignments as a
    where a.church_id = p_church_id and a.id = p_assignment_id;
    if not found then
      v_event_id := (v_existing_receipt.result_payload->>'event_id')::uuid;
      v_item_id := (v_existing_receipt.result_payload->>'item_id')::uuid;
      v_team_id := (v_existing_receipt.result_payload->>'team_id')::uuid;
    end if;
    if not app_private.can_change_roster(p_church_id, v_event_id, v_item_id, v_team_id, v_caller_member_id, v_is_admin) then
      raise exception 'Você não pode mais alterar esta escala.' using errcode = '42501';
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

  -- 1) Descoberta sem locks (B2-04)
  select a.member_id, a.team_id, a.event_id, a.item_id, a.team_role_id, a.status
  into v_orig_member_id, v_team_id, v_event_id, v_item_id, v_role_id, v_orig_status
  from app_private.assignments as a
  where a.id = p_assignment_id and a.church_id = p_church_id;

  if v_orig_member_id is null then
    raise exception 'Alocação não encontrada nesta igreja.' using errcode = 'P0020';
  end if;

  if v_orig_status <> 'active' then
    raise exception 'Alocação já substituída ou inativa.' using errcode = 'P0020';
  end if;

  if v_orig_member_id = p_replacement_member_id then
    raise exception 'Membro substituto deve ser diferente do membro original.' using errcode = '22000';
  end if;

  -- 2) Ordem canônica rigorosa de aquisição de locks entre tabelas (B2-04):
  -- members (ordenados por id FOR UPDATE) -> teams -> events -> event_items -> team_memberships -> assignments

  -- Nível 1: Bloqueia members envolvidos em ordem ascendente de UUID FOR UPDATE
  perform 1
  from app_private.members as m
  where m.church_id = p_church_id
    and m.id in (v_orig_member_id, p_replacement_member_id)
  order by m.id asc
  for update;

  if not exists (
    select 1 from app_private.members as m
    where m.church_id = p_church_id and m.id = p_replacement_member_id and m.status = 'active'
  ) then
    raise exception 'Membro substituto não encontrado ou inativo nesta igreja.' using errcode = 'P0020';
  end if;

  -- Nível 2: Bloqueia team
  select t.id, t.leader_member_id, t.status
  into v_team
  from app_private.teams as t
  where t.church_id = p_church_id and t.id = v_team_id
  for share;

  if v_team.id is null or v_team.status <> 'active' then
    raise exception 'Equipe da alocação não encontrada ou inativa.' using errcode = 'P0020';
  end if;

  -- Nível 3: Bloqueia event
  select e.id, e.status, e.planned_start_at, e.planned_end_at, e.liturgy_leader_member_id
  into v_event
  from app_private.events as e
  where e.church_id = p_church_id and e.id = v_event_id
  for update;

  if v_event.id is null or v_event.status not in ('scheduled', 'in_progress') then
    raise exception 'Evento não permite alterações no estado atual.' using errcode = 'P0020';
  end if;

  -- Nível 4: Bloqueia event_item se aplicável
  if v_item_id is not null then
    select ei.id, ei.status, ei.item_nature, ei.sequence_order
    into v_item
    from app_private.event_items as ei
    where ei.church_id = p_church_id and ei.event_id = v_event_id and ei.id = v_item_id
    for update;

    if v_item.id is null or v_item.status not in ('pending', 'in_progress') then
      raise exception 'Item do cronograma não permite alterações no estado atual.' using errcode = 'P0020';
    end if;
  end if;

  -- Nível 5: Bloqueia vínculo de equipe do substituto
  if not exists (
    select 1
    from app_private.team_memberships as tm
    where tm.church_id = p_church_id
      and tm.team_id = v_team_id
      and tm.member_id = p_replacement_member_id
      and tm.status = 'active'
    for share
  ) then
    raise exception 'Membro substituto não integra ativamente esta equipe.' using errcode = 'P0020';
  end if;

  -- A aptidão orienta a escolha na tela e não bloqueia (decisão de 10/12/2026)

  -- Nível 7: Bloqueia alocação original para atualização
  select a.status
  into v_current_asg_status
  from app_private.assignments as a
  where a.church_id = p_church_id and a.id = p_assignment_id
  for update;

  -- Sem linha: a escala foi retirada enquanto esta transação esperava
  if v_current_asg_status is distinct from 'active' then
    raise exception 'Alocação já substituída ou inativa por outra transação.' using errcode = 'P0020';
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

  -- Fronteira de permissão (B2-03):
  -- Para atividades principais de itens litúrgicos: líder da equipe realoca enquanto o item não começou (status = 'pending').
  -- Após o início do item (in_progress), somente o líder de liturgia designado pode alterar.
  -- Para apoios paralelos ou alocações gerais do culto (sem item específico): usa-se o início real do culto.
  if v_item_id is not null and v_item.item_nature = 'liturgical' then
    if v_item.status = 'pending' then
      if not coalesce(v_is_admin, false) and (v_team.leader_member_id is null or v_team.leader_member_id <> v_caller_member_id) then
        raise exception 'Apenas o líder desta equipe ou administrador pode substituir participantes antes do início do item.' using errcode = '42501';
      end if;
    elsif v_item.status = 'in_progress' then
      if v_event.liturgy_leader_member_id is null or v_event.liturgy_leader_member_id <> v_caller_member_id then
        raise exception 'Durante a execução deste item litúrgico, apenas o líder de liturgia designado pode realizar substituições.' using errcode = '42501';
      end if;
    else
      raise exception 'Item do cronograma não permite alterações no estado atual.' using errcode = 'P0020';
    end if;
  else
    if v_event.status = 'scheduled' then
      if not coalesce(v_is_admin, false) and (v_team.leader_member_id is null or v_team.leader_member_id <> v_caller_member_id) then
        raise exception 'Apenas o líder desta equipe ou administrador pode substituir participantes antes do culto.' using errcode = '42501';
      end if;
    elsif v_event.status = 'in_progress' then
      if v_event.liturgy_leader_member_id is null or v_event.liturgy_leader_member_id <> v_caller_member_id then
        raise exception 'Durante a execução do culto, apenas o líder de liturgia designado pode realizar substituições.' using errcode = '42501';
      end if;
    else
      raise exception 'Evento não permite alterações no estado atual.' using errcode = 'P0020';
    end if;
  end if;

  -- Conflito de escala: regra única em app_private.assignment_conflicts (#31)
  v_conflicts := app_private.assignment_conflicts(p_church_id, v_event_id, v_item_id, p_replacement_member_id);
  if cardinality(v_conflicts) > 0 then
    raise exception 'Pessoa já escalada em horário ou atividade incompatível: %', array_to_string(v_conflicts, '; ')
      using errcode = 'P0020', detail = 'ASSIGNMENT_CONFLICT';
  end if;

  -- Cria a nova alocação substituta com RETURNING qualificado
  insert into app_private.assignments as a (
    church_id, event_id, item_id, team_id, team_role_id, member_id, status,
    replaced_assignment_id, notes
  ) values (
    p_church_id, v_event_id, v_item_id, v_team_id, v_role_id, p_replacement_member_id, 'active',
    p_assignment_id, v_notes_clean
  )
  returning a.id, a.created_at into v_new_asg_id, v_created_at;

  -- Atualização atômica condicional com verificação de afetação estrita de 1 linha (B2-04)
  update app_private.assignments as a
  set status = 'replaced',
      replacement_assignment_id = v_new_asg_id,
      updated_at = clock_timestamp()
  where a.id = p_assignment_id
    and a.status = 'active';

  get diagnostics v_rows_updated = row_count;
  if v_rows_updated <> 1 then
    raise exception 'Conflito de concorrência: alocação já substituída por outra transação.' using errcode = 'P0020';
  end if;

  v_payload := jsonb_build_object(
    'original_assignment_id', p_assignment_id,
    'event_id', v_event_id,
    'item_id', v_item_id,
    'team_id', v_team_id,
    'replacement_assignment_id', v_new_asg_id,
    'replacement_member_id', p_replacement_member_id,
    'reason', v_reason_clean,
    'notes', v_notes_clean,
    'status', 'replaced'
  );

  insert into app_private.audit_entries (
    church_id, action, actor_user_id, actor_source, maintenance_operator,
    target_type, target_id, details, occurred_at
  ) values (
    p_church_id, c_action, v_user_id, 'application', null,
    'assignment', p_assignment_id, v_payload, v_created_at
  );

  insert into app_private.command_receipts (
    church_id, user_id, command_id, action, params_hash,
    result_member_id, result_entity_id, result_payload, created_at
  ) values (
    p_church_id, v_user_id, p_command_id, c_action, v_params_hash,
    null, v_new_asg_id, v_payload, v_created_at
  );

  return query
  select p_command_id, c_action, p_church_id, v_new_asg_id, v_payload, v_created_at;
end;
$function$;

-- ------------------------------------------------------------------------------
-- 4. Ler a escala: public.list_event_assignments (base: 015)
-- ------------------------------------------------------------------------------
create or replace function public.list_event_assignments(
  p_church_id uuid,
  p_event_id uuid
)
returns table (
  assignments jsonb
)
language plpgsql
stable
security definer
set search_path = ''
set statement_timeout = '5s'
as $function$
declare
  v_user_id uuid;
  v_caller_member_id uuid;
  v_is_admin boolean;
  v_liturgy_leader_id uuid;
  v_event_status text;
  v_sees_all boolean;
  v_items jsonb;
begin
  v_user_id := (select auth.uid());
  if v_user_id is null then
    raise exception 'Não autenticado.' using errcode = '28000';
  end if;

  if p_church_id is null or p_event_id is null then
    raise exception 'Parâmetros obrigatórios ausentes.' using errcode = '22004';
  end if;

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

  select e.liturgy_leader_member_id, e.status
  into v_liturgy_leader_id, v_event_status
  from app_private.events as e
  where e.church_id = p_church_id and e.id = p_event_id;

  -- Escala inteira só para administração, líder do evento e líderes ativos de equipe (PRD 10.1, #31).
  -- Os demais recebem a própria participação e as pessoas da etapa pela qual respondem.
  v_sees_all := coalesce(v_is_admin, false)
    or coalesce(v_liturgy_leader_id = v_caller_member_id, false)
    or exists (
      select 1 from app_private.teams as lt
      where lt.church_id = p_church_id and lt.leader_member_id = v_caller_member_id and lt.status = 'active'
    );

  select coalesce(
    jsonb_agg(
      jsonb_build_object(
        'id', a.id,
        'church_id', a.church_id,
        'event_id', a.event_id,
        'item_id', a.item_id,
        'team_id', a.team_id,
        'team_role_id', a.team_role_id,
        'member_id', a.member_id,
        'status', a.status,
        'member_name', m.display_name,
        'team_name', t.name,
        'role_name', tr.name,
        'item_title', ei.title,
        -- Filtro de bastidores: notas visíveis estritamente à liturgia, líder da equipe ou o próprio membro (PRD 10 / B2-03)
        'notes', case
          when (v_liturgy_leader_id is not null and v_liturgy_leader_id = v_caller_member_id)
               or (t.leader_member_id is not null and t.leader_member_id = v_caller_member_id)
               or a.member_id = v_caller_member_id
          then a.notes
          else null
        end,
        -- Histórico de substituição visível estritamente à liturgia ou líder da equipe
        'replaced_assignment_id', case
          when (v_liturgy_leader_id is not null and v_liturgy_leader_id = v_caller_member_id)
               or (t.leader_member_id is not null and t.leader_member_id = v_caller_member_id)
          then a.replaced_assignment_id
          else null
        end,
        'replacement_assignment_id', case
          when (v_liturgy_leader_id is not null and v_liturgy_leader_id = v_caller_member_id)
               or (t.leader_member_id is not null and t.leader_member_id = v_caller_member_id)
          then a.replacement_assignment_id
          else null
        end,
        -- Conflitos atuais, recalculados a cada leitura: mudar a programação muda este resultado (CA05)
        'conflicts', case
          when v_sees_all and a.status = 'active' and v_event_status in ('scheduled', 'in_progress')
          then to_jsonb(app_private.assignment_conflicts(a.church_id, a.event_id, a.item_id, a.member_id, a.id))
          else '[]'::jsonb
        end,
        'created_at', a.created_at,
        'updated_at', a.updated_at
      ) order by ei.sequence_order nulls last, a.created_at asc
    ),
    '[]'::jsonb
  )
  into v_items
  from app_private.assignments as a
  join app_private.members as m on m.id = a.member_id and m.church_id = a.church_id
  join app_private.teams as t on t.id = a.team_id and t.church_id = a.church_id
  left join app_private.team_roles as tr on tr.id = a.team_role_id and tr.church_id = a.church_id
  left join app_private.event_items as ei on ei.id = a.item_id and ei.church_id = a.church_id and ei.event_id = a.event_id
  where a.church_id = p_church_id
    and a.event_id = p_event_id
    and (v_sees_all or a.member_id = v_caller_member_id or ei.nominal_leader_member_id = v_caller_member_id);

  return query select v_items;
end;
$function$;

-- ------------------------------------------------------------------------------
-- 5. Quem pode ser escalado: public.list_event_item_candidates
-- ------------------------------------------------------------------------------
create function public.list_event_item_candidates(
  p_church_id uuid,
  p_event_id uuid,
  p_item_id uuid,
  p_team_id uuid
)
returns table (
  roles jsonb,
  candidates jsonb
)
language plpgsql
stable
security definer
set search_path = ''
set statement_timeout = '5s'
as $function$
declare
  v_user_id uuid;
  v_caller_member_id uuid;
  v_is_admin boolean;
  v_roles jsonb;
  v_candidates jsonb;
begin
  v_user_id := (select auth.uid());
  if v_user_id is null then
    raise exception 'Não autenticado.' using errcode = '28000';
  end if;

  if p_church_id is null or p_event_id is null or p_item_id is null or p_team_id is null then
    raise exception 'Parâmetros obrigatórios ausentes.' using errcode = '22004';
  end if;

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

  -- Só quem pode escalar esta equipe: administrador ou o líder dela
  if not exists (
    select 1 from app_private.teams as t
    where t.church_id = p_church_id
      and t.id = p_team_id
      and t.status = 'active'
      and (coalesce(v_is_admin, false) or t.leader_member_id = v_caller_member_id)
  ) then
    raise exception 'Apenas o líder desta equipe ou administrador pode montar a escala dela.' using errcode = '42501';
  end if;

  if not exists (
    select 1 from app_private.event_items as ei
    where ei.church_id = p_church_id and ei.event_id = p_event_id and ei.id = p_item_id
  ) then
    raise exception 'Etapa ou apoio não encontrado neste culto.' using errcode = 'P0002';
  end if;

  select coalesce(jsonb_agg(jsonb_build_object('id', tr.id, 'name', tr.name) order by tr.name), '[]'::jsonb)
  into v_roles
  from app_private.team_roles as tr
  where tr.church_id = p_church_id and tr.team_id = p_team_id and tr.status = 'active';

  select coalesce(
    jsonb_agg(
      jsonb_build_object(
        'member_id', m.id,
        'name', m.display_name,
        'qualified_role_ids', (
          select coalesce(jsonb_agg(mq.team_role_id), '[]'::jsonb)
          from app_private.member_qualifications as mq
          where mq.church_id = m.church_id and mq.member_id = m.id
            and mq.team_id = p_team_id and mq.status = 'active'
        ),
        'conflicts', to_jsonb(app_private.assignment_conflicts(p_church_id, p_event_id, p_item_id, m.id))
      ) order by m.display_name, m.id
    ),
    '[]'::jsonb
  )
  into v_candidates
  from app_private.team_memberships as tm
  join app_private.members as m on m.church_id = tm.church_id and m.id = tm.member_id
  where tm.church_id = p_church_id
    and tm.team_id = p_team_id
    and tm.status = 'active'
    and m.status = 'active';

  return query select v_roles, v_candidates;
end;
$function$;

-- ------------------------------------------------------------------------------
-- 6. Retirar da escala: public.remove_event_participant
--
-- Só antes de o culto e a etapa começarem; depois, o caminho é a substituição pelo líder do evento.
-- Apaga a escala e as que ela substituiu: remove_event_item (026) recusa etapa com qualquer escala
-- vinculada, então guardar a linha impediria excluir a etapa. A auditoria guarda o que foi apagado.
-- ------------------------------------------------------------------------------
create function public.remove_event_participant(
  p_church_id uuid,
  p_command_id uuid,
  p_assignment_id uuid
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
  v_found app_private.assignments%rowtype;
  v_asg app_private.assignments%rowtype;
  v_leader_id uuid;
  v_event_status text;
  v_item_status text;
  v_chain uuid[];
  v_params_hash bytea;
  v_existing_receipt record;
  v_payload jsonb;
  v_created_at timestamptz;
  c_action constant text := 'remove_event_participant';
begin
  -- A revalidação exige visibilidade de commits ocorridos durante a espera.
  if current_setting('transaction_isolation') <> 'read committed' then
    raise exception 'Contexto transacional não autorizado: utilize READ COMMITTED.' using errcode = '42501';
  end if;

  v_user_id := (select auth.uid());
  if v_user_id is null then
    raise exception 'Não autenticado.' using errcode = '28000';
  end if;

  if p_church_id is null or p_command_id is null or p_assignment_id is null then
    raise exception 'Parâmetros obrigatórios ausentes.' using errcode = '22004';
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
    'assignment_id', p_assignment_id
  )::text, 'UTF8'));

  select cr.command_id, cr.action, cr.church_id, cr.result_entity_id, cr.result_payload, cr.created_at, cr.params_hash
  into v_existing_receipt
  from app_private.command_receipts cr
  where cr.user_id = v_user_id
    and cr.command_id = p_command_id;

  if v_existing_receipt.command_id is not null then
    if v_existing_receipt.action <> c_action or v_existing_receipt.church_id <> p_church_id then
      raise exception 'Identificador de comando já utilizado para outra operação.' using errcode = 'P0020';
    end if;
    if v_existing_receipt.params_hash <> v_params_hash then
      raise exception 'Comando já executado com parâmetros divergentes.' using errcode = 'P0020';
    end if;
    -- A escala já não existe: a equipe vem do recibo
    if not coalesce(v_is_admin, false) and not exists (
      select 1 from app_private.teams as t
      where t.church_id = p_church_id
        and t.id = (v_existing_receipt.result_payload->>'team_id')::uuid
        and t.status = 'active'
        and t.leader_member_id = v_caller_member_id
    ) then
      raise exception 'Apenas o líder desta equipe ou administrador pode retirar pessoas da escala.' using errcode = '42501';
    end if;
    return query
    select v_existing_receipt.command_id, v_existing_receipt.action, v_existing_receipt.church_id,
           v_existing_receipt.result_entity_id, v_existing_receipt.result_payload, v_existing_receipt.created_at;
    return;
  end if;

  -- Descoberta sem locks; depois, a ordem canônica: members -> teams -> events -> event_items -> assignments
  select a.* into v_found
  from app_private.assignments as a
  where a.church_id = p_church_id and a.id = p_assignment_id;

  if v_found.id is null then
    raise exception 'Escala não encontrada nesta igreja.' using errcode = 'P0002';
  end if;

  perform 1 from app_private.members as m
  where m.church_id = p_church_id and m.id = v_found.member_id
  for update;

  -- Equipe inativa não dá autoridade ao líder; a administração continua podendo retirar
  select case when t.status = 'active' then t.leader_member_id end into v_leader_id
  from app_private.teams as t
  where t.church_id = p_church_id and t.id = v_found.team_id
  for share;

  select e.status into v_event_status
  from app_private.events as e
  where e.church_id = p_church_id and e.id = v_found.event_id
  for share;

  if v_found.item_id is not null then
    select ei.status into v_item_status
    from app_private.event_items as ei
    where ei.church_id = p_church_id and ei.event_id = v_found.event_id and ei.id = v_found.item_id
    for share;
  end if;

  select a.* into v_asg
  from app_private.assignments as a
  where a.church_id = p_church_id and a.id = p_assignment_id
  for update;

  -- Decisão final de autoridade depois de todos os locks, como nas demais RPCs de escala (B2-03)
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

  if not coalesce(v_is_admin, false) and v_leader_id is distinct from v_caller_member_id then
    raise exception 'Apenas o líder desta equipe ou administrador pode retirar pessoas da escala.' using errcode = '42501';
  end if;

  if v_asg.id is null or v_asg.status <> 'active' then
    raise exception 'Esta escala já foi substituída ou retirada.' using errcode = 'P0020';
  end if;

  if v_event_status <> 'scheduled' or coalesce(v_item_status, 'pending') <> 'pending' then
    raise exception 'A pessoa só pode ser retirada antes de o culto e a etapa começarem.' using errcode = 'P0020';
  end if;

  with recursive chain as (
    select a.id, a.replaced_assignment_id
    from app_private.assignments as a
    where a.church_id = p_church_id and a.id = p_assignment_id
    union
    select a.id, a.replaced_assignment_id
    from chain as c
    join app_private.assignments as a on a.church_id = p_church_id and a.id = c.replaced_assignment_id
  )
  select array_agg(c.id) into v_chain from chain as c;

  v_created_at := clock_timestamp();

  v_payload := jsonb_build_object(
    'assignment_id', v_asg.id,
    'event_id', v_asg.event_id,
    'item_id', v_asg.item_id,
    'team_id', v_asg.team_id,
    'team_role_id', v_asg.team_role_id,
    'member_id', v_asg.member_id,
    'status', 'removed'
  );

  -- Uma linha de auditoria por escala apagada e, se houver, outra só com a observação: juntas poderiam
  -- passar do limite de 4096 bytes por details
  insert into app_private.audit_entries (
    church_id, action, actor_user_id, actor_source, maintenance_operator,
    target_type, target_id, details, occurred_at
  )
  select
    p_church_id, c_action, v_user_id, 'application', null, 'assignment', a.id,
    jsonb_build_object(
      'assignment_id', a.id, 'event_id', a.event_id, 'item_id', a.item_id, 'team_id', a.team_id,
      'team_role_id', a.team_role_id, 'member_id', a.member_id, 'status', a.status,
      'replaced_assignment_id', a.replaced_assignment_id,
      'replacement_assignment_id', a.replacement_assignment_id,
      'created_at', a.created_at, 'updated_at', a.updated_at, 'command_id', p_command_id
    ),
    v_created_at
  from app_private.assignments as a
  where a.church_id = p_church_id and a.id = any(v_chain)
  union all
  select
    p_church_id, c_action, v_user_id, 'application', null, 'assignment', a.id,
    jsonb_build_object('assignment_id', a.id, 'notes', a.notes, 'command_id', p_command_id),
    v_created_at
  from app_private.assignments as a
  where a.church_id = p_church_id and a.id = any(v_chain) and a.notes is not null;

  -- As referências entre escalas são RESTRICT: soltar antes de apagar
  update app_private.assignments as a
  set replaced_assignment_id = null, replacement_assignment_id = null
  where a.church_id = p_church_id and a.id = any(v_chain);

  delete from app_private.assignments as a
  where a.church_id = p_church_id and a.id = any(v_chain);

  insert into app_private.command_receipts (
    church_id, user_id, command_id, action, params_hash,
    result_member_id, result_entity_id, result_payload, created_at
  ) values (
    p_church_id, v_user_id, p_command_id, c_action, v_params_hash,
    null, v_asg.id, v_payload, v_created_at
  );

  return query
  select p_command_id, c_action, p_church_id, v_asg.id, v_payload, v_created_at;
end;
$function$;

-- ------------------------------------------------------------------------------
-- 7. Privilégios
-- ------------------------------------------------------------------------------
revoke all on function app_private.assignment_conflicts(uuid, uuid, uuid, uuid, uuid) from public, anon, authenticated, service_role;
revoke all on function app_private.can_change_roster(uuid, uuid, uuid, uuid, uuid, boolean) from public, anon, authenticated, service_role;
revoke all on function public.list_event_item_candidates(uuid, uuid, uuid, uuid) from public, anon, service_role;
revoke all on function public.remove_event_participant(uuid, uuid, uuid) from public, anon, service_role;
grant execute on function public.list_event_item_candidates(uuid, uuid, uuid, uuid) to authenticated;
grant execute on function public.remove_event_participant(uuid, uuid, uuid) to authenticated;
alter function app_private.assignment_conflicts(uuid, uuid, uuid, uuid, uuid) owner to postgres;
alter function app_private.can_change_roster(uuid, uuid, uuid, uuid, uuid, boolean) owner to postgres;
alter function public.list_event_item_candidates(uuid, uuid, uuid, uuid) owner to postgres;
alter function public.remove_event_participant(uuid, uuid, uuid) owner to postgres;

commit;
