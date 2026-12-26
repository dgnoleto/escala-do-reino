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

    // Clica no botão manual "Cancelar espera" DENTRO do modal ativo (.modal-backdrop), não no banner atrás do overlay
    const modalBackdrop = renderer.root.findAllByType('div').find(
      (d) => d.props.className === 'modal-backdrop'
    );
    assert.ok(modalBackdrop, 'Modal fixo de exclusão deve estar aberto durante a espera');
    const modalCancelWaitBtn = modalBackdrop.findAllByType('button').find(
      (b) => visibleText(b).includes('Cancelar espera')
    );
    assert.ok(modalCancelWaitBtn, 'Botão Cancelar espera deve estar dentro do modal ativo durante a espera (B1)');
    assert.ok(!modalCancelWaitBtn.props.disabled, 'Botão Cancelar espera dentro do modal deve estar habilitado');
    await act(async () => {
      modalCancelWaitBtn.props.onClick();
    });

    text = visibleText(renderer.toJSON());
    assert.ok(!text.includes('Aguarde a operação terminar.'), 'Trava deve ser liberada após cancelar espera');
    assert.ok(text.includes('Espera cancelada.'), 'Mensagem clara de espera cancelada deve aparecer');
    assert.equal(pendingEvents[pendingEvents.length - 1], false, 'onTeamOpPendingChange deve voltar para false');

    // Resposta tardia da operação cancelada chega depois (payload válido do contrato 033) — deve ser descartada
    await act(async () => {
      deleteDeferred.resolve({
        data: {
          team_role_id: 'role-1',
          deleted: true,
          removed_assignment_ids: [],
          removed_qualification_ids: [],
        },
        error: null,
      });
      await new Promise((r) => setTimeout(r, 25));
    });

    text = visibleText(renderer.toJSON());
    assert.ok(!text.includes('excluída!'), 'Resposta tardia da escrita cancelada não pode exibir sucesso ("Função técnica ... excluída!")');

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

  it('6. (B2) cancelar espera durante recarga de detalhes após adicionar integrante limpa loadingDetails e descarta loadTeams da operação', async () => {
    const reloadRolesDeferred = deferred();
    const reloadTeamsDeferred = deferred();
    let memberAdded = false;
    let teamsCallsAfterAdd = 0;

    setupEnvironment({
      rpcHandler: async (name, args) => {
        if (name === 'list_church_teams') {
          if (memberAdded) {
            teamsCallsAfterAdd += 1;
            return reloadTeamsDeferred.promise;
          }
          return {
            data: [{
              teams: [{
                id: 'team-a',
                team_id: 'team-a',
                name: 'Equipe A Original',
                leader_member_id: 'm-la',
                leader_name: 'Líder A',
                version: 1,
              }],
            }],
            error: null,
          };
        }
        if (name === 'list_church_members_admin') {
          return {
            data: [{ items: [{ member_id: 'mem-novo', display_name: 'João Novo' }] }],
            error: null,
          };
        }
        if (name === 'list_church_team_roles') {
          if (memberAdded) {
            return reloadRolesDeferred.promise;
          }
          return { data: [{ roles: [{ id: 'role-1', team_role_id: 'role-1', name: 'Bateria', status: 'active' }] }], error: null };
        }
        if (name === 'add_team_member') {
          memberAdded = true;
          return {
            data: [{
              command_id: args.p_command_id,
              church_id: args.p_church_id,
              action: 'add_team_member',
              result_entity_id: 'tm-1',
              created_at: new Date().toISOString(),
              result_payload: { membership_id: 'tm-1', team_id: 'team-a', member_id: 'mem-novo' },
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

    // Expande Equipe A
    const headerA = renderer.root.findAllByType('div').find(
      (d) => typeof d.props.onClick === 'function' && visibleText(d).includes('Equipe A Original')
    );
    await act(async () => {
      headerA.props.onClick();
    });
    await flush();

    // Seleciona João Novo e submete o formulário de adicionar integrante
    const memberSelect = renderer.root.findByType('select');
    await act(async () => {
      memberSelect.props.onChange({ target: { value: 'mem-novo' } });
    });

    const addMemberForm = renderer.root.findAllByType('form').find((f) => visibleText(f).includes('Selecione um membro'));
    assert.ok(addMemberForm, 'Formulário de adicionar integrante deve existir');
    await act(async () => {
      addMemberForm.props.onSubmit({ preventDefault() {} });
      await new Promise((r) => setTimeout(r, 25));
    });

    // Agora handleAddMember está aguardando loadTeamDetails (reloadRolesDeferred pendente)
    let text = visibleText(renderer.toJSON());
    assert.ok(text.includes('Carregando detalhes...'), 'Recarga de detalhes deve estar em andamento');
    assert.ok(text.includes('Aguarde a operação terminar.'), 'Trava deve estar ativa durante a recarga');

    // Usuário cancela a espera durante a recarga
    const cancelWaitBtn = findButtonByText(renderer.root, 'Cancelar espera');
    assert.ok(cancelWaitBtn, 'Botão Cancelar espera deve aparecer durante a recarga');
    await act(async () => {
      cancelWaitBtn.props.onClick();
    });

    text = visibleText(renderer.toJSON());
    assert.ok(!text.includes('Carregando detalhes...'), 'Cancelar espera deve limpar loadingDetails imediatamente (B2)');
    assert.ok(text.includes('Espera cancelada.'));

    // Resolve a recarga vencida — não deve deixar loadingDetails preso nem chamar/publicar loadTeams da op cancelada
    await act(async () => {
      reloadRolesDeferred.resolve({
        data: [{ roles: [{ id: 'role-stale', team_role_id: 'role-stale', name: 'Função Vencida', status: 'active' }] }],
        error: null,
      });
      await new Promise((r) => setTimeout(r, 25));
    });

    assert.equal(teamsCallsAfterAdd, 0, 'Operação cancelada não pode disparar loadTeams após cancelamento');

    await act(async () => {
      renderer.unmount();
    });
  });

  it('6b. (NB-C) cancelar espera com loadTeams já em voo descarta a resposta tardia e limpa loading', async () => {
    const reloadTeamsDeferred = deferred();
    let memberAdded = false;
    let teamsCallsAfterAdd = 0;

    setupEnvironment({
      rpcHandler: async (name, args) => {
        if (name === 'list_church_teams') {
          if (memberAdded) {
            teamsCallsAfterAdd += 1;
            return reloadTeamsDeferred.promise;
          }
          return {
            data: [{
              teams: [{
                id: 'team-a',
                team_id: 'team-a',
                name: 'Equipe A Estável',
                leader_member_id: 'm-la',
                leader_name: 'Líder A',
                version: 1,
              }],
            }],
            error: null,
          };
        }
        if (name === 'list_church_members_admin') {
          return {
            data: [{ items: [{ member_id: 'mem-novo', display_name: 'João Novo' }] }],
            error: null,
          };
        }
        if (name === 'list_church_team_roles') {
          return { data: [{ roles: [{ id: 'role-1', team_role_id: 'role-1', name: 'Bateria', status: 'active' }] }], error: null };
        }
        if (name === 'add_team_member') {
          memberAdded = true;
          return {
            data: [{
              command_id: args.p_command_id,
              church_id: args.p_church_id,
              action: 'add_team_member',
              result_entity_id: 'tm-1',
              created_at: new Date().toISOString(),
              result_payload: { membership_id: 'tm-1', team_id: 'team-a', member_id: 'mem-novo' },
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

    const headerA = renderer.root.findAllByType('div').find(
      (d) => typeof d.props.onClick === 'function' && visibleText(d).includes('Equipe A Estável')
    );
    await act(async () => { headerA.props.onClick(); });
    await flush();

    const memberSelect = renderer.root.findByType('select');
    await act(async () => { memberSelect.props.onChange({ target: { value: 'mem-novo' } }); });

    const addMemberForm = renderer.root.findAllByType('form').find((f) => visibleText(f).includes('Selecione um membro'));
    await act(async () => {
      addMemberForm.props.onSubmit({ preventDefault() {} });
      await new Promise((r) => setTimeout(r, 35));
    });

    // loadTeamDetails já resolveu e loadTeams({ opSeq }) está em voo
    assert.equal(teamsCallsAfterAdd, 1, 'loadTeams da operação deve estar em voo');
    assert.ok(
      visibleText(renderer.toJSON()).includes('Carregando equipes...'),
      'Indicador Carregando equipes... deve estar visível enquanto loadTeams está em voo'
    );

    const cancelWaitBtn = findButtonByText(renderer.root, 'Cancelar espera');
    assert.ok(cancelWaitBtn, 'Botão Cancelar espera deve aparecer enquanto loadTeams da op está em voo');
    await act(async () => { cancelWaitBtn.props.onClick(); });

    // Imediatamente após o cancelamento, com reloadTeamsDeferred AINDA pendente, o carregamento deve ter sumido
    const textImmediatelyAfterCancel = visibleText(renderer.toJSON());
    assert.ok(
      !textImmediatelyAfterCancel.includes('Carregando equipes...'),
      'Carregando equipes... deve sumir imediatamente após cancelar, mesmo com a promessa ainda pendente'
    );
    assert.ok(
      !textImmediatelyAfterCancel.includes('Carregando detalhes...'),
      'Carregando detalhes... não pode permanecer ativo após cancelar'
    );
    assert.ok(
      textImmediatelyAfterCancel.includes('Equipe A Estável'),
      'Lista original deve voltar visível imediatamente após cancelar'
    );

    // Resposta tardia de loadTeams chega após o cancelamento — deve ser descartada
    await act(async () => {
      reloadTeamsDeferred.resolve({
        data: [{
          teams: [{
            id: 'team-vencida',
            team_id: 'team-vencida',
            name: 'Equipe Vencida Pós-Cancelamento',
            leader_member_id: 'm-x',
            leader_name: 'Líder X',
            version: 9,
          }],
        }],
        error: null,
      });
      await new Promise((r) => setTimeout(r, 25));
    });

    const text = visibleText(renderer.toJSON());
    assert.ok(text.includes('Equipe A Estável'), 'Lista original deve permanecer');
    assert.ok(!text.includes('Equipe Vencida Pós-Cancelamento'), 'loadTeams em voo da operação cancelada não pode sobrescrever teams');
    assert.ok(!text.includes('Carregando equipes'), 'Indicador de loading não pode ficar preso');

    await act(async () => { renderer.unmount(); });
  });

  it('7. (B3) fechar o modal de aptidões antes da resposta de conceder/revogar impede releitura, repovoamento e erro tardio', async () => {
    const grantDeferred = deferred();
    const revokeDeferred = deferred();
    let qualReadCalls = 0;
    let lastGrantArgs = null;

    setupEnvironment({
      rpcHandler: async (name, args) => {
        if (name === 'list_church_team_roles') {
          return {
            data: [{
              roles: [
                { id: 'role-1', team_role_id: 'role-1', name: 'Bateria', status: 'active' },
                { id: 'role-2', team_role_id: 'role-2', name: 'Teclado', status: 'active' },
              ],
            }],
            error: null,
          };
        }
        if (name === 'list_team_members') {
          return {
            data: [{ members: [{ member_id: 'mem-1', display_name: 'Maria' }] }],
            error: null,
          };
        }
        if (name === 'list_member_qualifications') {
          qualReadCalls += 1;
          // Inicialmente Maria só tem role-2 habilitada
          return {
            data: [{ qualifications: [{ team_id: 'team-a', team_role_id: 'role-2', status: 'active' }] }],
            error: null,
          };
        }
        if (name === 'grant_member_qualification') {
          lastGrantArgs = args;
          return grantDeferred.promise;
        }
        if (name === 'revoke_member_qualification') {
          return revokeDeferred.promise;
        }
        return undefined;
      },
    });

    const renderer = await mount(
      React.createElement(AuthProvider, null, React.createElement(TeamsPage, { onBack: () => {} }))
    );

    const headerA = renderer.root.findAllByType('div').find(
      (d) => typeof d.props.onClick === 'function' && visibleText(d).includes('Equipe A')
    );
    await act(async () => {
      headerA.props.onClick();
    });
    await flush();

    // Caso A: sucesso de grant após fechar o modal não pode disparar releitura
    const qualsBtn = renderer.root.findAllByType('button').find((b) => b.props.title === 'Gerenciar aptidões técnicas');
    await act(async () => {
      qualsBtn.props.onClick();
    });
    await flush();
    const callsBeforeGrant = qualReadCalls;

    const grantBtn = renderer.root.findAllByType('button').find((b) => visibleText(b).trim() === 'Conceder');
    assert.ok(grantBtn, 'Botão Conceder deve existir');
    await act(async () => {
      grantBtn.props.onClick();
    });

    // Fecha o modal ANTES de grantDeferred resolver
    const closeBtn = renderer.root.findAllByType('button').find((b) => visibleText(b).trim() === 'Fechar');
    await act(async () => {
      closeBtn.props.onClick();
    });

    // Resolve grant com sucesso — não deve iniciar releitura de qualificações nem exibir sucesso do modal fechado
    await act(async () => {
      grantDeferred.resolve({
        data: [{
          command_id: lastGrantArgs.p_command_id,
          church_id: lastGrantArgs.p_church_id,
          action: 'grant_member_qualification',
          result_entity_id: 'qual-1',
          created_at: new Date().toISOString(),
          result_payload: { qualification_id: 'qual-1', team_id: 'team-a', team_role_id: 'role-1' },
        }],
        error: null,
      });
      await new Promise((r) => setTimeout(r, 25));
    });

    assert.equal(qualReadCalls, callsBeforeGrant, 'Fechar modal antes da resposta de grant não pode disparar releitura (B3)');

    // Caso B: erro (throw) em revoke após fechar o modal não pode publicar errorMsg
    const qualsBtn2 = renderer.root.findAllByType('button').find((b) => b.props.title === 'Gerenciar aptidões técnicas');
    await act(async () => {
      qualsBtn2.props.onClick();
    });
    await flush();

    const revokeBtn = renderer.root.findAllByType('button').find((b) => visibleText(b).trim() === 'Revogar');
    assert.ok(revokeBtn, 'Botão Revogar deve existir');
    await act(async () => {
      revokeBtn.props.onClick();
    });

    const closeBtn2 = renderer.root.findAllByType('button').find((b) => visibleText(b).trim() === 'Fechar');
    await act(async () => {
      closeBtn2.props.onClick();
    });

    await act(async () => {
      revokeDeferred.reject(new Error('Falha tardia após fechar modal'));
      await new Promise((r) => setTimeout(r, 25));
    });

    const text = visibleText(renderer.toJSON());
    assert.ok(!text.includes('Falha tardia após fechar modal'), 'Erro tardio de revoke após fechar modal não pode publicar errorMsg (B3)');

    await act(async () => {
      renderer.unmount();
    });
  });

  it('7b. (NB-D) releitura controlada de aptidões: (1) falha com modal aberto exibe erro; (2) fechar modal durante releitura descarta resultado', async () => {
    let nextQualReadDeferred = null;
    let lastGrantArgs = null;
    let grantCount = 0;

    setupEnvironment({
      rpcHandler: async (name, args) => {
        if (name === 'list_church_team_roles') {
          return {
            data: [{
              roles: [
                { id: 'role-1', team_role_id: 'role-1', name: 'Bateria', status: 'active' },
                { id: 'role-2', team_role_id: 'role-2', name: 'Teclado', status: 'active' },
              ],
            }],
            error: null,
          };
        }
        if (name === 'list_team_members') {
          return {
            data: [{ members: [{ member_id: 'mem-1', display_name: 'Maria' }] }],
            error: null,
          };
        }
        if (name === 'list_member_qualifications') {
          if (nextQualReadDeferred) {
            const d = nextQualReadDeferred;
            nextQualReadDeferred = null;
            return d.promise;
          }
          return {
            data: [{ qualifications: [] }],
            error: null,
          };
        }
        if (name === 'grant_member_qualification') {
          grantCount += 1;
          lastGrantArgs = args;
          return {
            data: [{
              command_id: args.p_command_id,
              church_id: args.p_church_id,
              action: 'grant_member_qualification',
              result_entity_id: `qual-${grantCount}`,
              created_at: new Date().toISOString(),
              result_payload: { qualification_id: `qual-${grantCount}`, team_id: 'team-a', team_role_id: args.p_team_role_id },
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

    const headerA = renderer.root.findAllByType('div').find(
      (d) => typeof d.props.onClick === 'function' && visibleText(d).includes('Equipe A')
    );
    await act(async () => { headerA.props.onClick(); });
    await flush();

    // Abre modal de Maria
    await act(async () => {
      renderer.root.findAllByType('button').find((b) => b.props.title === 'Gerenciar aptidões técnicas').props.onClick();
    });
    await flush();

    // (1) Falha da releitura de aptidões após escrita bem-sucedida, com o modal ainda aberto
    const failingReRead = deferred();
    nextQualReadDeferred = failingReRead;
    const grantBtn1 = renderer.root.findAllByType('button').find((b) => visibleText(b).trim() === 'Conceder');
    await act(async () => {
      grantBtn1.props.onClick();
      await new Promise((r) => setTimeout(r, 20));
    });

    await act(async () => {
      failingReRead.reject(new Error('Falha na releitura de aptidões'));
      await new Promise((r) => setTimeout(r, 25));
    });

    let text = visibleText(renderer.toJSON());
    assert.ok(text.includes('Falha na releitura de aptidões'), 'Falha na releitura com modal aberto deve ser reportada');
    assert.ok(!text.includes('Aguarde a operação terminar.'), 'Trava deve ser liberada após falha da releitura');

    // (2) Fechamento do modal DURANTE a releitura de aptidões — resultado tardio deve ser descartado
    const inFlightReRead = deferred();
    nextQualReadDeferred = inFlightReRead;
    const grantBtn2 = renderer.root.findAllByType('button').find((b) => visibleText(b).trim() === 'Conceder');
    await act(async () => {
      grantBtn2.props.onClick();
      await new Promise((r) => setTimeout(r, 20));
    });

    // Fecha o modal enquanto a releitura ainda está em voo
    const closeBtn = renderer.root.findAllByType('button').find((b) => visibleText(b).trim() === 'Fechar');
    await act(async () => { closeBtn.props.onClick(); });

    await act(async () => {
      inFlightReRead.resolve({
        data: [{ qualifications: [{ team_id: 'team-a', team_role_id: 'role-1', status: 'active' }] }],
        error: null,
      });
      await new Promise((r) => setTimeout(r, 25));
    });

    text = visibleText(renderer.toJSON());
    assert.ok(!text.includes('Aptidão técnica homologada com sucesso!'), 'Fechar modal durante releitura não pode aplicar sucesso tardio');

    // (3) Fechamento do modal DURANTE a releitura de aptidões seguido de REJEIÇÃO tardia (catch)
    await act(async () => {
      renderer.root.findAllByType('button').find((b) => b.props.title === 'Gerenciar aptidões técnicas').props.onClick();
    });
    await flush();

    const inFlightFailingReRead = deferred();
    nextQualReadDeferred = inFlightFailingReRead;
    const grantBtn3 = renderer.root.findAllByType('button').find((b) => visibleText(b).trim() === 'Conceder');
    await act(async () => {
      grantBtn3.props.onClick();
      await new Promise((r) => setTimeout(r, 20));
    });

    // Fecha o modal enquanto a releitura ainda está pendente
    const closeBtn3 = renderer.root.findAllByType('button').find((b) => visibleText(b).trim() === 'Fechar');
    await act(async () => { closeBtn3.props.onClick(); });

    // Rejeita a promessa da releitura depois do fechamento do modal
    await act(async () => {
      inFlightFailingReRead.reject(new Error('Falha tardia na releitura com modal fechado'));
      await new Promise((r) => setTimeout(r, 25));
    });

    const textAfterLateReject = visibleText(renderer.toJSON());
    assert.ok(
      !textAfterLateReject.includes('Falha tardia na releitura com modal fechado'),
      'Erro tardio (catch) na releitura após fechar o modal não pode ser publicado'
    );
    assert.ok(
      !textAfterLateReject.includes('Habilitação e homologação'),
      'Modal fechado não pode ser reaberto nem repovoado após erro tardio'
    );
    assert.equal(
      renderer.root.findAllByType('div').filter((d) => d.props.className === 'modal-backdrop').length,
      0,
      'Nenhum backdrop de modal deve reaparecer após erro tardio'
    );

    await act(async () => { renderer.unmount(); });
  });

  it('8. (B4) loadAvailableMembers descarta resposta tardia da igreja anterior e não dispara fallback após troca de igreja', async () => {
    const churchAAdminMembersDeferred = deferred();
    let fallbackCalledForChurchA = false;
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
            return { data: [{ teams: [{ id: 'team-a', team_id: 'team-a', name: 'Equipe A', leader_member_id: 'm-a', version: 1 }] }], error: null };
          }
          return { data: [{ teams: [{ id: 'team-b', team_id: 'team-b', name: 'Equipe B', leader_member_id: 'm-b', version: 1 }] }], error: null };
        }
        if (name === 'list_church_members_admin') {
          if (args.p_church_id === 'church-a') {
            return churchAAdminMembersDeferred.promise;
          }
          return {
            data: [{ items: [{ member_id: 'mem-b', display_name: 'Membro da Igreja B' }] }],
            error: null,
          };
        }
        if (name === 'list_church_members_for_team') {
          if (args.p_church_id === 'church-a') {
            fallbackCalledForChurchA = true;
            return { data: [{ members: [{ member_id: 'mem-a-fallback', display_name: 'Membro Vazado Igreja A' }] }], error: null };
          }
          return { data: [{ members: [] }], error: null };
        }
        return undefined;
      },
    });

    const renderer = await mount(
      React.createElement(AuthProvider, null, React.createElement(TeamsPage, { onBack: () => {} }))
    );

    // Expande Equipe A para disparar loadAvailableMembers da Igreja A (pendente)
    const headerA = renderer.root.findAllByType('div').find(
      (d) => typeof d.props.onClick === 'function' && visibleText(d).includes('Equipe A')
    );
    await act(async () => {
      headerA.props.onClick();
    });
    await flush();

    // Troca para Igreja B via foco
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

    // Expande Equipe B na Igreja B
    const headerB = renderer.root.findAllByType('div').find(
      (d) => typeof d.props.onClick === 'function' && visibleText(d).includes('Equipe B')
    );
    await act(async () => {
      headerB.props.onClick();
    });
    await flush();

    // Resolve list_church_members_admin da Igreja A com vazio (o que dispararia fallback se não validasse contexto antes!)
    await act(async () => {
      churchAAdminMembersDeferred.resolve({ data: [{ items: [] }], error: null });
      await new Promise((r) => setTimeout(r, 25));
    });

    assert.equal(fallbackCalledForChurchA, false, 'Fallback list_church_members_for_team da Igreja A não pode rodar após troca para Igreja B (B4)');
    const text = visibleText(renderer.toJSON());
    assert.ok(text.includes('Membro da Igreja B'), 'Membros disponíveis da Igreja B devem permanecer');
    assert.ok(!text.includes('Membro Vazado Igreja A'), 'Membros da Igreja A não podem contaminar Igreja B (B4)');

    await act(async () => {
      renderer.unmount();
    });
  });

  it('9. (NB-A/NB-B) resposta antiga com payload válido durante nova operação em outra equipe e após desmontagem é descartada sem recarga ou callback ao pai', async () => {
    const deleteADeferred = deferred();
    const deleteBDeferred = deferred();
    let rolesReadsCount = 0;
    const pendingEvents = [];

    setupEnvironment({
      teams: [
        { id: 'team-a', team_id: 'team-a', name: 'Equipe A', leader_member_id: 'm-la', leader_name: 'Líder A', version: 1 },
        { id: 'team-b', team_id: 'team-b', name: 'Equipe B', leader_member_id: 'm-lb', leader_name: 'Líder B', version: 1 },
      ],
      rpcHandler: async (name, args) => {
        if (name === 'list_church_team_roles') {
          rolesReadsCount += 1;
          if (args.p_team_id === 'team-a') {
            return { data: [{ roles: [{ id: 'role-a', team_role_id: 'role-a', name: 'Bateria A', status: 'active' }] }], error: null };
          }
          return { data: [{ roles: [{ id: 'role-b', team_role_id: 'role-b', name: 'Guitarra B', status: 'active' }] }], error: null };
        }
        if (name === 'delete_team_role') {
          if (args.p_team_role_id === 'role-a') return deleteADeferred.promise;
          if (args.p_team_role_id === 'role-b') return deleteBDeferred.promise;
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

    // 1. Inicia exclusão na Equipe A e cancela a espera pelo modal
    const headerA = renderer.root.findAllByType('div').find(
      (d) => typeof d.props.onClick === 'function' && visibleText(d).includes('Equipe A')
    );
    await act(async () => { headerA.props.onClick(); });
    await flush();

    await act(async () => { findButtonByText(renderer.root, 'Excluir função').props.onClick(); });
    await act(async () => { findButtonByText(renderer.root, 'Confirmar Exclusão').props.onClick(); });

    const modalA = renderer.root.findAllByType('div').find((d) => d.props.className === 'modal-backdrop');
    const cancelModalA = modalA.findAllByType('button').find((b) => visibleText(b).includes('Cancelar espera'));
    assert.ok(cancelModalA, 'Botão Cancelar espera deve estar no modal da Equipe A');
    await act(async () => { cancelModalA.props.onClick(); });

    // 2. Troca para Equipe B e inicia nova exclusão em Equipe B
    const headerB = renderer.root.findAllByType('div').find(
      (d) => typeof d.props.onClick === 'function' && visibleText(d).includes('Equipe B')
    );
    await act(async () => { headerB.props.onClick(); });
    await flush();

    await act(async () => { findButtonByText(renderer.root, 'Excluir função').props.onClick(); });
    await act(async () => { findButtonByText(renderer.root, 'Confirmar Exclusão').props.onClick(); });

    const rolesReadsBeforeLateA = rolesReadsCount;

    // 3. Resposta antiga da Equipe A (payload válido do contrato 033) chega DURANTE a operação ativa da Equipe B
    await act(async () => {
      deleteADeferred.resolve({
        data: {
          team_role_id: 'role-a',
          deleted: true,
          removed_assignment_ids: [],
          removed_qualification_ids: [],
        },
        error: null,
      });
      await new Promise((r) => setTimeout(r, 25));
    });

    // A trava da Equipe B deve continuar ativa, o modal da Equipe B aberto e nenhuma recarga de A iniciada
    const textDuringB = visibleText(renderer.toJSON());
    assert.ok(textDuringB.includes('Aguarde a operação terminar.'), 'Resposta antiga de A não pode derrubar a trava da operação ativa em B');
    assert.ok(!textDuringB.includes('excluída!'), 'Resposta antiga de A não pode exibir sucesso em B');
    assert.equal(rolesReadsCount, rolesReadsBeforeLateA, 'Resposta antiga de A não pode iniciar recarga de funções');

    // 4. Desmonta componente com a operação da Equipe B ainda pendente, e resolve depois
    await act(async () => {
      renderer.unmount();
    });
    const readsAfterUnmount = rolesReadsCount;
    const pendingEventsAfterUnmount = pendingEvents.length;

    await act(async () => {
      deleteBDeferred.resolve({
        data: {
          team_role_id: 'role-b',
          deleted: true,
          removed_assignment_ids: [],
          removed_qualification_ids: [],
        },
        error: null,
      });
      await new Promise((r) => setTimeout(r, 25));
    });

    assert.equal(rolesReadsCount, readsAfterUnmount, 'Resolução após desmontagem não pode iniciar nova recarga (NB-B)');
    assert.equal(pendingEvents.length, pendingEventsAfterUnmount, 'Resolução após desmontagem não pode emitir onTeamOpPendingChange (NB-B)');
  });

  it('10. (B5) abrir modal de aptidões durante Atualizar lista descarta dados vencidos mas limpa refreshingRolesOnly e reabilita o botão', async () => {
    const manualRefreshDeferred = deferred();
    let rolesCallCount = 0;

    setupEnvironment({
      rpcHandler: async (name, args) => {
        if (name === 'list_church_team_roles') {
          rolesCallCount += 1;
          if (rolesCallCount === 1) {
            return {
              data: [{ roles: [{ id: 'role-1', team_role_id: 'role-1', name: 'Bateria', status: 'active' }] }],
              error: null,
            };
          }
          if (rolesCallCount === 2) {
            // 2a chamada (recarga pós-exclusão) falha para exibir o aviso + botão "Atualizar lista"
            return { data: null, error: { message: 'Falha transitória na recarga' } };
          }
          // 3a chamada (clique em "Atualizar lista") fica pendente
          return manualRefreshDeferred.promise;
        }
        if (name === 'list_team_members') {
          return {
            data: [{ members: [{ member_id: 'mem-1', display_name: 'Carlos' }] }],
            error: null,
          };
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

    const renderer = await mount(
      React.createElement(AuthProvider, null, React.createElement(TeamsPage, { onBack: () => {} }))
    );

    const headerA = renderer.root.findAllByType('div').find(
      (d) => typeof d.props.onClick === 'function' && visibleText(d).includes('Equipe A')
    );
    await act(async () => { headerA.props.onClick(); });
    await flush();

    // Exclui função; a recarga pós-exclusão falha, exibindo o botão "Atualizar lista"
    await act(async () => { findButtonByText(renderer.root, 'Excluir função').props.onClick(); });
    await act(async () => { findButtonByText(renderer.root, 'Confirmar Exclusão').props.onClick(); });
    await flush();

    const refreshListBtn = findButtonByText(renderer.root, 'Atualizar lista');
    assert.ok(refreshListBtn, 'Botão Atualizar lista deve aparecer após falha na recarga');

    // Clica em "Atualizar lista" (fica pendente)
    await act(async () => { refreshListBtn.props.onClick(); });
    assert.ok(visibleText(renderer.toJSON()).includes('Atualizando...'), 'Botão deve entrar em estado Atualizando...');

    // Com a recarga pendente, abre o modal de aptidões (avança pageReadSeqRef)
    const qualsBtn = renderer.root.findAllByType('button').find((b) => b.props.title === 'Gerenciar aptidões técnicas');
    await act(async () => { qualsBtn.props.onClick(); });
    await flush();

    // Resolve a recarga pendente de funções
    await act(async () => {
      manualRefreshDeferred.resolve({
        data: [{ roles: [{ id: 'role-stale', team_role_id: 'role-stale', name: 'Função Vencida B5', status: 'active' }] }],
        error: null,
      });
      await new Promise((r) => setTimeout(r, 25));
    });

    // Fecha o modal de aptidões e confere o estado de "Atualizar lista"
    const closeBtn = renderer.root.findAllByType('button').find((b) => visibleText(b).trim() === 'Fechar');
    await act(async () => { closeBtn.props.onClick(); });

    const text = visibleText(renderer.toJSON());
    assert.ok(!text.includes('Função Vencida B5'), 'Dados da recarga invalidada por pageReadSeqRef devem ser descartados');
    assert.ok(!text.includes('Atualizando...'), 'refreshingRolesOnly deve ser limpo mesmo quando pageReadSeqRef avançou (B5)');
    const refreshListBtnAfter = findButtonByText(renderer.root, 'Atualizar lista');
    assert.ok(refreshListBtnAfter, 'Botão Atualizar lista deve voltar ao rótulo normal (B5)');
    assert.ok(!refreshListBtnAfter.props.disabled, 'Botão Atualizar lista deve voltar habilitado após o finally (B5)');

    await act(async () => { renderer.unmount(); });
  });
});
