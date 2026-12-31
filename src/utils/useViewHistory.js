import { useCallback, useEffect, useRef, useState } from 'react';

/**
 * Tela atual da igreja ligada ao botão Voltar do navegador (Issue #208).
 *
 * Abrir uma tela cria uma entrada no histórico, então Voltar retorna ao Início em vez de sair
 * da aplicação. Com `locked` (operação em andamento), Voltar mantém a tela atual.
 */
export function useViewHistory(locked = false) {
  const [view, setView] = useState('home');
  const viewRef = useRef('home');
  const lockedRef = useRef(locked);
  lockedRef.current = locked;

  const show = useCallback((next) => {
    viewRef.current = next;
    setView(next);
  }, []);

  useEffect(() => {
    if (typeof window === 'undefined' || !window.history?.pushState || !window.addEventListener) return undefined;
    // Entrada que sobrou de uma página recarregada: a tela já recomeçou no Início
    if (window.history.state?.churchView) window.history.replaceState(null, '');

    const onPopState = (e) => {
      if (lockedRef.current && viewRef.current !== 'home') {
        window.history.pushState({ churchView: viewRef.current }, '');
        return;
      }
      show(e.state?.churchView || 'home');
    };
    window.addEventListener('popstate', onPopState);
    return () => window.removeEventListener('popstate', onPopState);
  }, [show]);

  const navigate = useCallback((next) => {
    const history = typeof window === 'undefined' ? null : window.history;
    show(next);
    if (next === 'home') {
      if (history?.state?.churchView && history.back) history.back();
    } else if (history?.pushState) {
      history.pushState({ churchView: next }, '');
    }
  }, [show]);

  return [view, navigate];
}
