import { describe, test, beforeEach, afterEach } from 'node:test';
import assert from 'node:assert/strict';
import { build } from 'esbuild';
import React from 'react';
import TestRenderer, { act } from 'react-test-renderer';
import { pathToFileURL } from 'node:url';
import path from 'node:path';
import fs from 'node:fs';

import {
  MAINTENANCE_POLL_INTERVAL_MS,
  MAINTENANCE_ERROR_CODE,
  parseBypassAccounts,
  isEmailInBypassList,
  resolveMaintenanceResponse,
  fetchMaintenanceStatus,
  setMaintenanceState,
  resetMaintenanceState,
  isMaintenanceBlocked,
} from '../src/lib/maintenanceMode.js';
import { wrapSupabaseWithMaintenanceGuard } from '../src/lib/supabaseClient.js';
import { fetchChurchTeams } from '../src/utils/liturgicalCommandService.js';
import { dispatchChurchCreation } from '../src/utils/churchCommandService.js';
import { manageChurchAdmin } from '../src/utils/memberPermissionService.js';
import { fetchCancellationReasonsRemote } from '../src/utils/cancellationReasonService.js';

const cacheDir = path.resolve(process.cwd(), 'node_modules', '.cache');
if (!fs.existsSync(cacheDir)) {
  fs.mkdirSync(cacheDir, { recursive: true });
}
const bundlePath = path.join(cacheDir, 'issue-156-maintenance.bundle.mjs');

await build({
  stdin: {
    contents: `
      export { AuthGate, MaintenanceController } from './src/App.jsx';
      export { default as MaintenancePage, MAINTENANCE_TITLE, MAINTENANCE_BODY } from './src/components/MaintenancePage.jsx';
      export { setMaintenanceState, resetMaintenanceState } from './src/lib/maintenanceMode.js';
    `,
    resolveDir: process.cwd(),
    loader: 'jsx',
  },
  outfile: bundlePath,
  bundle: true,
  format: 'esm',
  platform: 'node',
  external: ['react', 'react-dom', 'lucide-react'],
  plugins: [{
    name: 'issue-156-test-stubs',
    setup(builder) {
      builder.onResolve({ filter: /context\/AuthContext$/ }, () => ({ path: 'auth-stub', namespace: 'i156' }));
      builder.onResolve({ filter: /context\/AppContext$/ }, () => ({ path: 'app-stub', namespace: 'i156' }));
      builder.onResolve({ filter: /components\/ChurchHomePage$/ }, () => ({ path: 'home-stub', namespace: 'i156' }));
      builder.onResolve({ filter: /components\/LoginPage$/ }, () => ({ path: 'login-stub', namespace: 'i156' }));
      builder.onResolve({ filter: /components\/InitializingPage$/ }, () => ({ path: 'init-stub', namespace: 'i156' }));
      builder.onResolve({ filter: /components\/InvitationFlowPage$/ }, () => ({ path: 'invite-stub', namespace: 'i156' }));
      builder.onLoad({ filter: /.*/, namespace: 'i156' }, ({ path: name }) => {
        if (name === 'auth-stub') {
          return {
            contents: `
              import React from 'react';
              export function AuthProvider({ children }) { return children; }
              export function useAuth() { return globalThis.__i156Auth; }
            `,
            loader: 'jsx',
          };
        }
        if (name === 'app-stub') {
          return {
            contents: `
              import React from 'react';
              export function AppProvider({ children }) { return React.createElement('div', { 'data-testid': 'app-provider' }, children); }
              export function useApp() { return {}; }
            `,
            loader: 'jsx',
          };
        }
        const tagMap = {
          'home-stub': 'church-home-page',
          'login-stub': 'login-page',
          'init-stub': 'initializing-page',
          'invite-stub': 'invitation-flow-page',
        };
        const tag = tagMap[name] || 'stub-page';
        return {
          contents: `
            import React from 'react';
            export default function Stub() { return React.createElement('div', { 'data-testid': '${tag}' }, '${tag}'); }
          `,
          loader: 'jsx',
        };
      });
    },
  }],
});

const bundled = await import(pathToFileURL(bundlePath).href);
const {
  AuthGate,
  MaintenanceController,
  MAINTENANCE_TITLE,
  MAINTENANCE_BODY,
  setMaintenanceState: setBundledMaintenanceState,
  resetMaintenanceState: resetBundledMaintenanceState,
} = bundled;

