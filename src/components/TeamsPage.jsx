import React, { useState, useEffect, useCallback, useRef } from 'react';
import { useAuth } from '../context/AuthContext';
import { supabase } from '../lib/supabaseClient';
import {
  Users,
  UserPlus,
  ArrowLeft,
  AlertCircle,
  CheckCircle2,
  RefreshCw,
  Shield,
  Plus,
  Trash2,
  Award,
  Layers,
  ChevronDown,
  ChevronUp,
} from 'lucide-react';
import {
  fetchChurchTeams,
  fetchChurchTeamRoles,
  fetchTeamMembers,
  fetchMemberQualifications,
  createChurchTeam,
  transferTeamLeadership,
  createTeamRole,
  deleteTeamRole,
  inactivateTeamRole,
  addTeamMember,
  removeTeamMember,
  grantMemberQualification,
  revokeMemberQualification,
  savePendingLiturgicalCommand,
  loadPendingLiturgicalCommand,
  removePendingLiturgicalCommand,
  formatTeamsListErrorMessage,
} from '../utils/liturgicalCommandService';

export default function TeamsPage({ onBack, onTeamOpPendingChange }) {
  const { session, churchAccess, authState, getLiveChurchAccess } = useAuth();

  const liveChurchAccess = typeof getLiveChurchAccess === 'function' ? getLiveChurchAccess() : churchAccess;
  const churchId = liveChurchAccess?.church_id ?? churchAccess?.church_id;
  const churchName = liveChurchAccess?.church_name || churchAccess?.church_name || 'Igreja';
  const isAdmin = liveChurchAccess?.is_admin ?? churchAccess?.is_admin ?? false;
  const currentUserId = session?.user?.id;

  // Estados principais da listagem de equipes
  const [teams, setTeams] = useState([]);
  const [loading, setLoading] = useState(true);
  const [hasLoadedSuccessfully, setHasLoadedSuccessfully] = useState(false);
  const [errorMsg, setErrorMsg] = useState(null);
  const [successMsg, setSuccessMsg] = useState(null);

  // Modal de Criação de Equipe
  const [isCreateModalOpen, setIsCreateModalOpen] = useState(false);
  const [newTeamName, setNewTeamName] = useState('');
  const [newTeamLeaderId, setNewTeamLeaderId] = useState('');
  const [isSubmitting, setIsSubmitting] = useState(false);

  // Equipe Selecionada para Detalhes (Roles e Integrantes)
  const [selectedTeamId, setSelectedTeamId] = useState(null);
  const [teamRoles, setTeamRoles] = useState([]);
  const [teamMembers, setTeamMembers] = useState([]);
  const [loadingDetails, setLoadingDetails] = useState(false);

  // Seleção de Funções Técnicas e Mapeamento de Aptidões dos Integrantes
  const [selectedRoleIds, setSelectedRoleIds] = useState([]);
  const [memberQualsMap, setMemberQualsMap] = useState({});

  // Formulário para Nova Função Técnica
  const [newRoleName, setNewRoleName] = useState('');
  const [newRoleDesc, setNewRoleDesc] = useState('');

  // Modal de Exclusão / Inativação de Função Técnica (Issue #152 — Exclusivo Admin)
  const [roleActionModal, setRoleActionModal] = useState(null);
  const [rolesRefreshWarning, setRolesRefreshWarning] = useState(null);
  const [refreshingRolesOnly, setRefreshingRolesOnly] = useState(false);

  // Trava global de operação pendente por equipe (impede troca de equipe/igreja enquanto escrita + recarga correm)
  const [teamOpPending, setTeamOpPending] = useState(false);

  // Formulário para Adicionar Integrante
  const [availableMembers, setAvailableMembers] = useState([]);
  const [selectedMemberToAdd, setSelectedMemberToAdd] = useState('');

  // Formulário para Transferir Liderança
  const [isTransferModalOpen, setIsTransferModalOpen] = useState(false);
  const [newLeaderId, setNewLeaderId] = useState('');

  // Gestão de Aptidões / Qualificações do Integrante (B2-02)
  const [selectedMemberForQuals, setSelectedMemberForQuals] = useState(null);
  const [memberQuals, setMemberQuals] = useState([]);
  const [loadingQuals, setLoadingQuals] = useState(false);

  // Comando pendente na sessão para recuperação após F5 (B2-05)
  const [pendingCmd, setPendingCmd] = useState(null);

  const isMountedRef = useRef(true);
  const selectedTeamIdRef = useRef(null);
  const activeChurchIdRef = useRef(churchId);
  const activeUserIdRef = useRef(currentUserId);
  const loadTeamsRequestRef = useRef(0);
  const pageReadSeqRef = useRef(0);
  const teamOpSeqRef = useRef(0);
  const availableMembersReqSeqRef = useRef(0);
  const activeQualsMemberIdRef = useRef(null);
  const qualsModalSeqRef = useRef(0);
  const rolesRefreshTokenRef = useRef(0);

  const handleSelectTeam = (nextTeamId) => {
    if (teamOpPending) return;
    selectedTeamIdRef.current = nextTeamId;
    setSelectedTeamId(nextTeamId);
  };

  const handleCancelTeamOpPending = () => {
    teamOpSeqRef.current += 1;
    pageReadSeqRef.current += 1;
    loadTeamsRequestRef.current += 1;
    qualsModalSeqRef.current += 1;
    rolesRefreshTokenRef.current += 1;
    activeQualsMemberIdRef.current = null;
    setTeamOpPending(false);
    setIsSubmitting(false);
    setRefreshingRolesOnly(false);
    setLoadingDetails(false);
    setLoadingQuals(false);
    setLoading(false);
    setRoleActionModal(null);
    setIsTransferModalOpen(false);
    setSelectedMemberForQuals(null);
    setMemberQuals([]);
    setErrorMsg('Espera cancelada. Se a operação estava em andamento, atualize a lista para conferir o estado atual.');
  };

  useEffect(() => {
    if (typeof onTeamOpPendingChange === 'function') {
      onTeamOpPendingChange(teamOpPending);
    }
    return () => {
      if (typeof onTeamOpPendingChange === 'function') {
        onTeamOpPendingChange(false);
      }
    };
  }, [teamOpPending, onTeamOpPendingChange]);

  useEffect(() => {
    isMountedRef.current = true;
    return () => { isMountedRef.current = false; };
  }, []);

  // Limpa estados imediatamente ao alternar igreja ou conta para evitar contaminação
  useEffect(() => {
    activeChurchIdRef.current = churchId;
    activeUserIdRef.current = currentUserId;
    selectedTeamIdRef.current = null;
    loadTeamsRequestRef.current += 1;
    pageReadSeqRef.current += 1;
    teamOpSeqRef.current += 1;
    availableMembersReqSeqRef.current += 1;
    qualsModalSeqRef.current += 1;
    rolesRefreshTokenRef.current += 1;
    activeQualsMemberIdRef.current = null;
    setTeams([]);
    setSelectedTeamId(null);
    setTeamRoles([]);
    setTeamMembers([]);
    setAvailableMembers([]);
    setSelectedRoleIds([]);
    setMemberQualsMap({});
    setSelectedMemberForQuals(null);
    setMemberQuals([]);
    setLoadingDetails(false);
    setLoadingQuals(false);
    setRoleActionModal(null);
    setRolesRefreshWarning(null);
    setRefreshingRolesOnly(false);
    setTeamOpPending(false);
    setIsSubmitting(false);
    setErrorMsg(null);
    setSuccessMsg(null);
    setHasLoadedSuccessfully(false);
    if (!churchId) {
      setLoading(false);
    }
  }, [churchId, currentUserId]);

  // 1. Carrega comando pendente se houver
  useEffect(() => {
    if (typeof window !== 'undefined' && window.sessionStorage && currentUserId && churchId) {
      const saved = loadPendingLiturgicalCommand(window.sessionStorage, currentUserId, churchId);
      setPendingCmd(saved);
    }
  }, [currentUserId, churchId]);

  // 2. Carrega a lista real de equipes do servidor (com controle de versão loadTeamsRequestRef)
  const loadTeams = useCallback(async (options = {}) => {
    if (!supabase || !churchId) {
      setLoading(false);
      return;
    }
    const reqId = ++loadTeamsRequestRef.current;
    const reqChurchId = churchId;
    const reqUserId = currentUserId;
    const expectedOpSeq = options?.opSeq ?? null;
    const isStillCurrentTeamsLoad = () => (
      isMountedRef.current &&
      loadTeamsRequestRef.current === reqId &&
      activeChurchIdRef.current === reqChurchId &&
      activeUserIdRef.current === reqUserId &&
      (expectedOpSeq === null || teamOpSeqRef.current === expectedOpSeq)
    );
    setLoading(true);
    setErrorMsg(null);
    try {
      const list = await fetchChurchTeams({ supabase, churchId: reqChurchId });
      if (isStillCurrentTeamsLoad()) {
        setTeams(Array.isArray(list) ? list : []);
        setHasLoadedSuccessfully(true);
      }
    } catch (err) {
      if (isStillCurrentTeamsLoad()) {
        const classified = formatTeamsListErrorMessage(err, { isRefresh: teams.length > 0 });
        setErrorMsg(classified);
      }
    } finally {
      if (isStillCurrentTeamsLoad()) {
        setLoading(false);
      }
    }
  }, [churchId, currentUserId, teams.length]);

  useEffect(() => {
    loadTeams();
  }, [loadTeams]);

  // 3. Carrega detalhes da equipe selecionada (contador global pageReadSeqRef + equipe/igreja/conta + opSeq)
  const loadTeamDetails = useCallback(async (teamId, options = {}) => {
    if (!supabase || !churchId || !teamId) return;
    const readSeq = ++pageReadSeqRef.current;
    const reqChurchId = churchId;
    const reqUserId = currentUserId;
    const expectedOpSeq = options?.opSeq ?? null;
    const isStillCurrentRead = () => (
      isMountedRef.current &&
      pageReadSeqRef.current === readSeq &&
      selectedTeamIdRef.current === teamId &&
      activeChurchIdRef.current === reqChurchId &&
      activeUserIdRef.current === reqUserId &&
      (expectedOpSeq === null || teamOpSeqRef.current === expectedOpSeq)
    );
    setLoadingDetails(true);
    try {
      const [roles, members] = await Promise.all([
        fetchChurchTeamRoles({ supabase, churchId: reqChurchId, teamId }),
        fetchTeamMembers({ supabase, churchId: reqChurchId, teamId }),
      ]);
      if (isStillCurrentRead()) {
        setTeamRoles(roles);
        setRolesRefreshWarning(null);
        setTeamMembers(members);

        // Carrega qualificações homologadas dos membros da equipe
        try {
          const qualsEntries = await Promise.all(
            (members || []).map(async (m) => {
              const mId = m.member_id || m.id;
              try {
                const quals = await fetchMemberQualifications({ supabase, churchId: reqChurchId, memberId: mId });
                const teamQuals = Array.isArray(quals)
                  ? quals.filter((q) => (q.team_id === teamId || !q.team_id) && q.status === 'active')
                  : [];
                return [mId, teamQuals];
              } catch {
                return [mId, []];
              }
            })
          );
          if (isStillCurrentRead()) {
            setMemberQualsMap(Object.fromEntries(qualsEntries));
          }
        } catch {
          // enriquecimento de qualificações não interrompe exibição
        }
      }
    } catch (err) {
      if (isStillCurrentRead()) {
        setErrorMsg(err.message || 'Falha ao carregar dados da equipe.');
      }
    } finally {
      if (isStillCurrentRead()) {
        setLoadingDetails(false);
      }
    }
  }, [churchId, currentUserId]);

  useEffect(() => {
    selectedTeamIdRef.current = selectedTeamId;
    pageReadSeqRef.current += 1;
    availableMembersReqSeqRef.current += 1;
    qualsModalSeqRef.current += 1;
    rolesRefreshTokenRef.current += 1;
    activeQualsMemberIdRef.current = null;
    setSelectedRoleIds([]);
    setTeamRoles([]);
    setTeamMembers([]);
    setMemberQualsMap({});
    setSelectedMemberForQuals(null);
    setMemberQuals([]);
    setLoadingQuals(false);
    setRoleActionModal(null);
    setRolesRefreshWarning(null);
    setRefreshingRolesOnly(false);
    if (selectedTeamId) {
      loadTeamDetails(selectedTeamId);
    } else {
      setLoadingDetails(false);
    }
  }, [selectedTeamId, loadTeamDetails]);

  const selectedTeam = teams.find((t) => (t.id ?? t.team_id) === selectedTeamId);

  // Gestão de funções e integrantes: admin da igreja ou líder ativo da equipe selecionada.
  // A autorização real é feita no servidor (RPC); aqui só evitamos mostrar ações negadas ou chamar RPCs restritas.
  const currentMemberId = liveChurchAccess?.member_id ?? churchAccess?.member_id;
  const isCurrentTeamLeader = Boolean(
    selectedTeam &&
    currentMemberId &&
    selectedTeam.leader_member_id === currentMemberId &&
    (!selectedTeam.status || selectedTeam.status === 'active')
  );
  const canManageSelectedTeam = isAdmin || isCurrentTeamLeader;

  // Alterna seleção manual de função técnica (somente para quem pode gerenciar a equipe)
  const toggleRoleSelection = (roleId) => {
    if (!canManageSelectedTeam) return;
    setSelectedRoleIds((prev) => {
      if (prev.includes(roleId)) {
        return prev.filter((id) => id !== roleId);
      }
      return [...prev, roleId];
    });
  };

  // 4. Carrega membros ativos da igreja para seleção em modais (somente para admin ou líder ativo da equipe)
  const loadAvailableMembers = useCallback(async () => {
    if (!supabase || !churchId) return;
    if (!isAdmin && !isCurrentTeamLeader) {
      setAvailableMembers([]);
      return;
    }
    const reqSeq = ++availableMembersReqSeqRef.current;
    const reqChurchId = churchId;
    const reqUserId = currentUserId;
    const isStillCurrentAvailableRead = () => (
      isMountedRef.current &&
      availableMembersReqSeqRef.current === reqSeq &&
      activeChurchIdRef.current === reqChurchId &&
      activeUserIdRef.current === reqUserId
    );
    try {
      let items = [];
      if (isAdmin) {
        const { data, error } = await supabase.rpc('list_church_members_admin', {
          p_church_id: reqChurchId,
          p_status_filter: 'active',
          p_limit: 100,
          p_offset: 0,
        });
        if (!isStillCurrentAvailableRead()) return;
        if (!error && Array.isArray(data) && data[0]?.items) {
          items = data[0].items;
        }
      }
      if (items.length === 0 && (isAdmin || isCurrentTeamLeader)) {
        if (!isStillCurrentAvailableRead()) return;
        const { data: teamData, error: teamErr } = await supabase.rpc('list_church_members_for_team', {
          p_church_id: reqChurchId,
        });
        if (!isStillCurrentAvailableRead()) return;
        if (!teamErr && Array.isArray(teamData)) {
          items = teamData[0]?.members || teamData;
        }
      }
      if (isStillCurrentAvailableRead() && items.length > 0) {
        const normalized = items.map((m) => ({
          member_id: m.member_id || m.id,
          display_name: m.display_name,
        }));
        setAvailableMembers(normalized);
      }
    } catch {
      // Falha silenciosa de enriquecimento
    }
  }, [churchId, currentUserId, isAdmin, isCurrentTeamLeader]);

  useEffect(() => {
    if ((isAdmin && (isCreateModalOpen || isTransferModalOpen)) || (selectedTeamId && canManageSelectedTeam)) {
      loadAvailableMembers();
    }
  }, [isAdmin, isCreateModalOpen, isTransferModalOpen, selectedTeamId, canManageSelectedTeam, loadAvailableMembers]);

  // 5. Reconciliação do Comando Retido (B2-05)
  const handleReconcile = async () => {
    if (!pendingCmd || !supabase || !churchId || isSubmitting) return;
    setIsSubmitting(true);
    setErrorMsg(null);
    try {
      if (pendingCmd.action === 'create_church_team') {
        const res = await createChurchTeam({
          supabase,
          churchId: pendingCmd.churchId,
          commandId: pendingCmd.commandId,
          name: pendingCmd.name,
        });
        if (res.status === 'SUCCESS') {
          if (typeof window !== 'undefined' && window.sessionStorage) {
            removePendingLiturgicalCommand(window.sessionStorage, currentUserId, churchId);
          }
          setPendingCmd(null);
          setSuccessMsg(`Equipe "${pendingCmd.name}" reconciliada e confirmada com sucesso!`);
          await loadTeams();
        } else if (res.status === 'DEFINITIVE_ERROR') {
          if (typeof window !== 'undefined' && window.sessionStorage) {
            removePendingLiturgicalCommand(window.sessionStorage, currentUserId, churchId);
          }
          setPendingCmd(null);
          setErrorMsg(res.message || 'Erro definitivo ao reconciliar.');
        } else {
          setErrorMsg('Comando pendente reenviado, mas o servidor ainda retornou resposta incerta. A retenção foi preservada.');
        }
      }
    } catch (err) {
      setErrorMsg(err.message || 'Falha ao reconciliar comando pendente.');
    } finally {
      setIsSubmitting(false);
    }
  };

  // 6. Ação: Criar Nova Equipe (Admin)
  const handleCreateTeam = async (e) => {
    e.preventDefault();
    if (!newTeamName.trim() || !churchId || isSubmitting) return;

    if (pendingCmd) {
      setErrorMsg('Existe uma operação pendente de confirmação. Reconcilie antes de enviar novo comando.');
      return;
    }

    const commandId = crypto.randomUUID();
    const leaderIdToAssign = newTeamLeaderId || null;
    setIsSubmitting(true);
    setErrorMsg(null);

    // Salva comando pendente antes do despacho para tolerância a quedas (B2-05)
    if (typeof window !== 'undefined' && window.sessionStorage) {
      const saved = savePendingLiturgicalCommand(window.sessionStorage, currentUserId, {
        commandId,
        churchId,
        action: 'create_church_team',
        name: newTeamName.trim(),
        leaderMemberId: leaderIdToAssign,
      });
      if (!saved) {
        setErrorMsg('Falha ao persistir comando na sessão local. Envio cancelado por segurança.');
        setIsSubmitting(false);
        return;
      }
      setPendingCmd({ commandId, churchId, action: 'create_church_team', name: newTeamName.trim(), leaderMemberId: leaderIdToAssign });
    }

    try {
      const res = await createChurchTeam({
        supabase,
        churchId,
        commandId,
        name: newTeamName.trim(),
        leaderMemberId: leaderIdToAssign,
      });

      if (res.status === 'SUCCESS') {
        if (typeof window !== 'undefined' && window.sessionStorage) {
          removePendingLiturgicalCommand(window.sessionStorage, currentUserId, churchId);
          setPendingCmd(null);
        }
        setSuccessMsg(`Equipe "${newTeamName.trim()}" criada com sucesso!`);
        setNewTeamName('');
        setNewTeamLeaderId('');
        setIsCreateModalOpen(false);
        await loadTeams();
      } else if (res.status === 'DEFINITIVE_ERROR') {
        if (typeof window !== 'undefined' && window.sessionStorage) {
          removePendingLiturgicalCommand(window.sessionStorage, currentUserId, churchId);
          setPendingCmd(null);
        }
        setErrorMsg(res.message);
      } else {
        // UNCERTAIN: Mantém o comando no storage para recuperação segura
        setErrorMsg('Conexão instável. O comando foi retido e será reconciliado.');
      }
    } catch (err) {
      setErrorMsg(err.message || 'Erro inesperado.');
    } finally {
      setIsSubmitting(false);
    }
  };

  // 7. Gestão de Aptidões do Integrante (B2-02)
  const handleCloseQualsModal = () => {
    pageReadSeqRef.current += 1;
    qualsModalSeqRef.current += 1;
    activeQualsMemberIdRef.current = null;
    setSelectedMemberForQuals(null);
    setMemberQuals([]);
    setLoadingQuals(false);
  };

  const handleOpenQuals = async (member) => {
    if (!canManageSelectedTeam) return;
    const targetMemberId = member.member_id || member.id;
    const readSeq = ++pageReadSeqRef.current;
    const modalSeq = ++qualsModalSeqRef.current;
    activeQualsMemberIdRef.current = targetMemberId;
    const reqChurchId = churchId;
    const reqUserId = currentUserId;
    const reqTeamId = selectedTeamId;
    const isStillCurrentRead = () => (
      isMountedRef.current &&
      pageReadSeqRef.current === readSeq &&
      qualsModalSeqRef.current === modalSeq &&
      activeQualsMemberIdRef.current === targetMemberId &&
      selectedTeamIdRef.current === reqTeamId &&
      activeChurchIdRef.current === reqChurchId &&
      activeUserIdRef.current === reqUserId
    );
    setSelectedMemberForQuals(member);
    setMemberQuals([]);
    setLoadingQuals(true);
    try {
      const quals = await fetchMemberQualifications({ supabase, churchId: reqChurchId, memberId: targetMemberId });
      if (isStillCurrentRead()) {
        setMemberQuals(quals);
      }
    } catch {
      if (isStillCurrentRead()) setMemberQuals([]);
    } finally {
      if (isStillCurrentRead()) setLoadingQuals(false);
    }
  };

  const handleGrantQual = async (roleId) => {
    if (!canManageSelectedTeam || !selectedMemberForQuals || !selectedTeamId || isSubmitting || teamOpPending) return;
    const targetMemberId = selectedMemberForQuals.member_id || selectedMemberForQuals.id;
    const opSeq = ++teamOpSeqRef.current;
    const modalSeq = qualsModalSeqRef.current;
    const reqTeamId = selectedTeamId;
    const reqChurchId = churchId;
    const reqUserId = currentUserId;
    const isStillActiveQualsOp = () => (
      isMountedRef.current &&
      teamOpSeqRef.current === opSeq &&
      qualsModalSeqRef.current === modalSeq &&
      activeQualsMemberIdRef.current === targetMemberId &&
      selectedTeamIdRef.current === reqTeamId &&
      activeChurchIdRef.current === reqChurchId &&
      activeUserIdRef.current === reqUserId
    );
    setTeamOpPending(true);
    setIsSubmitting(true);
    try {
      const res = await grantMemberQualification({
        supabase,
        churchId: reqChurchId,
        commandId: crypto.randomUUID(),
        memberId: targetMemberId,
        teamId: reqTeamId,
        teamRoleId: roleId,
      });
      if (!isStillActiveQualsOp()) return;
      if (res.status === 'SUCCESS') {
        const readSeq = ++pageReadSeqRef.current;
        const quals = await fetchMemberQualifications({ supabase, churchId: reqChurchId, memberId: targetMemberId });
        if (!isStillActiveQualsOp() || pageReadSeqRef.current !== readSeq) return;
        const teamQuals = Array.isArray(quals)
          ? quals.filter((q) => (q.team_id === reqTeamId || !q.team_id) && q.status === 'active')
          : [];
        setMemberQuals(quals);
        setMemberQualsMap((prev) => ({
          ...prev,
          [targetMemberId]: teamQuals,
        }));
        setSuccessMsg('Aptidão técnica homologada com sucesso!');
      } else {
        setErrorMsg(res.message || 'Falha ao conceder aptidão.');
      }
    } catch (err) {
      if (isStillActiveQualsOp()) {
        setErrorMsg(err.message || 'Erro ao conceder aptidão.');
      }
    } finally {
      if (isMountedRef.current && teamOpSeqRef.current === opSeq) {
        setIsSubmitting(false);
        setTeamOpPending(false);
      }
    }
  };

  const handleRevokeQual = async (roleId) => {
    if (!canManageSelectedTeam || !selectedMemberForQuals || !selectedTeamId || isSubmitting || teamOpPending) return;
    const targetMemberId = selectedMemberForQuals.member_id || selectedMemberForQuals.id;
    const opSeq = ++teamOpSeqRef.current;
    const modalSeq = qualsModalSeqRef.current;
    const reqTeamId = selectedTeamId;
    const reqChurchId = churchId;
    const reqUserId = currentUserId;
    const isStillActiveQualsOp = () => (
      isMountedRef.current &&
      teamOpSeqRef.current === opSeq &&
      qualsModalSeqRef.current === modalSeq &&
      activeQualsMemberIdRef.current === targetMemberId &&
      selectedTeamIdRef.current === reqTeamId &&
      activeChurchIdRef.current === reqChurchId &&
      activeUserIdRef.current === reqUserId
    );
    setTeamOpPending(true);
    setIsSubmitting(true);
    try {
      const res = await revokeMemberQualification({
        supabase,
        churchId: reqChurchId,
        commandId: crypto.randomUUID(),
        memberId: targetMemberId,
        teamId: reqTeamId,
        teamRoleId: roleId,
      });
      if (!isStillActiveQualsOp()) return;
      if (res.status === 'SUCCESS') {
        const readSeq = ++pageReadSeqRef.current;
        const quals = await fetchMemberQualifications({ supabase, churchId: reqChurchId, memberId: targetMemberId });
        if (!isStillActiveQualsOp() || pageReadSeqRef.current !== readSeq) return;
        const teamQuals = Array.isArray(quals)
          ? quals.filter((q) => (q.team_id === reqTeamId || !q.team_id) && q.status === 'active')
          : [];
        setMemberQuals(quals);
        setMemberQualsMap((prev) => ({
          ...prev,
          [targetMemberId]: teamQuals,
        }));
        setSuccessMsg('Aptidão técnica revogada.');
      } else {
        setErrorMsg(res.message || 'Falha ao revogar aptidão.');
      }
    } catch (err) {
      if (isStillActiveQualsOp()) {
        setErrorMsg(err.message || 'Erro ao revogar aptidão.');
      }
    } finally {
      if (isMountedRef.current && teamOpSeqRef.current === opSeq) {
        setIsSubmitting(false);
        setTeamOpPending(false);
      }
    }
  };

  // 6. Ação: Adicionar Integrante na Equipe com vínculo de funções selecionadas
  const handleAddMember = async (e) => {
    e.preventDefault();
    if (!selectedMemberToAdd || !selectedTeamId || isSubmitting || teamOpPending) return;

    const opSeq = ++teamOpSeqRef.current;
    const commandId = crypto.randomUUID();
    const targetMemberId = selectedMemberToAdd;
    const rolesToGrant = [...selectedRoleIds];
    setTeamOpPending(true);
    setIsSubmitting(true);
    setErrorMsg(null);

    try {
      const res = await addTeamMember({
        supabase,
        churchId,
        commandId,
        teamId: selectedTeamId,
        memberId: targetMemberId,
      });
      if (!isMountedRef.current || teamOpSeqRef.current !== opSeq) return;

      if (res.status === 'SUCCESS') {
        const memberObj = availableMembers.find(
          (am) => (am.member_id || am.id) === targetMemberId
        );
        const memberName = memberObj?.display_name || 'Integrante';

        let grantedCount = 0;
        let grantErrors = [];

        // Homologa em série cada função técnica selecionada para este novo integrante
        if (rolesToGrant.length > 0) {
          for (const roleId of rolesToGrant) {
            try {
              const qualRes = await grantMemberQualification({
                supabase,
                churchId,
                commandId: crypto.randomUUID(),
                memberId: targetMemberId,
                teamId: selectedTeamId,
                teamRoleId: roleId,
              });
              if (!isMountedRef.current || teamOpSeqRef.current !== opSeq) return;
              if (qualRes.status === 'SUCCESS') {
                grantedCount++;
              } else {
                grantErrors.push(qualRes.message || 'Erro ao conceder aptidão');
              }
            } catch (qErr) {
              if (!isMountedRef.current || teamOpSeqRef.current !== opSeq) return;
              grantErrors.push(qErr.message || 'Erro ao conceder aptidão');
            }
          }
        }

        if (grantErrors.length > 0) {
          setSuccessMsg(`${memberName} adicionado à equipe, mas houve pendência nas funções: ${grantErrors.join(', ')}`);
        } else if (grantedCount > 0) {
          const grantedNames = teamRoles
            .filter((r) => rolesToGrant.includes(r.id ?? r.team_role_id ?? r.role_id))
            .map((r) => r.name)
            .join(', ');
          setSuccessMsg(`${memberName} vinculado com sucesso com a(s) função(ões): ${grantedNames}!`);
        } else {
          setSuccessMsg(`${memberName} adicionado à equipe com sucesso!`);
        }

        setSelectedMemberToAdd('');
        await loadTeamDetails(selectedTeamId, { opSeq });
        if (!isMountedRef.current || teamOpSeqRef.current !== opSeq) return;
        await loadTeams({ opSeq });
      } else {
        setErrorMsg(res.message);
      }
    } catch (err) {
      if (isMountedRef.current && teamOpSeqRef.current === opSeq) {
        setErrorMsg(err.message || 'Falha ao adicionar integrante.');
      }
    } finally {
      if (isMountedRef.current && teamOpSeqRef.current === opSeq) {
        setIsSubmitting(false);
        setTeamOpPending(false);
      }
    }
  };

  // 7. Ação: Remover Integrante da Equipe
  const handleRemoveMember = async (memberId) => {
    if (teamOpPending || isSubmitting) return;
    if (!confirm('Deseja remover este integrante da equipe?')) return;
    const opSeq = ++teamOpSeqRef.current;
    const commandId = crypto.randomUUID();
    setTeamOpPending(true);
    setIsSubmitting(true);
    setErrorMsg(null);

    try {
      const res = await removeTeamMember({
        supabase,
        churchId,
        commandId,
        teamId: selectedTeamId,
        memberId,
      });
      if (!isMountedRef.current || teamOpSeqRef.current !== opSeq) return;

      if (res.status === 'SUCCESS') {
        setSuccessMsg('Integrante removido da equipe.');
        await loadTeamDetails(selectedTeamId, { opSeq });
        if (!isMountedRef.current || teamOpSeqRef.current !== opSeq) return;
        await loadTeams({ opSeq });
      } else {
        setErrorMsg(res.message);
      }
    } catch (err) {
      if (isMountedRef.current && teamOpSeqRef.current === opSeq) {
        setErrorMsg(err.message || 'Falha ao remover integrante.');
      }
    } finally {
      if (isMountedRef.current && teamOpSeqRef.current === opSeq) {
        setIsSubmitting(false);
        setTeamOpPending(false);
      }
    }
  };

  // 8. Ação: Criar Função Técnica (auto-seleciona a nova e desmarca as anteriores)
  const handleCreateRole = async (e) => {
    e.preventDefault();
    if (!newRoleName.trim() || !selectedTeamId || isSubmitting || teamOpPending) return;

    const opSeq = ++teamOpSeqRef.current;
    const roleNameTrimmed = newRoleName.trim();
    const commandId = crypto.randomUUID();
    setTeamOpPending(true);
    setIsSubmitting(true);
    setErrorMsg(null);

    let createdRes = null;

    try {
      try {
        const res = await createTeamRole({
          supabase,
          churchId,
          commandId,
          teamId: selectedTeamId,
          name: roleNameTrimmed,
          description: newRoleDesc.trim() || null,
        });
        if (!isMountedRef.current || teamOpSeqRef.current !== opSeq) return;

        if (res.status === 'SUCCESS') {
          createdRes = res;
          setSuccessMsg(`Função técnica "${roleNameTrimmed}" cadastrada!`);
          setNewRoleName('');
          setNewRoleDesc('');
        } else {
          setErrorMsg(res.message);
        }
      } catch (err) {
        if (isMountedRef.current && teamOpSeqRef.current === opSeq) {
          setErrorMsg(err.message || 'Falha ao cadastrar função técnica.');
        }
      } finally {
        if (isMountedRef.current && teamOpSeqRef.current === opSeq) {
          setIsSubmitting(false);
        }
      }

      if (createdRes && isMountedRef.current && teamOpSeqRef.current === opSeq) {
        const reloadResult = await reloadTeamRolesOnly({
          targetTeamId: selectedTeamId,
          targetChurchId: churchId,
          failureMessage: 'Função cadastrada, mas não foi possível atualizar a lista.',
        });

        if (reloadResult.applied && isMountedRef.current && teamOpSeqRef.current === opSeq) {
          const updatedRoles = reloadResult.roles;
          // Localiza o ID da nova função criada
          const createdRoleId =
            createdRes.data?.role_id ||
            createdRes.receipt?.result_entity_id ||
            updatedRoles.find((r) => r.name.toLowerCase() === roleNameTrimmed.toLowerCase())?.id ||
            updatedRoles.find((r) => r.name.toLowerCase() === roleNameTrimmed.toLowerCase())?.team_role_id ||
            updatedRoles.find((r) => r.name.toLowerCase() === roleNameTrimmed.toLowerCase())?.role_id;

          // Regra de ordem: nova função vem selecionada e qualquer anterior é desmarcada
          if (createdRoleId) {
            setSelectedRoleIds([createdRoleId]);
          }
        }
      }
    } finally {
      if (isMountedRef.current && teamOpSeqRef.current === opSeq) {
        setTeamOpPending(false);
      }
    }
  };

  // 8b. Ações: Excluir / Inativar Função Técnica (Issue #152 — Exclusivo Administrador)
  const reloadTeamRolesOnly = async ({
    targetTeamId,
    targetChurchId,
    failureMessage = 'Não foi possível atualizar a lista de funções.',
    managePending = false,
  }) => {
    const readSeq = ++pageReadSeqRef.current;
    const refreshToken = ++rolesRefreshTokenRef.current;
    const reqUserId = currentUserId;
    const opSeq = managePending ? ++teamOpSeqRef.current : teamOpSeqRef.current;
    if (managePending) {
      setTeamOpPending(true);
    }
    setRefreshingRolesOnly(true);
    const isStillCurrentRead = () => (
      isMountedRef.current &&
      pageReadSeqRef.current === readSeq &&
      selectedTeamIdRef.current === targetTeamId &&
      activeChurchIdRef.current === targetChurchId &&
      activeUserIdRef.current === reqUserId &&
      (!managePending || teamOpSeqRef.current === opSeq)
    );
    try {
      const updatedRoles = await fetchChurchTeamRoles({
        supabase,
        churchId: targetChurchId,
        teamId: targetTeamId,
      });
      if (isStillCurrentRead()) {
        setTeamRoles(updatedRoles);
        setRolesRefreshWarning(null);
        return { applied: true, roles: updatedRoles };
      }
      return { applied: false, roles: null };
    } catch {
      if (isStillCurrentRead()) {
        setRolesRefreshWarning(failureMessage);
      }
      return { applied: false, roles: null };
    } finally {
      if (isMountedRef.current && rolesRefreshTokenRef.current === refreshToken) {
        setRefreshingRolesOnly(false);
      }
      if (managePending && isMountedRef.current && teamOpSeqRef.current === opSeq) {
        setTeamOpPending(false);
      }
    }
  };

  const openDeleteRoleModal = (role) => {
    if (!isAdmin || !selectedTeamId || isSubmitting || teamOpPending) return;
    const roleId = role.id ?? role.team_role_id ?? role.role_id;
    if (!roleId) return;
    setErrorMsg(null);
    setSuccessMsg(null);
    setRolesRefreshWarning(null);
    setRoleActionModal({
      mode: 'confirm_delete',
      roleId,
      roleName: role.name || 'Função',
      confirmFutureRemoval: false,
      pendingCommandId: null,
      pendingAction: null,
      message: null,
    });
  };

  const openInactivateRoleModal = (role) => {
    if (!isAdmin || !selectedTeamId || isSubmitting || teamOpPending) return;
    const roleId = role.id ?? role.team_role_id ?? role.role_id;
    if (!roleId) return;
    setErrorMsg(null);
    setSuccessMsg(null);
    setRolesRefreshWarning(null);
    setRoleActionModal({
      mode: 'confirm_inactivate',
      roleId,
      roleName: role.name || 'Função',
      confirmFutureRemoval: false,
      pendingCommandId: null,
      pendingAction: null,
      message: null,
    });
  };

  const handleConfirmDeleteRole = async (overrideConfirmFutureRemoval) => {
    if (!isAdmin || !selectedTeamId || !roleActionModal?.roleId || isSubmitting || teamOpPending) return;

    const opSeq = ++teamOpSeqRef.current;
    const shouldConfirmFuture =
      typeof overrideConfirmFutureRemoval === 'boolean'
        ? overrideConfirmFutureRemoval
        : Boolean(roleActionModal.confirmFutureRemoval);
    const targetRoleId = roleActionModal.roleId;
    const targetRoleName = roleActionModal.roleName;
    const canReuseCommandId =
      roleActionModal.mode === 'uncertain_retry' &&
      roleActionModal.pendingAction === 'delete' &&
      Boolean(roleActionModal.pendingCommandId) &&
      Boolean(roleActionModal.confirmFutureRemoval) === shouldConfirmFuture;
    const commandId = canReuseCommandId ? roleActionModal.pendingCommandId : crypto.randomUUID();

    setTeamOpPending(true);
    setIsSubmitting(true);
    setErrorMsg(null);
    setRolesRefreshWarning(null);

    let mutationSucceeded = false;

    try {
      try {
        const res = await deleteTeamRole({
          supabase,
          churchId,
          commandId,
          teamRoleId: targetRoleId,
          confirmFutureRemoval: shouldConfirmFuture,
        });

        if (!isMountedRef.current || teamOpSeqRef.current !== opSeq) return;

        if (res.status === 'SUCCESS') {
          mutationSucceeded = true;
          setRoleActionModal(null);
          setSelectedRoleIds((prev) => prev.filter((id) => id !== targetRoleId));

          // Atualiza imediatamente o mapa de aptidões removendo as aptidões apagadas pela RPC
          const removedQualIdSet = new Set(
            (Array.isArray(res.data?.removed_qualification_ids) ? res.data.removed_qualification_ids : []).map(String)
          );
          const keepQual = (q) => {
            const qId = q.id ?? q.qualification_id;
            const qRoleId = q.team_role_id ?? q.role_id;
            if (qId && removedQualIdSet.has(String(qId))) return false;
            if (qRoleId && String(qRoleId) === String(targetRoleId)) return false;
            return true;
          };
          setMemberQualsMap((prev) => {
            const next = {};
            for (const [mId, quals] of Object.entries(prev)) {
              next[mId] = Array.isArray(quals) ? quals.filter(keepQual) : quals;
            }
            return next;
          });
          setMemberQuals((prev) => (Array.isArray(prev) ? prev.filter(keepQual) : prev));

          setSuccessMsg(`Função técnica "${targetRoleName}" excluída!`);
        } else if (res.status === 'UNCERTAIN') {
          setRoleActionModal({
            mode: 'uncertain_retry',
            roleId: targetRoleId,
            roleName: targetRoleName,
            confirmFutureRemoval: shouldConfirmFuture,
            pendingCommandId: commandId,
            pendingAction: 'delete',
            message: res.message || 'Não foi possível confirmar a exclusão por falha de comunicação. Tente novamente.',
          });
        } else if (res.requiresFutureConfirmation || res.code === 'P0027') {
          setRoleActionModal({
            mode: 'confirm_future_removal',
            roleId: targetRoleId,
            roleName: targetRoleName,
            confirmFutureRemoval: true,
            pendingCommandId: null,
            pendingAction: null,
            message: res.message,
          });
        } else if (res.blockedRequiresInactivation || res.code === 'P0026') {
          setRoleActionModal({
            mode: 'blocked_offer_inactivate',
            roleId: targetRoleId,
            roleName: targetRoleName,
            confirmFutureRemoval: false,
            pendingCommandId: null,
            pendingAction: null,
            message: res.message,
          });
        } else if (res.concurrencyConflict || res.code === '40001') {
          setRoleActionModal({
            mode: 'conflict_retry',
            roleId: targetRoleId,
            roleName: targetRoleName,
            confirmFutureRemoval: shouldConfirmFuture,
            pendingCommandId: null,
            pendingAction: null,
            message: res.message,
          });
        } else {
          setRoleActionModal(null);
          setErrorMsg(res.message || 'Não foi possível excluir a função técnica.');
        }
      } catch (err) {
        if (isMountedRef.current && teamOpSeqRef.current === opSeq) {
          setRoleActionModal({
            mode: 'uncertain_retry',
            roleId: targetRoleId,
            roleName: targetRoleName,
            confirmFutureRemoval: shouldConfirmFuture,
            pendingCommandId: commandId,
            pendingAction: 'delete',
            message: err?.message || 'Falha de comunicação ao excluir função técnica. Tente novamente.',
          });
        }
      } finally {
        if (isMountedRef.current && teamOpSeqRef.current === opSeq) {
          setIsSubmitting(false);
        }
      }

      // Recarga separada da mutação: falha de leitura nunca reabre o modal de escrita
      if (mutationSucceeded && isMountedRef.current && teamOpSeqRef.current === opSeq) {
        await reloadTeamRolesOnly({
          targetTeamId: selectedTeamId,
          targetChurchId: churchId,
          failureMessage: 'Função excluída, mas não foi possível atualizar a lista.',
        });
      }
    } finally {
      if (isMountedRef.current && teamOpSeqRef.current === opSeq) {
        setTeamOpPending(false);
      }
    }
  };

  const handleConfirmInactivateRole = async () => {
    if (!isAdmin || !selectedTeamId || !roleActionModal?.roleId || isSubmitting || teamOpPending) return;

    const opSeq = ++teamOpSeqRef.current;
    const targetRoleId = roleActionModal.roleId;
    const targetRoleName = roleActionModal.roleName;
    const canReuseCommandId =
      roleActionModal.mode === 'uncertain_retry' &&
      roleActionModal.pendingAction === 'inactivate' &&
      Boolean(roleActionModal.pendingCommandId);
    const commandId = canReuseCommandId ? roleActionModal.pendingCommandId : crypto.randomUUID();

    setTeamOpPending(true);
    setIsSubmitting(true);
    setErrorMsg(null);
    setRolesRefreshWarning(null);

    let mutationSucceeded = false;

    try {
      try {
        const res = await inactivateTeamRole({
          supabase,
          churchId,
          commandId,
          teamRoleId: targetRoleId,
        });

        if (!isMountedRef.current || teamOpSeqRef.current !== opSeq) return;

        if (res.status === 'SUCCESS') {
          mutationSucceeded = true;
          setRoleActionModal(null);
          setSelectedRoleIds((prev) => prev.filter((id) => id !== targetRoleId));
          setSuccessMsg(
            res.data?.already_inactive
              ? `Função técnica "${targetRoleName}" já estava inativa.`
              : `Função técnica "${targetRoleName}" inativada! Ela não aparecerá em novas escolhas.`
          );
        } else if (res.status === 'UNCERTAIN') {
          setRoleActionModal({
            mode: 'uncertain_retry',
            roleId: targetRoleId,
            roleName: targetRoleName,
            confirmFutureRemoval: false,
            pendingCommandId: commandId,
            pendingAction: 'inactivate',
            message: res.message || 'Não foi possível confirmar a inativação por falha de comunicação. Tente novamente.',
          });
        } else {
          setRoleActionModal(null);
          setErrorMsg(res.message || 'Não foi possível inativar a função técnica.');
        }
      } catch (err) {
        if (isMountedRef.current && teamOpSeqRef.current === opSeq) {
          setRoleActionModal({
            mode: 'uncertain_retry',
            roleId: targetRoleId,
            roleName: targetRoleName,
            confirmFutureRemoval: false,
            pendingCommandId: commandId,
            pendingAction: 'inactivate',
            message: err?.message || 'Falha de comunicação ao inativar função técnica. Tente novamente.',
          });
        }
      } finally {
        if (isMountedRef.current && teamOpSeqRef.current === opSeq) {
          setIsSubmitting(false);
        }
      }

      // Recarga separada da mutação: falha de leitura nunca reabre o modal de escrita
      if (mutationSucceeded && isMountedRef.current && teamOpSeqRef.current === opSeq) {
        await reloadTeamRolesOnly({
          targetTeamId: selectedTeamId,
          targetChurchId: churchId,
          failureMessage: 'Função inativada, mas não foi possível atualizar a lista.',
        });
      }
    } finally {
      if (isMountedRef.current && teamOpSeqRef.current === opSeq) {
        setTeamOpPending(false);
      }
    }
  };

  // 9. Ação: Selecionar / Transferir Liderança da Equipe (Admin)
  const handleTransferLeadership = async (e) => {
    e.preventDefault();
    if (!newLeaderId || !selectedTeamId || isSubmitting || teamOpPending) return;

    const opSeq = ++teamOpSeqRef.current;
    const commandId = crypto.randomUUID();
    setTeamOpPending(true);
    setIsSubmitting(true);
    setErrorMsg(null);

    const hasLeader = Boolean(selectedTeam?.leader_member_id);

    try {
      const currentTeam = teams.find((t) => (t.id ?? t.team_id) === selectedTeamId);
      const res = await transferTeamLeadership({
        supabase,
        churchId,
        commandId,
        teamId: selectedTeamId,
        newLeaderMemberId: newLeaderId,
        expectedVersion: currentTeam?.version ?? null,
      });
      if (!isMountedRef.current || teamOpSeqRef.current !== opSeq) return;

      if (res.status === 'SUCCESS') {
        setSuccessMsg(
          hasLeader
            ? 'Liderança da equipe transferida com sucesso!'
            : 'Líder da equipe selecionado com sucesso!'
        );
        setIsTransferModalOpen(false);
        setNewLeaderId('');
        await loadTeams({ opSeq });
        if (!isMountedRef.current || teamOpSeqRef.current !== opSeq) return;
        await loadTeamDetails(selectedTeamId, { opSeq });
      } else {
        setErrorMsg(res.message);
      }
    } catch (err) {
      if (isMountedRef.current && teamOpSeqRef.current === opSeq) {
        setErrorMsg(err.message || (hasLeader ? 'Falha ao transferir liderança.' : 'Falha ao selecionar líder.'));
      }
    } finally {
      if (isMountedRef.current && teamOpSeqRef.current === opSeq) {
        setIsSubmitting(false);
        setTeamOpPending(false);
      }
    }
  };

  return (
    <div className="teams-page-container" style={{ padding: '16px', maxWidth: '1000px', margin: '0 auto' }}>
      {/* Barra superior de navegação */}
      <div style={{ display: 'flex', alignItems: 'center', justifyContent: 'space-between', marginBottom: '16px' }}>
        <button
          type="button"
          className="btn btn-secondary"
          onClick={() => {
            if (!teamOpPending && typeof onBack === 'function') onBack();
          }}
          disabled={teamOpPending}
          title={teamOpPending ? 'Aguarde a operação terminar.' : undefined}
          style={{ display: 'inline-flex', alignItems: 'center', gap: '6px', fontSize: '0.85rem' }}
        >
          <ArrowLeft size={16} /> Voltar ao Início
        </button>

        <span className="badge badge-primary" style={{ fontSize: '0.8rem' }}>
          Igreja: {churchName}
        </span>
      </div>

      {/* Cabeçalho */}
      <div className="card" style={{ marginBottom: '16px', padding: '16px' }}>
        <div style={{ display: 'flex', alignItems: 'center', justifyContent: 'space-between', flexWrap: 'wrap', gap: '12px' }}>
          <div>
            <h1 style={{ fontSize: '1.4rem', margin: '0 0 4px', display: 'flex', alignItems: 'center', gap: '8px' }}>
              <Users size={22} color="var(--primary, #2563eb)" /> Gestão de Ministérios &amp; Equipes
            </h1>
            <p style={{ margin: 0, fontSize: '0.85rem', color: 'var(--text-secondary)' }}>
              Fonte real e operacional de equipes, funções técnicas e qualificações homologadas (PRD 3 e 4).
            </p>
          </div>

          {isAdmin && (
            <button
              type="button"
              className="btn btn-primary"
              id="btn-open-create-team-modal"
              onClick={() => setIsCreateModalOpen(true)}
              style={{ display: 'inline-flex', alignItems: 'center', gap: '6px', fontSize: '0.85rem' }}
            >
              <Plus size={16} /> Nova Equipe
            </button>
          )}
        </div>
      </div>

      {/* Banner de Comando Pendente / Recuperação pós-queda (B2-05) */}
      {pendingCmd && (
        <div
          className="card"
          style={{
            background: 'var(--primary-surface, #eff6ff)',
            border: '1.5px solid var(--primary, #2563eb)',
            padding: '12px 16px',
            marginBottom: '16px',
            display: 'flex',
            alignItems: 'center',
            justifyContent: 'space-between',
          }}
        >
          <div style={{ display: 'flex', alignItems: 'center', gap: '10px' }}>
            <RefreshCw size={18} className="spin" color="var(--primary, #2563eb)" />
            <span style={{ fontSize: '0.85rem', color: 'var(--text-primary)' }}>
              Comando pendente de confirmação: <strong>{pendingCmd.name || pendingCmd.action}</strong>
            </span>
          </div>
          <button
            type="button"
            className="btn btn-secondary"
            onClick={handleReconcile}
            style={{ fontSize: '0.78rem', padding: '4px 10px' }}
          >
            Reconciliar
          </button>
        </div>
      )}

      {/* Alertas de Erro (quando a lista já está visível) e Sucesso */}
      {errorMsg && teams.length > 0 && (
        <div
          className="card"
          style={{
            background: '#fef2f2',
            border: '1px solid #f87171',
            color: '#991b1b',
            padding: '12px',
            marginBottom: '16px',
            display: 'flex',
            alignItems: 'center',
            justifyContent: 'space-between',
            gap: '8px',
          }}
          role="alert"
        >
          <div style={{ display: 'flex', alignItems: 'center', gap: '8px' }}>
            <AlertCircle size={18} />
            <span style={{ fontSize: '0.85rem' }}>{errorMsg}</span>
          </div>
          <button
            type="button"
            className="btn btn-secondary"
            onClick={loadTeams}
            style={{ fontSize: '0.78rem', padding: '4px 10px', whiteSpace: 'nowrap', display: 'inline-flex', alignItems: 'center', gap: '4px' }}
          >
            <RefreshCw size={13} /> Tentar novamente
          </button>
        </div>
      )}

      {teamOpPending && (
        <div
          className="card"
          role="status"
          aria-live="polite"
          style={{
            background: '#eff6ff',
            border: '1px solid #93c5fd',
            color: '#1e40af',
            padding: '10px 12px',
            marginBottom: '12px',
            display: 'flex',
            alignItems: 'center',
            justifyContent: 'space-between',
            gap: '8px',
            fontSize: '0.85rem',
          }}
        >
          <div style={{ display: 'flex', alignItems: 'center', gap: '8px' }}>
            <RefreshCw size={15} className="spin" />
            <span>Aguarde a operação terminar.</span>
          </div>
          <button
            type="button"
            className="btn btn-secondary"
            onClick={handleCancelTeamOpPending}
            style={{ fontSize: '0.76rem', padding: '3px 10px', whiteSpace: 'nowrap' }}
          >
            Cancelar espera
          </button>
        </div>
      )}

      {successMsg && (
        <div className="card" style={{ background: '#f0fdf4', border: '1px solid #4ade80', color: '#166534', padding: '12px', marginBottom: '16px', display: 'flex', alignItems: 'center', gap: '8px' }}>
          <CheckCircle2 size={18} />
          <span style={{ fontSize: '0.85rem' }}>{successMsg}</span>
        </div>
      )}

      {/* Conteúdo Principal: Grade de Equipes */}
      {loading ? (
        <div style={{ textAlign: 'center', padding: '32px' }} role="status" aria-live="polite">
          <RefreshCw size={24} className="spin" color="var(--primary)" />
          <p style={{ fontSize: '0.85rem', color: 'var(--text-secondary)', marginTop: '8px' }}>Carregando equipes...</p>
        </div>
      ) : errorMsg && teams.length === 0 ? (
        <div
          className="card"
          style={{
            textAlign: 'center',
            padding: '32px',
            border: '1px solid #fca5a5',
            background: '#fff5f5',
          }}
          role="alert"
        >
          <AlertCircle size={36} color="#ef4444" style={{ margin: '0 auto 12px' }} />
          <h3 style={{ fontSize: '1.1rem', margin: '0 0 6px', color: '#991b1b' }}>Não foi possível carregar as equipes</h3>
          <p style={{ fontSize: '0.85rem', color: '#7f1d1d', margin: '0 0 16px', maxWidth: '480px', marginLeft: 'auto', marginRight: 'auto' }}>
            {errorMsg}
          </p>
          <button
            type="button"
            className="btn btn-secondary"
            onClick={loadTeams}
            style={{ margin: '0 auto', display: 'inline-flex', alignItems: 'center', gap: '6px' }}
          >
            <RefreshCw size={15} /> Tentar novamente
          </button>
        </div>
      ) : hasLoadedSuccessfully && teams.length === 0 ? (
        <div className="card" style={{ textAlign: 'center', padding: '32px' }}>
          <Layers size={36} color="var(--text-muted)" style={{ margin: '0 auto 12px' }} />
          <h3 style={{ fontSize: '1.1rem', margin: '0 0 6px' }}>Nenhuma equipe cadastrada</h3>
          <p style={{ fontSize: '0.85rem', color: 'var(--text-secondary)', margin: '0 0 16px' }}>
            {isAdmin ? 'Crie o primeiro ministério ou equipe para iniciar as escalas.' : 'Nenhuma equipe disponível no momento.'}
          </p>
        </div>
      ) : (
        <div style={{ display: 'grid', gridTemplateColumns: selectedTeamId ? '1fr 1fr' : '1fr', gap: '16px' }}>
          {/* Coluna 1: Lista de Equipes */}
          <div style={{ display: 'flex', flexDirection: 'column', gap: '12px' }}>
            {teams.map((t) => {
              const teamKey = t.id ?? t.team_id;
              const isSelected = teamKey === selectedTeamId;
              return (
                <div
                  key={teamKey}
                  className="card"
                  onClick={() => handleSelectTeam(isSelected ? null : teamKey)}
                  style={{
                    cursor: 'pointer',
                    border: isSelected ? '2px solid var(--primary, #2563eb)' : '1px solid var(--border-subtle)',
                    padding: '14px',
                    transition: 'all 0.2s ease',
                  }}
                >
                  <div style={{ display: 'flex', alignItems: 'flex-start', justifyContent: 'space-between' }}>
                    <div>
                      <strong style={{ fontSize: '1rem', color: 'var(--text-primary)' }}>{t.name}</strong>
                      <p style={{ margin: '4px 0 0', fontSize: '0.8rem', color: 'var(--text-secondary)' }}>
                        Líder: <strong>{t.leader_name || 'Não designado'}</strong>
                      </p>
                      <span className="badge badge-pending" style={{ fontSize: '0.72rem', marginTop: '6px', display: 'inline-block' }}>
                        {t.member_count} {Number(t.member_count) === 1 ? 'integrante' : 'integrantes'}
                      </span>
                    </div>

                    <div style={{ display: 'flex', alignItems: 'center', gap: '6px' }}>
                      {isSelected ? <ChevronUp size={18} /> : <ChevronDown size={18} />}
                    </div>
                  </div>
                </div>
              );
            })}
          </div>

          {/* Coluna 2: Detalhes da Equipe Selecionada */}
          {selectedTeamId && selectedTeam && (
            <div className="card" style={{ padding: '16px' }}>
              <div style={{ display: 'flex', alignItems: 'center', justifyContent: 'space-between', borderBottom: '1px solid var(--border-subtle)', paddingBottom: '10px', marginBottom: '14px' }}>
                <h2 style={{ fontSize: '1.1rem', margin: 0 }}>{selectedTeam.name}</h2>
                {isAdmin && (
                  <button
                    type="button"
                    className="btn btn-secondary"
                    onClick={() => setIsTransferModalOpen(true)}
                    style={{ fontSize: '0.75rem', padding: '4px 8px' }}
                  >
                    {selectedTeam.leader_member_id ? 'Transferir Liderança' : 'Selecionar Líder'}
                  </button>
                )}
              </div>

              {loadingDetails ? (
                <p style={{ fontSize: '0.85rem', color: 'var(--text-secondary)' }}>Carregando detalhes...</p>
              ) : (
                <>
                  {/* Seção: Funções Técnicas */}
                  <div style={{ marginBottom: '18px' }}>
                    <div style={{ display: 'flex', alignItems: 'center', justifyContent: 'space-between', marginBottom: '8px' }}>
                      <strong style={{ fontSize: '0.9rem' }}>Funções Técnicas ({teamRoles.length})</strong>
                      {canManageSelectedTeam && (
                        <span style={{ fontSize: '0.74rem', color: 'var(--text-secondary)' }}>
                          {selectedRoleIds.length === 0
                            ? 'Nenhuma selecionada'
                            : `${selectedRoleIds.length} selecionada(s) para vincular`}
                        </span>
                      )}
                    </div>

                    {rolesRefreshWarning && (
                      <div
                        role="alert"
                        style={{
                          display: 'flex',
                          alignItems: 'center',
                          justifyContent: 'space-between',
                          gap: '8px',
                          padding: '8px 10px',
                          marginBottom: '10px',
                          borderRadius: '6px',
                          border: '1px solid #f59e0b',
                          background: '#fffbeb',
                          color: '#92400e',
                          fontSize: '0.8rem',
                        }}
                      >
                        <span>{rolesRefreshWarning}</span>
                        <button
                          type="button"
                          className="btn btn-secondary"
                          disabled={refreshingRolesOnly || teamOpPending}
                          onClick={() => reloadTeamRolesOnly({
                            targetTeamId: selectedTeamId,
                            targetChurchId: churchId,
                            failureMessage: rolesRefreshWarning,
                            managePending: true,
                          })}
                          style={{ fontSize: '0.74rem', padding: '3px 8px', whiteSpace: 'nowrap' }}
                        >
                          {refreshingRolesOnly ? 'Atualizando...' : 'Atualizar lista'}
                        </button>
                      </div>
                    )}

                    {teamRoles.length === 0 ? (
                      <p style={{ fontSize: '0.8rem', color: 'var(--text-muted)' }}>Nenhuma função cadastrada.</p>
                    ) : (
                      <div style={{ display: 'flex', flexWrap: 'wrap', gap: '6px', marginBottom: '10px' }}>
                        {teamRoles.map((r) => {
                          const roleKey = r.id ?? r.team_role_id ?? r.role_id;
                          if (!canManageSelectedTeam) {
                            return (
                              <span
                                key={roleKey}
                                style={{
                                  display: 'inline-flex',
                                  alignItems: 'center',
                                  gap: '6px',
                                  fontSize: '0.78rem',
                                  padding: '4px 10px',
                                  borderRadius: '999px',
                                  border: '1px solid var(--border-subtle)',
                                  background: 'transparent',
                                  color: 'var(--text-primary)',
                                  fontWeight: 500,
                                }}
                              >
                                {r.name}
                              </span>
                            );
                          }
                          const isSelected = selectedRoleIds.includes(roleKey);
                          return (
                            <div
                              key={roleKey}
                              style={{
                                display: 'inline-flex',
                                alignItems: 'center',
                                gap: '4px',
                              }}
                            >
                              <button
                                type="button"
                                onClick={() => toggleRoleSelection(roleKey)}
                                style={{
                                  display: 'inline-flex',
                                  alignItems: 'center',
                                  gap: '6px',
                                  fontSize: '0.78rem',
                                  padding: '4px 10px',
                                  borderRadius: '999px',
                                  cursor: 'pointer',
                                  border: isSelected ? '1px solid var(--primary, #2563eb)' : '1px solid var(--border-subtle)',
                                  background: isSelected ? 'var(--primary, #2563eb)' : 'transparent',
                                  color: isSelected ? '#ffffff' : 'var(--text-primary)',
                                  fontWeight: isSelected ? 600 : 500,
                                  transition: 'all 0.15s ease',
                                }}
                                title={isSelected ? 'Selecionada! Clique para desmarcar.' : 'Clique para selecionar para o próximo vínculo.'}
                              >
                                {isSelected && <CheckCircle2 size={13} />}
                                {r.name}
                              </button>
                              {isAdmin && (
                                <>
                                  <button
                                    type="button"
                                    className="btn btn-secondary"
                                    onClick={() => openInactivateRoleModal(r)}
                                    disabled={isSubmitting || teamOpPending}
                                    aria-label={`Inativar função ${r.name}`}
                                    title={`Inativar função ${r.name}`}
                                    style={{ fontSize: '0.7rem', padding: '2px 7px' }}
                                  >
                                    Inativar função
                                  </button>
                                  <button
                                    type="button"
                                    className="btn btn-secondary"
                                    onClick={() => openDeleteRoleModal(r)}
                                    disabled={isSubmitting || teamOpPending}
                                    aria-label={`Excluir função ${r.name}`}
                                    title={`Excluir função ${r.name}`}
                                    style={{ fontSize: '0.7rem', padding: '2px 7px', color: '#ef4444' }}
                                  >
                                    Excluir função
                                  </button>
                                </>
                              )}
                            </div>
                          );
                        })}
                      </div>
                    )}

                    {canManageSelectedTeam && (
                    <form onSubmit={handleCreateRole} style={{ display: 'flex', gap: '6px', marginTop: '6px' }}>
                      <input
                        type="text"
                        placeholder="Nome da função (ex: Vocal Solo)"
                        value={newRoleName}
                        onChange={(e) => setNewRoleName(e.target.value)}
                        style={{ flex: 1, fontSize: '0.8rem', padding: '6px 8px', borderRadius: '6px', border: '1px solid var(--border-subtle)' }}
                      />
                      <button type="submit" className="btn btn-primary" disabled={isSubmitting || !newRoleName.trim()} style={{ fontSize: '0.78rem', padding: '6px 10px' }}>
                        Adicionar Função
                      </button>
                    </form>
                    )}
                  </div>

                  {/* Seção: Integrantes da Equipe */}
                  <div>
                    <strong style={{ fontSize: '0.9rem', display: 'block', marginBottom: '8px' }}>
                      Integrantes ({teamMembers.length})
                    </strong>

                    {teamMembers.length === 0 ? (
                      <p style={{ fontSize: '0.8rem', color: 'var(--text-muted)' }}>Nenhum integrante vinculado.</p>
                    ) : (
                      <div style={{ display: 'flex', flexDirection: 'column', gap: '8px', marginBottom: '12px' }}>
                        {teamMembers.map((m) => {
                          const memberKey = m.id ?? m.membership_id ?? m.member_id;
                          const isLeader = m.is_team_leader || (selectedTeam && selectedTeam.leader_member_id === (m.member_id ?? m.id));
                          const memberTargetId = m.member_id ?? m.id;
                          const memberQualifications = memberQualsMap[memberTargetId] || [];

                          return (
                            <div
                              key={memberKey}
                              style={{
                                display: 'flex',
                                alignItems: 'center',
                                justifyContent: 'space-between',
                                padding: '8px 10px',
                                background: 'var(--bg-surface)',
                                borderRadius: '6px',
                                border: '1px solid var(--border-subtle)',
                                fontSize: '0.82rem',
                                gap: '8px',
                              }}
                            >
                              <div style={{ flex: 1, minWidth: 0 }}>
                                <div style={{ display: 'flex', alignItems: 'center', gap: '6px' }}>
                                  <span style={{ fontWeight: 600, color: 'var(--text-primary)' }}>{m.display_name}</span>
                                  {isLeader && <span className="badge badge-primary" style={{ fontSize: '0.68rem', padding: '1px 5px' }}>Líder</span>}
                                </div>
                                <div style={{ display: 'flex', flexWrap: 'wrap', gap: '4px', marginTop: '4px' }}>
                                  {memberQualifications.length > 0 ? (
                                    memberQualifications.map((q) => {
                                      const qualKey = q.id || q.qualification_id || q.team_role_id || q.role_id;
                                      const rName = q.role_name || teamRoles.find((tr) => (tr.id ?? tr.team_role_id ?? tr.role_id) === (q.team_role_id ?? q.role_id))?.name || 'Aptidão';
                                      return (
                                        <span
                                          key={qualKey}
                                          className="badge badge-primary"
                                          style={{ fontSize: '0.7rem', padding: '1px 6px', fontWeight: 500 }}
                                        >
                                          {rName}
                                        </span>
                                      );
                                    })
                                  ) : (
                                    <span style={{ fontSize: '0.72rem', color: 'var(--text-muted)' }}>
                                      Sem função técnica atribuída
                                    </span>
                                  )}
                                </div>
                              </div>

                              {canManageSelectedTeam && (
                                <div style={{ display: 'flex', alignItems: 'center', gap: '6px' }}>
                                  <button
                                    type="button"
                                    onClick={() => handleOpenQuals(m)}
                                    className="btn btn-secondary"
                                    style={{ fontSize: '0.72rem', padding: '3px 8px', display: 'inline-flex', alignItems: 'center', gap: '4px' }}
                                    title="Gerenciar aptidões técnicas"
                                  >
                                    <Award size={13} /> Aptidões
                                  </button>
                                  {!isLeader && (
                                    <button
                                      type="button"
                                      onClick={() => handleRemoveMember(memberTargetId)}
                                      style={{ background: 'transparent', border: 'none', color: '#ef4444', cursor: 'pointer', padding: '4px' }}
                                      title="Remover da equipe"
                                    >
                                      <Trash2 size={14} />
                                    </button>
                                  )}
                                </div>
                              )}
                            </div>
                          );
                        })}
                      </div>
                    )}

                    {canManageSelectedTeam && (
                    <form onSubmit={handleAddMember} style={{ display: 'flex', flexDirection: 'column', gap: '6px' }}>
                      {selectedRoleIds.length > 0 && (
                        <div style={{ fontSize: '0.76rem', color: 'var(--text-secondary)', display: 'flex', alignItems: 'center', flexWrap: 'wrap', gap: '4px' }}>
                          <span>Função técnica a vincular:</span>
                          {teamRoles
                            .filter((r) => selectedRoleIds.includes(r.id ?? r.team_role_id ?? r.role_id))
                            .map((r) => (
                              <span
                                key={r.id ?? r.team_role_id ?? r.role_id}
                                className="badge badge-primary"
                                style={{ fontSize: '0.7rem', padding: '1px 6px' }}
                              >
                                {r.name}
                              </span>
                            ))}
                        </div>
                      )}

                      <div style={{ display: 'flex', gap: '6px' }}>
                        <select
                          value={selectedMemberToAdd}
                          onChange={(e) => setSelectedMemberToAdd(e.target.value)}
                          style={{ flex: 1, fontSize: '0.8rem', padding: '6px 8px', borderRadius: '6px', border: '1px solid var(--border-subtle)' }}
                        >
                          <option value="">Selecione um membro...</option>
                          {availableMembers
                            .filter((am) => !teamMembers.some((tm) => tm.member_id === (am.member_id || am.id)))
                            .map((am) => {
                              const mId = am.member_id || am.id;
                              return (
                                <option key={mId} value={mId}>
                                  {am.display_name}
                                </option>
                              );
                            })}
                        </select>
                        <button
                          type="submit"
                          className="btn btn-primary"
                          disabled={!selectedMemberToAdd || isSubmitting}
                          style={{ fontSize: '0.78rem', padding: '6px 12px', whiteSpace: 'nowrap' }}
                        >
                          {selectedRoleIds.length > 0 ? 'Vincular com Função' : 'Vincular'}
                        </button>
                      </div>
                    </form>
                    )}
                  </div>
                </>
              )}
            </div>
          )}
        </div>
      )}

      {/* Modal: Nova Equipe */}
      {isCreateModalOpen && (
        <div className="modal-backdrop" style={{ position: 'fixed', inset: 0, background: 'rgba(0,0,0,0.5)', display: 'flex', alignItems: 'center', justifyContent: 'center', zIndex: 1000 }}>
          <div className="card" style={{ width: '90%', maxWidth: '450px', padding: '20px' }}>
            <h2 style={{ fontSize: '1.2rem', margin: '0 0 12px' }}>Criar Nova Equipe / Ministério</h2>
            <form onSubmit={handleCreateTeam}>
              <div style={{ marginBottom: '14px' }}>
                <label style={{ display: 'block', fontSize: '0.85rem', marginBottom: '4px', fontWeight: 600 }}>Nome da Equipe</label>
                <input
                  type="text"
                  required
                  placeholder="Ex: Louvor &amp; Adoração"
                  value={newTeamName}
                  onChange={(e) => setNewTeamName(e.target.value)}
                  style={{ width: '100%', padding: '8px 10px', borderRadius: '6px', border: '1px solid var(--border-subtle)' }}
                />
              </div>

              <div style={{ marginBottom: '14px' }}>
                <label style={{ display: 'block', fontSize: '0.85rem', marginBottom: '4px', fontWeight: 600 }}>
                  Líder da Equipe <span style={{ fontWeight: 400, color: 'var(--text-secondary)' }}>(Opcional)</span>
                </label>
                <select
                  value={newTeamLeaderId}
                  onChange={(e) => setNewTeamLeaderId(e.target.value)}
                  style={{ width: '100%', padding: '8px 10px', borderRadius: '6px', border: '1px solid var(--border-subtle)' }}
                >
                  <option value="">Selecione o líder (opcional)...</option>
                  {availableMembers.map((am) => {
                    const mId = am.member_id || am.id;
                    return (
                      <option key={mId} value={mId}>
                        {am.display_name}
                      </option>
                    );
                  })}
                </select>
              </div>

              <div style={{ display: 'flex', justifyContent: 'flex-end', gap: '8px' }}>
                <button
                  type="button"
                  className="btn btn-secondary"
                  onClick={() => {
                    setIsCreateModalOpen(false);
                    setNewTeamName('');
                    setNewTeamLeaderId('');
                  }}
                >
                  Cancelar
                </button>
                <button type="submit" className="btn btn-primary" disabled={!newTeamName.trim() || isSubmitting}>
                  {isSubmitting ? 'Salvando...' : 'Criar Equipe'}
                </button>
              </div>
            </form>
          </div>
        </div>
      )}

      {/* Modal: Selecionar / Transferir Liderança */}
      {isTransferModalOpen && selectedTeam && (
        <div className="modal-backdrop" style={{ position: 'fixed', inset: 0, background: 'rgba(0,0,0,0.5)', display: 'flex', alignItems: 'center', justifyContent: 'center', zIndex: 1000 }}>
          <div className="card" style={{ width: '90%', maxWidth: '450px', padding: '20px' }}>
            <h2 style={{ fontSize: '1.2rem', margin: '0 0 12px' }}>
              {selectedTeam.leader_member_id ? `Transferir Liderança: ${selectedTeam.name}` : `Selecionar Líder: ${selectedTeam.name}`}
            </h2>
            <p style={{ fontSize: '0.85rem', color: 'var(--text-secondary)', marginBottom: '14px' }}>
              {selectedTeam.leader_member_id
                ? `Líder atual: ${selectedTeam.leader_name || 'Designado'}. Selecione o novo membro ativo que assumirá a liderança desta equipe.`
                : 'Esta equipe ainda não possui líder. Selecione o membro ativo que assumirá a liderança.'}
            </p>
            <form onSubmit={handleTransferLeadership}>
              <div style={{ marginBottom: '14px' }}>
                <label style={{ display: 'block', fontSize: '0.85rem', marginBottom: '4px', fontWeight: 600 }}>
                  {selectedTeam.leader_member_id ? 'Novo Líder' : 'Líder da Equipe'}
                </label>
                <select
                  required
                  value={newLeaderId}
                  onChange={(e) => setNewLeaderId(e.target.value)}
                  style={{ width: '100%', padding: '8px 10px', borderRadius: '6px', border: '1px solid var(--border-subtle)' }}
                >
                  <option value="">{selectedTeam.leader_member_id ? 'Selecione o novo líder...' : 'Selecione o líder...'}</option>
                  {availableMembers
                    .filter((am) => (am.member_id || am.id) !== selectedTeam.leader_member_id)
                    .map((am) => {
                      const mId = am.member_id || am.id;
                      return (
                        <option key={mId} value={mId}>
                          {am.display_name}
                        </option>
                      );
                    })}
                </select>
              </div>

              <div style={{ display: 'flex', justifyContent: 'flex-end', gap: '8px' }}>
                <button
                  type="button"
                  className="btn btn-secondary"
                  onClick={() => {
                    setIsTransferModalOpen(false);
                    setNewLeaderId('');
                  }}
                >
                  Cancelar
                </button>
                <button type="submit" className="btn btn-primary" disabled={!newLeaderId || isSubmitting}>
                  {isSubmitting
                    ? (selectedTeam.leader_member_id ? 'Transferindo...' : 'Salvando...')
                    : (selectedTeam.leader_member_id ? 'Confirmar Transferência' : 'Confirmar Líder')}
                </button>
              </div>
              {teamOpPending && (
                <div style={{ marginTop: '12px', paddingTop: '10px', borderTop: '1px solid var(--border-subtle)', display: 'flex', alignItems: 'center', justifyContent: 'space-between', gap: '8px' }}>
                  <span style={{ fontSize: '0.8rem', color: '#1e40af' }}>Aguarde a operação terminar.</span>
                  <button
                    type="button"
                    className="btn btn-secondary"
                    onClick={handleCancelTeamOpPending}
                    style={{ fontSize: '0.76rem', padding: '3px 10px', whiteSpace: 'nowrap' }}
                  >
                    Cancelar espera
                  </button>
                </div>
              )}
            </form>
          </div>
        </div>
      )}

      {/* Modal: Exclusão / Inativação de Função Técnica (Issue #152 — Exclusivo Admin) */}
      {isAdmin && roleActionModal && (
        <div className="modal-backdrop" style={{ position: 'fixed', inset: 0, background: 'rgba(0,0,0,0.5)', display: 'flex', alignItems: 'center', justifyContent: 'center', zIndex: 1000 }}>
          <div className="card" style={{ width: '90%', maxWidth: '460px', padding: '20px' }}>
            {roleActionModal.mode === 'confirm_delete' && (
              <>
                <h2 style={{ fontSize: '1.1rem', marginTop: 0, marginBottom: '10px', display: 'flex', alignItems: 'center', gap: '8px' }}>
                  <Trash2 size={18} color="#ef4444" /> Excluir função técnica
                </h2>
                <p style={{ fontSize: '0.85rem', color: 'var(--text-secondary)', marginBottom: '10px' }}>
                  Deseja excluir a função técnica <strong>{roleActionModal.roleName}</strong> do cadastro desta equipe?
                </p>
                <p style={{ fontSize: '0.82rem', color: 'var(--text-secondary)', marginBottom: '12px' }}>
                  Atenção: a exclusão também remove as aptidões dos membros para esta função e as escalas futuras canceladas desta função.
                </p>
                <label style={{ display: 'flex', alignItems: 'flex-start', gap: '8px', fontSize: '0.82rem', marginBottom: '16px', cursor: 'pointer' }}>
                  <input
                    type="checkbox"
                    checked={Boolean(roleActionModal.confirmFutureRemoval)}
                    onChange={(e) => setRoleActionModal((prev) => (prev ? { ...prev, confirmFutureRemoval: e.target.checked } : prev))}
                  />
                  <span>Remover de todas as escalas futuras substituídas (confirmação explícita)</span>
                </label>
                <div style={{ display: 'flex', justifyContent: 'flex-end', gap: '8px' }}>
                  <button
                    type="button"
                    className="btn btn-secondary"
                    disabled={isSubmitting}
                    onClick={() => setRoleActionModal(null)}
                  >
                    Cancelar
                  </button>
                  <button
                    type="button"
                    className="btn btn-primary"
                    disabled={isSubmitting}
                    onClick={() => handleConfirmDeleteRole()}
                    style={{ background: '#dc2626', borderColor: '#dc2626' }}
                  >
                    {isSubmitting ? 'Excluindo...' : 'Confirmar Exclusão'}
                  </button>
                </div>
              </>
            )}

            {roleActionModal.mode === 'confirm_future_removal' && (
              <>
                <h2 style={{ fontSize: '1.1rem', marginTop: 0, marginBottom: '10px', display: 'flex', alignItems: 'center', gap: '8px' }}>
                  <AlertCircle size={18} color="#d97706" /> Confirmar remoção de escalas futuras
                </h2>
                <p style={{ fontSize: '0.85rem', color: 'var(--text-secondary)', marginBottom: '10px' }}>
                  {roleActionModal.message}
                </p>
                <p style={{ fontSize: '0.85rem', marginBottom: '10px' }}>
                  Deseja remover a função <strong>{roleActionModal.roleName}</strong> de todas as escalas futuras substituídas e concluir a exclusão?
                </p>
                <p style={{ fontSize: '0.82rem', color: 'var(--text-secondary)', marginBottom: '16px' }}>
                  Atenção: a exclusão também remove as aptidões dos membros para esta função e as escalas futuras canceladas desta função.
                </p>
                <div style={{ display: 'flex', justifyContent: 'flex-end', gap: '8px' }}>
                  <button
                    type="button"
                    className="btn btn-secondary"
                    disabled={isSubmitting}
                    onClick={() => setRoleActionModal(null)}
                  >
                    Não, cancelar
                  </button>
                  <button
                    type="button"
                    className="btn btn-primary"
                    disabled={isSubmitting}
                    onClick={() => handleConfirmDeleteRole(true)}
                    style={{ background: '#dc2626', borderColor: '#dc2626' }}
                  >
                    {isSubmitting ? 'Excluindo...' : 'Sim, remover e excluir'}
                  </button>
                </div>
              </>
            )}

            {roleActionModal.mode === 'blocked_offer_inactivate' && (
              <>
                <h2 style={{ fontSize: '1.1rem', marginTop: 0, marginBottom: '10px', display: 'flex', alignItems: 'center', gap: '8px' }}>
                  <AlertCircle size={18} color="#dc2626" /> Exclusão bloqueada
                </h2>
                <p style={{ fontSize: '0.85rem', color: 'var(--text-secondary)', marginBottom: '10px' }}>
                  {roleActionModal.message}
                </p>
                <p style={{ fontSize: '0.83rem', marginBottom: '16px' }}>
                  Você pode inativar a função <strong>{roleActionModal.roleName}</strong> para removê-la das novas escolhas mantendo o histórico preservado.
                </p>
                <div style={{ display: 'flex', justifyContent: 'flex-end', gap: '8px' }}>
                  <button
                    type="button"
                    className="btn btn-secondary"
                    disabled={isSubmitting}
                    onClick={() => setRoleActionModal(null)}
                  >
                    Cancelar
                  </button>
                  <button
                    type="button"
                    className="btn btn-primary"
                    disabled={isSubmitting}
                    onClick={handleConfirmInactivateRole}
                  >
                    {isSubmitting ? 'Inativando...' : 'Inativar função'}
                  </button>
                </div>
              </>
            )}

            {roleActionModal.mode === 'conflict_retry' && (
              <>
                <h2 style={{ fontSize: '1.1rem', marginTop: 0, marginBottom: '10px', display: 'flex', alignItems: 'center', gap: '8px' }}>
                  <AlertCircle size={18} color="#d97706" /> Conflito de atualização
                </h2>
                <p style={{ fontSize: '0.85rem', color: 'var(--text-secondary)', marginBottom: '16px' }}>
                  {roleActionModal.message}
                </p>
                <div style={{ display: 'flex', justifyContent: 'flex-end', gap: '8px' }}>
                  <button
                    type="button"
                    className="btn btn-secondary"
                    disabled={isSubmitting}
                    onClick={() => setRoleActionModal(null)}
                  >
                    Cancelar
                  </button>
                  <button
                    type="button"
                    className="btn btn-primary"
                    disabled={isSubmitting}
                    onClick={() => handleConfirmDeleteRole(roleActionModal.confirmFutureRemoval)}
                  >
                    {isSubmitting ? 'Tentando novamente...' : 'Tentar novamente'}
                  </button>
                </div>
              </>
            )}

            {roleActionModal.mode === 'uncertain_retry' && (
              <>
                <h2 style={{ fontSize: '1.1rem', marginTop: 0, marginBottom: '10px', display: 'flex', alignItems: 'center', gap: '8px' }}>
                  <AlertCircle size={18} color="#d97706" /> Falha de comunicação
                </h2>
                <p style={{ fontSize: '0.85rem', color: 'var(--text-secondary)', marginBottom: '16px' }}>
                  {roleActionModal.message}
                </p>
                <div style={{ display: 'flex', justifyContent: 'flex-end', gap: '8px' }}>
                  <button
                    type="button"
                    className="btn btn-secondary"
                    disabled={isSubmitting}
                    onClick={() => setRoleActionModal(null)}
                  >
                    Cancelar
                  </button>
                  <button
                    type="button"
                    className="btn btn-primary"
                    disabled={isSubmitting}
                    onClick={() => (
                      roleActionModal.pendingAction === 'inactivate'
                        ? handleConfirmInactivateRole()
                        : handleConfirmDeleteRole(roleActionModal.confirmFutureRemoval)
                    )}
                  >
                    {isSubmitting ? 'Tentando novamente...' : 'Tentar novamente'}
                  </button>
                </div>
              </>
            )}

            {roleActionModal.mode === 'confirm_inactivate' && (
              <>
                <h2 style={{ fontSize: '1.1rem', marginTop: 0, marginBottom: '10px' }}>
                  Inativar função técnica
                </h2>
                <p style={{ fontSize: '0.85rem', color: 'var(--text-secondary)', marginBottom: '16px' }}>
                  A função <strong>{roleActionModal.roleName}</strong> deixará de aparecer nas novas escolhas e será mantida no histórico de eventos. Deseja continuar?
                </p>
                <div style={{ display: 'flex', justifyContent: 'flex-end', gap: '8px' }}>
                  <button
                    type="button"
                    className="btn btn-secondary"
                    disabled={isSubmitting}
                    onClick={() => setRoleActionModal(null)}
                  >
                    Cancelar
                  </button>
                  <button
                    type="button"
                    className="btn btn-primary"
                    disabled={isSubmitting}
                    onClick={handleConfirmInactivateRole}
                  >
                    {isSubmitting ? 'Inativando...' : 'Confirmar Inativação'}
                  </button>
                </div>
              </>
            )}

            {teamOpPending && (
              <div style={{ marginTop: '12px', paddingTop: '10px', borderTop: '1px solid var(--border-subtle)', display: 'flex', alignItems: 'center', justifyContent: 'space-between', gap: '8px' }}>
                <span style={{ fontSize: '0.8rem', color: '#1e40af' }}>Aguarde a operação terminar.</span>
                <button
                  type="button"
                  className="btn btn-secondary"
                  onClick={handleCancelTeamOpPending}
                  style={{ fontSize: '0.76rem', padding: '3px 10px', whiteSpace: 'nowrap' }}
                >
                  Cancelar espera
                </button>
              </div>
            )}
          </div>
        </div>
      )}

      {/* Modal: Gestão de Aptidões Técnicas (B2-02) */}
      {canManageSelectedTeam && selectedMemberForQuals && (
        <div className="modal-backdrop" style={{ position: 'fixed', inset: 0, background: 'rgba(0,0,0,0.5)', display: 'flex', alignItems: 'center', justifyContent: 'center', zIndex: 1000 }}>
          <div className="card" style={{ width: '90%', maxWidth: '500px', padding: '20px' }}>
            <div style={{ display: 'flex', alignItems: 'center', justifyContent: 'space-between', marginBottom: '12px' }}>
              <h2 style={{ fontSize: '1.15rem', margin: 0, display: 'flex', alignItems: 'center', gap: '8px' }}>
                <Award size={18} color="var(--primary, #2563eb)" /> Aptidões: {selectedMemberForQuals.display_name}
              </h2>
              <button
                type="button"
                className="btn btn-secondary"
                onClick={handleCloseQualsModal}
                style={{ fontSize: '0.75rem', padding: '2px 8px' }}
              >
                Fechar
              </button>
            </div>

            {teamOpPending && (
              <div style={{ marginBottom: '12px', padding: '8px 10px', borderRadius: '6px', background: '#eff6ff', border: '1px solid #93c5fd', display: 'flex', alignItems: 'center', justifyContent: 'space-between', gap: '8px' }}>
                <span style={{ fontSize: '0.8rem', color: '#1e40af' }}>Aguarde a operação terminar.</span>
                <button
                  type="button"
                  className="btn btn-secondary"
                  onClick={handleCancelTeamOpPending}
                  style={{ fontSize: '0.76rem', padding: '3px 10px', whiteSpace: 'nowrap' }}
                >
                  Cancelar espera
                </button>
              </div>
            )}

            <p style={{ fontSize: '0.82rem', color: 'var(--text-secondary)', marginBottom: '14px' }}>
              Habilitação e homologação de funções técnicas para atuação na equipe <strong>{selectedTeam?.name}</strong>.
            </p>

            {loadingQuals ? (
              <p style={{ fontSize: '0.85rem', color: 'var(--text-secondary)' }}>Carregando aptidões...</p>
            ) : teamRoles.length === 0 ? (
              <p style={{ fontSize: '0.82rem', color: 'var(--text-muted)' }}>Esta equipe ainda não possui funções técnicas cadastradas.</p>
            ) : (
              <div style={{ display: 'flex', flexDirection: 'column', gap: '8px', maxHeight: '300px', overflowY: 'auto' }}>
                {teamRoles.map((role) => {
                  const roleKey = role.id ?? role.team_role_id ?? role.role_id;
                  const isQualified = memberQuals.some((q) => (q.team_role_id ?? q.role_id) === roleKey && q.status === 'active');
                  return (
                    <div
                      key={roleKey}
                      style={{
                        display: 'flex',
                        alignItems: 'center',
                        justifyContent: 'space-between',
                        padding: '8px 12px',
                        background: isQualified ? 'var(--primary-surface, #eff6ff)' : 'var(--bg-surface)',
                        borderRadius: '6px',
                        border: isQualified ? '1px solid var(--primary, #2563eb)' : '1px solid var(--border-subtle)',
                      }}
                    >
                      <div>
                        <div style={{ display: 'flex', alignItems: 'center', gap: '8px' }}>
                          <strong style={{ fontSize: '0.85rem' }}>{role.name}</strong>
                          <span
                            style={{
                              fontSize: '0.7rem',
                              fontWeight: 600,
                              color: isQualified ? '#16a34a' : 'var(--text-muted)',
                            }}
                          >
                            {isQualified ? '● Habilitado' : '○ Não habilitado'}
                          </span>
                        </div>
                        {role.description && <p style={{ margin: '2px 0 0', fontSize: '0.75rem', color: 'var(--text-secondary)' }}>{role.description}</p>}
                      </div>

                      {isQualified ? (
                        <button
                          type="button"
                          className="btn btn-secondary"
                          onClick={() => handleRevokeQual(roleKey)}
                          disabled={isSubmitting}
                          style={{ fontSize: '0.72rem', padding: '3px 8px', color: '#ef4444' }}
                        >
                          Revogar
                        </button>
                      ) : (
                        <button
                          type="button"
                          className="btn btn-primary"
                          onClick={() => handleGrantQual(roleKey)}
                          disabled={isSubmitting}
                          style={{ fontSize: '0.72rem', padding: '3px 8px' }}
                        >
                          Conceder
                        </button>
                      )}
                    </div>
                  );
                })}
              </div>
            )}
          </div>
        </div>
      )}
    </div>
  );
}
