/**
 * pendingWrites.js — Controle de gravações para troca de vínculo com recarga segura da página.
 *
 * - trackWrites: envolve uma gravação isolada. Durante a transição, recusa a gravação, a menos
 *   que ela carregue o token de uma operação composta ainda ativa (ver trackOperation).
 * - trackOperation: envolve uma operação composta (várias gravações em sequência). Recebe um
 *   token explícito, repassado aos passos internos. Durante a transição, recusa o início de nova
 *   operação, mas os passos que apresentam o token de uma operação já admitida continuam, para
 *   não deixar dados parciais no servidor. Gravações avulsas nunca usam esse caminho.
 * - reloadWhenIdle: recarrega a página só depois que todas as gravações terminarem.
 */

const BLOCK_MESSAGE = 'Vínculo em atualização. Aguarde a recarga da página antes de gravar.';

const state = {
  count: 0,
  blocked: false,
  reloadScheduled: false,
};
const activeOperations = new Set();
const idleWaiters = [];

// Por padrão, o token vem do primeiro argumento (objeto de opções).
const defaultTokenPicker = (args) => args[0]?.operationToken;

function isActiveOperation(token) {
  return token !== undefined && token !== null && activeOperations.has(token);
}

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

export function trackWrites(fn, pickToken = defaultTokenPicker) {
  return async function trackedWrite(...args) {
    if (state.blocked && !isActiveOperation(pickToken(args))) {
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
    const token = {};
    activeOperations.add(token);
    const end = beginWrite();
    try {
      return await fn.call(this, token, ...args);
    } finally {
      activeOperations.delete(token);
      end();
    }
  };
}

export function isReloadScheduled() {
  return state.reloadScheduled;
}

const NOTICE_ID = 'transition-notice';
const STALL_MS = 20000;
let stallTimer = null;

// Aviso da transição: fica fora de #root (que recebe inert), para continuar acessível.
// Vale para qualquer caminho que agende a recarga, inclusive o seletor de igreja.
function renderNotice(stalled) {
  if (typeof document === 'undefined') return;
  let el = document.getElementById(NOTICE_ID);
  if (!el) {
    el = document.createElement('div');
    el.id = NOTICE_ID;
    el.setAttribute('role', 'status');
    el.setAttribute('aria-live', 'polite');
    Object.assign(el.style, {
      position: 'fixed', inset: '0', zIndex: '9999', background: '#fff',
      display: 'flex', flexDirection: 'column', alignItems: 'center',
      justifyContent: 'center', gap: '16px', fontSize: '16px',
    });
    document.body.appendChild(el);
  }
  el.replaceChildren();
  const text = document.createElement('p');
  if (!stalled) {
    text.textContent = 'Atualizando vínculo…';
    el.appendChild(text);
    return;
  }
  // Interrupção explícita: a recarga antes de terminar a gravação pode deixar itens não salvos.
  text.textContent = 'Uma gravação ainda não terminou. Se você recarregar agora, parte dos itens pode não ter sido salva e precisará ser conferida depois.';
  el.appendChild(text);
  const button = document.createElement('button');
  button.type = 'button';
  button.textContent = 'Recarregar mesmo assim';
  button.addEventListener('click', () => window.location.reload());
  el.appendChild(button);
}

export function reloadWhenIdle() {
  if (typeof window === 'undefined') return;
  if (state.reloadScheduled) return;
  state.reloadScheduled = true;
  state.blocked = true;
  document.getElementById('root')?.setAttribute('inert', '');
  renderNotice(false);
  if (state.count === 0) {
    window.location.reload();
    return;
  }
  stallTimer = setTimeout(() => renderNotice(true), STALL_MS);
  idleWaiters.push(() => {
    clearTimeout(stallTimer);
    window.location.reload();
  });
}
