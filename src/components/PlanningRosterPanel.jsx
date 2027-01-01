import React, { useEffect, useRef, useState } from 'react';
import { AlertTriangle, AlertCircle, Trash2, UserPlus } from 'lucide-react';
import { useApp } from '../context/AppContext';
import { isActiveAssignment } from '../utils/eventPlanningService';

const PENDING_ITEM_STATUSES = ['pending', 'pendente', 'Aguardando culto'];
const isPendingItem = (item) => PENDING_ITEM_STATUSES.includes(item.serverStatus || item.status || 'pending');
const isActiveTeam = (team) => !team.status || team.status === 'active';

function ErrorNotice({ id, children }) {
  return (
    <div id={id} className="error-banner" role="alert">
      <AlertCircle size={16} style={{ flexShrink: 0 }} />
      <span>{children}</span>
    </div>
  );
}

/** Falha ao ler a escala, com nova tentativa. Usado em todas as guias que dependem dela. */
export function RosterLoadError({ id, event }) {
  const { loadEventAssignments } = useApp();
  if (event?.assignmentsStatus !== 'error') return null;
  return (
    <div style={{ marginBottom: '12px' }}>
      <ErrorNotice id={id}>Não foi possível carregar a escala: {event.assignmentsError}</ErrorNotice>
      <button type="button" className="btn btn-sm btn-secondary" onClick={() => loadEventAssignments(event.id)}>Tentar de novo</button>
    </div>
  );
}

function PersonOption({ person, note, blocked, busy, onPick }) {
  return (
    <li className={`roster-option ${blocked ? 'blocked' : ''}`}>
      <div>
        <strong>{person.name}</strong>
        {note && <div className="roster-option-note">{note}</div>}
      </div>
      {!blocked && (
        <button
          type="button"
          className="btn btn-sm btn-primary roster-pick"
          data-member-id={person.member_id}
          aria-label={`Escalar ${person.name}`}
          disabled={busy}
          onClick={onPick}
        >
          Escalar
        </button>
      )}
    </li>
  );
}

