import { describe, test } from 'node:test';
import assert from 'node:assert/strict';
import { build } from 'esbuild';
import React from 'react';
import TestRenderer, { act } from 'react-test-renderer';
import { pathToFileURL } from 'node:url';
import path from 'node:path';
import fs from 'node:fs';
import {
  validateMemberEmail,
  validateMemberUpdateReceipt,
  dispatchMemberUpdate,
  isDefinitiveServerError,
} from '../src/utils/memberCommandService.js';

const CHURCH_ID = '00000000-0000-4000-8000-000000000147';
const ADMIN_UID = '00000000-0000-4000-8000-000000000010';
const MEMBER_UNVALIDATED_ID = '00000000-0000-4000-8000-000000000021';
const MEMBER_VALIDATED_ID = '00000000-0000-4000-8000-000000000022';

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

// Recibo canônico SEM e-mail em texto puro (Achado #9 Codex)
function makeUpdateReceipt(params, isValidated = false) {
  return {
    data: [{
      command_id: params.p_command_id,
      action: 'update_church_member_admin',
      church_id: params.p_church_id,
      result_member_id: params.p_member_id,
      result_payload: {
        member_id: params.p_member_id,
        display_name: params.p_display_name,
        email_changed: Boolean(params.p_email),
        pending_invitations_updated: params.p_email ? 1 : 0,
        email_locked: isValidated,
        status: 'active',
        updated_at: '2026-12-12T20:20:00.000000Z',
      },
      created_at: '2026-12-12T20:20:00Z',
    }],
    error: null,
  };
}

