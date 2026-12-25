-- ============================================================================
-- 032_rehearsal_manage_church_admin_replay_auth.sql
-- Ensaio transacional (termina obrigatoriamente em ROLLBACK) — Issue #148
-- Cobre CA1, CA2 e CA3 após aplicação da migração 032 em ambiente de TESTE.
--
-- Aplicar/executar somente no TESTE (yshmtmjqwwsjrclhaqaf) com autorização do PO.
-- Piloto fora de escopo.
-- ============================================================================

begin;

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
  v_receipt_count integer;
  v_audit_count integer;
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

  -- CA2: Replay do mesmo comando por administrador ainda vigente continua idempotente sem nova mutação
  v_result := pg_temp.r032_as(1, v_q_grant, '00000');
  select count(*) into v_receipt_count
  from app_private.member_permission_receipts
  where church_id = pg_temp.r032_id(100) and command_id = pg_temp.r032_id(1001);

  select count(*) into v_audit_count
  from app_private.audit_entries
  where church_id = pg_temp.r032_id(100) and action = 'grant_church_admin';

  if (v_result->>'is_admin')::boolean is not true or v_receipt_count <> 1 or v_audit_count <> 1 then
    raise exception 'CA2 falhou: replay idempotente gerou estado inesperado (receipts=%, audits=%).',
      v_receipt_count, v_audit_count;
  end if;

  -- CA3: Parâmetros divergentes com o mesmo command_id (admin vigente) continuam recusados com 23505
  perform pg_temp.r032_as(1, replace(v_q_grant, '''grant''', '''revoke'''), '23505');

  -- Admin 2 revoga autoridade administrativa de Admin 1 (cmd 1002); Admin 2 e Membro Alvo permanecem admins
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

  raise notice 'ENSAIO 032 OK: CA1 (42501 ex-admin no replay), CA2 (idempotência admin vigente) e CA3 (23505 parâmetros divergentes) validados.';
end;
$cases$;

rollback;
