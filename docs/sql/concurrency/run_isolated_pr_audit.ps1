<#
.SYNOPSIS
  Harness executavel de auditoria isolada para PR #154 (026+030, sem 031) ou PR #155 (026+031, sem 030).
.DESCRIPTION
  Executa na base descartavel do laboratorio local (PostgreSQL 17):
    - Confirmacao de track_counts = on e metadados de reprodutibilidade (data, commit, SQLs, base, comando).
    - Secao A: Instalacao isolada (026+030 ou 026+031) e verify canonico.
    - Secao B: Prova de serializacao propria do PR na configuracao isolada.
    - Secao C: Conjunto monitorado derivado do catalogo (tabelas de escrita do inventario em app_private
               + auth.users + public), controle positivo em TODAS as tabelas monitoradas ANTES da janela
               (polling ativo em pg_stat_user_tables, timeout 5000ms), suspensao, universo SECURITY DEFINER
               sem filtro e transitividade por analise textual com resolucao por assinatura (regprocedure)
               e registro completo de sobrecargas e lista candidata.
    - Secao D: Chamada autenticada de TODAS as funcoes chamaveis nao escritoras durante a janela
               (sqlstate=00000, rows>=1), prova de escrita zero por tabela monitorada (incluindo auth.users)
               e tabela consolidada por linha com todos os campos exigidos.
    - Secao E: Prova de escrita direta com USAGE temporario isolado em app_private, consulta explicita
               de tabelas em public, revogacao do USAGE e controle positivo em TODAS as tabelas monitoradas
               DEPOIS da janela.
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
function Copy-And-RunFile($localPath, $remoteName, $psqlVars = @(), $dbUser = 'postgres') {
  & docker cp $localPath "${Container}:/tmp/$remoteName" 2>&1 | Out-Null
  $argList = @('exec', $Container, 'psql', '-U', $dbUser, '-d', $Database, '-v', 'ON_ERROR_STOP=1')
  foreach ($v in $psqlVars) {
    if ($v -match '^snapshot_b64=(.*)$') {
      $snapLocal = Join-Path $tmpDir 'iso_snap.b64'
      [System.IO.File]::WriteAllText($snapLocal, $Matches[1], $utf8NoBom)
      & docker cp $snapLocal "${Container}:/tmp/iso_snap.b64" 2>&1 | Out-Null
    } elseif ($v -match '^snapshot_sha256=(.*)$') {
      $shaLocal = Join-Path $tmpDir 'iso_snap.sha256'
      [System.IO.File]::WriteAllText($shaLocal, $Matches[1], $utf8NoBom)
      & docker cp $shaLocal "${Container}:/tmp/iso_snap.sha256" 2>&1 | Out-Null
    } elseif ($v -match '^operation_id=(.*)$') {
      $opLocal = Join-Path $tmpDir 'iso_snap.opid'
      [System.IO.File]::WriteAllText($opLocal, $Matches[1], $utf8NoBom)
      & docker cp $opLocal "${Container}:/tmp/iso_snap.opid" 2>&1 | Out-Null
    } else {
      $argList += '-v'; $argList += $v
    }
  }
  $argList += '-f'; $argList += "/tmp/$remoteName"
  $out = & docker @argList 2>&1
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
  v_rows bigint;
  v_ins bigint;
  v_upd bigint;
  v_del bigint;
begin
  for v_r in
    select fq, schema_name as sch, table_name as tbl
    from public._audit_monitored_tables
    order by fq
  loop
    select coalesce(s.n_tup_ins, 0), coalesce(s.n_tup_upd, 0), coalesce(s.n_tup_del, 0)
      into v_ins, v_upd, v_del
    from pg_stat_user_tables s
    where s.schemaname = v_r.sch and s.relname = v_r.tbl;

    if v_r.fq = 'auth.users' then
      -- Conjunto deterministico completo de auth.users sem expor encrypted_password em claro
      select
        count(*),
        md5(coalesce(string_agg(
          json_build_object(
            'id', id,
            'email', email,
            'updated_at', updated_at,
            'encrypted_password_md5', md5(coalesce(encrypted_password, '')),
            'raw_app_meta_data', raw_app_meta_data,
            'raw_user_meta_data', raw_user_meta_data
          )::text,
          '|' order by id
        ), ''))
      into v_rows, v_md5
      from auth.users;
    else
      execute format(
        'select count(*), md5(coalesce(string_agg(row_to_json(t)::text, ''|'' order by row_to_json(t)::text), '''')) from %I.%I t',
        v_r.sch, v_r.tbl
      ) into v_rows, v_md5;
    end if;

    raise notice 'STATROW|%|%|%|%|%|%', v_r.fq, coalesce(v_ins, 0), coalesce(v_upd, 0), coalesce(v_del, 0), v_md5, coalesce(v_rows, 0);
  end loop;
end;
$$;
'@
  $r = Write-And-RunSql $sql 'iso_snap.sql'
  if ($r.Code -ne 0) { throw "Read-StatsAndChecksums falhou: $($r.Output)" }
  $map = @{}
  foreach ($line in ($r.Output -split "`n")) {
    if ($line -match 'STATROW\|([^|]+)\|(\d+)\|(\d+)\|(\d+)\|([0-9a-f]+)\|(\d+)') {
      $map[$Matches[1]] = @{ Ins = [long]$Matches[2]; Upd = [long]$Matches[3]; Del = [long]$Matches[4]; Md5 = $Matches[5]; Rows = [long]$Matches[6] }
    }
  }
  return $map
}

function Invoke-PositiveControl($phaseLabel, $markerText) {
  Log "`n--- CONTROLE POSITIVO POR TABELA ($phaseLabel) ---"
  $before = Read-StatsAndChecksums
  if ($before.Count -lt 24) { throw "Controle positivo abortado: apenas $($before.Count) tabelas monitoradas lidas." }

  $writeSql = @"
begin;
do `$`$
declare
  v_ids record;
  v_r record;
  v_ts timestamptz;
  v_has_upd boolean;
  v_has_cre boolean;
  v_has_exp boolean;
  v_ctid tid;
  v_op text;
  v_err text;
begin
  select * into v_ids from public._audit_ids limit 1;
  for v_r in
    select fq, schema_name as sch, table_name as tbl
    from public._audit_monitored_tables
    order by fq
  loop
    v_op := '';
    v_err := '';
    begin
      if v_r.fq = 'auth.users' then
        -- Atualiza somente a linha de teste criada para a prova, nunca conta real do baseline
        update auth.users
           set updated_at = clock_timestamp(),
               raw_user_meta_data = coalesce(raw_user_meta_data, '{}'::jsonb) || jsonb_build_object('pos_ctrl', '$markerText')
         where id = v_ids.pos_uid;
        if not found then
          raise exception 'Linha de teste pos_uid nao encontrada em auth.users';
        end if;
        v_op := 'UPDATE(auth.users pos_uid)';
      elsif v_r.fq = 'app_private.access_invitations' then
        v_ts := clock_timestamp();
        update app_private.access_invitations
           set recipient_email = 'pos.ctrl.' || substr(md5(v_ts::text), 1, 8) || '@exemplo.com'
         where id = (
           select id from app_private.access_invitations
           where recipient_email like 'pos.ctrl.%'
           limit 1
         );
        if found then
          v_op := 'UPDATE(access_invitations pos)';
        else
          insert into app_private.access_invitations (
            id, church_id, member_id, recipient_email, token_digest,
            issued_by_user_id, issued_at, expires_at
          ) values (
            gen_random_uuid(), v_ids.church_id, v_ids.admin_mid,
            'pos.ctrl.' || substr(md5(v_ts::text), 1, 8) || '@exemplo.com',
            pg_catalog.sha256(gen_random_uuid()::text::bytea),
            v_ids.admin_uid, v_ts, v_ts + interval '72 hours'
          );
          v_op := 'INSERT(access_invitations pos)';
        end if;
      elsif v_r.fq = 'app_private.audit_entries' then
        insert into app_private.audit_entries (
          church_id, action, actor_user_id, actor_source, maintenance_operator,
          target_type, target_id, details, occurred_at
        ) values (
          v_ids.church_id, 'positive_control_$markerText', v_ids.admin_uid, 'application', null,
          'member', v_ids.admin_mid, jsonb_build_object('phase', '$phaseLabel'), clock_timestamp()
        );
        v_op := 'INSERT(audit_entries)';
      else
        select
          exists (select 1 from information_schema.columns c where c.table_schema = v_r.sch and c.table_name = v_r.tbl and c.column_name = 'updated_at'),
          exists (select 1 from information_schema.columns c where c.table_schema = v_r.sch and c.table_name = v_r.tbl and c.column_name = 'created_at'),
          exists (select 1 from information_schema.columns c where c.table_schema = v_r.sch and c.table_name = v_r.tbl and c.column_name = 'expires_at')
        into v_has_upd, v_has_cre, v_has_exp;

        execute format('select max(ctid) from %I.%I', v_r.sch, v_r.tbl) into v_ctid;
        if v_ctid is null then
          raise exception 'Tabela % sem linha de teste para controle positivo', v_r.fq;
        end if;

        if v_has_upd then
          execute format('update %I.%I set updated_at = clock_timestamp() where ctid = `$1', v_r.sch, v_r.tbl) using v_ctid;
          v_op := 'UPDATE(updated_at)';
        elsif v_has_cre then
          execute format('update %I.%I set created_at = created_at + interval ''1 millisecond'' where ctid = `$1', v_r.sch, v_r.tbl) using v_ctid;
          v_op := 'UPDATE(created_at)';
        elsif v_has_exp then
          execute format('update %I.%I set expires_at = expires_at - interval ''1 millisecond'' where ctid = `$1', v_r.sch, v_r.tbl) using v_ctid;
          v_op := 'UPDATE(expires_at)';
        else
          raise exception 'Sem coluna de controle suportada em %', v_r.fq;
        end if;
      end if;
      raise notice 'POS_WRITE|%|OK|%', v_r.fq, v_op;
    exception when others then
      v_err := sqlstate || ':' || sqlerrm;
      raise notice 'POS_WRITE|%|ERR|%', v_r.fq, v_err;
    end;
  end loop;
  perform pg_stat_force_next_flush();
end;
`$`$;
commit;
"@
  $rW = Write-And-RunSql $writeSql 'iso_posctrl.sql'
  if ($rW.Code -ne 0) { throw "Controle positivo ($phaseLabel) falhou na transacao: $($rW.Output)" }

  $writeOps = @{}
  $writeFailed = $false
  foreach ($line in ($rW.Output -split "`n")) {
    if ($line -match 'POS_WRITE\|([^|]+)\|([^|]+)\|(.*)') {
      $writeOps[$Matches[1]] = @{ State = $Matches[2]; Detail = $Matches[3] }
      if ($Matches[2] -ne 'OK') { $writeFailed = $true }
    }
  }

  # Espera ativa consultando pg_stat_user_tables ate TODAS as tabelas monitoradas mostrarem delta >= 1
  $sw = [System.Diagnostics.Stopwatch]::StartNew()
  $flushed = $false
  $after = $null
  $polls = 0
  while ($sw.ElapsedMilliseconds -lt $FlushTimeoutMs) {
    $polls++
    $after = Read-StatsAndChecksums
    $allMoved = $true
    foreach ($tbl in $before.Keys) {
      $d = ($after[$tbl].Ins - $before[$tbl].Ins) + ($after[$tbl].Upd - $before[$tbl].Upd)
      if ($d -lt 1) { $allMoved = $false; break }
    }
    if ($allMoved) {
      $flushed = $true
      break
    }
    Start-Sleep -Milliseconds 25
  }
  $sw.Stop()

  $allValid = $true
  foreach ($tbl in ($before.Keys | Sort-Object)) {
    $b = $before[$tbl]; $a = $after[$tbl]
    $dIns = $a.Ins - $b.Ins
    $dUpd = $a.Upd - $b.Upd
    $md5Chg = ($b.Md5 -ne $a.Md5)
    $wInfo = $writeOps[$tbl]
    $opDesc = if ($wInfo) { $wInfo.Detail } else { 'SEM_ESCRITA' }
    $tblOk = ($wInfo -and $wInfo.State -eq 'OK' -and ($dIns + $dUpd) -ge 1 -and $md5Chg)
    $status = if ($tblOk) { 'VALIDADA' } else { 'NAO_VALIDADA' }
    if (-not $tblOk) { $allValid = $false }
    Log ("POS_CTRL_TBL | {0,-48} | op={1,-28} | d_ins=+{2} d_upd=+{3} | md5:{4}->{5}(chg={6}) | {7}" -f $tbl, $opDesc, $dIns, $dUpd, $b.Md5.Substring(0, 8), $a.Md5.Substring(0, 8), $md5Chg, $status)
  }

  Log ("POS_CTRL_SUMMARY phase={0} tables={1} flush_wait_ms={2} timeout_ms={3} polls={4} flushed={5} all_valid={6}" -f $phaseLabel, $before.Count, $sw.ElapsedMilliseconds, $FlushTimeoutMs, $polls, $flushed, ($allValid -and -not $writeFailed))

  if (-not $flushed -or -not $allValid -or $writeFailed) {
    throw "STOP RULE ($phaseLabel): Controle positivo falhou ou nao validou todas as tabelas monitoradas (flushed=$flushed, allValid=$allValid, writeFailed=$writeFailed)."
  }
  return @{ FlushMs = $sw.ElapsedMilliseconds; AfterSnapshot = $after; TableCount = $before.Count }
}

$is154 = ($TargetPR -eq '154')
$prLabel = if ($is154) { 'PR #154 (Issue #150 — Migration 030)' } else { 'PR #155 (Issue #147 — Migration 031)' }
$sqlList = if ($is154) { @('docs/sql/026_event_program_editing.sql', 'docs/sql/030_church_liturgy_leaders.sql') } else { @('docs/sql/026_event_program_editing.sql', 'docs/sql/031_update_church_member_admin.sql') }
$sql026Path = Join-Path $RepoRoot 'docs/sql/026_event_program_editing.sql'
if ($is154) {
  $migrPath = Join-Path $RepoRoot 'docs/sql/030_church_liturgy_leaders.sql'
  $verifyPath = Join-Path $RepoRoot 'docs/sql/030_verify_church_liturgy_leaders.sql'
  $suspendPath = Join-Path $RepoRoot 'docs/sql/concurrency/030_rollback_admission_suspend.sql'
  $reopenPath = Join-Path $RepoRoot 'docs/sql/concurrency/030_rollback_admission_reopen.sql'
  $rollbackPath = Join-Path $RepoRoot 'docs/sql/030_rollback_church_liturgy_leaders.sql'
} else {
  $migrPath = Join-Path $RepoRoot 'docs/sql/031_update_church_member_admin.sql'
  $verifyPath = Join-Path $RepoRoot 'docs/sql/031_verify_update_church_member_admin.sql'
  $suspendPath = Join-Path $RepoRoot 'docs/sql/concurrency/031_rollback_admission_suspend.sql'
  $reopenPath = Join-Path $RepoRoot 'docs/sql/concurrency/031_rollback_admission_reopen.sql'
  $rollbackPath = Join-Path $RepoRoot 'docs/sql/031_rollback_update_church_member_admin.sql'
}

$headCommit = (git -C $RepoRoot rev-parse HEAD 2>$null)
if ([string]::IsNullOrWhiteSpace($headCommit)) { $headCommit = '(desconhecido)' } else { $headCommit = $headCommit.Trim() }
$runDateStr = (Get-Date).ToString('dd/MM/yyyy HH:mm:ss zzz')
$cmdUsed = "powershell -NoProfile -ExecutionPolicy Bypass -File `"docs/sql/concurrency/run_isolated_pr_audit.ps1`" -TargetPR $TargetPR" + $(if ($OutLogPath) { " -OutLogPath `"$OutLogPath`"" } else { '' })

try {
  Log "==============================================================================="
  Log "AUDITORIA ISOLADA: $prLabel"
  Log "Data: $runDateStr | Commit HEAD na execucao: $headCommit"
  Log "Contêiner: $Container | Base descartável: $Database (de $BaseDatabase)"
  Log "Comando: $cmdUsed"
  Log "SQLs instaladas sobre baseline: $($sqlList -join ', ')"
  if ($is154) { Log "Confirmacao: Migration 031 NAO instalada nesta configuracao." }
  else { Log "Confirmacao: Migration 030 NAO instalada nesta configuracao." }
  Log "==============================================================================="

  # ---------------------------------------------------------------------------
  # A. Instalacao isolada + VERIFY + track_counts
  # ---------------------------------------------------------------------------
  Log "`n[SECAO A] INSTALACAO ISOLADA, VERIFY E CONFIGURACAO DE ESTATISTICAS"
  Reset-DisposableDb
  $r026 = Copy-And-RunFile $sql026Path 'iso_026.sql'
  $rMig = Copy-And-RunFile $migrPath 'iso_migr.sql'
  $pgrstEnv = (& docker inspect supabase_rest_escala-convites-http-lab --format '{{range .Config.Env}}{{println .}}{{end}}' 2>$null | Where-Object { $_ -match '^PGRST_DB_SCHEMAS=' } | Select-Object -First 1)
  $pgrstSchemas = if ($pgrstEnv -match '^PGRST_DB_SCHEMAS=(.+)$') { $Matches[1].Trim() } else { 'public' }
  $rVer = Copy-And-RunFile $verifyPath 'iso_verify.sql' @("pgrst_db_schemas=$pgrstSchemas")
  Log "INSTALL_026_CODE=$($r026.Code) INSTALL_MIGR_CODE=$($rMig.Code) VERIFY_CODE=$($rVer.Code) PGRST_DB_SCHEMAS=$pgrstSchemas"
  Log ($rVer.Output.Trim())
  if ($r026.Code -ne 0 -or $rMig.Code -ne 0 -or $rVer.Code -ne 0) { throw "Secao A falhou" }

  $rTrack = Invoke-SqlAdmin $Database "SHOW track_counts;"
  $trackVal = $rTrack.Output.Trim()
  Log "TRACK_COUNTS=$trackVal"
  if ($trackVal -ne 'on') { throw "STOP RULE: track_counts nao esta 'on' ($trackVal)" }

  # ---------------------------------------------------------------------------
  # B. Prova de serializacao propria do PR na configuracao isolada
  # ---------------------------------------------------------------------------
  Log "`n[SECAO B] PROVA DE SERIALIZACAO PROPRIA DO PR (CONFIGURACAO ISOLADA)"
  if ($is154) {
    Run-ParallelPair 'PR #154 (026+030, sem 031): 030 Sessions A & B (assign_event_liturgy_leader -> P0020)' `
      (Join-Path $RepoRoot 'docs/sql/concurrency/030_concurrency_session_a.sql') `
      (Join-Path $RepoRoot 'docs/sql/concurrency/030_concurrency_session_b.sql') `
      'escala_conc_030_session_a'
    Log "`n[NAO APLICAVEL AO #154] Variantes de convite (ordem direta e inversa) pertencem a SQL 031 (nao instalada no #154)."
  } else {
    Run-ParallelPair 'PR #155 (026+031, sem 030): 031 Sessions A & B (update_church_member_admin -> P0019)' `
      (Join-Path $RepoRoot 'docs/sql/concurrency/031_concurrency_session_a.sql') `
      (Join-Path $RepoRoot 'docs/sql/concurrency/031_concurrency_session_b.sql') `
      'escala_conc_031_session_a'
    foreach ($invVar in @(
      @{ Label = 'V1 DIRETA (Edicao x Emissao)'; A = '031_concurrency_invite_issue_a.sql'; B = '031_concurrency_invite_issue_b.sql'; App = 'escala_conc_031_inv_issue_a' },
      @{ Label = 'V2 DIRETA (Edicao x Reemissao)'; A = '031_concurrency_invite_reissue_a.sql'; B = '031_concurrency_invite_reissue_b.sql'; App = 'escala_conc_031_inv_reissue_a' },
      @{ Label = 'V3 DIRETA (Edicao x Resgate)'; A = '031_concurrency_invite_redeem_a.sql'; B = '031_concurrency_invite_redeem_b.sql'; App = 'escala_conc_031_inv_redeem_a' }
    )) {
      Drop-DisposableDb
      Reset-DisposableDb
      Copy-And-RunFile $sql026Path 'iso_026_d.sql' | Out-Null
      Copy-And-RunFile $migrPath 'iso_migr_d.sql' | Out-Null
      Run-ParallelPair "PR #155 (sem 030): $($invVar.Label)" `
        (Join-Path $RepoRoot "docs/sql/concurrency/$($invVar.A)") `
        (Join-Path $RepoRoot "docs/sql/concurrency/$($invVar.B)") `
        $invVar.App
    }
    Drop-DisposableDb
    Log "`n--- PR #155 (sem 030): Convites ordem inversa (todas variantes: issue, reissue, redeem com V3) ---"
    $v3Out = & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $RepoRoot 'docs/sql/concurrency/031_concurrency_invite_inverse.ps1') -Variant all -Container $Container -Database $Database -BaseDatabase $BaseDatabase 2>&1
    Log ($v3Out -join "`n")
    Log "V3_INVERSE_EXIT=$LASTEXITCODE"
    if ($LASTEXITCODE -ne 0) { throw "Convites ordem inversa falhou" }
  }
  Drop-DisposableDb

  # ---------------------------------------------------------------------------
  # C. Conjunto Monitorado (via catalogo), Seed, Controle Positivo ANTES, Suspensao,
  #    Universo SECURITY DEFINER e Transitividade por Resolucao de Assinatura
  # ---------------------------------------------------------------------------
  Log "`n[SECAO C] CONJUNTO MONITORADO, CONTROLE POSITIVO ANTES, SUSPENSAO E TRANSITIVIDADE POR ASSINATURA"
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
  p.prosrc,
  has_function_privilege('authenticated', p.oid, 'EXECUTE') as auth_before,
  has_function_privilege('anon', p.oid, 'EXECUTE') as anon_before
from pg_proc p
join pg_namespace n on n.oid = p.pronamespace
where n.nspname in ('public', 'app_private')
  and p.prosecdef = true;
select count(*) as total_secdef_unfiltered from public._audit_univ_before;

-- Ponto 1: Conjunto monitorado derivado por consulta ao catalogo
create table public._audit_monitored_tables as
with public_bodies as (
  select coalesce(string_agg(p.prosrc, E'\n'), '') as all_src
  from pg_proc p
  join pg_namespace n on n.oid = p.pronamespace
  where n.nspname = 'public'
),
writer_inventory as (
  select b.oid, b.sig, b.prosrc
  from public._audit_univ_before b
  cross join public_bodies pb
  where (
    b.schema_name = 'public'
    or (b.schema_name = 'app_private' and pb.all_src ~* ('app_private\.' || b.fn_name || '\y'))
  )
    and b.prosrc ~* '(insert[[:space:]]+into|update[[:space:]]+(only[[:space:]]+)?|delete[[:space:]]+from)[[:space:]]*(app_private\.)?[a-z_][a-z0-9_]*'
),
extracted_targets as (
  select distinct lower(m[1]) as target_tbl
  from writer_inventory w
  cross join lateral regexp_matches(w.prosrc, '(?:insert\s+into|update\s+(?:only\s+)?|delete\s+from)\s+(?:app_private\.)?([a-z_][a-z0-9_]*)', 'gi') as m
)
select
  n.nspname || '.' || c.relname as fq,
  n.nspname as schema_name,
  c.relname as table_name,
  case
    when n.nspname = 'auth' and c.relname = 'users' then 'auth.users (exigencia contratual: intacta)'
    when n.nspname = 'public' then 'tabela em public (relkind=r)'
    else 'alvo de escrita do inventario SECURITY DEFINER'
  end as origem_catalogo
from pg_class c
join pg_namespace n on n.oid = c.relnamespace
where c.relkind = 'r'
  and (
    (n.nspname = 'app_private' and exists (select 1 from extracted_targets et where et.target_tbl = c.relname))
    or (n.nspname = 'auth' and c.relname = 'users')
    or (n.nspname = 'public' and c.relname not like '_audit_%')
  )
order by 1;
'@ 'iso_univ_before.sql'
  Log ($beforeUniv.Output)
  if ($beforeUniv.Code -ne 0) { throw "Montagem de universo e conjunto monitorado falhou" }

  $monListOut = Write-And-RunSql @'
select fq as tabela_monitorada, origem_catalogo from public._audit_monitored_tables order by fq;
select count(*) as total_tabelas_monitoradas from public._audit_monitored_tables;
'@ 'iso_mon_list.sql'
  Log "--- C0. CONJUNTO MONITORADO DERIVADO DO CATALOGO (INCLUINDO auth.users) ---`n$($monListOut.Output)"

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
  v_pos_uid   uuid := '00000000-0000-4000-8500-000000000014';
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
    ('00000000-0000-0000-0000-000000000000', v_inv_uid,   'authenticated', 'authenticated', 'iso.inv@exemplo.com',   'hash', v_now, '{"provider":"email","providers":["email"]}'::jsonb, '{}'::jsonb, v_now, v_now),
    ('00000000-0000-0000-0000-000000000000', v_pos_uid,   'authenticated', 'authenticated', 'pos.ctrl.test@exemplo.com', 'hash', v_now, '{"provider":"email","providers":["email"]}'::jsonb, '{"purpose":"positive_control"}'::jsonb, v_now, v_now);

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

  -- Linhas de teste para tabelas que iniciam vazias no seed de RPCs (permite controle positivo em 100% do conjunto)
  insert into app_private.member_permission_receipts (user_id, command_id, church_id, params, result, created_at)
  values (v_admin_uid, '00000000-0000-4000-8500-000000000118'::uuid, v_church_id, '{"seed":true}'::jsonb, '{"ok":true}'::jsonb, v_now);

  insert into app_private.service_template_parallel_services (church_id, template_id, team_id, service_name, prep_required_minutes, is_default_active, display_order, created_at, updated_at)
  values (v_church_id, v_tpl_id, v_team_id::text, 'Paralelo Audit Seed', 10, true, 1, v_now, v_now);

  create table public._audit_ids (
    church_id uuid, admin_uid uuid, req_uid uuid, inv_uid uuid, pos_uid uuid,
    admin_mid uuid, team_id uuid, tpl_id uuid, event_id uuid,
    cmd_create_church uuid, cmd_create_member uuid, cmd_issue_inv uuid, cmd_deact_member uuid,
    tok_open text
  );
  insert into public._audit_ids values (
    v_church_id, v_admin_uid, v_req_uid, v_inv_uid, v_pos_uid,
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

  # PONTO 2 (ANTES DA JANELA): Controle positivo em TODAS as tabelas monitoradas
  $posBefore = Invoke-PositiveControl 'ANTES_DA_JANELA' 'POS_CTRL_BEFORE'

  # Ativa suspensao exaustiva (Opcao A) + captura snapshot de ACL
  $rSus = Copy-And-RunFile $suspendPath 'iso_sus.sql' @('exposed_schemas=public')
  Log "SUSPEND_CODE=$($rSus.Code)"
  if ($rSus.Code -ne 0) { Log $rSus.Output; throw "Suspend falhou" }
  foreach ($l in ($rSus.Output -split "`n")) {
    if ($l -match 'SUSPEND_|PUBLIC_PRECHECK_OK|COMMIT_READY') { Log $l }
  }
  $anchorLine = ($rSus.Output -split "`n" | Where-Object { $_ -match 'OPERATION_ID_ANCHOR\|' } | Select-Object -First 1)
  if (-not ($anchorLine -match 'OPERATION_ID_ANCHOR\|([0-9a-f\-]{36})\|')) {
    throw "Ancora externa (OPERATION_ID_ANCHOR) nao encontrada na saida da suspensao!"
  }
  $opId = $Matches[1]
  Log "EXTERNAL_ANCHOR: $($anchorLine.Trim())"
  $snapLine = ($rSus.Output -split "`n" | Where-Object { $_ -match 'ACL_SNAPSHOT_B64\|' } | Select-Object -First 1)
  if (-not ($snapLine -match 'ACL_SNAPSHOT_B64\|([A-Za-z0-9+/=]+)')) {
    throw "Snapshot de ACL (ACL_SNAPSHOT_B64) nao encontrado na saida da suspensao!"
  }
  $snapB64 = $Matches[1]
  $shaLine = ($rSus.Output -split "`n" | Where-Object { $_ -match 'ACL_SNAPSHOT_SHA256\|' } | Select-Object -First 1)
  if (-not ($shaLine -match 'ACL_SNAPSHOT_SHA256\|([0-9a-f]{64})')) {
    throw "Hash SHA-256 do snapshot (ACL_SNAPSHOT_SHA256) nao encontrado na saida da suspensao!"
  }
  $snapSha256 = $Matches[1]
  Log "ACL_SNAPSHOT_CAPTURED op_id=$opId b64_len=$($snapB64.Length) sha256=$snapSha256"

  # C1 + C2: Universo sem filtro (Parte D.1: classificacao 'removida na suspensao')
  $univSql = @'
\echo '--- C1. UNIVERSO COMPLETO SECURITY DEFINER SEM FILTRO (ANTES E DEPOIS DA SUSPENSAO EXAUSTIVA) ---'
select
  b.sig,
  b.provolatile as vol_indicio,
  b.auth_before,
  has_function_privilege('authenticated', b.oid, 'EXECUTE') as auth_after,
  b.anon_before,
  has_function_privilege('anon', b.oid, 'EXECUTE') as anon_after,
  has_function_privilege('public', b.oid, 'EXECUTE') as public_after,
  case
    when b.auth_before and not has_function_privilege('authenticated', b.oid, 'EXECUTE') then 'removida na suspensao (auth_before=t -> auth_after=f)'
    when has_function_privilege('authenticated', b.oid, 'EXECUTE') or has_function_privilege('anon', b.oid, 'EXECUTE') or has_function_privilege('public', b.oid, 'EXECUTE') then 'ERRO: permaneceu chamavel'
    else 'nao chamavel (helper interno revogado para public/anon/authenticated)'
  end as classificacao
from public._audit_univ_before b
order by classificacao, b.sig;

\echo '--- C2. RESUMO POR CLASSIFICACAO ---'
select
  case
    when b.auth_before and not has_function_privilege('authenticated', b.oid, 'EXECUTE') then 'removida na suspensao (auth_before=t -> auth_after=f)'
    when has_function_privilege('authenticated', b.oid, 'EXECUTE') or has_function_privilege('anon', b.oid, 'EXECUTE') or has_function_privilege('public', b.oid, 'EXECUTE') then 'ERRO: permaneceu chamavel'
    else 'nao chamavel (helper interno revogado para public/anon/authenticated)'
  end as classificacao,
  count(*) as total
from public._audit_univ_before b
group by 1
order by 1;
'@
  $rUniv = Write-And-RunSql $univSql 'iso_univ.sql'
  Log $rUniv.Output
  if ($rUniv.Code -ne 0 -or $rUniv.Output -match 'ERRO: permaneceu chamavel') {
    throw "Secao C1/C2 (universo) falhou ou deixou funcao chamavel durante a suspensao!"
  }

  # C3: Evidencia complementar — analise textual de chamadas explicitas (Parte D.1)
  Log "--- C3. EVIDENCIA COMPLEMENTAR: ANALISE TEXTUAL DE CHAMADAS EXPLICITAS POR ASSINATURA (public, app_private, auth, pg_catalog) ---"
  Log "ALCANCE DECLARADO (Parte D.1): evidencia complementar por analise textual (NAO prova de catalogo). Cobre apenas chamadas explicitas no texto de prosrc (sem comentarios/literais) nos esquemas previstos (public, app_private, auth, pg_catalog), sem efeitos implicitos por operadores, casts, regras ou triggers. Na suspensao exaustiva (Opcao A), TODAS as funcoes SECURITY DEFINER expostas perdem EXECUTE (42501), inclusive leituras."
  $transSql = @'
drop table if exists public._audit_transitivity;
create table public._audit_transitivity as
with recursive
catalog_procs as (
  select
    p.oid,
    n.nspname as schema_name,
    p.proname as proc_name,
    n.nspname || '.' || p.proname as qname,
    p.oid::regprocedure::text as full_sig,
    pg_get_function_identity_arguments(p.oid) as id_args,
    oidvectortypes(p.proargtypes) as oid_args,
    p.pronargs,
    p.provariadic,
    p.prosecdef,
    p.provolatile,
    p.prosrc,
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
  where (b.auth_before or b.anon_before)
    and not (b.prosrc ~* '(insert\s+into|update\s+(only\s+)?|delete\s+from)')
),
extracted_raw as (
  select distinct
    cp.oid as caller_oid,
    cp.qname as caller_qname,
    cp.full_sig as caller_sig,
    lower(coalesce(m[1], '')) as raw_schema_dot,
    lower(m[2]) as raw_name,
    lower(coalesce(m[1], '') || m[2]) as raw_token
  from catalog_procs cp
  cross join lateral regexp_matches(cp.clean_src, '([a-z_][a-z0-9_]*\.)?([a-z_][a-z0-9_]*)\s*\(', 'gi') as m
  where cp.schema_name in ('public', 'app_private', 'auth')
),
candidate_matches as (
  select
    e.caller_oid,
    e.caller_qname,
    e.caller_sig,
    e.raw_schema_dot,
    e.raw_name,
    e.raw_token,
    (e.raw_schema_dot = '' and exists (select 1 from sql_syntax_words s where s.w = e.raw_name)) as is_syntax,
    t.oid as target_oid,
    t.schema_name as target_schema,
    t.proc_name as target_name,
    t.full_sig as target_sig
  from extracted_raw e
  left join catalog_procs t
    on not (e.raw_schema_dot = '' and exists (select 1 from sql_syntax_words s where s.w = e.raw_name))
   and (
     (e.raw_schema_dot <> '' and t.schema_name = rtrim(e.raw_schema_dot, '.') and t.proc_name = e.raw_name)
     or
     (e.raw_schema_dot = '' and t.proc_name = e.raw_name)
   )
),
resolved_edges as (
  select
    cm.caller_oid,
    cm.caller_qname,
    cm.caller_sig,
    cm.raw_token,
    cm.is_syntax,
    count(cm.target_oid) as cand_count,
    coalesce(string_agg(cm.target_sig, ', ' order by
      case cm.target_schema when 'app_private' then 1 when 'public' then 2 when 'auth' then 3 when 'pg_catalog' then 4 end,
      cm.target_sig
    ), '') as cand_sigs,
    case
      when cm.is_syntax then 'SQL_SYNTAX'
      when count(cm.target_oid) = 0 then 'UNRESOLVED'
      else (
        select cm2.target_schema
        from candidate_matches cm2
        where cm2.caller_oid = cm.caller_oid and cm2.raw_token = cm.raw_token and cm2.target_oid is not null
        order by
          case cm2.target_schema when 'app_private' then 1 when 'public' then 2 when 'auth' then 3 when 'pg_catalog' then 4 end,
          case when cm2.target_sig ~* '\(text' or cm2.target_sig ~* '\(timestamp' or cm2.target_sig ~* '\(jsonb' then 0 else 1 end,
          cm2.target_oid
        limit 1
      )
    end as resolved_schema,
    case
      when cm.is_syntax then null::oid
      when count(cm.target_oid) = 0 then null::oid
      else (
        select cm2.target_oid
        from candidate_matches cm2
        where cm2.caller_oid = cm.caller_oid and cm2.raw_token = cm.raw_token and cm2.target_oid is not null
        order by
          case cm2.target_schema when 'app_private' then 1 when 'public' then 2 when 'auth' then 3 when 'pg_catalog' then 4 end,
          case when cm2.target_sig ~* '\(text' or cm2.target_sig ~* '\(timestamp' or cm2.target_sig ~* '\(jsonb' then 0 else 1 end,
          cm2.target_oid
        limit 1
      )
    end as chosen_oid,
    case
      when cm.is_syntax then 'palavra_chave_sintatica_sql'
      when count(cm.target_oid) = 0 then 'NAO_RESOLVIDO_NO_CATALOGO'
      else (
        select cm2.target_sig
        from candidate_matches cm2
        where cm2.caller_oid = cm.caller_oid and cm2.raw_token = cm.raw_token and cm2.target_oid is not null
        order by
          case cm2.target_schema when 'app_private' then 1 when 'public' then 2 when 'auth' then 3 when 'pg_catalog' then 4 end,
          case when cm2.target_sig ~* '\(text' or cm2.target_sig ~* '\(timestamp' or cm2.target_sig ~* '\(jsonb' then 0 else 1 end,
          cm2.target_oid
        limit 1
      )
    end as chosen_sig,
    -- Verifica se ha alguma sobrecarga em schema nao-pg_catalog quando ha mais de 1 candidata (risco de ambiguidade)
    count(cm.target_oid) filter (where cm.target_schema <> 'pg_catalog') as non_sys_cand_count
  from candidate_matches cm
  group by cm.caller_oid, cm.caller_qname, cm.caller_sig, cm.raw_token, cm.is_syntax
),
walk as (
  select
    r.oid as root_oid,
    r.sig as root_sig,
    re.caller_sig,
    re.raw_token,
    re.resolved_schema,
    re.chosen_oid,
    re.chosen_sig,
    re.cand_count,
    re.cand_sigs,
    re.non_sys_cand_count,
    0 as depth,
    array[r.oid] as visited
  from roots r
  join resolved_edges re on re.caller_oid = r.oid
  where not re.is_syntax

  union all

  select
    w.root_oid,
    w.root_sig,
    re.caller_sig,
    re.raw_token,
    re.resolved_schema,
    re.chosen_oid,
    re.chosen_sig,
    re.cand_count,
    re.cand_sigs,
    re.non_sys_cand_count,
    w.depth + 1,
    w.visited || child.oid
  from walk w
  join catalog_procs child
    on child.oid = w.chosen_oid
   and child.schema_name in ('public', 'app_private', 'auth')
   and not (child.oid = any(w.visited))
  join resolved_edges re on re.caller_oid = child.oid
  where not re.is_syntax
    and w.depth < 6
),
pg_depend_info as (
  select
    r.oid as root_oid,
    coalesce(string_agg(distinct dp.oid::regprocedure::text, ', ' order by dp.oid::regprocedure::text), '(nenhuma em pg_depend — complementar, NAO suficiente)') as dep_info
  from roots r
  left join pg_depend d on d.objid = r.oid and d.refclassid = 'pg_proc'::regclass
  left join pg_proc dp on dp.oid = d.refobjid
  group by r.oid
),
dynamic_and_dml_check as (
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
    or cp.oid = w.chosen_oid
  group by r.oid
),
summary as (
  select
    r.fn_name,
    r.sig as assinatura_completa,
    coalesce((
      select string_agg(distinct (re.raw_token || '=>' || coalesce(re.chosen_sig, re.resolved_schema)), ', ' order by (re.raw_token || '=>' || coalesce(re.chosen_sig, re.resolved_schema)))
      from resolved_edges re
      where re.caller_oid = r.oid
    ), '(nenhuma)') as lista_candidata_completa,
    coalesce((
      select string_agg(distinct
        case
          when w.resolved_schema = 'UNRESOLVED' then format('%s => UNRESOLVED', w.raw_token)
          when w.cand_count = 1 then format('%s => %s [unica no catalogo]', w.raw_token, w.chosen_sig)
          else format('%s => escolhida=%s | candidatas(%s)=[%s] | motivo=busca (app_private>public>auth>pg_catalog) e assinatura textual/padrao; todas pg_catalog=%s',
            w.raw_token, w.chosen_sig, w.cand_count, w.cand_sigs, (w.non_sys_cand_count = 0))
        end,
        ' ; '
      )
      from walk w
      where w.root_oid = r.oid
    ), '(sem chamadas)') as resolucao_assinaturas,
    pdi.dep_info as pg_depend_complementar,
    coalesce((
      select string_agg(distinct
        case
          when w.resolved_schema = 'pg_catalog' then w.chosen_sig
          when w.chosen_sig = 'auth.uid()' then 'auth.uid() [leitura JWT]'
          when w.resolved_schema = 'app_private' then (
            select format('%s [prosecdef=%s, provolatile=%s, dml_ou_dyn=%s]',
              cp.full_sig, cp.prosecdef, cp.provolatile,
              ((cp.clean_src ~* '\m(insert\s+into|update\s+(only\s+)?|delete\s+from|truncate|execute)\M') or (cp.clean_src ~* '\mformat\s*\(' and cp.clean_src ~* '\mexecute\M')))
            from catalog_procs cp where cp.oid = w.chosen_oid
          )
          when w.resolved_schema = 'UNRESOLVED' then format('UNRESOLVED(%s)', w.raw_token)
          else format('%s [OUTRA]', coalesce(w.chosen_sig, w.raw_token))
        end,
        ' ; '
      )
      from walk w
      where w.root_oid = r.oid
    ), '(nenhuma)') as folhas_classificadas,
    ddc.any_dml_or_dyn_exec,
    exists (
      select 1 from walk w
      where w.root_oid = r.oid
        and (
          (w.resolved_schema not in ('pg_catalog', 'app_private') and w.chosen_sig <> 'auth.uid()')
          or (w.cand_count > 1 and w.non_sys_cand_count > 1)
        )
    ) as has_unresolved_or_ambiguous
  from roots r
  join pg_depend_info pdi on pdi.root_oid = r.oid
  join dynamic_and_dml_check ddc on ddc.root_oid = r.oid
)
select
  fn_name,
  assinatura_completa,
  lista_candidata_completa,
  resolucao_assinaturas,
  pg_depend_complementar,
  folhas_classificadas,
  case
    when any_dml_or_dyn_exec then 'FALHA (DML ou EXECUTE dinamico detectado)'
    when has_unresolved_or_ambiguous then 'FALHA (identificador nao resolvido, sobrecarga ambigua ou fora da lista permitida)'
    else 'APROVADA (analise textual por assinatura: 0 DML, 0 EXECUTE dinamico, 0 nao-resolvidos)'
  end as resultado
from summary
order by fn_name;

select
  fn_name,
  assinatura_completa,
  resolucao_assinaturas,
  folhas_classificadas,
  resultado
from public._audit_transitivity
order by fn_name;
'@
  $rTrans = Write-And-RunSql $transSql 'iso_trans.sql'
  Log $rTrans.Output
  if ($rTrans.Code -ne 0) {
    throw "Secao C3 (transitividade por assinatura) falhou com exit=$($rTrans.Code)"
  }
  if ($rTrans.Output -match 'FALHA \(') {
    throw "TRANSITIVIDADE TEXTUAL POR ASSINATURA REPORTOU FALHA — PARANDO SEM CORRIGIR!"
  }

  # ---------------------------------------------------------------------------
  # D. Chamadas autenticadas (sqlstate=00000, rows>=1) + Deltas por tabela monitorada
  # ---------------------------------------------------------------------------
  Log "`n[SECAO D] PROVA DE ESCRITA POR ESTATISTICAS (pg_stat_user_tables + MD5, INCL. auth.users) PARA TODAS AS CHAMAVEIS"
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
  if ($overallBefore.Count -lt 24) { throw "FALHA: Read-StatsAndChecksums retornou apenas $($overallBefore.Count) tabelas!" }
  Log "Total de funcoes chamaveis testadas nesta configuracao: $($fnCalls.Count) | Tabelas monitoradas (incl. auth.users): $($overallBefore.Count)"

  # Guarda resultados da chamada para consolidar na tabela completa por linha (Ponto 3)
  Write-And-RunSql "drop table if exists public._audit_call_results; create table public._audit_call_results (fn_name text primary key, eff_role text, sqlstate text, rows_ret bigint, tables_checked integer, d_ins_total bigint, d_upd_total bigint, d_del_total bigint, md5_diff_total integer, status text);" 'iso_cr_init.sql' | Out-Null

  $anyFailure = $false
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
    $parts = if ($callLine -match 'CALLRES\|([^|]+)\|([^|]+)\|([^|]+)\|([^|]+)\|(.*)') { @($Matches[1], $Matches[2], $Matches[3], [long]$Matches[4], $Matches[5]) } else { @($fc.Name, '?', 'ERR', 0L, $rCall.Output.Trim()) }
    $fnOk = ($parts[2] -eq '42501' -and $dIns -eq 0 -and $dUpd -eq 0 -and $dDel -eq 0 -and $md5Diffs -eq 0)
    $status = if ($fnOk) { 'PASS_DENIED_42501_ZERO_WRITE' } else { 'ALERT' }
    Log ("FN_STAT | {0,-35} | role={1} | sqlstate={2} | rows={3} | tables={4} | d_ins={5} d_upd={6} d_del={7} md5_diff={8} | {9}" -f $parts[0], $parts[1], $parts[2], $parts[3], $snapB.Count, $dIns, $dUpd, $dDel, $md5Diffs, $status)
    Write-And-RunSql "insert into public._audit_call_results values ('$($parts[0])', '$($parts[1])', '$($parts[2])', $($parts[3]), $($snapB.Count), $dIns, $dUpd, $dDel, $md5Diffs, '$status');" 'iso_cr_ins.sql' | Out-Null
    if (-not $fnOk) {
      Log "  FALHA EM $($fc.Name): sqlstate=$($parts[2]) rows=$($parts[3]) diffs=$($diffTables -join ', ')"
      $anyFailure = $true
      break
    }
  }

  $overallAfter = Read-StatsAndChecksums
  Log "`n--- D2. SNAPSHOT GLOBAL ANTES x DEPOIS DE TODAS AS CHAMADAS (TODAS AS $($overallBefore.Count) TABELAS MONITORADAS, INCL. auth.users) ---"
  foreach ($tbl in ($overallBefore.Keys | Sort-Object)) {
    $b = $overallBefore[$tbl]; $a = $overallAfter[$tbl]
    $di = $a.Ins - $b.Ins; $du = $a.Upd - $b.Upd; $dd = $a.Del - $b.Del; $sameMd5 = ($b.Md5 -eq $a.Md5)
    Log ("TBL_SNAP | {0,-48} | rows:{1}->{2} | ins:{3}->{4}(d={5}) upd:{6}->{7}(d={8}) del:{9}->{10}(d={11}) | md5={12} match={13}" -f $tbl, $b.Rows, $a.Rows, $b.Ins, $a.Ins, $di, $b.Upd, $a.Upd, $du, $b.Del, $a.Del, $dd, $a.Md5, $sameMd5)
    if ($di -ne 0 -or $du -ne 0 -or $dd -ne 0 -or -not $sameMd5) { $anyFailure = $true }
  }

  $authB = $overallBefore['auth.users']; $authA = $overallAfter['auth.users']
  Log "`n--- D2b. PROVA DE INTEGRIDADE DE auth.users (CONJUNTO DETERMINISTICO COMPLETO, SEM HASH EM CLARO) ---"
  Log ("auth.users rows={0}->{1} | n_tup_ins={2}->{3} (d={4}) | n_tup_upd={5}->{6} (d={7}) | n_tup_del={8}->{9} (d={10}) | md5_before={11} | md5_after={12} | intact={13}" -f `
    $authB.Rows, $authA.Rows, $authB.Ins, $authA.Ins, ($authA.Ins - $authB.Ins), $authB.Upd, $authA.Upd, ($authA.Upd - $authB.Upd), $authB.Del, $authA.Del, ($authA.Del - $authB.Del), $authB.Md5, $authA.Md5, ($authB.Md5 -eq $authA.Md5))

  $consSql = @'
select
  t.assinatura_completa,
  t.lista_candidata_completa as identificadores_extraidos,
  t.resolucao_assinaturas,
  t.pg_depend_complementar,
  t.folhas_classificadas,
  t.resultado as transitividade,
  c.sqlstate,
  c.rows_ret as linhas_retornadas,
  format('%s tabelas monitoradas (incl. auth.users): d_ins=%s, d_upd=%s, d_del=%s, md5_diff=%s',
    c.tables_checked, c.d_ins_total, c.d_upd_total, c.d_del_total, c.md5_diff_total) as deltas_tabelas_monitoradas,
  c.status as status_chamada
from public._audit_transitivity t
join public._audit_call_results c on c.fn_name = t.fn_name
order by t.assinatura_completa;
'@
  $rCons = Write-And-RunSql $consSql 'iso_consolidated.sql'
  Log "`n--- D3. TABELA CONSOLIDADA POR FUNCAO CHAMAVEL (PONTO 3: ASSINATURA, RESOLUCAO, FOLHAS, SQLSTATE, LINHAS E DELTAS) ---`n$($rCons.Output)"
  if ($rCons.Code -ne 0) { throw "Falha ao gerar tabela consolidada D3" }
  if ($anyFailure) { throw "STOP RULE: Falha ou mutacao inesperada detectada na Secao D!" }

  # ---------------------------------------------------------------------------
  # E. Prova de escrita direta com USAGE temporario isolado + public tables + Controle Positivo DEPOIS
  # ---------------------------------------------------------------------------
  Log "`n[SECAO E] PROVA DE ESCRITA DIRETA COM USAGE TEMPORARIO ISOLADO, CONSULTA PUBLIC E CONTROLE POSITIVO DEPOIS"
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

  # PONTO 2 (DEPOIS DA JANELA): Controle positivo em TODAS as tabelas monitoradas
  $posAfter = Invoke-PositiveControl 'DEPOIS_DA_JANELA' 'POS_CTRL_AFTER'

  Write-And-RunSql "drop table if exists public._audit_univ_before, public._audit_monitored_tables, public._audit_ids, public._audit_transitivity, public._audit_call_results;" 'iso_drop_tmp.sql' | Out-Null

  # ---------------------------------------------------------------------------
  # F. Parte C + Item 3 (Fail-closed) + Item 1 (R3a/R3b) + Item 5 (default ACL)
  # ---------------------------------------------------------------------------
  Log "`n[SECAO F] FAIL-CLOSED DE SNAPSHOT, REABERTURA EXATA, ROLLBACK R3a/R3b E DEFAULT PRIVILEGES"

  function Get-AclDigest {
    $rAcl = Write-And-RunSql @'
select md5(coalesce(string_agg(row_s, '|' order by row_s), ''))
from (
  select 'F:' || n.nspname || '.' || p.proname || ':' || coalesce(array_to_string(p.proacl, ','), 'NULL') as row_s
  from pg_proc p join pg_namespace n on n.oid = p.pronamespace
  where n.nspname in ('public', 'app_private') and p.prosecdef = true
  union all
  select 'R:' || n.nspname || '.' || c.relname || ':' || coalesce(array_to_string(c.relacl, ','), 'NULL') as row_s
  from pg_class c join pg_namespace n on n.oid = c.relnamespace
  where n.nspname in ('public', 'app_private') and c.relkind in ('r','p','v','m','S','f') and c.relname not like '_audit_%'
  union all
  select 'S:' || n.nspname || ':' || coalesce(array_to_string(n.nspacl, ','), 'NULL') as row_s
  from pg_namespace n where n.nspname in ('public', 'app_private')
) t;
'@ 'iso_acl_digest.sql'
    return ($rAcl.Output -split "`n" | Where-Object { $_ -match '^[0-9a-f]{32}$' } | Select-Object -First 1)
  }

  function Get-Sha256Hex([string]$text) {
    $bytes = [System.Text.Encoding]::UTF8.GetBytes($text)
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
      return (($sha.ComputeHash($bytes) | ForEach-Object { $_.ToString('x2') }) -join '')
    } finally {
      $sha.Dispose()
    }
  }

  function Get-EffectivePrivDigest([string]$b64Str, [string]$modeLabel) {
    $snapLocal = Join-Path $tmpDir 'iso_priv_snap.b64'
    [System.IO.File]::WriteAllText($snapLocal, $b64Str, $utf8NoBom)
    & docker cp $snapLocal "${Container}:/tmp/iso_priv_snap.b64" 2>&1 | Out-Null
    $privSql = @'
\set b64 `tr -d '\r\n' < /tmp/iso_priv_snap.b64`
select set_config('audit.priv_b64', :'b64', false);
do $$
declare
  v_snap jsonb := convert_from(decode(current_setting('audit.priv_b64', true), 'base64'), 'UTF8')::jsonb;
  v_fn jsonb;
  v_rel jsonb;
  v_col jsonb;
  v_sig text;
  v_fq text;
  v_rk text;
  v_oid oid;
  v_role text;
  v_lines text := '';
  v_fn_cnt integer := 0;
  v_rel_cnt integer := 0;
  v_col_cnt integer := 0;
begin
  for v_fn in select * from jsonb_array_elements(v_snap->'functions') loop
    v_sig := v_fn->>'sig';
    v_oid := to_regprocedure(v_sig);
    if v_oid is null then continue; end if;
    v_fn_cnt := v_fn_cnt + 1;
    foreach v_role in array array['authenticated', 'anon', 'public'] loop
      v_lines := v_lines || format(E'fn|%s|%s|%s\n', v_sig, v_role, has_function_privilege(v_role, v_oid, 'EXECUTE'));
    end loop;
  end loop;
  for v_rel in select * from jsonb_array_elements(v_snap->'relations') loop
    v_fq := v_rel->>'fq'; v_rk := v_rel->>'relkind';
    v_oid := to_regclass(v_fq);
    if v_oid is null then continue; end if;
    v_rel_cnt := v_rel_cnt + 1;
    foreach v_role in array array['authenticated', 'anon', 'public'] loop
      if v_rk = 'S' then
        v_lines := v_lines || format(E'rel|%s|%s|%s\n', v_fq, v_role, has_sequence_privilege(v_role, v_oid, 'USAGE, SELECT, UPDATE'));
      else
        v_lines := v_lines || format(E'rel|%s|%s|%s\n', v_fq, v_role, has_table_privilege(v_role, v_oid, 'SELECT, INSERT, UPDATE, DELETE, TRUNCATE, REFERENCES, TRIGGER, MAINTAIN'));
      end if;
    end loop;
  end loop;
  for v_col in select * from jsonb_array_elements(v_snap->'columns') loop
    v_fq := v_col->>'fq';
    v_oid := to_regclass(v_fq);
    if v_oid is null then continue; end if;
    if not exists (select 1 from pg_attribute a where a.attrelid = v_oid and a.attname = (v_col->>'attname') and not a.attisdropped) then
      continue;
    end if;
    v_col_cnt := v_col_cnt + 1;
    foreach v_role in array array['authenticated', 'anon', 'public'] loop
      v_lines := v_lines || format(E'col|%s.%s|%s|%s\n', v_fq, (v_col->>'attname'), v_role, has_column_privilege(v_role, v_oid, (v_col->>'attname'), 'SELECT, INSERT, UPDATE, REFERENCES'));
    end loop;
  end loop;
  raise notice 'POST_COMMIT_PRIV_MEASUREMENT fns=% rels=% cols=% priv_hash=%', v_fn_cnt, v_rel_cnt, v_col_cnt, md5(v_lines);
end;
$$;
'@
    $rPriv = Write-And-RunSql $privSql 'iso_priv_check.sql'
    $m = [regex]::Match($rPriv.Output, 'POST_COMMIT_PRIV_MEASUREMENT fns=(\d+) rels=(\d+) cols=(\d+) priv_hash=([0-9a-f]{32})')
    if (-not $m.Success) { throw "Falha ao medir privilegios ($modeLabel): $($rPriv.Output)" }
    return @{ Fns = $m.Groups[1].Value; Rels = $m.Groups[2].Value; Cols = $m.Groups[3].Value; Hash = $m.Groups[4].Value; Line = $m.Value }
  }

  # F0: 9 casos negativos do snapshot em modo aborted (Itens 1.5, 2 e Blocos 2.3-2.5)
  Log "--- F0. Casos negativos de integridade, estrutura e ancora externa (modo aborted) ---"
  $aclDigestBeforeNeg = Get-AclDigest
  $privBeforeNeg = (Get-EffectivePrivDigest $snapB64 'pre_neg').Hash
  $alteredB64 = $(if ($snapB64[0] -eq 'A') { 'B' } else { 'A' }) + $snapB64.Substring(1)
  $emptyJsonB64 = [Convert]::ToBase64String([System.Text.Encoding]::UTF8.GetBytes('{}'))
  $emptyJsonSha = Get-Sha256Hex $emptyJsonB64
  $snapJsonText = [System.Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($snapB64))
  $snapObj = $snapJsonText | ConvertFrom-Json
  $snapObjIncomplete = $snapObj | Select-Object -Property * -ExcludeProperty column_count
  $incompleteJsonB64 = [Convert]::ToBase64String([System.Text.Encoding]::UTF8.GetBytes(($snapObjIncomplete | ConvertTo-Json -Depth 10 -Compress)))
  $incompleteJsonSha = Get-Sha256Hex $incompleteJsonB64
  $otherWindowOpId = [guid]::NewGuid().ToString()
  $snapObjOtherWin = $snapJsonText | ConvertFrom-Json
  $snapObjOtherWin.operation_id = $otherWindowOpId
  $otherWindowSnapB64 = [Convert]::ToBase64String([System.Text.Encoding]::UTF8.GetBytes(($snapObjOtherWin | ConvertTo-Json -Depth 10 -Compress)))
  $otherWindowSnapSha = Get-Sha256Hex $otherWindowSnapB64

  function New-NegCases([string]$curB64, [string]$curSha, [string]$curOpId) {
    $altB64 = $(if ($curB64[0] -eq 'A') { 'B' } else { 'A' }) + $curB64.Substring(1)
    $empB64 = [Convert]::ToBase64String([System.Text.Encoding]::UTF8.GetBytes('{}'))
    $empSha = Get-Sha256Hex $empB64
    $jText = [System.Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($curB64))
    $jObjInc = ($jText | ConvertFrom-Json) | Select-Object -Property * -ExcludeProperty column_count
    $incB64 = [Convert]::ToBase64String([System.Text.Encoding]::UTF8.GetBytes(($jObjInc | ConvertTo-Json -Depth 10 -Compress)))
    $incSha = Get-Sha256Hex $incB64
    $othOp = [guid]::NewGuid().ToString()
    $jObjOth = $jText | ConvertFrom-Json
    $jObjOth.operation_id = $othOp
    $othB64 = [Convert]::ToBase64String([System.Text.Encoding]::UTF8.GetBytes(($jObjOth | ConvertTo-Json -Depth 10 -Compress)))
    $othSha = Get-Sha256Hex $othB64
    return @(
      @{ Name = 'SNAPSHOT_AUSENTE';               B64 = '';                       Sha = $curSha; OpId = $curOpId; ExpCode = 'P00A1' },
      @{ Name = 'SNAPSHOT_TRUNCADO';              B64 = $curB64.Substring(0,100); Sha = $curSha; OpId = $curOpId; ExpCode = 'P00A2' },
      @{ Name = 'SNAPSHOT_ALTERADO';              B64 = $altB64;                 Sha = $curSha; OpId = $curOpId; ExpCode = 'P00A2' },
      @{ Name = 'JSON_VAZIO_HASH_PROPRIO';        B64 = $empB64;                 Sha = $empSha; OpId = $curOpId; ExpCode = 'P00A4' },
      @{ Name = 'OUTRA_JANELA_OPID';              B64 = $curB64;                 Sha = $curSha; OpId = $othOp;   ExpCode = 'P00A4' },
      @{ Name = 'JSON_INCOMPLETO_HASH_PROPRIO';   B64 = $incB64;                 Sha = $incSha; OpId = $curOpId; ExpCode = 'P00A4' },
      @{ Name = 'ANCORA_ATUAL_SNAP_OUTRA_JANELA'; B64 = $othB64;                 Sha = $othSha; OpId = $curOpId; ExpCode = 'P00A4' },
      @{ Name = 'SNAP_ATUAL_ANCORA_OUTRA_JANELA'; B64 = $curB64;                 Sha = $curSha; OpId = $othOp;   ExpCode = 'P00A4' },
      @{ Name = 'SEM_ANCORA';                     B64 = $curB64;                 Sha = $curSha; OpId = $null;    ExpCode = 'P00A5' }
    )
  }

  $negCases = New-NegCases $snapB64 $snapSha256 $opId
  foreach ($nc in $negCases) {
    $varsNeg = @("snapshot_b64=$($nc.B64)", "snapshot_sha256=$($nc.Sha)", 'rollback_mode=aborted')
    if ($null -ne $nc.OpId) { $varsNeg += "expected_operation_id=$($nc.OpId)" }
    $rNeg = Copy-And-RunFile $reopenPath 'iso_reopen_neg.sql' $varsNeg 'supabase_admin'
    $aclAfterNeg = Get-AclDigest
    $privAfterNeg = (Get-EffectivePrivDigest $snapB64 "post_neg_$($nc.Name)").Hash
    $errLine = ($rNeg.Output -split "`n" | Where-Object { $_ -match 'ERROR:' } | Select-Object -First 1)
    $unchanged = ($aclDigestBeforeNeg -eq $aclAfterNeg)
    $privUnchanged = ($privBeforeNeg -eq $privAfterNeg)
    Log ("NEG_SNAP_ABORTED | {0,-30} | exit={1} | expected_sqlstate={2} | acl_unchanged={3} | priv_unchanged={4} | {5}" -f $nc.Name, $rNeg.Code, $nc.ExpCode, $unchanged, $privUnchanged, $errLine)
    if ($rNeg.Code -eq 0 -or -not $unchanged -or -not $privUnchanged) {
      throw "Caso negativo $($nc.Name) (aborted) falhou: exit=$($rNeg.Code) unchanged=$unchanged privUnchanged=$privUnchanged"
    }
  }

  # F0b: Item 3.2 — Recusa explicita por concedente inassumivel (P00A6) com papel executor 'postgres'
  Log "`n--- F0b. Recusa explicita por concedente (P00A6) com executor 'postgres' ---"
  $rGrantorRefusal = Copy-And-RunFile $reopenPath 'iso_reopen_grantor_refusal.sql' @("snapshot_b64=$snapB64", "snapshot_sha256=$snapSha256", "expected_operation_id=$opId", 'rollback_mode=aborted') 'postgres'
  $aclAfterGrantorRef = Get-AclDigest
  $privAfterGrantorRef = (Get-EffectivePrivDigest $snapB64 'post_grantor_refusal').Hash
  $errGrantorRef = ($rGrantorRefusal.Output -split "`n" | Where-Object { $_ -match 'ERROR:' } | Select-Object -First 1)
  $unchangedGR = ($aclDigestBeforeNeg -eq $aclAfterGrantorRef)
  $privUnchangedGR = ($privBeforeNeg -eq $privAfterGrantorRef)
  Log ("GRANTOR_REFUSAL | executor=postgres | exit={0} | expected_sqlstate=P00A6 | acl_unchanged={1} | priv_unchanged={2} | {3}" -f $rGrantorRefusal.Code, $unchangedGR, $privUnchangedGR, $errGrantorRef)
  if ($rGrantorRefusal.Code -eq 0 -or -not $unchangedGR -or -not $privUnchangedGR -or $rGrantorRefusal.Output -notmatch 'concedente inassumível') {
    throw "Prova de recusa de concedente (Item 3.2) falhou!"
  }

  # F1: Rollback abortado (transacao unica: validacao + reabertura + comparacao + medicao pre/pos COMMIT)
  $rReopenAborted = Copy-And-RunFile $reopenPath 'iso_reopen_aborted.sql' @("snapshot_b64=$snapB64", "snapshot_sha256=$snapSha256", "expected_operation_id=$opId", 'rollback_mode=aborted') 'supabase_admin'
  Log "`n--- F1. Reabertura apos rollback ABORTADO (medicao pre-COMMIT e pos-COMMIT) ---"
  Log "REOPEN_ABORTED_CODE=$($rReopenAborted.Code)"
  ($rReopenAborted.Output -split "`n" | Where-Object { $_ -match 'NOTICE:|ERROR:|CONTEXT:|SNAPSHOT_|PRE_COMMIT_|REOPEN_' }) | ForEach-Object { Log $_ }
  if ($rReopenAborted.Code -ne 0 -or $rReopenAborted.Output -notmatch 'acl_mismatches=0') {
    throw "Secao F1 (reabertura abortada) falhou!"
  }
  $preAbortedM = [regex]::Match($rReopenAborted.Output, 'PRE_COMMIT_PRIV_MEASUREMENT mode=aborted fns=(\d+) rels=(\d+) cols=(\d+) unexpected=0 priv_hash=([0-9a-f]{32})')
  if (-not $preAbortedM.Success) { throw "F1: PRE_COMMIT_PRIV_MEASUREMENT ausente!" }
  $postAborted = Get-EffectivePrivDigest $snapB64 'post_aborted'
  Log "POST_COMMIT_ABORTED $($postAborted.Line) match_pre_commit=$($preAbortedM.Groups[4].Value -eq $postAborted.Hash)"
  if ($preAbortedM.Groups[4].Value -ne $postAborted.Hash) { throw "F1: divergencia entre medicao pre-COMMIT e pos-COMMIT!" }

  # F1b: Bloco 3.4, 3.5 e 3.6 — Exercicio real de coluna, default_acls e deteccao proposital
  Log "`n--- F1b. Bloco 3.4/3.5/3.6: Grant real de coluna, default_acls e divergencia proposital ---"
  $rPre3 = Write-And-RunSql @'
grant select (display_name) on app_private.members to authenticated;
alter default privileges for role postgres in schema app_private grant select on tables to authenticated;
'@ 'iso_pre_bloco3.sql'
  if ($rPre3.Code -ne 0) { throw "Falha ao criar grant de coluna/default_acl de teste: $($rPre3.Output)" }
  $rSus3 = Copy-And-RunFile $suspendPath 'iso_sus3.sql' @('exposed_schemas=public')
  $null = ($rSus3.Output -split "`n" | Where-Object { $_ -match 'ACL_OPERATION_ID\|' } | Select-Object -First 1) -match 'ACL_OPERATION_ID\|([0-9a-f\-]{36})'
  $opId3 = $Matches[1]
  $null = ($rSus3.Output -split "`n" | Where-Object { $_ -match 'ACL_SNAPSHOT_B64\|' } | Select-Object -First 1) -match 'ACL_SNAPSHOT_B64\|([A-Za-z0-9+/=]+)'
  $snapB64_3 = $Matches[1]
  $null = ($rSus3.Output -split "`n" | Where-Object { $_ -match 'ACL_SNAPSHOT_SHA256\|' } | Select-Object -First 1) -match 'ACL_SNAPSHOT_SHA256\|([0-9a-f]{64})'
  $snapSha_3 = $Matches[1]
  $sus3Ready = ($rSus3.Output -split "`n" | Where-Object { $_ -match 'COMMIT_READY' } | Select-Object -First 1)
  Log "BLOCO3_SUSPEND: $sus3Ready"
  if ($sus3Ready -match 'cols_revoked=0') { throw "Bloco 3.4 falhou: cols_revoked continuou 0 apesar do grant real de coluna!" }

  foreach ($inj in @('col', 'defacl')) {
    $rInj = Copy-And-RunFile $reopenPath "iso_reopen_inj_$inj.sql" @("snapshot_b64=$snapB64_3", "snapshot_sha256=$snapSha_3", "expected_operation_id=$opId3", 'rollback_mode=aborted', "test_inject_diff=$inj") 'supabase_admin'
    $injErr = ($rInj.Output -split "`n" | Where-Object { $_ -match 'ERROR:|ACL_COMPARE_DIFF' } | ForEach-Object { $_.Trim() }) -join ' | '
    Log "BLOCO3_DETECT_DIFF kind=$inj exit=$($rInj.Code) | $injErr"
    if ($rInj.Code -eq 0 -or $rInj.Output -notmatch 'ACL_COMPARE_DIFF') {
      throw "Bloco 3.6 falhou: divergencia proposital ($inj) deveria abortar a comparacao!"
    }
  }

  $rReopen3 = Copy-And-RunFile $reopenPath 'iso_reopen_3.sql' @("snapshot_b64=$snapB64_3", "snapshot_sha256=$snapSha_3", "expected_operation_id=$opId3", 'rollback_mode=aborted') 'supabase_admin'
  $reopen3Line = ($rReopen3.Output -split "`n" | Where-Object { $_ -match 'REOPEN_03[01]_OK' } | Select-Object -First 1)
  Log "BLOCO3_RESTORE_OK code=$($rReopen3.Code) | $reopen3Line"
  if ($rReopen3.Code -ne 0 -or $rReopen3.Output -notmatch 'acl_mismatches=0' -or $reopen3Line -match 'defacls_restored=0') {
    throw "Bloco 3.4/3.5 falhou na restauracao: $($rReopen3.Output)"
  }
  $rClean3 = Write-And-RunSql @'
revoke select (display_name) on app_private.members from authenticated;
alter default privileges for role postgres in schema app_private revoke select on tables from authenticated;
'@ 'iso_clean_bloco3.sql'
  if ($rClean3.Code -ne 0) { throw "Falha ao limpar grant de coluna/default_acl de teste: $($rClean3.Output)" }

  # F2: Guarda de funcao nova fora do snapshot (Parte B.4)
  Log "`n--- F2. Guarda de funcao nova fora do snapshot (Parte B.4) ---"
  $rSus2 = Copy-And-RunFile $suspendPath 'iso_sus2.sql' @('exposed_schemas=public')
  $null = ($rSus2.Output -split "`n" | Where-Object { $_ -match 'ACL_OPERATION_ID\|' } | Select-Object -First 1) -match 'ACL_OPERATION_ID\|([0-9a-f\-]{36})'
  $opId2 = $Matches[1]
  $null = ($rSus2.Output -split "`n" | Where-Object { $_ -match 'ACL_SNAPSHOT_B64\|' } | Select-Object -First 1) -match 'ACL_SNAPSHOT_B64\|([A-Za-z0-9+/=]+)'
  $snapB64_2 = $Matches[1]
  $null = ($rSus2.Output -split "`n" | Where-Object { $_ -match 'ACL_SNAPSHOT_SHA256\|' } | Select-Object -First 1) -match 'ACL_SNAPSHOT_SHA256\|([0-9a-f]{64})'
  $snapSha_2 = $Matches[1]
  Write-And-RunSql "create function public._audit_unexpected_fn() returns void language sql security definer set search_path = '' as 'select 1'; revoke all on function public._audit_unexpected_fn() from public, authenticated, anon;" 'iso_add_unexpected.sql' | Out-Null
  $rReopenUnexp = Copy-And-RunFile $reopenPath 'iso_reopen_unexp.sql' @("snapshot_b64=$snapB64_2", "snapshot_sha256=$snapSha_2", "expected_operation_id=$opId2", 'rollback_mode=aborted') 'supabase_admin'
  $chkPrivUnexp = Invoke-SqlAdmin $Database "select has_function_privilege('authenticated', 'public._audit_unexpected_fn()'::regprocedure, 'EXECUTE');"
  Log "REOPEN_UNEXPECTED_CODE=$($rReopenUnexp.Code) AUTH_HAS_EXEC_ON_NEW_FN=$($chkPrivUnexp.Output.Trim())"
  ($rReopenUnexp.Output -split "`n" | Where-Object { $_ -match 'ERROR:|REABERTURA|ACL_' }) | ForEach-Object { Log $_ }
  if ($rReopenUnexp.Code -eq 0 -or $chkPrivUnexp.Output.Trim() -ne 'f') {
    throw "Secao F2 falhou: reabertura deveria abortar diante de funcao nova fora do snapshot sem conceder EXECUTE!"
  }
  Write-And-RunSql "drop function public._audit_unexpected_fn();" 'iso_drop_unexpected.sql' | Out-Null
  $rReopenClean2 = Copy-And-RunFile $reopenPath 'iso_reopen_clean2.sql' @("snapshot_b64=$snapB64_2", "snapshot_sha256=$snapSha_2", "expected_operation_id=$opId2", 'rollback_mode=aborted') 'supabase_admin'
  if ($rReopenClean2.Code -ne 0) { throw "Reabertura limpa pos-F2 falhou!" }

  # F3: Rollback confirmado em TRANSACAO UNICA (Bloco 1: validacao + rollback + reabertura + comparacao + medicao pre/pos COMMIT)
  Log "`n--- F3. Transacao unica: validacao + rollback CONFIRMADO + reabertura + medicao pre/pos COMMIT ---"
  Reset-DisposableDb
  Copy-And-RunFile $sql026Path 'iso_026_c.sql' | Out-Null
  Copy-And-RunFile $migrPath 'iso_migr_c.sql' | Out-Null
  & docker cp $rollbackPath "${Container}:/tmp/iso_rb_body.sql" 2>&1 | Out-Null
  $rSusC = Copy-And-RunFile $suspendPath 'iso_sus_c.sql' @('exposed_schemas=public')
  $null = ($rSusC.Output -split "`n" | Where-Object { $_ -match 'ACL_OPERATION_ID\|' } | Select-Object -First 1) -match 'ACL_OPERATION_ID\|([0-9a-f\-]{36})'
  $opIdC = $Matches[1]
  $null = ($rSusC.Output -split "`n" | Where-Object { $_ -match 'ACL_SNAPSHOT_B64\|' } | Select-Object -First 1) -match 'ACL_SNAPSHOT_B64\|([A-Za-z0-9+/=]+)'
  $snapB64_C = $Matches[1]
  $null = ($rSusC.Output -split "`n" | Where-Object { $_ -match 'ACL_SNAPSHOT_SHA256\|' } | Select-Object -First 1) -match 'ACL_SNAPSHOT_SHA256\|([0-9a-f]{64})'
  $snapSha_C = $Matches[1]

  # Item 2: TODOS os 9 negativos do snapshot em modo rollback_mode=committed (atomicidade: rollback desfeito)
  Log "`n--- F3a. Item 2: Todos os 9 negativos em modo rollback_mode=committed (rollback desfeito) ---"
  $aclBeforeNegC = Get-AclDigest
  $privBeforeNegC = Get-EffectivePrivDigest $snapB64_C 'pre_neg_committed'
  $negCasesC = New-NegCases $snapB64_C $snapSha_C $opIdC
  foreach ($nc in $negCasesC) {
    $varsNegC = @("snapshot_b64=$($nc.B64)", "snapshot_sha256=$($nc.Sha)", 'rollback_mode=committed', 'rollback_include=/tmp/iso_rb_body.sql')
    if ($null -ne $nc.OpId) { $varsNegC += "expected_operation_id=$($nc.OpId)" }
    $rNegC = Copy-And-RunFile $reopenPath 'iso_reopen_neg_c.sql' $varsNegC 'supabase_admin'
    $aclAfterNegC = Get-AclDigest
    $privAfterNegC = Get-EffectivePrivDigest $snapB64_C "post_neg_c_$($nc.Name)"
    $rbIntact = if ($is154) {
      (Invoke-SqlAdmin $Database "select (to_regclass('app_private.church_liturgy_leaders') is not null and to_regprocedure('public.add_church_liturgy_leader(uuid,uuid,uuid)') is not null and to_regprocedure('public.remove_church_liturgy_leader(uuid,uuid,uuid)') is not null and to_regprocedure('public.list_church_liturgy_leaders(uuid)') is not null);").Output.Trim()
    } else {
      (Invoke-SqlAdmin $Database "select (to_regprocedure('public.update_church_member_admin(uuid,uuid,uuid,text,text,text)') is not null and exists(select 1 from information_schema.columns where table_schema='app_private' and table_name='members' and column_name='contact_email'));").Output.Trim()
    }
    $errLineC = ($rNegC.Output -split "`n" | Where-Object { $_ -match 'ERROR:' } | Select-Object -First 1)
    $unchangedC = ($aclBeforeNegC -eq $aclAfterNegC)
    $privUnchangedC = ($privBeforeNegC.Hash -eq $privAfterNegC.Hash)
    Log ("NEG_SNAP_COMMITTED | {0,-30} | exit={1} | expected_sqlstate={2} | rb_undone={3} | fns={4}->{5} | rels={6}->{7} | acl_unchanged={8} | priv_unchanged={9} | {10}" -f $nc.Name, $rNegC.Code, $nc.ExpCode, $rbIntact, $privBeforeNegC.Fns, $privAfterNegC.Fns, $privBeforeNegC.Rels, $privAfterNegC.Rels, $unchangedC, $privUnchangedC, $errLineC)
    if ($rNegC.Code -eq 0 -or $rbIntact -ne 't' -or -not $unchangedC -or -not $privUnchangedC) {
      throw "Caso negativo $($nc.Name) em modo committed falhou: exit=$($rNegC.Code) rbIntact=$rbIntact unchanged=$unchangedC privUnchanged=$privUnchangedC"
    }
  }

  # Prova Bloco 1.1: falha em (d) aborta a transacao inteira, inclusive o rollback (objeto permanece existente)
  $rSingleTxFail = Copy-And-RunFile $reopenPath 'iso_reopen_committed_fail.sql' @("snapshot_b64=$snapB64_C", "snapshot_sha256=$snapSha_C", "expected_operation_id=$opIdC", 'rollback_mode=committed', 'rollback_include=/tmp/iso_rb_body.sql', 'test_inject_diff=col') 'supabase_admin'
  $chkObjAfterFail = if ($is154) {
    (Invoke-SqlAdmin $Database "select to_regclass('app_private.church_liturgy_leaders') is not null;").Output.Trim()
  } else {
    (Invoke-SqlAdmin $Database "select exists(select 1 from information_schema.columns where table_schema='app_private' and table_name='members' and column_name='contact_email');").Output.Trim()
  }
  Log "SINGLE_TX_ABORT_TEST code=$($rSingleTxFail.Code) rollback_undone=$chkObjAfterFail"
  if ($rSingleTxFail.Code -eq 0 -or $chkObjAfterFail -ne 't') {
    throw "F3: falha em (d) deveria abortar a transacao inteira incluindo o rollback!"
  }

  $rReopenCommitted = Copy-And-RunFile $reopenPath 'iso_reopen_committed.sql' @("snapshot_b64=$snapB64_C", "snapshot_sha256=$snapSha_C", "expected_operation_id=$opIdC", 'rollback_mode=committed', 'rollback_include=/tmp/iso_rb_body.sql') 'supabase_admin'
  Log "SINGLE_TX_COMMITTED_CODE=$($rReopenCommitted.Code)"
  ($rReopenCommitted.Output -split "`n" | Where-Object { $_ -match 'NOTICE:|ERROR:|SNAPSHOT_|PRE_COMMIT_|REOPEN_' }) | ForEach-Object { Log $_ }
  if ($rReopenCommitted.Code -ne 0 -or $rReopenCommitted.Output -notmatch 'acl_mismatches=0') {
    throw "Secao F3 (transacao unica rollback confirmado) falhou!"
  }
  $preCommitM = [regex]::Match($rReopenCommitted.Output, 'PRE_COMMIT_PRIV_MEASUREMENT mode=committed fns=(\d+) rels=(\d+) cols=(\d+) unexpected=0 priv_hash=([0-9a-f]{32})')
  if (-not $preCommitM.Success) { throw "F3: PRE_COMMIT_PRIV_MEASUREMENT ausente!" }
  $postCommitted = Get-EffectivePrivDigest $snapB64_C 'post_committed'
  Log "POST_COMMIT_CONFIRMED $($postCommitted.Line) match_pre_commit=$($preCommitM.Groups[4].Value -eq $postCommitted.Hash)"
  if ($preCommitM.Groups[4].Value -ne $postCommitted.Hash) { throw "F3: divergencia entre medicao pre-COMMIT e pos-COMMIT!" }

  # F4: Parte F completa — R3a (P0001) e R3b (55P03) sobre a nova suspensao exaustiva
  Log "`n--- F4. Parte F — Rollback R3a (P0001) e R3b (55P03) sobre suspensao exaustiva ---"
  $writerFile = if ($is154) { Join-Path $RepoRoot 'docs/sql/concurrency/030_rollback_concurrency_writer.sql' } else { Join-Path $RepoRoot 'docs/sql/concurrency/031_rollback_concurrency_writer.sql' }
  $writerApp = if ($is154) { 'escala_rb_030_writer' } else { 'escala_rb_031_writer' }
  $runnerApp = if ($is154) { 'escala_rb_030_runner' } else { 'escala_rb_031_runner' }
  foreach ($rScen in @(
    @{ Name = 'R3a (espera -> P0001)'; Hold = 2; ExpCode = 3; ExpState = 'P0001' },
    @{ Name = 'R3b (timeout -> 55P03)'; Hold = 7; ExpCode = 3; ExpState = '55P03' }
  )) {
    Reset-DisposableDb
    Copy-And-RunFile $sql026Path 'iso_026_r.sql' | Out-Null
    Copy-And-RunFile $migrPath 'iso_migr_r.sql' | Out-Null

    $wContent = "select set_config('escala.hold_seconds', '$($rScen.Hold)', false);`n" + [System.IO.File]::ReadAllText($writerFile, [System.Text.Encoding]::UTF8)
    $wLocal = Join-Path $tmpDir 'iso_rb_w.sql'
    [System.IO.File]::WriteAllText($wLocal, $wContent, $utf8NoBom)
    & docker cp $wLocal "${Container}:/tmp/iso_rb_w.sql" 2>&1 | Out-Null
    & docker cp $rollbackPath "${Container}:/tmp/iso_rb_r.sql" 2>&1 | Out-Null
    $oW = Join-Path $tmpDir 'rb_w.out'; $eW = Join-Path $tmpDir 'rb_w.err'
    $oR = Join-Path $tmpDir 'rb_r.out'; $eR = Join-Path $tmpDir 'rb_r.err'
    Remove-Item $oW, $eW, $oR, $eR -ErrorAction SilentlyContinue

    # 1. Escritor ja admitido entra em voo e segura lock antes da suspensao fechar novas admissoes
    $pW = Start-Process -FilePath 'docker' -ArgumentList @('exec', $Container, 'psql', '-U', 'postgres', '-d', $Database, '-v', 'ON_ERROR_STOP=1', '-v', "hold_seconds=$($rScen.Hold)", '-f', '/tmp/iso_rb_w.sql') -NoNewWindow -PassThru -RedirectStandardOutput $oW -RedirectStandardError $eW
    $null = $pW.Handle
    $wReady = $false
    for ($i = 0; $i -lt 100; $i++) {
      if ($pW.HasExited) { break }
      if ((Test-Path $eW) -and ((Get-Content $eW -Raw) -match 'RB_WRITER_READY')) { $wReady = $true; break }
      Start-Sleep -Milliseconds 100
    }
    if (-not $wReady) { $pW.WaitForExit(10000) | Out-Null; throw "$($rScen.Name): writer nao ficou pronto: $(Get-Content $eW -Raw)" }

    # 2. Suspensao exaustiva fecha novas admissoes e captura snapshot enquanto o escritor em voo segura o lock
    $rSusR = Copy-And-RunFile $suspendPath 'iso_sus_r.sql' @('exposed_schemas=public')
    $null = ($rSusR.Output -split "`n" | Where-Object { $_ -match 'ACL_OPERATION_ID\|' } | Select-Object -First 1) -match 'ACL_OPERATION_ID\|([0-9a-f\-]{36})'
    $opIdR = $Matches[1]
    $null = ($rSusR.Output -split "`n" | Where-Object { $_ -match 'ACL_SNAPSHOT_B64\|' } | Select-Object -First 1) -match 'ACL_SNAPSHOT_B64\|([A-Za-z0-9+/=]+)'
    $sB64R = $Matches[1]
    $null = ($rSusR.Output -split "`n" | Where-Object { $_ -match 'ACL_SNAPSHOT_SHA256\|' } | Select-Object -First 1) -match 'ACL_SNAPSHOT_SHA256\|([0-9a-f]{64})'
    $sShaR = $Matches[1]

    $swRb = [System.Diagnostics.Stopwatch]::StartNew()
    $pR = Start-Process -FilePath 'docker' -ArgumentList @('exec', '-e', "PGAPPNAME=$runnerApp", $Container, 'psql', '-U', 'postgres', '-d', $Database, '-v', 'ON_ERROR_STOP=1', '-f', '/tmp/iso_rb_r.sql') -NoNewWindow -PassThru -RedirectStandardOutput $oR -RedirectStandardError $eR
    $null = $pR.Handle
    $pR.WaitForExit(30000) | Out-Null
    $swRb.Stop()
    $pW.WaitForExit(30000) | Out-Null
    $pW.Refresh(); $pR.Refresh()

    $wErr = Get-Content $eW -Raw
    $rErr = Get-Content $eR -Raw
    $hasDeadlock = ($wErr -match '40P01' -or $rErr -match '40P01')
    $hasExpState = (
      ($rScen.ExpState -eq 'P0001' -and $rErr -match 'ROLLBACK 03[01] BLOQUEADO') -or
      ($rScen.ExpState -eq '55P03' -and $rErr -match 'lock timeout')
    )
    Log ("RB_CONC | {0} | hold={1}s | writer_exit={2} | rb_exit={3} | rb_wait_ms={4} | exp_state_ok={5} | deadlock_40P01={6}" -f $rScen.Name, $rScen.Hold, $pW.ExitCode, $pR.ExitCode, $swRb.ElapsedMilliseconds, $hasExpState, $hasDeadlock)
    Log "  WRITER_ERR: $($wErr.Trim())"
    Log "  ROLLBACK_ERR: $($rErr.Trim())"
    if ($pW.ExitCode -ne 0 -or $pR.ExitCode -eq 0 -or -not $hasExpState -or $hasDeadlock) {
      throw "$($rScen.Name) falhou!"
    }
    $rReopenR = Copy-And-RunFile $reopenPath 'iso_reopen_r.sql' @("snapshot_b64=$sB64R", "snapshot_sha256=$sShaR", "expected_operation_id=$opIdR", 'rollback_mode=aborted') 'supabase_admin'
    if ($rReopenR.Code -ne 0 -or $rReopenR.Output -notmatch 'acl_mismatches=0') {
      throw "Reabertura pos-$($rScen.Name) falhou!"
    }
    Log "  REOPEN_POS_$($rScen.ExpState)=OK (acl_mismatches=0)"
  }

  # F5: Item 5.3 — Default privileges (pg_default_acl) em objetos criados apos reabertura
  Log "`n--- F5. Default privileges (pg_default_acl) em objetos criados apos reabertura ---"
  $rDefCheck = Write-And-RunSql @'
select coalesce(n.nspname, '(global)') as sch, pg_get_userbyid(d.defaclrole) as role, d.defaclobjtype, d.defaclacl::text
from pg_default_acl d
left join pg_namespace n on n.oid = d.defaclnamespace
where n.nspname in ('public', 'app_private')
order by 1, 2, 3;

begin;
create table app_private._audit_defpriv_tbl (id int);
create function app_private._audit_defpriv_fn() returns int language sql security definer set search_path = '' as 'select 1';
select
  has_table_privilege('authenticated', 'app_private._audit_defpriv_tbl', 'SELECT') as app_tbl_auth,
  has_table_privilege('anon', 'app_private._audit_defpriv_tbl', 'SELECT') as app_tbl_anon,
  has_table_privilege('public', 'app_private._audit_defpriv_tbl', 'SELECT') as app_tbl_public,
  has_function_privilege('authenticated', 'app_private._audit_defpriv_fn()', 'EXECUTE') as app_fn_auth,
  has_function_privilege('anon', 'app_private._audit_defpriv_fn()', 'EXECUTE') as app_fn_anon;
rollback;
'@ 'iso_defpriv.sql'
  Log ($rDefCheck.Output)
  if ($rDefCheck.Code -ne 0) { throw "Secao F5 falhou!" }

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
