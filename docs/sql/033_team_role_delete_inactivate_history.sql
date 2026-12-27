-- ============================================================================
-- 033_team_role_delete_inactivate_history.sql
-- Migração 033 — Issue #152 (26/12/2026)
-- Exclusão e inativação de função técnica (somente administrador ativo) e
-- leitura de histórico com funções ativas e inativas.
--
-- Contrato: claude/2026-12-26-contrato-rpcs-issue-152.md (Projeto).
-- Aplicar somente no TESTE (yshmtmjqwwsjrclhaqaf) após ensaio com ROLLBACK.
-- Piloto fora de escopo nesta sprint.
--
-- Não altera: list_church_team_roles (015), chaves estrangeiras, tabelas.
-- ============================================================================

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

-- ----------------------------------------------------------------------------
-- 1. public.delete_team_role
-- Exclui a função somente se nenhuma escala estiver em evento concluído,
-- cancelado ou em andamento (P0026). Escala futura ativa (scheduled) recusa a
-- exclusão por completo, inclusive com confirmação (P0026, decisão de 26/12/2026).
-- Escala futura substituída exige confirmação explícita (P0027). Escala futura
-- cancelada não conta como vínculo e é apagada junto com a exclusão.
-- ----------------------------------------------------------------------------
create or replace function public.delete_team_role(
  p_church_id uuid,
  p_command_id uuid,
  p_team_role_id uuid,
  p_confirm_future_removal boolean
)
returns jsonb
language plpgsql
security definer
set search_path = ''
set statement_timeout = '10s'
as $function$
declare
  v_uid uuid := (select auth.uid());
  v_caller app_private.church_access%rowtype;
  v_role app_private.team_roles%rowtype;
  v_confirm boolean := coalesce(p_confirm_future_removal, false);
  v_params jsonb;
  v_receipt app_private.member_permission_receipts%rowtype;
  v_blocking_count integer;
  v_future_count integer;
  v_active_future_count integer;
  v_assignment_ids uuid[];
  v_qualification_ids uuid[];
  v_result jsonb;
  v_locked_event_id uuid;
  v_locked_event_ids uuid[];
