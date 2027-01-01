// Issue #31: guia Escala do planejamento, sobre um servidor simulado com o contrato da 038
import { describe, test } from 'node:test';
import assert from 'node:assert/strict';
import { act } from 'react-test-renderer';
import { createServer, openDevice, simulateBrowser, textOf, STEP_A, STEP_B } from './helpers/musicas-tela.js';
import { calculateEditionScaleConflicts } from '../src/utils/eventPlanningService.js';
import { removeEventParticipant } from '../src/utils/liturgicalCommandService.js';

const MUSICA = { id: 'team-musica', name: 'Equipe de Música', leaderId: 'marcos', status: 'active' };
const MIDIA = { id: 'team-midia', name: 'Mídia', leaderId: 'outra', status: 'active' };
const APOIO = '66666666-6666-4666-8666-666666666666';
const CANTOR = { id: 'role-canto', name: 'Canto' };

function rosterServer() {
  const server = createServer();
  server.items[0].designated_team_id = MUSICA.id;
  server.items.push({ ...server.items[1], id: APOIO, title: 'Transmissão', item_nature: 'parallel_support', designated_team_id: MIDIA.id });
  const people = [
    { member_id: 'ana', name: 'Ana', qualified_role_ids: [CANTOR.id] },
    { member_id: 'bia', name: 'Bia', qualified_role_ids: [] },
    { member_id: 'caio', name: 'Caio', qualified_role_ids: [CANTOR.id] },
  ];
  server.roster = [];
  server.rosterCalls = [];
  server.rosterReads = 0;
  server.conflictsOf = () => [];
  const base = server.client.rpc;
  const receipt = (p, action, entity, payload) => ({
    data: [{ command_id: p.p_command_id, action, church_id: p.p_church_id, result_entity_id: entity, result_payload: payload, created_at: '2027-01-01T12:00:00Z' }],
    error: null,
  });
  server.client.rpc = async (fn, p) => {
    if (fn === 'list_event_assignments') {
      server.rosterReads++;
      if (server.rosterFail === 'leitura') return { data: null, error: { message: 'Failed to fetch' } };
      return { data: [{ assignments: server.roster.map(a => ({ ...a, conflicts: server.conflictsOf(a) })) }], error: null };
    }
    if (fn === 'list_event_item_candidates') {
      if (server.rosterFail === 'equipe') return { data: null, error: { code: '42501', message: 'Apenas o líder desta equipe ou administrador pode montar a escala dela.' } };
      return { data: [{ roles: [CANTOR], candidates: people.map(x => ({ ...x, conflicts: server.conflictsOf(x) })) }], error: null };
    }
    if (fn === 'assign_event_participant') {
      server.rosterCalls.push({ fn, ...p });
      if (server.rosterFail === 'conflito') return { data: null, error: { code: 'P0020', message: 'Pessoa já escalada em horário ou atividade incompatível: "Transmissão"' } };
      if (server.rosterFail === 'sem chegar') throw new Error('Failed to fetch');
      const person = people.find(x => x.member_id === p.p_member_id);
      const row = {
        id: `asg-${server.rosterCalls.length}`, item_id: p.p_item_id, team_id: p.p_team_id, team_role_id: p.p_team_role_id,
        member_id: p.p_member_id, member_name: person.name, team_name: MUSICA.name, role_name: p.p_team_role_id ? CANTOR.name : null, status: 'active',
      };
      server.roster.push(row);
      if (server.rosterFail === 'resposta perdida') throw new Error('Failed to fetch');
      return receipt(p, fn, row.id, { assignment_id: row.id });
    }
    if (fn === 'remove_event_participant') {
      server.rosterCalls.push({ fn, ...p });
      server.roster = server.roster.filter(a => a.id !== p.p_assignment_id);
      return receipt(p, fn, p.p_assignment_id, { assignment_id: p.p_assignment_id, status: 'removed' });
    }
    return base(fn, p);
  };
  return server;
}

const row = (id, member, item = STEP_A, extra = {}) => ({
  id, item_id: item, team_id: MUSICA.id, member_id: member.toLowerCase(), member_name: member, team_name: MUSICA.name, status: 'active', ...extra,
});

async function openRoster(server, overrides = {}) {
  const s = await openDevice(server, { teams: [MUSICA, MIDIA], ...overrides });
  const byId = (id) => s.root.find(n => typeof n.type === 'string' && n.props.id === id);
  const go = (g) => act(async () => { byId(`tab-planning-${g}`).props.onClick(); });
  const item = (id) => s.root.find(n => n.type === 'section' && n.props['data-item-id'] === id);
  const byClass = (node, cls) => node.findAll(n => typeof n.type === 'string' && String(n.props.className || '').split(' ').includes(cls));
  const openModal = (id) => act(async () => { byClass(item(id), 'roster-add')[0].props.onClick(); });
  const pick = (member) => act(async () => { await s.root.find(n => n.type === 'button' && n.props['data-member-id'] === member).props.onClick(); });
  await go('escala');
  return { ...s, byId, go, item, byClass, openModal, pick };
}

