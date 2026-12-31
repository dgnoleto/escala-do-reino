import { afterEach, beforeEach, describe, test } from 'node:test';
import assert from 'node:assert/strict';
import React from 'react';
import TestRenderer, { act } from 'react-test-renderer';
import { useViewHistory } from '../src/utils/useViewHistory.js';

globalThis.IS_REACT_ACT_ENVIRONMENT = true;

// Histórico mínimo com o comportamento do navegador que o hook usa
function makeWindow(initialState = null) {
  const entries = [initialState];
  let index = 0;
  const listeners = new Set();
  const go = (delta) => {
    if (index + delta < 0 || index + delta >= entries.length) return false;
    index += delta;
    listeners.forEach(fn => fn({ state: entries[index] }));
    return true;
  };
  return {
    addEventListener: (_, fn) => listeners.add(fn),
    removeEventListener: (_, fn) => listeners.delete(fn),
    history: {
      get state() { return entries[index]; },
      pushState(state) { entries.splice(index + 1); entries.push(state); index += 1; },
      replaceState(state) { entries[index] = state; },
      back: () => go(-1),
    },
    go,
  };
}

describe('Issue #208: botão Voltar do navegador', () => {
  let previousWindow;
  let current;
  let tree;

  function Harness({ locked }) {
    const [view, navigate] = useViewHistory(locked);
    current = { view, navigate };
    return null;
  }

  async function mount(state) {
    globalThis.window = makeWindow(state);
    await act(async () => { tree = TestRenderer.create(React.createElement(Harness, { locked: false })); });
  }
  const go = (delta) => act(async () => { globalThis.window.go(delta); });
  const navigate = (view) => act(async () => { current.navigate(view); });

  beforeEach(() => { previousWindow = globalThis.window; });
  afterEach(async () => {
    await act(async () => { tree.unmount(); });
    globalThis.window = previousWindow;
  });

  test('Voltar retorna ao Início e Avançar reabre a tela', async () => {
    await mount();
    await navigate('planning');
    assert.equal(current.view, 'planning');
    await go(-1);
    assert.equal(current.view, 'home');
    await go(1);
    assert.equal(current.view, 'planning');
  });

  test('o botão de voltar da tela consome a entrada do histórico', async () => {
    await mount();
    await navigate('admin');
    await navigate('home');
    assert.equal(current.view, 'home');
    assert.equal(globalThis.window.history.state, null);
  });

  test('com operação em andamento, Voltar mantém a tela', async () => {
    await mount();
    await navigate('teams');
    await act(async () => { tree.update(React.createElement(Harness, { locked: true })); });
    await go(-1);
    assert.equal(current.view, 'teams');
    await act(async () => { tree.update(React.createElement(Harness, { locked: false })); });
    await go(-1);
    assert.equal(current.view, 'home');
  });

  test('página recarregada recomeça no Início e limpa a entrada antiga', async () => {
    await mount({ churchView: 'planning' });
    assert.equal(current.view, 'home');
    assert.equal(globalThis.window.history.state, null);
  });
});
