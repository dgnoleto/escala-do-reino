-- ============================================================================
-- 032_rehearsal_manage_church_admin_replay_auth.sql
-- Ensaio transacional (termina obrigatoriamente em ROLLBACK) — Issue #148
-- Cobre CA1, CA2, CA3 e o comando novo por ex-administrador. A migração 032 é instalada somente dentro desta transação, para o ensaio.
--
-- Aplicar/executar somente no TESTE (yshmtmjqwwsjrclhaqaf) com autorização do PO.
-- Piloto fora de escopo.
-- A função 032 é substituída dentro desta transação (create or replace) e desfeita pelo rollback. O TESTE não é alterado de forma definitiva.
-- ============================================================================

begin;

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

create function pg_temp.r032_id(n integer) returns uuid language sql immutable as
$$ select ('03200000-0000-4000-8000-' || lpad(n::text, 12, '0'))::uuid $$;

create function pg_temp.r032_as(n integer, q text, expected text default '00000') returns jsonb
language plpgsql security invoker as $$
declare
  payload jsonb;
  code text := '00000';
  message text;
begin
  perform set_config('request.jwt.claim.sub', coalesce(pg_temp.r032_id(n)::text, ''), true);
  begin
    set local role authenticated;
    execute q into payload;
    reset role;
  exception when others then
    get stacked diagnostics code = returned_sqlstate, message = message_text;
    reset role;
  end;
  if code <> expected then
    raise exception 'Ensaio 032 falhou: esperado %, recebido %: %', expected, code, message;
  end if;
  return payload;
end $$;

-- Snapshot de escrita: recibos, auditorias e vínculos da igreja, com xmin e ctid
create function pg_temp.r032_snap(p_church uuid) returns jsonb
language sql stable as $$
  select jsonb_build_object(
    'receipts', coalesce((select jsonb_agg(to_jsonb(x) || jsonb_build_object('xmin', x.xmin::text, 'ctid', x.ctid::text) order by to_jsonb(x)::text)
      from app_private.member_permission_receipts x where x.church_id = p_church), '[]'::jsonb),
    'audits', coalesce((select jsonb_agg(to_jsonb(x) || jsonb_build_object('xmin', x.xmin::text, 'ctid', x.ctid::text) order by to_jsonb(x)::text)
      from app_private.audit_entries x where x.church_id = p_church), '[]'::jsonb),
    'access', coalesce((select jsonb_agg(to_jsonb(x) || jsonb_build_object('xmin', x.xmin::text, 'ctid', x.ctid::text) order by to_jsonb(x)::text)
      from app_private.church_access x where x.church_id = p_church), '[]'::jsonb)
  )
$$;

-- Verifica que o único delta de recibos é exatamente um recibo novo do operador/comando;
-- os demais recibos da igreja devem permanecer idênticos (conteúdo, xmin e ctid), na mesma ordem
create function pg_temp.r032_only_new_receipt(p_before jsonb, p_after jsonb, p_user uuid, p_cmd uuid) returns boolean
language sql stable as $$
  with new_rows as (
    select e from jsonb_array_elements(p_after->'receipts') e
    where e->>'user_id' = p_user::text and e->>'command_id' = p_cmd::text
  ),
  rest as (
    select coalesce(jsonb_agg(e order by ord), '[]'::jsonb) as arr
    from jsonb_array_elements(p_after->'receipts') with ordinality t(e, ord)
    where not (e->>'user_id' = p_user::text and e->>'command_id' = p_cmd::text)
  )
  select (select count(*) from new_rows) = 1
     and (select arr from rest) = p_before->'receipts'
$$;

-- Recibo novo do operador/comando (único, garantido por r032_only_new_receipt)
create function pg_temp.r032_new_receipt(p_after jsonb, p_user uuid, p_cmd uuid) returns jsonb
language sql stable as $$
  select (select e from jsonb_array_elements(p_after->'receipts') e
    where e->>'user_id' = p_user::text and e->>'command_id' = p_cmd::text limit 1)
$$;