const LEADER = { isAdmin: false, isLiturgyLeader: false, isTeamLeader: true, currentUser: { id: 'marcos', roles: [] } };
const MEMBER = { isAdmin: false, isLiturgyLeader: false, isTeamLeader: false, currentUser: { id: 'ana', roles: [] } };

describe('Issue #31: escala nominal da equipe', () => {
  simulateBrowser();

  test('CA01: escalar grava etapa, equipe, pessoa e função, e a janela continua aberta', async () => {
    const server = rosterServer();
    const s = await openRoster(server);
    await s.openModal(STEP_A);
    assert.equal(s.byId('select-roster-team').props.value, MUSICA.id, 'a equipe da etapa já vem escolhida');
    act(() => { s.byId('select-roster-role').props.onChange({ target: { value: CANTOR.id } }); });
    await s.pick('ana');
    const [call] = server.rosterCalls;
    assert.deepEqual([call.p_item_id, call.p_team_id, call.p_member_id, call.p_team_role_id], [STEP_A, MUSICA.id, 'ana', CANTOR.id]);
    assert.match(textOf(s.item(STEP_A)), /Ana.*Canto · Equipe de Música/);
    assert.match(textOf(s.byId('msg-roster-assign-done')), /Ana entrou na escala/);
    await s.pick('bia');
    assert.match(textOf(s.item(STEP_A)), /Bia/);
    assert.match(textOf(s.item(STEP_B)), /Ninguém escalado ainda/);
  });

  test('CA01: o líder só escala e retira na própria equipe; o líder do evento só vê', async () => {
    const server = rosterServer();
    server.roster = [row('a1', 'Ana'), row('a2', 'Davi', APOIO, { team_id: MIDIA.id, team_name: MIDIA.name })];
    const s = await openRoster(server, LEADER);
    await s.openModal(STEP_A);
    assert.doesNotMatch(textOf(s.byId('select-roster-team')), /Mídia/);
    assert.equal(s.byClass(s.item(STEP_A), 'roster-remove').length, 1);
    assert.equal(s.byClass(s.item(APOIO), 'roster-remove').length, 0);

    const v = await openRoster(server, { ...MEMBER, isLiturgyLeader: true });
    assert.match(textOf(v.item(APOIO)), /Davi/);
    assert.equal(v.byClass(v.root, 'roster-add').length, 0);
    assert.match(textOf(v.byId('section-roster')), /Quem escala é o líder de cada equipe/);
  });

  test('privacidade: quem não lidera não lê "ninguém escalado" do que não recebe', async () => {
    const server = rosterServer();
    server.roster = [row('a1', 'Ana')];
    const s = await openRoster(server, MEMBER);
    const text = textOf(s.byId('section-roster'));
    assert.match(text, /a sua participação/);
    assert.match(text, /Louvor/);
    assert.doesNotMatch(text, /Palavra|Ninguém escalado/);
    assert.equal(s.byClass(s.root, 'roster-add').length, 0);
  });

  test('CA04: aptas primeiro, sem aptidão ainda podem, e com conflito aparecem com o motivo e sem botão', async () => {
    const server = rosterServer();
    server.conflictsOf = (x) => (x.member_id === 'caio' ? ['"Transmissão", das 18:30 às 20:45 (liderança: Davi)'] : []);
    const s = await openRoster(server);
    await s.openModal(STEP_A);
    assert.match(textOf(s.byId('roster-group-aptas')), /Ana/);
    assert.match(textOf(s.byId('roster-group-outras')), /Bia/);
    const blocked = s.byId('roster-group-conflito');
    assert.match(textOf(blocked), /Caio.*Transmissão.*liderança: Davi/);
    assert.equal(blocked.findAllByType('button').length, 0);
    assert.match(textOf(s.byId('modal-roster')), /não confirma que ela pode/);
  });

  test('CA04: recusa do servidor mostra o motivo e não inclui ninguém', async () => {
    const server = rosterServer();
    const s = await openRoster(server);
    await s.openModal(STEP_A);
    server.rosterFail = 'conflito';
    await s.pick('ana');
    assert.match(textOf(s.byId('msg-roster-assign-error')), /incompatível: "Transmissão"/);
    assert.match(textOf(s.item(STEP_A)), /Ninguém escalado ainda/);
  });

  test('CA05: ao abrir Escala ou Publicar, a escala é relida e os conflitos novos aparecem', async () => {
    const server = rosterServer();
    server.roster = [row('a1', 'Ana')];
    const s = await openRoster(server);
    assert.equal(s.has('msg-roster-conflicts'), false);
    server.conflictsOf = () => ['"Transmissão", das 18:30 às 20:45 (liderança: Davi)'];
    await s.go('publicar');
    assert.match(textOf(s.byId('msg-publish-roster-conflicts')), /1 escala com conflito/);
    await s.go('escala');
    assert.match(textOf(s.item(STEP_A)), /Ana.*Conflito.*Davi/);
    assert.equal(server.rosterCalls.length, 0, 'nada é trocado sozinho');
  });

  test('retirar pede confirmação e só então chama o servidor', async () => {
    const server = rosterServer();
    server.roster = [row('a1', 'Ana')];
    const s = await openRoster(server);
    act(() => { s.byClass(s.item(STEP_A), 'roster-remove')[0].props.onClick(); });
    assert.equal(server.rosterCalls.length, 0);
    await act(async () => { await s.byClass(s.item(STEP_A), 'roster-confirm-remove')[0].props.onClick(); });
    assert.equal(server.rosterCalls[0].p_assignment_id, 'a1');
    assert.match(textOf(s.item(STEP_A)), /Ninguém escalado ainda/);
  });

  test('resposta perdida: vale o que o servidor mostra na releitura', async () => {
    const server = rosterServer();
    const s = await openRoster(server);
    await s.openModal(STEP_A);
    server.rosterFail = 'resposta perdida';
    await s.pick('ana');
    assert.match(textOf(s.byId('msg-roster-assign-done')), /Ana entrou/);
    server.rosterFail = 'sem chegar';
    await s.pick('bia');
    assert.match(textOf(s.byId('msg-roster-assign-error')), /não confirmou/);
    assert.doesNotMatch(textOf(s.item(STEP_A)), /Bia/);
  });

  test('falha ao ler avisa, mantém o que havia e permite tentar de novo', async () => {
    const server = rosterServer();
    server.roster = [row('a1', 'Ana')];
    const s = await openRoster(server);
    await s.go('culto');
    server.rosterFail = 'leitura';
    await s.go('escala');
    assert.match(textOf(s.byId('msg-roster-load-error')), /desatualizada/);
    assert.match(textOf(s.item(STEP_A)), /Ana/);
    server.rosterFail = null;
    await act(async () => { await s.byId('section-roster').findAll(n => n.type === 'button' && textOf(n) === 'Tentar de novo')[0].props.onClick(); });
    assert.equal(s.has('msg-roster-load-error'), false);

    server.rosterFail = 'equipe';
    await s.openModal(STEP_A);
    assert.match(textOf(s.byId('msg-roster-candidates-error')), /Apenas o líder desta equipe/);
  });

  test('programação publicada aceita escala; culto iniciado não', async () => {
    const server = rosterServer();
    server.event.program_status = 'published';
    const s = await openRoster(server);
    assert.ok(s.byClass(s.item(STEP_A), 'roster-add').length);
    server.event.status = 'in_progress';
    server.roster = [row('a1', 'Ana')];
    const t = await openRoster(server);
    assert.equal(t.byClass(t.root, 'roster-add').length + t.byClass(t.root, 'roster-remove').length, 0);
    assert.ok(t.has('msg-roster-locked'));
  });

  test('sinais do culto: escala antiga não conta, e a etapa não vira apoio da mesma equipe', () => {
    const event = {
      plannedStartAt: '2027-01-10T22:00:00Z', plannedEndAt: '2027-01-10T23:45:00Z',
      activities: [{ id: 'i1', title: 'Louvor', plannedDurationMinutes: 10 }],
      parallelServices: [{ id: 's1', name: 'Som', teamId: 't1' }],
    };
    const inStep = { id: 'a1', item_id: 'i1', team_id: 't1', member_id: 'm1', status: 'active' };
    const inSupport = { id: 'a2', item_id: 's1', team_id: 't1', member_id: 'm1', status: 'active' };
    assert.equal(calculateEditionScaleConflicts(event, [inStep, inSupport]).conflicts.length, 1);
    assert.equal(calculateEditionScaleConflicts(event, [inStep, { ...inSupport, status: 'replaced' }]).conflicts.length, 0);
  });

  test('retirar só é confirmado com o recibo da mesma escala', async () => {
    const reply = (assignmentId) => ({
      rpc: async (fn, p) => ({
        data: [{ command_id: p.p_command_id, action: fn, church_id: p.p_church_id, result_entity_id: 'a1', result_payload: { assignment_id: assignmentId }, created_at: '2027-01-01T12:00:00Z' }],
        error: null,
      }),
    });
    const call = (supabase) => removeEventParticipant({ supabase, churchId: 'c1', commandId: 'cmd', assignmentId: 'a1' });
    assert.equal((await call(reply('a1'))).status, 'SUCCESS');
    assert.equal((await call(reply('a2'))).status, 'UNCERTAIN');
  });
});