/** Janela para escolher quem entra em uma etapa ou apoio. Continua aberta para escalar várias pessoas. */
function AssignModal({ item, teams, initialTeamId, assigned, disabled, onClose }) {
  const { loadEventItemCandidates, assignPersonToEventItem } = useApp();
  const [teamId, setTeamId] = useState(initialTeamId);
  const [roleId, setRoleId] = useState('');
  const [roles, setRoles] = useState([]);
  const [list, setList] = useState(null); // { teamId, candidates }
  const [loadError, setLoadError] = useState('');
  const [error, setError] = useState('');
  const [done, setDone] = useState('');
  const [busy, setBusy] = useState(false);
  const seqRef = useRef(0);
  const dialogRef = useRef(null);

  const load = async (team) => {
    const seq = ++seqRef.current;
    setList(null);
    setLoadError('');
    const res = await loadEventItemCandidates(item.id, team);
    if (seqRef.current !== seq) return;
    if (res.success) {
      setRoles(res.roles);
      setList({ teamId: team, candidates: res.candidates });
    } else setLoadError(res.error);
  };

  useEffect(() => {
    if (teamId) load(teamId);
    return () => { seqRef.current++; };
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [teamId, item.id]);

  useEffect(() => {
    dialogRef.current?.focus();
  }, []);

  const pick = async (person) => {
    setBusy(true);
    setList(null);
    setError('');
    setDone('');
    const res = await assignPersonToEventItem({
      itemId: item.id, teamId, memberId: person.member_id, teamRoleId: roleId || null,
    });
    if (res.success) setDone(`${person.name} entrou na escala.`);
    else setError(res.error);
    await load(teamId);
    setBusy(false);
    // O botão usado sai da lista: devolver o foco à janela, para o teclado continuar nela
    dialogRef.current?.focus();
  };

  const current = list?.teamId === teamId ? list : null;
  const assignedIds = new Set(assigned.map(a => a.member_id));
  const people = (current?.candidates || []).filter(p => !assignedIds.has(p.member_id));
  const isApt = (p) => (roleId ? p.qualified_role_ids.includes(roleId) : p.qualified_role_ids.length > 0);
  const free = people.filter(p => p.conflicts.length === 0);
  const groups = [
    { key: 'aptas', title: roleId ? 'Com aptidão para esta função' : 'Com aptidão na equipe', list: free.filter(isApt) },
    { key: 'outras', title: roleId ? 'Na equipe, sem aptidão registrada para esta função' : 'Na equipe, sem aptidão registrada', list: free.filter(p => !isApt(p)) },
    { key: 'conflito', title: 'Já escaladas em horário ou atividade incompatível', list: people.filter(p => p.conflicts.length > 0), blocked: true },
  ].filter(g => g.list.length > 0);
  const name = item.title || item.name;

  return (
    <div className="modal-overlay" onKeyDown={e => { if (e.key === 'Escape' && !busy) onClose(); }}>
      <div ref={dialogRef} tabIndex={-1} id="modal-roster" className="modal-content" role="dialog" aria-modal="true" aria-labelledby="title-modal-roster" style={{ maxWidth: '520px' }}>
        <div className="modal-header">
          <h3 id="title-modal-roster" className="modal-title">Escalar em {name}</h3>
          <button type="button" className="close-btn" aria-label="Fechar" disabled={busy} onClick={onClose}>✕</button>
        </div>

        <div className="form-group">
          <label className="form-label" htmlFor="select-roster-team">Equipe:</label>
          <select
            id="select-roster-team"
            className="form-input"
            value={teamId}
            disabled={busy}
            onChange={e => { setTeamId(e.target.value); setRoles([]); setRoleId(''); setError(''); setDone(''); }}
          >
            <option value="">Escolha a equipe</option>
            {teams.map(t => <option key={t.id} value={t.id}>{t.name}</option>)}
          </select>
          {teams.length > 1 && <p className="roster-muted roster-hint">Troque a equipe para incluir mais de uma nesta escala. Quem já entrou continua.</p>}
        </div>

        {roles.length > 0 && (
          <div className="form-group">
            <label className="form-label" htmlFor="select-roster-role">Função (opcional):</label>
            <select id="select-roster-role" className="form-input" value={roleId} disabled={busy} onChange={e => setRoleId(e.target.value)}>
              <option value="">Sem função específica</option>
              {roles.map(r => <option key={r.id} value={r.id}>{r.name}</option>)}
            </select>
          </div>
        )}

        {error && <ErrorNotice id="msg-roster-assign-error">{error}</ErrorNotice>}
        <div role="status" id="msg-roster-assign-done" className="roster-done">{done}</div>

        {teamId && !current && !loadError && <p className="roster-muted">{busy ? 'Gravando a escala…' : 'Carregando pessoas da equipe…'}</p>}
        {loadError && (
          <>
            <ErrorNotice id="msg-roster-candidates-error">{loadError}</ErrorNotice>
            <button type="button" className="btn btn-sm btn-secondary" onClick={() => load(teamId)}>Tentar de novo</button>
          </>
        )}
        {current && people.length === 0 && (
          <p className="roster-muted">
            {current.candidates.length === 0
              ? 'Esta equipe não tem integrantes ativos. Inclua as pessoas na tela de Equipes.'
              : 'Todas as pessoas desta equipe já estão nesta escala.'}
          </p>
        )}
        {groups.map(g => (
          <section key={g.key} id={`roster-group-${g.key}`} className="roster-group">
            <h4>{g.title} ({g.list.length})</h4>
            <ul>
              {g.list.map(p => (
                <PersonOption
                  key={p.member_id}
                  person={p}
                  blocked={g.blocked}
                  note={g.blocked ? p.conflicts.join('; ') : null}
                  busy={busy || disabled}
                  onPick={() => pick(p)}
                />
              ))}
            </ul>
          </section>
        ))}

        <p className="roster-muted">
          A lista mostra só conflitos com outras escalas registradas aqui. Combine com a pessoa: estar na lista não confirma que ela pode.
        </p>
        <div style={{ display: 'flex', justifyContent: 'flex-end' }}>
          <button type="button" className="btn btn-secondary" disabled={busy} onClick={onClose}>Fechar</button>
        </div>
      </div>
    </div>
  );
}

/** Junta as escalas de uma etapa por equipe, em ordem alfabética. */
function groupByTeam(people, teams) {
  const groups = new Map();
  for (const a of people) {
    if (!groups.has(a.team_id)) {
      groups.set(a.team_id, { teamId: a.team_id, name: a.team_name || teams.find(t => t.id === a.team_id)?.name || 'Equipe não identificada', people: [] });
    }
    groups.get(a.team_id).people.push(a);
  }
  return [...groups.values()].sort((x, y) => x.name.localeCompare(y.name, 'pt-BR'));
}

/** Guia Escala do planejamento: pessoas de cada etapa e apoio (Issue #31). */
export default function PlanningRosterPanel({ event, disabled }) {
  const { teams, currentUser, isAdmin, isLiturgyLeader, isRemoteConfigured, removePersonFromEvent } = useApp();
  const [modal, setModal] = useState(null); // { itemId, teamId }
  const [confirmId, setConfirmId] = useState(null);
  const [removingId, setRemovingId] = useState(null);
  const [error, setError] = useState('');
  const openerRef = useRef(null);

  // O que estava aberto é do culto anterior
  useEffect(() => {
    setModal(null);
    setConfirmId(null);
    setError('');
  }, [event?.id]);

  if (!event) return null;

  const activeTeams = (teams || []).filter(isActiveTeam);
  const ledTeams = activeTeams.filter(t => t.leaderId && t.leaderId === currentUser?.id);
  const manageableTeams = isAdmin ? activeTeams : ledTeams;
  const seesAll = isAdmin || isLiturgyLeader || ledTeams.length > 0;
  const isScheduled = (event.serverStatus || event.status) === 'scheduled';
  const canChange = isRemoteConfigured && isScheduled && manageableTeams.length > 0;

  // Sem a resposta da consulta atual não há nomes nem conflitos na tela
  const isReady = !isRemoteConfigured || event.assignmentsStatus === 'ready';
  const active = (event.assignments || []).filter(isActiveAssignment);
  const items = [
    ...(event.activities || []).map(a => ({ ...a, responsibleId: a.responsibleMemberId })),
    ...(event.parallelServices || []).map(s => ({ ...s, isSupport: true, responsibleId: s.leaderId })),
  ]
    .map(item => ({ item, people: active.filter(a => a.item_id === item.id) }))
    // Quem não lidera recebe só parte da escala: dizer "ninguém escalado" nas demais etapas seria falso
    .filter(({ item, people }) => seesAll || people.length > 0 || (item.responsibleId && item.responsibleId === currentUser?.id));
  const general = active.filter(a => !a.item_id);
  const canAssign = (item) => canChange && item.persisted && isPendingItem(item);
  const withConflict = active.filter(a => a.conflicts?.length > 0);
  const modalItem = items.find(({ item }) => item.id === modal?.itemId);

  const remove = async (assignment) => {
    setRemovingId(assignment.id);
    setError('');
    const res = await removePersonFromEvent(assignment.id);
    setRemovingId(null);
    setConfirmId(null);
    if (!res.success) setError(res.error);
  };

  const closeModal = () => {
    const opener = openerRef.current;
    const itemId = modal?.itemId;
    setModal(null);
    // O botão que abriu pode ter saído da tela, ao entrar a primeira pessoa da equipe
    const target = opener?.isConnected ? opener : document.querySelector?.(`[data-item-id="${itemId}"] button`);
    target?.focus?.();
  };

  const openModal = (e, itemId, teamId) => {
    openerRef.current = e?.currentTarget;
    setModal({ itemId, teamId });
  };

  const renderPerson = (a, item) => {
    const canRemove = canChange && (!item || isPendingItem(item)) && manageableTeams.some(t => t.id === a.team_id);
    return (
      <li key={a.id} className="roster-person" data-assignment-id={a.id}>
        <div className="roster-person-row">
          <div>
            <strong>{a.member_name}</strong>
            {a.role_name && <div className="roster-muted">{a.role_name}</div>}
          </div>
          {canRemove && confirmId !== a.id && (
            <button
              type="button"
              className="btn btn-sm btn-secondary roster-remove"
              aria-label={`Retirar ${a.member_name} da escala`}
              disabled={disabled || Boolean(removingId)}
              onClick={() => { setConfirmId(a.id); setError(''); }}
            >
              <Trash2 size={13} /> Retirar
            </button>
          )}
        </div>
        {canRemove && confirmId === a.id && (
          <div className="roster-confirm">
            <span>Retirar {a.member_name} desta escala?</span>
            <button type="button" className="btn btn-sm btn-secondary" disabled={Boolean(removingId)} onClick={() => setConfirmId(null)}>Não</button>
            <button type="button" className="btn btn-sm btn-danger roster-confirm-remove" disabled={disabled || Boolean(removingId)} onClick={() => remove(a)}>
              {removingId === a.id ? 'Retirando…' : 'Sim, retirar'}
            </button>
          </div>
        )}
        {a.conflicts?.length > 0 && (
          <div className="roster-conflict">
            <AlertTriangle size={14} style={{ flexShrink: 0, marginTop: '2px' }} />
            <span>Conflito: também está em {a.conflicts.join('; ')}.</span>
          </div>
        )}
      </li>
    );
  };

  const renderTeams = (people, item) => groupByTeam(people, activeTeams).map(group => (
    <div key={group.teamId} className="roster-team" data-team-id={group.teamId}>
      <div className="roster-person-row">
        <h4>{group.name}</h4>
        {item && canAssign(item) && manageableTeams.some(t => t.id === group.teamId) && (
          <button
            type="button"
            className="btn btn-sm btn-secondary roster-add-person"
            aria-label={`Escalar pessoa de ${group.name} em ${item.title || item.name}`}
            disabled={disabled}
            onClick={e => openModal(e, item.id, group.teamId)}
          >
            <UserPlus size={14} /> Escalar pessoa
          </button>
        )}
      </div>
      <ul>{group.people.map(a => renderPerson(a, item))}</ul>
    </div>
  ));

  // Equipes que a pessoa pode escalar e que ainda não têm ninguém na etapa
  const renderAddTeam = (item, people) => {
    const missing = manageableTeams.filter(t => !people.some(a => a.team_id === t.id));
    if (!canAssign(item) || missing.length === 0) return null;
    const label = isReady && people.length === 0 ? 'Escalar equipe' : 'Adicionar equipe';
    const designatedTeamId = item.responsibleTeamId || item.teamId;
    const suggested = missing.find(t => t.id === designatedTeamId) || (missing.length === 1 ? missing[0] : null);
    return (
      <button
        type="button"
        className="btn btn-sm btn-primary roster-add"
        aria-label={`${label} em ${item.title || item.name}`}
        disabled={disabled}
        onClick={e => openModal(e, item.id, suggested?.id || '')}
      >
        <UserPlus size={14} /> {label}
      </button>
    );
  };

  return (
    <div className="card" id="section-roster">
      <h2 style={{ fontSize: '18px', fontWeight: 700, margin: '0 0 4px 0' }}>Escala deste culto</h2>
      <p className="roster-muted" style={{ marginBottom: '16px' }}>
        {seesAll
          ? 'Quem foi escalado em cada etapa e apoio. Estar na escala não confirma presença.'
          : 'Aqui aparecem a sua participação e as pessoas das etapas pelas quais você responde.'}
      </p>

      {!isRemoteConfigured && <p className="roster-muted">A escala por pessoa só funciona com a igreja conectada ao servidor.</p>}
      {isRemoteConfigured && !isScheduled && (
        <p id="msg-roster-locked" className="roster-muted">A escala só pode ser mudada por aqui antes de o culto começar.</p>
      )}
      {isRemoteConfigured && isScheduled && isLiturgyLeader && !canChange && (
        <p className="roster-muted">Quem escala é o líder de cada equipe ou a administração.</p>
      )}
      <RosterLoadError id="msg-roster-load-error" event={event} />
      {error && <ErrorNotice id="msg-roster-error">{error}</ErrorNotice>}
      {withConflict.length > 0 && (
        <div id="msg-roster-conflicts" className="roster-conflict" style={{ marginBottom: '12px' }}>
          <AlertTriangle size={16} style={{ flexShrink: 0 }} />
          <span>
            {withConflict.length === 1 ? 'Há 1 escala com conflito' : `Há ${withConflict.length} escalas com conflito`}, marcadas abaixo.
            {' '}Ninguém é trocado automaticamente: combine o ajuste com a liderança indicada.
          </span>
        </div>
      )}

      {event.assignmentsStatus === 'loading' && <p className="roster-muted">Carregando a escala…</p>}
      {items.length === 0 && general.length === 0 && isReady && (
        <p id="msg-roster-empty" className="roster-muted">
          {seesAll ? 'Cadastre primeiro as etapas ou os apoios deste culto.' : 'Você não está na escala deste culto.'}
        </p>
      )}

      <div className="roster-items">
        {items.map(({ item, people }) => (
          <section key={item.id} className="roster-item" data-item-id={item.id}>
            <div className="roster-person-row">
              <h3>
                {item.title || item.name}
                {item.isSupport && <span className="badge badge-secondary" style={{ fontSize: '11px', marginLeft: '8px' }}>Apoio</span>}
              </h3>
              {renderAddTeam(item, people)}
            </div>
            {people.length > 0
              ? renderTeams(people, item)
              : isReady && <p className="roster-muted">Ninguém escalado ainda.</p>}
          </section>
        ))}
        {general.length > 0 && (
          <section className="roster-item">
            <h3>Sem etapa definida</h3>
            {renderTeams(general, null)}
          </section>
        )}
      </div>

      {canChange && modalItem && (
        <AssignModal
          key={modalItem.item.id}
          item={modalItem.item}
          teams={manageableTeams}
          initialTeamId={modal.teamId}
          assigned={modalItem.people}
          disabled={disabled}
          onClose={closeModal}
        />
      )}

      <style>{`
        #section-roster ul, #modal-roster ul { list-style: none; margin: 0; padding: 0; }
        .roster-muted { font-size: 13px; color: var(--text-secondary); margin: 0 0 8px 0; }
        .roster-items { display: flex; flex-direction: column; gap: 12px; }
        .roster-item { padding: 14px; border: 1px solid var(--border-subtle); border-radius: var(--radius-md); background: var(--bg-surface); }
        .roster-item h3 { font-size: 15px; font-weight: 700; margin: 0; }
        .roster-item > .roster-muted { margin: 8px 0 0 0; }
        .roster-person { padding: 10px 0; border-top: 1px solid var(--border-subtle); }
        .roster-team { margin-top: 12px; padding-top: 10px; border-top: 1px solid var(--border-subtle); }
        .roster-team h4 { font-size: 13px; font-weight: 700; margin: 0; color: var(--text-secondary); }
        .roster-team ul { margin-top: 8px !important; }
        .roster-hint { margin: 6px 0 0 0; }
        .roster-person .roster-muted { margin: 0; }
        .roster-person-row { display: flex; justify-content: space-between; align-items: center; gap: 12px; }
        .roster-person-row .btn, .roster-option .btn { min-height: 40px; flex-shrink: 0; }
        .roster-confirm { display: flex; align-items: center; flex-wrap: wrap; gap: 8px; margin-top: 8px; font-size: 13px; }
        .roster-confirm span { flex: 1 1 160px; }
        .roster-confirm .btn { min-height: 40px; }
        .roster-conflict { display: flex; gap: 8px; margin-top: 8px; padding: 8px 10px; font-size: 12px; line-height: 1.4;
          color: #92400e; background: #fffbeb; border: 1px solid #fde68a; border-radius: var(--radius-sm); }
        #modal-roster:focus { outline: none; }
        .roster-group { margin-bottom: 14px; }
        .roster-group h4 { font-size: 13px; font-weight: 700; margin: 0 0 4px 0; color: var(--text-secondary); }
        .roster-option { display: flex; justify-content: space-between; align-items: center; gap: 12px; padding: 8px 0; border-top: 1px solid var(--border-subtle); }
        .roster-option.blocked strong { color: var(--text-secondary); }
        .roster-option-note { font-size: 12px; color: var(--text-secondary); line-height: 1.4; }
        .roster-done { font-size: 13px; font-weight: 600; color: var(--text-secondary); }
        .roster-done:not(:empty) { margin-bottom: 12px; }
      `}</style>
    </div>
  );
}
