/**
 * rpcErrorUtils.js — Helper puro para extrair `code` e `message` de erros RPC
 * (inclusive quando o código vem apenas no corpo JSON de respostas HTTP 500, como P0020).
 * Issue #168.
 */

function parseJsonObject(value) {
  if (!value) return null;
  if (typeof value === 'object' && !Array.isArray(value)) {
    return value;
  }
  if (typeof value !== 'string') return null;
  const trimmed = value.trim();
  if (!trimmed.startsWith('{') || !trimmed.endsWith('}')) return null;
  try {
    const parsed = JSON.parse(trimmed);
    return parsed && typeof parsed === 'object' && !Array.isArray(parsed) ? parsed : null;
  } catch {
    return null;
  }
}

function firstNonEmptyString(...values) {
  for (const val of values) {
    if (typeof val === 'string' && val.trim().length > 0) {
      return val.trim();
    }
  }
  return '';
}

/**
 * Extrai `{ code, message, status }` de um erro RPC do Supabase/PostgREST,
 * lendo `code` e `message` tanto da raiz do objeto de erro quanto do corpo JSON
 * (ex.: `error.body`, `error.responseBody`, `error.context?.body` ou `error.message` serializado).
 * Nunca lança exceção mesmo quando o corpo não é JSON válido.
 */
export function extractRpcErrorInfo(error) {
  if (!error) {
    return { code: '', message: '', status: 0 };
  }

  if (typeof error === 'string') {
    const parsed = parseJsonObject(error);
    if (parsed) {
      return {
        code: firstNonEmptyString(parsed.code),
        message: firstNonEmptyString(parsed.message, parsed.error_description, parsed.error),
        status: Number(parsed.status || 0) || 0,
      };
    }
    return { code: '', message: error.trim(), status: 0 };
  }

  if (typeof error !== 'object') {
    return { code: '', message: String(error), status: 0 };
  }

  const parsedBody =
    parseJsonObject(error.body) ||
    parseJsonObject(error.responseBody) ||
    parseJsonObject(error.context?.body) ||
    parseJsonObject(error.context?.responseBody) ||
    parseJsonObject(error.response?.body) ||
    parseJsonObject(error.data);

  const parsedMessage = parseJsonObject(error.message);

  const code = firstNonEmptyString(
    error.code,
    parsedBody?.code,
    parsedMessage?.code,
    error.context?.code,
    error.cause?.code
  );

  const rawDirectMessage = typeof error.message === 'string' && !parsedMessage ? error.message : '';
  const message = firstNonEmptyString(
    parsedBody?.message,
    parsedMessage?.message,
    rawDirectMessage,
    error.context?.message,
    error.cause?.message
  );

  const status = Number(
    error.status ??
    error.statusCode ??
    error.context?.status ??
    error.response?.status ??
    parsedBody?.status ??
    0
  ) || 0;

  return { code, message, status };
}

/**
 * Mapeia erros `P0020` de liturgia/edição de culto para mensagens claras ao usuário.
 * Retorna `null` quando o erro não é `P0020`, preservando o comportamento dos demais erros.
 */
export function mapLiturgyP0020ErrorMessage(error, fallback = '') {
  const { code, message } = extractRpcErrorInfo(error);
  if (code !== 'P0020') return null;

  const lower = message.toLowerCase();

  if (lower.includes('membro não está ativo na lista de líderes de liturgia')) {
    return 'O membro indicado não está na lista de líderes de liturgia desta igreja.';
  }
  if (
    lower.includes('não está ativo na lista de líderes de liturgia desta igreja') &&
    (lower.includes('líder de liturgia indicado') || lower.includes('novo líder de liturgia'))
  ) {
    return 'O líder de liturgia indicado precisa estar ativo na lista desta igreja. Escolha outro líder ou peça a um administrador para atualizar a lista.';
  }
  if (lower.includes('já utilizado para outra operação') || lower.includes('parâmetros divergentes')) {
    return 'Esta operação já foi registrada com outros dados. Recarregue os dados antes de tentar novamente.';
  }
  if (lower.includes('versão esperada divergente')) {
    return 'Versão esperada divergente da versão atual do evento. Recarregue os dados e tente novamente.';
  }
  if (lower.includes('já está ativo na lista de líderes de liturgia')) {
    return 'Este membro já está ativo na lista de líderes de liturgia desta igreja.';
  }
  if (lower.includes('finalizado ou cancelado')) {
    return 'Não é possível alterar a liturgia de um evento finalizado ou cancelado.';
  }
  if (lower.includes('evento não encontrado')) {
    return 'Evento não encontrado nesta igreja.';
  }
  if (lower.includes('não encontrado ou inativo')) {
    return 'O membro indicado não foi encontrado ou está inativo nesta igreja.';
  }

  return message || fallback;
}
