/**
 * pendingWrites.js — Controle de gravações em andamento para recarga segura da página.
 *
 * Gravações encapsuladas por trackWrites são contadas. reloadWhenIdle só recarrega a página
 * depois que todas terminarem, para não interromper uma gravação composta no meio.
 */

const state = { count: 0 };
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

export function trackWrites(fn) {
  return async function trackedWrite(...args) {
    const end = beginWrite();
    try {
      return await fn.apply(this, args);
    } finally {
      end();
    }
  };
}

export function reloadWhenIdle() {
  if (typeof window === 'undefined') return;
  if (state.count === 0) {
    window.location.reload();
    return;
  }
  idleWaiters.push(() => window.location.reload());
}
