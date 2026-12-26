import { describe, it } from 'node:test';
import assert from 'node:assert/strict';
import { build } from 'esbuild';
import React from 'react';
import TestRenderer, { act } from 'react-test-renderer';
import { pathToFileURL } from 'node:url';
import path from 'node:path';
import fs from 'node:fs';

const cacheDir = path.resolve(process.cwd(), 'node_modules', '.cache');
if (!fs.existsSync(cacheDir)) {
  fs.mkdirSync(cacheDir, { recursive: true });
}
const bundlePath = path.join(cacheDir, 'issue-180-teams-test-bundle.mjs');

await build({
  stdin: {
    contents: `
      export { default as TeamsPage } from './src/components/TeamsPage.jsx';
      export { AuthProvider, useAuth } from './src/context/AuthContext.jsx';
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
    name: 'issue-180-transport',
    setup(builder) {
      builder.onResolve({ filter: /supabaseClient$/ }, () => ({ path: 'transport', namespace: 'issue180' }));
      builder.onLoad({ filter: /.*/, namespace: 'issue180' }, () => ({
        contents: `
          export const supabase = {
            schema: (...args) => globalThis.__issue180Transport.schema(...args),
            rpc: (...args) => globalThis.__issue180Transport.rpc(...args),
            auth: {
              onAuthStateChange: (...args) => globalThis.__issue180Transport.auth.onAuthStateChange(...args),
              getSession: (...args) => globalThis.__issue180Transport.auth.getSession(...args),
              signOut: (...args) => globalThis.__issue180Transport.auth.signOut(...args),
            }
          };
          export const isSupabaseConfigured = () => true;
        `,
        loader: 'js',
      }));
    },
  }],
});

const { TeamsPage, AuthProvider, useAuth } = await import(pathToFileURL(bundlePath).href);

function visibleText(node) {
  if (!node) return '';
  if (typeof node === 'string') return node;
  if (Array.isArray(node)) return node.map(visibleText).join(' ');
  if (node.children) return node.children.map(visibleText).join(' ');
  return '';
}

function deferred() {
  let resolve;
  let reject;
  const promise = new Promise((res, rej) => {
    resolve = res;
    reject = rej;
  });
  return { promise, resolve, reject };
}

async function flush(ms = 25) {
  await act(async () => {
    await new Promise((resolve) => setTimeout(resolve, ms));
  });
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

  const windowListeners = new Map();
  globalThis.window = {
    sessionStorage: storage,
    addEventListener(evt, cb) {
      if (!windowListeners.has(evt)) windowListeners.set(evt, []);
      windowListeners.get(evt).push(cb);
    },
    removeEventListener(evt, cb) {
      const arr = windowListeners.get(evt);
      if (arr) {
        const idx = arr.indexOf(cb);
        if (idx >= 0) arr.splice(idx, 1);
      }
    },
    dispatchEvent(evt) {
      const type = typeof evt === 'string' ? evt : evt.type;
      const arr = windowListeners.get(type) || [];
      for (const cb of arr) cb(evt);
    },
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
  const user = options.user || { id: 'user-admin', email: 'admin@example.com' };
  const churchAccessList = options.churchAccessList || [{
    church_id: 'church-1',
    church_name: 'Igreja A',
    member_id: 'member-admin',
    is_admin: true,
    status: 'active',
  }];

  const executeRpc = async (name, args) => {
    rpcCalls.push({ name, args });
    if (options.rpcHandler) {
      const handled = await options.rpcHandler(name, args);
      if (handled !== undefined) return handled;
    }

    if (name === 'get_my_church_access') {
      return { data: churchAccessList, error: null };
    }
    if (name === 'list_church_teams') {
      return {
        data: [{
          teams: options.teams || [{
            id: 'team-a',
            team_id: 'team-a',
            name: 'Equipe A',
            leader_member_id: 'member-leader-a',
            leader_name: 'Líder A',
            version: 1,
          }],
        }],
        error: null,
      };
    }
    if (name === 'list_church_team_roles') {
      return { data: [{ roles: [] }], error: null };
    }
    if (name === 'list_team_members') {
      return { data: [{ members: [] }], error: null };
    }
    if (name === 'list_member_qualifications') {
      return { data: [{ qualifications: [] }], error: null };
    }
    if (name === 'list_church_members_admin' || name === 'list_church_members') {
      return { data: [], error: null };
    }
    return { data: null, error: null };
  };

  globalThis.__issue180Transport = {
    schema: () => ({ rpc: executeRpc }),
    rpc: executeRpc,
    auth: {
      onAuthStateChange: () => ({ data: { subscription: { unsubscribe() {} } } }),
      getSession: async () => ({
        data: { session: { user, access_token: 'tok-180' } },
        error: null,
      }),
      signOut: async () => ({ error: null }),
    },
  };

  return { rpcCalls };
}

function findButtonByText(root, label) {
  return root.findAllByType('button').find((b) => visibleText(b).includes(label));
}

describe('Issue #180 — Versionamento de leituras e cancelamento manual em TeamsPage', () => {
  it('1. descarta resposta tardia de loadTeams na mesma igreja', async () => {
    const firstTeamsRead = deferred();
    const secondTeamsRead = deferred();
    let teamsCallCount = 0;

    setupEnvironment({
      rpcHandler: async (name, args) => {
        if (name === 'list_church_teams') {
          teamsCallCount += 1;
          if (teamsCallCount === 1) return firstTeamsRead.promise;
          if (teamsCallCount === 2) return secondTeamsRead.promise;
        }
        if (name === 'create_church_team') {
          return {
            data: [{
              command_id: args.p_command_id,
              church_id: args.p_church_id,
              action: 'create_church_team',
              result_entity_id: 'team-nova',
              created_at: new Date().toISOString(),
              result_payload: { team_id: 'team-nova' },
            }],
            error: null,
          };
        }
        return undefined;
      },
    });

    const renderer = await mount(
      React.createElement(AuthProvider, null, React.createElement(TeamsPage, { onBack: () => {} }))
    );

    assert.equal(teamsCallCount, 1);

    // Dispara segunda leitura de loadTeams na mesma igreja criando uma equipe enquanto a 1a leitura ainda está pendente
    const newTeamBtn = findButtonByText(renderer.root, 'Nova Equipe');
    assert.ok(newTeamBtn, 'Botão Nova Equipe deve estar disponível');
    await act(async () => {
      newTeamBtn.props.onClick();
    });

    const nameInput = renderer.root.findAllByType('input').find((i) => i.props.type === 'text');
    assert.ok(nameInput, 'Campo de nome da nova equipe deve existir');
    await act(async () => {
      nameInput.props.onChange({ target: { value: 'Equipe Mais Recente' } });
    });

    const form = renderer.root.findByType('form');
    await act(async () => {
      form.props.onSubmit({ preventDefault() {} });
      await new Promise((r) => setTimeout(r, 20));
    });
    assert.equal(teamsCallCount, 2, 'Segunda leitura de loadTeams deve ter sido disparada');

    // Segunda leitura (mais recente) resolve primeiro
    await act(async () => {
      secondTeamsRead.resolve({
        data: [{
          teams: [{
            id: 'team-nova',
            team_id: 'team-nova',
            name: 'Equipe Mais Recente',
            leader_member_id: 'm1',
            leader_name: 'Líder Novo',
            version: 2,
          }],
        }],
        error: null,
      });
      await new Promise((r) => setTimeout(r, 20));
    });

    assert.ok(visibleText(renderer.toJSON()).includes('Equipe Mais Recente'));

    // Primeira leitura (vencida) resolve depois — deve ser descartada
    await act(async () => {
      firstTeamsRead.resolve({
        data: [{
          teams: [{
            id: 'team-antiga',
            team_id: 'team-antiga',
            name: 'Equipe Antiga Vencida',
            leader_member_id: 'm0',
            leader_name: 'Líder Antigo',
            version: 1,
          }],
        }],
        error: null,
      });
      await new Promise((r) => setTimeout(r, 20));
    });

    const text = visibleText(renderer.toJSON());
    assert.ok(text.includes('Equipe Mais Recente'), 'Lista mais recente deve permanecer');
    assert.ok(!text.includes('Equipe Antiga Vencida'), 'Resposta tardia da 1a leitura não pode sobrescrever a lista');

    await act(async () => {
      renderer.unmount();
    });
  });

  it('2. descarta resposta tardia no cenário A -> B -> A em loadTeamDetails (funções, integrantes e aptidões)', async () => {
    const firstARoles = deferred();
    const firstAMembers = deferred();
    let teamACalls = 0;

    setupEnvironment({
      teams: [
        { id: 'team-a', team_id: 'team-a', name: 'Equipe A', leader_member_id: 'm-la', leader_name: 'Líder A', version: 1 },
        { id: 'team-b', team_id: 'team-b', name: 'Equipe B', leader_member_id: 'm-lb', leader_name: 'Líder B', version: 1 },
      ],
      rpcHandler: async (name, args) => {
        if (name === 'list_church_team_roles') {
          if (args.p_team_id === 'team-a') {
            teamACalls += 1;
            if (teamACalls === 1) return firstARoles.promise;
            return {
              data: [{ roles: [{ id: 'role-a-new', team_role_id: 'role-a-new', name: 'Função Nova A', status: 'active' }] }],
              error: null,
            };
          }
          if (args.p_team_id === 'team-b') {
            return {
              data: [{ roles: [{ id: 'role-b', team_role_id: 'role-b', name: 'Função B', status: 'active' }] }],
              error: null,
            };
          }
        }
        if (name === 'list_team_members') {
          if (args.p_team_id === 'team-a') {
            if (teamACalls === 1) return firstAMembers.promise;
            return {
              data: [{ members: [{ member_id: 'mem-a-new', display_name: 'Integrante Novo A' }] }],
              error: null,
            };
          }
          if (args.p_team_id === 'team-b') {
            return {
              data: [{ members: [{ member_id: 'mem-b', display_name: 'Integrante B' }] }],
              error: null,
            };
          }
        }
        if (name === 'list_member_qualifications') {
          if (args.p_member_id === 'mem-a-new') {
            return {
              data: [{ qualifications: [{ team_id: 'team-a', team_role_id: 'role-a-new', role_name: 'Função Nova A', status: 'active' }] }],
              error: null,
            };
          }
          return { data: [{ qualifications: [] }], error: null };
        }
        return undefined;
      },
    });

    const renderer = await mount(
      React.createElement(AuthProvider, null, React.createElement(TeamsPage, { onBack: () => {} }))
    );

    // 1. Abre Equipe A (1a leitura fica pendente)
    const headerA = renderer.root.findAllByType('div').find(
      (d) => typeof d.props.onClick === 'function' && visibleText(d).includes('Equipe A')
    );
    assert.ok(headerA, 'Card da Equipe A deve existir');
    await act(async () => {
      headerA.props.onClick();
    });

    // 2. Troca para Equipe B
    const headerB = renderer.root.findAllByType('div').find(
      (d) => typeof d.props.onClick === 'function' && visibleText(d).includes('Equipe B')
    );
    assert.ok(headerB, 'Card da Equipe B deve existir');
    await act(async () => {
      headerB.props.onClick();
    });
    await flush();

    // 3. Volta para Equipe A (2a leitura resolve com dados novos)
    const headerA2 = renderer.root.findAllByType('div').find(
      (d) => typeof d.props.onClick === 'function' && visibleText(d).includes('Equipe A')
    );
    await act(async () => {
      headerA2.props.onClick();
    });
    await flush();

    let text = visibleText(renderer.toJSON());
    assert.ok(text.includes('Função Nova A'), '2a leitura da Equipe A deve exibir Função Nova A');
    assert.ok(text.includes('Integrante Novo A'), '2a leitura da Equipe A deve exibir Integrante Novo A');

    // 4. Agora resolve a 1a leitura vencida da Equipe A — deve ser descartada
    await act(async () => {
      firstARoles.resolve({
        data: [{ roles: [{ id: 'role-a-old', team_role_id: 'role-a-old', name: 'Função Antiga Vencida A', status: 'active' }] }],
        error: null,
      });
      firstAMembers.resolve({
        data: [{ members: [{ member_id: 'mem-a-old', display_name: 'Integrante Antigo Vencido A' }] }],
        error: null,
      });
      await new Promise((r) => setTimeout(r, 25));
    });

    text = visibleText(renderer.toJSON());
    assert.ok(text.includes('Função Nova A'), 'Função Nova A deve permanecer intacta');
    assert.ok(text.includes('Integrante Novo A'), 'Integrante Novo A deve permanecer intacto');
    assert.ok(!text.includes('Função Antiga Vencida A'), 'Funções vencidas da 1a leitura de A não podem sobrescrever');
    assert.ok(!text.includes('Integrante Antigo Vencido A'), 'Integrantes vencidos da 1a leitura de A não podem sobrescrever');

    await act(async () => {
      renderer.unmount();
    });
  });

  it('3. descarta resposta tardia ao trocar de membro no modal de aptidões (handleOpenQuals)', async () => {
    const memberXQualsDeferred = deferred();
    let memberXModalCall = 0;

    setupEnvironment({
      rpcHandler: async (name, args) => {
        if (name === 'list_church_team_roles') {
          return {
            data: [{
              roles: [
                { id: 'role-x', team_role_id: 'role-x', name: 'Função X', status: 'active' },
                { id: 'role-y', team_role_id: 'role-y', name: 'Função Y', status: 'active' },
              ],
            }],
            error: null,
          };
        }
        if (name === 'list_team_members') {
          return {
            data: [{
              members: [
                { member_id: 'mem-x', display_name: 'Membro X' },
                { member_id: 'mem-y', display_name: 'Membro Y' },
              ],
            }],
            error: null,
          };
        }
        if (name === 'list_member_qualifications') {
          // 1a chamada é do carregamento do mapa inicial da equipe; 2a chamada é do modal de Membro X
          if (args.p_member_id === 'mem-x') {
            memberXModalCall += 1;
            if (memberXModalCall >= 2) {
              return memberXQualsDeferred.promise;
            }
            return { data: [{ qualifications: [] }], error: null };
          }
          if (args.p_member_id === 'mem-y') {
            return {
              data: [{ qualifications: [{ team_id: 'team-a', team_role_id: 'role-y', status: 'active' }] }],
              error: null,
            };
          }
        }
        return undefined;
      },
    });

    const renderer = await mount(
      React.createElement(AuthProvider, null, React.createElement(TeamsPage, { onBack: () => {} }))
    );

    // Expande Equipe A
    const headerA = renderer.root.findAllByType('div').find(
      (d) => typeof d.props.onClick === 'function' && visibleText(d).includes('Equipe A')
    );
    await act(async () => {
      headerA.props.onClick();
    });
    await flush();

    // Abre modal de aptidões do Membro X (fica pendente)
    const qualsButtons = renderer.root.findAllByType('button').filter(
      (b) => b.props.title === 'Gerenciar aptidões técnicas'
    );
    assert.equal(qualsButtons.length, 2, 'Devem existir dois botões de Aptidões');

    await act(async () => {
      qualsButtons[0].props.onClick();
    });

    // Fecha o modal do Membro X e abre o do Membro Y (resolve com Função Y habilitada)
    const closeModalBtn = renderer.root.findAllByType('button').find(
      (b) => visibleText(b).trim() === 'Fechar'
    );
    assert.ok(closeModalBtn, 'Botão de fechar modal deve existir');
    await act(async () => {
      closeModalBtn.props.onClick();
    });

    const qualsButtonsAfterClose = renderer.root.findAllByType('button').filter(
      (b) => b.props.title === 'Gerenciar aptidões técnicas'
    );
    await act(async () => {
      qualsButtonsAfterClose[1].props.onClick();
    });
    await flush();

    let text = visibleText(renderer.toJSON());
    assert.match(text, /Aptidões:\s+Membro Y/, 'Modal deve estar aberto para Membro Y');

    // Agora resolve a leitura vencida do Membro X (que tinha Função X habilitada) — deve ser descartada
    await act(async () => {
      memberXQualsDeferred.resolve({
        data: [{ qualifications: [{ team_id: 'team-a', team_role_id: 'role-x', status: 'active' }] }],
        error: null,
      });
      await new Promise((r) => setTimeout(r, 25));
    });

    // Confirma que no modal de Membro Y, Função Y está habilitada (Revogar) e Função X NÃO está (Conceder)
    const modalButtons = renderer.root.findAllByType('button');
    const revokeButtons = modalButtons.filter((b) => visibleText(b).trim() === 'Revogar');
    const grantButtons = modalButtons.filter((b) => visibleText(b).trim() === 'Conceder');
    assert.equal(revokeButtons.length, 1, 'Apenas Função Y deve estar habilitada no modal de Membro Y');
    assert.equal(grantButtons.length, 1, 'Função X deve continuar não habilitada (Conceder)');
    text = visibleText(renderer.toJSON());
    assert.match(text, /Aptidões:\s+Membro Y/);

    await act(async () => {
      renderer.unmount();
    });
  });

  it('4. permite cancelar manualmente a trava teamOpPending e descarta resposta tardia da operação cancelada', async () => {
    const deleteDeferred = deferred();
    const pendingEvents = [];

    setupEnvironment({
      teams: [
        { id: 'team-a', team_id: 'team-a', name: 'Equipe A', leader_member_id: 'm-la', leader_name: 'Líder A', version: 1 },
        { id: 'team-b', team_id: 'team-b', name: 'Equipe B', leader_member_id: 'm-lb', leader_name: 'Líder B', version: 1 },
      ],
      rpcHandler: async (name, args) => {
        if (name === 'list_church_team_roles') {
          if (args.p_team_id === 'team-a') {
            return {
              data: [{ roles: [{ id: 'role-1', team_role_id: 'role-1', name: 'Bateria', status: 'active' }] }],
              error: null,
            };
          }
          return {
            data: [{ roles: [{ id: 'role-b', team_role_id: 'role-b', name: 'Guitarra B', status: 'active' }] }],
            error: null,
          };
        }
        if (name === 'delete_team_role') {
          return deleteDeferred.promise;
        }
        return undefined;
      },
    });

    const renderer = await mount(
      React.createElement(
        AuthProvider,
        null,
        React.createElement(TeamsPage, {
          onBack: () => {},
          onTeamOpPendingChange: (pending) => pendingEvents.push(pending),
        })
      )
    );

    // Expande Equipe A
    const headerA = renderer.root.findAllByType('div').find(
      (d) => typeof d.props.onClick === 'function' && visibleText(d).includes('Equipe A')
    );
    await act(async () => {
      headerA.props.onClick();
    });
    await flush();

    // Abre modal de exclusão da função Bateria e confirma (fica pendente)
    const deleteBtn = findButtonByText(renderer.root, 'Excluir função');
    assert.ok(deleteBtn, 'Botão Excluir função deve existir');
    await act(async () => {
      deleteBtn.props.onClick();
    });

    const confirmDeleteBtn = findButtonByText(renderer.root, 'Confirmar Exclusão');
    assert.ok(confirmDeleteBtn, 'Botão Confirmar Exclusão deve existir');
    await act(async () => {
      confirmDeleteBtn.props.onClick();
    });

    let text = visibleText(renderer.toJSON());
    assert.ok(text.includes('Aguarde a operação terminar.'), 'Aviso de trava deve aparecer');
    assert.ok(pendingEvents.includes(true), 'onTeamOpPendingChange deve ter recebido true');

    // Tentativa de trocar para Equipe B é bloqueada enquanto travado
    const headerB = renderer.root.findAllByType('div').find(
      (d) => typeof d.props.onClick === 'function' && visibleText(d).includes('Equipe B')
    );
    await act(async () => {
      headerB.props.onClick();
    });
    assert.ok(!visibleText(renderer.toJSON()).includes('Guitarra B'), 'Troca de equipe deve permanecer bloqueada');

    // Clica no botão manual "Cancelar espera"
    const cancelWaitBtn = findButtonByText(renderer.root, 'Cancelar espera');
    assert.ok(cancelWaitBtn, 'Botão Cancelar espera deve aparecer durante a trava');
    await act(async () => {
      cancelWaitBtn.props.onClick();
    });

    text = visibleText(renderer.toJSON());
    assert.ok(!text.includes('Aguarde a operação terminar.'), 'Trava deve ser liberada após cancelar espera');
    assert.ok(text.includes('Espera cancelada.'), 'Mensagem clara de espera cancelada deve aparecer');
    assert.equal(pendingEvents[pendingEvents.length - 1], false, 'onTeamOpPendingChange deve voltar para false');

    // Resposta tardia da operação cancelada chega depois — deve ser descartada
    await act(async () => {
      deleteDeferred.resolve({
        data: { deleted_role_id: 'role-1', removed_qualification_ids: [] },
        error: null,
      });
      await new Promise((r) => setTimeout(r, 25));
    });

    text = visibleText(renderer.toJSON());
    assert.ok(!text.includes('excluída com sucesso'), 'Resposta tardia da escrita cancelada não pode exibir sucesso');

    // E agora a troca para Equipe B funciona normalmente
    const headerB2 = renderer.root.findAllByType('div').find(
      (d) => typeof d.props.onClick === 'function' && visibleText(d).includes('Equipe B')
    );
    await act(async () => {
      headerB2.props.onClick();
    });
    await flush();
    assert.ok(visibleText(renderer.toJSON()).includes('Guitarra B'), 'Após cancelar espera, troca de equipe deve funcionar');

    await act(async () => {
      renderer.unmount();
    });
  });

  it('5. descarta resposta tardia da igreja anterior após troca de igreja/contexto (revalidação AuthContext)', async () => {
    const churchATeamsDeferred = deferred();
    let currentChurchAccess = {
      church_id: 'church-a',
      church_name: 'Igreja A',
      member_id: 'm-a',
      is_admin: true,
      status: 'active',
    };

    setupEnvironment({
      rpcHandler: async (name, args) => {
        if (name === 'get_my_church_access') {
          return { data: [currentChurchAccess], error: null };
        }
        if (name === 'list_church_teams') {
          if (args.p_church_id === 'church-a') {
            return churchATeamsDeferred.promise;
          }
          if (args.p_church_id === 'church-b') {
            return {
              data: [{
                teams: [{
                  id: 'team-igreja-b',
                  team_id: 'team-igreja-b',
                  name: 'Equipe da Igreja B',
                  leader_member_id: 'm-b',
                  leader_name: 'Líder B',
                  version: 1,
                }],
              }],
              error: null,
            };
          }
        }
        return undefined;
      },
    });

    const renderer = await mount(
      React.createElement(AuthProvider, null, React.createElement(TeamsPage, { onBack: () => {} }))
    );

    // Igreja A iniciou leitura de equipes (pendente); troca contexto vivo para Igreja B via revalidação no foco
    currentChurchAccess = {
      church_id: 'church-b',
      church_name: 'Igreja B',
      member_id: 'm-b',
      is_admin: true,
      status: 'active',
    };

    await act(async () => {
      globalThis.window.dispatchEvent({ type: 'focus' });
      await new Promise((r) => setTimeout(r, 60));
    });

    let text = visibleText(renderer.toJSON());
    assert.match(text, /Igreja:\s+Igreja B/, 'Contexto atual deve ser Igreja B');
    assert.ok(text.includes('Equipe da Igreja B'), 'Equipe da Igreja B deve estar visível');

    // Resposta tardia da Igreja A chega depois — deve ser descartada sem contaminar Igreja B
    await act(async () => {
      churchATeamsDeferred.resolve({
        data: [{
          teams: [{
            id: 'team-igreja-a',
            team_id: 'team-igreja-a',
            name: 'Equipe Vazada da Igreja A',
            leader_member_id: 'm-a',
            leader_name: 'Líder A',
            version: 1,
          }],
        }],
        error: null,
      });
      await new Promise((r) => setTimeout(r, 25));
    });

    text = visibleText(renderer.toJSON());
    assert.ok(text.includes('Equipe da Igreja B'), 'Equipe da Igreja B deve continuar intacta');
    assert.ok(!text.includes('Equipe Vazada da Igreja A'), 'Resposta tardia da Igreja A não pode contaminar a Igreja B');

    await act(async () => {
      renderer.unmount();
    });
  });
});
