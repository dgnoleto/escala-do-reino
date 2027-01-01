/**
 * liturgicalCommandService.js — Serviços e utilitários para o ciclo de equipes, cultos e escalas.
 *
 * Mapeia os endpoints RPC do incremento 015 no servidor:
 * 1. create_church_team, assign_team_leader (transfer_team_leadership);
 * 2. create_team_role, add_team_member, remove_team_member;
 * 3. grant_member_qualification, revoke_member_qualification;
 * 4. create_church_event, assign_event_liturgy_leader, start_event_service, finish_event_service, cancel_church_event;
 * 5. assign_event_participant, replace_event_participant;
 * 6. list_church_teams, list_church_team_roles, list_team_members, list_member_qualifications, list_church_events, list_event_assignments.
 *
 * Implementa validação estrita de recibos (B2-05), proteção contra respostas falsamente
 * positivas (null, [], ou recibo divergente) e retenção/reconciliação de comandos pendentes.
 */

import { isDefinitiveServerError as isDefinitiveMemberServerError } from './memberCommandService.js';
import { extractRpcErrorInfo } from './rpcErrorUtils.js';

// Chave canônica para retenção de comandos litúrgicos pendentes na sessão
export const PENDING_LITURGICAL_COMMAND_KEY = 'escala_pending_liturgical_command_v1';

/**
 * Valida estritamente se o retorno da RPC contém recibo canônico compatível.
 * Rejeita null, array vazio, objetos sem identificadores e recibos de outro comando/igreja/ação.
 *
 * @param {any} data Retorno bruto da RPC Supabase
 * @param {string} commandId UUID do comando enviado
 * @param {string} churchId UUID da igreja ativa
 * @param {string} [action] Ação esperada da RPC
 * @returns {object|null} Recibo validado ou null se inválido/divergente
 */
export function validateLiturgicalReceipt(data, commandId, churchId, action) {
  if (!data) return null;
  const rows = Array.isArray(data) ? data : [data];
  if (rows.length === 0) return null;
  const receipt = rows[0];
  if (!receipt || typeof receipt !== 'object') return null;

  if (receipt.command_id !== commandId) return null;
  if (receipt.church_id !== churchId) return null;
  // Ação é obrigatória e deve coincidir estritamente com a esperada
  if (!receipt.action || (action && receipt.action !== action)) return null;

  // receipt.created_at deve ser string ISO válida não vazia
  if (!receipt.created_at || typeof receipt.created_at !== 'string' || Number.isNaN(Date.parse(receipt.created_at))) {
    return null;
  }

  // Entidade e payload são obrigatórios para comprovação de efeito (B2-05)
  if (!receipt.result_entity_id) return null;
  if (!receipt.result_payload || typeof receipt.result_payload !== 'object' || Array.isArray(receipt.result_payload)) return null;

  // Coerência estrita entre entidade principal e identificador no payload (B2-05)
  const payload = receipt.result_payload;
  let payloadEntityId = null;
  const resolvedAction = action || receipt.action;

  switch (resolvedAction) {
    case 'create_church_team':
    case 'assign_team_leader':
      payloadEntityId = payload.team_id ?? payload.id;
      break;
    case 'create_team_role':
      payloadEntityId = payload.role_id ?? payload.team_role_id ?? payload.id;
      break;
    case 'add_team_member':
    case 'remove_team_member':
      payloadEntityId = payload.membership_id ?? payload.id;
      break;
    case 'grant_member_qualification':
    case 'revoke_member_qualification':
      payloadEntityId = payload.qualification_id ?? payload.id;
      break;
    case 'create_church_event':
    case 'assign_event_liturgy_leader':
    case 'start_event_service':
    case 'finish_event_service':
    case 'cancel_church_event':
      payloadEntityId = payload.event_id ?? payload.id;
      break;
    case 'create_event_item':
    case 'update_event_item':
    case 'remove_event_item':
    case 'set_event_item_musics':
      payloadEntityId = payload.item_id ?? payload.event_item_id ?? payload.id ?? receipt.result_entity_id;
      break;
    case 'remove_event_participant':
      payloadEntityId = payload.assignment_id;
      break;
    case 'reorder_event_items':
      payloadEntityId = payload.event_id ?? payload.id;
      break;
    case 'set_event_duration_policy':
      payloadEntityId = payload.event_id;
      if (payload.duration_policy !== 'warn' && payload.duration_policy !== 'block') {
        return null;
      }
      break;
    case 'publish_event_program':
      payloadEntityId = payload.event_id;
      if (
        payload.program_status !== 'published' ||
        typeof payload.program_version !== 'number' ||
        !Number.isInteger(payload.program_version) ||
        payload.program_version <= 0 ||
        (payload.duration_policy !== 'warn' && payload.duration_policy !== 'block') ||
        typeof payload.published_at !== 'string' ||
        Number.isNaN(Date.parse(payload.published_at))
      ) {
        return null;
      }
      break;
    case 'save_event_program_draft':
      payloadEntityId = payload.event_id;
      if (
        payload.program_status !== 'draft' ||
        typeof payload.program_version !== 'number' ||
        !Number.isInteger(payload.program_version) ||
        payload.program_version <= 0 ||
        (payload.published_at !== null &&
          (typeof payload.published_at !== 'string' || Number.isNaN(Date.parse(payload.published_at))))
      ) {
        return null;
      }
      break;
    case 'assign_event_participant':
      payloadEntityId = payload.assignment_id ?? payload.id;
      break;
    case 'replace_event_participant':
      payloadEntityId = payload.replacement_assignment_id ?? payload.assignment_id ?? payload.id;
      break;
    default:
      payloadEntityId = payload.id;
      break;
  }

  // Identificador principal é obrigatório no payload e deve coincidir estritamente com result_entity_id
  if (!payloadEntityId || String(payloadEntityId) !== String(receipt.result_entity_id)) {
    return null;
  }

  return receipt;
}

/**
 * Classifica se um erro retornado pelo servidor em operações litúrgicas é definitivo.
 * @param {object|Error|null} error
 * @returns {boolean}
 */
