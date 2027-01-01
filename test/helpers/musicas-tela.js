// Tela de planejamento sobre um servidor simulado, para os testes das músicas (#217 e #218)
import { before, after } from 'node:test';
import fs from 'node:fs';
import path from 'node:path';
import { pathToFileURL } from 'node:url';
import { build } from 'esbuild';
import React from 'react';
import TestRenderer, { act } from 'react-test-renderer';

const cacheDir = path.resolve('node_modules/.cache');
fs.mkdirSync(cacheDir, { recursive: true });
const bundlePath = path.join(cacheDir, `musicas-tela-${process.pid}.bundle.mjs`);
await build({
  stdin: {
    contents: `
      export { AppProvider, AppContext, useApp } from './src/context/AppContext.jsx';
      export { default as PlanningView } from './src/components/PlanningView.jsx';
      export { normalizeYoutubeUrl } from './src/utils/eventItemService.js';
    `,
    resolveDir: process.cwd(),
    loader: 'jsx',
  },
  outfile: bundlePath,
  bundle: true,
  format: 'esm',
  platform: 'node',
  external: ['react', 'react-dom', 'lucide-react'],
  jsx: 'automatic',
});
const { AppProvider, AppContext, useApp, PlanningView, normalizeYoutubeUrl } = await import(pathToFileURL(bundlePath).href);
fs.rmSync(bundlePath);
export { normalizeYoutubeUrl };

const h = React.createElement;
const CHURCH_ID = '11111111-1111-4111-8111-111111111111';
const EVENT_ID = '22222222-2222-4222-8222-222222222222';
export const STEP_A = '33333333-3333-4333-8333-333333333333';
export const STEP_B = '44444444-4444-4444-8444-444444444444';
export const music = (n, extra = {}) => ({
  id: `55555555-5555-4555-8555-${String(n).padStart(12, '0')}`,
  name: `Música ${n}`, artist: null, key: null, youtube_url: null, notes: null, ...extra,
});

export const textOf = (node) => (typeof node === 'string' ? node : (node?.children || []).map(textOf).join(''));

// Servidor simulado com o contrato da 026 e da 036: guarda as etapas e recusa versão antiga
export function createServer() {
  let clock = 0;
  const tick = () => `2026-12-31T12:00:${String(clock++).padStart(2, '0')}.123456+00:00`;
  const step = (id, title) => ({
    id, title, item_nature: 'liturgical', planned_duration_seconds: 600, prep_required_minutes: 0,
    status: 'pending', musics: [], updated_at: tick(),
  });
  const server = { items: [step(STEP_A, 'Louvor'), step(STEP_B, 'Palavra')], calls: [], reads: 0, fail: null, tick, event: { status: 'scheduled', program_status: 'draft' } };
  const receipt = (p, action, entity, payload) => ({
    data: [{
      command_id: p.p_command_id, action, church_id: p.p_church_id, result_entity_id: entity,
      result_payload: payload, created_at: '2026-12-31T12:00:00Z',
    }],
    error: null,
  });
  const conflict = { data: null, error: { code: '40001', message: 'Conflito de concorrência' } };
  const query = new Proxy({}, {
    get: (_t, prop) => (prop === 'then'
      ? (ok, no) => Promise.resolve({ data: [], error: null }).then(ok, no)
      : () => query),
  });
  server.client = {
    from: () => query,
    rpc: async (fn, p) => {
      if (fn === 'get_event_program') {
        server.reads++;
        if (server.fail === 'offline') return { data: null, error: { message: 'Failed to fetch' } };
        return {
          data: [{
            event: { id: EVENT_ID, church_id: CHURCH_ID, duration_policy: 'warn', program_version: 1, ...server.event },
            items: structuredClone(server.items.map((it, i) => ({ ...it, sequence_order: i + 1 }))),
          }],
          error: null,
        };
      }
      const item = server.items.find(it => it.id === p?.p_item_id);
      if (fn === 'set_event_item_musics') {
        server.calls.push(p);
        if (server.fail === 'recusa') return { data: null, error: { code: 'P0020', message: 'As músicas só podem ser alteradas antes de a etapa começar.' } };
        if (server.fail === 'dados inválidos') return { data: null, error: { code: '22000', message: 'Cada etapa aceita no máximo 30 músicas.' } };
        if (server.fail === 'perdida') throw new Error('Failed to fetch');
        if (item.updated_at !== p.p_expected_updated_at) return conflict;
        item.musics = structuredClone(p.p_musics);
        item.updated_at = tick();
        if (server.fail === 'offline' || server.fail === 'resposta perdida') throw new Error('Failed to fetch');
        return receipt(p, fn, item.id, { item_id: item.id, event_id: EVENT_ID, updated_at: item.updated_at });
      }
      if (fn === 'update_event_item') {
        if (item.updated_at !== p.p_expected_updated_at) return conflict;
        item.title = p.p_title;
        item.updated_at = tick();
        return receipt(p, fn, item.id, { item_id: item.id, event_id: EVENT_ID, after: { updated_at: item.updated_at } });
      }
      if (fn === 'reorder_event_items') {
        server.items = p.p_ordered_item_ids.map(id => server.items.find(it => it.id === id));
        server.items.forEach(it => { it.updated_at = tick(); });
        return receipt(p, fn, EVENT_ID, { event_id: EVENT_ID });
      }
      return { data: [], error: null };
    },
  };
  return server;
}

