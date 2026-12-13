<#
.SYNOPSIS
  Harness executável de auditoria isolada para PR #154 (026+030, sem 031) ou PR #155 (026+031, sem 030).
.DESCRIPTION
  Executa na base descartável do laboratório local (PostgreSQL 17):
    - Seção A: Instalação isolada (026+030 ou 026+031) e verify canônico.
    - Seção B: Prova de serialização própria do PR na configuração isolada.
    - Seção C: Universo SECURITY DEFINER sem filtro + análise textual recursiva de transitividade
               contra o catálogo inteiro (public, app_private, auth, pg_catalog) com lista candidata completa.
    - Seção D: Controle positivo ANTES da janela (espera ativa em pg_stat_user_tables com timeout),
               prova de escrita zero para TODAS as funções chamáveis não escritoras (pg_stat_user_tables + MD5),
               e controle positivo DEPOIS da janela.
    - Seção E: Prova de escrita direta com USAGE temporário isolado em app_private, consulta explícita
               de tabelas em public e revogação do USAGE antes do descarte.
  Grava o log diretamente em UTF-8 (sem BOM) quando -OutLogPath for informado.
.EXAMPLE
  powershell -NoProfile -ExecutionPolicy Bypass -File docs/sql/concurrency/run_isolated_pr_audit.ps1 -TargetPR 154 -OutLogPath docs/sql/concurrency/2026-12-13-auditoria-log-bruto-030.txt
  powershell -NoProfile -ExecutionPolicy Bypass -File docs/sql/concurrency/run_isolated_pr_audit.ps1 -TargetPR 155 -OutLogPath docs/sql/concurrency/2026-12-13-auditoria-log-bruto-031.txt
#>
param(
  [Parameter(Mandatory = $true)]
  [ValidateSet('154', '155')]
  [string]$TargetPR,
  [string]$RepoRoot = '',
  [string]$OutLogPath = '',
  [string]$Container = 'supabase_db_escala-convites-http-lab',
  [string]$Database = 'escala_conc_086d',
  [string]$BaseDatabase = 'escala_rehearsal_086c',
  [int]$FlushTimeoutMs = 5000
)