export function isDefinitiveLiturgicalError(error) {
  if (!error) return false;
  const extracted = extractRpcErrorInfo(error);
  const code = extracted.code;
  const status = extracted.status;

  // Códigos Postgres canônicos do sistema:
  // 42501 = Privilégio insuficiente / não autorizado
  // 22000 = Validação de regra de dados (ex: término antes de início, comprimento)
  // 22004 = Parâmetro obrigatório ausente
  // 23505 = Unicidade violada ou parâmetros divergentes para mesmo command_id
  // 23514 = Check constraint violada
  // P0002 = Entidade não encontrada ou inativa
  // P0019 = Conflito de versão ou estado
  // P0020 = Membro não possui aptidão homologada para a função / Alocação já substituída
  // P0022 = Membro lidera ministério ativo
  // P0023 = Membro lidera liturgia em evento ativo
  // P0024 = Membro escalado ou nominalmente responsável em evento ativo
  // P0025 = Evento com horário expirado sem encerramento formal ou conflito de agenda
  // 40001 = Conflito de serialização / concorrência otimista (B2)
  // 42501 = Privilégio insuficiente / não autorizado
  // 22000 = Validação de regra de dados (ex: término antes de início, comprimento)
  // 22004 = Parâmetro obrigatório ausente
  // 23505 = Unicidade violada ou parâmetros divergentes para mesmo command_id
  // 23514 = Check constraint violada
  // P0002 = Entidade não encontrada ou inativa
  // P0019 = Conflito de versão ou estado
  // P0020 = Membro não possui aptidão homologada para a função / Alocação já substituída
  // P0022 = Membro lidera ministério ativo
  // P0023 = Membro lidera liturgia em evento ativo
  // P0024 = Membro escalado ou nominalmente responsável em evento ativo
  // 23503 = Violação de chave estrangeira (ex: vínculo externo referenciando escala do conjunto)
  // P0025 = Evento com horário expirado sem encerramento formal ou conflito de agenda
  // P0026 = Função técnica usada em evento concluído/cancelado/em andamento ou com escala futura ativa (exclusão bloqueada; usar inativação)
  // P0027 = Função técnica vinculada a escalas futuras substituídas (exige confirmação explícita)
  if ([
    '40001', '42501', '22000', '22004', '22023', '23503', '23505', '23514',
    'P0002', 'P0004', 'P0015', 'P0016', 'P0018',
    'P0019', 'P0020', 'P0021', 'P0022', 'P0023', 'P0024', 'P0025',
    'P0026', 'P0027'
  ].includes(code)) {
    return true;
  }

  if (status >= 400 && status < 500 && status !== 408) {
    return true;
  }

  const msg = String(extracted.message || error.message || '').toLowerCase();
  if (
    msg.includes('não autenticado') ||
    msg.includes('não autorizado') ||
    msg.includes('apenas administradores') ||
    msg.includes('exclusiva de administradores') ||
    msg.includes('apenas o líder') ||
    msg.includes('apenas o líder da liturgia') ||
    msg.includes('membro inativo') ||
    msg.includes('aptidão ativa homologada') ||
    msg.includes('já se encontra encerrado') ||
    msg.includes('não é permitido') ||
    msg.includes('obrigatório') ||
    msg.includes('conflito') ||
    msg.includes('p0020') ||
    msg.includes('p0022') ||
    msg.includes('p0023') ||
    msg.includes('p0024') ||
    msg.includes('p0025') ||
    msg.includes('p0026') ||
    msg.includes('p0027')
  ) {
    return true;
  }

  return isDefinitiveMemberServerError(error);
}

/**
 * Salva comando litúrgico pendente de confirmação na sessão.
 */
export function savePendingLiturgicalCommand(storage, userId, command) {
  if (!storage || !userId || !command || !command.commandId || !command.churchId) return false;
  try {
    const raw = storage.getItem(PENDING_LITURGICAL_COMMAND_KEY);
    const store = raw ? JSON.parse(raw) : {};
    const userStore = store[userId] || {};

    userStore[command.churchId] = {
      ...command,
      savedAt: new Date().toISOString(),
    };
    store[userId] = userStore;
    storage.setItem(PENDING_LITURGICAL_COMMAND_KEY, JSON.stringify(store));
    return true;
  } catch {
    return false;
  }
}

/**
 * Recupera comando litúrgico pendente para um usuário e igreja específicos.
 */
export function loadPendingLiturgicalCommand(storage, userId, churchId) {
  if (!storage || !userId || !churchId) return null;
  try {
    const raw = storage.getItem(PENDING_LITURGICAL_COMMAND_KEY);
    if (!raw) return null;
    const store = JSON.parse(raw);
    return store[userId]?.[churchId] || null;
  } catch {
    return null;
  }
}

/**
 * Remove comando litúrgico pendente após confirmação definitiva.
 */
export function removePendingLiturgicalCommand(storage, userId, churchId) {
  if (!storage || !userId || !churchId) return false;
  try {
    const raw = storage.getItem(PENDING_LITURGICAL_COMMAND_KEY);
    if (!raw) return false;
    const store = JSON.parse(raw);
    if (store[userId] && store[userId][churchId]) {
      delete store[userId][churchId];
      storage.setItem(PENDING_LITURGICAL_COMMAND_KEY, JSON.stringify(store));
      return true;
    }
    return false;
  } catch {
    return false;
  }
}

/**
 * Função utilitária unificada de despacho RPC litúrgico com conferência estrita de recibo.
 */