-- Fixtures isoladas da transação (descartadas no ROLLBACK)
insert into auth.users(id, email, email_confirmed_at, raw_app_meta_data, raw_user_meta_data, created_at, updated_at)
select pg_temp.r032_id(n), 'rehearsal032_' || n || '@example.com', clock_timestamp(), '{"provider":"email"}'::jsonb,
  '{}'::jsonb, clock_timestamp(), clock_timestamp()
from generate_series(1, 3) n;

insert into app_private.churches(id, name, timezone, default_duration_policy) values
  (pg_temp.r032_id(100), 'Igreja Ensaio 032', 'America/Sao_Paulo', 'warn');

insert into app_private.members(id, church_id, display_name, created_by_user_id) values
  (pg_temp.r032_id(11), pg_temp.r032_id(100), 'Admin 1 Ensaio 032', pg_temp.r032_id(1)),
  (pg_temp.r032_id(12), pg_temp.r032_id(100), 'Admin 2 Ensaio 032', pg_temp.r032_id(1)),
  (pg_temp.r032_id(13), pg_temp.r032_id(100), 'Membro Alvo Ensaio 032', pg_temp.r032_id(1));

insert into app_private.church_access(church_id, user_id, member_id, is_admin, onboarding_completed_at, granted_by_user_id) values
  (pg_temp.r032_id(100), pg_temp.r032_id(1), pg_temp.r032_id(11), true,  clock_timestamp(), pg_temp.r032_id(1)),
  (pg_temp.r032_id(100), pg_temp.r032_id(2), pg_temp.r032_id(12), true,  clock_timestamp(), pg_temp.r032_id(1)),
  (pg_temp.r032_id(100), pg_temp.r032_id(3), pg_temp.r032_id(13), false, clock_timestamp(), pg_temp.r032_id(1));

do $cases$
declare
  v_result jsonb;
  v_q_grant text;
  v_q_self_revoke text;
  v_receipt_count integer;
  v_audit_count integer;
  v_ca_operator_before jsonb;
  v_ca_operator_after jsonb;
  v_ca_target_before jsonb;
  v_ca_target_after jsonb;
  v_ca_self_before jsonb;
  v_ca_self_after jsonb;
  v_total_receipts_before integer;
  v_total_receipts_after integer;
  v_total_audits_before integer;
  v_total_audits_after integer;
  v_new_cmd_receipt_count integer;
  v_snap_before jsonb;
  v_snap_after jsonb;