begin
  if v_uid is null then
    raise exception 'Não autenticado.' using errcode = '28000';
  end if;

  if p_church_id is null or p_command_id is null or p_team_role_id is null then
    raise exception 'Parâmetros obrigatórios ausentes.' using errcode = '22023';
  end if;

  v_params := jsonb_build_object(
    'action', 'delete_team_role',
    'church_id', p_church_id,
    'team_role_id', p_team_role_id,
    'confirm_future_removal', v_confirm
  );

  -- Ordem compatível com a 032: comando -> igreja
  perform pg_catalog.pg_advisory_xact_lock(hashtext(v_uid::text), hashtext(p_command_id::text));
  perform pg_catalog.pg_advisory_xact_lock(hashtext('team_roles_continuity'), hashtext(p_church_id::text));

  -- 2. Autoridade: somente administrador ativo
  select ca.* into v_caller
  from app_private.church_access ca
  join app_private.churches c on c.id = ca.church_id
  join app_private.members m on m.id = ca.member_id and m.church_id = ca.church_id
  join auth.users u on u.id = ca.user_id
  where ca.church_id = p_church_id and ca.user_id = v_uid
    and ca.status = 'active' and ca.onboarding_completed_at is not null
    and ca.is_admin = true
    and c.status = 'active' and m.status = 'active'
    and u.email_confirmed_at is not null and u.deleted_at is null
    and not coalesce(u.is_anonymous, false)
    and (u.banned_until is null or u.banned_until <= clock_timestamp())
  for share of ca, m, u;

  if not found then
    raise exception 'Operação exclusiva de administradores ativos desta igreja.' using errcode = '42501';
  end if;

  -- 1. Idempotência (depois da autoridade, como na 032)
  select r.* into v_receipt
  from app_private.member_permission_receipts r
  where r.user_id = v_uid and r.command_id = p_command_id;

  if found then
    if v_receipt.church_id <> p_church_id or v_receipt.params <> v_params then
      raise exception 'Comando já utilizado com outros parâmetros.' using errcode = '23505';
    end if;
    return v_receipt.result;
  end if;

  -- 3. Eventos das escalas desta função, travados ANTES da função.
  -- Ordem evento -> função é a mesma das inserções de escala (assign_event_participant
  -- e replace_event_participant travam o evento e depois a FK da função). Travar a
  -- função primeiro cria ciclo: a exclusão segura a função e espera o evento, a
  -- inserção segura o evento e espera a função (deadlock 40P01, reproduzido em duas
  -- sessões). Ordem ascendente por id dentro dos eventos.
  select coalesce(array_agg(x.id order by x.id), '{}'::uuid[]) into v_locked_event_ids
  from (
    select distinct e.id
    from app_private.assignments a
    join app_private.events e on e.church_id = a.church_id and e.id = a.event_id
    where a.church_id = p_church_id
      and a.team_role_id = p_team_role_id
  ) x;

  foreach v_locked_event_id in array v_locked_event_ids loop
    perform 1
    from app_private.events e
    where e.church_id = p_church_id and e.id = v_locked_event_id
    for update;
  end loop;

  -- 4. Localização da função nesta igreja (depois dos eventos)
  select tr.* into v_role
  from app_private.team_roles tr
  where tr.church_id = p_church_id and tr.id = p_team_role_id
  for update;

  if not found then
    raise exception 'Função não encontrada nesta igreja.' using errcode = 'P0002';
  end if;

  -- 4b. Revalida o conjunto sob a trava da função. Se uma inserção concorrente trouxe
  -- escala em evento ainda não travado, nada foi alterado: a operação aborta para
  -- nova tentativa do cliente (sem recibo gravado).
  if exists (
    select 1
    from app_private.assignments a
    where a.church_id = p_church_id
      and a.team_role_id = p_team_role_id
      and not (a.event_id = any (v_locked_event_ids))
  ) then
    raise exception 'Escalas da função mudaram durante a operação. Tente novamente.' using errcode = '40001';
  end if;

  -- O status dos eventos travados é lido depois dos locks (sem leitura prévia).

  -- 5. Bloqueio: escala em evento concluído, cancelado ou em andamento
  select count(*) into v_blocking_count
  from app_private.assignments a
  join app_private.events e on e.church_id = a.church_id and e.id = a.event_id
  where a.church_id = p_church_id
    and a.team_role_id = p_team_role_id
    and e.status in ('in_progress', 'completed', 'cancelled');

  if v_blocking_count > 0 then
    raise exception 'Função usada em evento concluído, cancelado ou em andamento. Utilize a inativação.' using errcode = 'P0026';
  end if;

  -- 5a. Escala futura ativa: exclusão recusada por completo (decisão de 26/12/2026).
  -- O administrador fica somente com a inativação.
  select count(*) into v_active_future_count
  from app_private.assignments a
  join app_private.events e on e.church_id = a.church_id and e.id = a.event_id
  where a.church_id = p_church_id
    and a.team_role_id = p_team_role_id
    and e.status = 'scheduled'
    and a.status = 'active';

  if v_active_future_count > 0 then
    raise exception 'Função com escala futura ativa. Não é possível excluir; utilize a inativação.' using errcode = 'P0026';
  end if;

  -- 5b. Escala futura substituída (vínculo passivo): exige confirmação explícita (P0027).
  -- Escala futura cancelada não conta como vínculo.
  select count(*) into v_future_count
  from app_private.assignments a
  join app_private.events e on e.church_id = a.church_id and e.id = a.event_id
  where a.church_id = p_church_id
    and a.team_role_id = p_team_role_id
    and e.status = 'scheduled'
    and a.status = 'replaced';

  if v_future_count > 0 and not v_confirm then
    raise exception 'Função vinculada a escalas futuras substituídas. Confirme a remoção dessas escalas para excluir.' using errcode = 'P0027';
  end if;

  -- 6. Conjunto de escalas futuras a apagar (substituídas e canceladas; ativas já recusadas em 5a)
  select coalesce(array_agg(a.id), '{}'::uuid[]) into v_assignment_ids
  from app_private.assignments a
  join app_private.events e on e.church_id = a.church_id and e.id = a.event_id
  where a.church_id = p_church_id
    and a.team_role_id = p_team_role_id
    and e.status = 'scheduled';

  -- Remove as referências internas entre as escalas do conjunto antes de apagar,
  -- porque as chaves replaced_assignment_id e replacement_assignment_id são RESTRICT.
  if coalesce(array_length(v_assignment_ids, 1), 0) > 0 then
    update app_private.assignments
    set replaced_assignment_id = null,
        replacement_assignment_id = null
    where church_id = p_church_id
      and id = any(v_assignment_ids);

    delete from app_private.assignments
    where church_id = p_church_id
      and id = any(v_assignment_ids);
  end if;

  -- 7. Aptidões da função
  select coalesce(array_agg(mq.id), '{}'::uuid[]) into v_qualification_ids
  from app_private.member_qualifications mq
  where mq.church_id = p_church_id
    and mq.team_role_id = p_team_role_id;

  delete from app_private.member_qualifications
  where church_id = p_church_id
    and team_role_id = p_team_role_id;

  -- 8. A própria função
  delete from app_private.team_roles
  where church_id = p_church_id
    and id = p_team_role_id;

  -- 9. Auditoria em múltiplas linhas (limite de 4096 bytes por details, audit_details_size).
  -- Uma linha por escala removida, uma por aptidão removida e uma linha-resumo.
  -- Todas compartilham command_id em details, para rastreamento pelo comando.
  insert into app_private.audit_entries (
    church_id, action, actor_user_id, actor_source, target_type, target_id, details
  )
  select
    p_church_id,
    'delete_team_role_assignment',
    v_uid,
    'application',
    'assignment',
    removed.id,
    jsonb_build_object(
      'command_id', p_command_id,
      'team_role_id', p_team_role_id,
      'team_id', v_role.team_id
    )
  from unnest(v_assignment_ids) as removed(id);

  insert into app_private.audit_entries (
    church_id, action, actor_user_id, actor_source, target_type, target_id, details
  )
  select
    p_church_id,
    'delete_team_role_qualification',
    v_uid,
    'application',
    'member_qualification',
    removed.id,
    jsonb_build_object(
      'command_id', p_command_id,
      'team_role_id', p_team_role_id,
      'team_id', v_role.team_id
    )
  from unnest(v_qualification_ids) as removed(id);

  insert into app_private.audit_entries (
    church_id, action, actor_user_id, actor_source, target_type, target_id, details
  ) values (
    p_church_id,
    'delete_team_role',
    v_uid,
    'application',
    'team_role',
    p_team_role_id,
    jsonb_build_object(
      'command_id', p_command_id,
      'team_id', v_role.team_id,
      'team_role_name', v_role.name,
      'future_removal_confirmed', v_confirm,
      'removed_assignment_count', coalesce(array_length(v_assignment_ids, 1), 0),
      'removed_qualification_count', coalesce(array_length(v_qualification_ids, 1), 0)
    )
  );

  -- 10. Resultado e recibo
  v_result := jsonb_build_object(
    'team_role_id', p_team_role_id,
    'deleted', true,
    'removed_assignment_ids', to_jsonb(v_assignment_ids),
    'removed_qualification_ids', to_jsonb(v_qualification_ids)
  );

  insert into app_private.member_permission_receipts (
    user_id, command_id, church_id, params, result
  ) values (
    v_uid, p_command_id, p_church_id, v_params, v_result
  );

  return v_result;