async function dispatchLiturgicalRpc({ supabase, rpcName, action, churchId, commandId, params }) {
  try {
    const { data, error } = await supabase.rpc(rpcName, params);

    if (error) {
      const extracted = extractRpcErrorInfo(error);
      const code = extracted.code || null;
      const errMessage = extracted.message || error.message || '';
      const isConcurrency = code === '40001' || /concorr|serialization_failure/i.test(errMessage);
      return {
        status: isDefinitiveLiturgicalError(error) ? 'DEFINITIVE_ERROR' : 'UNCERTAIN',
        error,
        code,
        concurrencyConflict: isConcurrency,
        message: errMessage || `Erro ao executar ${action}.`,
      };
    }

    const receipt = validateLiturgicalReceipt(data, commandId, churchId, action);
    if (!receipt) {
      return {
        status: 'UNCERTAIN',
        message: 'Resposta recebida sem recibo canônico compatível para confirmação.',
      };
    }

    return {
      status: 'SUCCESS',
      receipt,
      data: receipt.result_payload || receipt,
    };
  } catch (err) {
    const extracted = extractRpcErrorInfo(err);
    const code = extracted.code || null;
    const errMessage = extracted.message || err?.message || '';
    const isConcurrency = code === '40001' || /concorr|serialization_failure/i.test(errMessage);
    return {
      status: isDefinitiveLiturgicalError(err) ? 'DEFINITIVE_ERROR' : 'UNCERTAIN',
      error: err,
      code,
      concurrencyConflict: isConcurrency,
      message: errMessage || `Falha de comunicação ao executar ${action}.`,
    };
  }
}

// -----------------------------------------------------------------------------
// MUTAÇÕES: EQUIPES / MINISTÉRIOS
// -----------------------------------------------------------------------------

/**
 * Cria uma nova equipe na igreja via RPC (Exclusivo Administrador).
 */
export async function createChurchTeam({ supabase, churchId, commandId, name, leaderMemberId = null }) {
  if (!supabase || !churchId || !commandId || !name) {
    return {
      status: 'DEFINITIVE_ERROR',
      message: 'Parâmetros obrigatórios ausentes para criação de equipe.',
    };
  }

  return dispatchLiturgicalRpc({
    supabase,
    rpcName: 'create_church_team',
    action: 'create_church_team',
    churchId,
    commandId,
    params: {
      p_church_id: churchId,
      p_command_id: commandId,
      p_name: name,
      p_leader_member_id: leaderMemberId || null,
    },
  });
}

/**
 * Transfere ou designa liderança de equipe via RPC (Exclusivo Administrador).
 */
export async function assignTeamLeader({
  supabase,
  churchId,
  commandId,
  teamId,
  newLeaderMemberId,
  expectedVersion = null,
}) {
  if (!supabase || !churchId || !commandId || !teamId || !newLeaderMemberId) {
    return {
      status: 'DEFINITIVE_ERROR',
      message: 'Parâmetros obrigatórios ausentes para transferência de liderança.',
    };
  }

  return dispatchLiturgicalRpc({
    supabase,
    rpcName: 'assign_team_leader',
    action: 'assign_team_leader',
    churchId,
    commandId,
    params: {
      p_church_id: churchId,
      p_command_id: commandId,
      p_team_id: teamId,
      p_new_leader_member_id: newLeaderMemberId,
      p_expected_version: expectedVersion !== null ? Number(expectedVersion) : null,
    },
  });
}

// Alias contratual
export const transferTeamLeadership = assignTeamLeader;

/**
 * Cria uma função técnica na equipe via RPC (Admin ou Líder da Equipe).
 */
export async function createTeamRole({ supabase, churchId, commandId, teamId, name, description = null }) {
  if (!supabase || !churchId || !commandId || !teamId || !name) {
    return {
      status: 'DEFINITIVE_ERROR',
      message: 'Parâmetros obrigatórios ausentes para criação de função técnica.',
    };
  }

  return dispatchLiturgicalRpc({
    supabase,
    rpcName: 'create_team_role',
    action: 'create_team_role',
    churchId,
    commandId,
    params: {
      p_church_id: churchId,
      p_command_id: commandId,
      p_team_id: teamId,
      p_name: name,
      p_description: description || null,
    },
  });
}

/**
 * Formata mensagem clara em português para erros das RPCs de exclusão e inativação
 * de função técnica (migração 033 — Issue #152).
 *
 * @param {object|Error|string|null} error
 * @param {{ action?: 'delete' | 'inactivate' }} [options]
 * @returns {string}
 */
export function formatTeamRoleActionErrorMessage(error, { action = 'delete' } = {}) {
  const extracted = extractRpcErrorInfo(error);
  const code = String(extracted.code || '');
  const rawMsg = typeof error === 'string' ? error : String(extracted.message || error?.message || '');
  const lower = rawMsg.toLowerCase();

  if (code === 'P0026') {
    if (lower.includes('escala futura ativa')) {
      return 'Esta função possui escala futura ativa e não pode ser excluída. Utilize a inativação.';
    }
    return 'Esta função foi usada em evento concluído, cancelado ou em andamento e não pode ser excluída. Utilize a inativação.';
  }

  if (code === 'P0027') {
    return 'Esta função está vinculada a escalas futuras substituídas. Confirme a remoção dessas escalas futuras para concluir a exclusão.';
  }

  if (code === '40001' || /concorr|serialization_failure/i.test(lower)) {
    return 'As escalas desta função mudaram durante a operação. Tente novamente.';
  }

  if (code === '42501') {
    return 'Operação exclusiva de administradores ativos desta igreja.';
  }

  if (code === '28000') {
    return 'Sessão não autenticada ou expirada. Faça login novamente.';
  }

  if (code === 'P0002') {
    return 'Função técnica não encontrada nesta igreja.';
  }

  if (code === '23503') {
    return 'Esta função está vinculada a escalas em uso e não pode ser excluída no momento. Tente novamente após revisão das escalas.';
  }

  if (code === '23505') {
    return 'Este comando já foi utilizado com outros parâmetros.';
  }

  if (code === 'PGRST202' || code === '42883' || lower.includes('could not find the function')) {
    return 'Serviço de gerenciamento de funções técnicas indisponível no servidor.';
  }

  if (rawMsg.trim() && !rawMsg.includes('TypeError') && !rawMsg.includes('ReferenceError') && rawMsg.length < 180) {
    return rawMsg;
  }

  return action === 'inactivate'
    ? 'Não foi possível inativar a função técnica. Tente novamente.'
    : 'Não foi possível excluir a função técnica. Tente novamente.';
}

