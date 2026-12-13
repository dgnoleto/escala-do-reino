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
  MAINTENANCE_RETRY_INTERVAL_MS,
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
      export { default as LoginPage } from './src/components/LoginPage.jsx';
      export { default as MaintenancePage, MAINTENANCE_TITLE, MAINTENANCE_BODY } from './src/components/MaintenancePage.jsx';
      export { setMaintenanceState, resetMaintenanceState, isMaintenanceBlocked } from './src/lib/maintenanceMode.js';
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
  LoginPage,
  MAINTENANCE_TITLE,
  MAINTENANCE_BODY,
  setMaintenanceState: setBundledMaintenanceState,
  resetMaintenanceState: resetBundledMaintenanceState,
  isMaintenanceBlocked: isBundledMaintenanceBlocked,
} = bundled;

function collectText(node) {
  if (!node) return '';
  if (typeof node === 'string') return node;
  if (Array.isArray(node)) return node.map(collectText).join(' ');
  if (Array.isArray(node.children)) return node.children.map(collectText).join(' ');
  return '';
}

function createDeferred() {
  let resolve;
  let reject;
  const promise = new Promise((res, rej) => {
    resolve = res;
    reject = rej;
  });
  return { promise, resolve, reject };
}

async function flushMicrotasks() {
  await Promise.resolve();
  await Promise.resolve();
  await Promise.resolve();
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
      signInWithGoogle: async () => {},
      signInWithPassword: async () => ({}),
      signUpWithPassword: async () => ({}),
      resetPasswordForEmail: async () => ({}),
      updateUserPassword: async () => ({}),
      checkSession: async () => {},
      authError: null,
      setAuthError: () => {},
      isConfigured: true,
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

  test('2. Parser de /maintenance.json: primeira carga falha fechado; após leitura válida preserva último estado em 404/rede', async () => {
    let capturedOptions = null;
    // Primeira carga (hasValidLoad = false) com 404 -> falha fechado (enabled: true)
    const first404 = await fetchMaintenanceStatus(async (_url, opts) => {
      capturedOptions = opts;
      return { ok: false, status: 404, text: async () => '' };
    }, false, false);
    assert.equal(first404.enabled, true);
    assert.equal(first404.valid, false);
    assert.equal(capturedOptions.cache, 'no-store');
    assert.equal(capturedOptions.headers['Cache-Control'], 'no-store');

    // Primeira carga com erro de rede -> falha fechado (enabled: true)
    const firstNetErr = await fetchMaintenanceStatus(async () => {
      throw new Error('Network failure');
    }, false, false);
    assert.equal(firstNetErr.enabled, true);
    assert.equal(firstNetErr.valid, false);

    // Após leitura válida (hasValidLoad = true), falha de rede preserva último estado válido (false -> false, true -> true)
    assert.equal(resolveMaintenanceResponse({ ok: false, lastKnownEnabled: false, hasValidLoad: true }).enabled, false);
    assert.equal(resolveMaintenanceResponse({ ok: false, lastKnownEnabled: true, hasValidLoad: true }).enabled, true);

    // JSON malformado ou enabled não booleano -> sempre falha fechado (enabled: true)
    assert.equal(resolveMaintenanceResponse({ ok: true, text: '{invalido', lastKnownEnabled: false, hasValidLoad: true }).enabled, true);
    assert.equal(resolveMaintenanceResponse({ ok: true, text: '{"enabled":"false"}', lastKnownEnabled: false, hasValidLoad: true }).enabled, true);
    assert.equal(resolveMaintenanceResponse({ ok: true, text: '{}', lastKnownEnabled: false, hasValidLoad: true }).enabled, true);
    assert.equal(resolveMaintenanceResponse({ ok: true, text: '{"enabled":false}', lastKnownEnabled: true, hasValidLoad: true }).enabled, false);
  });

  test('3. Primeira carga com erro de rede bloqueia app, tenta novamente em 10 s e libera após leitura válida', async (t) => {
    t.mock.timers.enable({ apis: ['setInterval'] });
    assert.equal(MAINTENANCE_RETRY_INTERVAL_MS, 10000);
    assert.equal(MAINTENANCE_POLL_INTERVAL_MS, 45000);

    let attempt = 0;
    const fakeFetch = async () => {
      attempt += 1;
      if (attempt === 1) {
        throw new Error('Offline na carga inicial');
      }
      return {
        ok: true,
        text: async () => JSON.stringify({ enabled: false }),
      };
    };

    globalThis.__i156Auth = {
      ...globalThis.__i156Auth,
      authState: 'access_granted',
      session: { user: { id: 'uid-comum', email: 'membro@exemplo.org' } },
    };

    let renderer;
    await act(async () => {
      renderer = TestRenderer.create(
        React.createElement(
          MaintenanceController,
          {
            fetchImpl: fakeFetch,
            pollIntervalMs: MAINTENANCE_POLL_INTERVAL_MS,
            retryIntervalMs: MAINTENANCE_RETRY_INTERVAL_MS,
          },
          ({ maintenanceEnabled, onRetryMaintenance }) =>
            React.createElement(AuthGate, { maintenanceEnabled, onRetryMaintenance })
        )
      );
      await flushMicrotasks();
    });

    // Após erro de rede na primeira carga, app permanece bloqueado (sem acesso a ChurchHomePage)
    assert.equal(attempt, 1);
    assert.equal(renderer.root.findAllByProps({ 'data-testid': 'church-home-page' }).length, 0);
    assert.ok(collectText(renderer.toJSON()).includes(MAINTENANCE_TITLE));

    // Avança 10 s -> nova tentativa obtém enabled: false válido e libera o app
    await act(async () => {
      t.mock.timers.tick(MAINTENANCE_RETRY_INTERVAL_MS);
      await flushMicrotasks();
    });

    assert.equal(attempt, 2);
    assert.equal(renderer.root.findAllByProps({ 'data-testid': 'church-home-page' }).length, 1);
  });

  test('4. Buscas sobrepostas: resposta antiga com enabled: false não reabre app após true mais recente', async (t) => {
    t.mock.timers.enable({ apis: ['setInterval'] });
    const d1 = createDeferred();
    const d2 = createDeferred();
    let callCount = 0;
    const fakeFetch = () => {
      callCount += 1;
      if (callCount === 1) return d1.promise;
      return d2.promise;
    };

    globalThis.__i156Auth = {
      ...globalThis.__i156Auth,
      authState: 'access_granted',
      session: { user: { id: 'uid-comum', email: 'membro@exemplo.org' } },
    };

    let latestProps = null;
    let renderer;
    await act(async () => {
      renderer = TestRenderer.create(
        React.createElement(
          MaintenanceController,
          { fetchImpl: fakeFetch },
          (props) => {
            latestProps = props;
            return React.createElement(AuthGate, props);
          }
        )
      );
    });
    assert.equal(callCount, 1);

    // Dispara segunda busca via tick de retry (10 s) antes da primeira busca terminar
    await act(async () => {
      t.mock.timers.tick(MAINTENANCE_RETRY_INTERVAL_MS);
    });
    assert.equal(callCount, 2);

    // Busca mais recente (#2) resolve primeiro com enabled: true
    await act(async () => {
      d2.resolve({ ok: true, text: async () => JSON.stringify({ enabled: true }) });
      await flushMicrotasks();
    });
    assert.ok(collectText(renderer.toJSON()).includes(MAINTENANCE_TITLE));
    assert.equal(renderer.root.findAllByProps({ 'data-testid': 'church-home-page' }).length, 0);

    // Busca antiga (#1) resolve depois com enabled: false -> DEVE ser descartada!
    await act(async () => {
      d1.resolve({ ok: true, text: async () => JSON.stringify({ enabled: false }) });
      await flushMicrotasks();
    });

    assert.equal(latestProps?.maintenanceEnabled, true);
    assert.ok(collectText(renderer.toJSON()).includes(MAINTENANCE_TITLE), 'Resposta obsoleta não pode reabrir a aplicação');
    assert.equal(renderer.root.findAllByProps({ 'data-testid': 'church-home-page' }).length, 0);
    act(() => {
      renderer.unmount();
    });
  });

  test('5. Bypass exige confirmação via getUser(): sessão persistida falsa ou erro de getUser() ficam bloqueados', async () => {
    const rawBypass = ' Operador@Exemplo.Org , po@exemplo.org ';
    assert.equal(isEmailInBypassList('  PO@exemplo.org ', rawBypass), true);
    assert.equal(isEmailInBypassList('admin.igreja@exemplo.org', rawBypass), false);

    // Tentativas espúrias via query string, hash e localStorage não concedem bypass
    globalThis.window = {
      location: { search: '?bypass=true&maintenance=false', hash: '#/invite?token=abc&bypass=1' },
      localStorage: { getItem: () => 'true' },
    };

    // Caso A: sessão persistida traz e-mail da lista, mas getUser() retorna outro e-mail -> SEM bypass
    globalThis.__i156Auth = {
      ...globalThis.__i156Auth,
      authState: 'access_granted',
      session: { user: { id: 'uid-spoof', email: 'po@exemplo.org' } },
      churchAccess: { is_admin: true, church_name: 'Igreja Teste' },
    };

    let renderer;
    await act(async () => {
      renderer = TestRenderer.create(
        React.createElement(AuthGate, {
          maintenanceEnabled: true,
          onRetryMaintenance: () => {},
          bypassAccountsRaw: rawBypass,
          getUserFn: async () => ({ data: { user: { id: 'uid-spoof', email: 'outro@exemplo.org' } }, error: null }),
        })
      );
      await flushMicrotasks();
    });
    const blockedText = collectText(renderer.toJSON());
    assert.ok(blockedText.includes(MAINTENANCE_TITLE));
    assert.ok(blockedText.includes(MAINTENANCE_BODY));
    assert.equal(renderer.root.findAllByProps({ 'data-testid': 'church-home-page' }).length, 0);
    assert.equal(isBundledMaintenanceBlocked(), true);

    // Caso C: getUser() retorna erro -> SEM bypass
    await act(async () => {
      renderer.update(
        React.createElement(AuthGate, {
          maintenanceEnabled: true,
          onRetryMaintenance: () => {},
          bypassAccountsRaw: rawBypass,
          getUserFn: async () => ({ data: { user: null }, error: new Error('JWT inválido') }),
        })
      );
      await flushMicrotasks();
    });
    const blockedTextB = collectText(renderer.toJSON());
    assert.ok(blockedTextB.includes(MAINTENANCE_TITLE));
    assert.ok(blockedTextB.includes(MAINTENANCE_BODY));
    assert.equal(renderer.root.findAllByProps({ 'data-testid': 'church-home-page' }).length, 0);
    assert.equal(isBundledMaintenanceBlocked(), true);

    // Caso D: id diferente entre sessão e getUser(), mesmo com e-mail na lista -> SEM bypass
    globalThis.__i156Auth = {
      ...globalThis.__i156Auth,
      session: { user: { id: 'uid-sessao-a', email: 'po@exemplo.org' } },
    };
    await act(async () => {
      renderer.update(
        React.createElement(AuthGate, {
          maintenanceEnabled: true,
          onRetryMaintenance: () => {},
          bypassAccountsRaw: rawBypass,
          getUserFn: async () => ({ data: { user: { id: 'uid-outro-b', email: 'po@exemplo.org' } }, error: null }),
        })
      );
      await flushMicrotasks();
    });
    assert.ok(collectText(renderer.toJSON()).includes(MAINTENANCE_TITLE));
    assert.equal(renderer.root.findAllByProps({ 'data-testid': 'church-home-page' }).length, 0);
    assert.equal(isBundledMaintenanceBlocked(), true);

    // Caso E (positivo): mesmo id na sessão e no getUser(), com e-mail na lista -> bypass liberado com banner
    globalThis.__i156Auth = {
      ...globalThis.__i156Auth,
      session: { user: { id: 'uid-po', email: 'po@exemplo.org' } },
    };
    await act(async () => {
      renderer.update(
        React.createElement(AuthGate, {
          maintenanceEnabled: true,
          onRetryMaintenance: () => {},
          bypassAccountsRaw: rawBypass,
          getUserFn: async () => ({ data: { user: { id: 'uid-po', email: 'PO@exemplo.org' } }, error: null }),
        })
      );
      await flushMicrotasks();
    });
    assert.equal(renderer.root.findAllByProps({ 'data-testid': 'church-home-page' }).length, 1);
    assert.ok(collectText(renderer.toJSON()).includes('Modo de manutenção ativo (acesso autorizado para verificação).'));
    assert.equal(isBundledMaintenanceBlocked(), false);

    // Caso F (troca de sessão): bypass confirmado para uid-po, sessão trocada para uid-b sem nova confirmação -> bloqueio imediato
    const pendingGetUser = createDeferred();
    globalThis.__i156Auth = {
      ...globalThis.__i156Auth,
      session: { user: { id: 'uid-b', email: 'membro@exemplo.org' } },
    };
    await act(async () => {
      renderer.update(
        React.createElement(AuthGate, {
          maintenanceEnabled: true,
          onRetryMaintenance: () => {},
          bypassAccountsRaw: rawBypass,
          getUserFn: () => pendingGetUser.promise,
        })
      );
    });
    assert.equal(renderer.root.findAllByProps({ 'data-testid': 'church-home-page' }).length, 0);
    assert.ok(collectText(renderer.toJSON()).includes(MAINTENANCE_TITLE));
    assert.equal(isBundledMaintenanceBlocked(), true);
    act(() => {
      renderer.unmount();
    });
  });

  test('6. Tela de verificação na manutenção exibe só login (esconde cadastro e recuperação); fora nada muda', () => {
    globalThis.__i156Auth = {
      ...globalThis.__i156Auth,
      authState: 'unauthenticated',
      session: null,
      pendingInviteToken: 'tok-convite-ignorado-na-manutencao',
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

    const buttons = renderer.root.findAllByType('button');
    const verifyBtn = buttons.find((b) => collectText(b).includes('Acesso para verificação'));
    assert.ok(verifyBtn, 'Botão discreto "Acesso para verificação" deve existir');

    act(() => {
      verifyBtn.props.onClick();
    });

    const loginText = collectText(renderer.toJSON());
    assert.ok(renderer.root.findAllByProps({ id: 'btn-email-login' }).length === 1, 'Login por e-mail deve estar disponível');
    assert.equal(loginText.includes('Esqueci a senha'), false, 'Recuperação de senha deve ficar oculta na manutenção');
    assert.equal(loginText.includes('Cadastre-se'), false, 'Cadastro deve ficar oculto na manutenção');
    assert.equal(loginText.includes('Criar conta'), false, 'Primeiro acesso / cadastro deve ficar oculto na manutenção');

    // Fora da manutenção, LoginPage mantém cadastro e recuperação normalmente
    globalThis.__i156Auth = { ...globalThis.__i156Auth, pendingInviteToken: null };
    let normalRenderer;
    act(() => {
      normalRenderer = TestRenderer.create(React.createElement(LoginPage));
    });
    const normalText = collectText(normalRenderer.toJSON());
    assert.ok(normalText.includes('Esqueci a senha'));
    assert.ok(normalText.includes('Cadastre-se'));
  });

  test('7. Polling periódico (45 s) bloqueia sessão aberta quando manutenção ativa após carga válida', async (t) => {
    t.mock.timers.enable({ apis: ['setInterval'] });

    let remoteEnabled = false;
    const fakeFetch = async () => ({
      ok: true,
      text: async () => JSON.stringify({ enabled: remoteEnabled }),
    });

    globalThis.__i156Auth = {
      ...globalThis.__i156Auth,
      authState: 'access_granted',
      session: { user: { id: 'uid-comum', email: 'membro@exemplo.org' } },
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
      await flushMicrotasks();
    });

    assert.equal(renderer.root.findAllByProps({ 'data-testid': 'church-home-page' }).length, 1);

    remoteEnabled = true;
    await act(async () => {
      t.mock.timers.tick(MAINTENANCE_POLL_INTERVAL_MS);
      await flushMicrotasks();
    });

    assert.equal(renderer.root.findAllByProps({ 'data-testid': 'church-home-page' }).length, 0);
    assert.ok(collectText(renderer.toJSON()).includes(MAINTENANCE_TITLE));

    // Conta da PO em bypass mantém acesso após ativação pelo polling (confirmada via getUser())
    globalThis.__i156Auth = {
      ...globalThis.__i156Auth,
      session: { user: { id: 'uid-po', email: 'po@exemplo.org' } },
    };
    await act(async () => {
      renderer.update(
        React.createElement(
          MaintenanceController,
          { fetchImpl: fakeFetch, pollIntervalMs: MAINTENANCE_POLL_INTERVAL_MS },
          ({ maintenanceEnabled, onRetryMaintenance }) =>
            React.createElement(AuthGate, {
              maintenanceEnabled,
              onRetryMaintenance,
              bypassAccountsRaw: 'po@exemplo.org',
              getUserFn: async () => ({ data: { user: { id: 'uid-po', email: 'po@exemplo.org' } }, error: null }),
            })
        )
      );
      await flushMicrotasks();
    });
    assert.equal(renderer.root.findAllByProps({ 'data-testid': 'church-home-page' }).length, 1);
    assert.ok(collectText(renderer.toJSON()).includes('Modo de manutenção ativo (acesso autorizado para verificação).'));
    assert.equal(isEmailInBypassList('po@exemplo.org', 'po@exemplo.org'), true);
    assert.equal(isBundledMaintenanceBlocked(), false);
    act(() => {
      renderer.unmount();
    });
  });

  test('8. Guarda do cliente Supabase e dos *Service.js bloqueia RPCs e Storage sem chamada de rede', async () => {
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

    setMaintenanceState({
      enabled: true,
      initialized: true,
      bypassAccountsRaw: 'po@exemplo.org',
      bypassEmail: 'usuario@exemplo.org',
    });
    assert.equal(isMaintenanceBlocked(), true);

    const r1 = await guardedClient.rpc('list_church_teams', {});
    assert.equal(r1.error?.code, MAINTENANCE_ERROR_CODE);
    const r2 = await guardedClient.schema('public').rpc('get_my_church_access');
    assert.equal(r2.error?.code, MAINTENANCE_ERROR_CODE);
    const r3 = await guardedClient.storage.from('logos').createSignedUrl('a.png', 60);
    assert.equal(r3.error?.code, MAINTENANCE_ERROR_CODE);
    assert.equal(rpcCalls, 0);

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
