import { describe, test } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';

const SQL_032_PATH = path.resolve('docs/sql/032_manage_church_admin_replay_auth.sql');
const REHEARSAL_032_PATH = path.resolve('docs/sql/032_rehearsal_manage_church_admin_replay_auth.sql');
const VERIFY_032_PATH = path.resolve('docs/sql/032_verify_manage_church_admin_replay_auth.sql');

describe('Issue #148 — Migração 032 (revalidação de autoridade no replay de manage_church_admin)', () => {
  test('Migração 032 preserva cabeçalho, assinatura, SECURITY DEFINER, search_path, statement_timeout, locks e ACLs', () => {
    const sql = fs.readFileSync(SQL_032_PATH, 'utf8');

    assert.match(sql, /032/);
    assert.match(sql, /#148/);
    assert.match(sql, /25\/12\/2026/);
    assert.ok(
      sql.includes('Aplicar somente no TESTE (yshmtmjqwwsjrclhaqaf) nesta sprint. Piloto fora de escopo.'),
      'Cabeçalho da migração 032 deve declarar explicitamente escopo restrito ao TESTE e piloto fora de escopo'
    );

    assert.match(sql, /create or replace function public\.manage_church_admin\(\s*p_church_id uuid,\s*p_target_member_id uuid,\s*p_action text,\s*p_command_id uuid\s*\)/i);
    assert.match(sql, /security definer/i);
    assert.match(sql, /set search_path = ''/i);
    assert.match(sql, /set statement_timeout = '10s'/i);

    assert.match(sql, /revoke all on function public\.manage_church_admin\(uuid, uuid, text, uuid\) from public, anon, service_role;/i);
    assert.match(sql, /grant execute on function public\.manage_church_admin\(uuid, uuid, text, uuid\) to authenticated;/i);
  });

  test('Migração 032 executa advisory locks -> validação de autoridade (42501) -> validação de idempotência (23505)', () => {
    const sql = fs.readFileSync(SQL_032_PATH, 'utf8');

    const posLockCmd = sql.indexOf("perform pg_catalog.pg_advisory_xact_lock(hashtext(v_uid::text), hashtext(p_command_id::text));");
    const posLockCont = sql.indexOf("perform pg_catalog.pg_advisory_xact_lock(hashtext('church_admin_continuity'), hashtext(p_church_id::text));");
    const posSelfRevokeCheck = sql.indexOf("sr.params->>'action' = 'revoke'");
    const posAuthBlock = sql.indexOf('-- 2. Validação da Autoridade do Operador Convocador');
    const pos42501 = sql.indexOf("errcode = '42501'");
    const posIdemBlock = sql.indexOf('-- 1. Validação de Idempotência');
    const posReceiptLookup = sql.indexOf('from app_private.member_permission_receipts r');
    const pos23505 = sql.indexOf("errcode = '23505'");

    assert.ok(posLockCmd > 0, 'Advisory lock de comando deve estar presente');
    assert.ok(posLockCont > posLockCmd, 'Advisory lock de continuidade deve vir após o lock de comando');
    assert.ok(posSelfRevokeCheck > posLockCont, 'Checagem de replay de saída voluntária deve vir após os advisory locks');
    assert.ok(posAuthBlock > posSelfRevokeCheck, 'Checagem de replay de saída voluntária deve vir antes do bloco de autoridade');
    assert.ok(pos42501 > posAuthBlock, 'Recusa 42501 deve pertencer ao bloco de autoridade');
    assert.ok(posIdemBlock > pos42501, 'Bloco de idempotência deve vir estritamente APÓS a validação de autoridade');
    assert.ok(posReceiptLookup > posIdemBlock, 'Consulta de recibo deve ocorrer dentro do bloco de idempotência');
    assert.ok(pos23505 > posReceiptLookup, 'Recusa 23505 deve vir após a consulta de recibo');
  });

  test('Bloco 1a (Opção A) exige titularidade, parâmetros integrais, ação revoke e vínculo ativo', () => {
    const sql = fs.readFileSync(SQL_032_PATH, 'utf8');
    const block = extractBlock1a(sql);

    // Cada predicado é verificado individualmente: a remoção de qualquer um deles deve falhar o teste
    assert.match(block, /if v_action = 'revoke' then/, 'Guarda externa do bloco 1a (somente saída voluntária) deve estar presente');
    assert.match(block, /sr\.user_id = v_uid/, 'Recibo deve pertencer ao operador da chamada');
    assert.match(block, /sr\.command_id = p_command_id/, 'Recibo deve corresponder ao mesmo command_id');
    assert.match(block, /sr\.church_id = p_church_id/, 'Recibo deve pertencer à mesma igreja');
    assert.match(block, /sr\.params = v_params/, 'Parâmetros devem ser iguais integralmente (incluindo alvo e ação)');
    assert.match(block, /sr\.params->>'action' = 'revoke'/, 'Exceção restrita à ação revoke');
    assert.match(block, /ca\.user_id = v_uid/, 'Vínculo deve ser do próprio operador');
    assert.match(block, /ca\.church_id = p_church_id/, 'Vínculo deve estar na mesma igreja');
    assert.match(block, /ca\.member_id = p_target_member_id/, 'Vínculo deve apontar para o alvo do comando');
    assert.match(block, /ca\.status = 'active'/, 'Vínculo do operador com o alvo deve estar ativo (regressão do Codex, P148-REV-OPCAO-A-01)');
  });

  test('Bloco 1a é idêntico na migração 032 e no ensaio 032 (sem deriva entre os dois)', () => {
    const sql = fs.readFileSync(SQL_032_PATH, 'utf8');
    const rehearsal = fs.readFileSync(REHEARSAL_032_PATH, 'utf8');

    assert.equal(extractBlock1a(rehearsal), extractBlock1a(sql));
  });

  test('Ensaio 032 termina em ROLLBACK (sem COMMIT) e cobre CA1 (42501), CA2 (idempotência) e CA3 (23505)', () => {
    const rehearsal = fs.readFileSync(REHEARSAL_032_PATH, 'utf8');

    assert.match(rehearsal, /^\s*begin;/im);
    assert.match(rehearsal, /rollback;\s*$/im);
    assert.equal(/\bcommit;/i.test(rehearsal), false, 'Ensaio transacional nunca pode conter COMMIT');

    assert.match(rehearsal, /CA1:/);
    assert.match(rehearsal, /'42501'/);
    assert.match(rehearsal, /CA2:/);
    assert.match(rehearsal, /v_receipt_count <> 1/);
    assert.match(rehearsal, /v_audit_count <> 1/);
    assert.match(rehearsal, /v_ca_operator_after is distinct from v_ca_operator_before/);
    assert.match(rehearsal, /v_ca_target_after is distinct from v_ca_target_before/);
    assert.match(rehearsal, /jsonb_build_object\('xmin', ca\.xmin::text, 'ctid', ca\.ctid::text\)/);
    assert.match(rehearsal, /'ctid', ca\.ctid::text/);
    assert.match(rehearsal, /CA3:/);
    assert.match(rehearsal, /'23505'/);
    assert.match(rehearsal, /CA-SAÍDA \(sucesso\)/);
    assert.match(rehearsal, /pg_temp\.r032_id\(1004\)/);
    assert.match(rehearsal, /CA-SAÍDA \(parâmetros divergentes\)/);
    assert.match(rehearsal, /CA-OUTRO ALVO/);
    assert.match(rehearsal, /pg_temp\.r032_id\(1005\)/);
    assert.match(rehearsal, /comando NOVO \(cmd 1003\) chamado por ex-administrador/i);
    assert.match(rehearsal, /v_new_cmd_receipt_count <> 0/);
    assert.match(rehearsal, /CA-SAÍDA \(outro alvo com cmd 1004\)/);
    assert.match(rehearsal, /CA-RECIBO ALHEIO/);
    assert.match(rehearsal, /CA-VÍNCULO REVOGADO/);
    assert.match(rehearsal, /pg_temp\.r032_snap/, 'Ensaio deve comparar snapshot de recibos, auditorias e vínculos');
    assert.match(rehearsal, /CA-SAÍDA \(replay\) falhou/, 'Replay da saída voluntária deve comparar snapshot');
    assert.match(rehearsal, /W1 falhou/, 'Escrita idempotente W1 (grant) deve ser verificada');
    assert.match(rehearsal, /W2 falhou/, 'Escrita idempotente W2 (revoke) deve ser verificada');
    assert.match(rehearsal, /r032_only_new_receipt\(v_snap_before, v_snap_after, pg_temp\.r032_id\(2\), pg_temp\.r032_id\(1007\)\)/, 'W1 deve verificar que só um recibo novo foi gravado e os demais recibos permanecem idênticos');
    assert.match(rehearsal, /r032_only_new_receipt\(v_snap_before, v_snap_after, pg_temp\.r032_id\(2\), pg_temp\.r032_id\(1008\)\)/, 'W2 deve verificar que só um recibo novo foi gravado e os demais recibos permanecem idênticos');
    assert.match(rehearsal, /r032_new_receipt\(v_snap_after, pg_temp\.r032_id\(2\), pg_temp\.r032_id\(1007\)\)->'result'/, 'W1 deve verificar o result do recibo novo');
    assert.match(rehearsal, /r032_new_receipt\(v_snap_after, pg_temp\.r032_id\(2\), pg_temp\.r032_id\(1008\)\)->'params'/, 'W2 deve verificar o params do recibo novo');
    assert.match(rehearsal, /r032_id\(1007\)/);
    assert.match(rehearsal, /r032_id\(1008\)/);
    assert.match(rehearsal, /CA-SAÍDA \(command_id novo, mesmos parâmetros\)/);
    assert.match(rehearsal, /pg_temp\.r032_id\(1006\)/);
    assert.match(rehearsal, /set status = 'revoked'/);
  });

  test('Verify 032 confere assinatura, SECURITY DEFINER, search_path, statement_timeout, ACLs e ordem dos blocos', () => {
    const verify = fs.readFileSync(VERIFY_032_PATH, 'utf8');

    assert.match(verify, /public\.manage_church_admin\(uuid,uuid,text,uuid\)/);
    assert.match(verify, /prosecdef/);
    assert.match(verify, /search_path=""/);
    assert.match(verify, /statement_timeout=10s/);
    assert.match(verify, /has_function_privilege\('authenticated'/);
    assert.match(verify, /has_function_privilege\('anon'/);
    assert.match(verify, /v_pos_42501 < v_pos_receipt/);
    assert.match(verify, /bloco 1a \(replay de saída voluntária\) ausente/);
    assert.match(verify, /ca\.status = ''active''/);
  });
});

function extractBlock1a(sql) {
  const start = sql.indexOf('-- 1a. Replay de saída voluntária');
  const end = sql.indexOf('-- 2. Validação da Autoridade do Operador Convocador');
  assert.ok(start > 0 && end > start, 'Bloco 1a deve estar delimitado entre o marcador 1a e o bloco 2');
  return sql.slice(start, end);
}
