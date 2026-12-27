-- ============================================================================
-- 032_manage_church_admin_replay_auth.sql
-- Migração 032 — Issue #148 (25/12/2026)
-- Revalidação da autoridade do operador antes do replay idempotente em
-- public.manage_church_admin(uuid, uuid, text, uuid).
--
-- Aplicar somente no TESTE (yshmtmjqwwsjrclhaqaf) nesta sprint. Piloto fora de escopo.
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

-- Endpoint RPC: public.manage_church_admin
create or replace function public.manage_church_admin(
  p_church_id uuid,
  p_target_member_id uuid,
  p_action text,
  p_command_id uuid
)
returns table (
  church_id uuid,
  command_id uuid,
  member_id uuid,
  is_admin boolean
)
language plpgsql
security definer
set search_path = ''
set statement_timeout = '10s'
as $function$
declare
  v_uid uuid := (select auth.uid());
  v_caller_access app_private.church_access%rowtype;
  v_target_access app_private.church_access%rowtype;
  v_target_user auth.users%rowtype;
  v_target_member app_private.members%rowtype;
  v_params jsonb;
  v_receipt app_private.member_permission_receipts%rowtype;
  v_action text;
  v_new_is_admin boolean;
begin
  if v_uid is null then
    raise exception 'Não autenticado.' using errcode = '28000';
  end if;

  if p_church_id is null or p_target_member_id is null or p_command_id is null or p_action is null then
    raise exception 'Parâmetros obrigatórios ausentes.' using errcode = '22023';
  end if;

  v_action := lower(trim(p_action));
  if v_action not in ('grant', 'revoke') then
    raise exception 'Ação inválida. Utilize grant ou revoke.' using errcode = '22023';
  end if;

  v_new_is_admin := (v_action = 'grant');

  -- Ordem compatível com escritores de acesso: comando -> continuidade -> igreja -> autoridade
  perform pg_catalog.pg_advisory_xact_lock(hashtext(v_uid::text), hashtext(p_command_id::text));
  perform pg_catalog.pg_advisory_xact_lock(hashtext('church_admin_continuity'), hashtext(p_church_id::text));

  v_params := jsonb_build_object(
    'church_id', p_church_id,
    'target_member_id', p_target_member_id,
    'action', v_action
  );

  -- 1a. Replay de saída voluntária (Opção A — Issue #148)
  if v_action = 'revoke' then
    select sr.* into v_receipt
    from app_private.member_permission_receipts sr
    where sr.user_id = v_uid
      and sr.command_id = p_command_id
      and sr.church_id = p_church_id
      and sr.params->>'action' = 'revoke'
      and sr.params = v_params
      and exists (
        select 1
        from app_private.church_access ca
        where ca.user_id = v_uid
          and ca.church_id = p_church_id
          and ca.member_id = p_target_member_id
          and ca.status = 'active'
      );

    if found then
      return query select
        p_church_id,
        p_command_id,
        p_target_member_id,
        (v_receipt.result->>'is_admin')::boolean;
      return;
    end if;
  end if;

  -- 2. Validação da Autoridade do Operador Convocador
  select ca.* into v_caller_access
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

  -- 1. Validação de Idempotência
  v_params := jsonb_build_object(
    'church_id', p_church_id,
    'target_member_id', p_target_member_id,
    'action', v_action
  );

  select r.* into v_receipt
  from app_private.member_permission_receipts r
  where r.user_id = v_uid and r.command_id = p_command_id;

  if found then
    if v_receipt.church_id <> p_church_id or v_receipt.params <> v_params then
      raise exception 'Comando já utilizado com outros parâmetros.' using errcode = '23505';
    end if;
    return query select
      p_church_id,
      p_command_id,
      p_target_member_id,
      (v_receipt.result->>'is_admin')::boolean;
    return;
  end if;

  -- 3. Localização e Bloqueio do Membro Alvo
  select m.* into v_target_member
  from app_private.members m
  where m.id = p_target_member_id and m.church_id = p_church_id
  for share of m;

  if not found or v_target_member.status <> 'active' then
    raise exception 'Membro alvo inexistente ou inativo nesta igreja.' using errcode = '22023';
  end if;

  -- 4. Localização e Bloqueio do Vínculo de Acesso do Alvo
  select ca.* into v_target_access
  from app_private.church_access ca
  where ca.member_id = p_target_member_id and ca.church_id = p_church_id
  for update of ca;

  if not found or v_target_access.status <> 'active' or v_target_access.onboarding_completed_at is null then
    raise exception 'Membro alvo não possui vínculo de acesso ativo e concluído nesta igreja.' using errcode = '22023';
  end if;

  -- Validação da Conta Auth do Alvo
  select u.* into v_target_user
  from auth.users u
  where u.id = v_target_access.user_id;

  if not found or v_target_user.deleted_at is not null
     or v_target_user.email_confirmed_at is null
     or coalesce(v_target_user.is_anonymous, false)
     or (v_target_user.banned_until is not null and v_target_user.banned_until > clock_timestamp()) then
    raise exception 'A conta do membro alvo não está ativa ou confirmada.' using errcode = '22023';
  end if;

  -- 5. Execução Conforme a Ação
  if v_action = 'grant' then
    if v_target_access.is_admin = true then
      -- Idempotência funcional (já é admin)
      insert into app_private.member_permission_receipts (user_id, command_id, church_id, params, result)
      values (v_uid, p_command_id, p_church_id, v_params, jsonb_build_object('is_admin', true, 'member_id', p_target_member_id));

      return query select p_church_id, p_command_id, p_target_member_id, true;
      return;
    end if;

    -- CA01: Uma conta não pode administrar ativamente duas igrejas
    if exists (
      select 1
      from app_private.church_access ca2
      where ca2.user_id = v_target_access.user_id
        and ca2.is_admin = true
        and ca2.status = 'active'
        and ca2.church_id <> p_church_id
    ) then
      raise exception 'Este membro já possui administração ativa em outra igreja.' using errcode = '23514';
    end if;

    update app_private.church_access
    set is_admin = true
    where id = v_target_access.id;

    insert into app_private.audit_entries (
      church_id, action, actor_user_id, actor_source, target_type, target_id, details
    ) values (
      p_church_id,
      'grant_church_admin',
      v_uid,
      'application',
      'church_access',
      v_target_access.id,
      jsonb_build_object(
        'command_id', p_command_id,
        'target_member_id', p_target_member_id,
        'target_user_id', v_target_access.user_id,
        'is_self_action', (v_uid = v_target_access.user_id)
      )
    );

  elsif v_action = 'revoke' then
    if v_target_access.is_admin is not true then
      -- Idempotência funcional (já não é admin)
      insert into app_private.member_permission_receipts (user_id, command_id, church_id, params, result)
      values (v_uid, p_command_id, p_church_id, v_params, jsonb_build_object('is_admin', false, 'member_id', p_target_member_id));

      return query select p_church_id, p_command_id, p_target_member_id, false;
      return;
    end if;

    -- CA02: A retirada é recusada se deixar a igreja sem outro administrador plenamente elegível
    -- O gatilho app_private.protect_last_active_admin() protege tanto revogação de terceiros quanto saída voluntária
    update app_private.church_access
    set is_admin = false
    where id = v_target_access.id;

    insert into app_private.audit_entries (
      church_id, action, actor_user_id, actor_source, target_type, target_id, details
    ) values (
      p_church_id,
      'revoke_church_admin',
      v_uid,
      'application',
      'church_access',
      v_target_access.id,
      jsonb_build_object(
        'command_id', p_command_id,
        'target_member_id', p_target_member_id,
        'target_user_id', v_target_access.user_id,
        'is_self_action', (v_uid = v_target_access.user_id)
      )
    );
  end if;

  -- 6. Gravação do Recibo de Comando
  insert into app_private.member_permission_receipts (
    user_id, command_id, church_id, params, result
  ) values (
    v_uid,
    p_command_id,
    p_church_id,
    v_params,
    jsonb_build_object('is_admin', v_new_is_admin, 'member_id', p_target_member_id)
  );

  return query select p_church_id, p_command_id, p_target_member_id, v_new_is_admin;
end;
$function$;

revoke all on function public.manage_church_admin(uuid, uuid, text, uuid) from public, anon, service_role;
grant execute on function public.manage_church_admin(uuid, uuid, text, uuid) to authenticated;

commit;