$ErrorActionPreference = 'Continue'
if ([string]::IsNullOrWhiteSpace($RepoRoot)) {
  $RepoRoot = (Resolve-Path (Join-Path $PSScriptRoot '..\..\..')).Path
}
$utf8NoBom = New-Object System.Text.UTF8Encoding($false)
$tmpDir = Join-Path ([System.IO.Path]::GetTempPath()) ("escala_iso_audit_" + [guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -ItemType Directory -Path $tmpDir -Force | Out-Null
$script:LogLines = New-Object System.Collections.Generic.List[string]

function Log($text) {
  if ($null -eq $text) { return }
  foreach ($l in ($text -split "`r?`n")) {
    $script:LogLines.Add($l)
    Write-Host $l
  }
}

function Invoke-SqlAdmin($targetDb, $sql) {
  $out = & docker exec $Container psql -U supabase_admin -d $targetDb -v ON_ERROR_STOP=1 -t -A -c $sql 2>&1
  return @{ Code = $LASTEXITCODE; Output = ($out -join "`n") }
}
function Reset-DisposableDb {
  & docker exec $Container psql -U supabase_admin -d postgres -c "SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE datname = '$Database' AND pid <> pg_backend_pid();" 2>&1 | Out-Null
  & docker exec $Container psql -U supabase_admin -d postgres -c "DROP DATABASE IF EXISTS $Database;" 2>&1 | Out-Null
  $res = Invoke-SqlAdmin 'postgres' "CREATE DATABASE $Database TEMPLATE $BaseDatabase OWNER postgres;"
  if ($res.Code -ne 0) { throw "CREATE DATABASE failed: $($res.Output)" }
}
function Drop-DisposableDb {
  & docker exec $Container psql -U supabase_admin -d postgres -c "SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE datname = '$Database' AND pid <> pg_backend_pid();" 2>&1 | Out-Null
  & docker exec $Container psql -U supabase_admin -d postgres -c "DROP DATABASE IF EXISTS $Database;" 2>&1 | Out-Null
}
function Copy-And-RunFile($localPath, $remoteName) {
  & docker cp $localPath "${Container}:/tmp/$remoteName" 2>&1 | Out-Null
  $out = & docker exec $Container psql -U postgres -d $Database -v ON_ERROR_STOP=1 -f "/tmp/$remoteName" 2>&1
  return @{ Code = $LASTEXITCODE; Output = ($out -join "`n") }
}
function Write-And-RunSql($sqlText, $remoteName) {
  $localFile = Join-Path $tmpDir $remoteName
  [System.IO.File]::WriteAllText($localFile, $sqlText, $utf8NoBom)
  return Copy-And-RunFile $localFile $remoteName
}

function Run-ParallelPair($label, $fileA, $fileB, $appNameA) {
  Log "`n--- $label ---"
  & docker cp $fileA "${Container}:/tmp/iso_a.sql" 2>&1 | Out-Null
  & docker cp $fileB "${Container}:/tmp/iso_b.sql" 2>&1 | Out-Null
  $oA = Join-Path $tmpDir 'iso_a.out'; $eA = Join-Path $tmpDir 'iso_a.err'
  $oB = Join-Path $tmpDir 'iso_b.out'; $eB = Join-Path $tmpDir 'iso_b.err'
  Remove-Item $oA, $eA, $oB, $eB -ErrorAction SilentlyContinue
  $pA = Start-Process -FilePath 'docker' -ArgumentList @('exec', $Container, 'psql', '-U', 'postgres', '-d', $Database, '-v', 'ON_ERROR_STOP=1', '-f', '/tmp/iso_a.sql') -NoNewWindow -PassThru -RedirectStandardOutput $oA -RedirectStandardError $eA
  $null = $pA.Handle
  $ready = $false
  for ($i = 0; $i -lt 100; $i++) {
    if ($pA.HasExited) { break }
    $chk = Invoke-SqlAdmin $Database "SELECT count(*) FROM pg_stat_activity a WHERE a.datname = '$Database' AND a.application_name = '$appNameA' AND a.state = 'active' AND a.query ~* 'v_waiter_count' AND EXISTS (SELECT 1 FROM pg_locks l WHERE l.pid = a.pid AND l.locktype = 'advisory' AND l.granted = true);"
    if ($chk.Code -eq 0 -and $chk.Output.Trim() -eq '1') { $ready = $true; break }
    Start-Sleep -Milliseconds 150
  }
  if (-not $ready) { $pA.WaitForExit(10000) | Out-Null; throw "Session A ($appNameA) not ready: $(Get-Content $eA -Raw)" }
  Start-Sleep -Milliseconds 250
  $pB = Start-Process -FilePath 'docker' -ArgumentList @('exec', $Container, 'psql', '-U', 'postgres', '-d', $Database, '-v', 'ON_ERROR_STOP=1', '-f', '/tmp/iso_b.sql') -NoNewWindow -PassThru -RedirectStandardOutput $oB -RedirectStandardError $eB
  $null = $pB.Handle
  $pA.WaitForExit(40000) | Out-Null; $pB.WaitForExit(40000) | Out-Null
  $pA.Refresh(); $pB.Refresh()
  Log "A_EXIT=$($pA.ExitCode) B_EXIT=$($pB.ExitCode)"
  Log "A STDERR:`n$(Get-Content $eA -Raw)"
  Log "B STDERR:`n$(Get-Content $eB -Raw)"
  if ($pA.ExitCode -ne 0 -or $pB.ExitCode -ne 0) { throw "Parallel pair failed: A=$($pA.ExitCode) B=$($pB.ExitCode)" }
}

function Read-StatsAndChecksums {
  $sql = @'
select pg_stat_clear_snapshot();
do $$
declare
  v_r record;
  v_md5 text;
  v_ins bigint;
  v_upd bigint;
  v_del bigint;
begin
  for v_r in
    select n.nspname as sch, c.relname as tbl, n.nspname || '.' || c.relname as fq
    from pg_class c join pg_namespace n on n.oid = c.relnamespace
    where n.nspname in ('app_private', 'public') and c.relkind = 'r'
      and c.relname not like '_audit_%'
    order by 1, 2
  loop
    select coalesce(s.n_tup_ins, 0), coalesce(s.n_tup_upd, 0), coalesce(s.n_tup_del, 0)
      into v_ins, v_upd, v_del
    from pg_stat_user_tables s
    where s.schemaname = v_r.sch and s.relname = v_r.tbl;

    execute format(
      'select md5(coalesce(string_agg(row_to_json(t)::text, ''|'' order by row_to_json(t)::text), '''')) from %I.%I t',
      v_r.sch, v_r.tbl
    ) into v_md5;

    raise notice 'STATROW|%|%|%|%|%', v_r.fq, coalesce(v_ins, 0), coalesce(v_upd, 0), coalesce(v_del, 0), v_md5;
  end loop;
end;
$$;
'@
  $r = Write-And-RunSql $sql 'iso_snap.sql'
  $map = @{}
  foreach ($line in ($r.Output -split "`n")) {
    if ($line -match 'STATROW\|([^|]+)\|(\d+)\|(\d+)\|(\d+)\|([0-9a-f]+)') {
      $map[$Matches[1]] = @{ Ins = [long]$Matches[2]; Upd = [long]$Matches[3]; Del = [long]$Matches[4]; Md5 = $Matches[5] }
    }
  }
  return $map
}

function Invoke-PositiveControl($phaseLabel, $markerText) {
  Log "`n--- CONTROLE POSITIVO ($phaseLabel): UPDATE app_private.members + INSERT app_private.audit_entries ---"
  $before = Read-StatsAndChecksums
  if ($before.Count -lt 23) { throw "Controle positivo abortado: apenas $($before.Count) tabelas lidas." }

  $bMemUpd = $before['app_private.members'].Upd
  $bMemMd5 = $before['app_private.members'].Md5
  $bAudIns = $before['app_private.audit_entries'].Ins
  $bAudMd5 = $before['app_private.audit_entries'].Md5

  $writeSql = @"
begin;
do `$`$
declare v_ids record;
begin
  select * into v_ids from public._audit_ids limit 1;
  update app_private.members
     set display_name = 'Admin Isolado $markerText'
   where id = v_ids.admin_mid;
  insert into app_private.audit_entries (
    church_id, action, actor_user_id, actor_source, maintenance_operator,
    target_type, target_id, details, occurred_at
  ) values (
    v_ids.church_id, 'positive_control_$markerText', v_ids.admin_uid, 'application', null,
    'member', v_ids.admin_mid, jsonb_build_object('phase', '$phaseLabel'), clock_timestamp()
  );
  perform pg_stat_force_next_flush();
end;
`$`$;
commit;
"@
  $rW = Write-And-RunSql $writeSql 'iso_posctrl.sql'
  if ($rW.Code -ne 0) { throw "Controle positivo ($phaseLabel) falhou na escrita: $($rW.Output)" }

  # Espera ativa consultando pg_stat_user_tables ate ambos os deltas aparecerem (sem sleep fixo cego)
  $sw = [System.Diagnostics.Stopwatch]::StartNew()
  $flushed = $false
  $after = $null
  $polls = 0
  while ($sw.ElapsedMilliseconds -lt $FlushTimeoutMs) {
    $polls++
    $after = Read-StatsAndChecksums
    $dMemUpd = $after['app_private.members'].Upd - $bMemUpd
    $dAudIns = $after['app_private.audit_entries'].Ins - $bAudIns
    if ($dMemUpd -ge 1 -and $dAudIns -ge 1) {
      $flushed = $true
      break
    }
    Start-Sleep -Milliseconds 25
  }
  $sw.Stop()

  if (-not $flushed) {
    throw "CONTROLE POSITIVO ($phaseLabel) INVALIDO: timeout de ${FlushTimeoutMs}ms atingido sem flush em pg_stat_user_tables (polls=$polls)."
  }

  $aMemMd5 = $after['app_private.members'].Md5
  $aAudMd5 = $after['app_private.audit_entries'].Md5
  $memMd5Changed = ($bMemMd5 -ne $aMemMd5)
  $audMd5Changed = ($bAudMd5 -ne $aAudMd5)

  Log ("POS_CTRL_OK phase={0} flush_wait_ms={1} timeout_ms={2} polls={3}" -f $phaseLabel, $sw.ElapsedMilliseconds, $FlushTimeoutMs, $polls)
  Log ("  members       : n_tup_upd {0}->{1} (delta=+{2}) | md5 {3} -> {4} (changed={5})" -f $bMemUpd, $after['app_private.members'].Upd, ($after['app_private.members'].Upd - $bMemUpd), $bMemMd5, $aMemMd5, $memMd5Changed)
  Log ("  audit_entries : n_tup_ins {0}->{1} (delta=+{2}) | md5 {3} -> {4} (changed={5})" -f $bAudIns, $after['app_private.audit_entries'].Ins, ($after['app_private.audit_entries'].Ins - $bAudIns), $bAudMd5, $aAudMd5, $audMd5Changed)

  if (-not $memMd5Changed -or -not $audMd5Changed) {
    throw "CONTROLE POSITIVO ($phaseLabel) FALHOU: MD5 nao mudou apos escrita controlada!"
  }
  return @{ FlushMs = $sw.ElapsedMilliseconds; AfterSnapshot = $after }
}

$is154 = ($TargetPR -eq '154')
$prLabel = if ($is154) { 'PR #154 (Issue #150 — Migration 030)' } else { 'PR #155 (Issue #147 — Migration 031)' }
$sqlList = if ($is154) { @('docs/sql/026_event_program_editing.sql', 'docs/sql/030_church_liturgy_leaders.sql') } else { @('docs/sql/026_event_program_editing.sql', 'docs/sql/031_update_church_member_admin.sql') }
$sql026Path = Join-Path $RepoRoot 'docs/sql/026_event_program_editing.sql'
if ($is154) {
  $migrPath = Join-Path $RepoRoot 'docs/sql/030_church_liturgy_leaders.sql'
  $verifyPath = Join-Path $RepoRoot 'docs/sql/030_verify_church_liturgy_leaders.sql'
  $suspendPath = Join-Path $RepoRoot 'docs/sql/concurrency/030_rollback_admission_suspend.sql'
} else {
  $migrPath = Join-Path $RepoRoot 'docs/sql/031_update_church_member_admin.sql'
  $verifyPath = Join-Path $RepoRoot 'docs/sql/031_verify_update_church_member_admin.sql'
  $suspendPath = Join-Path $RepoRoot 'docs/sql/concurrency/031_rollback_admission_suspend.sql'
}

try {
  Log "==============================================================================="
  Log "AUDITORIA ISOLADA: $prLabel"
  Log "Data: 13/12/2026 | Contêiner: $Container | Base descartável: $Database (de $BaseDatabase)"
  Log "SQLs instaladas sobre baseline: $($sqlList -join ', ')"
  if ($is154) { Log "Confirmacao: Migration 031 NAO instalada nesta configuracao." }
  else { Log "Confirmacao: Migration 030 NAO instalada nesta configuracao." }
  Log "==============================================================================="

  # ---------------------------------------------------------------------------
  # A. Instalacao isolada + VERIFY
  # ---------------------------------------------------------------------------
  Log "`n[SECAO A] INSTALACAO ISOLADA E VERIFY"
  Reset-DisposableDb
  $r026 = Copy-And-RunFile $sql026Path 'iso_026.sql'
  $rMig = Copy-And-RunFile $migrPath 'iso_migr.sql'
  $rVer = Copy-And-RunFile $verifyPath 'iso_verify.sql'
  Log "INSTALL_026_CODE=$($r026.Code) INSTALL_MIGR_CODE=$($rMig.Code) VERIFY_CODE=$($rVer.Code)"
  Log ($rVer.Output.Trim())
  if ($r026.Code -ne 0 -or $rMig.Code -ne 0 -or $rVer.Code -ne 0) { throw "Secao A falhou" }

  # ---------------------------------------------------------------------------
  # B. Prova de serializacao propria do PR na mesma configuracao isolada
  # ---------------------------------------------------------------------------
  Log "`n[SECAO B] PROVA DE SERIALIZACAO PROPRIA DO PR (CONFIGURACAO ISOLADA)"
  if ($is154) {
    Run-ParallelPair 'PR #154 (026+030, sem 031): 030 Sessions A & B (assign_event_liturgy_leader -> P0020)' `
      (Join-Path $RepoRoot 'docs/sql/concurrency/030_concurrency_session_a.sql') `
      (Join-Path $RepoRoot 'docs/sql/concurrency/030_concurrency_session_b.sql') `
      'escala_conc_030_session_a'
  } else {
    Run-ParallelPair 'PR #155 (026+031, sem 030): 031 Sessions A & B (update_church_member_admin -> P0019)' `
      (Join-Path $RepoRoot 'docs/sql/concurrency/031_concurrency_session_a.sql') `
      (Join-Path $RepoRoot 'docs/sql/concurrency/031_concurrency_session_b.sql') `
      'escala_conc_031_session_a'
    Drop-DisposableDb
    Log "`n--- PR #155 (sem 030): V3 Inversa (edicao x resgate, precondicao limpa) ---"
    $v3Out = & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $RepoRoot 'docs/sql/concurrency/031_concurrency_invite_inverse.ps1') -Variant redeem -Container $Container -Database $Database -BaseDatabase $BaseDatabase 2>&1
    Log ($v3Out -join "`n")
    Log "V3_INVERSE_EXIT=$LASTEXITCODE"
    if ($LASTEXITCODE -ne 0) { throw "V3 inversa falhou" }
  }
  Drop-DisposableDb

  # ---------------------------------------------------------------------------
  # C. Universo sem filtro + Seed + Controle Positivo ANTES + Suspensao +
  #    Analise Textual Recursiva de Transitividade (Ponto 2)
  # ---------------------------------------------------------------------------
  Log "`n[SECAO C] UNIVERSO SECURITY DEFINER SEM FILTRO E ANALISE TEXTUAL DE TRANSITIVIDADE"
  Reset-DisposableDb
  Copy-And-RunFile $sql026Path 'iso_026.sql' | Out-Null
  Copy-And-RunFile $migrPath 'iso_migr.sql' | Out-Null

  $isoCheck = Write-And-RunSql @'
select
  (to_regprocedure('public.add_church_liturgy_leader(uuid,uuid,uuid)') is not null) as has_030_add_liturgy,
  (to_regprocedure('public.list_church_liturgy_leaders(uuid)') is not null) as has_030_list_liturgy,
  (to_regprocedure('public.update_church_member_admin(uuid,uuid,uuid,text,text,text)') is not null) as has_031_update_member;
'@ 'iso_check_presence.sql'
  Log "--- Confirmacao de isolamento das migracoes ---`n$($isoCheck.Output)"

  $beforeUniv = Write-And-RunSql @'
create table public._audit_univ_before as
select
  p.oid,
  n.nspname as schema_name,
  p.proname as fn_name,
  oidvectortypes(p.proargtypes) as arg_types,
  n.nspname || '.' || p.proname || '(' || oidvectortypes(p.proargtypes) || ')' as sig,
  p.provolatile,
  has_function_privilege('authenticated', p.oid, 'EXECUTE') as auth_before,
  has_function_privilege('anon', p.oid, 'EXECUTE') as anon_before
from pg_proc p
join pg_namespace n on n.oid = p.pronamespace
where n.nspname in ('public', 'app_private')
  and p.prosecdef = true;
select count(*) as total_secdef_unfiltered from public._audit_univ_before;
'@ 'iso_univ_before.sql'
  Log ($beforeUniv.Output)

  $extra030Seed = if ($is154) {
    "perform * from public.add_church_liturgy_leader(v_church_id, '00000000-0000-4000-8500-000000000099'::uuid, v_admin_mid);"
  } else { "-- Sem 030 nesta configuracao" }

  $seedSql = @"
begin;
do `$`$
declare
  v_now timestamptz := clock_timestamp();
  v_admin_uid uuid := '00000000-0000-4000-8500-000000000011';
  v_req_uid   uuid := '00000000-0000-4000-8500-000000000012';
  v_inv_uid   uuid := '00000000-0000-4000-8500-000000000013';
  v_church_id uuid; v_admin_mid uuid; v_m2_id uuid; v_m3_id uuid; v_m4_id uuid;
  v_team_id uuid; v_role_id uuid; v_et_id uuid; v_tpl_id uuid; v_event_id uuid; v_item_id uuid;
  v_tok_open text; v_tok_req text; v_m4_ver text;
  v_cmd_create_church uuid := '00000000-0000-4000-8500-000000000101';
  v_cmd_create_member uuid := '00000000-0000-4000-8500-000000000102';
  v_cmd_issue_inv     uuid := '00000000-0000-4000-8500-000000000103';
  v_cmd_deact_member  uuid := '00000000-0000-4000-8500-000000000104';
begin
  insert into auth.users (instance_id, id, aud, role, email, encrypted_password, email_confirmed_at, raw_app_meta_data, raw_user_meta_data, created_at, updated_at) values
    ('00000000-0000-0000-0000-000000000000', v_admin_uid, 'authenticated', 'authenticated', 'iso.admin@exemplo.com', 'hash', v_now, '{"provider":"email","providers":["email"]}'::jsonb, '{}'::jsonb, v_now, v_now),
    ('00000000-0000-0000-0000-000000000000', v_req_uid,   'authenticated', 'authenticated', 'iso.req@exemplo.com',   'hash', v_now, '{"provider":"email","providers":["email"]}'::jsonb, '{}'::jsonb, v_now, v_now),
    ('00000000-0000-0000-0000-000000000000', v_inv_uid,   'authenticated', 'authenticated', 'iso.inv@exemplo.com',   'hash', v_now, '{"provider":"email","providers":["email"]}'::jsonb, '{}'::jsonb, v_now, v_now);

  perform set_config('request.jwt.claim.sub', v_admin_uid::text, true);
  perform set_config('request.jwt.claim.role', 'authenticated', true);
  execute 'set local role authenticated';

  select c.church_id, c.member_id into v_church_id, v_admin_mid
  from public.create_my_church(p_command_id => v_cmd_create_church, p_name => 'Igreja Auditoria Isolada', p_creator_name => 'Admin Isolado', p_timezone => 'America/Sao_Paulo', p_address => null, p_google_maps_url => null, p_default_duration_policy => 'warn') c;

  select m.member_id into v_m2_id from public.create_church_member(p_church_id => v_church_id, p_command_id => v_cmd_create_member, p_display_name => 'Membro Convidado Aberto') m;
  select m.member_id into v_m3_id from public.create_church_member(p_church_id => v_church_id, p_command_id => '00000000-0000-4000-8500-000000000105'::uuid, p_display_name => 'Membro Solicitante') m;
  select m.member_id into v_m4_id from public.create_church_member(p_church_id => v_church_id, p_command_id => '00000000-0000-4000-8500-000000000106'::uuid, p_display_name => 'Membro Para Inativar') m;

  select i.raw_token into v_tok_open from public.issue_church_invitation(p_command_id => v_cmd_issue_inv, p_church_id => v_church_id, p_member_id => v_m2_id, p_recipient_email => 'iso.inv@exemplo.com') i;
  select i.raw_token into v_tok_req  from public.issue_church_invitation(p_command_id => '00000000-0000-4000-8500-000000000107'::uuid, p_church_id => v_church_id, p_member_id => v_m3_id, p_recipient_email => 'iso.req@exemplo.com') i;

  execute 'reset role';
  select to_char(updated_at at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US"Z"') into v_m4_ver from app_private.members where id = v_m4_id;
  perform set_config('request.jwt.claim.sub', v_admin_uid::text, true);
  perform set_config('request.jwt.claim.role', 'authenticated', true);
  execute 'set local role authenticated';
  perform * from public.deactivate_church_member(v_church_id, v_cmd_deact_member, v_m4_id, v_m4_ver);

  select t.result_entity_id into v_team_id from public.create_church_team(p_church_id => v_church_id, p_command_id => '00000000-0000-4000-8500-000000000108'::uuid, p_name => 'Louvor Audit', p_leader_member_id => v_admin_mid) t;
  select r.result_entity_id into v_role_id from public.create_team_role(p_church_id => v_church_id, p_command_id => '00000000-0000-4000-8500-000000000109'::uuid, p_team_id => v_team_id, p_name => 'Vocalista', p_description => null) r;
  perform * from public.grant_member_qualification(p_church_id => v_church_id, p_command_id => '00000000-0000-4000-8500-000000000110'::uuid, p_member_id => v_admin_mid, p_team_id => v_team_id, p_team_role_id => v_role_id);

  perform public.create_event_type(p_command_id => '00000000-0000-4000-8500-000000000111'::uuid, p_church_id => v_church_id, p_name => 'Culto Audit', p_description => null);
  perform public.create_standard_activity(p_command_id => '00000000-0000-4000-8500-000000000112'::uuid, p_church_id => v_church_id, p_name => 'Abertura Audit', p_default_duration_minutes => 10, p_category => 'Louvor', p_description => null);
  execute 'reset role';
  select id into v_et_id from app_private.event_types where church_id = v_church_id limit 1;
  perform set_config('request.jwt.claim.sub', v_admin_uid::text, true);
  perform set_config('request.jwt.claim.role', 'authenticated', true);
  execute 'set local role authenticated';
  perform public.create_service_template(p_command_id => '00000000-0000-4000-8500-000000000113'::uuid, p_church_id => v_church_id, p_event_type_id => v_et_id, p_name => 'Modelo Audit', p_description => null, p_activities => '[{"title":"Abertura","category":"Louvor","plannedDurationMinutes":15,"displayOrder":1}]'::jsonb, p_parallel_services => '[]'::jsonb);
  execute 'reset role';
  select id into v_tpl_id from app_private.service_templates where church_id = v_church_id limit 1;
  perform set_config('request.jwt.claim.sub', v_admin_uid::text, true);
  perform set_config('request.jwt.claim.role', 'authenticated', true);
  execute 'set local role authenticated';

  $extra030Seed

  select e.result_entity_id into v_event_id from public.create_church_event_edition(p_church_id => v_church_id, p_command_id => '00000000-0000-4000-8500-000000000114'::uuid, p_title => 'Culto Audit 1', p_event_type => 'Culto Audit', p_planned_start_at => '2026-12-27T19:00:00-03:00'::timestamptz, p_planned_end_at => '2026-12-27T21:00:00-03:00'::timestamptz, p_liturgy_leader_member_id => v_admin_mid, p_duration_policy => 'warn') e;
  select ei.result_entity_id into v_item_id from public.create_event_item(p_church_id => v_church_id, p_command_id => '00000000-0000-4000-8500-000000000115'::uuid, p_event_id => v_event_id, p_title => 'Louvor Item', p_item_nature => 'liturgical', p_sequence_order => 1, p_planned_duration_seconds => 600, p_designated_team_id => v_team_id, p_nominal_leader_member_id => v_admin_mid, p_prep_required_minutes => 0) ei;
  perform * from public.assign_event_participant(p_church_id => v_church_id, p_command_id => '00000000-0000-4000-8500-000000000116'::uuid, p_event_id => v_event_id, p_team_id => v_team_id, p_member_id => v_admin_mid, p_item_id => v_item_id, p_team_role_id => v_role_id, p_notes => null);

  execute 'reset role';
  perform set_config('request.jwt.claim.sub', v_req_uid::text, true);
  perform set_config('request.jwt.claim.role', 'authenticated', true);
  execute 'set local role authenticated';
  perform * from public.redeem_invitation_propose_name('00000000-0000-4000-8500-000000000117'::uuid, v_tok_req, 'Nome Proposto Audit');
  execute 'reset role';

  create table public._audit_ids (
    church_id uuid, admin_uid uuid, req_uid uuid, inv_uid uuid,
    admin_mid uuid, team_id uuid, tpl_id uuid, event_id uuid,
    cmd_create_church uuid, cmd_create_member uuid, cmd_issue_inv uuid, cmd_deact_member uuid,
    tok_open text
  );
  insert into public._audit_ids values (
    v_church_id, v_admin_uid, v_req_uid, v_inv_uid,
    v_admin_mid, v_team_id, v_tpl_id, v_event_id,
    v_cmd_create_church, v_cmd_create_member, v_cmd_issue_inv, v_cmd_deact_member,
    v_tok_open
  );
  perform pg_stat_force_next_flush();
end;
`$`$;
commit;
"@
  $rSeed = Write-And-RunSql $seedSql 'iso_seed.sql'
  Log "SEED_CODE=$($rSeed.Code)"
  if ($rSeed.Code -ne 0) { Log $rSeed.Output; throw "Seed falhou" }

  # PONTO 1 (ANTES DA JANELA): Controle positivo como dono da base descartavel
  $posBefore = Invoke-PositiveControl 'ANTES_DA_JANELA' 'POS_CTRL_BEFORE'

  # Ativa suspensao propria do PR
  $rSus = Copy-And-RunFile $suspendPath 'iso_sus.sql'
  Log "SUSPEND_CODE=$($rSus.Code)"
  ($rSus.Output -split "`n" | Where-Object { $_ -match 'COMMIT_READY' }) | ForEach-Object { Log $_ }
  if ($rSus.Code -ne 0) { throw "Suspend falhou" }

  # C1 + C2: Universo sem filtro; C3: Analise Textual Explicita contra o catalogo inteiro (public, app_private, auth, pg_catalog)
  $univSql = @'
\echo --- C1. UNIVERSO COMPLETO SECURITY DEFINER SEM FILTRO (ANTES E DEPOIS DA SUSPENSAO) ---
select
  b.sig,
  b.provolatile as vol_indicio,
  b.auth_before,
  has_function_privilege('authenticated', b.oid, 'EXECUTE') as auth_after,
  b.anon_before,
  has_function_privilege('anon', b.oid, 'EXECUTE') as anon_after,
  case
    when b.auth_before and not has_function_privilege('authenticated', b.oid, 'EXECUTE') then 'escritora (coberta pelo inventario)'
    when has_function_privilege('authenticated', b.oid, 'EXECUTE') or has_function_privilege('anon', b.oid, 'EXECUTE') then 'chamavel e nao escritora'
    else 'nao chamavel'
  end as classificacao
from public._audit_univ_before b
order by classificacao, b.sig;

\echo '--- C2. RESUMO POR CLASSIFICACAO ---'
select
  case
    when b.auth_before and not has_function_privilege('authenticated', b.oid, 'EXECUTE') then 'escritora (coberta pelo inventario)'
    when has_function_privilege('authenticated', b.oid, 'EXECUTE') or has_function_privilege('anon', b.oid, 'EXECUTE') then 'chamavel e nao escritora'
    else 'nao chamavel'
  end as classificacao,
  count(*) as total
from public._audit_univ_before b
group by 1
order by 1;
'@
  $rUniv = Write-And-RunSql $univSql 'iso_univ.sql'
  Log $rUniv.Output
  if ($rUniv.Code -ne 0) {
    throw "Secao C1/C2 (universo) falhou com exit=$($rUniv.Code)"
  }

  Log "--- C3. TRANSITIVIDADE POR ANALISE TEXTUAL EXPLICITA CONTRA CATALOGO INTEIRO (public, app_private, auth, pg_catalog) ---"
  Log "METODO: Analise textual (NAO prova de catalogo). Regex: ([a-z_][a-z0-9_]*\.)?([a-z_][a-z0-9_]*)\s*\( sobre prosrc sem comentarios/literais, resolvido recursivamente contra pg_proc em (public, app_private, auth, pg_catalog) + verificacao de EXECUTE dinamico e format()+EXECUTE. pg_depend listado apenas como informacao complementar (NAO suficiente para PL/pgSQL)."
  $transSql = @'
with recursive
catalog_procs as (
  select
    p.oid,
    n.nspname as schema_name,
    p.proname as proc_name,
    n.nspname || '.' || p.proname as qname,
    p.prosecdef,
    p.provolatile,
    p.prosrc,
    -- Remove comentarios (-- e /* */) e literais de string ('...') antes de extrair identificadores seguidos de '('
    regexp_replace(
      regexp_replace(
        regexp_replace(coalesce(p.prosrc, ''), '/\*[\s\S]*?\*/', ' ', 'g'),
        '--[^\n]*', ' ', 'g'
      ),
      '''([^'']|'''')*''', '''''', 'g'
    ) as clean_src
  from pg_proc p
  join pg_namespace n on n.oid = p.pronamespace
  where n.nspname in ('public', 'app_private', 'auth', 'pg_catalog')
),
sql_syntax_words(w) as (
  values
    ('select'),('exists'),('in'),('not'),('and'),('or'),('where'),('when'),('then'),('else'),('case'),
    ('from'),('join'),('left'),('right'),('inner'),('outer'),('cross'),('on'),('values'),('return'),('returns'),
    ('table'),('as'),('if'),('elsif'),('while'),('for'),('using'),('filter'),('over'),('order'),('group'),
    ('having'),('distinct'),('any'),('all'),('some'),('cast'),('extract'),('trim'),('coalesce'),('nullif'),
    ('greatest'),('least'),('array'),('row'),('set'),('into'),('raise'),('perform'),('union'),('except'),
    ('intersect'),('limit'),('offset'),('between'),('like'),('ilike'),('similar'),('is'),('null'),('true'),
    ('false'),('lateral'),('with'),('recursive'),('begin'),('end'),('declare'),('loop'),('exit'),('continue'),
    ('varchar'),('numeric'),('decimal'),('timestamp'),('timestamptz'),('char'),('character'),('interval'),
    ('boolean'),('bool'),('integer'),('int'),('int4'),('int8'),('bigint'),('smallint'),('text'),('uuid'),
    ('jsonb'),('json'),('bytea'),('date'),('time'),('real'),('float'),('double'),('regclass'),('regprocedure'),
    ('zone'),('at'),('by'),('asc'),('desc'),('nulls'),('first'),('last'),('only'),('default'),('check'),('primary'),
    ('foreign'),('references'),('unique'),('constraint'),('key'),('index'),('trigger'),('function'),('procedure'),
    ('schema'),('grant'),('revoke'),('create'),('replace'),('alter'),('drop'),('insert'),('update'),('delete')
),
roots as (
  select b.oid, b.fn_name, b.arg_types, b.sig
  from public._audit_univ_before b
  where has_function_privilege('authenticated', b.oid, 'EXECUTE')
     or has_function_privilege('anon', b.oid, 'EXECUTE')
),
-- Extrai TODOS os identificadores seguidos de '(' (com ou sem schema) de qualquer funcao do catalogo (raizes e filhos)
extracted_raw as (
  select
    cp.oid as caller_oid,
    cp.qname as caller_qname,
    lower(coalesce(m[1], '')) as raw_schema_dot,
    lower(m[2]) as raw_name,
    lower(coalesce(m[1], '') || m[2]) as raw_token
  from catalog_procs cp
  cross join lateral regexp_matches(cp.clean_src, '([a-z_][a-z0-9_]*\.)?([a-z_][a-z0-9_]*)\s*\(', 'gi') as m
  where cp.schema_name in ('public', 'app_private', 'auth')
),
-- Classifica cada candidato contra o catalogo inteiro (public, app_private, auth, pg_catalog)
resolved_edges as (
  select distinct
    e.caller_oid,
    e.caller_qname,
    e.raw_token,
    case
      when e.raw_schema_dot = '' and exists (select 1 from sql_syntax_words s where s.w = e.raw_name) then 'SQL_SYNTAX'
      when e.raw_schema_dot <> '' then
        coalesce((
          select min(t.schema_name) from catalog_procs t
          where t.schema_name = rtrim(e.raw_schema_dot, '.') and t.proc_name = e.raw_name
        ), 'UNRESOLVED')
      else
        coalesce((
          select t.schema_name from catalog_procs t
          where t.proc_name = e.raw_name
          order by case t.schema_name when 'app_private' then 1 when 'public' then 2 when 'auth' then 3 when 'pg_catalog' then 4 end
          limit 1
        ), 'UNRESOLVED')
    end as resolved_schema,
    e.raw_name as resolved_name
  from extracted_raw e
),
-- Recursao: segue cada funcao resolvida em public, app_private ou auth ate as folhas
walk as (
  select
    r.oid as root_oid,
    r.fn_name as root_name,
    r.arg_types as root_args,
    re.caller_qname,
    re.raw_token,
    re.resolved_schema,
    re.resolved_name,
    0 as depth,
    array[r.oid] as visited
  from roots r
  join resolved_edges re on re.caller_oid = r.oid
  where re.resolved_schema <> 'SQL_SYNTAX'

  union all

  select
    w.root_oid,
    w.root_name,
    w.root_args,
    re.caller_qname,
    re.raw_token,
    re.resolved_schema,
    re.resolved_name,
    w.depth + 1,
    w.visited || child.oid
  from walk w
  join catalog_procs child
    on child.schema_name = w.resolved_schema
   and child.proc_name = w.resolved_name
   and child.schema_name in ('public', 'app_private', 'auth')
   and not (child.oid = any(w.visited))
  join resolved_edges re on re.caller_oid = child.oid
  where re.resolved_schema <> 'SQL_SYNTAX'
    and w.depth < 6
),
pg_depend_info as (
  select
    r.oid as root_oid,
    coalesce(string_agg(distinct (dn.nspname || '.' || dp.proname), ', ' order by (dn.nspname || '.' || dp.proname)), '(nenhuma em pg_depend — complementar, NAO suficiente)') as dep_info
  from roots r
  left join pg_depend d on d.objid = r.oid and d.refclassid = 'pg_proc'::regclass
  left join pg_proc dp on dp.oid = d.refobjid
  left join pg_namespace dn on dn.oid = dp.pronamespace
  group by r.oid
),
dynamic_and_dml_check as (
  -- Verifica no proprio corpo da raiz e em TODOS os nos alcancados em public/app_private/auth se ha DML ou EXECUTE dinamico ou format()+EXECUTE
  select
    r.oid as root_oid,
    bool_or(
      (cp.clean_src ~* '\m(insert\s+into|update\s+(only\s+)?|delete\s+from|truncate|execute)\M')
      or (cp.clean_src ~* '\mformat\s*\(' and cp.clean_src ~* '\mexecute\M')
    ) as any_dml_or_dyn_exec
  from roots r
  left join walk w on w.root_oid = r.oid and w.resolved_schema in ('public', 'app_private', 'auth')
  join catalog_procs cp
    on cp.oid = r.oid
    or (cp.schema_name = w.resolved_schema and cp.proc_name = w.resolved_name)
  group by r.oid
),
summary as (
  select
    r.fn_name,
    r.arg_types,
    -- Lista candidata COMPLETA (todas as capturas da regex na raiz, resolvidas, SQL_SYNTAX ou UNRESOLVED)
    coalesce((
      select string_agg(distinct (re.raw_token || '=>' || re.resolved_schema), ', ' order by (re.raw_token || '=>' || re.resolved_schema))
      from resolved_edges re
      where re.caller_oid = r.oid
    ), '(nenhuma)') as lista_candidata_completa,
    pdi.dep_info as pg_depend_complementar,
    -- Chamadas indiretas (depth > 0)
    coalesce((
      select string_agg(distinct (w.caller_qname || ' -> ' || w.resolved_schema || '.' || w.resolved_name), ' ; ' order by (w.caller_qname || ' -> ' || w.resolved_schema || '.' || w.resolved_name))
      from walk w
      where w.root_oid = r.oid and w.depth > 0
    ), '(sem indiretas alem das folhas diretas)') as chamadas_indiretas,
    -- Lista explicita de folhas pg_catalog
    coalesce((
      select string_agg(distinct ('pg_catalog.' || w.resolved_name), ', ' order by ('pg_catalog.' || w.resolved_name))
      from walk w
      where w.root_oid = r.oid and w.resolved_schema = 'pg_catalog'
    ), '(nenhuma)') as folhas_pg_catalog,
    -- Folhas de dominio/auth/nao-resolvidas
    coalesce((
      select string_agg(distinct
        case
          when w.resolved_schema = 'auth' and w.resolved_name = 'uid' then 'auth.uid() [leitura JWT]'
          when w.resolved_schema = 'app_private' then (
            select format('app_private.%s [prosecdef=%s, provolatile=%s, has_dml_or_dyn=%s]',
              cp.proc_name, cp.prosecdef, cp.provolatile,
              (cp.clean_src ~* '\m(insert\s+into|update\s+(only\s+)?|delete\s+from|truncate|execute)\M'))
            from catalog_procs cp where cp.schema_name = 'app_private' and cp.proc_name = w.resolved_name limit 1
          )
          when w.resolved_schema = 'UNRESOLVED' then format('UNRESOLVED(%s)', w.raw_token)
          else format('%s.%s [OUTRA]', w.resolved_schema, w.resolved_name)
        end,
        ' ; '
      )
      from walk w
      where w.root_oid = r.oid and w.resolved_schema <> 'pg_catalog'
    ), '(apenas pg_catalog)') as folhas_nao_sistema,
    ddc.any_dml_or_dyn_exec,
    exists (
      select 1 from walk w
      where w.root_oid = r.oid
        and w.resolved_schema not in ('pg_catalog', 'app_private')
        and not (w.resolved_schema = 'auth' and w.resolved_name = 'uid')
    ) as has_unresolved_or_other
  from roots r
  join pg_depend_info pdi on pdi.root_oid = r.oid
  join dynamic_and_dml_check ddc on ddc.root_oid = r.oid
)
select
  fn_name,
  arg_types as assinatura,
  lista_candidata_completa,
  pg_depend_complementar,
  chamadas_indiretas,
  folhas_pg_catalog,
  folhas_nao_sistema,
  case
    when any_dml_or_dyn_exec then 'FALHA (DML ou EXECUTE dinamico detectado)'
    when has_unresolved_or_other then 'FALHA (identificador nao resolvido ou fora da lista permitida)'
    else 'APROVADA (analise textual: 0 DML, 0 EXECUTE dinamico, 0 nao-resolvidos)'
  end as resultado
from summary
order by fn_name;
'@
  $rTrans = Write-And-RunSql $transSql 'iso_trans.sql'
  Log $rTrans.Output
  if ($rTrans.Code -ne 0) {
    throw "Secao C3 (transitividade textual) falhou com exit=$($rTrans.Code)"
  }

  # Check if ANY function failed transitivity check
  if ($rTrans.Output -match 'FALHA \(') {
    throw "TRANSITIVIDADE TEXTUAL REPORTOU FALHA — PARANDO SEM CORRIGIR!"
  }

  # ---------------------------------------------------------------------------
  # D. PONTO 1 + PONTO 2: Prova de escrita por estatisticas + MD5 para TODAS as chamaveis
  # ---------------------------------------------------------------------------
  Log "`n[SECAO D] PROVA DE ESCRITA POR ESTATISTICAS (pg_stat_user_tables + CHECKSUM MD5) COM CONTROLE POSITIVO"
  Log "Latencia de flush comprovada no controle positivo ANTES da janela: $($posBefore.FlushMs)ms (timeout=${FlushTimeoutMs}ms)."

  $fnCalls = @(
    @{ Name = 'check_church_creation_eligibility'; RoleSub = 'admin_uid'; Query = 'select count(*) from public.check_church_creation_eligibility()' },
    @{ Name = 'get_create_church_receipt';         RoleSub = 'admin_uid'; Query = 'select count(*) from public.get_create_church_receipt(v_ids.cmd_create_church)' },
    @{ Name = 'get_create_member_receipt';         RoleSub = 'admin_uid'; Query = 'select count(*) from public.get_create_member_receipt(v_ids.church_id, v_ids.cmd_create_member)' },
    @{ Name = 'get_event_program';                 RoleSub = 'admin_uid'; Query = 'select count(*) from public.get_event_program(v_ids.church_id, v_ids.event_id)' },
    @{ Name = 'get_invitation_command_receipt';    RoleSub = 'admin_uid'; Query = 'select count(*) from public.get_invitation_command_receipt(v_ids.cmd_issue_inv)' },
    @{ Name = 'get_invitation_details';            RoleSub = 'inv_uid';   Query = 'select count(*) from public.get_invitation_details(v_ids.tok_open)' },
    @{ Name = 'get_member_lifecycle_receipt';      RoleSub = 'admin_uid'; Query = 'select count(*) from public.get_member_lifecycle_receipt(v_ids.cmd_deact_member)' },
    @{ Name = 'get_my_access_request';             RoleSub = 'req_uid';   Query = 'select count(*) from public.get_my_access_request(v_ids.church_id)' },
    @{ Name = 'get_my_church_access';              RoleSub = 'admin_uid'; Query = 'select count(*) from public.get_my_church_access()' },
    @{ Name = 'get_service_template';              RoleSub = 'admin_uid'; Query = 'select count(*) from (select public.get_service_template(v_ids.tpl_id) as r) s where r is not null' },
    @{ Name = 'instantiate_service_template';      RoleSub = 'admin_uid'; Query = 'select count(*) from (select public.instantiate_service_template(gen_random_uuid(), v_ids.church_id, v_ids.tpl_id) as r) s where (r->>''success'')::boolean = true' },
    @{ Name = 'list_church_access_requests';       RoleSub = 'admin_uid'; Query = 'select count(*) from public.list_church_access_requests(v_ids.church_id, ''pending'', 20, 0)' },
    @{ Name = 'list_church_events';                RoleSub = 'admin_uid'; Query = 'select count(*) from public.list_church_events(v_ids.church_id, null, 20, 0)' },
    @{ Name = 'list_church_invitations';           RoleSub = 'admin_uid'; Query = 'select count(*) from public.list_church_invitations(v_ids.church_id, null, 20, 0)' }
  )
  if ($is154) {
    $fnCalls += @{ Name = 'list_church_liturgy_leaders'; RoleSub = 'admin_uid'; Query = 'select count(*) from public.list_church_liturgy_leaders(v_ids.church_id)' }
  }
  $fnCalls += @(
    @{ Name = 'list_church_members';               RoleSub = 'admin_uid'; Query = 'select count(*) from public.list_church_members(v_ids.church_id, 20, 0)' },
    @{ Name = 'list_church_members_admin';         RoleSub = 'admin_uid'; Query = 'select count(*) from public.list_church_members_admin(v_ids.church_id, ''active'', 20, 0)' },
    @{ Name = 'list_church_members_for_team';      RoleSub = 'admin_uid'; Query = 'select count(*) from public.list_church_members_for_team(v_ids.church_id)' },
    @{ Name = 'list_church_team_roles';            RoleSub = 'admin_uid'; Query = 'select count(*) from public.list_church_team_roles(v_ids.church_id, v_ids.team_id)' },
    @{ Name = 'list_church_teams';                 RoleSub = 'admin_uid'; Query = 'select count(*) from public.list_church_teams(v_ids.church_id)' },
    @{ Name = 'list_event_assignments';            RoleSub = 'admin_uid'; Query = 'select count(*) from public.list_event_assignments(v_ids.church_id, v_ids.event_id)' },
    @{ Name = 'list_event_types';                  RoleSub = 'admin_uid'; Query = 'select count(*) from public.list_event_types(v_ids.church_id, false)' },
    @{ Name = 'list_member_qualifications';        RoleSub = 'admin_uid'; Query = 'select count(*) from public.list_member_qualifications(v_ids.church_id, v_ids.admin_mid)' },
    @{ Name = 'list_service_templates';            RoleSub = 'admin_uid'; Query = 'select count(*) from public.list_service_templates(v_ids.church_id, false, null)' },
    @{ Name = 'list_standard_activities';          RoleSub = 'admin_uid'; Query = 'select count(*) from public.list_standard_activities(v_ids.church_id, false)' },
    @{ Name = 'list_team_members';                 RoleSub = 'admin_uid'; Query = 'select count(*) from public.list_team_members(v_ids.church_id, v_ids.team_id)' }
  )

  $overallBefore = Read-StatsAndChecksums
  if ($overallBefore.Count -lt 23) { throw "FALHA: Read-StatsAndChecksums retornou apenas $($overallBefore.Count) tabelas!" }
  Log "Total de funcoes chamaveis testadas nesta configuracao: $($fnCalls.Count) | Tabelas monitoradas: $($overallBefore.Count)"

  $anyMutation = $false
  foreach ($fc in $fnCalls) {
    $snapB = Read-StatsAndChecksums
    $subField = $fc.RoleSub
    $q = $fc.Query
    $callSql = @"
begin;
do `$`$
declare
  v_ids record; v_sub uuid; v_rows bigint := 0; v_eff_role text; v_sqlstate text := '00000'; v_msg text := 'OK';
begin
  select * into v_ids from public._audit_ids limit 1;
  v_sub := v_ids.$subField;
  perform set_config('request.jwt.claim.sub', v_sub::text, true);
  perform set_config('request.jwt.claim.role', 'authenticated', true);
  execute 'set local role authenticated';
  v_eff_role := current_user;
  begin
    $q into v_rows;
  exception when others then
    v_sqlstate := sqlstate;
    v_msg := sqlerrm;
  end;
  execute 'reset role';
  perform pg_stat_force_next_flush();
  raise notice 'CALLRES|%|%|%|%|%', '$($fc.Name)', v_eff_role, v_sqlstate, v_rows, v_msg;
end;
`$`$;
commit;
"@
    $rCall = Write-And-RunSql $callSql 'iso_call_one.sql'
    $snapA = Read-StatsAndChecksums

    $dIns = 0L; $dUpd = 0L; $dDel = 0L; $md5Diffs = 0; $diffTables = @()
    foreach ($tbl in $snapB.Keys) {
      $di = $snapA[$tbl].Ins - $snapB[$tbl].Ins
      $du = $snapA[$tbl].Upd - $snapB[$tbl].Upd
      $dd = $snapA[$tbl].Del - $snapB[$tbl].Del
      $md = ($snapA[$tbl].Md5 -ne $snapB[$tbl].Md5)
      if ($di -ne 0 -or $du -ne 0 -or $dd -ne 0 -or $md) {
        $dIns += $di; $dUpd += $du; $dDel += $dd
        if ($md) { $md5Diffs++ }
        $diffTables += "$tbl(+$di/u$du/-$dd/md5diff=$md)"
      }
    }
    $callLine = ($rCall.Output -split "`n" | Where-Object { $_ -match 'CALLRES\|' } | Select-Object -First 1)
    $parts = if ($callLine -match 'CALLRES\|([^|]+)\|([^|]+)\|([^|]+)\|([^|]+)\|(.*)') { @($Matches[1], $Matches[2], $Matches[3], $Matches[4], $Matches[5]) } else { @($fc.Name, '?', 'ERR', '0', $rCall.Output.Trim()) }
    $status = if ($parts[2] -eq '00000' -and $dIns -eq 0 -and $dUpd -eq 0 -and $dDel -eq 0 -and $md5Diffs -eq 0) { 'PASS_ZERO_WRITE' } else { 'ALERT' }
    Log ("FN_STAT | {0,-35} | role={1} | sqlstate={2} | rows={3} | d_ins={4} d_upd={5} d_del={6} md5_diff={7} | {8}" -f $parts[0], $parts[1], $parts[2], $parts[3], $dIns, $dUpd, $dDel, $md5Diffs, $status)
    if ($dIns -ne 0 -or $dUpd -ne 0 -or $dDel -ne 0 -or $md5Diffs -ne 0) {
      Log "  MUTACAO DETECTADA EM $($fc.Name): $($diffTables -join ', ')"
      $anyMutation = $true
      break
    }
  }

  $overallAfter = Read-StatsAndChecksums
  Log "`n--- D2. SNAPSHOT GLOBAL ANTES x DEPOIS DE TODAS AS CHAMADAS (pg_stat_user_tables + CHECKSUM MD5) ---"
  foreach ($tbl in ($overallBefore.Keys | Sort-Object)) {
    $b = $overallBefore[$tbl]; $a = $overallAfter[$tbl]
    $di = $a.Ins - $b.Ins; $du = $a.Upd - $b.Upd; $dd = $a.Del - $b.Del; $sameMd5 = ($b.Md5 -eq $a.Md5)
    Log ("TBL_SNAP | {0,-48} | ins:{1}->{2}(d={3}) upd:{4}->{5}(d={6}) del:{7}->{8}(d={9}) | md5={10} match={11}" -f $tbl, $b.Ins, $a.Ins, $di, $b.Upd, $a.Upd, $du, $b.Del, $a.Del, $dd, $a.Md5, $sameMd5)
  }
  if ($anyMutation) { throw "Mutacao inesperada detectada na Secao D!" }

  # ---------------------------------------------------------------------------
  # E. Prova de escrita direta com USAGE temporario isolado + public tables
  # ---------------------------------------------------------------------------
  Log "`n[SECAO E] PROVA DE ESCRITA DIRETA COM USAGE TEMPORARIO ISOLADO E CONSULTA PUBLIC"
  $eBefore = Write-And-RunSql @'
select
  has_schema_privilege('authenticated', 'app_private', 'USAGE') as auth_usage_app_private_before,
  has_schema_privilege('authenticated', 'public', 'USAGE') as auth_usage_public_before,
  has_schema_privilege('anon', 'app_private', 'USAGE') as anon_usage_app_private_before,
  has_schema_privilege('anon', 'public', 'USAGE') as anon_usage_public_before;
'@ 'iso_e_before.sql'
  Log "--- E1. USAGE no baseline ---`n$($eBefore.Output)"

  $eGrant = Write-And-RunSql "grant usage on schema app_private to authenticated; select has_schema_privilege('authenticated', 'app_private', 'USAGE') as temp_usage_granted;" 'iso_e_grant.sql'
  Log "--- E2. USAGE temporario concedido ---`n$($eGrant.Output)"

  $thirdTableBlock = if ($is154) {
    @'
  begin insert into app_private.church_liturgy_leaders (id, church_id, member_id, status, added_by_user_id) values (gen_random_uuid(), gen_random_uuid(), gen_random_uuid(), 'active', gen_random_uuid()); v_s := 'OK'; v_m := ''; exception when others then v_s := sqlstate; v_m := sqlerrm; end;
  raise notice 'E3_DIRECT role=% table=app_private.church_liturgy_leaders op=INSERT sqlstate=% msg=%', v_role, v_s, v_m;
  begin update app_private.church_liturgy_leaders set status = 'inactive' where id = '00000000-0000-0000-0000-000000000000'; v_s := 'OK'; v_m := ''; exception when others then v_s := sqlstate; v_m := sqlerrm; end;
  raise notice 'E3_DIRECT role=% table=app_private.church_liturgy_leaders op=UPDATE sqlstate=% msg=%', v_role, v_s, v_m;
  begin delete from app_private.church_liturgy_leaders where id = '00000000-0000-0000-0000-000000000000'; v_s := 'OK'; v_m := ''; exception when others then v_s := sqlstate; v_m := sqlerrm; end;
  raise notice 'E3_DIRECT role=% table=app_private.church_liturgy_leaders op=DELETE sqlstate=% msg=%', v_role, v_s, v_m;
'@
  } else {
    @'
  begin insert into app_private.access_invitations (id, church_id, member_id, recipient_email, token_digest, expires_at, issued_by_user_id) values (gen_random_uuid(), gen_random_uuid(), gen_random_uuid(), 'x@exemplo.com', decode('00','hex'), now() + interval '1 day', gen_random_uuid()); v_s := 'OK'; v_m := ''; exception when others then v_s := sqlstate; v_m := sqlerrm; end;
  raise notice 'E3_DIRECT role=% table=app_private.access_invitations op=INSERT sqlstate=% msg=%', v_role, v_s, v_m;
  begin update app_private.access_invitations set recipient_email = 'x@exemplo.com' where id = '00000000-0000-0000-0000-000000000000'; v_s := 'OK'; v_m := ''; exception when others then v_s := sqlstate; v_m := sqlerrm; end;
  raise notice 'E3_DIRECT role=% table=app_private.access_invitations op=UPDATE sqlstate=% msg=%', v_role, v_s, v_m;
  begin delete from app_private.access_invitations where id = '00000000-0000-0000-0000-000000000000'; v_s := 'OK'; v_m := ''; exception when others then v_s := sqlstate; v_m := sqlerrm; end;
  raise notice 'E3_DIRECT role=% table=app_private.access_invitations op=DELETE sqlstate=% msg=%', v_role, v_s, v_m;
'@
  }

  $eDirectSql = @"
do `$`$
declare v_role text; v_s text; v_m text;
begin
  execute 'set local role authenticated';
  v_role := current_user;

  begin insert into app_private.members (id, church_id, display_name, status) values (gen_random_uuid(), gen_random_uuid(), 'X', 'active'); v_s := 'OK'; v_m := ''; exception when others then v_s := sqlstate; v_m := sqlerrm; end;
  raise notice 'E3_DIRECT role=% table=app_private.members op=INSERT sqlstate=% msg=%', v_role, v_s, v_m;
  begin update app_private.members set display_name = 'X' where id = '00000000-0000-0000-0000-000000000000'; v_s := 'OK'; v_m := ''; exception when others then v_s := sqlstate; v_m := sqlerrm; end;
  raise notice 'E3_DIRECT role=% table=app_private.members op=UPDATE sqlstate=% msg=%', v_role, v_s, v_m;
  begin delete from app_private.members where id = '00000000-0000-0000-0000-000000000000'; v_s := 'OK'; v_m := ''; exception when others then v_s := sqlstate; v_m := sqlerrm; end;
  raise notice 'E3_DIRECT role=% table=app_private.members op=DELETE sqlstate=% msg=%', v_role, v_s, v_m;

  $thirdTableBlock

  begin insert into app_private.events (id, church_id, title, event_type, timezone, status, planned_start_at, planned_end_at) values (gen_random_uuid(), gen_random_uuid(), 'X', 'Culto', 'America/Sao_Paulo', 'scheduled', now(), now() + interval '1 hour'); v_s := 'OK'; v_m := ''; exception when others then v_s := sqlstate; v_m := sqlerrm; end;
  raise notice 'E3_DIRECT role=% table=app_private.events op=INSERT sqlstate=% msg=%', v_role, v_s, v_m;
  begin update app_private.events set title = 'X' where id = '00000000-0000-0000-0000-000000000000'; v_s := 'OK'; v_m := ''; exception when others then v_s := sqlstate; v_m := sqlerrm; end;
  raise notice 'E3_DIRECT role=% table=app_private.events op=UPDATE sqlstate=% msg=%', v_role, v_s, v_m;
  begin delete from app_private.events where id = '00000000-0000-0000-0000-000000000000'; v_s := 'OK'; v_m := ''; exception when others then v_s := sqlstate; v_m := sqlerrm; end;
  raise notice 'E3_DIRECT role=% table=app_private.events op=DELETE sqlstate=% msg=%', v_role, v_s, v_m;

  execute 'reset role';
end;
`$`$;
"@
  $eDirect = Write-And-RunSql $eDirectSql 'iso_e_direct.sql'
  Log "--- E3. 9 tentativas diretas em sessao separada (authenticated + USAGE temporario) ---`n$($eDirect.Output)"

  $ePublic = Write-And-RunSql @'
select
  n.nspname || '.' || c.relname as table_name,
  has_table_privilege('authenticated', c.oid, 'INSERT') as auth_ins,
  has_table_privilege('authenticated', c.oid, 'UPDATE') as auth_upd,
  has_table_privilege('authenticated', c.oid, 'DELETE') as auth_del,
  has_table_privilege('anon', c.oid, 'INSERT') as anon_ins,
  has_table_privilege('anon', c.oid, 'UPDATE') as anon_upd,
  has_table_privilege('anon', c.oid, 'DELETE') as anon_del
from pg_class c
join pg_namespace n on n.oid = c.relnamespace
where n.nspname = 'public' and c.relkind = 'r'
  and c.relname not like '_audit_%'
order by 1;
'@ 'iso_e_public.sql'
  Log "--- E4. Consulta explicita de tabelas em public (pg_class relkind='r' + has_table_privilege) ---`n$($ePublic.Output)"

  $eRevoke = Write-And-RunSql "revoke usage on schema app_private from authenticated; select has_schema_privilege('authenticated', 'app_private', 'USAGE') as auth_usage_app_private_after_revoke, has_schema_privilege('authenticated', 'public', 'USAGE') as auth_usage_public_after_revoke;" 'iso_e_revoke.sql'
  Log "--- E5. Revogacao do USAGE temporario antes do descarte ---`n$($eRevoke.Output)"

  # PONTO 1 (DEPOIS DA JANELA): Controle positivo final confirmando que o instrumento continua ativo
  $posAfter = Invoke-PositiveControl 'DEPOIS_DA_JANELA' 'POS_CTRL_AFTER'

  Write-And-RunSql "drop table if exists public._audit_univ_before, public._audit_ids;" 'iso_drop_tmp.sql' | Out-Null

  Log "`nISOLATED_AUDIT_PR_${TargetPR}_OK"
} finally {
  Drop-DisposableDb
  & docker exec $Container rm -f /tmp/iso_* 2>&1 | Out-Null
  Remove-Item $tmpDir -Recurse -Force -ErrorAction SilentlyContinue
  $dbChk = Invoke-SqlAdmin 'postgres' "SELECT count(*) FROM pg_database WHERE datname LIKE '${Database}%';"
  $baseChk = Invoke-SqlAdmin $BaseDatabase "SELECT (SELECT count(*) FROM auth.users) || '|' || (SELECT count(*) FROM app_private.churches);"
  Log "FINAL_DISPOSABLE_DB_REMAINING=$($dbChk.Output.Trim()) FINAL_BASELINE_INTACT=$($baseChk.Output.Trim())"
  if (-not [string]::IsNullOrWhiteSpace($OutLogPath)) {
    [System.IO.File]::WriteAllText($OutLogPath, (($script:LogLines -join "`n") + "`n"), $utf8NoBom)
  }
}