describe('Issue #147 — Editar dados de membro somente para administrador (pós-revisão Codex)', () => {
  test('Validações puras: e-mail em branco = sem alteração, versão obrigatória, recibo sem e-mail puro, erros 42501/P0026 e limite de 120 caracteres', async () => {
    const blankEmail = validateMemberEmail('   ');
    assert.equal(blankEmail.valid, true);
    assert.equal(blankEmail.normalized, null);
    assert.equal(blankEmail.unchanged, true);
    assert.equal(validateMemberEmail('  Teste.User@Exemplo.COM  ').normalized, 'teste.user@exemplo.com');
    assert.equal(validateMemberEmail('email-invalido').valid, false);

    assert.equal(isDefinitiveServerError({ code: '42501', message: 'Acesso administrativo não autorizado nesta igreja.' }), true);
    assert.equal(isDefinitiveServerError({ code: 'P0026', message: 'E-mail travado após resgate do convite' }), true);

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
      memberId: MEMBER_UNVALIDATED_ID,
      displayName: 'Nome Válido',
      expectedUpdatedAt: '',
    });
    assert.equal(noVersion.success, false);
    assert.equal(calls.length, 0);

    // Nome > 120 caracteres -> bloqueado antes da RPC
    const tooLong = await dispatchMemberUpdate({
      supabase: mockSupabase,
      churchId: CHURCH_ID,
      memberId: MEMBER_UNVALIDATED_ID,
      displayName: 'A'.repeat(121),
      expectedUpdatedAt: '2026-12-12T10:00:00.000000Z',
    });
    assert.equal(tooLong.success, false);
    assert.equal(calls.length, 0);

    // Chamada direta recusada pelo servidor com 42501 uniforme
    const forbidden = await dispatchMemberUpdate({
      supabase: mockSupabase,
      churchId: CHURCH_ID,
      memberId: MEMBER_UNVALIDATED_ID,
      displayName: 'Nome Válido',
      email: 'novo@exemplo.com',
      expectedUpdatedAt: '2026-12-12T10:00:00.000000Z',
      commandId: 'cmd-42501',
    });
    assert.equal(forbidden.success, false);
    assert.equal(forbidden.uncertain, false);
    assert.equal(forbidden.code, '42501');
    assert.equal(calls.length, 1);

    // Recibo sem updated_at ou email_changed é rejeitado
    assert.equal(validateMemberUpdateReceipt([], 'cmd-1', CHURCH_ID, MEMBER_UNVALIDATED_ID), null);
  });

  test('MembersPage: admin edita nome e e-mail pré-resgate (recarregando lista autorizada); e-mail em branco envia null; membro resgatado trava e-mail e avisa sobre não herdar histórico e liderança em evento aberto', async () => {
    const rpcCalls = [];
    const membersDb = [
      {
        member_id: MEMBER_UNVALIDATED_ID,
        display_name: 'Membro Pendente',
        email: 'antigo@exemplo.com',
        status: 'active',
        updated_at: '2026-12-12T10:00:00.000000Z',
        is_validated: false,
        email_locked: false,
        has_redeemed_invitation: false,
        has_active_access: false,
        is_admin: false,
        is_current_user: false,
      },
      {
        member_id: MEMBER_VALIDATED_ID,
        display_name: 'Membro Resgatado',
        email: 'resgatado@exemplo.com',
        status: 'active',
        updated_at: '2026-12-12T10:00:00.000000Z',
        is_validated: true,
        email_locked: true,
        has_redeemed_invitation: true,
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
        if (!target.email_locked && params.p_email !== null) {
          target.email = params.p_email;
        }
        target.updated_at = '2026-12-12T20:20:00.000000Z';
        return makeUpdateReceipt(params, target.email_locked);
      }
      return { data: [], error: null };
    };

    let renderer;
    await act(async () => {
      renderer = TestRenderer.create(React.createElement(MembersPage, { onBack: () => {} }));
    });

    // 1. Admin edita nome e e-mail do membro não resgatado
    const editBtnPending = renderer.root.findByProps({ id: `btn-edit-member-${MEMBER_UNVALIDATED_ID}` });
    await act(async () => {
      editBtnPending.props.onClick();
    });

    const nameInput = renderer.root.findByProps({ id: 'edit-member-name' });
    const emailInput = renderer.root.findByProps({ id: 'edit-member-email' });
    assert.equal(emailInput.props.disabled, false);
    assert.match(JSON.stringify(renderer.root.findByProps({ id: 'notice-edit-email-unlocked' }).children), /em branco/i);

    await act(async () => {
      nameInput.props.onChange({ target: { value: 'Membro Pendente Editado' } });
      emailInput.props.onChange({ target: { value: 'novo.pendente@exemplo.com' } });
    });

    const modalForm = renderer.root.findByProps({ id: 'modal-edit-member' }).findByType('form');
    await act(async () => {
      await modalForm.props.onSubmit({ preventDefault: () => {} });
    });

    const updateCall = rpcCalls.find(c => c.fn === 'update_church_member_admin' && c.params.p_member_id === MEMBER_UNVALIDATED_ID);
    assert.ok(updateCall);
    assert.equal(updateCall.params.p_display_name, 'Membro Pendente Editado');
    assert.equal(updateCall.params.p_email, 'novo.pendente@exemplo.com');
    assert.equal(updateCall.params.p_expected_updated_at, '2026-12-12T10:00:00.000000Z');

    const treeJson = JSON.stringify(renderer.toJSON());
    assert.match(treeJson, /Membro Pendente Editado/);
    assert.match(treeJson, /novo\.pendente@exemplo\.com/);

    // 2. Membro com convite resgatado: e-mail travado + aviso explícito de histórico não herdado + evento aberto
    const editBtnValidated = renderer.root.findByProps({ id: `btn-edit-member-${MEMBER_VALIDATED_ID}` });
    await act(async () => {
      editBtnValidated.props.onClick();
    });

    const lockedEmailInput = renderer.root.findByProps({ id: 'edit-member-email' });
    assert.equal(lockedEmailInput.props.disabled, true);
    const lockedTreeText = JSON.stringify(renderer.toJSON());
    assert.match(lockedTreeText, /não herda o histórico/i);
    assert.match(lockedTreeText, /líder de liturgia/i);
    assert.match(lockedTreeText, /remova-o do evento antes/i);

    // Salva apenas o nome do membro resgatado -> envia p_email: null ("sem alteração")
    const lockedNameInput = renderer.root.findByProps({ id: 'edit-member-name' });
    await act(async () => {
      lockedNameInput.props.onChange({ target: { value: 'Membro Resgatado Renomeado' } });
    });
    const modalForm2 = renderer.root.findByProps({ id: 'modal-edit-member' }).findByType('form');
    await act(async () => {
      await modalForm2.props.onSubmit({ preventDefault: () => {} });
    });
    const updateValidatedCall = rpcCalls.find(c => c.fn === 'update_church_member_admin' && c.params.p_member_id === MEMBER_VALIDATED_ID);
    assert.ok(updateValidatedCall);
    assert.equal(updateValidatedCall.params.p_email, null, 'Membro travado deve enviar p_email null (sem alteração)');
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

  test('Contrato SQL 031, verify, rollback, rehearsal, preflight e concorrência (#147 pós-revisão Codex 2ª rodada)', () => {
    const sql = fs.readFileSync(path.resolve('docs/sql/031_update_church_member_admin.sql'), 'utf8');
    const verifySql = fs.readFileSync(path.resolve('docs/sql/031_verify_update_church_member_admin.sql'), 'utf8');
    const rollbackSql = fs.readFileSync(path.resolve('docs/sql/031_rollback_update_church_member_admin.sql'), 'utf8');
    const rehearsalSql = fs.readFileSync(path.resolve('docs/sql/031_rehearsal_update_church_member_admin.sql'), 'utf8');
    const preflightSql = fs.readFileSync(path.resolve('docs/sql/031_preflight_update_church_member_admin.sql'), 'utf8');
    const concGuide = fs.readFileSync(path.resolve('docs/sql/concurrency/031_concurrency_rehearsal_guide.md'), 'utf8');
    const concA = fs.readFileSync(path.resolve('docs/sql/concurrency/031_concurrency_session_a.sql'), 'utf8');
    const concB = fs.readFileSync(path.resolve('docs/sql/concurrency/031_concurrency_session_b.sql'), 'utf8');
    const rbWriter = fs.readFileSync(path.resolve('docs/sql/concurrency/031_rollback_concurrency_writer.sql'), 'utf8');
    const admSuspend = fs.readFileSync(path.resolve('docs/sql/concurrency/031_rollback_admission_suspend.sql'), 'utf8');
    const admReopen = fs.readFileSync(path.resolve('docs/sql/concurrency/031_rollback_admission_reopen.sql'), 'utf8');
    const invIssueA = fs.readFileSync(path.resolve('docs/sql/concurrency/031_concurrency_invite_issue_a.sql'), 'utf8');
    const invIssueB = fs.readFileSync(path.resolve('docs/sql/concurrency/031_concurrency_invite_issue_b.sql'), 'utf8');
    const invReissueA = fs.readFileSync(path.resolve('docs/sql/concurrency/031_concurrency_invite_reissue_a.sql'), 'utf8');
    const invReissueB = fs.readFileSync(path.resolve('docs/sql/concurrency/031_concurrency_invite_reissue_b.sql'), 'utf8');
    const invRedeemA = fs.readFileSync(path.resolve('docs/sql/concurrency/031_concurrency_invite_redeem_a.sql'), 'utf8');
    const invRedeemB = fs.readFileSync(path.resolve('docs/sql/concurrency/031_concurrency_invite_redeem_b.sql'), 'utf8');

    // Achado #1 (2ª rodada): ZERO UPDATE auth.users + predicado unificado 5 condições em listagem e mutação
    assert.equal(/update\s+auth\.users/i.test(sql), false, 'SQL 031 não pode alterar auth.users');
    assert.match(sql, /redeemed_at is not null/i);
    assert.match(sql, /errcode = 'P0026'/i);
    const listSection = sql.slice(sql.indexOf('create or replace function public.list_church_members_admin'), sql.indexOf('create or replace function public.update_church_member_admin'));
    const mutSection = sql.slice(sql.indexOf('create or replace function public.update_church_member_admin'));
    assert.match(listSection, /ai\.recipient_email[\s\S]*auth\.users/i, 'list_church_members_admin deve verificar recipient_email de convite pendente em auth.users');
    assert.match(listSection, /m\.contact_email[\s\S]*ai\.recipient_email/i, 'list_church_members_admin deve verificar divergência contact_email vs recipient_email');
    assert.match(mutSection, /ai\.recipient_email[\s\S]*auth\.users/i, 'update_church_member_admin deve verificar recipient_email de convite pendente em auth.users');
    assert.match(mutSection, /v_target_member\.contact_email[\s\S]*ai\.recipient_email/i, 'update_church_member_admin deve verificar divergência contact_email vs recipient_email');

    // Achado #2 (3ª/4ª rodada): ordem física alinhada à SQL 028 + revisão monotônica independente de statement_timestamp()
    assert.match(sql, /church_admin_continuity/);
    assert.match(sql, /escala_elegibilidade_email:/);
    assert.match(sql, /escala_elegibilidade_usuario:/);
    assert.match(sql, /ORDEM FÍSICA GLOBAL DE LOCKS/i);
    assert.match(sql, /JUSTIFICATIVA DE COMPATIBILIDADE DE LOCKS COM O RESGATE DA SQL 028/i);
    const authSharePos = mutSection.search(/from auth\.users u[\s\S]{0,350}for share;/i);
    const emailAdvPos = mutSection.indexOf("escala_elegibilidade_email:");
    assert.ok(authSharePos > -1 && emailAdvPos > -1 && authSharePos < emailAdvPos, 'auth.users FOR SHARE deve preceder advisories de e-mail/usuário (alinhado à SQL 028)');
    assert.match(mutSection, /greatest\(clock_timestamp\(\),\s*m\.updated_at\s*\+\s*interval\s*'1 microsecond'\)/i);
    assert.match(mutSection, /returning m\.updated_at into v_now/i);
    assert.match(mutSection, /v_now <= v_target_member\.updated_at/i);

    // Revisão pós-7ª rodada — Opção A exaustiva: suspende 100% do universo SECURITY DEFINER + snapshot/restauração exata por aclexplode
    assert.match(admSuspend, /p\.prosecdef = true/);
    assert.match(admSuspend, /PUBLIC_PRECHECK_OK/);
    assert.match(admSuspend, /ACL_OPERATION_ID/);
    assert.match(admSuspend, /OPERATION_ID_ANCHOR/);
    assert.match(admSuspend, /ACL_SNAPSHOT_B64/);
    assert.match(admSuspend, /MAINTAIN/);
    assert.match(admSuspend, /not like '\\_audit\\_\%' escape '\\'/i);
    assert.match(admSuspend, /to_regprocedure\(v_fn\.full_sig\)/);
    assert.match(admSuspend, /from authenticated, anon, public/i);
    assert.match(admSuspend, /revoke all on table %s from authenticated, anon, public/i);
    assert.match(admSuspend, /revoke all on sequence %s from authenticated, anon, public/i);
    assert.match(admSuspend, /VERIFY JANELA 031 FALHOU/);
    assert.match(admSuspend, /service_role/i);
    assert.match(admReopen, /snapshot_b64/);
    assert.match(admReopen, /expected_operation_id/);
    assert.match(admReopen, /P00A4/);
    assert.match(admReopen, /P00A5/);
    assert.match(admReopen, /P00A6/);
    assert.match(admReopen, /PRE_COMMIT_PRIV_MEASUREMENT/);
    assert.match(admReopen, /aclexplode/);
    assert.match(admReopen, /ACL_COMPARE/);
    assert.match(admReopen, /REOPEN_031_OK/);
    assert.equal(/grant execute on function/i.test(rollbackSql), false);
    assert.equal(/reactivate_church_member/i.test(admSuspend), false);
    assert.equal(/reactivate_church_member/i.test(concGuide), false);
    assert.equal(/decide_access_request\([^)]*text,\s*text\)/i.test(concGuide), false);
    assert.match(rollbackSql, /begin isolation level read committed;/i);
    assert.match(rollbackSql, /transaction_isolation'\) <> 'read committed'/i);
    assert.match(rollbackSql, /BARREIRA DE ADMISSÃO/i);
    assert.match(rollbackSql, /to_regprocedure\(v_sig\) is null/i);
    assert.match(rollbackSql, /revoke execute on function public\.update_church_member_admin/i);
    const lockPos = rollbackSql.search(/lock table app_private\.members in access exclusive mode/i);
    const auditLockPos = rollbackSql.search(/lock table app_private\.audit_entries in share row exclusive mode/i);
    const receiptLockPos = rollbackSql.search(/lock table app_private\.command_receipts in share row exclusive mode/i);
    const countPos = rollbackSql.search(/from app_private\.command_receipts/i);
    assert.ok(lockPos > -1 && auditLockPos > lockPos && receiptLockPos > auditLockPos && receiptLockPos < countPos, 'Rollback 031 deve travar members -> audit_entries -> command_receipts antes de contar dados dependentes');
    assert.match(rollbackSql, /lock_timeout/i);
    assert.match(rollbackSql, /ROLLBACK 031 BLOQUEADO/i);
    assert.match(rollbackSql, /create or replace function public\.list_church_members_admin/i);
    assert.match(rollbackSql, /revoke all on function public\.list_church_members_admin\([^)]+\) from public, anon, authenticated, service_role/i);

    // Achado #4 (4ª/5ª rodada): fixtures canônicas + 2 admins + ensaio mesmo comando + pg_stat_clear_snapshot()
    assert.match(rehearsalSql, /insert into app_private\.churches \(id, name, timezone, default_duration_policy, status\)/i);
    assert.match(concA, /insert into app_private\.churches \(id, name, timezone, default_duration_policy, status\)/i);
    assert.match(rbWriter, /insert into app_private\.churches \(id, name, timezone, default_duration_policy, status\)/i);
    assert.match(rehearsalSql, /v_admin2_user/);
    assert.match(rehearsalSql, /granted_by_user_id/);
    assert.match(rehearsalSql, /interval '72 hours'/);
    assert.match(rehearsalSql, /SAME_STATEMENT_MONOTONIC_P0019_OK/);
    assert.match(rehearsalSql, /Replay após revogação/i);
    assert.match(rehearsalSql, /divergente/i);

    // Achado #5 (5ª rodada): concorrência + rollback concorrente com pg_stat_clear_snapshot()
    assert.match(concA, /perform pg_stat_clear_snapshot\(\);/);
    assert.match(rbWriter, /perform pg_stat_clear_snapshot\(\);/);
    assert.match(concA, /escala_conc_031_session_b/);
    assert.match(concA, /p_church_id =>/);
    assert.match(concA, /p_expected_updated_at =>/);
    assert.match(concA, /from pg_locks/i);
    assert.match(concA, /WAIT_OBSERVED/);
    assert.match(concA, /pg_blocking_pids/);
    assert.match(concB, /escala_conc_031_session_b/);
    assert.match(concB, /p_church_id =>/);
    assert.match(concB, /P0019/);
    assert.match(concB, /PASS_SESSION_B_P0019/);
    assert.match(rbWriter, /RB_WAIT_OBSERVED/);
    assert.match(concGuide, /Cenário R3a/i);
    assert.match(concGuide, /Cenário R3b/i);
    assert.match(concGuide, /40P01/);
    assert.match(concGuide, /PostgREST/i);
    assert.match(concGuide, /V1 — Edição × Emissão/);
    assert.match(concGuide, /V2 — Edição × Reemissão/);
    assert.match(concGuide, /V3 — Edição × Resgate/);
    // Parte E: consistência entre resumo e seções operacionais (nenhuma seção operacional de lab marcada como PENDENTE)
    const guideBeforeHttp = concGuide.slice(0, concGuide.indexOf('## 5. Checklist de testes HTTP'));
    assert.equal(/Cenário R3a[^.\n]*PENDENTE/i.test(guideBeforeHttp), false);
    assert.equal(/Procedimento \(pendente/i.test(guideBeforeHttp), false);
    // Parte D: 3 variantes executáveis de concorrência de convites com pg_stat_clear_snapshot(), WAIT_OBSERVED e invariantes
    for (const scriptA of [invIssueA, invReissueA, invRedeemA]) {
      assert.match(scriptA, /perform pg_stat_clear_snapshot\(\);/);
      assert.match(scriptA, /WAIT_OBSERVED/);
      assert.match(scriptA, /pg_blocking_pids/);
    }
    assert.match(invIssueB, /PASS_INV_ISSUE_B_VERIFIED/);
    assert.match(invReissueB, /PASS_INV_REISSUE_B_P0026/);
    assert.match(invRedeemB, /PASS_INV_REDEEM_B_P0026/);

    // Achado #6 (4ª/5ª/6ª rodada): verify cobre 35/35 constraints, trigger BEFORE UPDATE FOR EACH ROW ligado a tgfoid canônico, allowlist estrita postgres e 100% do inventário automático
    assert.match(verifySql, /raise exception 'VERIFY 031 FALHOU/i);
    assert.match(verifySql, /DELIMITAÇÃO EXPLÍCITA DE ESCOPO/i);
    assert.match(verifySql, /pg_get_constraintdef/i);
    assert.match(verifySql, /access_invitations_redemption_time/);
    assert.match(verifySql, /access_invitations_revocation_time/);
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
    const invInversePs1 = fs.readFileSync(path.resolve('docs/sql/concurrency/031_concurrency_invite_inverse.ps1'), 'utf8');
    assert.match(invInversePs1, /Convite não associado a esta conta\./);
    assert.match(invInversePs1, /redeemed_at is not null|v_i\.redeemed_at is not null/);
    assert.match(invInversePs1, /v_i\.redeemed_by_user_id is not null/);
    assert.match(invInversePs1, /is distinct from/i);

    // Achado #7 (4ª rodada): preflight executável PRÉ e PÓS-031 via to_jsonb(m)->>'contact_email'
    assert.match(preflightSql, /PRE_031_SEM_CONTACT_EMAIL/);
    assert.match(preflightSql, /POS_031_COM_CONTACT_EMAIL/);
    assert.match(preflightSql, /to_jsonb\(m\)->>'contact_email'/);
    assert.match(preflightSql, /open_invitations_linked_to_auth_users/);
    assert.match(preflightSql, /members_with_contact_diverging_from_open_invitation/);
    assert.match(preflightSql, /diagnostic_open_invitations_without_contact_email/);
    assert.match(preflightSql, /NÃO extrapolar/i);

    // Garantias preservadas da 1ª rodada
    assert.match(sql, /p_expected_updated_at text\s*\)/);
    assert.match(sql, /Precondição de versão \(p_expected_updated_at\) é obrigatória/i);
    assert.match(sql, /c_auth_err constant text := 'Acesso administrativo não autorizado nesta igreja\.'/);
    assert.equal(/'email', case when v_email_changed/i.test(sql), false);
  });
});