// Abre a tela como um aparelho novo, lendo tudo do servidor; `overrides` troca valores do contexto só para a tela
export async function openDevice(server, overrides = null) {
  const ref = { drawn: [] };
  // Texto de cada desenho da tela, antes de os efeitos rodarem
  const onRender = () => { if (renderer) ref.drawn.push(textOf(renderer.root)); };
  function Screen() {
    ref.app = useApp();
    if (!ref.app.event) return null;
    return overrides ? h(AppContext.Provider, { value: { ...ref.app, ...overrides } }, h(React.Profiler, { id: 'tela', onRender }, h(PlanningView))) : h(PlanningView);
  }
  let renderer;
  await act(async () => {
    renderer = TestRenderer.create(h(AppProvider, {
      initialUserId: 'marcos', churchId: CHURCH_ID, supabaseClient: server.client,
    }, h(Screen)), {
      // Linhas de 40px, na ordem da tela, para o arraste ter posição
      createNodeMock: (el) => (el.type !== 'button' && !el.props['data-music-id'] ? null : {
        focus: () => { ref.focused = el.props['aria-label']; },
        getBoundingClientRect: () => ({
          top: 40 * ref.app.event.activities[0].musics.findIndex(m => m.id === el.props['data-music-id']),
          height: 40,
        }),
      }),
    });
  });
  await act(async () => {
    ref.app.setEvents([{
      id: EVENT_ID, title: 'Culto', status: 'scheduled', activities: [], parallelServices: [],
      loadedFromServer: true, activitiesKnownInSession: false,
    }]);
    ref.app.setCurrentEventId(EVENT_ID);
  });
  await act(async () => { await ref.app.loadEventProgram(EVENT_ID); });

  const { root } = renderer;
  const buttons = (label) => root.findAll(n => n.type === 'button' && textOf(n).includes(label));
  const fields = {
    name: 'Ex: Bondade de Deus', artist: 'Ex: Isaías Saad',
    url: 'https://www.youtube.com/watch?v=...', notes: 'Ex: Entrar suave com teclado e violão...',
  };
  const names = (id = STEP_A) => ref.app.event.activities.find(a => a.id === id).musics.map(m => m.name);
  const chips = () => root.findAll(n => String(n.props?.className).startsWith('planning-music-chip'));
  const has = (id) => root.findAll(n => typeof n.type === 'string' && n.props.id === id).length > 0;
  const save = () => act(async () => { await root.findByProps({ id: 'btn-save-music' }).props.onClick(); });
  const add = async (values, { key } = {}) => {
    act(() => { buttons('Adicionar Música')[0].props.onClick(); });
    for (const [field, value] of Object.entries(values)) {
      act(() => { root.findByProps({ placeholder: fields[field] }).props.onChange({ target: { value } }); });
    }
    if (key !== undefined) {
      const select = root.findAll(n => n.type === 'select' && textOf(n).includes('Sem tom definido'))[0];
      act(() => { select.props.onChange({ target: { value: key } }); });
    }
    await save();
  };
  const error = () => (has('msg-music-error') ? textOf(root.findByProps({ id: 'msg-music-error' })) : null);
  return { server, ref, root, buttons, chips, names, add, save, has, error };
}

// Abre a tela deixando o próprio aplicativo ler a lista de cultos e escolher qual mostrar (#229)
export async function openFromServer(server) {
  const ref = {};
  function Screen() {
    ref.app = useApp();
    return h(PlanningView);
  }
  let renderer;
  await act(async () => {
    renderer = TestRenderer.create(h(AppProvider, {
      initialUserId: 'marcos', churchId: CHURCH_ID, supabaseClient: server.client,
    }, h(Screen)));
  });
  return { server, ref, root: renderer.root };
}

// Chamar dentro do describe
export function simulateBrowser() {
  const previousWindow = globalThis.window;
  const previousDocument = globalThis.document;
  before(() => {
    const storage = { getItem: () => null, setItem: () => {}, removeItem: () => {} };
    globalThis.window = {
      addEventListener: () => {}, removeEventListener: () => {}, localStorage: storage, sessionStorage: storage,
    };
    globalThis.document = {
      documentElement: { setAttribute: () => {}, getAttribute: () => null },
      addEventListener: () => {}, removeEventListener: () => {}, visibilityState: 'visible',
    };
  });
  after(() => {
    globalThis.window = previousWindow;
    globalThis.document = previousDocument;
  });
}