end;
$function$;

revoke all on function public.delete_team_role(uuid, uuid, uuid, boolean) from public, anon, service_role;
grant execute on function public.delete_team_role(uuid, uuid, uuid, boolean) to authenticated;

-- ----------------------------------------------------------------------------
-- 2. public.inactivate_team_role
-- Marca a função como inativa. Não apaga escalas nem aptidões.
-- ----------------------------------------------------------------------------
create or replace function public.inactivate_team_role(
  p_church_id uuid,
  p_command_id uuid,
  p_team_role_id uuid
)
returns jsonb
language plpgsql
security definer
set search_path = ''
set statement_timeout = '10s'
as $function$
declare
  v_uid uuid := (select auth.uid());
  v_caller app_private.church_access%rowtype;
  v_role app_private.team_roles%rowtype;
  v_params jsonb;
  v_receipt app_private.member_permission_receipts%rowtype;
  v_result jsonb;
begin
  if v_uid is null then
    raise exception 'Não autenticado.' using errcode = '28000';
  end if;

  if p_church_id is null or p_command_id is null or p_team_role_id is null then
    raise exception 'Parâmetros obrigatórios ausentes.' using errcode = '22023';
  end if;

  v_params := jsonb_build_object(
    'action', 'inactivate_team_role',
    'church_id', p_church_id,
    'team_role_id', p_team_role_id
  );

  perform pg_catalog.pg_advisory_xact_lock(hashtext(v_uid::text), hashtext(p_command_id::text));
  perform pg_catalog.pg_advisory_xact_lock(hashtext('team_roles_continuity'), hashtext(p_church_id::text));

  -- Autoridade: somente administrador ativo
  select ca.* into v_caller
  from app_private.church_access ca
  join app_private.churches c on c.id = ca.church_id
  join app_private.members m on m.id = ca.member_id and m.church_id = ca.church_id
  join auth.users u on u.id = ca.user_id
  where ca.church_id = p_church_id and ca.user_id = v_uid
    and ca.status = 'active' and ca.onboarding_completed_at is not null
    and ca.is_admin = true
    and c.status = 'active' and m.status = 'active'
    and u.email_confirmed_at is not null and u.deleted_at is null
    and not coalesce(u.is_anonymous, false)
    and (u.banned_until is null or u.banned_until <= clock_timestamp())
  for share of ca, m, u;

  if not found then
    raise exception 'Operação exclusiva de administradores ativos desta igreja.' using errcode = '42501';
  end if;

  -- Idempotência
  select r.* into v_receipt
  from app_private.member_permission_receipts r
  where r.user_id = v_uid and r.command_id = p_command_id;

  if found then
    if v_receipt.church_id <> p_church_id or v_receipt.params <> v_params then
      raise exception 'Comando já utilizado com outros parâmetros.' using errcode = '23505';
    end if;
    return v_receipt.result;
  end if;

  select tr.* into v_role
  from app_private.team_roles tr
  where tr.church_id = p_church_id and tr.id = p_team_role_id
  for update;

  if not found then
    raise exception 'Função não encontrada nesta igreja.' using errcode = 'P0002';
  end if;

  if v_role.status = 'inactive' then
    -- Função já inativa: sucesso sem alteração e sem auditoria nova
    v_result := jsonb_build_object(
      'team_role_id', p_team_role_id,
      'status', 'inactive',
      'already_inactive', true
    );
  else
    update app_private.team_roles
    set status = 'inactive'
    where church_id = p_church_id and id = p_team_role_id;

    insert into app_private.audit_entries (
      church_id, action, actor_user_id, actor_source, target_type, target_id, details
    ) values (
      p_church_id,
      'inactivate_team_role',
      v_uid,
      'application',
      'team_role',
      p_team_role_id,
      jsonb_build_object(
        'command_id', p_command_id,
        'team_id', v_role.team_id,
        'team_role_name', v_role.name
      )
    );

    v_result := jsonb_build_object(
      'team_role_id', p_team_role_id,
      'status', 'inactive',
      'already_inactive', false
    );
  end if;

  insert into app_private.member_permission_receipts (
    user_id, command_id, church_id, params, result
  ) values (
    v_uid, p_command_id, p_church_id, v_params, v_result
  );

  return v_result;