begin
  -- Preparação: Admin 1 concede admin ao Membro Alvo (cmd 1001)
  v_q_grant := format(
    'select to_jsonb(r) from public.manage_church_admin(%L, %L, %L, %L) r',
    pg_temp.r032_id(100), pg_temp.r032_id(13), 'grant', pg_temp.r032_id(1001)
  );
  v_result := pg_temp.r032_as(1, v_q_grant, '00000');
  if (v_result->>'is_admin')::boolean is not true then
    raise exception 'Preparação falhou: is_admin esperado true.';
  end if;

  -- Snapshot completo (todas as colunas + xmin + ctid) de app_private.church_access do operador e do membro alvo antes do replay (CA2)
  select to_jsonb(ca) || jsonb_build_object('xmin', ca.xmin::text, 'ctid', ca.ctid::text) into v_ca_operator_before
  from app_private.church_access ca
  where ca.church_id = pg_temp.r032_id(100) and ca.member_id = pg_temp.r032_id(11);

  select to_jsonb(ca) || jsonb_build_object('xmin', ca.xmin::text, 'ctid', ca.ctid::text) into v_ca_target_before
  from app_private.church_access ca
  where ca.church_id = pg_temp.r032_id(100) and ca.member_id = pg_temp.r032_id(13);

  -- CA2: Replay do mesmo comando por administrador ainda vigente continua idempotente sem nova mutação
  v_snap_before := pg_temp.r032_snap(pg_temp.r032_id(100));
  v_result := pg_temp.r032_as(1, v_q_grant, '00000');
  v_snap_after := pg_temp.r032_snap(pg_temp.r032_id(100));
  if v_snap_after is distinct from v_snap_before then
    raise exception 'CA2 falhou: escrita indevida no replay (snapshot de recibos, auditorias ou vínculos alterado).';
  end if;
  select count(*) into v_receipt_count
  from app_private.member_permission_receipts
  where church_id = pg_temp.r032_id(100) and command_id = pg_temp.r032_id(1001);

  select count(*) into v_audit_count
  from app_private.audit_entries
  where church_id = pg_temp.r032_id(100) and action = 'grant_church_admin';

  select to_jsonb(ca) || jsonb_build_object('xmin', ca.xmin::text, 'ctid', ca.ctid::text) into v_ca_operator_after
  from app_private.church_access ca
  where ca.church_id = pg_temp.r032_id(100) and ca.member_id = pg_temp.r032_id(11);

  select to_jsonb(ca) || jsonb_build_object('xmin', ca.xmin::text, 'ctid', ca.ctid::text) into v_ca_target_after
  from app_private.church_access ca
  where ca.church_id = pg_temp.r032_id(100) and ca.member_id = pg_temp.r032_id(13);

  if (v_result->>'is_admin')::boolean is not true or v_receipt_count <> 1 or v_audit_count <> 1 then
    raise exception 'CA2 falhou: replay idempotente gerou estado inesperado (receipts=%, audits=%).',
      v_receipt_count, v_audit_count;
  end if;

  if v_ca_operator_after is distinct from v_ca_operator_before then
    raise exception 'CA2 falhou: linha de church_access do operador foi alterada durante replay idempotente (antes=%, depois=%).',
      v_ca_operator_before, v_ca_operator_after;
  end if;

  if v_ca_target_after is distinct from v_ca_target_before then
    raise exception 'CA2 falhou: linha de church_access do membro alvo foi alterada durante replay idempotente (antes=%, depois=%).',
      v_ca_target_before, v_ca_target_after;
  end if;

  -- W1 (escrita idempotente): Admin 2 concede admin a quem já é admin, com cmd 1007 inédito.
  -- Esperado: sucesso, somente um recibo novo do User 2; sem alteração em auditorias nem em vínculos
  v_snap_before := pg_temp.r032_snap(pg_temp.r032_id(100));
  v_result := pg_temp.r032_as(2, format(
    'select to_jsonb(r) from public.manage_church_admin(%L, %L, %L, %L) r',
    pg_temp.r032_id(100), pg_temp.r032_id(13), 'grant', pg_temp.r032_id(1007)
  ), '00000');
  v_snap_after := pg_temp.r032_snap(pg_temp.r032_id(100));
  if (v_result->>'is_admin')::boolean is not true
     or not pg_temp.r032_only_new_receipt(v_snap_before, v_snap_after, pg_temp.r032_id(2), pg_temp.r032_id(1007))
     or (pg_temp.r032_new_receipt(v_snap_after, pg_temp.r032_id(2), pg_temp.r032_id(1007))->'params') is distinct from
        jsonb_build_object('church_id', pg_temp.r032_id(100), 'target_member_id', pg_temp.r032_id(13), 'action', 'grant')
     or (pg_temp.r032_new_receipt(v_snap_after, pg_temp.r032_id(2), pg_temp.r032_id(1007))->'result') is distinct from
        jsonb_build_object('is_admin', true, 'member_id', pg_temp.r032_id(13))
     or v_snap_after->'audits' is distinct from v_snap_before->'audits'
     or v_snap_after->'access' is distinct from v_snap_before->'access' then
    raise exception 'W1 falhou: grant idempotente deveria gravar somente um recibo novo do operador.';
  end if;

  -- CA3: Parâmetros divergentes com o mesmo command_id (admin vigente) continuam recusados com 23505
  perform pg_temp.r032_as(1, replace(v_q_grant, '''grant''', '''revoke'''), '23505');

  -- CA-SAÍDA (sucesso): Membro Alvo (User 3) sai da administração (revoke sobre si mesmo, cmd 1004)
  -- Admin 1 e Admin 2 ainda são admins ativos, preservando protect_last_active_admin
  v_q_self_revoke := format(
    'select to_jsonb(r) from public.manage_church_admin(%L, %L, %L, %L) r',
    pg_temp.r032_id(100), pg_temp.r032_id(13), 'revoke', pg_temp.r032_id(1004)
  );
  v_result := pg_temp.r032_as(3, v_q_self_revoke, '00000');
  if (v_result->>'is_admin')::boolean is not false then
    raise exception 'CA-SAÍDA preparação falhou: saída voluntária deveria retornar is_admin = false.';
  end if;

  select to_jsonb(ca) || jsonb_build_object('xmin', ca.xmin::text, 'ctid', ca.ctid::text) into v_ca_self_before
  from app_private.church_access ca
  where ca.church_id = pg_temp.r032_id(100) and ca.member_id = pg_temp.r032_id(13);

  select count(*) into v_total_receipts_before
  from app_private.member_permission_receipts
  where church_id = pg_temp.r032_id(100);

  select count(*) into v_total_audits_before
  from app_private.audit_entries
  where church_id = pg_temp.r032_id(100);

  -- Replay da saída voluntária (cmd 1004) com os mesmos parâmetros devolve recibo original (is_admin = false) sem mutação
  v_snap_before := pg_temp.r032_snap(pg_temp.r032_id(100));
  v_result := pg_temp.r032_as(3, v_q_self_revoke, '00000');
  v_snap_after := pg_temp.r032_snap(pg_temp.r032_id(100));
  if v_snap_after is distinct from v_snap_before then
    raise exception 'CA-SAÍDA (replay) falhou: escrita indevida no replay (snapshot de recibos, auditorias ou vínculos alterado).';
  end if;

  select to_jsonb(ca) || jsonb_build_object('xmin', ca.xmin::text, 'ctid', ca.ctid::text) into v_ca_self_after
  from app_private.church_access ca
  where ca.church_id = pg_temp.r032_id(100) and ca.member_id = pg_temp.r032_id(13);

  select count(*) into v_total_receipts_after
  from app_private.member_permission_receipts
  where church_id = pg_temp.r032_id(100);

  select count(*) into v_total_audits_after
  from app_private.audit_entries
  where church_id = pg_temp.r032_id(100);

  if (v_result->>'is_admin')::boolean is not false
     or v_ca_self_after is distinct from v_ca_self_before
     or v_total_receipts_after <> v_total_receipts_before
     or v_total_audits_after <> v_total_audits_before then
    raise exception 'CA-SAÍDA (sucesso) falhou: replay da saída voluntária divergiu ou gerou mutação (is_admin=%, receipts=%->%, audits=%->%).',
      v_result->>'is_admin', v_total_receipts_before, v_total_receipts_after, v_total_audits_before, v_total_audits_after;
  end if;

  -- CA-SAÍDA (parâmetros divergentes): Membro Alvo repete cmd 1004 com action 'grant' -> 42501 (não 23505)
  perform pg_temp.r032_as(3, replace(v_q_self_revoke, '''revoke''', '''grant'''), '42501');

  -- CA-SAÍDA (outro alvo com cmd 1004): ex-admin mantém action 'revoke' e reutiliza o command_id 1004 sobre Admin 2 -> 42501, sem recibo
  perform pg_temp.r032_as(3, format(
    'select to_jsonb(r) from public.manage_church_admin(%L, %L, %L, %L) r',
    pg_temp.r032_id(100), pg_temp.r032_id(12), 'revoke', pg_temp.r032_id(1004)
  ), '42501');

  -- CA-SAÍDA (command_id novo, mesmos parâmetros): ex-admin repete a saída com cmd 1006 inédito -> 42501 (não recibo do cmd 1004)
  perform pg_temp.r032_as(3, format(
    'select to_jsonb(r) from public.manage_church_admin(%L, %L, %L, %L) r',
    pg_temp.r032_id(100), pg_temp.r032_id(13), 'revoke', pg_temp.r032_id(1006)
  ), '42501');

  -- W2 (escrita idempotente): Admin 2 revoga quem já não é admin, com cmd 1008 inédito.
  -- Esperado: sucesso (is_admin = false), somente um recibo novo do User 2; sem alteração em auditorias nem em vínculos
  v_snap_before := pg_temp.r032_snap(pg_temp.r032_id(100));
  v_result := pg_temp.r032_as(2, format(
    'select to_jsonb(r) from public.manage_church_admin(%L, %L, %L, %L) r',
    pg_temp.r032_id(100), pg_temp.r032_id(13), 'revoke', pg_temp.r032_id(1008)
  ), '00000');
  v_snap_after := pg_temp.r032_snap(pg_temp.r032_id(100));
  if (v_result->>'is_admin')::boolean is not false
     or not pg_temp.r032_only_new_receipt(v_snap_before, v_snap_after, pg_temp.r032_id(2), pg_temp.r032_id(1008))
     or (pg_temp.r032_new_receipt(v_snap_after, pg_temp.r032_id(2), pg_temp.r032_id(1008))->'params') is distinct from
        jsonb_build_object('church_id', pg_temp.r032_id(100), 'target_member_id', pg_temp.r032_id(13), 'action', 'revoke')
     or (pg_temp.r032_new_receipt(v_snap_after, pg_temp.r032_id(2), pg_temp.r032_id(1008))->'result') is distinct from
        jsonb_build_object('is_admin', false, 'member_id', pg_temp.r032_id(13))
     or v_snap_after->'audits' is distinct from v_snap_before->'audits'
     or v_snap_after->'access' is distinct from v_snap_before->'access' then
    raise exception 'W2 falhou: revoke idempotente deveria gravar somente um recibo novo do operador.';
  end if;

  -- CA-OUTRO ALVO: Membro Alvo (já ex-admin) tenta revoke sobre Admin 2 com cmd 1005 -> 42501, sem recibo nem auditoria
  select count(*) into v_total_receipts_before
  from app_private.member_permission_receipts
  where church_id = pg_temp.r032_id(100);

  select count(*) into v_total_audits_before
  from app_private.audit_entries
  where church_id = pg_temp.r032_id(100);

  perform pg_temp.r032_as(3, format(
    'select to_jsonb(r) from public.manage_church_admin(%L, %L, %L, %L) r',
    pg_temp.r032_id(100), pg_temp.r032_id(12), 'revoke', pg_temp.r032_id(1005)
  ), '42501');

  select count(*) into v_new_cmd_receipt_count
  from app_private.member_permission_receipts
  where church_id = pg_temp.r032_id(100) and command_id = pg_temp.r032_id(1005);

  select count(*) into v_total_receipts_after
  from app_private.member_permission_receipts
  where church_id = pg_temp.r032_id(100);

  select count(*) into v_total_audits_after
  from app_private.audit_entries
  where church_id = pg_temp.r032_id(100);

  if v_new_cmd_receipt_count <> 0 or v_total_receipts_after <> v_total_receipts_before or v_total_audits_after <> v_total_audits_before then
    raise exception 'CA-OUTRO ALVO falhou: gravou recibo ou auditoria indevidamente (cmd1005_receipt=%, receipts=%->%, audits=%->%).',
      v_new_cmd_receipt_count, v_total_receipts_before, v_total_receipts_after, v_total_audits_before, v_total_audits_after;
  end if;

  -- Admin 2 revoga autoridade administrativa de Admin 1 (cmd 1002); Admin 2 permanece admin
  v_result := pg_temp.r032_as(2, format(
    'select to_jsonb(r) from public.manage_church_admin(%L, %L, %L, %L) r',
    pg_temp.r032_id(100), pg_temp.r032_id(11), 'revoke', pg_temp.r032_id(1002)
  ), '00000');
  if (v_result->>'is_admin')::boolean is not false then
    raise exception 'Revogação de Admin 1 falhou antes do teste CA1.';
  end if;

  -- CA1: Replay do comando já executado por ex-administrador (perdeu autoridade) é recusado com 42501
  perform pg_temp.r032_as(1, v_q_grant, '42501');

  -- CA1 (complemento): Replay com parâmetros divergentes por ex-administrador também falha por autoridade (42501)
  perform pg_temp.r032_as(1, replace(v_q_grant, '''grant''', '''revoke'''), '42501');

  -- Confirma ausência de mutação adicional nos contadores após as recusas
  select count(*) into v_receipt_count
  from app_private.member_permission_receipts
  where church_id = pg_temp.r032_id(100) and command_id = pg_temp.r032_id(1001);

  select count(*) into v_audit_count
  from app_private.audit_entries
  where church_id = pg_temp.r032_id(100) and action = 'grant_church_admin';

  if v_receipt_count <> 1 or v_audit_count <> 1 then
    raise exception 'CA1 falhou: houve mutação indevida após recusa 42501 (receipts=%, audits=%).',
      v_receipt_count, v_audit_count;
  end if;

  -- Caso adicional (parecer Codex): comando NOVO (cmd 1003) chamado por ex-administrador retorna 42501 sem gravar recibo nem auditoria
  select count(*) into v_total_receipts_before
  from app_private.member_permission_receipts
  where church_id = pg_temp.r032_id(100);

  select count(*) into v_total_audits_before
  from app_private.audit_entries
  where church_id = pg_temp.r032_id(100);

  perform pg_temp.r032_as(1, format(
    'select to_jsonb(r) from public.manage_church_admin(%L, %L, %L, %L) r',
    pg_temp.r032_id(100), pg_temp.r032_id(12), 'revoke', pg_temp.r032_id(1003)
  ), '42501');

  select count(*) into v_new_cmd_receipt_count
  from app_private.member_permission_receipts
  where church_id = pg_temp.r032_id(100) and command_id = pg_temp.r032_id(1003);

  select count(*) into v_total_receipts_after
  from app_private.member_permission_receipts
  where church_id = pg_temp.r032_id(100);

  select count(*) into v_total_audits_after
  from app_private.audit_entries
  where church_id = pg_temp.r032_id(100);

  if v_new_cmd_receipt_count <> 0 or v_total_receipts_after <> v_total_receipts_before or v_total_audits_after <> v_total_audits_before then
    raise exception 'Comando novo por ex-admin falhou: gravou recibo ou auditoria indevidamente (new_cmd_receipt=%, receipts=%->%, audits=%->%).',
      v_new_cmd_receipt_count, v_total_receipts_before, v_total_receipts_after, v_total_audits_before, v_total_audits_after;
  end if;

  -- CA-RECIBO ALHEIO: ex-admin (User 1) reutiliza o command_id 1004 emitido para User 3 -> 42501 (recibo filtrado por user_id)
  perform pg_temp.r032_as(1, v_q_self_revoke, '42501');

  -- CA-VÍNCULO REVOGADO (Opção A corrigida): User 3 perde o vínculo ativo após a saída; replay do cmd 1004 -> 42501 (não recibo)
  select count(*) into v_total_receipts_before
  from app_private.member_permission_receipts
  where church_id = pg_temp.r032_id(100);

  update app_private.church_access
  set status = 'revoked', revoked_at = clock_timestamp(), revoked_by_user_id = pg_temp.r032_id(1)
  where church_id = pg_temp.r032_id(100) and member_id = pg_temp.r032_id(13);

  perform pg_temp.r032_as(3, v_q_self_revoke, '42501');

  select count(*) into v_total_receipts_after
  from app_private.member_permission_receipts
  where church_id = pg_temp.r032_id(100);

  if v_total_receipts_after <> v_total_receipts_before then
    raise exception 'CA-VÍNCULO REVOGADO falhou: houve gravação de recibo indevida.';
  end if;

  raise notice 'ENSAIO 032 OK: CA1 (42501 ex-admin no replay), CA2 (idempotência + snapshot church_access admin vigente), CA3 (23505 parâmetros divergentes) e comando novo por ex-admin (42501) validados.';
end;
$cases$;

rollback;
