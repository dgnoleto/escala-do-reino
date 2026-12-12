-- ============================================================================
-- 030_rollback_church_liturgy_leaders.sql
-- Reversão transacional segura da migração 030 (Issue #150).
-- Revisão corretiva 6 — pós-5ª rodada do Codex (Opção A, 12/12/2026)
--
-- PROCEDIMENTO OPERACIONAL DE BARREIRA DE ADMISSÃO E QUIESCÊNCIA (OBRIGATÓRIO):
--   Consultar `pg_stat_activity` isoladamente NÃO fecha a janela contra novos
--   escritores; ela funciona apenas como verificação adicional de drenagem.
--   Em ambiente compartilhado, executar estritamente nesta ordem (scripts
--   dedicados em docs/sql/concurrency/030_rollback_admission_suspend.sql e
--   030_rollback_admission_reopen.sql; detalhes no guia):
--     Passo 1 (Suspender admissão — Opção A: inventário automático, sem lista fixa):
--       (a) Executar `030_rollback_admission_suspend.sql`, que gera
--           dinamicamente no próprio script o inventário de TODAS as funções
--           SECURITY DEFINER de `public` (e de `app_private` chamadas por
--           `public`) que escrevem em tabelas do escopo (incluindo eventos,
--           participantes, itens de programação, auditoria e recibos), valida
--           via `to_regprocedure` e revoga `EXECUTE` de `authenticated` e
--           `anon`, além de revogar acessos diretos de `authenticated` e `anon`
--           em todas as tabelas de `app_private`;
--       (b) CAMINHOS FORA DE RPCs (Parte B): jobs externos, Edge Functions e
--           conexões com papel de serviço (`service_role`) ou de dono
--           (`postgres`/`supabase_admin`) NÃO são cobertos pela revogação de
--           `EXECUTE`; a regra operacional é pausar todas essas integrações
--           antes da drenagem, mesmo não havendo `pg_cron` nem `pgmq`
--           instalados no baseline canônico;
--       (c) Verificar em OUTRA sessão a ACL efetiva (`has_function_privilege` /
--           `has_table_privilege` = false) e a recusa (`42501`) durante a
--           suspensão.
--     Passo 2 (Drenar escritores já admitidos): aguardar conclusão das
--       transações já em voo, usando `pg_stat_activity` apenas como
--       verificação adicional de drenagem.
--     Passo 3 (Executar este rollback): transação única sob `READ COMMITTED`
--       com `lock_timeout = '5s'`; valida `to_regprocedure` antes do REVOKE
--       interno, reforça REVOKE nas RPCs e tabelas envolvidas para
--       `authenticated` e `anon`, mantém os locks internos na ordem canônica
--       (`church_liturgy_leaders` -> `events` -> `event_planning_receipts` ->
--       `audit_entries` -> `command_receipts`), reconsulta `pg_stat_activity`
--       apenas como diagnóstico adicional, bloqueia com `P0001` se houver dados
--       dependentes, restaura definições anteriores + ACLs e dropa objetos da
--       030 mantendo a suspensão até o COMMIT.
--     Passo 4 (Reabrir admissão após COMMIT): executar
--       `030_rollback_admission_reopen.sql` e comprovar em OUTRA sessão, com
--       chamada autenticada válida (não sonda `28000`) e papel efetivo
--       registrado, que a operação volta a produzir o efeito esperado e que
--       `has_function_privilege('authenticated', ...)` é true em todas as
--       assinaturas reabertas.
--
-- ISOLAMENTO EXPLÍCITO (`BEGIN ISOLATION LEVEL READ COMMITTED`):
--   Fixado explicitamente porque sob REPEATABLE READ/SERIALIZABLE o snapshot
--   congelado antes da espera de `LOCK TABLE` omitiria um COMMIT concorrente
--   concluído durante a espera (cenário R3a), podendo apagar dados novos.
--
-- Regras de segurança:
--   1. Executa em transação única `READ COMMITTED` com `lock_timeout = '5s'` e
--      `statement_timeout = '30s'`.
--   2. GUARDA CONTRA ESCRITOR CONCORRENTE alinhada à ordem dos escritores
--      canônicos (023b/025/026 gravam `event_planning_receipts` ANTES de
--      `audit_entries`; 007/009/011/013/015/016/027/028/030 gravam
--      `audit_entries` ANTES de `command_receipts`):
--      `church_liturgy_leaders` (ACCESS EXCLUSIVE, se existir) ->
--      `events` (SHARE ROW EXCLUSIVE) ->
--      `event_planning_receipts` (SHARE ROW EXCLUSIVE) ->
--      `audit_entries` (SHARE ROW EXCLUSIVE) ->
--      `command_receipts` (SHARE ROW EXCLUSIVE).
--   3. BLOQUEIA reversão destrutiva (`P0001`) se existirem registros em
--      `app_private.church_liturgy_leaders` ou recibos/auditoria das ações
--      `add/remove_church_liturgy_leader`.
--   4. Restaura as definições canônicas anteriores (corpo exato) e ACLs de:
--      - `public.create_church_event_edition` (`023b` via instalador `025`)
--      - `public.create_church_event` (`016` linhas 2210-2431 verbatim)
--      - `public.assign_event_liturgy_leader` (`016`)
--      na MESMA transação.
-- ============================================================================

begin isolation level read committed;

set local lock_timeout = '5s';
set local statement_timeout = '30s';

do $$
declare
  v_active_other_sessions integer := 0;
  v_list_rows bigint := 0;
  v_receipt_rows bigint := 0;
  v_audit_rows bigint := 0;
  v_sig text;
  v_missing text[] := array[]::text[];
  v_internal_revoke_sigs text[] := array[
    'public.add_church_liturgy_leader(uuid,uuid,uuid)',
    'public.remove_church_liturgy_leader(uuid,uuid,uuid)',
    'public.create_church_event_edition(uuid,uuid,text,text,timestamp with time zone,timestamp with time zone,uuid,text)',
    'public.create_church_event(uuid,uuid,text,text,timestamp with time zone,timestamp with time zone,uuid)',
    'public.assign_event_liturgy_leader(uuid,uuid,uuid,uuid,integer)'
  ];
begin
  if current_setting('transaction_isolation') <> 'read committed' then
    raise exception 'ROLLBACK 030 exige isolamento READ COMMITTED para enxergar commits concorrentes após espera.' using errcode = '42501';
  end if;

  -- Validação prévia obrigatória via to_regprocedure antes de qualquer REVOKE interno
  foreach v_sig in array v_internal_revoke_sigs loop
    if to_regprocedure(v_sig) is null then
      v_missing := array_append(v_missing, v_sig);
    end if;
  end loop;
  if cardinality(v_missing) > 0 then
    raise exception 'ROLLBACK 030 ABORTADO: assinatura(s) canônica(s) ausente(s) antes do REVOKE: %',
      array_to_string(v_missing, ', ')
      using errcode = 'P0001';
  end if;

  -- Reforço da barreira de admissão dentro da própria transação (mantida até o COMMIT)
  foreach v_sig in array v_internal_revoke_sigs loop
    execute format('revoke execute on function %s from authenticated, anon', v_sig);
  end loop;

  if to_regclass('app_private.church_liturgy_leaders') is not null then
    revoke all on table app_private.church_liturgy_leaders from authenticated, anon;
  end if;
  revoke all on table
    app_private.events,
    app_private.event_planning_receipts,
    app_private.audit_entries,
    app_private.command_receipts
  from authenticated, anon;

  -- Trava escritores ANTES de contar dados dependentes (locks mantidos até COMMIT).
  -- Ordem alinhada aos escritores canônicos:
  -- church_liturgy_leaders -> events -> event_planning_receipts -> audit_entries -> command_receipts.
  if to_regclass('app_private.church_liturgy_leaders') is not null then
    execute 'lock table app_private.church_liturgy_leaders in access exclusive mode';
  end if;
  lock table app_private.events in share row exclusive mode;
  lock table app_private.event_planning_receipts in share row exclusive mode;
  lock table app_private.audit_entries in share row exclusive mode;
  lock table app_private.command_receipts in share row exclusive mode;

  -- Verificação adicional de atividade (NÃO substitui a barreira de admissão prévia)
  select count(*)
  into v_active_other_sessions
  from pg_stat_activity
  where datname = current_database()
    and pid <> pg_backend_pid()
    and state in ('active', 'idle in transaction', 'idle in transaction (aborted)');

  if v_active_other_sessions > 0 then
    raise notice 'ROLLBACK 030 DIAGNÓSTICO: % outra(s) sessão(ões) ativa(s) em pg_stat_activity (verificação adicional; a proteção depende da barreira de admissão prévia + LOCK TABLE).',
      v_active_other_sessions;
  end if;

  if to_regclass('app_private.church_liturgy_leaders') is not null then
    execute 'select count(*) from app_private.church_liturgy_leaders' into v_list_rows;
  end if;

  select count(*) into v_receipt_rows
  from app_private.command_receipts
  where action in ('add_church_liturgy_leader', 'remove_church_liturgy_leader');

  select count(*) into v_audit_rows
  from app_private.audit_entries
  where action in ('add_church_liturgy_leader', 'remove_church_liturgy_leader');

  if v_list_rows > 0 or v_receipt_rows > 0 or v_audit_rows > 0 then
    raise exception
      'ROLLBACK 030 BLOQUEADO: existem dados dependentes (church_liturgy_leaders=%, receipts=%, audit=%). Reconcilie explicitamente antes de reverter.',
      v_list_rows, v_receipt_rows, v_audit_rows
      using errcode = 'P0001';
  end if;
end;
$$;

-- Restaura public.create_church_event_edition
-- (definição canônica pré-030: docs/sql/023b_event_creation_security_hardening.sql,
--  incorporada pelo instalador docs/sql/025_atomic_event_planning_installer.sql)
create or replace function public.create_church_event_edition(
  p_church_id uuid,
  p_command_id uuid,
  p_title text,
  p_event_type text,
  p_planned_start_at timestamptz,
  p_planned_end_at timestamptz,
  p_liturgy_leader_member_id uuid default null,
  p_duration_policy text default 'warn'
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
security definer
set search_path = ''
set statement_timeout = '5s'
as $function$
declare
  v_user_id                  uuid;
  v_caller_member_id         uuid;
  v_is_admin                 boolean;
  v_timezone                 text;
  v_title_clean              text;
  v_type_clean               text;
  v_policy_clean             text;
  v_existing_receipt         app_private.event_planning_receipts%rowtype;
  v_event_id                 uuid;
  v_payload                  jsonb;
  v_created_at               timestamptz;
  v_params_canonical         jsonb;
  v_is_replay                boolean := false;
  v_expected_member_ids      uuid[];
  v_member_record            app_private.members%rowtype;
  v_caller_member            app_private.members%rowtype;
  v_leader_member            app_private.members%rowtype;
  v_orig_leader              uuid;
  v_qualifying_team_id       uuid;
  c_action constant          text := 'create_church_event_edition';
begin
  if current_setting('transaction_isolation') <> 'read committed' then
    raise exception 'Esta operação exige READ COMMITTED.' using errcode = '42501';
  end if;
  v_user_id := (select auth.uid());
  if v_user_id is null then
    raise exception 'Não autenticado.' using errcode = '28000';
  end if;
  if p_church_id is null or p_command_id is null or p_title is null
     or p_planned_start_at is null or p_planned_end_at is null then
    raise exception 'Parâmetros obrigatórios ausentes.' using errcode = '22004';
  end if;
  v_title_clean := btrim(normalize(p_title, NFC));
  if char_length(v_title_clean) < 1 or char_length(v_title_clean) > 200 then
    raise exception 'Título do evento deve ter entre 1 e 200 caracteres.' using errcode = '22000';
  end if;
  v_type_clean := btrim(normalize(coalesce(p_event_type, 'Culto'), NFC));
  if char_length(v_type_clean) < 1 then
    raise exception 'Tipo do evento não pode ser vazio.' using errcode = '22000';
  end if;
  v_policy_clean := lower(btrim(coalesce(p_duration_policy, 'warn')));
  if v_policy_clean not in ('warn', 'block') then
    raise exception 'Política de duração inválida. Opções: warn ou block.' using errcode = '22000';
  end if;
  if p_planned_end_at <= p_planned_start_at then
    raise exception 'Data/hora de término planejada deve ser posterior ao início.' using errcode = '22000';
  end if;
  v_params_canonical := jsonb_build_object(
    'title', v_title_clean,
    'event_type', v_type_clean,
    'planned_start_at', btrim(to_char(p_planned_start_at at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US"Z" BC')),
    'planned_end_at', btrim(to_char(p_planned_end_at at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US"Z" BC')),
    'liturgy_leader_member_id', p_liturgy_leader_member_id,
    'duration_policy', v_policy_clean
  );
  perform pg_catalog.pg_advisory_xact_lock(hashtext(v_user_id::text), hashtext(p_command_id::text));
  select r.* into v_existing_receipt
  from app_private.event_planning_receipts r
  where r.user_id = v_user_id and r.command_id = p_command_id;
  if found then
    if v_existing_receipt.church_id <> p_church_id
       or v_existing_receipt.action <> c_action
       or v_existing_receipt.params <> v_params_canonical then
      raise exception 'Comando já utilizado com outros parâmetros ou ação divergente.' using errcode = '23505';
    end if;
    v_is_replay := true;
  end if;
  select coalesce(c.timezone, 'America/Sao_Paulo') into v_timezone
  from app_private.churches c
  where c.id = p_church_id and c.status = 'active'
  for share;
  if not found then
    raise exception 'Igreja inativa ou inexistente.' using errcode = '42501';
  end if;
  select ca.member_id, coalesce(ca.is_admin, false)
  into v_caller_member_id, v_is_admin
  from app_private.church_access ca
  where ca.church_id = p_church_id
    and ca.user_id = v_user_id
    and ca.status = 'active'
    and ca.onboarding_completed_at is not null
  for share;
  if v_caller_member_id is null then
    raise exception 'Usuário sem vínculo de acesso ativo nesta igreja.' using errcode = '42501';
  end if;
  if not v_is_replay and p_liturgy_leader_member_id is not null and not v_is_admin then
    raise exception 'Somente administradores podem designar a liderança da liturgia.' using errcode = '42501';
  end if;
  if v_is_replay then
    v_expected_member_ids := array[v_caller_member_id];
  else
    v_expected_member_ids := array[v_caller_member_id];
    if p_liturgy_leader_member_id is not null and p_liturgy_leader_member_id <> v_caller_member_id then
      v_expected_member_ids := array_append(v_expected_member_ids, p_liturgy_leader_member_id);
    end if;
  end if;
  v_caller_member := null;
  v_leader_member := null;
  for v_member_record in
    select m.*
    from app_private.members m
    where m.church_id = p_church_id
      and m.id = any(v_expected_member_ids)
    order by m.id asc
    for share
  loop
    if v_member_record.id = v_caller_member_id then
      v_caller_member := v_member_record;
    end if;
    if not v_is_replay and p_liturgy_leader_member_id is not null and v_member_record.id = p_liturgy_leader_member_id then
      v_leader_member := v_member_record;
    end if;
  end loop;
  if v_caller_member.id is null or v_caller_member.status <> 'active' then
    raise exception 'Membro chamador inativo ou inexistente nesta igreja.' using errcode = '42501';
  end if;
  perform 1
  from auth.users u
  where u.id = v_user_id
    and u.email_confirmed_at is not null
    and u.deleted_at is null
    and not coalesce(u.is_anonymous, false)
    and (u.banned_until is null or u.banned_until <= clock_timestamp())
  for share;
  if not found then
    raise exception 'Conta de usuário inativa, não confirmada ou suspensa.' using errcode = '42501';
  end if;
  if v_is_replay then
    v_orig_leader := (v_existing_receipt.params->>'liturgy_leader_member_id')::uuid;
    if v_orig_leader is not null then
      if not v_is_admin then
        raise exception 'Replay não autorizado: o comando original exigia perfil de administrador.' using errcode = '42501';
      end if;
    else
      if not v_is_admin then
        perform 1
        from app_private.teams t
        where t.church_id = p_church_id
          and t.leader_member_id = v_caller_member_id
          and t.status = 'active'
        for share;
        if not found then
          raise exception 'Replay não autorizado: operador sem autoridade administrativa ou liderança ministerial vigente.' using errcode = '42501';
        end if;
      end if;
    end if;
    return query select
      p_command_id, c_action, p_church_id,
      (v_existing_receipt.result->>'event_id')::uuid,
      v_existing_receipt.result, v_existing_receipt.created_at;
    return;
  end if;
  if p_liturgy_leader_member_id is not null then
    if v_leader_member.id is null or v_leader_member.status <> 'active' then
      raise exception 'Membro designado como líder da liturgia não existe ou está inativo.' using errcode = '23503';
    end if;
  else
    if not v_is_admin then
      select t.id into v_qualifying_team_id
      from app_private.teams t
      where t.church_id = p_church_id
        and t.leader_member_id = v_caller_member_id
        and t.status = 'active'
      limit 1
      for share;
      if not found then
        raise exception 'Criação de evento restrita a administradores ou líderes ministeriais ativos desta igreja.' using errcode = '42501';
      end if;
    end if;
  end if;
  v_event_id := gen_random_uuid();
  v_created_at := clock_timestamp();
  insert into app_private.events (
    id, church_id, title, event_type, timezone, status,
    planned_start_at, planned_end_at, liturgy_leader_member_id,
    duration_policy, program_status, program_version, created_at, updated_at
  ) values (
    v_event_id, p_church_id, v_title_clean, v_type_clean, v_timezone, 'scheduled',
    p_planned_start_at, p_planned_end_at, p_liturgy_leader_member_id,
    v_policy_clean, 'draft', 1, v_created_at, v_created_at
  );
  v_payload := jsonb_build_object(
    'event_id', v_event_id, 'title', v_title_clean, 'timezone', v_timezone,
    'planned_start_at', p_planned_start_at, 'planned_end_at', p_planned_end_at,
    'duration_policy', v_policy_clean, 'program_status', 'draft', 'status', 'scheduled'
  );
  insert into app_private.event_planning_receipts (
    user_id, command_id, church_id, action, params, result, created_at
  ) values (
    v_user_id, p_command_id, p_church_id, c_action, v_params_canonical, v_payload, v_created_at
  );
  insert into app_private.audit_entries (
    church_id, action, actor_user_id, actor_source, target_type, target_id, details
  ) values (
    p_church_id, c_action, v_user_id, 'application', 'events', v_event_id, v_payload
  );
  return query select p_command_id, c_action, p_church_id, v_event_id, v_payload, v_created_at;
end;
$function$;

alter function public.create_church_event_edition(uuid, uuid, text, text, timestamptz, timestamptz, uuid, text) owner to postgres;
revoke all on function public.create_church_event_edition(uuid, uuid, text, text, timestamptz, timestamptz, uuid, text) from public, anon, service_role;
grant execute on function public.create_church_event_edition(uuid, uuid, text, text, timestamptz, timestamptz, uuid, text) to authenticated;

-- Restaura public.create_church_event (corpo verbatim de docs/sql/016_member_lifecycle_effective.sql, linhas 2210-2431)
create or replace function public.create_church_event(
  p_church_id uuid,
  p_command_id uuid,
  p_title text,
  p_event_type text,
  p_planned_start_at timestamptz,
  p_planned_end_at timestamptz,
  p_liturgy_leader_member_id uuid default null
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
security definer
set search_path = ''
set statement_timeout = '5s'
as $function$
declare
  v_user_id uuid;
  v_caller_member_id uuid;
  v_is_admin boolean;
  v_is_ministry_leader boolean;
  v_timezone text;
  v_title_clean text;
  v_type_clean text;
  v_params_hash bytea;
  v_existing_receipt record;
  v_event_id uuid;
  v_payload jsonb;
  v_created_at timestamptz;
  c_action constant text := 'create_church_event';
begin
  -- 016: decisões após espera exigem snapshots novos por instrução.
  if current_setting('transaction_isolation') <> 'read committed' then
    raise exception 'Esta operação exige READ COMMITTED.' using errcode = '42501';
  end if;
  v_user_id := (select auth.uid());
  if v_user_id is null then
    raise exception 'Não autenticado.' using errcode = '28000';
  end if;

  if p_church_id is null or p_command_id is null or p_title is null or p_planned_start_at is null or p_planned_end_at is null then
    raise exception 'Parâmetros obrigatórios ausentes.' using errcode = '22004';
  end if;

  v_title_clean := btrim(normalize(p_title, NFC));
  if char_length(v_title_clean) < 1 or char_length(v_title_clean) > 200 then
    raise exception 'Título do evento deve ter entre 1 e 200 caracteres.' using errcode = '22000';
  end if;

  v_type_clean := lower(btrim(coalesce(p_event_type, 'culto')));

  if p_planned_end_at <= p_planned_start_at then
    raise exception 'Data/hora de término planejada deve ser posterior ao início.' using errcode = '22000';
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

  -- B2-03: Restauração da permissão aprovada: Admin OU líder ministerial ativo pode criar eventos
  v_is_ministry_leader := exists (
    select 1 from app_private.teams as t
    where t.church_id = p_church_id and t.leader_member_id = v_caller_member_id and t.status = 'active'
  );

  if not coalesce(v_is_admin, false) and not v_is_ministry_leader then
    raise exception 'Apenas administradores ou líderes de ministério ativos podem criar eventos.' using errcode = '42501';
  end if;

  -- Designação de dirigente de liturgia permanece exclusiva de administradores
  if p_liturgy_leader_member_id is not null and not coalesce(v_is_admin, false) then
    raise exception 'Apenas administradores podem designar dirigente de culto.' using errcode = '42501';
  end if;

  select c.timezone
  into v_timezone
  from app_private.churches as c
  where c.id = p_church_id;

  if v_timezone is null then
    raise exception 'Igreja não encontrada ou sem fuso horário configurado.' using errcode = '22000';
  end if;

  v_params_hash := pg_catalog.sha256(convert_to(jsonb_build_object(
    'action', c_action,
    'church_id', p_church_id,
    'title', v_title_clean,
    'event_type', v_type_clean,
    'planned_start_at', to_jsonb(p_planned_start_at),
    'planned_end_at', to_jsonb(p_planned_end_at),
    'liturgy_leader_member_id', p_liturgy_leader_member_id
  )::text, 'UTF8'));

  select cr.command_id, cr.action, cr.church_id, cr.result_entity_id, cr.result_payload, cr.created_at, cr.params_hash
  into v_existing_receipt
  from app_private.command_receipts cr
  where cr.user_id = v_user_id
    and cr.command_id = p_command_id;

  if v_existing_receipt.command_id is not null then
    -- Revalidação de autoridade no replay
    if not coalesce(v_is_admin, false) and not exists (
      select 1 from app_private.teams as t
      where t.church_id = p_church_id and t.leader_member_id = v_caller_member_id and t.status = 'active'
    ) then
      raise exception 'Apenas administradores ou líderes de ministério ativos podem criar eventos.' using errcode = '42501';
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

  if p_liturgy_leader_member_id is not null then
    perform 1 from app_private.members m
    where m.church_id=p_church_id and m.id=p_liturgy_leader_member_id and m.status='active' for update;
    if not found then raise exception 'Responsável não encontrado ou inativo nesta igreja.' using errcode='P0020'; end if;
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
  if v_caller_member_id is null or (not coalesce(v_is_admin,false) and not exists (
    select 1 from app_private.teams t where t.church_id=p_church_id and t.status='active' and t.leader_member_id=v_caller_member_id))
    or (p_liturgy_leader_member_id is not null and not coalesce(v_is_admin,false)) then
    raise exception 'Autoridade atual insuficiente para criar/designar o evento.' using errcode='42501';
  end if;

  if p_liturgy_leader_member_id is not null then
    if not exists (
      select 1 from app_private.members as m
      where m.church_id = p_church_id and m.id = p_liturgy_leader_member_id and m.status = 'active'
    ) then
      raise exception 'Líder de liturgia indicado não encontrado ou inativo nesta igreja.' using errcode = 'P0020';
    end if;
  end if;

  insert into app_private.events as e (
    church_id, title, event_type, timezone, status,
    planned_start_at, planned_end_at, liturgy_leader_member_id
  ) values (
    p_church_id, v_title_clean, v_type_clean, v_timezone, 'scheduled',
    p_planned_start_at, p_planned_end_at, p_liturgy_leader_member_id
  )
  returning e.id, e.created_at into v_event_id, v_created_at;

  v_payload := jsonb_build_object(
    'event_id', v_event_id,
    'title', v_title_clean,
    'event_type', v_type_clean,
    'timezone', v_timezone,
    'status', 'scheduled',
    'planned_start_at', p_planned_start_at,
    'planned_end_at', p_planned_end_at,
    'liturgy_leader_member_id', p_liturgy_leader_member_id
  );

  insert into app_private.audit_entries (
    church_id, action, actor_user_id, actor_source, maintenance_operator,
    target_type, target_id, details, occurred_at
  ) values (
    p_church_id, c_action, v_user_id, 'application', null,
    'event', v_event_id, v_payload, v_created_at
  );

  insert into app_private.command_receipts (
    church_id, user_id, command_id, action, params_hash,
    result_member_id, result_entity_id, result_payload, created_at
  ) values (
    p_church_id, v_user_id, p_command_id, c_action, v_params_hash,
    null, v_event_id, v_payload, v_created_at
  );

  return query
  select p_command_id, c_action, p_church_id, v_event_id, v_payload, v_created_at;
end;
$function$;

alter function public.create_church_event(uuid, uuid, text, text, timestamptz, timestamptz, uuid) owner to postgres;
revoke all on function public.create_church_event(uuid, uuid, text, text, timestamptz, timestamptz, uuid) from public, anon, service_role;
grant execute on function public.create_church_event(uuid, uuid, text, text, timestamptz, timestamptz, uuid) to authenticated;

-- Restaura public.assign_event_liturgy_leader (definição canônica pré-030)
create or replace function public.assign_event_liturgy_leader(
  p_church_id uuid,
  p_command_id uuid,
  p_event_id uuid,
  p_new_liturgy_leader_member_id uuid,
  p_expected_version integer default null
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
security definer
set search_path = ''
set statement_timeout = '5s'
as $function$
declare
  v_user_id uuid;
  v_caller_member_id uuid;
  v_is_admin boolean;
  v_event record;
  v_params_hash bytea;
  v_existing_receipt record;
  v_payload jsonb;
  v_created_at timestamptz;
  c_action constant text := 'assign_event_liturgy_leader';
begin
  v_user_id := (select auth.uid());
  if v_user_id is null then
    raise exception 'Não autenticado.' using errcode = '28000';
  end if;
  if p_church_id is null or p_command_id is null or p_event_id is null or p_new_liturgy_leader_member_id is null then
    raise exception 'Parâmetros obrigatórios ausentes.' using errcode = '22004';
  end if;
  perform pg_advisory_xact_lock(hashtext(v_user_id::text), hashtext(p_command_id::text));
  select ca.member_id, ca.is_admin
  into v_caller_member_id, v_is_admin
  from app_private.church_access ca
  join auth.users u on u.id = ca.user_id
  join app_private.churches c on c.id = ca.church_id
  join app_private.members m on m.id = ca.member_id and m.church_id = ca.church_id
  where ca.user_id = v_user_id and ca.church_id = p_church_id
    and ca.status = 'active' and ca.onboarding_completed_at is not null
    and c.status = 'active' and m.status = 'active'
    and u.email_confirmed_at is not null and u.deleted_at is null
    and not coalesce(u.is_anonymous, false)
    and (u.banned_until is null or u.banned_until <= clock_timestamp());
  if v_caller_member_id is null or not coalesce(v_is_admin, false) then
    raise exception 'Apenas administradores ativos podem designar a liderança da liturgia.' using errcode = '42501';
  end if;
  v_params_hash := pg_catalog.sha256(convert_to(jsonb_build_object(
    'action', c_action, 'church_id', p_church_id, 'event_id', p_event_id,
    'new_liturgy_leader_member_id', p_new_liturgy_leader_member_id, 'expected_version', p_expected_version
  )::text, 'UTF8'));
  select cr.command_id, cr.action, cr.church_id, cr.result_entity_id, cr.result_payload, cr.created_at, cr.params_hash
  into v_existing_receipt
  from app_private.command_receipts cr
  where cr.user_id = v_user_id and cr.command_id = p_command_id;
  if v_existing_receipt.command_id is not null then
    if not coalesce(v_is_admin, false) then
      raise exception 'Apenas administradores ativos podem designar a liderança da liturgia.' using errcode = '42501';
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
  perform 1 from app_private.members as m
  where m.church_id = p_church_id and m.id = p_new_liturgy_leader_member_id and m.status = 'active'
  for share;
  if not found then
    raise exception 'Novo líder de liturgia não encontrado ou inativo nesta igreja.' using errcode = 'P0020';
  end if;
  select e.id, e.liturgy_leader_member_id, e.version, e.status
  into v_event
  from app_private.events as e
  where e.church_id = p_church_id and e.id = p_event_id
  for update;
  if v_event.id is null then
    raise exception 'Evento não encontrado nesta igreja.' using errcode = 'P0020';
  end if;
  if v_event.status in ('completed', 'cancelled') then
    raise exception 'Não é possível alterar a liturgia de um evento finalizado ou cancelado.' using errcode = 'P0020';
  end if;
  if p_expected_version is not null and v_event.version <> p_expected_version then
    raise exception 'Versão esperada divergente da versão atual do evento.' using errcode = 'P0020';
  end if;
  select ca.member_id, ca.is_admin
  into v_caller_member_id, v_is_admin
  from app_private.church_access ca
  join auth.users u on u.id = ca.user_id
  join app_private.churches c on c.id = ca.church_id
  join app_private.members m on m.id = ca.member_id and m.church_id = ca.church_id
  where ca.user_id = v_user_id and ca.church_id = p_church_id
    and ca.status = 'active' and ca.onboarding_completed_at is not null
    and c.status = 'active' and m.status = 'active'
    and u.email_confirmed_at is not null and u.deleted_at is null
    and not coalesce(u.is_anonymous, false)
    and (u.banned_until is null or u.banned_until <= clock_timestamp());
  if v_caller_member_id is null or not coalesce(v_is_admin, false) then
    raise exception 'Apenas administradores ativos podem designar a liderança da liturgia.' using errcode = '42501';
  end if;
  update app_private.events as e
  set liturgy_leader_member_id = p_new_liturgy_leader_member_id,
      version = e.version + 1,
      updated_at = clock_timestamp()
  where e.church_id = p_church_id and e.id = p_event_id
  returning e.updated_at into v_created_at;
  v_payload := jsonb_build_object(
    'event_id', p_event_id,
    'previous_liturgy_leader_member_id', v_event.liturgy_leader_member_id,
    'new_liturgy_leader_member_id', p_new_liturgy_leader_member_id,
    'version', v_event.version + 1
  );
  insert into app_private.audit_entries (
    church_id, action, actor_user_id, actor_source, maintenance_operator, target_type, target_id, details, occurred_at
  ) values (
    p_church_id, c_action, v_user_id, 'application', null, 'event', p_event_id, v_payload, v_created_at
  );
  insert into app_private.command_receipts (
    church_id, user_id, command_id, action, params_hash, result_member_id, result_entity_id, result_payload, created_at
  ) values (
    p_church_id, v_user_id, p_command_id, c_action, v_params_hash, null, p_event_id, v_payload, v_created_at
  );
  return query select p_command_id, c_action, p_church_id, p_event_id, v_payload, v_created_at;
end;
$function$;

alter function public.assign_event_liturgy_leader(uuid, uuid, uuid, uuid, integer) owner to postgres;
revoke all on function public.assign_event_liturgy_leader(uuid, uuid, uuid, uuid, integer) from public, anon, service_role;
grant execute on function public.assign_event_liturgy_leader(uuid, uuid, uuid, uuid, integer) to authenticated;

drop function if exists public.remove_church_liturgy_leader(uuid, uuid, uuid);
drop function if exists public.add_church_liturgy_leader(uuid, uuid, uuid);
drop function if exists public.list_church_liturgy_leaders(uuid);
drop table if exists app_private.church_liturgy_leaders;

commit;