end;
$function$;

revoke all on function public.inactivate_team_role(uuid, uuid, uuid) from public, anon, service_role;
grant execute on function public.inactivate_team_role(uuid, uuid, uuid) to authenticated;

-- ----------------------------------------------------------------------------
-- 3. public.list_church_team_roles_history
-- Mesma autorização de list_church_team_roles (qualquer membro ativo).
-- Diferença: inclui funções inativas e indica se a função tem escalas.
-- ----------------------------------------------------------------------------
create or replace function public.list_church_team_roles_history(
  p_church_id uuid,
  p_team_id uuid
)
returns table (
  roles jsonb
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
  v_items jsonb;
begin
  v_user_id := (select auth.uid());
  if v_user_id is null then
    raise exception 'Não autenticado.' using errcode = '28000';
  end if;

  if p_church_id is null or p_team_id is null then
    raise exception 'Parâmetros obrigatórios ausentes.' using errcode = '22004';
  end if;

  select ca.member_id
  into v_caller_member_id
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

  select coalesce(
    jsonb_agg(
      jsonb_build_object(
        'id', tr.id,
        'team_role_id', tr.id,
        'role_id', tr.id,
        'church_id', tr.church_id,
        'team_id', tr.team_id,
        'name', tr.name,
        'description', tr.description,
        'status', tr.status,
        'has_history', exists (
          select 1
          from app_private.assignments a
          where a.church_id = tr.church_id
            and a.team_role_id = tr.id
        ),
        'created_at', tr.created_at,
        'updated_at', tr.updated_at
      ) order by tr.name asc
    ),
    '[]'::jsonb
  )
  into v_items
  from app_private.team_roles as tr
  where tr.church_id = p_church_id
    and tr.team_id = p_team_id;

  return query select v_items;
end;
$function$;

revoke all on function public.list_church_team_roles_history(uuid, uuid) from public, anon, service_role;
grant execute on function public.list_church_team_roles_history(uuid, uuid) to authenticated;

commit;
