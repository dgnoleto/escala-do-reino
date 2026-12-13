/**
 * Controle de modo de manutenção no front-end (Issue #156).
 *
 * Regras:
 * - Estado em produção é lido de `/maintenance.json` com `Cache-Control: no-store`.
 * - Falha de rede ou HTTP 404/erro de transporte mantém o último estado válido conhecido
 *   (na carga inicial, assume `enabled: false`).
 * - Conteúdo inválido, JSON malformado ou `enabled` não booleano falha fechado (`enabled: true`).
 * - Bypass exclusivo por e-mail normalizado (`trim().toLowerCase()`) configurado em
 *   `VITE_MAINTENANCE_BYPASS_ACCOUNTS` (público no bundle, sem segredos/UID/is_admin/URL/storage).
 */

export const MAINTENANCE_POLL_INTERVAL_MS = 45000;
export const MAINTENANCE_RETRY_INTERVAL_MS = 10000;
export const MAINTENANCE_JSON_PATH = '/maintenance.json';
export const MAINTENANCE_ERROR_CODE = 'MAINTENANCE_MODE';
export const MAINTENANCE_ERROR_MESSAGE =
  'Sistema em manutenção programada. Operação temporariamente bloqueada.';

function getDefaultBypassRaw() {
  return typeof import.meta !== 'undefined' && import.meta.env
    ? import.meta.env.VITE_MAINTENANCE_BYPASS_ACCOUNTS
    : '';
}

/**
 * Normaliza um endereço de e-mail para comparação exata.
 *
 * @param {unknown} email
 * @returns {string}
 */
export function normalizeBypassEmail(email) {
  return typeof email === 'string' ? email.trim().toLowerCase() : '';
}

/**
 * Faz o parse da lista de contas autorizadas para bypass durante a Janela B.
 *
 * @param {string} [rawValue]
 * @returns {Set<string>}
 */
export function parseBypassAccounts(rawValue = getDefaultBypassRaw()) {
  if (typeof rawValue !== 'string' || !rawValue.trim()) {
    return new Set();
  }
  const emails = rawValue
    .split(',')
    .map((item) => normalizeBypassEmail(item))
    .filter(Boolean);
  return new Set(emails);
}

/**
 * Verifica se o e-mail informado pertence à lista configurada de bypass.
 *
 * @param {unknown} email
 * @param {string|Set<string>} [bypassAccounts]
 * @returns {boolean}
 */
export function isEmailInBypassList(email, bypassAccounts = getDefaultBypassRaw()) {
  const normalized = normalizeBypassEmail(email);
  if (!normalized) return false;
  const allowSet = bypassAccounts instanceof Set
    ? bypassAccounts
    : parseBypassAccounts(bypassAccounts);
  return allowSet.has(normalized);
}

/**
 * Interpreta a resposta HTTP de `/maintenance.json`.
 *
 * - `!ok` (ex.: 404 ou erro HTTP):
 *   - Sem leitura válida prévia (`hasValidLoad = false`): falha fechado (`enabled: true`).
 *   - Após leitura válida (`hasValidLoad = true`): preserva `lastKnownEnabled`.
 * - `ok` com JSON malformado, objeto inválido ou `enabled` não booleano: falha fechado (`enabled: true`).
 *
 * @param {{ ok: boolean, text?: string, lastKnownEnabled?: boolean, hasValidLoad?: boolean }} params
 * @returns {{ enabled: boolean, valid: boolean }}
 */
export function resolveMaintenanceResponse({
  ok,
  text = '',
  lastKnownEnabled = false,
  hasValidLoad = true,
}) {
  if (!ok) {
    return { enabled: hasValidLoad ? Boolean(lastKnownEnabled) : true, valid: false };
  }

  try {
    const parsed = JSON.parse(text);
    if (!parsed || typeof parsed !== 'object' || Array.isArray(parsed) || typeof parsed.enabled !== 'boolean') {
      return { enabled: true, valid: false };
    }
    return { enabled: parsed.enabled, valid: true };
  } catch {
    return { enabled: true, valid: false };
  }
}