/**
 * Exclui uma função técnica do cadastro da equipe via RPC da migração 033 (Exclusivo Administrador).
 * Trata diretamente o retorno jsonb da 033 ({ team_role_id, deleted, removed_assignment_ids, removed_qualification_ids }),
 * sem reutilizar validateLiturgicalReceipt da 015.
 */
export async function deleteTeamRole({
  supabase,
  churchId,
  commandId,
  teamRoleId,
  confirmFutureRemoval = false,
}) {
  if (!supabase || !churchId || !commandId || !teamRoleId) {
    return {
      status: 'DEFINITIVE_ERROR',
      code: '22023',
      message: 'Parâmetros obrigatórios ausentes para exclusão de função técnica.',
    };
  }

  const normalizedConfirm = Boolean(confirmFutureRemoval);

  try {
    const { data, error } = await supabase.rpc('delete_team_role', {
      p_church_id: churchId,
      p_command_id: commandId,
      p_team_role_id: teamRoleId,
      p_confirm_future_removal: normalizedConfirm,
    });

    if (error) {
      const extracted = extractRpcErrorInfo(error);
      const code = extracted.code || null;
      const errMessage = extracted.message || error.message || '';
      const isConcurrency = code === '40001' || /concorr|serialization_failure/i.test(errMessage);
      return {
        status: isDefinitiveLiturgicalError(error) ? 'DEFINITIVE_ERROR' : 'UNCERTAIN',
        error,
        code,
        concurrencyConflict: isConcurrency,
        requiresFutureConfirmation: code === 'P0027',
        blockedRequiresInactivation: code === 'P0026',
        message: formatTeamRoleActionErrorMessage(error, { action: 'delete' }),
      };
    }

    const payload = Array.isArray(data) ? data[0] : data;
    const isValidPayload =
      Boolean(payload) &&
      typeof payload === 'object' &&
      !Array.isArray(payload) &&
      String(payload.team_role_id) === String(teamRoleId) &&
      payload.deleted === true &&
      Array.isArray(payload.removed_assignment_ids) &&
      Array.isArray(payload.removed_qualification_ids);

    if (!isValidPayload) {
      return {
        status: 'UNCERTAIN',
        message: 'Resposta recebida sem confirmação compatível para exclusão da função técnica.',
      };
    }

    return {
      status: 'SUCCESS',
      data: payload,
    };
  } catch (err) {
    const extracted = extractRpcErrorInfo(err);
    const code = extracted.code || null;
    const errMessage = extracted.message || err?.message || '';
    const isConcurrency = code === '40001' || /concorr|serialization_failure/i.test(errMessage);
    return {
      status: isDefinitiveLiturgicalError(err) ? 'DEFINITIVE_ERROR' : 'UNCERTAIN',
      error: err,
      code,
      concurrencyConflict: isConcurrency,
      requiresFutureConfirmation: code === 'P0027',
      blockedRequiresInactivation: code === 'P0026',
      message: formatTeamRoleActionErrorMessage(err, { action: 'delete' }),
    };
  }
}

/**
 * Inativa uma função técnica do cadastro da equipe via RPC da migração 033 (Exclusivo Administrador).
 * Trata diretamente o retorno jsonb da 033 ({ team_role_id, status: 'inactive', already_inactive }),
 * sem reutilizar validateLiturgicalReceipt da 015.
 */
export async function inactivateTeamRole({
  supabase,
  churchId,
  commandId,
  teamRoleId,
}) {
  if (!supabase || !churchId || !commandId || !teamRoleId) {
    return {
      status: 'DEFINITIVE_ERROR',
      code: '22023',
      message: 'Parâmetros obrigatórios ausentes para inativação de função técnica.',
    };
  }

  try {
    const { data, error } = await supabase.rpc('inactivate_team_role', {
      p_church_id: churchId,
      p_command_id: commandId,
      p_team_role_id: teamRoleId,
    });

    if (error) {
      const extracted = extractRpcErrorInfo(error);
      const code = extracted.code || null;
      const errMessage = extracted.message || error.message || '';
      const isConcurrency = code === '40001' || /concorr|serialization_failure/i.test(errMessage);
      return {
        status: isDefinitiveLiturgicalError(error) ? 'DEFINITIVE_ERROR' : 'UNCERTAIN',
        error,
        code,
        concurrencyConflict: isConcurrency,
        message: formatTeamRoleActionErrorMessage(error, { action: 'inactivate' }),
      };
    }

    const payload = Array.isArray(data) ? data[0] : data;
    const isValidPayload =
      Boolean(payload) &&
      typeof payload === 'object' &&
      !Array.isArray(payload) &&
      String(payload.team_role_id) === String(teamRoleId) &&
      payload.status === 'inactive' &&
      typeof payload.already_inactive === 'boolean';

    if (!isValidPayload) {
      return {
        status: 'UNCERTAIN',
        message: 'Resposta recebida sem confirmação compatível para inativação da função técnica.',
      };
    }

    return {
      status: 'SUCCESS',
      data: payload,
    };
  } catch (err) {
    const extracted = extractRpcErrorInfo(err);
    const code = extracted.code || null;
    const errMessage = extracted.message || err?.message || '';
    const isConcurrency = code === '40001' || /concorr|serialization_failure/i.test(errMessage);
    return {
      status: isDefinitiveLiturgicalError(err) ? 'DEFINITIVE_ERROR' : 'UNCERTAIN',
      error: err,
      code,
      concurrencyConflict: isConcurrency,
      message: formatTeamRoleActionErrorMessage(err, { action: 'inactivate' }),
    };
  }
}

/**
 * Adiciona integrante à equipe via RPC (Admin ou Líder da Equipe).
 */
