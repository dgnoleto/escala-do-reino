import { describe, it } from 'node:test';
import assert from 'node:assert/strict';
import { build } from 'esbuild';
import React from 'react';
import TestRenderer, { act } from 'react-test-renderer';
import { pathToFileURL } from 'node:url';
import path from 'node:path';
import fs from 'node:fs';

import {
  deleteTeamRole,
  inactivateTeamRole,
  isDefinitiveLiturgicalError,
  formatTeamRoleActionErrorMessage,
} from '../src/utils/liturgicalCommandService.js';

const cacheDir = path.resolve(process.cwd(), 'node_modules', '.cache');
if (!fs.existsSync(cacheDir)) {
  fs.mkdirSync(cacheDir, { recursive: true });
}
const bundlePath = path.join(cacheDir, 'issue-152-teams-test-bundle.mjs');

await build({
  stdin: {
    contents: `
      export { default as TeamsPage } from './src/components/TeamsPage.jsx';
      export { AuthProvider } from './src/context/AuthContext.jsx';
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
    name: 'issue-152-transport',
    setup(builder) {
      builder.onResolve({ filter: /supabaseClient$/ }, () => ({ path: 'transport', namespace: 'issue152' }));
      builder.onLoad({ filter: /.*/, namespace: 'issue152' }, () => ({
        contents: `
          export const supabase = {
            schema: (...args) => globalThis.__issue152Transport.schema(...args),
            rpc: (...args) => globalThis.__issue152Transport.rpc(...args),
            auth: {
              onAuthStateChange: (...args) => globalThis.__issue152Transport.auth.onAuthStateChange(...args),
              getSession: (...args) => globalThis.__issue152Transport.auth.getSession(...args),
              signOut: (...args) => globalThis.__issue152Transport.auth.signOut(...args),
            }
          };
          export const isSupabaseConfigured = () => true;
        `,
        loader: 'js',
      }));
    },
  }],
});

const { TeamsPage, AuthProvider } = await import(pathToFileURL(bundlePath).href);

function visibleText(node) {
  if (!node) return '';
  if (typeof node === 'string') return node;
  if (Array.isArray(node)) return node.map(visibleText).join(' ');
  if (node.children) return node.children.map(visibleText).join(' ');
  return '';
}

async function mount(element) {
  let renderer;
  await act(async () => {
    renderer = TestRenderer.create(element);
    await new Promise((resolve) => setTimeout(resolve, 25));
  });
  return renderer;
}

function setupEnvironment(options = {}) {
  const items = new Map();
  const storage = {
    getItem: (k) => items.get(k) ?? null,
    setItem: (k, v) => items.set(k, String(v)),
    removeItem: (k) => items.delete(k),
    clear: () => items.clear(),
    key: (i) => [...items.keys()][i] ?? null,
    get length() { return items.size; },
  };

  globalThis.window = {
    sessionStorage: storage,
    addEventListener() {},
    removeEventListener() {},
    dispatchEvent() {},
  };

  globalThis.document = {
    visibilityState: 'visible',
    addEventListener() {},
    removeEventListener() {},
    dispatchEvent() {},
  };

  Object.defineProperty(globalThis, 'navigator', {
    configurable: true,
    value: { onLine: true },
  });

  const rpcCalls = [];
  const user = options.user || { id: 'user-1', email: 'admin@example.com' };
  const churchAccess = options.churchAccess || {
    church_id: 'church-1',
    church_name: 'Igreja Central',
    member_id: 'member-admin',
    is_admin: true,
    status: 'active',
  };

  const executeRpc = async (name, args) => {
    rpcCalls.push({ name, args });
    if (options.rpcHandler) {
      const handled = await options.rpcHandler(name, args);
      if (handled !== undefined) return handled;
    }

    if (name === 'get_my_church_access') {
      return { data: [churchAccess], error: null };
    }
    if (name === 'list_church_teams') {
      return {
        data: [{
          teams: options.teams || [{
            id: 'team-1',
            team_id: 'team-1',
            name: 'Louvor',
            leader_member_id: 'member-leader',
            leader_name: 'Carlos Líder',
            version: 1,
          }],
        }],
        error: null,
      };
    }
    if (name === 'list_church_team_roles') {
      const roles = typeof options.getRoles === 'function'
        ? options.getRoles()
        : (options.roles || [{ id: 'role-1', team_role_id: 'role-1', name: 'Bateria', status: 'active' }]);
      return { data: [{ roles }], error: null };
    }
    if (name === 'list_team_members') {
      return { data: [{ members: [] }], error: null };
    }
    if (name === 'list_church_members_admin' || name === 'list_church_members') {
      return { data: [], error: null };
    }

    return { data: null, error: null };
  };

  globalThis.__issue152Transport = {
    rpc: executeRpc,
    schema: () => ({ rpc: executeRpc }),
    auth: {
      onAuthStateChange: (cb) => {
        cb('SIGNED_IN', { user });
        return { data: { subscription: { unsubscribe: () => {} } } };
      },
      getSession: async () => ({ data: { session: { user } }, error: null }),
      signOut: async () => ({ error: null }),
    },
  };

  return { rpcCalls };
}

function findButtonByText(root, text) {
  return root.findAllByType('button').find((b) => visibleText(b).trim() === text);
}

function findButtonsByText(root, text) {
  return root.findAllByType('button').filter((b) => visibleText(b).trim() === text);
}

async function openFirstTeam(renderer) {
  const teamHeading = renderer.root.findAll((node) => {
    return typeof node.props?.onClick === 'function' && visibleText(node).includes('Louvor');
  })[0];
  assert.ok(teamHeading, 'Equipe Louvor deve estar renderizada para abertura');
  await act(async () => {
    await teamHeading.props.onClick();
  });
}

describe('Issue #152 — Serviço deleteTeamRole e inactivateTeamRole (migração 033)', () => {
  it('1.1 isDefinitiveLiturgicalError classifica P0026, P0027, 40001, 42501, 22023 e 23503 como definitivos', () => {
    for (const code of ['P0026', 'P0027', '40001', '42501', '22023', '23503']) {
      assert.equal(isDefinitiveLiturgicalError({ code, message: `Erro ${code}` }), true, `Código ${code} deve ser definitivo`);
    }
  });

  it('1.2 deleteTeamRole envia parâmetros da 033 e trata retorno jsonb direto', async () => {
    const calls = [];
    const supabase = {
      async rpc(name, params) {
        calls.push({ name, params });
        return {
          data: {
            team_role_id: 'role-1',
            deleted: true,
            removed_assignment_ids: ['asg-1'],
            removed_qualification_ids: ['qual-1'],
          },
          error: null,
        };
      },
    };

    const res = await deleteTeamRole({
      supabase,
      churchId: 'church-1',
      commandId: 'cmd-1',
      teamRoleId: 'role-1',
      confirmFutureRemoval: true,
    });

    assert.equal(res.status, 'SUCCESS');
    assert.deepEqual(res.data, {
      team_role_id: 'role-1',
      deleted: true,
      removed_assignment_ids: ['asg-1'],
      removed_qualification_ids: ['qual-1'],
    });
    assert.equal(calls.length, 1);
    assert.equal(calls[0].name, 'delete_team_role');
    assert.deepEqual(calls[0].params, {
      p_church_id: 'church-1',
      p_command_id: 'cmd-1',
      p_team_role_id: 'role-1',
      p_confirm_future_removal: true,
    });
  });

  it('1.3 deleteTeamRole rejeita resposta nula/incompatível como UNCERTAIN e classifica P0026, P0027 e 40001', async () => {
    const resNull = await deleteTeamRole({
      supabase: { rpc: async () => ({ data: null, error: null }) },
      churchId: 'church-1',
      commandId: 'cmd-null',
      teamRoleId: 'role-1',
    });
    assert.equal(resNull.status, 'UNCERTAIN');

    const resP0027 = await deleteTeamRole({
      supabase: { rpc: async () => ({ data: null, error: { code: 'P0027', message: 'Função vinculada a escalas futuras substituídas.' } }) },
      churchId: 'church-1',
      commandId: 'cmd-p27',
      teamRoleId: 'role-1',
      confirmFutureRemoval: false,
    });
    assert.equal(resP0027.status, 'DEFINITIVE_ERROR');
    assert.equal(resP0027.code, 'P0027');
    assert.equal(resP0027.requiresFutureConfirmation, true);
    assert.match(resP0027.message, /escalas futuras substituídas/i);

    const resP0026 = await deleteTeamRole({
      supabase: { rpc: async () => ({ data: null, error: { code: 'P0026', message: 'Função com escala futura ativa.' } }) },
      churchId: 'church-1',
      commandId: 'cmd-p26',
      teamRoleId: 'role-1',
      confirmFutureRemoval: true,
    });
    assert.equal(resP0026.status, 'DEFINITIVE_ERROR');
    assert.equal(resP0026.code, 'P0026');
    assert.equal(resP0026.blockedRequiresInactivation, true);
    assert.match(resP0026.message, /escala futura ativa.*inativação/i);

    const res40001 = await deleteTeamRole({
      supabase: { rpc: async () => ({ data: null, error: { code: '40001', message: 'Escalas da função mudaram durante a operação.' } }) },
      churchId: 'church-1',
      commandId: 'cmd-40001',
      teamRoleId: 'role-1',
    });
    assert.equal(res40001.status, 'DEFINITIVE_ERROR');
    assert.equal(res40001.code, '40001');
    assert.equal(res40001.concurrencyConflict, true);
    assert.match(res40001.message, /tente novamente/i);

    assert.match(
      formatTeamRoleActionErrorMessage({ code: 'P0026', message: 'Função usada em evento concluído' }),
      /inativação/i
    );
  });

  it('1.4 inactivateTeamRole envia parâmetros da 033 e trata retorno jsonb direto', async () => {
    const calls = [];
    const supabase = {
      async rpc(name, params) {
        calls.push({ name, params });
        return {
          data: {
            team_role_id: 'role-1',
            status: 'inactive',
            already_inactive: false,
          },
          error: null,
        };
      },
    };

    const res = await inactivateTeamRole({
      supabase,
      churchId: 'church-1',
      commandId: 'cmd-inact-1',
      teamRoleId: 'role-1',
    });

    assert.equal(res.status, 'SUCCESS');
    assert.deepEqual(res.data, {
      team_role_id: 'role-1',
      status: 'inactive',
      already_inactive: false,
    });
    assert.equal(calls.length, 1);
    assert.equal(calls[0].name, 'inactivate_team_role');
    assert.deepEqual(calls[0].params, {
      p_church_id: 'church-1',
      p_command_id: 'cmd-inact-1',
      p_team_role_id: 'role-1',
    });
  });

  it('1.5 deleteTeamRole trata 23503 como DEFINITIVE_ERROR com mensagem clara e sem flag de retry/confirmação', async () => {
    const res23503 = await deleteTeamRole({
      supabase: {
        rpc: async () => ({
          data: null,
          error: { code: '23503', message: 'update or delete on table "assignments" violates foreign key constraint' },
        }),
      },
      churchId: 'church-1',
      commandId: 'cmd-23503',
      teamRoleId: 'role-1',
      confirmFutureRemoval: true,
    });

    assert.equal(res23503.status, 'DEFINITIVE_ERROR');
    assert.equal(res23503.code, '23503');
    assert.equal(res23503.concurrencyConflict, false);
    assert.equal(res23503.requiresFutureConfirmation, false);
    assert.equal(res23503.blockedRequiresInactivation, false);
    assert.match(res23503.message, /escalas em uso.*não pode ser excluída/i);
  });
});

describe('Issue #152 — TeamsPage (CA1, CA3 parcial, CA5, P0027, P0026, 40001)', () => {
  it('2.1 CA1: Administrador vê os botões "Excluir função" e "Inativar função"', async (t) => {
    setupEnvironment({
      churchAccess: {
        church_id: 'church-1',
        church_name: 'Igreja Central',
        member_id: 'member-admin',
        is_admin: true,
        status: 'active',
      },
    });

    const renderer = await mount(React.createElement(AuthProvider, null, React.createElement(TeamsPage)));
    t.after(() => act(() => renderer.unmount()));

    await openFirstTeam(renderer);

    assert.ok(findButtonByText(renderer.root, 'Excluir função'), 'Admin deve ver o botão Excluir função');
    assert.ok(findButtonByText(renderer.root, 'Inativar função'), 'Admin deve ver o botão Inativar função');
  });

  it('2.2 CA5: Líder da própria equipe NÃO vê "Excluir função" nem "Inativar função"', async (t) => {
    setupEnvironment({
      user: { id: 'leader-user-id', email: 'lider@example.com' },
      churchAccess: {
        church_id: 'church-1',
        church_name: 'Igreja Central',
        member_id: 'member-leader',
        is_admin: false,
        status: 'active',
      },
      teams: [{
        id: 'team-1',
        team_id: 'team-1',
        name: 'Louvor',
        leader_member_id: 'member-leader',
        leader_name: 'Carlos Líder',
        version: 1,
      }],
    });

    const renderer = await mount(React.createElement(AuthProvider, null, React.createElement(TeamsPage)));
    t.after(() => act(() => renderer.unmount()));

    await openFirstTeam(renderer);

    // Confirma que o líder realmente gerencia a própria equipe (vê Adicionar Função)
    assert.ok(findButtonByText(renderer.root, 'Adicionar Função'), 'Líder da própria equipe deve ver Adicionar Função');
    // Mas NÃO vê Excluir função nem Inativar função
    assert.equal(findButtonsByText(renderer.root, 'Excluir função').length, 0, 'Líder não pode ver Excluir função');
    assert.equal(findButtonsByText(renderer.root, 'Inativar função').length, 0, 'Líder não pode ver Inativar função');
  });

  it('2.3 Exclusão bem-sucedida sem confirmação de escalas futuras recarrega list_church_team_roles', async (t) => {
    let roles = [{ id: 'role-1', team_role_id: 'role-1', name: 'Bateria', status: 'active' }];
    const { rpcCalls } = setupEnvironment({
      getRoles: () => roles,
      rpcHandler: async (name, args) => {
        if (name === 'delete_team_role') {
          roles = [];
          return {
            data: {
              team_role_id: args.p_team_role_id,
              deleted: true,
              removed_assignment_ids: [],
              removed_qualification_ids: [],
            },
            error: null,
          };
        }
        return undefined;
      },
    });

    const renderer = await mount(React.createElement(AuthProvider, null, React.createElement(TeamsPage)));
    t.after(() => act(() => renderer.unmount()));

    await openFirstTeam(renderer);

    await act(async () => {
      findButtonByText(renderer.root, 'Excluir função').props.onClick();
    });

    const confirmBtn = findButtonByText(renderer.root, 'Confirmar Exclusão');
    assert.ok(confirmBtn, 'Modal de confirmação explícita deve abrir');

    await act(async () => {
      await confirmBtn.props.onClick();
    });

    const deleteCalls = rpcCalls.filter((c) => c.name === 'delete_team_role');
    assert.equal(deleteCalls.length, 1);
    assert.equal(deleteCalls[0].args.p_church_id, 'church-1');
    assert.equal(deleteCalls[0].args.p_team_role_id, 'role-1');
    assert.equal(deleteCalls[0].args.p_confirm_future_removal, false);
    assert.ok(deleteCalls[0].args.p_command_id, 'p_command_id deve ser enviado');

    const listRolesCalls = rpcCalls.filter((c) => c.name === 'list_church_team_roles');
    assert.ok(listRolesCalls.length >= 2, 'list_church_team_roles deve ser recarregada após exclusão');
    assert.match(visibleText(renderer.root), /Função técnica "Bateria" excluída!/i);
  });

  it('2.4 Exclusão bem-sucedida com checkbox de confirmação de escalas futuras envia p_confirm_future_removal=true', async (t) => {
    let roles = [{ id: 'role-1', team_role_id: 'role-1', name: 'Bateria', status: 'active' }];
    const { rpcCalls } = setupEnvironment({
      getRoles: () => roles,
      rpcHandler: async (name, args) => {
        if (name === 'delete_team_role') {
          roles = [];
          return {
            data: {
              team_role_id: args.p_team_role_id,
              deleted: true,
              removed_assignment_ids: ['asg-1'],
              removed_qualification_ids: [],
            },
            error: null,
          };
        }
        return undefined;
      },
    });

    const renderer = await mount(React.createElement(AuthProvider, null, React.createElement(TeamsPage)));
    t.after(() => act(() => renderer.unmount()));

    await openFirstTeam(renderer);

    await act(async () => {
      findButtonByText(renderer.root, 'Excluir função').props.onClick();
    });

    const checkbox = renderer.root.findAllByType('input').find((i) => i.props.type === 'checkbox');
    assert.ok(checkbox, 'Checkbox de confirmação de escalas futuras deve existir no modal');
    await act(async () => {
      checkbox.props.onChange({ target: { checked: true } });
    });

    await act(async () => {
      await findButtonByText(renderer.root, 'Confirmar Exclusão').props.onClick();
    });

    const deleteCalls = rpcCalls.filter((c) => c.name === 'delete_team_role');
    assert.equal(deleteCalls.length, 1);
    assert.equal(deleteCalls[0].args.p_confirm_future_removal, true);
    assert.match(visibleText(renderer.root), /Função técnica "Bateria" excluída!/i);
  });

  it('2.5 P0027 leva à confirmação explícita de escalas futuras substituídas e repete chamada com p_confirm_future_removal=true', async (t) => {
    let roles = [{ id: 'role-1', team_role_id: 'role-1', name: 'Bateria', status: 'active' }];
    const { rpcCalls } = setupEnvironment({
      getRoles: () => roles,
      rpcHandler: async (name, args) => {
        if (name === 'delete_team_role') {
          if (!args.p_confirm_future_removal) {
            return {
              data: null,
              error: {
                code: 'P0027',
                message: 'Função vinculada a escalas futuras substituídas. Confirme a remoção dessas escalas para excluir.',
              },
            };
          }
          roles = [];
          return {
            data: {
              team_role_id: args.p_team_role_id,
              deleted: true,
              removed_assignment_ids: ['asg-sub-1'],
              removed_qualification_ids: [],
            },
            error: null,
          };
        }
        return undefined;
      },
    });

    const renderer = await mount(React.createElement(AuthProvider, null, React.createElement(TeamsPage)));
    t.after(() => act(() => renderer.unmount()));

    await openFirstTeam(renderer);

    await act(async () => {
      findButtonByText(renderer.root, 'Excluir função').props.onClick();
    });

    await act(async () => {
      await findButtonByText(renderer.root, 'Confirmar Exclusão').props.onClick();
    });

    // Após P0027, o modal deve exibir o pedido de confirmação sim/não
    assert.match(visibleText(renderer.root), /Confirmar remoção de escalas futuras/i);
    const confirmFutureBtn = findButtonByText(renderer.root, 'Sim, remover e excluir');
    assert.ok(confirmFutureBtn, 'Botão "Sim, remover e excluir" deve aparecer após P0027');

    await act(async () => {
      await confirmFutureBtn.props.onClick();
    });

    const deleteCalls = rpcCalls.filter((c) => c.name === 'delete_team_role');
    assert.equal(deleteCalls.length, 2);
    assert.equal(deleteCalls[0].args.p_confirm_future_removal, false);
    assert.equal(deleteCalls[1].args.p_confirm_future_removal, true);
    assert.notEqual(deleteCalls[0].args.p_command_id, deleteCalls[1].args.p_command_id, 'Segunda chamada deve gerar novo p_command_id');
    assert.match(visibleText(renderer.root), /Função técnica "Bateria" excluída!/i);
  });

  it('2.6 P0026 bloqueia exclusão e oferece inativação; ao aceitar, chama inactivate_team_role e recarrega lista', async (t) => {
    let roles = [{ id: 'role-1', team_role_id: 'role-1', name: 'Bateria', status: 'active' }];
    const { rpcCalls } = setupEnvironment({
      getRoles: () => roles,
      rpcHandler: async (name, args) => {
        if (name === 'delete_team_role') {
          return {
            data: null,
            error: {
              code: 'P0026',
              message: 'Função com escala futura ativa. Não é possível excluir; utilize a inativação.',
            },
          };
        }
        if (name === 'inactivate_team_role') {
          roles = [];
          return {
            data: {
              team_role_id: args.p_team_role_id,
              status: 'inactive',
              already_inactive: false,
            },
            error: null,
          };
        }
        return undefined;
      },
    });

    const renderer = await mount(React.createElement(AuthProvider, null, React.createElement(TeamsPage)));
    t.after(() => act(() => renderer.unmount()));

    await openFirstTeam(renderer);

    await act(async () => {
      findButtonByText(renderer.root, 'Excluir função').props.onClick();
    });

    await act(async () => {
      await findButtonByText(renderer.root, 'Confirmar Exclusão').props.onClick();
    });

    assert.match(visibleText(renderer.root), /Exclusão bloqueada/i);
    assert.match(visibleText(renderer.root), /escala futura ativa/i);

    // No modal de bloqueio, o botão primário "Inativar função" aciona a inativação
    const modalInactivateBtn = findButtonsByText(renderer.root, 'Inativar função').find(
      (b) => String(b.props.className || '').includes('btn-primary')
    );
    assert.ok(modalInactivateBtn, 'Modal de bloqueio P0026 deve oferecer o botão Inativar função');

    await act(async () => {
      await modalInactivateBtn.props.onClick();
    });

    const inactivateCalls = rpcCalls.filter((c) => c.name === 'inactivate_team_role');
    assert.equal(inactivateCalls.length, 1);
    assert.equal(inactivateCalls[0].args.p_church_id, 'church-1');
    assert.equal(inactivateCalls[0].args.p_team_role_id, 'role-1');
    assert.ok(inactivateCalls[0].args.p_command_id);

    const listRolesCalls = rpcCalls.filter((c) => c.name === 'list_church_team_roles');
    assert.ok(listRolesCalls.length >= 2, 'list_church_team_roles deve ser recarregada após inativação');
    assert.match(visibleText(renderer.root), /Função técnica "Bateria" inativada!/i);
  });

  it('2.7 Erro 40001 orienta nova tentativa e permite reenviar exclusão', async (t) => {
    let roles = [{ id: 'role-1', team_role_id: 'role-1', name: 'Bateria', status: 'active' }];
    let attempt = 0;
    const { rpcCalls } = setupEnvironment({
      getRoles: () => roles,
      rpcHandler: async (name, args) => {
        if (name === 'delete_team_role') {
          attempt += 1;
          if (attempt === 1) {
            return {
              data: null,
              error: {
                code: '40001',
                message: 'Escalas da função mudaram durante a operação. Tente novamente.',
              },
            };
          }
          roles = [];
          return {
            data: {
              team_role_id: args.p_team_role_id,
              deleted: true,
              removed_assignment_ids: [],
              removed_qualification_ids: [],
            },
            error: null,
          };
        }
        return undefined;
      },
    });

    const renderer = await mount(React.createElement(AuthProvider, null, React.createElement(TeamsPage)));
    t.after(() => act(() => renderer.unmount()));

    await openFirstTeam(renderer);

    await act(async () => {
      findButtonByText(renderer.root, 'Excluir função').props.onClick();
    });

    await act(async () => {
      await findButtonByText(renderer.root, 'Confirmar Exclusão').props.onClick();
    });

    assert.match(visibleText(renderer.root), /Conflito de atualização/i);
    assert.match(visibleText(renderer.root), /tente novamente/i);

    const retryBtn = findButtonByText(renderer.root, 'Tentar novamente');
    assert.ok(retryBtn, 'Botão "Tentar novamente" deve aparecer em caso de 40001');

    await act(async () => {
      await retryBtn.props.onClick();
    });

    const deleteCalls = rpcCalls.filter((c) => c.name === 'delete_team_role');
    assert.equal(deleteCalls.length, 2);
    assert.notEqual(deleteCalls[0].args.p_command_id, deleteCalls[1].args.p_command_id);
    assert.match(visibleText(renderer.root), /Função técnica "Bateria" excluída!/i);
  });

  it('2.8 Idempotência em UNCERTAIN: falha de rede seguida de retry reutiliza o MESMO p_command_id (exclusão e inativação)', async (t) => {
    let roles = [{ id: 'role-1', team_role_id: 'role-1', name: 'Bateria', status: 'active' }];
    let deleteAttempt = 0;
    let inactivateAttempt = 0;

    const { rpcCalls } = setupEnvironment({
      getRoles: () => roles,
      rpcHandler: async (name, args) => {
        if (name === 'delete_team_role') {
          deleteAttempt += 1;
          if (deleteAttempt === 1) {
            return { data: null, error: { message: 'TypeError: Failed to fetch' } };
          }
          roles = [{ id: 'role-2', team_role_id: 'role-2', name: 'Teclado', status: 'active' }];
          return {
            data: {
              team_role_id: args.p_team_role_id,
              deleted: true,
              removed_assignment_ids: [],
              removed_qualification_ids: [],
            },
            error: null,
          };
        }
        if (name === 'inactivate_team_role') {
          inactivateAttempt += 1;
          if (inactivateAttempt === 1) {
            return { data: null, error: { message: 'TypeError: Failed to fetch' } };
          }
          roles = [];
          return {
            data: {
              team_role_id: args.p_team_role_id,
              status: 'inactive',
              already_inactive: false,
            },
            error: null,
          };
        }
        return undefined;
      },
    });

    const renderer = await mount(React.createElement(AuthProvider, null, React.createElement(TeamsPage)));
    t.after(() => act(() => renderer.unmount()));

    await openFirstTeam(renderer);

    // 1) Exclusão com falha de rede (UNCERTAIN) -> retry com MESMO p_command_id
    await act(async () => {
      findButtonByText(renderer.root, 'Excluir função').props.onClick();
    });
    await act(async () => {
      await findButtonByText(renderer.root, 'Confirmar Exclusão').props.onClick();
    });

    assert.match(visibleText(renderer.root), /Falha de comunicação/i);
    const retryDeleteBtn = findButtonByText(renderer.root, 'Tentar novamente');
    assert.ok(retryDeleteBtn, 'Botão "Tentar novamente" deve aparecer após UNCERTAIN na exclusão');

    await act(async () => {
      await retryDeleteBtn.props.onClick();
    });

    const deleteCalls = rpcCalls.filter((c) => c.name === 'delete_team_role');
    assert.equal(deleteCalls.length, 2);
    assert.equal(
      deleteCalls[0].args.p_command_id,
      deleteCalls[1].args.p_command_id,
      'Retry após UNCERTAIN na exclusão deve reutilizar exatamente o mesmo p_command_id'
    );

    // 2) Inativação com falha de rede (UNCERTAIN) -> retry com MESMO p_command_id
    await act(async () => {
      findButtonByText(renderer.root, 'Inativar função').props.onClick();
    });
    await act(async () => {
      await findButtonByText(renderer.root, 'Confirmar Inativação').props.onClick();
    });

    assert.match(visibleText(renderer.root), /Falha de comunicação/i);
    const retryInactivateBtn = findButtonByText(renderer.root, 'Tentar novamente');
    assert.ok(retryInactivateBtn, 'Botão "Tentar novamente" deve aparecer após UNCERTAIN na inativação');

    await act(async () => {
      await retryInactivateBtn.props.onClick();
    });

    const inactivateCalls = rpcCalls.filter((c) => c.name === 'inactivate_team_role');
    assert.equal(inactivateCalls.length, 2);
    assert.equal(
      inactivateCalls[0].args.p_command_id,
      inactivateCalls[1].args.p_command_id,
      'Retry após UNCERTAIN na inativação deve reutilizar exatamente o mesmo p_command_id'
    );
  });

  it('2.9 Avisos nos modais confirm_delete e confirm_future_removal informam remoção de aptidões e escalas futuras canceladas', async (t) => {
    setupEnvironment({
      rpcHandler: async (name) => {
        if (name === 'delete_team_role') {
          return {
            data: null,
            error: {
              code: 'P0027',
              message: 'Função vinculada a escalas futuras substituídas. Confirme a remoção dessas escalas para excluir.',
            },
          };
        }
        return undefined;
      },
    });

    const renderer = await mount(React.createElement(AuthProvider, null, React.createElement(TeamsPage)));
    t.after(() => act(() => renderer.unmount()));

    await openFirstTeam(renderer);

    // Modal confirm_delete
    await act(async () => {
      findButtonByText(renderer.root, 'Excluir função').props.onClick();
    });

    const confirmDeleteText = visibleText(renderer.root);
    assert.match(
      confirmDeleteText,
      /remove as aptidões dos membros para esta função e as escalas futuras canceladas desta função/i,
      'Modal confirm_delete deve avisar sobre aptidões dos membros e escalas futuras canceladas'
    );

    // Aciona P0027 -> modal confirm_future_removal
    await act(async () => {
      await findButtonByText(renderer.root, 'Confirmar Exclusão').props.onClick();
    });

    const confirmFutureText = visibleText(renderer.root);
    assert.match(confirmFutureText, /Confirmar remoção de escalas futuras/i);
    assert.match(
      confirmFutureText,
      /remove as aptidões dos membros para esta função e as escalas futuras canceladas desta função/i,
      'Modal confirm_future_removal deve avisar sobre aptidões dos membros e escalas futuras canceladas'
    );
  });

  it('2.10 Sucesso da exclusão seguido de falha na recarga mantém mensagem de sucesso, oferece "Atualizar lista" e NÃO oferece retry de escrita', async (t) => {
    let roles = [{ id: 'role-1', team_role_id: 'role-1', name: 'Bateria', status: 'active' }];
    let listRolesCallsCount = 0;

    const { rpcCalls } = setupEnvironment({
      rpcHandler: async (name, args) => {
        if (name === 'list_church_team_roles') {
          listRolesCallsCount += 1;
          if (listRolesCallsCount === 2) {
            return { data: null, error: { message: 'TypeError: Failed to fetch' } };
          }
          return { data: [{ roles }], error: null };
        }
        if (name === 'delete_team_role') {
          roles = [];
          return {
            data: {
              team_role_id: args.p_team_role_id,
              deleted: true,
              removed_assignment_ids: [],
              removed_qualification_ids: [],
            },
            error: null,
          };
        }
        return undefined;
      },
    });

    const renderer = await mount(React.createElement(AuthProvider, null, React.createElement(TeamsPage)));
    t.after(() => act(() => renderer.unmount()));

    await openFirstTeam(renderer);

    await act(async () => {
      findButtonByText(renderer.root, 'Excluir função').props.onClick();
    });
    await act(async () => {
      await findButtonByText(renderer.root, 'Confirmar Exclusão').props.onClick();
    });

    const screenText = visibleText(renderer.root);
    assert.match(screenText, /Função técnica "Bateria" excluída!/i, 'Mensagem de sucesso deve permanecer visível');
    assert.match(screenText, /Função excluída, mas não foi possível atualizar a lista\./i, 'Aviso de falha na recarga deve aparecer');
    assert.equal(findButtonsByText(renderer.root, 'Tentar novamente').length, 0, 'NÃO deve oferecer Tentar novamente de escrita');
    assert.doesNotMatch(screenText, /Falha de comunicação/i, 'Modal de escrita não deve ser reaberto');

    const refreshBtn = findButtonByText(renderer.root, 'Atualizar lista');
    assert.ok(refreshBtn, 'Botão "Atualizar lista" (somente leitura) deve aparecer');

    await act(async () => {
      await refreshBtn.props.onClick();
    });

    assert.equal(rpcCalls.filter((c) => c.name === 'delete_team_role').length, 1, 'Atualizar lista NÃO pode repetir delete_team_role');
    assert.equal(rpcCalls.filter((c) => c.name === 'list_church_team_roles').length, 3, 'Atualizar lista deve refazer apenas a leitura');
    assert.equal(findButtonsByText(renderer.root, 'Atualizar lista').length, 0, 'Aviso de recarga deve sumir após leitura bem-sucedida');
  });

  it('2.11 Após exclusão com removed_qualification_ids, a aptidão removida some do cartão do membro', async (t) => {
    let roles = [
      { id: 'role-1', team_role_id: 'role-1', name: 'Bateria', status: 'active' },
      { id: 'role-2', team_role_id: 'role-2', name: 'Teclado', status: 'active' },
    ];

    setupEnvironment({
      getRoles: () => roles,
      rpcHandler: async (name, args) => {
        if (name === 'list_team_members') {
          return {
            data: [{
              members: [{
                id: 'tm-1',
                membership_id: 'tm-1',
                member_id: 'm-1',
                display_name: 'João Músico',
                is_team_leader: false,
              }],
            }],
            error: null,
          };
        }
        if (name === 'list_member_qualifications') {
          return {
            data: [{
              qualifications: [
                { id: 'qual-1', qualification_id: 'qual-1', team_id: 'team-1', team_role_id: 'role-1', role_name: 'Bateria', status: 'active' },
                { id: 'qual-2', qualification_id: 'qual-2', team_id: 'team-1', team_role_id: 'role-2', role_name: 'Teclado', status: 'active' },
              ],
            }],
            error: null,
          };
        }
        if (name === 'delete_team_role') {
          roles = [{ id: 'role-2', team_role_id: 'role-2', name: 'Teclado', status: 'active' }];
          return {
            data: {
              team_role_id: args.p_team_role_id,
              deleted: true,
              removed_assignment_ids: [],
              removed_qualification_ids: ['qual-1'],
            },
            error: null,
          };
        }
        return undefined;
      },
    });

    const renderer = await mount(React.createElement(AuthProvider, null, React.createElement(TeamsPage)));
    t.after(() => act(() => renderer.unmount()));

    await openFirstTeam(renderer);

    // Antes da exclusão, o cartão do membro exibe a aptidão Bateria e Teclado
    const beforeBadges = renderer.root.findAllByType('span').map((s) => visibleText(s).trim());
    assert.ok(beforeBadges.includes('Bateria'), 'Cartão do membro deve exibir aptidão Bateria antes da exclusão');
    assert.ok(beforeBadges.includes('Teclado'), 'Cartão do membro deve exibir aptidão Teclado antes da exclusão');

    const deleteBateriaBtn = renderer.root.findAllByType('button').find(
      (b) => b.props['aria-label'] === 'Excluir função Bateria'
    );
    assert.ok(deleteBateriaBtn);

    await act(async () => {
      deleteBateriaBtn.props.onClick();
    });
    await act(async () => {
      await findButtonByText(renderer.root, 'Confirmar Exclusão').props.onClick();
    });

    const afterBadges = renderer.root.findAllByType('span').map((s) => visibleText(s).trim());
    assert.equal(afterBadges.includes('Bateria'), false, 'Aptidão Bateria removida deve sumir do cartão do membro');
    assert.ok(afterBadges.includes('Teclado'), 'Outra aptidão Teclado do membro deve permanecer intacta');
  });

  it('2.12 Erro 23503 na exclusão fecha o modal com mensagem definitiva e NÃO oferece retry', async (t) => {
    const { rpcCalls } = setupEnvironment({
      rpcHandler: async (name) => {
        if (name === 'delete_team_role') {
          return {
            data: null,
            error: {
              code: '23503',
              message: 'update or delete on table "assignments" violates foreign key constraint',
            },
          };
        }
        return undefined;
      },
    });

    const renderer = await mount(React.createElement(AuthProvider, null, React.createElement(TeamsPage)));
    t.after(() => act(() => renderer.unmount()));

    await openFirstTeam(renderer);

    await act(async () => {
      findButtonByText(renderer.root, 'Excluir função').props.onClick();
    });
    await act(async () => {
      await findButtonByText(renderer.root, 'Confirmar Exclusão').props.onClick();
    });

    const screenText = visibleText(renderer.root);
    assert.match(screenText, /escalas em uso.*não pode ser excluída/i, 'Mensagem de erro 23503 deve aparecer na tela');
    assert.equal(
      renderer.root.findAll((n) => n.props?.className === 'modal-backdrop').length,
      0,
      'Modal de exclusão deve ser fechado em 23503 (sem modal de retry)'
    );
    assert.doesNotMatch(screenText, /Falha de comunicação|Conflito de atualização/i, '23503 não deve abrir modal de retry');
    assert.equal(rpcCalls.filter((c) => c.name === 'delete_team_role').length, 1);
  });

  it('2.13 Resposta tardia de recarga da Equipe 1 não sobrescreve a lista da Equipe 2 após troca de equipe', async (t) => {
    let resolveDelayedTeam1Reload;
    let team1RoleCalls = 0;

    setupEnvironment({
      teams: [
        { id: 'team-1', team_id: 'team-1', name: 'Louvor', leader_member_id: 'member-leader', leader_name: 'Carlos Líder', version: 1 },
        { id: 'team-2', team_id: 'team-2', name: 'Mídia', leader_member_id: null, leader_name: null, version: 1 },
      ],
      rpcHandler: async (name, args) => {
        if (name === 'list_church_team_roles') {
          if (args.p_team_id === 'team-1') {
            team1RoleCalls += 1;
            if (team1RoleCalls === 1) {
              return { data: [{ roles: [{ id: 'role-1', team_role_id: 'role-1', name: 'Bateria', status: 'active' }] }], error: null };
            }
            // Segunda leitura da Equipe 1 (recarga pós-exclusão) fica pendente até depois da troca para Equipe 2
            return new Promise((resolve) => {
              resolveDelayedTeam1Reload = () => resolve({
                data: [{ roles: [{ id: 'role-stale', team_role_id: 'role-stale', name: 'Função Atrasada Louvor', status: 'active' }] }],
                error: null,
              });
            });
          }
          if (args.p_team_id === 'team-2') {
            return { data: [{ roles: [{ id: 'role-midia', team_role_id: 'role-midia', name: 'Projeção', status: 'active' }] }], error: null };
          }
        }
        if (name === 'delete_team_role') {
          return {
            data: {
              team_role_id: args.p_team_role_id,
              deleted: true,
              removed_assignment_ids: [],
              removed_qualification_ids: [],
            },
            error: null,
          };
        }
        return undefined;
      },
    });

    const renderer = await mount(React.createElement(AuthProvider, null, React.createElement(TeamsPage)));
    t.after(() => act(() => renderer.unmount()));

    // Abre Equipe 1 (Louvor)
    await openFirstTeam(renderer);
    assert.match(visibleText(renderer.root), /Bateria/);

    // Dispara exclusão em Louvor (recarga pós-exclusão fica pendente)
    await act(async () => {
      findButtonByText(renderer.root, 'Excluir função').props.onClick();
    });

    let pendingDeletePromise;
    await act(async () => {
      pendingDeletePromise = findButtonByText(renderer.root, 'Confirmar Exclusão').props.onClick();
      await new Promise((resolve) => setTimeout(resolve, 15));
    });
    assert.ok(resolveDelayedTeam1Reload, 'Recarga da Equipe 1 deve estar pendente');

    // Troca para Equipe 2 (Mídia) antes de resolver a recarga tardia de Louvor
    const team2Heading = renderer.root.findAll((node) => {
      return typeof node.props?.onClick === 'function' && visibleText(node).includes('Mídia');
    })[0];
    assert.ok(team2Heading, 'Equipe Mídia deve estar renderizada');

    await act(async () => {
      await team2Heading.props.onClick();
      await new Promise((resolve) => setTimeout(resolve, 15));
    });
    assert.match(visibleText(renderer.root), /Projeção/, 'Equipe Mídia deve exibir sua função Projeção');

    // Agora resolve a recarga tardia da Equipe 1
    await act(async () => {
      resolveDelayedTeam1Reload();
      await pendingDeletePromise;
    });

    const finalText = visibleText(renderer.root);
    assert.match(finalText, /Projeção/, 'Lista da Equipe 2 (Mídia) deve permanecer intacta');
    assert.doesNotMatch(finalText, /Função Atrasada Louvor/, 'Resposta tardia da Equipe 1 NÃO pode sobrescrever a Equipe 2');
  });

  it('2.14 Ordem das recargas: Alpha e Beta; leitura A (com Beta) pendente; exclui Beta -> leitura B (vazia) responde antes de A; Beta não reaparece', async (t) => {
    let resolveReadA;
    let listCalls = 0;

    setupEnvironment({
      rpcHandler: async (name, args) => {
        if (name === 'list_church_team_roles') {
          listCalls += 1;
          if (listCalls === 1) {
            return {
              data: [{
                roles: [
                  { id: 'role-alpha', team_role_id: 'role-alpha', name: 'Alpha', status: 'active' },
                  { id: 'role-beta', team_role_id: 'role-beta', name: 'Beta', status: 'active' },
                ],
              }],
              error: null,
            };
          }
          if (listCalls === 2) {
            // Leitura A (após excluir Alpha): fica pendente e depois devolve Beta
            return new Promise((resolve) => {
              resolveReadA = () => resolve({
                data: [{
                  roles: [{ id: 'role-beta', team_role_id: 'role-beta', name: 'Beta', status: 'active' }],
                }],
                error: null,
              });
            });
          }
          // Leitura B (após excluir Beta): responde imediatamente com lista vazia
          return { data: [{ roles: [] }], error: null };
        }
        if (name === 'delete_team_role') {
          return {
            data: {
              team_role_id: args.p_team_role_id,
              deleted: true,
              removed_assignment_ids: [],
              removed_qualification_ids: [],
            },
            error: null,
          };
        }
        return undefined;
      },
    });

    const renderer = await mount(React.createElement(AuthProvider, null, React.createElement(TeamsPage)));
    t.after(() => act(() => renderer.unmount()));

    await openFirstTeam(renderer);

    // 1) Exclui Alpha -> leitura A fica pendente
    const deleteAlphaBtn = renderer.root.findAllByType('button').find((b) => b.props['aria-label'] === 'Excluir função Alpha');
    await act(async () => {
      deleteAlphaBtn.props.onClick();
    });

    let deleteAlphaPromise;
    await act(async () => {
      deleteAlphaPromise = findButtonByText(renderer.root, 'Confirmar Exclusão').props.onClick();
      await new Promise((resolve) => setTimeout(resolve, 15));
    });
    assert.ok(resolveReadA, 'Leitura A deve estar pendente');

    // Enquanto leitura A está pendente (refreshingRolesOnly = true), botões de ação ficam desabilitados na UI
    const deleteBetaBtn = renderer.root.findAllByType('button').find((b) => b.props['aria-label'] === 'Excluir função Beta');
    assert.equal(deleteBetaBtn.props.disabled, true, 'Botão Excluir função Beta deve estar desabilitado durante refreshingRolesOnly');

    // 2) Exclui Beta (defesa em profundidade do contador de sequência) -> leitura B (vazia) responde primeiro
    await act(async () => {
      deleteBetaBtn.props.onClick();
    });
    await act(async () => {
      await findButtonByText(renderer.root, 'Confirmar Exclusão').props.onClick();
    });

    assert.match(visibleText(renderer.root), /Nenhuma função cadastrada\./i, 'Leitura B (vazia) deve ter sido aplicada');

    // 3) Agora resolve a leitura A atrasada (contendo Beta) -> deve ser descartada por rolesLoadSeqRef
    await act(async () => {
      resolveReadA();
      await deleteAlphaPromise;
    });

    const finalText = visibleText(renderer.root);
    assert.match(finalText, /Nenhuma função cadastrada\./i, 'Lista final deve permanecer vazia');
    assert.equal(
      renderer.root.findAllByType('button').filter((b) => visibleText(b).trim() === 'Beta').length,
      0,
      'Beta não pode reaparecer após resposta atrasada da leitura A'
    );
  });

  it('2.15 Leitura antiga da Equipe 1 resolvida após desselecionar e voltar à Equipe 1 com leitura nova é ignorada', async (t) => {
    let resolveOldRead;
    let team1Calls = 0;

    setupEnvironment({
      rpcHandler: async (name, args) => {
        if (name === 'list_church_team_roles' && args.p_team_id === 'team-1') {
          team1Calls += 1;
          if (team1Calls === 1) {
            return { data: [{ roles: [{ id: 'role-1', team_role_id: 'role-1', name: 'Bateria', status: 'active' }] }], error: null };
          }
          if (team1Calls === 2) {
            // Leitura antiga pós-exclusão fica pendente
            return new Promise((resolve) => {
              resolveOldRead = () => resolve({
                data: [{ roles: [{ id: 'role-old', team_role_id: 'role-old', name: 'Função Antiga Equipe 1', status: 'active' }] }],
                error: null,
              });
            });
          }
          // Leitura nova ao voltar para a Equipe 1
          return { data: [{ roles: [{ id: 'role-new', team_role_id: 'role-new', name: 'Função Nova Equipe 1', status: 'active' }] }], error: null };
        }
        if (name === 'delete_team_role') {
          return {
            data: {
              team_role_id: args.p_team_role_id,
              deleted: true,
              removed_assignment_ids: [],
              removed_qualification_ids: [],
            },
            error: null,
          };
        }
        return undefined;
      },
    });

    const renderer = await mount(React.createElement(AuthProvider, null, React.createElement(TeamsPage)));
    t.after(() => act(() => renderer.unmount()));

    await openFirstTeam(renderer);

    // Dispara exclusão para deixar leitura antiga (chamada 2) pendente
    await act(async () => {
      findButtonByText(renderer.root, 'Excluir função').props.onClick();
    });
    let deletePromise;
    await act(async () => {
      deletePromise = findButtonByText(renderer.root, 'Confirmar Exclusão').props.onClick();
      await new Promise((resolve) => setTimeout(resolve, 15));
    });
    assert.ok(resolveOldRead, 'Leitura antiga da Equipe 1 deve estar pendente');

    // Desseleciona Equipe 1 (toggle) e volta para a Equipe 1
    await openFirstTeam(renderer); // fecha
    await openFirstTeam(renderer); // reabre (chamada 3 -> Função Nova Equipe 1)

    assert.match(visibleText(renderer.root), /Função Nova Equipe 1/);

    // Agora resolve a leitura antiga (chamada 2) -> deve ser descartada pelo contador de sequência
    await act(async () => {
      resolveOldRead();
      await deletePromise;
    });

    const finalText = visibleText(renderer.root);
    assert.match(finalText, /Função Nova Equipe 1/, 'Lista nova da Equipe 1 deve permanecer');
    assert.doesNotMatch(finalText, /Função Antiga Equipe 1/, 'Leitura antiga da mesma equipe deve ser ignorada');
  });

  it('2.16 Recarga após criar função com resposta antiga pendente não sobrescreve a lista mais recente', async (t) => {
    let resolveCreateReload;
    let listCalls = 0;

    setupEnvironment({
      rpcHandler: async (name, args) => {
        if (name === 'list_church_team_roles') {
          listCalls += 1;
          if (listCalls === 1) {
            return { data: [{ roles: [{ id: 'role-1', team_role_id: 'role-1', name: 'Bateria', status: 'active' }] }], error: null };
          }
          if (listCalls === 2) {
            // Recarga pós-criação fica pendente e devolveria uma lista desatualizada
            return new Promise((resolve) => {
              resolveCreateReload = () => resolve({
                data: [{ roles: [{ id: 'role-stale-create', team_role_id: 'role-stale-create', name: 'Lista Antiga Criação', status: 'active' }] }],
                error: null,
              });
            });
          }
          // Leitura mais recente (ao reabrir a equipe)
          return { data: [{ roles: [{ id: 'role-fresh', team_role_id: 'role-fresh', name: 'Lista Mais Recente', status: 'active' }] }], error: null };
        }
        if (name === 'create_team_role') {
          return {
            data: [{
              command_id: args.p_command_id,
              church_id: args.p_church_id,
              action: 'create_team_role',
              created_at: '2026-12-26T16:00:00.000Z',
              result_entity_id: 'role-created',
              result_payload: { role_id: 'role-created', team_id: args.p_team_id, name: args.p_name },
            }],
            error: null,
          };
        }
        return undefined;
      },
    });

    const renderer = await mount(React.createElement(AuthProvider, null, React.createElement(TeamsPage)));
    t.after(() => act(() => renderer.unmount()));

    await openFirstTeam(renderer);

    // Preenche e submete criação de função técnica -> recarga pós-criação (chamada 2) fica pendente
    const roleInput = renderer.root.findAllByType('input').find(
      (i) => String(i.props.placeholder || '').includes('Nome da função')
    );
    assert.ok(roleInput, 'Input de nova função deve existir');
    await act(async () => {
      roleInput.props.onChange({ target: { value: 'Violão' } });
    });

    const roleForm = renderer.root.findAllByType('form')[0];
    let createPromise;
    await act(async () => {
      createPromise = roleForm.props.onSubmit({ preventDefault() {} });
      await new Promise((resolve) => setTimeout(resolve, 15));
    });
    assert.ok(resolveCreateReload, 'Recarga pós-criação deve estar pendente');

    // Fecha e reabre a equipe -> dispara chamada 3 (mais recente)
    await openFirstTeam(renderer);
    await openFirstTeam(renderer);
    assert.match(visibleText(renderer.root), /Lista Mais Recente/);

    // Agora resolve a recarga antiga pós-criação (chamada 2) -> não pode sobrescrever
    await act(async () => {
      resolveCreateReload();
      await createPromise;
    });

    const finalText = visibleText(renderer.root);
    assert.match(finalText, /Lista Mais Recente/, 'Lista mais recente deve permanecer intacta');
    assert.doesNotMatch(finalText, /Lista Antiga Criação/, 'Resposta antiga pós-criação deve ser descartada');
  });

  it('2.17 Troca de equipe com refreshingRolesOnly=true reseta refreshingRolesOnly para false e não trava botões', async (t) => {
    let resolveTeam1Reload;
    let team1Calls = 0;

    setupEnvironment({
      teams: [
        { id: 'team-1', team_id: 'team-1', name: 'Louvor', leader_member_id: 'member-leader', leader_name: 'Carlos Líder', version: 1 },
        { id: 'team-2', team_id: 'team-2', name: 'Mídia', leader_member_id: null, leader_name: null, version: 1 },
      ],
      rpcHandler: async (name, args) => {
        if (name === 'list_church_team_roles') {
          if (args.p_team_id === 'team-1') {
            team1Calls += 1;
            if (team1Calls === 1) {
              return { data: [{ roles: [{ id: 'role-1', team_role_id: 'role-1', name: 'Bateria', status: 'active' }] }], error: null };
            }
            // Recarga pós-exclusão da Equipe 1 fica pendente (mantendo refreshingRolesOnly = true)
            return new Promise((resolve) => {
              resolveTeam1Reload = () => resolve({ data: [{ roles: [] }], error: null });
            });
          }
          if (args.p_team_id === 'team-2') {
            return { data: [{ roles: [{ id: 'role-midia', team_role_id: 'role-midia', name: 'Projeção', status: 'active' }] }], error: null };
          }
        }
        if (name === 'delete_team_role') {
          return {
            data: {
              team_role_id: args.p_team_role_id,
              deleted: true,
              removed_assignment_ids: [],
              removed_qualification_ids: [],
            },
            error: null,
          };
        }
        return undefined;
      },
    });

    const renderer = await mount(React.createElement(AuthProvider, null, React.createElement(TeamsPage)));
    t.after(() => act(() => renderer.unmount()));

    await openFirstTeam(renderer);

    // Exclui função na Equipe 1 -> refreshingRolesOnly fica true
    await act(async () => {
      findButtonByText(renderer.root, 'Excluir função').props.onClick();
    });
    let deletePromise;
    await act(async () => {
      deletePromise = findButtonByText(renderer.root, 'Confirmar Exclusão').props.onClick();
      await new Promise((resolve) => setTimeout(resolve, 15));
    });
    assert.ok(resolveTeam1Reload, 'Recarga da Equipe 1 deve estar pendente');
    assert.equal(
      findButtonByText(renderer.root, 'Excluir função').props.disabled,
      true,
      'Na Equipe 1, botão Excluir função deve estar desabilitado enquanto refreshingRolesOnly=true'
    );

    // Troca para Equipe 2 enquanto a leitura da Equipe 1 ainda está pendente
    const team2Heading = renderer.root.findAll((node) => {
      return typeof node.props?.onClick === 'function' && visibleText(node).includes('Mídia');
    })[0];
    await act(async () => {
      await team2Heading.props.onClick();
      await new Promise((resolve) => setTimeout(resolve, 15));
    });

    const deleteMidiaBtn = renderer.root.findAllByType('button').find(
      (b) => b.props['aria-label'] === 'Excluir função Projeção'
    );
    assert.ok(deleteMidiaBtn, 'Botão Excluir função Projeção deve aparecer na Equipe 2');
    assert.equal(
      deleteMidiaBtn.props.disabled,
      false,
      'Ao trocar de equipe, refreshingRolesOnly deve voltar a false e não travar botões'
    );

    // Limpa promise pendente da Equipe 1
    await act(async () => {
      resolveTeam1Reload();
      await deletePromise;
    });
  });
});
