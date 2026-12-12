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

// Mock mínimo de window/sessionStorage/navigator para montar MembersPage em Node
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
        email: params.p_email,
        email_changed: Boolean(params.p_email),
        is_validated: isValidated,
        status: 'active',
        updated_at: '2026-12-12T20:20:00.000000Z',
      },
      created_at: '2026-12-12T20:20:00Z',
    }],
    error: null,
  };
}

describe('Issue #147 — Editar dados de membro somente para administrador', () => {
  test('Validações puras: e-mail, recibo, erros definitivos (42501, P0026) e limite de 120 caracteres (CA4, CA5, CA6)', async () => {
    assert.equal(validateMemberEmail('').valid, true);
    assert.equal(validateMemberEmail('  Teste.User@Exemplo.COM  ').normalized, 'teste.user@exemplo.com');
    assert.equal(validateMemberEmail('email-invalido').valid, false);

    assert.equal(isDefinitiveServerError({ code: '42501', message: 'Apenas administradores ativos' }), true);
    assert.equal(isDefinitiveServerError({ code: 'P0026', message: 'E-mail travado após validação' }), true);

    const calls = [];
    const mockSupabase = {
      schema: () => ({
        rpc: async (fn, params) => {
          calls.push({ fn, params });
          return { data: null, error: { code: '42501', message: 'Apenas administradores ativos desta igreja podem editar membros.' } };
        },
      }),
    };

    // Nome > 120 caracteres bloqueado antes de chamar RPC
    const tooLong = await dispatchMemberUpdate({
      supabase: mockSupabase,
      churchId: CHURCH_ID,
      memberId: MEMBER_UNVALIDATED_ID,
      displayName: 'A'.repeat(121),
    });
    assert.equal(tooLong.success, false);
    assert.equal(calls.length, 0);

    // Chamada direta recusada pelo servidor com 42501
    const forbidden = await dispatchMemberUpdate({
      supabase: mockSupabase,
      churchId: CHURCH_ID,
      memberId: MEMBER_UNVALIDATED_ID,
      displayName: 'Nome Válido',
      email: 'novo@exemplo.com',
      commandId: 'cmd-42501',
    });
    assert.equal(forbidden.success, false);
    assert.equal(forbidden.uncertain, false);
    assert.equal(forbidden.code, '42501');
    assert.equal(calls.length, 1);

    assert.equal(validateMemberUpdateReceipt([], 'cmd-1', CHURCH_ID, MEMBER_UNVALIDATED_ID), null);
  });

  test('MembersPage (CA1, CA2, CA6): admin edita nome e e-mail de membro não validado; e-mail fica travado para membro validado', async () => {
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
        has_active_access: false,
        is_admin: false,
        is_current_user: false,
      },
      {
        member_id: MEMBER_VALIDATED_ID,
        display_name: 'Membro Validado',
        email: 'validado@exemplo.com',
        status: 'active',
        updated_at: '2026-12-12T10:00:00.000000Z',
        is_validated: true,
        email_locked: true,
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
        if (!target.is_validated) {
          target.email = params.p_email;
        }
        target.updated_at = '2026-12-12T20:20:00.000000Z';
        return makeUpdateReceipt(params, target.is_validated);
      }
      return { data: [], error: null };
    };

    let renderer;
    await act(async () => {
      renderer = TestRenderer.create(React.createElement(MembersPage, { onBack: () => {} }));
    });

    // 1. Admin vê botão Editar no membro não validado e edita nome + e-mail
    const editBtnPending = renderer.root.findByProps({ id: `btn-edit-member-${MEMBER_UNVALIDATED_ID}` });
    await act(async () => {
      editBtnPending.props.onClick();
    });

    const nameInput = renderer.root.findByProps({ id: 'edit-member-name' });
    const emailInput = renderer.root.findByProps({ id: 'edit-member-email' });
    assert.equal(emailInput.props.disabled, false, 'E-mail deve ser editável antes da validação');

    await act(async () => {
      nameInput.props.onChange({ target: { value: 'Membro Pendente Editado' } });
      emailInput.props.onChange({ target: { value: 'novo.pendente@exemplo.com' } });
    });

    const modalForm = renderer.root.findByProps({ id: 'modal-edit-member' }).findByType('form');
    await act(async () => {
      await modalForm.props.onSubmit({ preventDefault: () => {} });
    });

    const updateCall = rpcCalls.find(c => c.fn === 'update_church_member_admin' && c.params.p_member_id === MEMBER_UNVALIDATED_ID);
    assert.ok(updateCall, 'Deve chamar update_church_member_admin');
    assert.equal(updateCall.params.p_display_name, 'Membro Pendente Editado');
    assert.equal(updateCall.params.p_email, 'novo.pendente@exemplo.com');

    // Lista refletiu o novo nome e e-mail após recarga
    const treeJson = JSON.stringify(renderer.toJSON());
    assert.match(treeJson, /Membro Pendente Editado/);
    assert.match(treeJson, /novo\.pendente@exemplo\.com/);

    // 2. Para membro VALIDADO: campo e-mail fica travado (disabled + aviso), mas nome continua editável
    const editBtnValidated = renderer.root.findByProps({ id: `btn-edit-member-${MEMBER_VALIDATED_ID}` });
    await act(async () => {
      editBtnValidated.props.onClick();
    });

    const lockedEmailInput = renderer.root.findByProps({ id: 'edit-member-email' });
    assert.equal(lockedEmailInput.props.disabled, true, 'E-mail deve estar travado após validação');
    assert.ok(renderer.root.findByProps({ id: 'badge-edit-email-locked' }));
    assert.ok(renderer.root.findByProps({ id: 'notice-edit-email-locked' }));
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

  test('Contrato SQL 031 (#147): verifica SECURITY DEFINER, search_path, grants, trava P0026, proteção multi-tenant auth.users e auditoria', () => {
    const sqlPath = path.resolve('docs/sql/031_update_church_member_admin.sql');
    const sql = fs.readFileSync(sqlPath, 'utf8');

    assert.match(sql, /create or replace function public\.update_church_member_admin/i);
    assert.match(sql, /security definer/i);
    assert.match(sql, /set search_path = ''/i);
    assert.match(sql, /transaction_isolation.*read committed/i);
    assert.match(sql, /errcode = '42501'/i);
    assert.match(sql, /errcode = 'P0026'/i);
    assert.match(sql, /errcode = '23514'/i);
    assert.match(sql, /redeemed_at is not null/i);
    assert.match(sql, /onboarding_completed_at is not null/i);
    assert.match(sql, /conta compartilhada com outra igreja/i);
    assert.match(sql, /insert into app_private\.audit_entries/i);
    assert.match(sql, /revoke all on function public\.update_church_member_admin\([^)]+\) from public, anon, service_role/i);
    assert.match(sql, /grant execute on function public\.update_church_member_admin\([^)]+\) to authenticated/i);
  });
});