export async function addTeamMember({ supabase, churchId, commandId, teamId, memberId }) {
  if (!supabase || !churchId || !commandId || !teamId || !memberId) {
    return {
      status: 'DEFINITIVE_ERROR',
      message: 'Parâmetros obrigatórios ausentes para inclusão de integrante na equipe.',
    };
  }

  return dispatchLiturgicalRpc({
    supabase,
    rpcName: 'add_team_member',
    action: 'add_team_member',
    churchId,
    commandId,
    params: {
      p_church_id: churchId,
      p_command_id: commandId,
      p_team_id: teamId,
      p_member_id: memberId,
    },
  });
}

/**
 * Remove integrante da equipe via RPC (Admin ou Líder da Equipe).
 */
export async function removeTeamMember({ supabase, churchId, commandId, teamId, memberId }) {
  if (!supabase || !churchId || !commandId || !teamId || !memberId) {
    return {
      status: 'DEFINITIVE_ERROR',
      message: 'Parâmetros obrigatórios ausentes para remoção de integrante da equipe.',
    };
  }

  return dispatchLiturgicalRpc({
    supabase,
    rpcName: 'remove_team_member',
    action: 'remove_team_member',
    churchId,
    commandId,
    params: {
      p_church_id: churchId,
      p_command_id: commandId,
      p_team_id: teamId,
      p_member_id: memberId,
    },
  });
}

/**
 * Homologa aptidão/qualificação de membro para função técnica via RPC (Admin ou Líder da Equipe).
 */
export async function grantMemberQualification({ supabase, churchId, commandId, memberId, teamId, teamRoleId }) {
  if (!supabase || !churchId || !commandId || !memberId || !teamId || !teamRoleId) {
    return {
      status: 'DEFINITIVE_ERROR',
      message: 'Parâmetros obrigatórios ausentes para homologação de aptidão.',
    };
  }

  return dispatchLiturgicalRpc({
    supabase,
    rpcName: 'grant_member_qualification',
    action: 'grant_member_qualification',
    churchId,
    commandId,
    params: {
      p_church_id: churchId,
      p_command_id: commandId,
      p_member_id: memberId,
      p_team_id: teamId,
      p_team_role_id: teamRoleId,
    },
  });
}

/**
 * Revoga aptidão/qualificação de membro via RPC (Admin ou Líder da Equipe).
 */
export async function revokeMemberQualification({ supabase, churchId, commandId, memberId, teamId, teamRoleId }) {
  if (!supabase || !churchId || !commandId || !memberId || !teamId || !teamRoleId) {
    return {
      status: 'DEFINITIVE_ERROR',
      message: 'Parâmetros obrigatórios ausentes para revogação de aptidão.',
    };
  }

  return dispatchLiturgicalRpc({
    supabase,
    rpcName: 'revoke_member_qualification',
    action: 'revoke_member_qualification',
    churchId,
    commandId,
    params: {
      p_church_id: churchId,
      p_command_id: commandId,
      p_member_id: memberId,
      p_team_id: teamId,
      p_team_role_id: teamRoleId,
    },
  });
}

// -----------------------------------------------------------------------------
// MUTAÇÕES: CULTOS / EVENTOS / LITURGIA
// -----------------------------------------------------------------------------

/**
 * Cria um novo culto/evento na igreja via RPC.
 * Autorizado para Admin OU Líder de Ministério Ativo (se líder de ministério, liturgyLeaderMemberId deve ser null).
 */
export async function createChurchEvent({
  supabase,
  churchId,
  commandId,
  title,
  eventType = 'culto',
  plannedStartAt,
  plannedEndAt,
  liturgyLeaderMemberId = null,
}) {
  if (!supabase || !churchId || !commandId || !title || !plannedStartAt || !plannedEndAt) {
    return {
      status: 'DEFINITIVE_ERROR',
      message: 'Parâmetros obrigatórios ausentes para criação de evento.',
    };
  }

  return dispatchLiturgicalRpc({
    supabase,
    rpcName: 'create_church_event',
    action: 'create_church_event',
    churchId,
    commandId,
    params: {
      p_church_id: churchId,
      p_command_id: commandId,
      p_title: title,
      p_event_type: eventType,
      p_planned_start_at: plannedStartAt,
      p_planned_end_at: plannedEndAt,
      p_liturgy_leader_member_id: liturgyLeaderMemberId || null,
    },
  });
}

/**
 * Designa ou altera o Líder da Liturgia de um evento (Exclusivo Administrador).
 */
export async function assignEventLiturgyLeader({
  supabase,
  churchId,
  commandId,
  eventId,
  newLiturgyLeaderMemberId,
  expectedVersion = null,
}) {
  if (!supabase || !churchId || !commandId || !eventId || !newLiturgyLeaderMemberId) {
    return {
      status: 'DEFINITIVE_ERROR',
      message: 'Parâmetros obrigatórios ausentes para designação de liturgia.',
    };
  }

  return dispatchLiturgicalRpc({
    supabase,
    rpcName: 'assign_event_liturgy_leader',
    action: 'assign_event_liturgy_leader',
    churchId,
    commandId,
    params: {
      p_church_id: churchId,
      p_command_id: commandId,
      p_event_id: eventId,
      p_new_liturgy_leader_member_id: newLiturgyLeaderMemberId,
      p_expected_version: expectedVersion !== null ? Number(expectedVersion) : null,
    },
  });
}

/**
 * Inicia execução do culto/evento via RPC (Exclusivo Líder da Liturgia).
 */
export async function startEventService({
  supabase,
  churchId,
  commandId,
  eventId,
  expectedVersion = null,
}) {
  if (!supabase || !churchId || !commandId || !eventId) {
    return {
      status: 'DEFINITIVE_ERROR',
      message: 'Parâmetros obrigatórios ausentes para início do culto.',
    };
  }

  return dispatchLiturgicalRpc({
    supabase,
    rpcName: 'start_event_service',
    action: 'start_event_service',
    churchId,
    commandId,
    params: {
      p_church_id: churchId,
      p_command_id: commandId,
      p_event_id: eventId,
      p_expected_version: expectedVersion !== null ? Number(expectedVersion) : null,
    },
  });
}

