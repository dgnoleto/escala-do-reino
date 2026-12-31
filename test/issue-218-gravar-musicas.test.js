import { describe, test, before, after } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import { pathToFileURL } from 'node:url';
import { build } from 'esbuild';
import React from 'react';
import TestRenderer, { act } from 'react-test-renderer';

const cacheDir = path.resolve('node_modules/.cache');
fs.mkdirSync(cacheDir, { recursive: true });
const bundlePath = path.join(cacheDir, 'issue-218-musics.bundle.mjs');
await build({
  stdin: {
    contents: `
      export { AppProvider, useApp } from './src/context/AppContext.jsx';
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
const { AppProvider, useApp, PlanningView, normalizeYoutubeUrl } = await import(pathToFileURL(bundlePath).href);

const h = React.createElement;
const CHURCH_ID = '11111111-1111-4111-8111-111111111111';
const EVENT_ID = '22222222-2222-4222-8222-222222222222';
const STEP_A = '33333333-3333-4333-8333-333333333333';
const STEP_B = '44444444-4444-4444-8444-444444444444';
const music = (n, extra = {}) => ({
  id: `55555555-5555-4555-8555-${String(n).padStart(12, '0')}`,
  name: `Música ${n}`, artist: null, key: null, youtube_url: null, notes: null, ...extra,
});

const textOf = (node) => (typeof node === 'string' ? node : (node?.children || []).map(textOf).join(''));

// Servidor simulado com o contrato da 026 e da 036: guarda as etapas e recusa versão antiga
function createServer() {
  let clock = 0;
  const tick = () => `2026-12-31T12:00:${String(clock++).padStart(2, '0')}.123456+00:00`;
  const step = (id, title) => ({
    id, title, item_nature: 'liturgical', planned_duration_seconds: 600, prep_required_minutes: 0,
    status: 'pending', musics: [], updated_at: tick(),
  });
  const server = { items: [step(STEP_A, 'Louvor'), step(STEP_B, 'Palavra')], calls: [], fail: null, tick };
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
        if (server.fail === 'offline') return { data: null, error: { message: 'Failed to fetch' } };
        return {
          data: [{
            event: { id: EVENT_ID, church_id: CHURCH_ID, program_status: 'draft', duration_policy: 'warn', program_version: 1 },
            items: structuredClone(server.items.map((it, i) => ({ ...it, sequence_order: i + 1 }))),
          }],
          error: null,
        };
      }
      const item = server.items.find(it => it.id === p?.p_item_id);
      if (fn === 'set_event_item_musics') {
        server.calls.push(p);
        if (server.fail === 'recusa') return { data: null, error: { code: 'P0020', message: 'As músicas só podem ser alteradas antes de a etapa começar.' } };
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

// Abre a tela como um aparelho novo, lendo tudo do servidor
async function openDevice(server) {
  const ref = {};
  function Screen() {
    ref.app = useApp();
    return ref.app.event ? h(PlanningView) : null;
  }
  let renderer;
  await act(async () => {
    renderer = TestRenderer.create(h(AppProvider, {
      initialUserId: 'marcos', churchId: CHURCH_ID, supabaseClient: server.client,
    }, h(Screen)));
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
  const chips = () => root.findAll(n => n.props?.className === 'planning-music-chip');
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
  return { ref, root, buttons, chips, names, add, save, has, error };
}

describe('Issue #218 — Gravar as músicas no servidor', () => {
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

  test('CA01: a música cadastrada na tela aparece completa e na ordem em outro aparelho', async () => {
    const server = createServer();
    const s = await openDevice(server);
    await s.add({ name: ' Bondade de Deus ', artist: 'Isaías Saad', url: ' YouTu.be/dQw4w9WgXcQ ', notes: 'Suave' }, { key: 'A' });
    assert.equal(s.has('btn-save-music'), false, 'a janela fecha depois de gravar');
    await s.add({ name: 'A Bênção' });

    const other = await openDevice(server);
    const [first, second] = other.ref.app.event.activities[0].musics;
    assert.deepEqual({ ...first, id: null }, {
      id: null, name: 'Bondade de Deus', artist: 'Isaías Saad', key: 'A', youtubeUrl: 'https://youtu.be/dQw4w9WgXcQ', notes: 'Suave',
    });
    assert.equal(second.name, 'A Bênção');
    assert.match(textOf(other.chips()[0]), /Bondade de Deus.*Tom A.*Isaías Saad.*Suave/);
    assert.deepEqual(other.names(STEP_B), []);
  });

  test('CA02: mudar a ordem das etapas ou editar uma etapa preserva as músicas', async () => {
    const server = createServer();
    const s = await openDevice(server);
    await s.add({ name: 'Primeira' });
    await act(async () => { assert.equal((await s.ref.app.moveActivityDownInEvent(STEP_A)).success, true); });
    assert.deepEqual(s.ref.app.event.activities.map(a => a.id), [STEP_B, STEP_A]);
    assert.deepEqual(s.names(), ['Primeira']);

    // Editar a etapa e, em seguida, mexer nas músicas não pode acusar conflito falso
    await act(async () => { assert.equal((await s.ref.app.updateActivityInEvent(STEP_A, { title: 'Louvor 2' })).success, true); });
    const musics = s.ref.app.event.activities[1].musics;
    await act(async () => {
      const res = await s.ref.app.saveActivityMusics(STEP_A, [...musics, { ...music(2), name: 'Segunda' }]);
      assert.equal(res.success, true, res.error);
    });
    assert.deepEqual((await openDevice(server)).names(), ['Primeira', 'Segunda']);
  });

  test('CA03: a lista sem uma música e em outra ordem fica gravada', async () => {
    const server = createServer();
    server.items[0].musics = [music(1), music(2), music(3)];
    const s = await openDevice(server);
    const [a, , c] = s.ref.app.event.activities[0].musics;
    await act(async () => { assert.equal((await s.ref.app.saveActivityMusics(STEP_A, [c, a])).success, true); });
    assert.deepEqual((await openDevice(server)).names(), ['Música 3', 'Música 1']);
  });

  test('CA04 e CA06: recusa do servidor aparece na janela e a música não entra na lista', async () => {
    const server = createServer();
    const s = await openDevice(server);
    server.fail = 'recusa';
    await s.add({ name: 'Não grava' });
    assert.match(s.error(), /antes de a etapa começar/);
    assert.deepEqual(s.names(), []);
  });

  test('CA04: sem confirmação, vale o que está no servidor', async () => {
    const server = createServer();
    const s = await openDevice(server);
    server.fail = 'perdida';
    await s.add({ name: 'Sem rede' });
    assert.match(s.error(), /não confirmou/);
    assert.deepEqual(s.names(), []);

    // Gravou, mas a resposta se perdeu: a releitura confirma e nada é duplicado
    server.fail = 'resposta perdida';
    await s.save();
    assert.equal(s.error(), null);
    assert.deepEqual(s.names(), ['Sem rede']);
    assert.equal(server.items[0].musics.length, 1);

    // Nem a releitura funciona: avisa e bloqueia novas alterações
    server.fail = 'offline';
    await s.add({ name: 'Offline' });
    assert.match(s.error(), /Recarregue a página/);
    assert.equal(s.root.findByProps({ id: 'btn-save-music' }).props.disabled, true);
  });

  test('CA04: resposta incerta só é confirmada com a lista idêntica e a etapa existente', async () => {
    const server = createServer();
    server.items[0].musics = [music(1)];
    const s = await openDevice(server);
    server.fail = 'perdida';
    const [saved] = s.ref.app.event.activities[0].musics;
    const send = async (list) => {
      let res;
      await act(async () => { res = await s.ref.app.saveActivityMusics(STEP_A, list); });
      return res;
    };
    assert.equal((await send([{ ...saved, notes: 'Mudou' }])).success, false, 'mesmo id com outro valor');
    server.items.shift();
    const res = await send([]);
    assert.equal(res.success, false, 'etapa ausente não confirma exclusão da última música');
    assert.match(res.error, /não existe mais/);
  });

  test('link: só vídeo do YouTube é aceito, e a recusa não chama o servidor', async () => {
    const id = 'dQw4w9WgXcQ';
    assert.equal(normalizeYoutubeUrl(''), '');
    assert.equal(normalizeYoutubeUrl(`HTTP://WWW.YouTube.com/watch?v=${id}&t=1`), `https://www.youtube.com/watch?v=${id}&t=1`);
    for (const url of [`m.youtube.com/watch?app=desktop&v=${id}`, `https://youtube.com/shorts/${id}?si=x`, `https://youtu.be/${id}?si=x`]) {
      assert.ok(normalizeYoutubeUrl(url), url);
    }
    for (const url of ['javascript:alert(1)', 'https://', `https://exemplo.com/watch?v=${id}`,
      `https://youtube.com.exemplo.com/watch?v=${id}`, `https://youtube.com@exemplo.com/watch?v=${id}`,
      'https://www.youtube.com/', `https://youtu.be/${id}longo`, `https://youtu.be/${id}?a=1 b`]) {
      assert.equal(normalizeYoutubeUrl(url), null, url);
    }
    const server = createServer();
    const s = await openDevice(server);
    await s.add({ name: 'Link errado', url: 'https://exemplo.com/video' });
    assert.match(s.error(), /vídeo do YouTube/);
    assert.equal(server.calls.length, 0);
  });

  test('CA05 e CA06: etapa iniciada é recusada antes de chamar o servidor', async () => {
    const server = createServer();
    server.items[0].status = 'in_progress';
    const s = await openDevice(server);
    await s.add({ name: 'Tarde demais' });
    assert.match(s.error(), /antes de a etapa começar/);
    assert.equal(server.calls.length, 0);
  });

  test('CA07: duas pessoas na mesma etapa não apagam o trabalho uma da outra', async () => {
    const server = createServer();
    const ana = await openDevice(server);
    const bia = await openDevice(server);
    await ana.add({ name: 'Da Ana' });
    await bia.add({ name: 'Da Bia' });
    assert.match(bia.error(), /Outra pessoa alterou/);
    assert.deepEqual(bia.names(), ['Da Ana'], 'a lista de quem perdeu a corrida é atualizada');
    await bia.save();
    assert.equal(bia.error(), null);
    assert.deepEqual((await openDevice(server)).names(), ['Da Ana', 'Da Bia']);
  });

  test('CA08: tom é opcional e a tela não mostra "Tom" vazio', async () => {
    const server = createServer();
    const s = await openDevice(server);
    await s.add({ name: 'Dança' }, { key: '' });
    assert.equal(server.items[0].musics[0].key, null);
    assert.equal(textOf(s.chips()[0]), 'Dança');
  });

  test('servidor ainda sem a migração 036: a etapa carrega com a lista vazia', async () => {
    const server = createServer();
    server.items.forEach(it => { delete it.musics; });
    assert.deepEqual((await openDevice(server)).names(), []);
  });
});