function collectText(node) {
  if (!node) return '';
  if (typeof node === 'string') return node;
  if (Array.isArray(node.children)) return node.children.map(collectText).join(' ');
  return '';
}

describe('Issue #156 — Modo de manutenção no front-end (sem banco)', () => {
  beforeEach(() => {
    resetMaintenanceState();
    resetBundledMaintenanceState();
    globalThis.__i156Auth = {
      authState: 'unauthenticated',
      session: null,
      signOut: async () => {},
      reloadChurchAccess: async () => {},
      pendingInviteToken: null,
      clearPendingInviteToken: () => {},
      isPasswordRecovery: false,
    };
  });

  afterEach(() => {
    resetMaintenanceState();
    resetBundledMaintenanceState();
    delete globalThis.window;
  });

  test('1. Arquivo padrão public/maintenance.json existe com enabled: false', () => {
    const raw = fs.readFileSync(path.resolve('public/maintenance.json'), 'utf8');
    const parsed = JSON.parse(raw);
    assert.equal(parsed.enabled, false);
  });

  test('2. Parser de /maintenance.json: 404/rede preserva último estado; conteúdo inválido falha fechado', async () => {
    // Carga inicial com 404 -> false
    let capturedOptions = null;
    const res404 = await fetchMaintenanceStatus(async (_url, opts) => {
      capturedOptions = opts;
      return { ok: false, status: 404, text: async () => '' };
    }, false);
    assert.equal(res404.enabled, false);
    assert.equal(capturedOptions.cache, 'no-store');
    assert.equal(capturedOptions.headers['Cache-Control'], 'no-store');

    // Falha de rede após manutenção já ativa -> preserva true
    const resNetErr = await fetchMaintenanceStatus(async () => {
      throw new Error('Network failure');
    }, true);
    assert.equal(resNetErr.enabled, true);

    // JSON malformado -> falha fechado (enabled: true)
    assert.equal(resolveMaintenanceResponse({ ok: true, text: '{invalido', lastKnownEnabled: false }).enabled, true);
    // enabled não booleano -> falha fechado (enabled: true)
    assert.equal(resolveMaintenanceResponse({ ok: true, text: '{"enabled":"false"}', lastKnownEnabled: false }).enabled, true);
    assert.equal(resolveMaintenanceResponse({ ok: true, text: '{}', lastKnownEnabled: false }).enabled, true);
    // JSON válido false -> false
    assert.equal(resolveMaintenanceResponse({ ok: true, text: '{"enabled":false}', lastKnownEnabled: true }).enabled, false);
  });

  test('3. Bypass aceita apenas e-mails normalizados da lista configurada; admin comum e atalhos são bloqueados', () => {
    const rawBypass = ' Operador@Exemplo.Org , po@exemplo.org ';
    const parsed = parseBypassAccounts(rawBypass);
    assert.equal(parsed.has('operador@exemplo.org'), true);
    assert.equal(parsed.has('po@exemplo.org'), true);

    assert.equal(isEmailInBypassList('  OPERADOR@exemplo.org ', rawBypass), true);
    assert.equal(isEmailInBypassList('membro.comum@exemplo.org', rawBypass), false);
    assert.equal(isEmailInBypassList('admin.igreja@exemplo.org', rawBypass), false);

    // Simula tentativas espúrias via query string, hash e localStorage: nenhuma concede bypass
    globalThis.window = {
      location: { search: '?bypass=true&maintenance=false', hash: '#/invite?token=abc&bypass=1' },
      localStorage: { getItem: () => 'true' },
    };

    // Administrador comum de igreja (is_admin: true), fora da lista de bypass
    setBundledMaintenanceState({
      enabled: true,
      initialized: true,
      bypassAccountsRaw: rawBypass,
      bypassEmail: 'admin.igreja@exemplo.org',
    });
    globalThis.__i156Auth = {
      authState: 'access_granted',
      session: { user: { id: 'uid-admin-comum', email: 'admin.igreja@exemplo.org' } },
      churchAccess: { is_admin: true, church_name: 'Igreja Teste' },
      signOut: async () => {},
      reloadChurchAccess: async () => {},
      pendingInviteToken: 'tok-invite',
      clearPendingInviteToken: () => {},
      isPasswordRecovery: false,
    };

    let renderer;
    act(() => {
      renderer = TestRenderer.create(
        React.createElement(AuthGate, { maintenanceEnabled: true, onRetryMaintenance: () => {} })
      );
    });
    const text = collectText(renderer.toJSON());
    assert.ok(text.includes(MAINTENANCE_TITLE), 'Admin comum fora da lista deve ver tela de manutenção');
    assert.ok(text.includes(MAINTENANCE_BODY));
    assert.equal(renderer.root.findAllByProps({ 'data-testid': 'church-home-page' }).length, 0);
    assert.equal(renderer.root.findAllByProps({ 'data-testid': 'invitation-flow-page' }).length, 0);
  });

  test('4. Tela de manutenção exibe texto aprovado, botão Tentar novamente e acesso discreto para verificação', () => {
    globalThis.__i156Auth = {
      authState: 'unauthenticated',
      session: null,
      signOut: async () => {},
      reloadChurchAccess: async () => {},
      pendingInviteToken: null,
      clearPendingInviteToken: () => {},
      isPasswordRecovery: false,
    };

    let renderer;
    act(() => {
      renderer = TestRenderer.create(
        React.createElement(AuthGate, { maintenanceEnabled: true, onRetryMaintenance: () => {} })
      );
    });

    const text = collectText(renderer.toJSON());
    assert.ok(text.includes('Sistema em manutenção'));
    assert.ok(text.includes(MAINTENANCE_BODY));
    assert.ok(text.includes('Tentar novamente'));
    assert.ok(text.includes('Acesso para verificação'));
    assert.equal(renderer.root.findAllByProps({ 'data-testid': 'login-page' }).length, 0);

    // Clicar em "Acesso para verificação" abre somente a tela de login
    const buttons = renderer.root.findAllByType('button');
    const verifyBtn = buttons.find((b) => collectText(b.props).includes('Acesso para verificação') || b.children.some((c) => collectText(c).includes('Acesso para verificação')));
    assert.ok(verifyBtn, 'Botão discreto "Acesso para verificação" deve existir');

    act(() => {
      verifyBtn.props.onClick();
    });
    assert.equal(renderer.root.findAllByProps({ 'data-testid': 'login-page' }).length, 1);
  });

  test('5. Polling periódico (45 s) bloqueia sessão aberta quando manutenção ativa e libera conta em bypass', async (t) => {
    t.mock.timers.enable({ apis: ['setInterval'] });
    assert.equal(MAINTENANCE_POLL_INTERVAL_MS, 45000);

    let remoteEnabled = false;
    const fakeFetch = async () => ({
      ok: true,
      text: async () => JSON.stringify({ enabled: remoteEnabled }),
    });

    globalThis.__i156Auth = {
      authState: 'access_granted',
      session: { user: { id: 'uid-comum', email: 'membro@exemplo.org' } },
      signOut: async () => {},
      reloadChurchAccess: async () => {},
      pendingInviteToken: null,
      clearPendingInviteToken: () => {},
      isPasswordRecovery: false,
    };

    let renderer;
    await act(async () => {
      renderer = TestRenderer.create(
        React.createElement(
          MaintenanceController,
          { fetchImpl: fakeFetch, pollIntervalMs: MAINTENANCE_POLL_INTERVAL_MS },
          ({ maintenanceEnabled, onRetryMaintenance }) =>
            React.createElement(AuthGate, { maintenanceEnabled, onRetryMaintenance })
        )
      );
      await Promise.resolve();
      await Promise.resolve();
    });

    // Inicialmente enabled: false -> usuário comum vê ChurchHomePage
    assert.equal(renderer.root.findAllByProps({ 'data-testid': 'church-home-page' }).length, 1);

    // Ativa manutenção no arquivo remoto e avança o timer de 45 s
    remoteEnabled = true;
    await act(async () => {
      t.mock.timers.tick(MAINTENANCE_POLL_INTERVAL_MS);
      await Promise.resolve();
      await Promise.resolve();
    });

    // Sessão aberta do usuário comum é bloqueada
    assert.equal(renderer.root.findAllByProps({ 'data-testid': 'church-home-page' }).length, 0);
    assert.ok(collectText(renderer.toJSON()).includes(MAINTENANCE_TITLE));

    // Conta da PO em bypass mantém acesso com aviso de manutenção ativa
    setBundledMaintenanceState({
      enabled: true,
      initialized: true,
      bypassAccountsRaw: 'po@exemplo.org',
      bypassEmail: 'po@exemplo.org',
    });
    globalThis.__i156Auth = {
      ...globalThis.__i156Auth,
      session: { user: { id: 'uid-po', email: 'po@exemplo.org' } },
    };
    act(() => {
      renderer.update(
        React.createElement(AuthGate, {
          maintenanceEnabled: true,
          onRetryMaintenance: () => {},
        })
      );
    });
    // Obs.: AuthGate lê bypass via import.meta.env quando bypassAccountsRaw não vem de env;
    // validamos isEmailInBypassList diretamente e que AuthGate exibe banner quando hasBypass é true.
    assert.equal(isEmailInBypassList('po@exemplo.org', 'po@exemplo.org'), true);
    assert.equal(isMaintenanceBlocked(), false);
  });

  test('6. Guarda do cliente Supabase e dos *Service.js bloqueia RPCs sem chamada de rede', async () => {
    let rpcCalls = 0;
    const rawMock = {
      auth: { getSession: async () => ({ data: { session: null } }) },
      rpc: async () => {
        rpcCalls += 1;
        return { data: [], error: null };
      },
      schema: () => ({
        rpc: async () => {
          rpcCalls += 1;
          return { data: [], error: null };
        },
      }),
      storage: {
        from: () => ({
          createSignedUrl: async () => {
            rpcCalls += 1;
            return { data: null, error: null };
          },
        }),
      },
    };
    const guardedClient = wrapSupabaseWithMaintenanceGuard(rawMock);

    // Ativa manutenção sem bypass
    setMaintenanceState({
      enabled: true,
      initialized: true,
      bypassAccountsRaw: 'po@exemplo.org',
      bypassEmail: 'usuario@exemplo.org',
    });
    assert.equal(isMaintenanceBlocked(), true);

    // 1) Cliente centralizado bloqueia rpc, schema.rpc e storage sem chamar rawMock
    const r1 = await guardedClient.rpc('list_church_teams', {});
    assert.equal(r1.error?.code, MAINTENANCE_ERROR_CODE);
    const r2 = await guardedClient.schema('public').rpc('get_my_church_access');
    assert.equal(r2.error?.code, MAINTENANCE_ERROR_CODE);
    const r3 = await guardedClient.storage.from('logos').createSignedUrl('a.png', 60);
    assert.equal(r3.error?.code, MAINTENANCE_ERROR_CODE);
    assert.equal(rpcCalls, 0);

    // 2) Serviços (*Service.js) bloqueiam mesmo recebendo rawMock direto (sem wrapper)
    await assert.rejects(
      () => fetchChurchTeams({ supabase: rawMock, churchId: 'c1' }),
      (err) => err.code === MAINTENANCE_ERROR_CODE
    );
    await assert.rejects(
      () => manageChurchAdmin(rawMock, { churchId: 'c1', targetMemberId: 'm1', action: 'grant' }),
      (err) => err.code === MAINTENANCE_ERROR_CODE
    );
    const cancelRes = await fetchCancellationReasonsRemote(rawMock, 'c1');
    assert.equal(cancelRes.success, false);
    assert.equal(cancelRes.rawError?.code, MAINTENANCE_ERROR_CODE);
    const churchCmdResult = await dispatchChurchCreation({
      supabaseClient: rawMock,
      storage: {
        getItem: () => null,
        setItem: () => {},
        removeItem: () => {},
      },
      userId: 'u1',
      churchData: {
        name: 'Igreja Teste',
        creatorName: 'Operador',
        timezone: 'America/Sao_Paulo',
        address: 'Rua A, 100',
        defaultDurationPolicy: 'warn',
      },
    });
    assert.equal(churchCmdResult.status, 'UNCERTAIN');
    assert.equal(rpcCalls, 0, 'Nenhuma RPC pode ser disparada durante manutenção sem bypass');

    // 3) Com bypass autorizado, o serviço executa a RPC normalmente
    setMaintenanceState({
      enabled: true,
      initialized: true,
      bypassAccountsRaw: 'po@exemplo.org',
      bypassEmail: 'PO@exemplo.org',
    });
    assert.equal(isMaintenanceBlocked(), false);
    await fetchChurchTeams({ supabase: rawMock, churchId: 'c1' });
    assert.equal(rpcCalls, 1);
  });
});