/**
 * Busca `/maintenance.json` exigindo `Cache-Control: no-store`.
 * Sem leitura válida prévia, falha fechado (`enabled: true`).
 * Após leitura válida, falha de rede ou 404 mantém `lastKnownEnabled`.
 *
 * @param {typeof fetch} [fetchImpl]
 * @param {boolean} [lastKnownEnabled]
 * @param {boolean} [hasValidLoad]
 * @returns {Promise<{ enabled: boolean, valid: boolean }>}
 */
export async function fetchMaintenanceStatus(
  fetchImpl = globalThis.fetch,
  lastKnownEnabled = false,
  hasValidLoad = true
) {
  if (typeof fetchImpl !== 'function') {
    return { enabled: hasValidLoad ? Boolean(lastKnownEnabled) : true, valid: false };
  }

  try {
    const response = await fetchImpl(MAINTENANCE_JSON_PATH, {
      cache: 'no-store',
      headers: {
        'Cache-Control': 'no-store',
        Pragma: 'no-cache',
      },
    });

    if (!response || !response.ok) {
      return resolveMaintenanceResponse({ ok: false, lastKnownEnabled, hasValidLoad });
    }

    const text = await response.text();
    return resolveMaintenanceResponse({ ok: true, text, lastKnownEnabled, hasValidLoad });
  } catch {
    return resolveMaintenanceResponse({ ok: false, lastKnownEnabled, hasValidLoad });
  }
}

let maintenanceState = {
  enabled: false,
  initialized: false,
  bypassEmail: null,
  bypassAccountsRaw: undefined,
  bypassed: false,
};

function recomputeBypassed(state) {
  if (!state.enabled) return false;
  const accounts = state.bypassAccountsRaw !== undefined
    ? state.bypassAccountsRaw
    : getDefaultBypassRaw();
  return isEmailInBypassList(state.bypassEmail, accounts);
}

/**
 * Atualiza o estado global de manutenção em memória.
 *
 * @param {{ enabled?: boolean, initialized?: boolean, bypassEmail?: string|null, bypassAccountsRaw?: string }} next
 */
export function setMaintenanceState(next = {}) {
  const updated = {
    ...maintenanceState,
    ...next,
  };
  updated.bypassed = recomputeBypassed(updated);
  maintenanceState = updated;
  return { ...maintenanceState };
}

/**
 * Atualiza apenas o e-mail da sessão atual para recalcular o bypass.
 *
 * @param {string|null} email
 */
export function syncMaintenanceBypassEmail(email) {
  return setMaintenanceState({ bypassEmail: email ?? null });
}

/**
 * Retorna cópia do estado global atual de manutenção.
 */
export function getMaintenanceState() {
  return { ...maintenanceState };
}

/**
 * Restaura o estado padrão em memória (uso em testes).
 */
export function resetMaintenanceState() {
  maintenanceState = {
    enabled: false,
    initialized: false,
    bypassEmail: null,
    bypassAccountsRaw: undefined,
    bypassed: false,
  };
}

/**
 * Retorna true quando a manutenção está ativa e a sessão atual NÃO possui bypass autorizado.
 *
 * @returns {boolean}
 */
export function isMaintenanceBlocked() {
  return Boolean(maintenanceState.enabled) && !Boolean(maintenanceState.bypassed);
}

/**
 * Cria erro padronizado de bloqueio por manutenção.
 *
 * @returns {Error & { code: string }}
 */
export function createMaintenanceError() {
  const error = new Error(MAINTENANCE_ERROR_MESSAGE);
  error.code = MAINTENANCE_ERROR_CODE;
  return error;
}

/**
 * Lança erro de manutenção caso o acesso esteja bloqueado.
 * Deve ser chamado antes de qualquer RPC nos serviços.
 */
export function assertNotInMaintenance() {
  if (isMaintenanceBlocked()) {
    throw createMaintenanceError();
  }
}
