/**
 * liturgyLeaderService.js — Serviços para a lista simples de líderes de liturgia da igreja (Issue #150).
 *
 * Mapeia as RPCs do incremento 030:
 * - public.list_church_liturgy_leaders(p_church_id)
 * - public.add_church_liturgy_leader(p_church_id, p_command_id, p_member_id)
 * - public.remove_church_liturgy_leader(p_church_id, p_command_id, p_member_id)
 */

import { isDefinitiveLiturgicalError } from './liturgicalCommandService.js';
import { extractRpcErrorInfo, mapLiturgyP0020ErrorMessage } from './rpcErrorUtils.js';

/**
 * Normaliza uma linha retornada por list_church_liturgy_leaders.
 */
export function normalizeChurchLiturgyLeaderRow(row) {
  if (!row || typeof row !== 'object') return null;
  const memberId = row.member_id ?? row.memberId ?? row.id ?? null;
  if (!memberId) return null;
  return {
    memberId: String(memberId),
    name: row.display_name ?? row.name ?? 'Membro',
    createdAt: row.created_at ?? row.createdAt ?? null,
    updatedAt: row.updated_at ?? row.updatedAt ?? null,
  };
}

/**
 * Extrai a lista de líderes de liturgia a partir da resposta da RPC list_church_liturgy_leaders.
 * Retorna null quando o formato é desconhecido/inválido.
 */
export function extractChurchLiturgyLeadersFromRpc(data) {
  if (Array.isArray(data)) {
    return data.map(normalizeChurchLiturgyLeaderRow).filter(Boolean);
  }
  if (data && typeof data === 'object' && Array.isArray(data.leaders)) {
    return data.leaders.map(normalizeChurchLiturgyLeaderRow).filter(Boolean);
  }
  return null;
}

/**
 * Valida estritamente o recibo canônico das RPCs add/remove_church_liturgy_leader.
 * Exige todos os identificadores do recibo e confere member_id e status retornados
 * com o alvo e a ação solicitada antes de aceitar como sucesso (Achado #7 Codex).
 */
export function validateChurchLiturgyLeaderReceipt(data, commandId, churchId, expectedAction, expectedMemberId) {
  if (!data) return null;
  const rows = Array.isArray(data) ? data : [data];
  if (rows.length !== 1) return null;
  const receipt = rows[0];
  if (!receipt || typeof receipt !== 'object') return null;

  if (!commandId || receipt.command_id !== commandId) return null;
  if (!churchId || receipt.church_id !== churchId) return null;
  if (!expectedAction || receipt.action !== expectedAction) return null;
  if (!receipt.result_entity_id || typeof receipt.result_entity_id !== 'string') return null;
  if (!receipt.created_at || typeof receipt.created_at !== 'string' || Number.isNaN(Date.parse(receipt.created_at))) {
    return null;
  }

  const payload = receipt.result_payload;
  if (!payload || typeof payload !== 'object' || Array.isArray(payload)) return null;
  if (!payload.liturgy_leader_entry_id || payload.liturgy_leader_entry_id !== receipt.result_entity_id) {
    return null;
  }
  if (!expectedMemberId || !payload.member_id || String(payload.member_id) !== String(expectedMemberId)) {
    return null;
  }

  const expectedStatus = expectedAction === 'add_church_liturgy_leader'
    ? 'active'
    : expectedAction === 'remove_church_liturgy_leader'
    ? 'inactive'
    : null;
  if (!expectedStatus || payload.status !== expectedStatus) {
    return null;
  }

  return receipt;
}

/**
 * Filtra os seletores de líder da liturgia por evento para conter EXCLUSIVAMENTE
 * os membros ativos na lista simples de líderes de liturgia da igreja (Issue #150 CA4).
 */
export function filterSelectableLiturgyLeaders(churchLiturgyLeaders = [], members = []) {
  if (!Array.isArray(churchLiturgyLeaders) || churchLiturgyLeaders.length === 0) {
    return [];
  }
  const membersById = new Map(
    (Array.isArray(members) ? members : []).map(m => [String(m.id), m])
  );
  const seen = new Set();
  const result = [];
  for (const entry of churchLiturgyLeaders) {
    const id = String(entry?.memberId || entry?.member_id || '');
    if (!id || seen.has(id)) continue;
    seen.add(id);
    const memberInfo = membersById.get(id);
    result.push({
      id,
      memberId: id,
      name: entry.name || entry.display_name || memberInfo?.name || 'Membro',
      roles: memberInfo?.roles || ['membro'],
      teams: memberInfo?.teams || [],
      createdAt: entry.createdAt || entry.created_at || null,
      updatedAt: entry.updatedAt || entry.updated_at || null,
    });
  }
  return result;
}

/**
 * Retorna os membros ativos da igreja que ainda NÃO fazem parte da lista de líderes de liturgia.
 * Não exige liderança de equipe (Issue #150 CA2).
 */
export function getEligibleMembersForLiturgyLeaderList(members = [], churchLiturgyLeaders = []) {
  const existingIds = new Set(
    (Array.isArray(churchLiturgyLeaders) ? churchLiturgyLeaders : [])
      .map(l => String(l?.memberId || l?.member_id || ''))
      .filter(Boolean)
  );
  return (Array.isArray(members) ? members : [])
    .filter(m => m && m.id && m.active !== false && !existingIds.has(String(m.id)))
    .sort((a, b) => String(a.name || '').localeCompare(String(b.name || ''), 'pt-BR', { sensitivity: 'base' }));
}

