/**
 * pendingWrites.js — Controle de gravações para troca de vínculo com recarga segura da página.
 *
 * - trackWrites: envolve uma gravação isolada; conta-a e, durante a transição, a recusa.
 * - trackOperation: envolve uma operação composta (várias gravações em sequência); conta-a
 *   inteira e, durante a transição, recusa apenas o início de nova operação. Passos de uma
 *   operação já iniciada continuam, para não deixar dados parciais no servidor.
 * - reloadWhenIdle: recarrega a página só depois que todas as gravações terminarem.
 */

const BLOCK_MESSAGE = 'Vínculo em atualização. Aguarde a recarga da página antes de gravar.';

const state = {
  count: 0,
  operationDepth: 0,
  blocked: false,
  reloadScheduled: false,
};
const idleWaiters = [];

export function beginWrite() {
  state.count += 1;
  let ended = false;
  return () => {
    if (ended) return;
    ended = true;
    state.count -= 1;
    if (state.count === 0) {
      idleWaiters.splice(0).forEach(fn => fn());
    }
  };
}

export function setWritesBlocked(value) {
  state.blocked = Boolean(value);
}

export function trackWrites(fn) {
  return async function trackedWrite(...args) {
    if (state.blocked && state.operationDepth === 0) {
      throw new Error(BLOCK_MESSAGE);
    }
    const end = beginWrite();
    try {
      return await fn.apply(this, args);
    } finally {
      end();
    }
  };
}

export function trackOperation(fn) {
  return async function trackedOperation(...args) {
    if (state.blocked) {
      throw new Error(BLOCK_MESSAGE);
    }
    const end = beginWrite();
    state.operationDepth += 1;
    try {
      return await fn.apply(this, args);
    } finally {
      state.operationDepth -= 1;
      end();
    }
  };
}

export function isReloadScheduled() {
  return state.reloadScheduled;
}

export function reloadWhenIdle() {
  if (typeof window === 'undefined') return;
  if (state.reloadScheduled) return;
  state.reloadScheduled = true;
  if (state.count === 0) {
    window.location.reload();
    return;
  }
  idleWaiters.push(() => window.location.reload());
}
