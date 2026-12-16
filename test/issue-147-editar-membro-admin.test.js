import { describe, test } from 'node:test';
import assert from 'node:assert/strict';
import { build } from 'esbuild';
import React from 'react';
import TestRenderer, { act } from 'react-test-renderer';
import { pathToFileURL } from 'node:url';
import path from 'node:path';
import fs from 'node:fs';
import crypto from 'node:crypto';
import {
  countUnicodeCodePoints,
  validateAndNormalizeMemberName,
  validateMemberUpdateReceipt,
  dispatchMemberUpdate,
  isDefinitiveServerError,
} from '../src/utils/memberCommandService.js';

const CHURCH_ID = '00000000-0000-4000-8000-000000000147';
const ADMIN_UID = '00000000-0000-4000-8000-000000000010';
const MEMBER_ONE_ID = '00000000-0000-4000-8000-000000000021';
const MEMBER_TWO_ID = '00000000-0000-4000-8000-000000000022';

const cacheDir = path.resolve('node_modules/.cache');
fs.mkdirSync(cacheDir, { recursive: true });
const bundlePath = path.join(cacheDir, `issue-147-members-edit-${Date.now()}.bundle.mjs`);

if (typeof globalThis.window === 'undefined') {
  globalThis.window = {
    addEventListener: () => {},
    removeEventListener: () => {},
    sessionStorage: {
      getItem: () => null,
      setItem: () => {},
      removeItem: () => {},
      key: () => null,
      length: 0,
    },
    location: { search: '', href: 'https://teste.plataformadoreino.com/', pathname: '/' },
    history: { replaceState: () => {} },
  };
}
if (typeof globalThis.navigator === 'undefined') {
  globalThis.navigator = { onLine: true };
} else {
  Object.defineProperty(globalThis.navigator, 'onLine', { value: true, configurable: true });
}

let activeRpcHandler = async () => ({ data: [], error: null });
let activeAuthValue = {
  session: { user: { id: ADMIN_UID } },
  churchAccess: { church_id: CHURCH_ID, church_name: 'Teste A', is_admin: true, member_id: 'm-admin', display_name: 'Admin' },
  authState: 'access_granted',
  getAuthSnapshot: () => ({ userId: ADMIN_UID, churchId: CHURCH_ID }),
  getLiveChurchAccess: () => activeAuthValue.churchAccess,
};

globalThis.__ISSUE_147_MOCK__ = {
  getAuth: () => activeAuthValue,
  getSupabase: () => ({
    schema: () => ({
      rpc: (fn, params) => activeRpcHandler(fn, params),
    }),
  }),
};

await build({
  stdin: {
    contents: `export { default as MembersPage } from './src/components/MembersPage.jsx';`,
    resolveDir: process.cwd(),
    loader: 'jsx',
  },
  bundle: true,
  format: 'esm',
  platform: 'node',
  outfile: bundlePath,
  external: ['react', 'react-dom', 'lucide-react', '@supabase/supabase-js'],
  jsx: 'automatic',
  plugins: [
    {
      name: 'mock-auth-and-supabase-147',
      setup(buildObj) {
        buildObj.onResolve({ filter: /context\/AuthContext$/ }, () => ({ path: 'mock-auth', namespace: 'mock' }));
        buildObj.onResolve({ filter: /lib\/supabaseClient$/ }, () => ({ path: 'mock-supabase', namespace: 'mock' }));
        buildObj.onLoad({ filter: /^mock-auth$/, namespace: 'mock' }, () => ({
          contents: `export const useAuth = () => globalThis.__ISSUE_147_MOCK__.getAuth();`,
          loader: 'js',
        }));
        buildObj.onLoad({ filter: /^mock-supabase$/, namespace: 'mock' }, () => ({
          contents: `export const supabase = new Proxy({}, { get: (_, prop) => globalThis.__ISSUE_147_MOCK__.getSupabase()[prop] });`,
          loader: 'js',
        }));
      },
    },
  ],
});

const { MembersPage } = await import(pathToFileURL(bundlePath).href);

function makeUpdateReceipt(params) {
  return {
    data: [{
      command_id: params.p_command_id,
      action: 'update_church_member_admin',
      church_id: params.p_church_id,
      result_member_id: params.p_member_id,
      result_payload: {
        member_id: params.p_member_id,
        display_name: params.p_display_name,
        status: 'active',
        updated_at: '2026-12-15T20:20:00.000000Z',
      },
      created_at: '2026-12-15T20:20:00Z',
    }],
    error: null,
  };
}