/**
 * Encerra o culto/evento via RPC (Exclusivo Líder da Liturgia).
 */
export async function finishEventService({
  supabase,
  churchId,
  commandId,
  eventId,
  expectedVersion = null,
}) {
  if (!supabase || !churchId || !commandId || !eventId) {
    return {
      status: 'DEFINITIVE_ERROR',
      message: 'Parâmetros obrigatórios ausentes para encerramento de evento.',
    };
  }

  return dispatchLiturgicalRpc({
    supabase,
    rpcName: 'finish_event_service',
    action: 'finish_event_service',
    churchId,
    commandId,
    params: {
      p_church_id: churchId,
      p_command_id: commandId,
      p_event_id: eventId,
      p_expected_version: expectedVersion !== null ? Number(expectedVersion) : null,
    },
  });
}

/**
 * Cancela culto/evento via RPC com motivo obrigatório (Admin ou Líder da Liturgia).
 */
export async function cancelChurchEvent({
  supabase,
  churchId,
  commandId,
  eventId,
  cancelReason,
  expectedVersion = null,
}) {
  if (!supabase || !churchId || !commandId || !eventId || !cancelReason) {
    return {
      status: 'DEFINITIVE_ERROR',
      message: 'Parâmetros obrigatórios ausentes para cancelamento de evento.',
    };
  }

  return dispatchLiturgicalRpc({
    supabase,
    rpcName: 'cancel_church_event',
    action: 'cancel_church_event',
    churchId,
    commandId,
    params: {
      p_church_id: churchId,
      p_command_id: commandId,
      p_event_id: eventId,
      p_cancel_reason: cancelReason,
      p_expected_version: expectedVersion !== null ? Number(expectedVersion) : null,
    },
  });
}

/**
 * Cria item de cronograma de culto ou apoio paralelo (Líder da Liturgia, Equipe designada ou Admin).
 */
export async function createEventItem({
  supabase,
  churchId,
  commandId,
  eventId,
  title,
  itemNature = 'liturgical',
  sequenceOrder = 1,
  plannedDurationSeconds,
  designatedTeamId = null,
  nominalLeaderMemberId = null,
  prepRequiredMinutes = 0,
}) {
  if (!supabase || !churchId || !commandId || !eventId || !title) {
    return {
      status: 'DEFINITIVE_ERROR',
      message: 'Parâmetros obrigatórios ausentes para criação de item do evento.',
    };
  }

  const nature = itemNature === 'parallel_support' ? 'parallel_support' : 'liturgical';
  const duration = Number(plannedDurationSeconds);

  if (!Number.isFinite(duration) || duration <= 0) {
    return {
      status: 'DEFINITIVE_ERROR',
      message: nature === 'parallel_support'
        ? 'Duração planejada de apoio paralelo deve ser um número inteiro e estritamente maior que zero.'
        : 'Duração planejada da etapa litúrgica é obrigatória e deve ser maior que zero.',
    };
  }

  const prepNum = Number(prepRequiredMinutes);
  if (nature === 'parallel_support' && (!Number.isInteger(prepNum) || prepNum < 0 || prepNum > 180)) {
    return {
      status: 'DEFINITIVE_ERROR',
      message: 'Tempo de preparação antecedente do apoio paralelo deve ser um número inteiro entre 0 e 180 minutos.',
    };
  }

  const finalDuration = Math.round(duration);
  const prep = nature === 'liturgical' ? 0 : prepNum;

  return dispatchLiturgicalRpc({
    supabase,
    rpcName: 'create_event_item',
    action: 'create_event_item',
    churchId,
    commandId,
    params: {
      p_church_id: churchId,
      p_command_id: commandId,
      p_event_id: eventId,
      p_title: title,
      p_item_nature: nature,
      p_sequence_order: Number(sequenceOrder) || 1,
      p_planned_duration_seconds: finalDuration,
      p_designated_team_id: designatedTeamId || null,
      p_nominal_leader_member_id: nominalLeaderMemberId || null,
      p_prep_required_minutes: prep,
    },
  });
}

/**
 * Atualiza item de cronograma de culto ou apoio paralelo (Líder da Liturgia ou Admin).
 */
export async function updateEventItem({
  supabase,
  churchId,
  commandId,
  eventId,
  itemId,
  title,
  itemNature = 'liturgical',
  plannedDurationSeconds,
  prepRequiredMinutes = 0,
  designatedTeamId = null,
  nominalLeaderMemberId = null,
  expectedUpdatedAt,
}) {
  if (!supabase || !churchId || !commandId || !eventId || !itemId || !title || !expectedUpdatedAt) {
    return {
      status: 'DEFINITIVE_ERROR',
      message: 'Parâmetros obrigatórios ausentes para atualização de item do evento.',
    };
  }

  const nature = itemNature === 'parallel_support' ? 'parallel_support' : 'liturgical';
  const duration = Number(plannedDurationSeconds);

  if (!Number.isFinite(duration) || duration <= 0) {
    return {
      status: 'DEFINITIVE_ERROR',
      message: nature === 'parallel_support'
        ? 'Duração planejada de apoio paralelo deve ser um número inteiro e estritamente maior que zero.'
        : 'Duração planejada da etapa litúrgica é obrigatória e deve ser maior que zero.',
    };
  }

  const prepNum = Number(prepRequiredMinutes);
  if (nature === 'parallel_support' && (!Number.isInteger(prepNum) || prepNum < 0 || prepNum > 180)) {
    return {
      status: 'DEFINITIVE_ERROR',
      message: 'Tempo de preparação antecedente do apoio paralelo deve ser um número inteiro entre 0 e 180 minutos.',
    };
  }

  const finalDuration = Math.round(duration);
  const prep = nature === 'liturgical' ? 0 : prepNum;

  return dispatchLiturgicalRpc({
    supabase,
    rpcName: 'update_event_item',
    action: 'update_event_item',
    churchId,
    commandId,
    params: {
      p_church_id: churchId,
      p_command_id: commandId,
      p_event_id: eventId,
      p_item_id: itemId,
      p_title: title,
      p_planned_duration_seconds: finalDuration,
      p_prep_required_minutes: prep,
      p_designated_team_id: designatedTeamId || null,
      p_nominal_leader_member_id: nominalLeaderMemberId || null,
      p_expected_updated_at: expectedUpdatedAt,
    },
  });
}

