<#
.SYNOPSIS
  Harness executável da ordem inversa das 3 variantes de concorrência de convites (Migration 031 — Issue #147).
.DESCRIPTION
  Executa, em base descartável limpa clonada do baseline canônico no laboratório local, a ordem inversa
  das três variantes de concorrência entre `update_church_member_admin` e o fluxo de convites:
    - issue   : Emissão (B) confirma ANTES da Edição (A) -> A recebe P0026.
    - reissue : Edição (B) confirma ANTES da Reemissão (A) -> A revoga v1 já atualizado e emite v2.
    - redeem  : Precondição limpa (0 contas em auth.users para o destinatário); Edição (B) confirma
                ANTES do Resgate (A) concorrente -> A recebe 42501 (Convite não associado a esta conta).
    - all     : Executa issue, reissue e redeem em sequência, cada um em base descartável limpa.
.EXAMPLE
  powershell -NoProfile -ExecutionPolicy Bypass -File docs/sql/concurrency/031_concurrency_invite_inverse.ps1 -Variant all
  powershell -NoProfile -ExecutionPolicy Bypass -File docs/sql/concurrency/031_concurrency_invite_inverse.ps1 -Variant issue
  powershell -NoProfile -ExecutionPolicy Bypass -File docs/sql/concurrency/031_concurrency_invite_inverse.ps1 -Variant reissue
  powershell -NoProfile -ExecutionPolicy Bypass -File docs/sql/concurrency/031_concurrency_invite_inverse.ps1 -Variant redeem
#>
param(
  [ValidateSet('issue', 'reissue', 'redeem', 'all')]
  [string]$Variant = 'all',
  [string]$Container = 'supabase_db_escala-convites-http-lab',
  [string]$Database = 'escala_conc_086d',
  [string]$BaseDatabase = 'escala_rehearsal_086c',
  [string]$MigrationSql = ''
)

$ErrorActionPreference = 'Continue'
if ([string]::IsNullOrWhiteSpace($MigrationSql)) {
  $MigrationSql = (Resolve-Path (Join-Path $PSScriptRoot '..\031_update_church_member_admin.sql')).Path
}
$utf8NoBom = New-Object System.Text.UTF8Encoding($false)
$tmpDir = Join-Path ([System.IO.Path]::GetTempPath()) ("escala_inv_rev_" + [guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -ItemType Directory -Path $tmpDir -Force | Out-Null

function Invoke-SqlAdmin($targetDb, $sql) {
  $out = & docker exec $Container psql -U supabase_admin -d $targetDb -v ON_ERROR_STOP=1 -t -A -c $sql 2>&1
  return @{ Code = $LASTEXITCODE; Output = ($out -join "`n") }
}

function Reset-DisposableDb {
  & docker exec $Container psql -U supabase_admin -d postgres -c "SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE datname = '$Database' AND pid <> pg_backend_pid();" 2>&1 | Out-Null
  & docker exec $Container psql -U supabase_admin -d postgres -c "DROP DATABASE IF EXISTS $Database;" 2>&1 | Out-Null
  $res = Invoke-SqlAdmin 'postgres' "CREATE DATABASE $Database TEMPLATE $BaseDatabase OWNER postgres;"
  if ($res.Code -ne 0) { throw "CREATE DATABASE falhou: $($res.Output)" }
}

function Drop-DisposableDb {
  & docker exec $Container psql -U supabase_admin -d postgres -c "SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE datname = '$Database' AND pid <> pg_backend_pid();" 2>&1 | Out-Null
  & docker exec $Container psql -U supabase_admin -d postgres -c "DROP DATABASE IF EXISTS $Database;" 2>&1 | Out-Null
}

function Install-031 {
  & docker cp $MigrationSql "${Container}:/tmp/invrev_031.sql" 2>&1 | Out-Null
  $out = & docker exec $Container psql -U postgres -d $Database -v ON_ERROR_STOP=1 -f '/tmp/invrev_031.sql' 2>&1
  if ($LASTEXITCODE -ne 0) { throw "Instalação da 031 falhou: $($out -join "`n")" }
}

function Run-Pair($label, $sqlFirst, $sqlSecond, $appFirst) {
  Write-Host "`n=== $label ==="
  $f1 = Join-Path $tmpDir 'first.sql'
  $f2 = Join-Path $tmpDir 'second.sql'
  [System.IO.File]::WriteAllText($f1, $sqlFirst, $utf8NoBom)
  [System.IO.File]::WriteAllText($f2, $sqlSecond, $utf8NoBom)
  & docker cp $f1 "${Container}:/tmp/invrev_first.sql" 2>&1 | Out-Null
  & docker cp $f2 "${Container}:/tmp/invrev_second.sql" 2>&1 | Out-Null

  $o1 = Join-Path $tmpDir 'first.out'; $e1 = Join-Path $tmpDir 'first.err'
  $o2 = Join-Path $tmpDir 'second.out'; $e2 = Join-Path $tmpDir 'second.err'
  Remove-Item $o1, $e1, $o2, $e2 -ErrorAction SilentlyContinue

  $p1 = Start-Process -FilePath 'docker' -ArgumentList @('exec', $Container, 'psql', '-U', 'postgres', '-d', $Database, '-v', 'ON_ERROR_STOP=1', '-f', '/tmp/invrev_first.sql') -NoNewWindow -PassThru -RedirectStandardOutput $o1 -RedirectStandardError $e1
  $null = $p1.Handle

  $ready = $false
  for ($i = 0; $i -lt 100; $i++) {
    if ($p1.HasExited) { break }
    $chk = Invoke-SqlAdmin $Database "SELECT count(*) FROM pg_stat_activity a WHERE a.datname = '$Database' AND a.application_name = '$appFirst' AND a.state = 'active' AND a.query ~* 'v_waiter_count' AND EXISTS (SELECT 1 FROM pg_locks l WHERE l.pid = a.pid AND l.locktype = 'advisory' AND l.granted = true);"
    if ($chk.Code -eq 0 -and $chk.Output.Trim() -eq '1') { $ready = $true; break }
    Start-Sleep -Milliseconds 150
  }
  if (-not $ready) {
    $p1.WaitForExit(10000) | Out-Null
    $p1.Refresh()
    Write-Host "FIRST_NOT_READY EXIT=$($p1.ExitCode)`n$(Get-Content $e1 -Raw)"
    throw "Sessão primeira ($appFirst) não entrou na barreira de espera em $label"
  }

  Start-Sleep -Milliseconds 250
  $p2 = Start-Process -FilePath 'docker' -ArgumentList @('exec', $Container, 'psql', '-U', 'postgres', '-d', $Database, '-v', 'ON_ERROR_STOP=1', '-f', '/tmp/invrev_second.sql') -NoNewWindow -PassThru -RedirectStandardOutput $o2 -RedirectStandardError $e2
  $null = $p2.Handle

  $p1.WaitForExit(40000) | Out-Null
  $p2.WaitForExit(40000) | Out-Null
  $p1.Refresh(); $p2.Refresh()

  Write-Host "FIRST_EXIT=$($p1.ExitCode) SECOND_EXIT=$($p2.ExitCode)"
  Write-Host "--- FIRST STDERR ---`n$(Get-Content $e1 -Raw)"
  Write-Host "--- SECOND STDERR ---`n$(Get-Content $e2 -Raw)"
  if ($p1.ExitCode -ne 0 -or $p2.ExitCode -ne 0) {
    throw "Variante falhou ($label): FIRST_EXIT=$($p1.ExitCode) SECOND_EXIT=$($p2.ExitCode)"
  }
}

$variantsToRun = if ($Variant -eq 'all') { @('issue', 'reissue', 'redeem') } else { @($Variant) }

try {
  foreach ($v in $variantsToRun) {
    Reset-DisposableDb
    Install-031

    if ($v -eq 'issue') {
      $firstSql = @'
\set ON_ERROR_STOP on
set application_name = 'escala_inv_rev_v1_b';
begin;
do $$
declare
  v_church_id uuid := '00000000-0000-4000-8312-000000000001';
  v_admin1_uid uuid := '00000000-0000-4000-8312-000000000011';
  v_admin2_uid uuid := '00000000-0000-4000-8312-000000000012';
  v_admin1_mid uuid := '00000000-0000-4000-8312-000000000021';
  v_admin2_mid uuid := '00000000-0000-4000-8312-000000000022';
  v_target_mid uuid := '00000000-0000-4000-8312-000000000031';
  v_now timestamptz := clock_timestamp();
begin
  insert into auth.users (instance_id, id, aud, role, email, encrypted_password, email_confirmed_at, raw_app_meta_data, raw_user_meta_data, created_at, updated_at) values
    ('00000000-0000-0000-0000-000000000000', v_admin1_uid, 'authenticated', 'authenticated', 'inv1.admin1@exemplo.com', 'hash', v_now, '{"provider":"email","providers":["email"]}'::jsonb, '{}'::jsonb, v_now, v_now),
    ('00000000-0000-0000-0000-000000000000', v_admin2_uid, 'authenticated', 'authenticated', 'inv1.admin2@exemplo.com', 'hash', v_now, '{"provider":"email","providers":["email"]}'::jsonb, '{}'::jsonb, v_now, v_now);
  insert into app_private.churches (id, name, timezone, default_duration_policy, status)
  values (v_church_id, 'Variante 1 Inversa', 'America/Sao_Paulo', 'warn', 'active');
  insert into app_private.members (id, church_id, display_name, contact_email, status, created_by_user_id) values
    (v_admin1_mid, v_church_id, 'Admin V1 - 1', null, 'active', v_admin1_uid),
    (v_admin2_mid, v_church_id, 'Admin V1 - 2', null, 'active', v_admin1_uid),
    (v_target_mid, v_church_id, 'Alvo Emissao 031', 'orig.emissao@exemplo.com', 'active', v_admin1_uid);
  insert into app_private.church_access (church_id, user_id, member_id, is_admin, status, onboarding_completed_at, granted_by_user_id, granted_at) values
    (v_church_id, v_admin1_uid, v_admin1_mid, true, 'active', v_now, v_admin1_uid, v_now),
    (v_church_id, v_admin2_uid, v_admin2_mid, true, 'active', v_now, v_admin1_uid, v_now);
end;
$$;
commit;

begin isolation level read committed;
do $$
declare
  v_church_id uuid := '00000000-0000-4000-8312-000000000001';
  v_admin2_uid uuid := '00000000-0000-4000-8312-000000000012';
  v_target_mid uuid := '00000000-0000-4000-8312-000000000031';
  v_my_pid integer := pg_backend_pid();
  v_waiter_count integer := 0;
  v_waiter_pid integer;
  v_lock_type text; v_lock_mode text; v_lock_target text;
  v_eff_role text; v_attempts integer := 0;
begin
  perform set_config('request.jwt.claim.sub', v_admin2_uid::text, true);
  perform set_config('request.jwt.claim.role', 'authenticated', true);
  execute 'set local role authenticated';
  v_eff_role := current_user;
  perform * from public.issue_church_invitation(
    p_command_id => '00000000-0000-4000-8312-000000000902'::uuid,
    p_church_id => v_church_id,
    p_member_id => v_target_mid,
    p_recipient_email => 'emissao.b@exemplo.com'
  );
  execute 'reset role';
  raise notice 'INV_REV_V1_B_READY pid=% role=%', v_my_pid, v_eff_role;
  loop
    perform pg_stat_clear_snapshot();
    select count(*), min(a.pid) into v_waiter_count, v_waiter_pid
    from pg_stat_activity a
    where a.datname = current_database() and a.application_name = 'escala_inv_rev_v1_a' and v_my_pid = any(pg_blocking_pids(a.pid));
    exit when v_waiter_count = 1;
    v_attempts := v_attempts + 1;
    if v_attempts > 150 then raise exception 'TIMEOUT aguardando escala_inv_rev_v1_a'; end if;
    perform pg_sleep(0.2);
  end loop;
  select l.locktype, l.mode, coalesce(l.relation::regclass::text, format('advisory(%s,%s,objsubid=%s)', l.classid, l.objid, l.objsubid))
    into v_lock_type, v_lock_mode, v_lock_target
  from pg_locks l where l.pid = v_waiter_pid and l.granted = false limit 1;
  raise notice 'WAIT_OBSERVED variant=inverse_issue waiter_pid=% blocker_pid=% lock_type=% lock_mode=% lock_target=%',
    v_waiter_pid, v_my_pid, v_lock_type, v_lock_mode, v_lock_target;
end;
$$;
commit;
do $$ begin raise notice 'PASS_INV_REV_V1_B_COMMITTED_FIRST'; end; $$;
'@
      $secondSql = @'
\set ON_ERROR_STOP on
set application_name = 'escala_inv_rev_v1_a';
begin isolation level read committed;
do $$
declare
  v_church_id uuid := '00000000-0000-4000-8312-000000000001';
  v_admin1_uid uuid := '00000000-0000-4000-8312-000000000011';
  v_target_mid uuid := '00000000-0000-4000-8312-000000000031';
  v_ver0 text; v_eff_role text; v_sqlstate text; v_msg text;
  v_m record; v_i record; v_acc int; v_re int; v_ri int; v_au int;
begin
  select to_char(updated_at at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US"Z"') into v_ver0 from app_private.members where id = v_target_mid;
  perform set_config('request.jwt.claim.sub', v_admin1_uid::text, true);
  perform set_config('request.jwt.claim.role', 'authenticated', true);
  execute 'set local role authenticated';
  v_eff_role := current_user;
  begin
    perform * from public.update_church_member_admin(
      p_church_id => v_church_id, p_command_id => '00000000-0000-4000-8312-000000000901'::uuid,
      p_member_id => v_target_mid, p_display_name => 'Alvo Editado A', p_email => 'editado.a@exemplo.com', p_expected_updated_at => v_ver0
    );
    execute 'reset role';
    raise exception 'FALHA V1 INVERSA: Edição A não recebeu P0026 após emissão divergente!';
  exception when others then
    v_sqlstate := sqlstate; v_msg := sqlerrm;
    execute 'reset role';
    if v_sqlstate <> 'P0026' then
      raise exception 'FALHA V1 INVERSA: esperado P0026, obtido % (%)', v_sqlstate, v_msg;
    end if;
  end;

  select display_name, contact_email, to_char(updated_at at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US"Z"') as ver_now into v_m from app_private.members where id = v_target_mid;
  if not found then
    raise exception 'FALHA INVARIANTES V1 INVERSA: membro alvo ausente.';
  end if;
  select recipient_email, redeemed_at, revoked_at into v_i from app_private.access_invitations where church_id = v_church_id and member_id = v_target_mid and revoked_at is null;
  if not found then
    raise exception 'FALHA INVARIANTES V1 INVERSA: convite ativo ausente.';
  end if;
  select count(*) into v_acc from app_private.church_access where church_id = v_church_id and member_id = v_target_mid;
  select count(*) into v_re from app_private.command_receipts where church_id = v_church_id and action = 'update_church_member_admin';
  select count(*) into v_ri from app_private.command_receipts where church_id = v_church_id and action = 'issue_invitation';
  select count(*) into v_au from auth.users where email like 'inv1.%' or email in ('orig.emissao@exemplo.com','editado.a@exemplo.com','emissao.b@exemplo.com');

  if v_m.display_name is distinct from 'Alvo Emissao 031' or v_m.contact_email is distinct from 'orig.emissao@exemplo.com' or v_m.ver_now is distinct from v_ver0
     or v_i.recipient_email is distinct from 'emissao.b@exemplo.com' or v_i.redeemed_at is not null or v_acc <> 0 or v_re <> 0 or v_ri <> 1 or v_au <> 2 then
    raise exception 'FALHA INVARIANTES V1 INVERSA';
  end if;

  raise notice 'PASS_INV_REV_V1_A_P0026 role=% sqlstate=% member_name=% contact=% ver_preserved=t invite_recipient=% redeemed=f access=0 receipts_edit=0 receipts_issue=1 auth_users_intact=2',
    v_eff_role, v_sqlstate, v_m.display_name, v_m.contact_email, v_i.recipient_email;
end;
$$;
rollback;
'@
      Run-Pair 'V1 INVERSA: Emissão (B) confirma primeiro -> Edição (A) recebe P0026' $firstSql $secondSql 'escala_inv_rev_v1_b'
    }

    if ($v -eq 'reissue') {
      $firstSql = @'
\set ON_ERROR_STOP on
set application_name = 'escala_inv_rev_v2_b';
begin;
do $$
declare
  v_church_id uuid := '00000000-0000-4000-8313-000000000001';
  v_admin1_uid uuid := '00000000-0000-4000-8313-000000000011';
  v_admin2_uid uuid := '00000000-0000-4000-8313-000000000012';
  v_admin1_mid uuid := '00000000-0000-4000-8313-000000000021';
  v_admin2_mid uuid := '00000000-0000-4000-8313-000000000022';
  v_target_mid uuid := '00000000-0000-4000-8313-000000000031';
  v_now timestamptz := clock_timestamp();
begin
  insert into auth.users (instance_id, id, aud, role, email, encrypted_password, email_confirmed_at, raw_app_meta_data, raw_user_meta_data, created_at, updated_at) values
    ('00000000-0000-0000-0000-000000000000', v_admin1_uid, 'authenticated', 'authenticated', 'inv2.admin1@exemplo.com', 'hash', v_now, '{"provider":"email","providers":["email"]}'::jsonb, '{}'::jsonb, v_now, v_now),
    ('00000000-0000-0000-0000-000000000000', v_admin2_uid, 'authenticated', 'authenticated', 'inv2.admin2@exemplo.com', 'hash', v_now, '{"provider":"email","providers":["email"]}'::jsonb, '{}'::jsonb, v_now, v_now);
  insert into app_private.churches (id, name, timezone, default_duration_policy, status)
  values (v_church_id, 'Variante 2 Inversa', 'America/Sao_Paulo', 'warn', 'active');
  insert into app_private.members (id, church_id, display_name, contact_email, status, created_by_user_id) values
    (v_admin1_mid, v_church_id, 'Admin V2 - 1', null, 'active', v_admin1_uid),
    (v_admin2_mid, v_church_id, 'Admin V2 - 2', null, 'active', v_admin1_uid),
    (v_target_mid, v_church_id, 'Alvo Reemissao 031', 'reemissao.v1@exemplo.com', 'active', v_admin1_uid);
  insert into app_private.church_access (church_id, user_id, member_id, is_admin, status, onboarding_completed_at, granted_by_user_id, granted_at) values
    (v_church_id, v_admin1_uid, v_admin1_mid, true, 'active', v_now, v_admin1_uid, v_now),
    (v_church_id, v_admin2_uid, v_admin2_mid, true, 'active', v_now, v_admin1_uid, v_now);
  perform set_config('request.jwt.claim.sub', v_admin1_uid::text, true);
  perform set_config('request.jwt.claim.role', 'authenticated', true);
  execute 'set local role authenticated';
  perform * from public.issue_church_invitation('00000000-0000-4000-8313-000000000900'::uuid, v_church_id, v_target_mid, 'reemissao.v1@exemplo.com');
  execute 'reset role';
end;
$$;
commit;

begin isolation level read committed;
do $$
declare
  v_church_id uuid := '00000000-0000-4000-8313-000000000001';
  v_admin2_uid uuid := '00000000-0000-4000-8313-000000000012';
  v_target_mid uuid := '00000000-0000-4000-8313-000000000031';
  v_ver0 text; v_my_pid integer := pg_backend_pid();
  v_waiter_count integer := 0; v_waiter_pid integer;
  v_lock_type text; v_lock_mode text; v_lock_target text;
  v_eff_role text; v_attempts integer := 0;
begin
  select to_char(updated_at at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US"Z"') into v_ver0 from app_private.members where id = v_target_mid;
  perform set_config('request.jwt.claim.sub', v_admin2_uid::text, true);
  perform set_config('request.jwt.claim.role', 'authenticated', true);
  execute 'set local role authenticated';
  v_eff_role := current_user;
  perform * from public.update_church_member_admin(
    p_church_id => v_church_id, p_command_id => '00000000-0000-4000-8313-000000000902'::uuid,
    p_member_id => v_target_mid, p_display_name => 'Alvo Reemissao Editado B', p_email => 'edicao.b@exemplo.com', p_expected_updated_at => v_ver0
  );
  execute 'reset role';
  raise notice 'INV_REV_V2_B_READY pid=% role=%', v_my_pid, v_eff_role;
  loop
    perform pg_stat_clear_snapshot();
    select count(*), min(a.pid) into v_waiter_count, v_waiter_pid
    from pg_stat_activity a
    where a.datname = current_database() and a.application_name = 'escala_inv_rev_v2_a' and v_my_pid = any(pg_blocking_pids(a.pid));
    exit when v_waiter_count = 1;
    v_attempts := v_attempts + 1;
    if v_attempts > 150 then raise exception 'TIMEOUT aguardando escala_inv_rev_v2_a'; end if;
    perform pg_sleep(0.2);
  end loop;
  select l.locktype, l.mode, coalesce(l.relation::regclass::text, format('advisory(%s,%s,objsubid=%s)', l.classid, l.objid, l.objsubid))
    into v_lock_type, v_lock_mode, v_lock_target
  from pg_locks l where l.pid = v_waiter_pid and l.granted = false limit 1;
  raise notice 'WAIT_OBSERVED variant=inverse_reissue waiter_pid=% blocker_pid=% lock_type=% lock_mode=% lock_target=%',
    v_waiter_pid, v_my_pid, v_lock_type, v_lock_mode, v_lock_target;
end;
$$;
commit;
do $$ begin raise notice 'PASS_INV_REV_V2_B_COMMITTED_FIRST'; end; $$;
'@
      $secondSql = @'
\set ON_ERROR_STOP on
set application_name = 'escala_inv_rev_v2_a';
begin isolation level read committed;
do $$
declare
  v_church_id uuid := '00000000-0000-4000-8313-000000000001';
  v_admin1_uid uuid := '00000000-0000-4000-8313-000000000011';
  v_target_mid uuid := '00000000-0000-4000-8313-000000000031';
  v_eff_role text; v_prev_rev boolean;
begin
  perform set_config('request.jwt.claim.sub', v_admin1_uid::text, true);
  perform set_config('request.jwt.claim.role', 'authenticated', true);
  execute 'set local role authenticated';
  v_eff_role := current_user;
  select i.previous_invitation_revoked into v_prev_rev
  from public.issue_church_invitation('00000000-0000-4000-8313-000000000901'::uuid, v_church_id, v_target_mid, 'reemissao.v2@exemplo.com') i;
  execute 'reset role';
  if not coalesce(v_prev_rev, false) then raise exception 'FALHA V2 INVERSA: v1 não revogado!'; end if;
  raise notice 'INV_REV_V2_A_EXECUTED role=% prev_revoked=%', v_eff_role, v_prev_rev;
end;
$$;
commit;
do $$
declare
  v_church_id uuid := '00000000-0000-4000-8313-000000000001';
  v_target_mid uuid := '00000000-0000-4000-8313-000000000031';
  v_m record; v_open text; v_rev_email text; v_rev_cnt int; v_acc int; v_re int; v_ri int; v_au int;
begin
  select display_name, contact_email, (updated_at > created_at) as ver_adv into v_m from app_private.members where id = v_target_mid;
  if not found then
    raise exception 'FALHA INVARIANTES V2 INVERSA: membro alvo ausente.';
  end if;
  select recipient_email into v_open from app_private.access_invitations where church_id = v_church_id and member_id = v_target_mid and revoked_at is null and redeemed_at is null;
  if not found then
    raise exception 'FALHA INVARIANTES V2 INVERSA: convite aberto ausente.';
  end if;
  select recipient_email into v_rev_email from app_private.access_invitations where church_id = v_church_id and member_id = v_target_mid and revoked_at is not null;
  if not found then
    raise exception 'FALHA INVARIANTES V2 INVERSA: convite revogado ausente.';
  end if;
  select count(*) into v_rev_cnt from app_private.access_invitations where church_id = v_church_id and member_id = v_target_mid and revoked_at is not null;
  select count(*) into v_acc from app_private.church_access where church_id = v_church_id and member_id = v_target_mid;
  select count(*) into v_re from app_private.command_receipts where church_id = v_church_id and action = 'update_church_member_admin';
  select count(*) into v_ri from app_private.command_receipts where church_id = v_church_id and action = 'issue_invitation';
  select count(*) into v_au from auth.users where email like 'inv2.%' or email in ('reemissao.v1@exemplo.com','reemissao.v2@exemplo.com','edicao.b@exemplo.com');

  if v_m.display_name is distinct from 'Alvo Reemissao Editado B' or v_m.contact_email is distinct from 'edicao.b@exemplo.com' or not coalesce(v_m.ver_adv, false)
     or v_open is distinct from 'reemissao.v2@exemplo.com' or v_rev_email is distinct from 'edicao.b@exemplo.com' or v_rev_cnt <> 1 or v_acc <> 0 or v_re <> 1 or v_ri <> 2 or v_au <> 2 then
    raise exception 'FALHA INVARIANTES V2 INVERSA';
  end if;

  raise notice 'PASS_INV_REV_V2_FINAL member_name=% contact=% ver_advanced=t open_invite=% revoked_v1_recipient=% revoked_cnt=1 access=0 receipts_edit=1 receipts_issue=2 auth_users_intact=2',
    v_m.display_name, v_m.contact_email, v_open, v_rev_email;
end;
$$;
'@
      Run-Pair 'V2 INVERSA: Edição (B) confirma primeiro -> Reemissão (A) revoga v1 editado e emite v2' $firstSql $secondSql 'escala_inv_rev_v2_b'
    }

    if ($v -eq 'redeem') {
      # V3 INVERSA REFEITA (Item 2):
      # Precondição LIMPA: 0 contas em auth.users para 'convidado.limpo@exemplo.com' antes do início (confirmado por consulta).
      # Edição (B) entra primeiro, atualiza o e-mail do convite aberto para 'editado.antes.resgate@exemplo.com' (sucesso 00000),
      # segura lock e espera Resgate (A) concorrente bloquear.
      # Resgate (A) cria a conta em auth.users para 'convidado.limpo@exemplo.com' (simulando cadastro concorrente do convidado)
      # e chama redeem_invitation_confirm_name com o token original -> bloqueia em church_admin_continuity -> após COMMIT de B,
      # revalida recipient_email sob FOR UPDATE e recebe 42501 ('Convite não associado a esta conta.').
      $firstSql = @'
\set ON_ERROR_STOP on
set application_name = 'escala_inv_rev_v3_b';
begin;
do $$
declare
  v_church_id uuid := '00000000-0000-4000-8314-000000000001';
  v_admin1_uid uuid := '00000000-0000-4000-8314-000000000011';
  v_admin2_uid uuid := '00000000-0000-4000-8314-000000000012';
  v_admin1_mid uuid := '00000000-0000-4000-8314-000000000021';
  v_admin2_mid uuid := '00000000-0000-4000-8314-000000000022';
  v_target_mid uuid := '00000000-0000-4000-8314-000000000031';
  v_now timestamptz := clock_timestamp();
  v_raw_token text;
  v_pre_auth_cnt integer;
begin
  insert into auth.users (instance_id, id, aud, role, email, encrypted_password, email_confirmed_at, raw_app_meta_data, raw_user_meta_data, created_at, updated_at) values
    ('00000000-0000-0000-0000-000000000000', v_admin1_uid, 'authenticated', 'authenticated', 'inv3.admin1@exemplo.com', 'hash', v_now, '{"provider":"email","providers":["email"]}'::jsonb, '{}'::jsonb, v_now, v_now),
    ('00000000-0000-0000-0000-000000000000', v_admin2_uid, 'authenticated', 'authenticated', 'inv3.admin2@exemplo.com', 'hash', v_now, '{"provider":"email","providers":["email"]}'::jsonb, '{}'::jsonb, v_now, v_now);
  insert into app_private.churches (id, name, timezone, default_duration_policy, status)
  values (v_church_id, 'Variante 3 Inversa Precondicao Limpa', 'America/Sao_Paulo', 'warn', 'active');
  insert into app_private.members (id, church_id, display_name, contact_email, status, created_by_user_id) values
    (v_admin1_mid, v_church_id, 'Admin V3 - 1', null, 'active', v_admin1_uid),
    (v_admin2_mid, v_church_id, 'Admin V3 - 2', null, 'active', v_admin1_uid),
    (v_target_mid, v_church_id, 'Alvo Resgate Limpo 031', 'convidado.limpo@exemplo.com', 'active', v_admin1_uid);
  insert into app_private.church_access (church_id, user_id, member_id, is_admin, status, onboarding_completed_at, granted_by_user_id, granted_at) values
    (v_church_id, v_admin1_uid, v_admin1_mid, true, 'active', v_now, v_admin1_uid, v_now),
    (v_church_id, v_admin2_uid, v_admin2_mid, true, 'active', v_now, v_admin1_uid, v_now);

  -- Emite convite inicial para destinatário SEM conta em auth.users
  perform set_config('request.jwt.claim.sub', v_admin1_uid::text, true);
  perform set_config('request.jwt.claim.role', 'authenticated', true);
  execute 'set local role authenticated';
  select i.raw_token into v_raw_token
  from public.issue_church_invitation('00000000-0000-4000-8314-000000000900'::uuid, v_church_id, v_target_mid, 'convidado.limpo@exemplo.com') i;
  execute 'reset role';

  -- Confirmação explícita da precondição limpa (0 contas em auth.users para o destinatário)
  select count(*) into v_pre_auth_cnt
  from auth.users where lower(email) = 'convidado.limpo@exemplo.com';
  if v_pre_auth_cnt <> 0 then
    raise exception 'PRECONDICAO V3 VIOLADA: destinatario ja existe em auth.users (count=%)', v_pre_auth_cnt;
  end if;
  raise notice 'PRECONDITION_V3_CLEAN auth_users_for_recipient=% recipient=convidado.limpo@exemplo.com', v_pre_auth_cnt;

  -- Armazena token em tabela auxiliar descartável somente desta base descartável para entrega à Sessão A
  create table if not exists public._tmp_v3_inv_token (raw_token text);
  truncate public._tmp_v3_inv_token;
  insert into public._tmp_v3_inv_token values (v_raw_token);
end;
$$;
commit;

begin isolation level read committed;
do $$
declare
  v_church_id uuid := '00000000-0000-4000-8314-000000000001';
  v_admin1_uid uuid := '00000000-0000-4000-8314-000000000011';
  v_target_mid uuid := '00000000-0000-4000-8314-000000000031';
  v_ver0 text; v_my_pid integer := pg_backend_pid();
  v_waiter_count integer := 0; v_waiter_pid integer;
  v_lock_type text; v_lock_mode text; v_lock_target text;
  v_blocking_before_commit integer[];
  v_eff_role text; v_attempts integer := 0;
begin
  select to_char(updated_at at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US"Z"') into v_ver0 from app_private.members where id = v_target_mid;
  perform set_config('request.jwt.claim.sub', v_admin1_uid::text, true);
  perform set_config('request.jwt.claim.role', 'authenticated', true);
  execute 'set local role authenticated';
  v_eff_role := current_user;

  perform * from public.update_church_member_admin(
    p_church_id => v_church_id,
    p_command_id => '00000000-0000-4000-8314-000000000902'::uuid,
    p_member_id => v_target_mid,
    p_display_name => 'Alvo Resgate Editado B',
    p_email => 'editado.antes.resgate@exemplo.com',
    p_expected_updated_at => v_ver0
  );

  execute 'reset role';
  raise notice 'INV_REV_V3_B_READY b_pid=% role=% ver0=% sqlstate=00000', v_my_pid, v_eff_role, v_ver0;

  loop
    perform pg_stat_clear_snapshot();
    select count(*), min(a.pid) into v_waiter_count, v_waiter_pid
    from pg_stat_activity a
    where a.datname = current_database() and a.application_name = 'escala_inv_rev_v3_a' and v_my_pid = any(pg_blocking_pids(a.pid));
    exit when v_waiter_count = 1;
    v_attempts := v_attempts + 1;
    if v_attempts > 150 then raise exception 'TIMEOUT aguardando escala_inv_rev_v3_a'; end if;
    perform pg_sleep(0.2);
  end loop;

  perform pg_stat_clear_snapshot();
  v_blocking_before_commit := pg_blocking_pids(v_waiter_pid);
  select l.locktype, l.mode, coalesce(l.relation::regclass::text, format('advisory(%s,%s,objsubid=%s)', l.classid, l.objid, l.objsubid))
    into v_lock_type, v_lock_mode, v_lock_target
  from pg_locks l where l.pid = v_waiter_pid and l.granted = false limit 1;
  raise notice 'WAIT_OBSERVED variant=inverse_redeem b_confirmed_first_pid=% a_waited_pid=% a_pg_blocking_pids_before_b_commit=% lock_type=% lock_mode=% lock_target=%',
    v_my_pid, v_waiter_pid, v_blocking_before_commit, v_lock_type, v_lock_mode, v_lock_target;
end;
$$;
commit;
do $$
declare
  v_b_pid integer := pg_backend_pid();
  v_b_blocking_after integer[];
begin
  perform pg_stat_clear_snapshot();
  v_b_blocking_after := pg_blocking_pids(v_b_pid);
  raise notice 'PASS_INV_REV_V3_B_COMMITTED_FIRST b_pid=% b_pg_blocking_pids_after_commit=%', v_b_pid, v_b_blocking_after;
end;
$$;
'@
      $secondSql = @'
\set ON_ERROR_STOP on
set application_name = 'escala_inv_rev_v3_a';

-- Simula o convidado criando sua conta Auth no instante concorrente ao início do resgate
begin;
do $$
declare
  v_invitee_uid uuid := '00000000-0000-4000-8314-000000000013';
  v_now timestamptz := clock_timestamp();
begin
  insert into auth.users (instance_id, id, aud, role, email, encrypted_password, email_confirmed_at, raw_app_meta_data, raw_user_meta_data, created_at, updated_at)
  values ('00000000-0000-0000-0000-000000000000', v_invitee_uid, 'authenticated', 'authenticated', 'convidado.limpo@exemplo.com', 'hash', v_now, '{"provider":"email","providers":["email"]}'::jsonb, '{}'::jsonb, v_now, v_now);
end;
$$;
commit;

begin isolation level read committed;
do $$
declare
  v_church_id uuid := '00000000-0000-4000-8314-000000000001';
  v_invitee_uid uuid := '00000000-0000-4000-8314-000000000013';
  v_target_mid uuid := '00000000-0000-4000-8314-000000000031';
  v_raw_token text; v_eff_role text; v_sqlstate text; v_msg text;
  v_a_pid integer := pg_backend_pid();
  v_a_blocking_after integer[];
  v_m record; v_i record; v_acc int; v_re int; v_ri int; v_rr int; v_auth_email text;
begin
  select raw_token into v_raw_token from public._tmp_v3_inv_token limit 1;
  perform set_config('request.jwt.claim.sub', v_invitee_uid::text, true);
  perform set_config('request.jwt.claim.role', 'authenticated', true);
  execute 'set local role authenticated';
  v_eff_role := current_user;

  begin
    perform * from public.redeem_invitation_confirm_name(
      p_command_id => '00000000-0000-4000-8314-000000000901'::uuid,
      p_raw_token => v_raw_token,
      p_expected_display_name => 'Alvo Resgate Limpo 031'
    );
    execute 'reset role';
    raise exception 'FALHA V3 INVERSA: Resgate A teve sucesso apesar da troca de destinatário por B!';
  exception when others then
    v_sqlstate := sqlstate; v_msg := sqlerrm;
    execute 'reset role';
    if v_sqlstate <> '42501' or v_msg <> 'Convite não associado a esta conta.' then
      raise exception 'FALHA V3 INVERSA: esperado 42501 com mensagem "Convite não associado a esta conta.", obtido % (%)', v_sqlstate, v_msg;
    end if;
  end;

  perform pg_stat_clear_snapshot();
  v_a_blocking_after := pg_blocking_pids(v_a_pid);

  -- Leitura explícita que A enxerga APÓS o COMMIT de B (prova de snapshot atualizado sob READ COMMITTED)
  select display_name, contact_email, (updated_at > created_at) as ver_adv into v_m from app_private.members where id = v_target_mid;
  if not found then
    raise exception 'FALHA INVARIANTES V3 INVERSA: membro alvo ausente.';
  end if;
  select id, recipient_email, redeemed_at, redeemed_by_user_id, revoked_at, revoked_by_user_id
    into v_i from app_private.access_invitations where church_id = v_church_id and member_id = v_target_mid and revoked_at is null;
  if not found then
    raise exception 'FALHA INVARIANTES V3 INVERSA: convite ativo ausente.';
  end if;
  select count(*) into v_acc from app_private.church_access where church_id = v_church_id and member_id = v_target_mid;
  select count(*) into v_re from app_private.command_receipts where church_id = v_church_id and action = 'update_church_member_admin';
  select count(*) into v_ri from app_private.command_receipts where church_id = v_church_id and action = 'issue_invitation';
  select count(*) into v_rr from app_private.command_receipts where church_id = v_church_id and action = 'redeem_confirm_name';
  select email into v_auth_email from auth.users where id = v_invitee_uid;
  if not found then
    raise exception 'FALHA INVARIANTES V3 INVERSA: conta auth.users do convidado ausente.';
  end if;

  if v_m.display_name is distinct from 'Alvo Resgate Editado B' or v_m.contact_email is distinct from 'editado.antes.resgate@exemplo.com' or not coalesce(v_m.ver_adv, false)
     or v_i.recipient_email is distinct from 'editado.antes.resgate@exemplo.com'
     or v_i.redeemed_at is not null or v_i.redeemed_by_user_id is not null
     or v_i.revoked_at is not null or v_i.revoked_by_user_id is not null
     or v_acc <> 0 or v_re <> 1 or v_ri <> 1 or v_rr <> 0 or v_auth_email is distinct from 'convidado.limpo@exemplo.com' then
    raise exception 'FALHA INVARIANTES V3 INVERSA (membro/convite/conta/NULLs)';
  end if;

  raise notice 'A_POST_B_COMMIT_READ a_pid=% a_pg_blocking_pids_after_b_commit=% invitation_id=% recipient_seen_by_a=% redeemed_at_is_null=% revoked_at_is_null=% a_auth_email=% read_new_state=%',
    v_a_pid, v_a_blocking_after, v_i.id, v_i.recipient_email, (v_i.redeemed_at is null), (v_i.revoked_at is null), v_auth_email, (v_i.recipient_email = 'editado.antes.resgate@exemplo.com');
  raise notice 'PASS_INV_REV_V3_A_42501 a_pid=% role=% sqlstate=% msg=% | member_name=% contact=% ver_advanced=t invite_recipient=% redeemed=f access=0 receipts_edit=1 receipts_issue=1 receipts_redeem=0 auth_email_intact=%',
    v_a_pid, v_eff_role, v_sqlstate, v_msg, v_m.display_name, v_m.contact_email, v_i.recipient_email, v_auth_email;
end;
$$;
rollback;
'@
      Run-Pair 'V3 INVERSA (precondição limpa): Edição (B) confirma primeiro -> Resgate (A) recebe 42501' $firstSql $secondSql 'escala_inv_rev_v3_b'
    }

    Drop-DisposableDb
  }
  Write-Host "`nALL_INVERSE_VARIANTS_OK"
} finally {
  Drop-DisposableDb
  & docker exec $Container rm -f /tmp/invrev_* 2>&1 | Out-Null
  Remove-Item $tmpDir -Recurse -Force -ErrorAction SilentlyContinue
}