describe('Issue #147 / #164 — Editar nome de membro somente para administrador (sem edição de e-mail)', () => {
  test('Regra de nome obrigatório alinhada com SQL: espaços/tabulação, NFD->NFC, contagem por code points Unicode (1..120), versão obrigatória e recusa 42501', async () => {
    // Casos-limite de espaços e tabulação (incluindo tabulação vertical U+000B e letra 'v' literal)
    assert.equal(validateAndNormalizeMemberName('   ').valid, false);
    assert.equal(validateAndNormalizeMemberName('\t\n\r \u00A0\uFEFF\t').valid, false);
    assert.equal(validateAndNormalizeMemberName('\u000B').valid, false);
    assert.equal(validateAndNormalizeMemberName('\u000B\u000B').valid, false);
    const trimmedTab = validateAndNormalizeMemberName('\t  Maria \u00A0\n');
    assert.equal(trimmedTab.valid, true);
    assert.equal(trimmedTab.normalizedName, 'Maria');

    // U+000B nas bordas de um nome válido -> removido
    const trimmedVtab = validateAndNormalizeMemberName('\u000BMaria Clara\u000B');
    assert.equal(trimmedVtab.valid, true);
    assert.equal(trimmedVtab.normalizedName, 'Maria Clara');

    // Letra 'v' literal nas bordas -> preservada intacta (regressão contra \v em literal E'...' do PostgreSQL)
    const literalV = validateAndNormalizeMemberName('vVivianv');
    assert.equal(literalV.valid, true);
    assert.equal(literalV.normalizedName, 'vVivianv');
    const singleV = validateAndNormalizeMemberName('v');
    assert.equal(singleV.valid, true);
    assert.equal(singleV.normalizedName, 'v');

    // 120 e 121 code points BMP
    const bmp120 = 'A'.repeat(120);
    assert.equal(validateAndNormalizeMemberName(bmp120).valid, true);
    assert.equal(validateAndNormalizeMemberName(bmp120).normalizedName, bmp120);
    assert.equal(validateAndNormalizeMemberName('A'.repeat(121)).valid, false);

    // Normalização NFD -> NFC e contagem em Unicode code points (alinhado a char_length do PostgreSQL)
    const nfd = 'Jose\u0301'; // 5 code units em NFD -> 4 code points em NFC ('José')
    const nfdCheck = validateAndNormalizeMemberName(`\t${nfd}\u00A0`);
    assert.equal(nfdCheck.valid, true);
    assert.equal(nfdCheck.normalizedName, 'José');
    assert.equal(countUnicodeCodePoints(nfdCheck.normalizedName), 4);

    // 120 code points com caracteres astrais (emojis: 240 UTF-16 code units, 120 Unicode code points) -> VÁLIDO
    const astral120 = '\u{1F600}'.repeat(120);
    assert.equal(astral120.length, 240);
    assert.equal(countUnicodeCodePoints(astral120), 120);
    assert.equal(validateAndNormalizeMemberName(astral120).valid, true);

    // 121 code points astrais -> REJEITADO
    const astral121 = '\u{1F600}'.repeat(121);
    assert.equal(validateAndNormalizeMemberName(astral121).valid, false);

    // 120 caracteres NFD que viram 120 code points em NFC -> VÁLIDO
    const nfd120 = 'e\u0301'.repeat(120);
    assert.equal(validateAndNormalizeMemberName(nfd120).valid, true);
    assert.equal(countUnicodeCodePoints(validateAndNormalizeMemberName(nfd120).normalizedName), 120);

    // Recusa 42501 definitiva
    assert.equal(isDefinitiveServerError({ code: '42501', message: 'Acesso administrativo não autorizado nesta igreja.' }), true);

    const calls = [];
    const mockSupabase = {
      schema: () => ({
        rpc: async (fn, params) => {
          calls.push({ fn, params });
          return { data: null, error: { code: '42501', message: 'Acesso administrativo não autorizado nesta igreja.' } };
        },
      }),
    };

    // Sem precondição de versão (expectedUpdatedAt) -> bloqueado antes da RPC
    const noVersion = await dispatchMemberUpdate({
      supabase: mockSupabase,
      churchId: CHURCH_ID,
      memberId: MEMBER_ONE_ID,
      displayName: 'Nome Válido',
      expectedUpdatedAt: '',
    });
    assert.equal(noVersion.success, false);
    assert.equal(calls.length, 0);

    // Nome > 120 code points -> bloqueado antes da RPC
    const tooLong = await dispatchMemberUpdate({
      supabase: mockSupabase,
      churchId: CHURCH_ID,
      memberId: MEMBER_ONE_ID,
      displayName: 'A'.repeat(121),
      expectedUpdatedAt: '2026-12-15T10:00:00.000000Z',
    });
    assert.equal(tooLong.success, false);
    assert.equal(calls.length, 0);

    // Chamada direta recusada pelo servidor com 42501 uniforme e exatamente 5 parâmetros (sem e-mail)
    const forbidden = await dispatchMemberUpdate({
      supabase: mockSupabase,
      churchId: CHURCH_ID,
      memberId: MEMBER_ONE_ID,
      displayName: '\tNome Válido\t',
      expectedUpdatedAt: '2026-12-15T10:00:00.000000Z',
      commandId: 'cmd-42501',
    });
    assert.equal(forbidden.success, false);
    assert.equal(forbidden.uncertain, false);
    assert.equal(forbidden.code, '42501');
    assert.equal(calls.length, 1);
    assert.deepEqual(
      Object.keys(calls[0].params).sort(),
      ['p_church_id', 'p_command_id', 'p_display_name', 'p_expected_updated_at', 'p_member_id']
    );
    assert.equal(calls[0].params.p_display_name, 'Nome Válido');

    // Validação do recibo canônico (sem campos de e-mail)
    assert.equal(validateMemberUpdateReceipt([], 'cmd-1', CHURCH_ID, MEMBER_ONE_ID), null);
    const validReceipt = makeUpdateReceipt({
      p_command_id: 'cmd-ok',
      p_church_id: CHURCH_ID,
      p_member_id: MEMBER_ONE_ID,
      p_display_name: 'Nome Ok',
    }).data;
    assert.ok(validateMemberUpdateReceipt(validReceipt, 'cmd-ok', CHURCH_ID, MEMBER_ONE_ID));
  });

  test('MembersPage: admin edita apenas o nome; modal e lista não exibem e-mail nem avisos de travamento; convites não são tocados', async () => {
    const rpcCalls = [];
    const invitationsDb = [
      { id: 'inv-1', member_id: MEMBER_ONE_ID, status: 'pending' },
    ];
    const invitationsSnapshotBefore = JSON.stringify(invitationsDb);
    const membersDb = [
      {
        member_id: MEMBER_ONE_ID,
        display_name: 'Membro Um',
        email: 'nao-deve-aparecer@exemplo.com',
        status: 'active',
        updated_at: '2026-12-15T10:00:00.000000Z',
        has_active_access: false,
        is_admin: false,
        is_current_user: false,
      },
      {
        member_id: MEMBER_TWO_ID,
        display_name: 'Membro Dois',
        status: 'active',
        updated_at: '2026-12-15T10:00:00.000000Z',
        has_active_access: true,
        is_admin: false,
        is_current_user: false,
      },
    ];

    activeAuthValue = {
      session: { user: { id: ADMIN_UID } },
      churchAccess: { church_id: CHURCH_ID, church_name: 'Teste A', is_admin: true, member_id: 'm-admin', display_name: 'Admin' },
      authState: 'access_granted',
      getAuthSnapshot: () => ({ userId: ADMIN_UID, churchId: CHURCH_ID }),
      getLiveChurchAccess: () => activeAuthValue.churchAccess,
    };

    activeRpcHandler = async (fn, params) => {
      rpcCalls.push({ fn, params });
      if (fn === 'list_church_members_admin') {
        return { data: [{ items: membersDb.map(m => ({ ...m })), total_count: membersDb.length }], error: null };
      }
      if (fn === 'update_church_member_admin') {
        const target = membersDb.find(m => m.member_id === params.p_member_id);
        target.display_name = params.p_display_name;
        target.updated_at = '2026-12-15T20:20:00.000000Z';
        return makeUpdateReceipt(params);
      }
      return { data: [], error: null };
    };

    let renderer;
    await act(async () => {
      renderer = TestRenderer.create(React.createElement(MembersPage, { onBack: () => {} }));
    });

    // Lista não exibe e-mail
    const initialTreeJson = JSON.stringify(renderer.toJSON());
    assert.equal(initialTreeJson.includes('nao-deve-aparecer@exemplo.com'), false, 'Lista não deve exibir e-mail do membro');

    // Abre modal de edição
    const editBtn = renderer.root.findByProps({ id: `btn-edit-member-${MEMBER_ONE_ID}` });
    await act(async () => {
      editBtn.props.onClick();
    });

    const nameInput = renderer.root.findByProps({ id: 'edit-member-name' });
    assert.ok(nameInput);
    // Modal não deve conter input de e-mail nem avisos de travamento
    assert.equal(renderer.root.findAll(n => n.props?.id === 'edit-member-email').length, 0);
    assert.equal(renderer.root.findAll(n => n.props?.id === 'notice-edit-email-locked').length, 0);
    assert.equal(renderer.root.findAll(n => n.props?.id === 'notice-edit-email-unlocked').length, 0);
    assert.equal(renderer.root.findAll(n => n.props?.id === 'badge-edit-email-locked').length, 0);

    await act(async () => {
      nameInput.props.onChange({ target: { value: '\tMembro Um Editado\t' } });
    });

    const modalForm = renderer.root.findByProps({ id: 'modal-edit-member' }).findByType('form');
    await act(async () => {
      await modalForm.props.onSubmit({ preventDefault: () => {} });
    });

    const updateCall = rpcCalls.find(c => c.fn === 'update_church_member_admin' && c.params.p_member_id === MEMBER_ONE_ID);
    assert.ok(updateCall);
    assert.deepEqual(
      Object.keys(updateCall.params).sort(),
      ['p_church_id', 'p_command_id', 'p_display_name', 'p_expected_updated_at', 'p_member_id']
    );
    assert.equal(updateCall.params.p_display_name, 'Membro Um Editado');
    assert.equal(updateCall.params.p_expected_updated_at, '2026-12-15T10:00:00.000000Z');
    assert.equal(JSON.stringify(invitationsDb), invitationsSnapshotBefore, 'Convites não podem ser alterados');

    const treeJsonAfter = JSON.stringify(renderer.toJSON());
    assert.match(treeJsonAfter, /Membro Um Editado/);
    assert.equal(treeJsonAfter.includes('nao-deve-aparecer@exemplo.com'), false);
  });

  test('MembersPage (CA3): membro comum e líder de equipe (is_admin: false) NÃO veem ação Editar', async () => {
    activeAuthValue = {
      session: { user: { id: '00000000-0000-4000-8000-000000000099' } },
      churchAccess: { church_id: CHURCH_ID, church_name: 'Teste A', is_admin: false, member_id: 'm-comum', display_name: 'Membro Comum' },
      authState: 'access_granted',
      getAuthSnapshot: () => ({ userId: '00000000-0000-4000-8000-000000000099', churchId: CHURCH_ID }),
      getLiveChurchAccess: () => activeAuthValue.churchAccess,
    };

    let renderer;
    await act(async () => {
      renderer = TestRenderer.create(React.createElement(MembersPage, { onBack: () => {} }));
    });

    const editBtns = renderer.root.findAll(n => n.type === 'button' && String(n.props?.id || '').startsWith('btn-edit-member-'));
    assert.equal(editBtns.length, 0);
    assert.match(JSON.stringify(renderer.toJSON()), /Acesso Restrito/);
  });

  test('Contrato SQL 031, verify, preflight e rehearsal (#147 / #164 — somente edição de nome)', () => {
    const sql = fs.readFileSync(path.resolve('docs/sql/031_update_church_member_admin.sql'), 'utf8');
    const verifySql = fs.readFileSync(path.resolve('docs/sql/031_verify_update_church_member_admin.sql'), 'utf8');
    const rehearsalSql = fs.readFileSync(path.resolve('docs/sql/031_rehearsal_update_church_member_admin.sql'), 'utf8');
    const preflightSql = fs.readFileSync(path.resolve('docs/sql/031_preflight_update_church_member_admin.sql'), 'utf8');

    // Assinatura de 5 argumentos + remoção defensiva de assinatura antiga de 6 argumentos
    assert.match(sql, /drop function if exists public\.update_church_member_admin\(uuid, uuid, uuid, text, text, text\);/i);
    assert.match(sql, /alter function public\.update_church_member_admin\(uuid, uuid, uuid, text, text\) owner to postgres;/i);
    assert.match(sql, /grant execute on function public\.update_church_member_admin\(uuid, uuid, uuid, text, text\) to authenticated;/i);

    // Zero escrita em auth.users e zero escrita em access_invitations
    assert.equal(/update\s+auth\.users/i.test(sql), false, 'SQL 031 não pode alterar auth.users');
    assert.equal(/(insert\s+into|update\s+(only\s+)?|delete\s+from)\s*(app_private\.)?access_invitations/i.test(sql), false, 'SQL 031 não pode alterar access_invitations');

    // Alinhamento de normalização Unicode NFC + trim incluindo tabulação vertical \u000B (sem \v) e NBSP + char_length
    assert.match(sql, /pg_catalog\.regexp_replace\(/);
    assert.match(sql, /normalize\(p_display_name, NFC\)/);
    assert.match(
      sql,
      /E'\^\[ \\t\\n\\r\\f\\u000B\\u00A0\\u1680\\u2000-\\u200A\\u2028\\u2029\\u202F\\u205F\\u3000\\uFEFF\]\+\|\[ \\t\\n\\r\\f\\u000B\\u00A0\\u1680\\u2000-\\u200A\\u2028\\u2029\\u202F\\u205F\\u3000\\uFEFF\]\+\$'/
    );
    assert.equal(/\\v/.test(sql), false, 'SQL 031 não pode usar \\v em literal E\'...\' (PostgreSQL trata \\v como letra v)');
    assert.match(sql, /char_length\(v_name_clean\) < 1 or char_length\(v_name_clean\) > 120/);

    // Paridade exata: todos os code points removidos por String.prototype.trim() em JS são exatamente os 25 da regex SQL
    const jsTrimmedCodePoints = [];
    for (let cp = 0; cp <= 0x10FFFF; cp++) {
      if (cp >= 0xD800 && cp <= 0xDFFF) continue;
      if (String.fromCodePoint(cp).trim() === '') jsTrimmedCodePoints.push(cp);
    }
    const sqlTrimmedCodePoints = [
      0x0009, 0x000A, 0x000B, 0x000C, 0x000D, 0x0020, 0x00A0, 0x1680,
      0x2000, 0x2001, 0x2002, 0x2003, 0x2004, 0x2005, 0x2006, 0x2007,
      0x2008, 0x2009, 0x200A, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000, 0xFEFF,
    ];
    assert.deepEqual(jsTrimmedCodePoints, sqlTrimmedCodePoints);

    // Locks que sustentam a autoridade + revisão monotônica + versão obrigatória
    assert.match(sql, /church_admin_continuity/);
    assert.match(sql, /from auth\.users u[\s\S]{0,350}for share;/i);
    assert.match(sql, /greatest\(clock_timestamp\(\),\s*m\.updated_at\s*\+\s*interval\s*'1 microsecond'\)/i);
    assert.match(sql, /returning m\.updated_at into v_now/i);
    assert.match(sql, /v_now <= v_target_member\.updated_at/i);
    assert.match(sql, /p_expected_updated_at text\s*\)/);
    assert.match(sql, /Precondição de versão \(p_expected_updated_at\) é obrigatória/i);
    assert.match(sql, /c_auth_err constant text := 'Acesso administrativo não autorizado nesta igreja\.'/);

    // Rehearsal: fixtures canônicas + 2 admins + 3 convites (pendente/expirado/revogado) + casos Unicode (U+000B, 'v', 120/121) + conferência no banco + chaves sem e-mail
    assert.match(rehearsalSql, /insert into app_private\.churches \(id, name, timezone, default_duration_policy, status\)/i);
    assert.match(rehearsalSql, /v_admin2_user/);
    assert.match(rehearsalSql, /granted_by_user_id/);
    assert.match(rehearsalSql, /SAME_STATEMENT_MONOTONIC_P0019_OK/);
    assert.match(rehearsalSql, /Replay após revogação/i);
    assert.match(rehearsalSql, /\\U0001F600/);
    assert.match(rehearsalSql, /\\u000B/);
    assert.match(rehearsalSql, /vVivianv/);
    assert.match(rehearsalSql, /v_persisted_name/);
    assert.match(rehearsalSql, /v_inv_pending_id/);
    assert.match(rehearsalSql, /v_inv_expired_id/);
    assert.match(rehearsalSql, /v_inv_revoked_id/);
    assert.match(rehearsalSql, /v_bad_audit_keys/);
    assert.match(rehearsalSql, /v_bad_receipt_keys/);
    assert.match(rehearsalSql, /rollback;/i);

    // Verify: 18/18 constraints (6 members + 12 church_access), assinatura 5 args, trigger monotônico, allowlist estrita, MAINTAIN, PostgREST, universo SECURITY DEFINER
    assert.match(verifySql, /raise exception 'VERIFY 031 FALHOU/i);
    assert.match(verifySql, /DELIMITAÇÃO EXPLÍCITA DE ESCOPO/i);
    assert.match(verifySql, /\('app_private\.members', 6\)/);
    assert.match(verifySql, /\('app_private\.church_access', 12\)/);
    assert.match(verifySql, /public\.update_church_member_admin\(uuid,uuid,uuid,text,text\)/);
    assert.match(verifySql, /pg_get_constraintdef/i);
    assert.match(verifySql, /church_access_revocation_time/);
    assert.match(verifySql, /members_touch_updated_at/);
    assert.match(verifySql, /v_actual_tgtype <> 19/);
    assert.match(verifySql, /v_actual_tgfoid <> v_expected_tgfoid/);
    assert.match(verifySql, /a\.grantee::regrole::text <> 'postgres'/i);
    assert.match(verifySql, /v_overload_count <> 1/i);
    assert.match(verifySql, /aclexplode\(v_proacl\)/i);
    assert.match(verifySql, /aclexplode\(v_effective_relacl\)/i);
    assert.match(verifySql, /universo SECURITY DEFINER/i);
    assert.match(verifySql, /MAINTAIN/);
    assert.match(verifySql, /pgrst\.db\\_schemas/i);

    // Preflight específico somente leitura (incluindo detecção de recibos legados de 6 argumentos)
    assert.match(preflightSql, /POS_031_ASSINATURA_5_ARGS/);
    assert.match(preflightSql, /has_monotonic_trigger_fn/);
    assert.match(preflightSql, /has_active_monotonic_trigger/);
    assert.match(preflightSql, /has_list_members_admin_rpc/);
    assert.match(preflightSql, /legacy_6arg_receipts_count/);
    assert.match(preflightSql, /legacy_6arg_receipts_warning/);
    assert.match(preflightSql, /NÃO extrapolar/i);
  });

  test('Contrato de ordem e condições de DEPLOY_PROCEDURE_031.md (#147)', () => {
    const proc = fs.readFileSync(path.resolve('docs/sql/DEPLOY_PROCEDURE_031.md'), 'utf8').replace(/\r\n/g, '\n');
    const sec1Start = proc.indexOf('## 1. Janelas e regras fixas\n');
    const sec2Start = proc.indexOf('## 2. Pré-condições\n');
    const sec3Start = proc.indexOf('## 3. Sequência\n');
    const sec4Start = proc.indexOf('## 4. Caminho de volta\n');
    const sec5Start = proc.indexOf('## 5. Risco residual\n');
    assert.ok(
      sec1Start > -1 && sec2Start > sec1Start && sec3Start > sec2Start && sec4Start > sec3Start && sec5Start > sec4Start,
      'Seções 1 a 5 devem existir em ordem'
    );
    const sec1 = proc.slice(sec1Start, sec2Start);
    const sec3 = proc.slice(sec3Start, sec4Start);
    const sec4 = proc.slice(sec4Start, sec5Start);

    // Descrição funcional atualizada (Issue #147 / #164 — 5 args e SHA-256 da 031)
    const sql031 = fs.readFileSync(path.resolve('docs/sql/031_update_church_member_admin.sql'), 'utf8').replace(/\r\n/g, '\n');
    const sql031Sha = crypto.createHash('sha256').update(sql031, 'utf8').digest('hex');
    assert.ok(proc.includes(sql031Sha), 'DEPLOY_PROCEDURE_031.md deve registrar o SHA-256 exato de docs/sql/031_update_church_member_admin.sql');
    assert.match(proc, /public\.update_church_member_admin\(uuid, uuid, uuid, text, text\)/);
    assert.match(proc, /Condição de instalação inicial \(ausência de recibos legados da assinatura de 6 argumentos\)/);
    assert.match(proc, /legacy_6arg_receipts_count = 0/);

    const expectedSec1 = [
      '## 1. Janelas e regras fixas',
      '',
      '- **Janela A (equalização do banco, sem front):** sábado **26/12/2026**, sem deploy de front-end:',
      '  - A `030` começa às **10:30**.',
      '  - A `031` só começa após o `verify` da `030` aprovado e após o dump manual da `031`, e precisa estar concluída até **11:00**.',
      '  - Se a `031` não puder ser concluída até **11:00**, ela **não** é aplicada naquele dia e fica reagendada (`[reagendamento da 031 a registrar pelo operador]`).',
      '- **Janela B (deploy do front-end, banco já na versão nova):** segunda-feira **28/12/2026 às 19:00**, deploy normal do front-end.',
      '- **Regras fixas:**',
      '  - A `030` e a `031` **nunca** entram na mesma janela. Se uma das duas falhar, a outra não entra.',
      '  - A Janela A da `030` acontece primeiro; a Janela A da `031` só começa depois que a da `030` estiver aprovada (com `verify` da `030` aprovado) e após o dump manual da `031`, respeitando o limite das **11:00**.',
      '  - As duas Janelas A ocorrem antes da Janela B.',
      '  - Cada Janela A tem seu próprio dump manual (`pg_dump` em formato custom) executado antes de qualquer escrita, com SHA-256 registrado fora do repositório, apenas como seguro extra (sem garantia de retorno ao estado anterior).',
      '  - A Janela B só começa com as duas Janelas A aprovadas.',
      '  - O caminho de volta segue estritamente a Seção 4 (desfazimento automático antes do `COMMIT` e correção para frente após `COMMIT`, sem restauração de banco).',
    ].join('\n');
    assert.ok(sec1.includes(expectedSec1), 'Seção 1 deve corresponder exatamente ao texto aprovado');

    const expectedStep2 = [
      '  2. **Conferência da 026 e aplicação exclusiva da 031** *(evidência: `026 confirmado aplicado no piloto em 2026-12-13 por consulta de leitura`)*:',
      '     - a) Conferir no alvo que a `026` está presente com resolução positiva das duas assinaturas usando `to_regprocedure`:',
      '       ```sql',
      '       select',
      '         to_regprocedure(\'public.update_event_item(uuid,uuid,uuid,uuid,text,integer,integer,uuid,uuid,timestamptz)\') as update_event_item,',
      '         to_regprocedure(\'public.remove_event_item(uuid,uuid,uuid,uuid,timestamptz)\') as remove_event_item;',
      '       ```',
      '       - Esperado: as duas colunas não nulas. Se qualquer uma for nula, parar sem alterar nada. Se a consulta falhar, parar sem alterar nada (a `026` deve ser tratada em janela separada, fora do escopo deste procedimento).',
      '     - b) **Execução única (checagem + aplicação) pelo `psql` na máquina do operador via runner `docs/sql/run_031.sql`:** executar a partir da **raiz do checkout revisado**, usando uma única invocação do `psql` exclusivamente com a **conexão direta ao banco** (`db.<ref>.supabase.co`, porta `5432`) que se encerra ao fim do comando, sem `SET ROLE` nem `SET search_path` fora do runner. Pooler, em qualquer modo (sessão ou transação, nem porta `6543`), é **proibido** para este procedimento, porque checagem e aplicação precisam estar na mesma sessão PostgreSQL. Usar `<conexão>` sem credenciais no texto; o editor SQL do Supabase fica **proibido** para aplicar a migração; não executar a `026` nem a `030`, e o sucesso da `031` **não** libera a `030` na mesma janela:',
      '       ```bash',
      '       psql "<conexão>" -v ON_ERROR_STOP=1 -f docs/sql/run_031.sql',
      '       ```',
      '       - Conteúdo esperado de `docs/sql/run_031.sql` (arquivo de procedimento, sem credenciais nem dados): `\\set ON_ERROR_STOP on`, bloco `DO $$ ... $$` que valida `current_user = \'postgres\'` e `search_path` (incluindo `public` e sem `auth`), abortando com `RAISE EXCEPTION` antes de qualquer alteração caso divergente, seguido de `\\ir 031_update_church_member_admin.sql` (caminho relativo ao próprio runner).',
      '       - A migração mantém seus próprios `BEGIN` e `COMMIT` (sem `--single-transaction`): uma falha antes do `COMMIT` interrompe o arquivo e o encerramento da conexão descarta a transação não confirmada; nenhum SQL é executado depois do `COMMIT` na mesma invocação.',
      '     - c) **Conferir o código de saída do `psql` antes de rodar o `verify`:** no PowerShell (Windows), executar `echo $LASTEXITCODE` imediatamente após o `psql` e confirmar `0`; no Bash/sh (Linux/macOS), executar `echo $?` e confirmar `0`. Se o código de saída for diferente de `0` (erro), **não** rodar o `verify`, **não** rodar nenhum outro SQL e seguir a Seção 4.',
    ].join('\n');
    assert.ok(sec3.includes(expectedStep2), 'Etapa 2 da Janela A deve corresponder exatamente ao texto aprovado');

    const expectedSec4 = [
      '## 4. Caminho de volta',
      '',
      '- **(a) Parada por pré-condição antes de qualquer alteração no banco** (por exemplo, falta de confirmação da product owner sobre sessões ativas, atividade recente no banco, horário incompatível com conclusão até **11:00**, `026` ausente ou divergente, ou `search_path` incompatível): encerra a tentativa sem alteração no banco e **sem** restauração (e registra o reagendamento da `031` quando aplicável).',
      '- **(b) Falha ou problema descoberto no banco após o início da execução nas Janelas A:**',
      '  - **Antes do `COMMIT`:** a migração executa em transação única (`BEGIN`/`COMMIT`); se a falha ocorrer antes do `COMMIT`, a transação é desfeita automaticamente, sem nenhuma ação adicional de restauração.',
      '  - **Perda de conexão ou resultado indefinido no `COMMIT` (inconclusivo):** o operador **não executa nenhum SQL** — nem de correção, nem de conferência — até obter **autorização explícita da product owner**. A leitura do estado, quando autorizada, é **somente leitura** e feita por ação autorizada. A decisão entre nova migração e reversão vem **depois** da identificação do estado, da revisão da mudança proposta e de autorização específica para executá-la.',
      '  - **Depois do `COMMIT` confirmado:** a correção é para frente — nova migração revisada ou script de reversão, decidido caso a caso após revisão e autorização específica. **Não** há restauração de banco como caminho de volta.',
      '  - O dump manual (`pg_dump`) realizado antes de cada janela, com SHA-256 registrado fora do repositório, permanece apenas como seguro extra; este procedimento não afirma que o dump garante o estado anterior.',
      '  - Caso o front-end novo já esteja publicado e incompatível, reverter o front-end para o último build conhecido (`7101b9a`).',
      '- **(c) Falha ou reprovação na Janela B (deploy do front-end):** reimplantar o último build de produção conhecido (commit `7101b9a`) e confirmar. **Não** há restauração de banco, porque a Janela B não altera o banco.',
    ].join('\n');
    assert.ok(sec4.includes(expectedSec4), 'Seção 4 deve corresponder exatamente ao texto aprovado');

    const posJanelaA = sec3.indexOf('### Janela A — Equalização do banco (sem deploy de front)');
    const posPrecondA = sec3.indexOf('Confirmar pré-condições (`verify` da `030` aprovado, horário compatível com conclusão até **11:00**, confirmação da product owner sobre ausência de outras sessões ativas na base piloto, checagem de atividade recente sem atividade, DDL congelado e dump manual da `031` concluído com SHA-256 registrado fora do repositório).');
    const pos026Check = sec3.indexOf('to_regprocedure(\'public.update_event_item(uuid,uuid,uuid,uuid,text,integer,integer,uuid,uuid,timestamptz)\')');
    const posApply031 = sec3.indexOf('psql "<conexão>" -v ON_ERROR_STOP=1 -f docs/sql/run_031.sql');
    const posVerify = sec3.indexOf('Somente após confirmar código de saída `0` do `psql`, rodar `docs/sql/031_verify_update_church_member_admin.sql`');
    const posJanelaB = sec3.indexOf('### Janela B — Deploy do front-end (banco já na versão nova)');
    const posFront = sec3.indexOf('Fazer o deploy normal do front-end novo correspondente.');
    const posFunc = sec3.indexOf('Executar a verificação funcional imediatamente depois, pela product owner com a própria conta (`authenticated`)');
    assert.ok(
      posJanelaA > -1 && posPrecondA > posJanelaA && pos026Check > posPrecondA && posApply031 > pos026Check && posVerify > posApply031 && posJanelaB > posVerify && posFront > posJanelaB && posFunc > posFront,
      'Seção 3 deve preservar a ordem completa da Janela A e da Janela B'
    );

    assert.equal(sec3.includes('docs/sql/030_church_liturgy_leaders.sql'), false, 'Seção 3 do 031 não pode conter o script da 030');

    const expectedInterWindowState = '- **Estado autorizado entre as janelas:** banco na versão nova e front antigo no ar, com compatibilidade verificada por leitura estática do front (`list_church_members_admin` mantém assinatura e retorno, e as chamadas em `MembersPage.jsx` e `TeamsPage.jsx` seguem válidas), ficando a verificação funcional com o front antigo marcada como pendente. A `030` permanece instalada durante a Janela A da `031`, mantendo-se vigente a restrição de eventos definida em `docs/sql/DEPLOY_PROCEDURE_030.md`.';
    assert.ok(sec3.includes(expectedInterWindowState), 'Estado autorizado entre as janelas da 031 deve corresponder ao texto aprovado');
    assert.equal(proc.includes('P0020'), false, 'DEPLOY_PROCEDURE_031.md não deve mencionar P0020');

    const rolePredicate = "if v_user <> 'postgres' then";
    const roleRaise = "raise exception 'Papel executor inesperado: current_user=% (esperado: postgres). Abortando antes de qualquer alteracao.', v_user;";
    const searchPathPredicate = "if 'auth' = any(current_schemas(false)) or not ('public' = any(current_schemas(false))) then";
    const searchPathRaise = "raise exception 'search_path incompativel na conexao executora: search_path=% (esperado: incluir public e nao incluir auth). Abortando antes de qualquer alteracao.', v_search_path;";
    const includeLine = '\\ir 031_update_church_member_admin.sql';
    const hasValidRunnerGuards = (text) => {
      const posOnErrorStop = text.indexOf('\\set ON_ERROR_STOP on');
      const posRolePred = text.indexOf(rolePredicate);
      const posRoleRaise = text.indexOf(roleRaise);
      const posSpPred = text.indexOf(searchPathPredicate);
      const posSpRaise = text.indexOf(searchPathRaise);
      const posInclude = text.indexOf(includeLine);
      if (
        posOnErrorStop === -1 ||
        posRolePred <= posOnErrorStop ||
        posRoleRaise <= posRolePred ||
        posSpPred <= posRoleRaise ||
        posSpRaise <= posSpPred ||
        posInclude <= posSpRaise
      ) {
        return false;
      }
      return text.slice(posInclude + includeLine.length).trim() === '';
    };
    const runner031 = fs.readFileSync(path.resolve('docs/sql/run_031.sql'), 'utf8').replace(/\r\n/g, '\n');
    assert.equal(hasValidRunnerGuards(runner031), true);
    assert.equal(hasValidRunnerGuards(runner031.replace(rolePredicate, 'if false then')), false);
    assert.equal(hasValidRunnerGuards(runner031.replace(searchPathPredicate, 'if false then')), false);
    assert.equal(sec3.includes('psql "<conexão>" --single-transaction'), false);
  });

  test('Ordem estrita Janela A antes da Janela B em DEPLOY_PROCEDURE_031.md (#147)', () => {
    const hasJanelaABeforeB = (text) => {
      const idxA = text.indexOf('### Janela A');
      const idxB = text.indexOf('### Janela B');
      return idxA > -1 && idxB > -1 && idxA < idxB;
    };
    const proc = fs.readFileSync(path.resolve('docs/sql/DEPLOY_PROCEDURE_031.md'), 'utf8');
    assert.equal(hasJanelaABeforeB(proc), true);
    assert.equal(hasJanelaABeforeB('### Janela B\n...\n### Janela A\n'), false);
  });

  test('Ordem das duas Janelas A (030 antes da 031) e Janela B depois na Seção 1 de DEPLOY_PROCEDURE_031.md (#147)', () => {
    const hasValidWindowOrder = (sec1Text) => {
      const idxA030 = sec1Text.indexOf('A Janela A da `030`');
      const idxA031 = sec1Text.indexOf('a Janela A da `031`');
      const idxB = sec1Text.indexOf('A Janela B só começa com as duas Janelas A aprovadas.');
      return idxA030 > -1 && idxA031 > idxA030 && idxB > idxA031;
    };
    const proc = fs.readFileSync(path.resolve('docs/sql/DEPLOY_PROCEDURE_031.md'), 'utf8').replace(/\r\n/g, '\n');
    const sec1 = proc.slice(proc.indexOf('## 1. Janelas e regras fixas\n'), proc.indexOf('## 2. Pré-condições\n'));
    assert.equal(hasValidWindowOrder(sec1), true);
    assert.equal(
      hasValidWindowOrder('a Janela A da `031` ... A Janela A da `030` ... A Janela B só começa com as duas Janelas A aprovadas.'),
      false
    );
    assert.equal(
      hasValidWindowOrder('A Janela B só começa com as duas Janelas A aprovadas. ... A Janela A da `030` ... a Janela A da `031`'),
      false
    );
  });

  // Verificação integral por SHA-256 do procedimento, runner e migração 031 (#147 / #164)
  test('Integridade SHA-256 dos arquivos DEPLOY_PROCEDURE_031.md, run_031.sql e 031_update_church_member_admin.sql (#147)', () => {
    const APPROVED_PROCEDURE_SHA256 = 'd9e958dca52adbd6209c49d9ed48e0c684ba74b6eecec3dc9d176f8179cbabec';
    const APPROVED_RUNNER_SHA256 = 'ee8f70e9e8d23579c2de436fdd2b60fdf987e8fcea2ad1706d761c5cf3a9deb2';
    const APPROVED_SQL_SHA256 = 'f2ed8d9d5906b0976e19587a79aaa5ac0c36c76201e2846158407e53d8786cab';
    const sha256 = (text) => crypto.createHash('sha256').update(text.replace(/\r\n/g, '\n'), 'utf8').digest('hex');

    const proc = fs.readFileSync(path.resolve('docs/sql/DEPLOY_PROCEDURE_031.md'), 'utf8');
    assert.equal(
      sha256(proc),
      APPROVED_PROCEDURE_SHA256,
      'DEPLOY_PROCEDURE_031.md diverge do hash SHA-256 registrado'
    );
    const runner = fs.readFileSync(path.resolve('docs/sql/run_031.sql'), 'utf8');
    assert.equal(
      sha256(runner),
      APPROVED_RUNNER_SHA256,
      'docs/sql/run_031.sql diverge do hash SHA-256 registrado'
    );
    const sql031 = fs.readFileSync(path.resolve('docs/sql/031_update_church_member_admin.sql'), 'utf8');
    assert.equal(
      sha256(sql031),
      APPROVED_SQL_SHA256,
      'docs/sql/031_update_church_member_admin.sql diverge do hash SHA-256 registrado'
    );
  });
});
