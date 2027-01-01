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
const bundlePath = path.join(cacheDir, 'issue-215-planning.bundle.mjs');
await build({
  stdin: {
    contents: `
      export { AppProvider, AppContext, useApp } from './src/context/AppContext.jsx';
      export { default as PlanningView } from './src/components/PlanningView.jsx';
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
const { AppProvider, AppContext, useApp, PlanningView } = await import(pathToFileURL(bundlePath).href);

const GUIDES = ['culto', 'etapas', 'servicos', 'escala', 'publicar'];
const h = React.createElement;

const textOf = (node) => {
  if (typeof node === 'string') return node;
  return (node?.children || []).map(textOf).join('');
};

// Renderiza a tela em memória; `overrides` troca valores do contexto só para a PlanningView
function render(overrides = {}) {
  const ref = {};
  function Screen() {
    ref.app = useApp();
    return h(AppContext.Provider, { value: { ...ref.app, ...overrides } }, h(PlanningView));
  }
  let renderer;
  act(() => {
    renderer = TestRenderer.create(h(AppProvider, { initialUserId: 'marcos' }, h(Screen)), {
      // Foco simulado: focar um botão dispara o onFocus dele, como no navegador
      createNodeMock: (el) => ({ focus: () => { ref.focused = el.props.id; el.props.onFocus?.(); } }),
    });
  });
  const { root } = renderer;
  const byId = (id) => root.find(n => typeof n.type === 'string' && n.props.id === id);
  const has = (id) => root.findAll(n => typeof n.type === 'string' && n.props.id === id).length > 0;
  const open = () => GUIDES.filter(g => !byId(`panel-planning-${g}`).props.hidden);
  const selected = () => GUIDES.filter(g => byId(`tab-planning-${g}`).props['aria-selected']);
  const panelOf = (id) => GUIDES.filter(g =>
    byId(`panel-planning-${g}`).findAll(n => typeof n.type === 'string' && n.props.id === id).length > 0);
  const press = (key, extra = {}) => {
    let prevented = false;
    act(() => {
      root.findByProps({ role: 'tablist' }).props.onKeyDown({ key, preventDefault: () => { prevented = true; }, ...extra });
    });
    return prevented;
  };
  const go = (g) => act(() => { byId(`tab-planning-${g}`).props.onClick(); });
  return { ref, renderer, root, byId, has, open, selected, panelOf, press, go };
}

describe('Issue #215 — Planejamento em guias', () => {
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

  test('CA01: guias na ordem do PO, com a Escala antes de Publicar (#31), e só a escolhida aparece', () => {
    const s = render();
    const tabs = s.root.findAll(n => n.type === 'button' && n.props.role === 'tab');
    assert.deepEqual(tabs.map(textOf), ['1Culto', '2Etapas', '3Serviços técnicos', '4Escala', '5Publicar']);
    assert.deepEqual(s.open(), ['culto']);
    for (const g of GUIDES) {
      s.go(g);
      assert.deepEqual(s.open(), [g]);
      assert.deepEqual(s.selected(), [g]);
    }
  });

  test('CA01 e CA04: cada parte fica na sua guia, e publicar só na última', () => {
    const s = render({ durationOverflowMinutes: 12 });
    assert.deepEqual(s.panelOf('select-current-event'), ['culto']);
    assert.deepEqual(s.panelOf('btn-open-create-event-modal'), ['culto']);
    assert.deepEqual(s.panelOf('select-service-template'), ['culto']);
    assert.deepEqual(s.panelOf('btn-open-new-activity-modal'), ['etapas']);
    assert.deepEqual(s.panelOf('section-parallel-services'), ['servicos']);
    for (const id of ['select-duration-policy', 'btn-save-program-draft', 'btn-publish-program', 'msg-publish-warning']) {
      assert.deepEqual(s.panelOf(id), ['publicar'], id);
    }
  });

  test('CA02: cadastrar usa o mesmo nome no botão e na janela, sem "edição"', () => {
    const s = render();
    assert.match(textOf(s.byId('btn-open-create-event-modal')), /Cadastrar novo culto/);
    act(() => { s.byId('btn-open-create-event-modal').props.onClick(); });
    assert.match(textOf(s.byId('modal-create-event')), /^Cadastrar novo culto/);
    assert.doesNotMatch(textOf(s.root), /edição|edições/i);
  });

  test('CA03: nome e situação do culto ficam fora das guias, sempre visíveis', () => {
    const s = render();
    const header = textOf(s.byId('planning-current-event'));
    assert.ok(header.includes(s.ref.app.event.title));
    assert.match(textOf(s.byId('badge-program-status')), /Rascunho|Publicado/);
    assert.deepEqual(s.panelOf('planning-current-event'), []);
    assert.deepEqual(s.panelOf('badge-program-status'), []);
  });

  test('CA05: trocar de guia mantém o culto e o que foi escolhido', () => {
    const s = render();
    const eventId = s.ref.app.event.id;
    const option = s.byId('select-service-template').findAllByType('option').find(o => o.props.value);
    act(() => { s.byId('select-service-template').props.onChange({ target: { value: option.props.value } }); });
    s.go('etapas');
    s.go('publicar');
    s.go('culto');
    assert.equal(s.byId('select-service-template').props.value, option.props.value);
    assert.equal(s.ref.app.event.id, eventId);
  });

  test('CA06: falha ao retirar um apoio aparece na própria guia', async () => {
    const s = render({
      removeParallelServiceFromCurrentEvent: async () => ({ success: false, error: 'Apoio com pessoa escalada.' }),
    });
    s.go('servicos');
    const button = s.root.find(n => n.type === 'button' && String(n.props.id).startsWith('btn-remove-parallel-service-')
      && n === s.root.findAll(x => x.type === 'button' && String(x.props.id).startsWith('btn-remove-parallel-service-'))[0]);
    await act(async () => { await button.props.onClick(); });
    assert.match(textOf(s.byId('msg-remove-parallel-error')), /Apoio com pessoa escalada/);
    assert.deepEqual(s.panelOf('msg-remove-parallel-error'), ['servicos']);
  });

  test('CA06: aviso de um culto some ao escolher outro', async () => {
    const s = render({ publishCurrentProgram: async () => ({ success: false, error: 'Falha do culto A.' }) });
    await act(async () => { await s.byId('btn-publish-program').props.onClick(); });
    assert.ok(s.has('msg-publish-error'));
    const other = s.ref.app.events.find(ev => ev.id !== s.ref.app.event.id);
    if (other) {
      act(() => { s.byId('select-current-event').props.onChange({ target: { value: other.id } }); });
    } else {
      await act(async () => {
        await s.ref.app.createEventEdition({
          title: 'Outro culto', type: 'Culto', plannedStartAt: '2027-01-10T19:00:00', plannedEndAt: '2027-01-10T20:45:00',
          durationPolicy: 'warn', activities: [], parallelServices: [],
        });
      });
    }
    assert.equal(s.has('msg-publish-error'), false);
  });

  test('CA07: sem culto cadastrado, não há guias e o cadastro fica à mão', () => {
    const s = render({ event: null, events: [] });
    assert.equal(s.root.findAllByProps({ role: 'tablist' }).length, 0);
    assert.match(textOf(s.byId('btn-open-create-event-modal')), /Cadastrar novo culto/);
  });

  test('CA09: o teclado move foco e seleção sempre juntos', () => {
    const s = render();
    const steps = [
      ['ArrowRight', 'etapas'], ['End', 'publicar'], ['ArrowRight', 'culto'],
      ['ArrowLeft', 'publicar'], ['Home', 'culto'],
    ];
    for (const [key, expected] of steps) {
      assert.equal(s.press(key), true);
      assert.deepEqual(s.selected(), [expected]);
      assert.equal(s.ref.focused, `tab-planning-${expected}`);
      assert.deepEqual(GUIDES.filter(g => s.byId(`tab-planning-${g}`).props.tabIndex === 0), [expected]);
    }
    // Defeito da #97: guia com foco e sem seleção
    act(() => { s.byId('tab-planning-servicos').props.onFocus(); });
    assert.deepEqual(s.selected(), ['servicos']);
    // Teclas que não são das guias seguem com o navegador (Alt+seta é o Voltar)
    assert.equal(s.press('ArrowUp'), false);
    assert.equal(s.press('ArrowLeft', { altKey: true }), false);
    assert.deepEqual(s.selected(), ['servicos']);
  });

  test('CA10: sem permissão, salvar, publicar e editar continuam bloqueados', () => {
    const s = render({ isAdmin: false, isLiturgyLeader: false, isChurchLiturgyLeader: false });
    assert.equal(s.has('btn-open-create-event-modal'), false);
    for (const id of ['btn-publish-program', 'btn-save-program-draft', 'select-duration-policy', 'btn-open-new-activity-modal', 'btn-open-new-parallel-service-modal']) {
      assert.equal(s.byId(id).props.disabled, true, id);
    }
  });
});