function classifyLiturgyLeaderErrorMessage(error, fallback) {
  const { code, message: msg } = extractRpcErrorInfo(error);
  const lower = msg.toLowerCase();
  if (code === '42501' || lower.includes('apenas administradores')) {
    return 'Permissão insuficiente. Apenas administradores ativos podem gerenciar a lista de líderes de liturgia.';
  }
  if (code === '28000') {
    return 'Sessão expirada ou não autenticada. Faça login novamente.';
  }
  if (code === 'P0020') {
    return mapLiturgyP0020ErrorMessage(error, fallback) || msg || fallback;
  }
  if (code === '23505') {
    return msg || fallback;
  }
  return msg || fallback;
}

export async function fetchChurchLiturgyLeadersRemote(supabaseClient, churchId) {
  if (!supabaseClient || typeof supabaseClient.rpc !== 'function' || !churchId) {
    return { success: false, data: [], error: 'Cliente Supabase ou igreja não informado.' };
  }
  try {
    const { data, error } = await supabaseClient.rpc('list_church_liturgy_leaders', {
      p_church_id: churchId,
    });
    if (error) {
      const extracted = extractRpcErrorInfo(error);
      return {
        success: false,
        data: [],
        code: extracted.code || error.code,
        error: classifyLiturgyLeaderErrorMessage(error, 'Não foi possível carregar a lista de líderes de liturgia.'),
      };
    }
    const parsed = extractChurchLiturgyLeadersFromRpc(data);
    if (parsed === null) {
      return {
        success: false,
        data: [],
        error: 'Resposta inesperada do servidor ao carregar a lista de líderes de liturgia.',
      };
    }
    return { success: true, data: parsed, error: null };
  } catch (err) {
    return {
      success: false,
      data: [],
      error: err?.message || 'Erro de comunicação ao carregar a lista de líderes de liturgia.',
    };
  }
}

export async function addChurchLiturgyLeaderRemote(supabaseClient, churchId, memberId, commandId) {
  if (!supabaseClient || typeof supabaseClient.rpc !== 'function') {
    return { success: false, uncertain: false, error: 'Cliente Supabase indisponível.' };
  }
  if (!churchId || !memberId || !commandId) {
    return { success: false, uncertain: false, error: 'Parâmetros obrigatórios ausentes para adicionar líder de liturgia.' };
  }
  try {
    const { data, error } = await supabaseClient.rpc('add_church_liturgy_leader', {
      p_church_id: churchId,
      p_command_id: commandId,
      p_member_id: memberId,
    });
    if (error) {
      const extracted = extractRpcErrorInfo(error);
      return {
        success: false,
        uncertain: !isDefinitiveLiturgicalError(error),
        code: extracted.code || error.code,
        error: classifyLiturgyLeaderErrorMessage(error, 'Não foi possível adicionar o membro à lista de líderes de liturgia.'),
      };
    }
    const receipt = validateChurchLiturgyLeaderReceipt(data, commandId, churchId, 'add_church_liturgy_leader', memberId);
    if (!receipt) {
      return {
        success: false,
        uncertain: true,
        error: 'O servidor não retornou um recibo válido ao adicionar o líder de liturgia.',
      };
    }
    return { success: true, uncertain: false, receipt, error: null };
  } catch (err) {
    return {
      success: false,
      uncertain: true,
      error: err?.message || 'Falha na comunicação com o servidor ao adicionar líder de liturgia.',
    };
  }
}

export async function removeChurchLiturgyLeaderRemote(supabaseClient, churchId, memberId, commandId) {
  if (!supabaseClient || typeof supabaseClient.rpc !== 'function') {
    return { success: false, uncertain: false, error: 'Cliente Supabase indisponível.' };
  }
  if (!churchId || !memberId || !commandId) {
    return { success: false, uncertain: false, error: 'Parâmetros obrigatórios ausentes para remover líder de liturgia.' };
  }
  try {
    const { data, error } = await supabaseClient.rpc('remove_church_liturgy_leader', {
      p_church_id: churchId,
      p_command_id: commandId,
      p_member_id: memberId,
    });
    if (error) {
      const extracted = extractRpcErrorInfo(error);
      return {
        success: false,
        uncertain: !isDefinitiveLiturgicalError(error),
        code: extracted.code || error.code,
        error: classifyLiturgyLeaderErrorMessage(error, 'Não foi possível remover o membro da lista de líderes de liturgia.'),
      };
    }
    const receipt = validateChurchLiturgyLeaderReceipt(data, commandId, churchId, 'remove_church_liturgy_leader', memberId);
    if (!receipt) {
      return {
        success: false,
        uncertain: true,
        error: 'O servidor não retornou um recibo válido ao remover o líder de liturgia.',
      };
    }
    return { success: true, uncertain: false, receipt, error: null };
  } catch (err) {
    return {
      success: false,
      uncertain: true,
      error: err?.message || 'Falha na comunicação com o servidor ao remover líder de liturgia.',
    };
  }
}