/**
 * Grava a lista completa e ordenada de músicas de uma etapa litúrgica (Issue #218, SQL 036).
 */
export async function setEventItemMusics({
  supabase,
  churchId,
  commandId,
  eventId,
  itemId,
  musics,
  expectedUpdatedAt,
}) {
  if (!supabase || !churchId || !commandId || !eventId || !itemId || !Array.isArray(musics) || !expectedUpdatedAt) {
    return {
      status: 'DEFINITIVE_ERROR',
      message: 'Parâmetros obrigatórios ausentes para gravar as músicas da etapa.',
    };
  }

  return dispatchLiturgicalRpc({
    supabase,
    rpcName: 'set_event_item_musics',
    action: 'set_event_item_musics',
    churchId,
    commandId,
    params: {
      p_church_id: churchId,
      p_command_id: commandId,
      p_event_id: eventId,
      p_item_id: itemId,
      p_musics: musics,
      p_expected_updated_at: expectedUpdatedAt,
    },
  });
}

/**
 * Remove fisicamente item de cronograma de culto no planejamento (Líder da Liturgia ou Admin).
 */
export async function removeEventItem({
  supabase,
  churchId,
  commandId,
  eventId,
  itemId,
  expectedUpdatedAt,
}) {
  if (!supabase || !churchId || !commandId || !eventId || !itemId || !expectedUpdatedAt) {
    return {
      status: 'DEFINITIVE_ERROR',
      message: 'Parâmetros obrigatórios ausentes para remoção de item do evento.',
    };
  }

  return dispatchLiturgicalRpc({
    supabase,
    rpcName: 'remove_event_item',
    action: 'remove_event_item',
    churchId,
    commandId,
    params: {
      p_church_id: churchId,
      p_command_id: commandId,
      p_event_id: eventId,
      p_item_id: itemId,
      p_expected_updated_at: expectedUpdatedAt,
    },
  });
}

/**
 * Reordena itens de uma mesma natureza no planejamento (Líder da Liturgia ou Admin).
 */
export async function reorderEventItems({
  supabase,
  churchId,
  commandId,
  eventId,
  itemIds = [],
  itemNature = 'liturgical',
}) {
  if (!supabase || !churchId || !commandId || !eventId || !Array.isArray(itemIds) || itemIds.length === 0) {
    return {
      status: 'DEFINITIVE_ERROR',
      message: 'Parâmetros obrigatórios ausentes para reordenação de itens do evento.',
    };
  }

  const nature = itemNature === 'parallel_support' ? 'parallel_support' : 'liturgical';

  return dispatchLiturgicalRpc({
    supabase,
    rpcName: 'reorder_event_items',
    action: 'reorder_event_items',
    churchId,
    commandId,
    params: {
      p_church_id: churchId,
      p_command_id: commandId,
      p_event_id: eventId,
      p_ordered_item_ids: itemIds,
    },
  });
}

// -----------------------------------------------------------------------------
// MUTAÇÕES: ESCALA (ALOCAÇÃO E SUBSTITUIÇÃO)
// -----------------------------------------------------------------------------

/**
 * Aloca participante em evento via RPC (Líder da Equipe ou Liturgia/Admin).
 */
export async function assignEventParticipant({
  supabase,
  churchId,
  commandId,
  eventId,
  teamId,
  memberId,
  itemId = null,
  teamRoleId = null,
  notes = null,
}) {
  if (!supabase || !churchId || !commandId || !eventId || !teamId || !memberId) {
    return {
      status: 'DEFINITIVE_ERROR',
      message: 'Parâmetros obrigatórios ausentes para alocação de voluntário.',
    };
  }

  return dispatchLiturgicalRpc({
    supabase,
    rpcName: 'assign_event_participant',
    action: 'assign_event_participant',
    churchId,
    commandId,
    params: {
      p_church_id: churchId,
      p_command_id: commandId,
      p_event_id: eventId,
      p_team_id: teamId,
      p_member_id: memberId,
      p_item_id: itemId || null,
      p_team_role_id: teamRoleId || null,
      p_notes: notes || null,
    },
  });
}

/**
 * Substitui voluntário escalado via RPC (Líder da equipe antes do início / Liturgia em execução).
 */
export async function replaceEventParticipant({
  supabase,
  churchId,
  commandId,
  assignmentId,
  replacementMemberId,
  reason = null,
  notes = null,
}) {
  if (!supabase || !churchId || !commandId || !assignmentId || !replacementMemberId) {
    return {
      status: 'DEFINITIVE_ERROR',
      message: 'Parâmetros obrigatórios ausentes para substituição de voluntário.',
    };
  }

  return dispatchLiturgicalRpc({
    supabase,
    rpcName: 'replace_event_participant',
    action: 'replace_event_participant',
    churchId,
    commandId,
    params: {
      p_church_id: churchId,
      p_command_id: commandId,
      p_assignment_id: assignmentId,
      p_replacement_member_id: replacementMemberId,
      p_reason: reason || null,
      p_notes: notes || null,
    },
  });
}

/**
 * Retira uma pessoa da escala antes do início do culto (líder da equipe ou administração, SQL 038).
 */
export async function removeEventParticipant({ supabase, churchId, commandId, assignmentId }) {
  if (!supabase || !churchId || !commandId || !assignmentId) {
    return { status: 'DEFINITIVE_ERROR', message: 'Parâmetros obrigatórios ausentes para retirar a pessoa da escala.' };
  }

  return dispatchLiturgicalRpc({
    supabase,
    rpcName: 'remove_event_participant',
    action: 'remove_event_participant',
    churchId,
    commandId,
    params: { p_church_id: churchId, p_command_id: commandId, p_assignment_id: assignmentId },
  });
}

