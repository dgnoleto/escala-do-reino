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

  test('Contrato SQL 031, verify, rollback e rehearsal (#147 pós-Codex)', () => {
    const sql = fs.readFileSync(path.resolve('docs/sql/031_update_church_member_admin.sql'), 'utf8');
    const verifySql = fs.readFileSync(path.resolve('docs/sql/031_verify_update_church_member_admin.sql'), 'utf8');
    const rollbackSql = fs.readFileSync(path.resolve('docs/sql/031_rollback_update_church_member_admin.sql'), 'utf8');
    const rehearsalSql = fs.readFileSync(path.resolve('docs/sql/031_rehearsal_update_church_member_admin.sql'), 'utf8');

    // Achado #1: ZERO UPDATE auth.users
    assert.equal(/update\s+auth\.users/i.test(sql), false, 'SQL 031 não pode alterar auth.users');
    // Achado #2: trava por redeemed_at e conta auth.users existente
    assert.match(sql, /redeemed_at is not null/i);
    assert.match(sql, /errcode = 'P0026'/i);
    // Achado #3: gate church_admin_continuity + conta antes de membro antes de vínculo
    assert.match(sql, /church_admin_continuity/);
    // Achado #4: p_expected_updated_at obrigatório (sem default null)
    assert.match(sql, /p_expected_updated_at text\s*\)/);
    assert.match(sql, /Precondição de versão \(p_expected_updated_at\) é obrigatória/i);
    // Achado #5: rollback bloqueia dados dependentes e restaura list_church_members_admin na mesma transação
    assert.match(rollbackSql, /ROLLBACK 031 BLOQUEADO/i);
    assert.match(rollbackSql, /create or replace function public\.list_church_members_admin/i);
    assert.match(rollbackSql, /revoke all on function public\.list_church_members_admin\([^)]+\) from public, anon, service_role/i);
    // Achado #6: recusa uniforme 42501
    assert.match(sql, /c_auth_err constant text := 'Acesso administrativo não autorizado nesta igreja\.'/);
    // Achado #7: ensaio com granted_by_user_id, 72 hours, concorrência e replay pós-revogação
    assert.match(rehearsalSql, /granted_by_user_id/);
    assert.match(rehearsalSql, /interval '72 hours'/);
    assert.match(rehearsalSql, /Replay após revogação/i);
    // Achado #8: verify assertivo (DO $$ + RAISE EXCEPTION + relacl + proacl + service_role)
    assert.match(verifySql, /raise exception 'VERIFY 031 FALHOU/i);
    assert.match(verifySql, /c\.relacl/i);
    assert.match(verifySql, /service_role/i);
    // Achado #9: recibo sem e-mail em texto puro
    assert.equal(/'email', case when v_email_changed/i.test(sql), false);
  });
});