// -----------------------------------------------------------------------------
// CONSULTAS: LISTAGENS REAIS
// -----------------------------------------------------------------------------

/**
 * Consulta a lista real de equipes cadastradas no servidor para o tenant ativo.
 */
export async function fetchChurchTeams({ supabase, churchId }) {
  if (!supabase || !churchId) return [];
  const { data, error } = await supabase.rpc('list_church_teams', {
    p_church_id: churchId,
  });
  if (error) throw error;
  const row = Array.isArray(data) ? data[0] : data;
  return row?.teams || [];
}

/**
 * Consulta funções técnicas cadastradas para uma equipe.
 */
export async function fetchChurchTeamRoles({ supabase, churchId, teamId }) {
  if (!supabase || !churchId || !teamId) return [];
  const { data, error } = await supabase.rpc('list_church_team_roles', {
    p_church_id: churchId,
    p_team_id: teamId,
  });
  if (error) throw error;
  const row = Array.isArray(data) ? data[0] : data;
  return row?.roles || [];
}

/**
 * Consulta integrantes vinculados a uma equipe.
 */
export async function fetchTeamMembers({ supabase, churchId, teamId }) {
  if (!supabase || !churchId || !teamId) return [];
  const { data, error } = await supabase.rpc('list_team_members', {
    p_church_id: churchId,
    p_team_id: teamId,
  });
  if (error) throw error;
  const row = Array.isArray(data) ? data[0] : data;
  return row?.members || [];
}

/**
 * Consulta aptidões homologadas para um membro.
 */
export async function fetchMemberQualifications({ supabase, churchId, memberId }) {
  if (!supabase || !churchId || !memberId) return [];
  const { data, error } = await supabase.rpc('list_member_qualifications', {
    p_church_id: churchId,
    p_member_id: memberId,
  });
  if (error) throw error;
  const row = Array.isArray(data) ? data[0] : data;
  return row?.qualifications || [];
}

/**
 * Consulta a lista real de eventos cadastrados no servidor para o tenant ativo.
 */
export async function fetchChurchEvents({ supabase, churchId, statusFilter = 'all', limit = 20, offset = 0 }) {
  if (!supabase || !churchId) return { events: [], totalCount: 0 };
  const { data, error } = await supabase.rpc('list_church_events', {
    p_church_id: churchId,
    p_status_filter: statusFilter,
    p_limit: limit,
    p_offset: offset,
  });
  if (error) throw error;
  const row = Array.isArray(data) ? data[0] : data;
  return {
    events: row?.events || [],
    totalCount: Number(row?.total_count || 0),
  };
}

/**
 * Consulta as alocações/escalas de um evento.
 */
export async function fetchEventAssignments({ supabase, churchId, eventId }) {
  if (!supabase || !churchId || !eventId) return [];
  const { data, error } = await supabase.rpc('list_event_assignments', {
    p_church_id: churchId,
    p_event_id: eventId,
  });
  if (error) throw error;
  const row = Array.isArray(data) ? data[0] : data;
  return row?.assignments || [];
}

/**
 * Funções e integrantes de uma equipe para escalar em uma etapa ou apoio, com aptidões e conflitos (SQL 038).
 */
export async function fetchEventItemCandidates({ supabase, churchId, eventId, itemId, teamId }) {
  const { data, error } = await supabase.rpc('list_event_item_candidates', {
    p_church_id: churchId,
    p_event_id: eventId,
    p_item_id: itemId,
    p_team_id: teamId,
  });
  if (error) throw error;
  const row = Array.isArray(data) ? data[0] : data;
  if (!Array.isArray(row?.roles) || !Array.isArray(row?.candidates)) {
    throw new Error('Resposta inesperada do servidor ao consultar a equipe.');
  }
  return { roles: row.roles, candidates: row.candidates };
}

/**
 * Formata mensagens de erro na consulta de equipes de forma contextualizada.
 * Distingue:
 * - Indisponibilidade de backend / contrato ausente (PGRST202 / Could not find function)
 * - Permissão recusada (42501 / permission denied)
 * - Falha de conexão / transporte (network / failed to fetch)
 * - Erro genérico
 *
 * @param {object|string} error
 * @param {object} [options]
 * @returns {string}
 */
export function formatTeamsListErrorMessage(error, { isRefresh = false } = {}) {
  const rawMsg = typeof error === 'string' ? error : String(error?.message || '');
  const lower = rawMsg.toLowerCase();
  const code = String(error?.code || '');

  const isNetworkFailure =
    lower.includes('failed to fetch') ||
    lower.includes('network') ||
    lower.includes('networkerror') ||
    lower.includes('load failed') ||
    lower.includes('abort') ||
    lower.includes('conexão') ||
    lower.includes('offline');

  if (isNetworkFailure) {
    if (isRefresh) {
      return 'Não foi possível atualizar os ministérios e equipes por falha de conexão. Os dados exibidos podem estar desatualizados.';
    }
    return 'Não foi possível carregar os ministérios e equipes por falha de conexão. Verifique sua rede e tente novamente.';
  }

  if (
    code === 'PGRST202' ||
    lower.includes('could not find the function') ||
    lower.includes('schema cache') ||
    lower.includes('does not exist')
  ) {
    return 'Serviço de equipes indisponível no servidor. O contrato necessário ainda não está disponível no backend conectado.';
  }

  if (
    code === '42501' ||
    lower.includes('privilégio') ||
    lower.includes('não autorizado') ||
    lower.includes('permission denied')
  ) {
    return 'Permissão insuficiente para consultar os ministérios e equipes desta igreja.';
  }

  if (rawMsg.trim() && !rawMsg.includes('TypeError') && !rawMsg.includes('ReferenceError') && rawMsg.length < 150) {
    return rawMsg;
  }

  if (isRefresh) {
    return 'Não foi possível atualizar os ministérios e equipes. Tente novamente.';
  }
  return 'Não foi possível carregar os ministérios e equipes. Tente novamente.';
}
