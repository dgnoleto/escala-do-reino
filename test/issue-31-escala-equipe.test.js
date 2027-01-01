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
  const receipts = new Map(); // como no servidor: o mesmo comando devolve o mesmo recibo
  server.conflictsOf = () => [];
  const base = server.client.rpc;
  const receipt = (p, action, entity, payload) => ({
    data: [{ command_id: p.p_command_id, action, church_id: p.p_church_id, result_entity_id: entity, result_payload: payload, created_at: '2027-01-01T12:00:00Z' }],
    error: null,
  });
  server.client.rpc = async (fn, p) => {
    if (fn === 'list_event_assignments') {
      if (server.hold) await server.hold;
      if (server.rosterFail === 'leitura') return { data: null, error: { message: 'Failed to fetch' } };
      return { data: [{ assignments: (server.hidden ? [] : server.roster).map(a => ({ ...a, conflicts: server.conflictsOf(a) })) }], error: null };
    }
    if (fn === 'list_event_item_candidates') {
      if (server.rosterFail === 'equipe') return { data: null, error: { code: '42501', message: 'Apenas o líder desta equipe ou administrador pode montar a escala dela.' } };
      return { data: [{ roles: [CANTOR], candidates: people.map(x => ({ ...x, conflicts: server.conflictsOf(x) })) }], error: null };
    }
    if (fn === 'assign_event_participant') {
      server.rosterCalls.push({ fn, ...p });
      if (server.rosterFail === 'conflito') return { data: null, error: { code: 'P0020', message: 'Pessoa já escalada em horário ou atividade incompatível: "Transmissão"' } };
      if (server.rosterFail === 'sem chegar') { server.onLost?.(); throw new Error('Failed to fetch'); }
      if (receipts.has(p.p_command_id) && server.rosterFail === 'nenhuma resposta') throw new Error('Failed to fetch');
      if (receipts.has(p.p_command_id)) return receipts.get(p.p_command_id);
      const person = people.find(x => x.member_id === p.p_member_id);
      const row = {
        id: `asg-${server.rosterCalls.length}`, item_id: p.p_item_id, team_id: p.p_team_id, team_role_id: p.p_team_role_id,
        member_id: p.p_member_id, member_name: person.name, team_name: [MUSICA, MIDIA].find(t => t.id === p.p_team_id).name, role_name: p.p_team_role_id ? CANTOR.name : null, status: 'active',
      };
      server.roster.push(row);
      receipts.set(p.p_command_id, receipt(p, fn, row.id, { assignment_id: row.id }));
      if (['resposta perdida', 'nenhuma resposta'].includes(server.rosterFail)) throw new Error('Failed to fetch');
      return receipts.get(p.p_command_id);
    }
    if (fn === 'remove_event_participant') {
      server.rosterCalls.push({ fn, ...p });
      if (server.rosterFail === 'retirada sem chegar') { server.onLost?.(); throw new Error('Failed to fetch'); }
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
  return { ...s, drawn: s.ref.drawn, byId, go, item, byClass, openModal, pick };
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
    assert.match(textOf(s.item(STEP_A)), /Equipe de Música.*Ana.*Canto/);
    assert.match(textOf(s.byId('msg-roster-assign-done')), /Ana entrou na escala/);
    await s.pick('bia');
    assert.match(textOf(s.item(STEP_A)), /Bia/);
    assert.match(textOf(s.item(STEP_B)), /Ninguém escalado ainda/);
  });

  test('CA01: o líder só escala e retira na própria equipe; o líder do evento só vê', async () => {
    const server = rosterServer();
    server.roster = [row('a1', 'Ana'), row('a2', 'Davi', APOIO, { team_id: MIDIA.id, team_name: MIDIA.name })];
    const s = await openRoster(server, LEADER);
    assert.equal(s.byClass(s.item(STEP_A), 'roster-add').length, 0, 'a única equipe dele já está na etapa');
    await act(async () => { s.byClass(s.item(STEP_A), 'roster-add-person')[0].props.onClick(); });
    assert.doesNotMatch(textOf(s.byId('select-roster-team')), /Mídia/);
    assert.equal(s.byClass(s.item(STEP_A), 'roster-remove').length, 1);
    assert.equal(s.byClass(s.item(APOIO), 'roster-remove').length + s.byClass(s.item(APOIO), 'roster-add-person').length, 0);

    const v = await openRoster(server, { ...MEMBER, isLiturgyLeader: true });
    assert.match(textOf(v.item(APOIO)), /Davi/);
    assert.equal(v.byClass(v.root, 'roster-add').length + v.byClass(v.root, 'roster-add-person').length, 0);
    assert.match(textOf(v.byId('section-roster')), /Quem escala é o líder de cada equipe/);
  });

  test('mais de uma equipe na mesma etapa: um bloco por equipe, com botão próprio e o de adicionar', async () => {
    const server = rosterServer();
    const s = await openRoster(server);
    const teamsOf = (id) => s.byClass(s.item(id), 'roster-team').map(n => n.props['data-team-id']);
    const add = () => s.byClass(s.item(STEP_A), 'roster-add');
    assert.match(textOf(add()[0]), /Escalar equipe/);
    await s.openModal(STEP_A);
    await s.pick('ana');
    act(() => { s.byId('modal-roster').findAll(n => n.type === 'button' && n.props.className === 'close-btn')[0].props.onClick(); });

    assert.match(textOf(add()[0]), /Adicionar equipe/);
    await s.openModal(STEP_A);
    assert.equal(s.byId('select-roster-team').props.value, MIDIA.id, 'sugere a equipe que falta');
    await s.pick('bia');
    act(() => { s.byId('modal-roster').findAll(n => n.type === 'button' && n.props.className === 'close-btn')[0].props.onClick(); });

    assert.deepEqual(server.roster.map(a => [a.member_id, a.team_id]), [['ana', MUSICA.id], ['bia', MIDIA.id]]);
    assert.deepEqual(teamsOf(STEP_A), [MUSICA.id, MIDIA.id]);
    const [musica, midia] = s.byClass(s.item(STEP_A), 'roster-team');
    assert.match(textOf(musica), /Equipe de Música.*Ana/);
    assert.doesNotMatch(textOf(musica), /Bia/);
    assert.match(textOf(midia), /Mídia.*Bia/);
    assert.equal(add().length, 0, 'todas as equipes já estão na etapa');

    await act(async () => { s.byClass(midia, 'roster-add-person')[0].props.onClick(); });
    assert.equal(s.byId('select-roster-team').props.value, MIDIA.id, 'o botão do bloco abre na equipe dele');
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

  test('resposta perdida: o mesmo comando é repetido e só o recibo confirma', async () => {
    const server = rosterServer();
    const s = await openRoster(server);
    await s.openModal(STEP_A);
    server.rosterFail = 'resposta perdida';
    await s.pick('ana');
    assert.match(textOf(s.byId('msg-roster-assign-done')), /Ana entrou/);
    assert.equal(server.roster.length, 1, 'repetir não duplica');
    assert.equal(new Set(server.rosterCalls.map(c => c.p_command_id)).size, 1);
  });

  test('resposta perdida: a mesma pessoa escalada por outro líder em outra função não confirma o pedido', async () => {
    const server = rosterServer();
    const s = await openRoster(server);
    await s.openModal(STEP_A);
    act(() => { s.byId('select-roster-role').props.onChange({ target: { value: CANTOR.id } }); });
    server.rosterFail = 'sem chegar';
    server.onLost = () => { server.roster = [row('outro', 'Ana', STEP_A, { team_role_id: 'role-violao', role_name: 'Violão' })]; };
    await s.pick('ana');
    assert.match(textOf(s.byId('msg-roster-assign-error')), /Não foi possível confirmar/);
    assert.equal(textOf(s.byId('msg-roster-assign-done')), '');
  });

  test('sem confirmação, tentar de novo usa o mesmo comando; depois de retirar, é um comando novo', async () => {
    const server = rosterServer();
    const s = await openRoster(server);
    await s.openModal(STEP_A);
    server.rosterFail = 'sem chegar';
    await s.pick('ana');
    server.rosterFail = null;
    await s.pick('ana');
    const ids = () => server.rosterCalls.filter(c => c.fn === 'assign_event_participant').map(c => c.p_command_id);
    assert.equal(new Set(ids()).size, 1);
    assert.match(textOf(s.byId('msg-roster-assign-done')), /Ana entrou/);
    act(() => { s.byClass(s.item(STEP_A), 'roster-remove')[0].props.onClick(); });
    await act(async () => { await s.byClass(s.item(STEP_A), 'roster-confirm-remove')[0].props.onClick(); });
    await s.pick('ana');
    assert.equal(new Set(ids()).size, 2);
    assert.match(textOf(s.item(STEP_A)), /Ana/);
  });

  test('inclusão gravada sem resposta: retirar outra pessoa não troca o comando dela', async () => {
    const server = rosterServer();
    server.roster = [row('b1', 'Bia')];
    const s = await openRoster(server);
    const remove = async (id) => {
      const person = () => s.root.find(n => n.type === 'li' && n.props['data-assignment-id'] === id);
      act(() => { s.byClass(person(), 'roster-remove')[0].props.onClick(); });
      await act(async () => { await s.byClass(person(), 'roster-confirm-remove')[0].props.onClick(); });
    };
    const ids = () => new Set(server.rosterCalls.filter(c => c.p_member_id === 'ana').map(c => c.p_command_id)).size;
    await s.openModal(STEP_A);
    server.rosterFail = 'nenhuma resposta';
    await s.pick('ana');
    assert.match(textOf(s.byId('msg-roster-assign-error')), /Não foi possível confirmar/);
    server.rosterFail = null;
    await remove('b1');
    // Outra sessão retira a Ana: a nova tentativa recebe o recibo antigo e não a escala outra vez
    const saved = server.roster;
    server.roster = [];
    await s.go('culto');
    await s.go('escala');
    await s.pick('ana');
    assert.equal(ids(), 1);
    assert.deepEqual(server.roster, []);
    assert.match(textOf(s.byId('msg-roster-assign-error')), /a escala mudou depois/);

    // Já quem retira a própria Ana e a escolhe de novo faz uma inclusão nova
    server.roster = saved;
    server.rosterFail = 'nenhuma resposta';
    await s.go('culto');
    server.roster = [];
    await s.go('escala');
    await s.pick('ana');
    server.rosterFail = null;
    await remove(server.roster[0].id);
    await s.pick('ana');
    assert.equal(ids(), 3);
    assert.match(textOf(s.byId('msg-roster-assign-done')), /Ana entrou/);
    assert.equal(server.roster.length, 1);
  });

  test('inclusão gravada sem resposta e substituída por outra pessoa: a tela não anuncia a original', async () => {
    const server = rosterServer();
    const s = await openRoster(server);
    await s.openModal(STEP_A);
    server.rosterFail = 'nenhuma resposta';
    await s.pick('ana');
    server.rosterFail = null;
    server.roster = [{ ...server.roster[0], status: 'replaced' }, row('b1', 'Bia')];
    await s.go('culto');
    await s.go('escala');
    await s.pick('ana');
    assert.match(textOf(s.byId('msg-roster-assign-error')), /a escala mudou depois/);
    assert.equal(textOf(s.byId('msg-roster-assign-done')), '');
    assert.doesNotMatch(textOf(s.item(STEP_A)), /Ana/);
  });

  test('retirada sem resposta e liderança perdida: a pessoa sumir da lista não confirma', async () => {
    const server = rosterServer();
    server.roster = [row('a1', 'Ana')];
    const s = await openRoster(server);
    act(() => { s.byClass(s.item(STEP_A), 'roster-remove')[0].props.onClick(); });
    server.rosterFail = 'retirada sem chegar';
    server.onLost = () => { server.hidden = true; };
    await act(async () => { await s.byClass(s.item(STEP_A), 'roster-confirm-remove')[0].props.onClick(); });
    assert.match(textOf(s.byId('msg-roster-error')), /Não foi possível confirmar/);
    assert.equal(server.roster.length, 1);
  });

  test('sem a resposta da consulta atual, nenhum nome ou conflito aparece', async () => {
    const server = rosterServer();
    server.roster = [row('a1', 'Ana')];
    server.conflictsOf = () => ['"Transmissão" (liderança: Davi)'];
    const s = await openRoster(server, LEADER);
    assert.match(textOf(s.root), /Ana.*Davi/);
    for (const guide of ['servicos', 'publicar', 'escala']) {
      await s.go('culto');
      let release;
      server.hold = new Promise(ok => { release = ok; });
      s.drawn.length = 0;
      await s.go(guide);
      assert.ok(s.drawn.length > 1);
      for (const text of s.drawn) assert.doesNotMatch(text, /Ana|Davi|com conflito|Ninguém escalado/, `primeiro desenho de ${guide}`);
      assert.doesNotMatch(textOf(s.root), /Ana|Davi|com conflito|Ninguém escalado/, `pendente em ${guide}`);
      server.hold = null;
      server.rosterFail = 'leitura';
      await act(async () => { release(); });
      assert.doesNotMatch(textOf(s.root), /Ana|Davi|com conflito|Ninguém escalado/, `falha em ${guide}`);
      assert.match(textOf(s.byId(`panel-planning-${guide}`)), /Não foi possível carregar a escala.*Tentar de novo/);
      server.rosterFail = null;
    }
    assert.match(textOf(s.byId('msg-roster-load-error')), /Não foi possível carregar/);
    assert.ok(s.byId('select-current-event'));
    await act(async () => { await s.byId('section-roster').findAll(n => n.type === 'button' && textOf(n) === 'Tentar de novo')[0].props.onClick(); });
    assert.match(textOf(s.item(STEP_A)), /Ana.*Davi/);

    server.rosterFail = 'equipe';
    await act(async () => { s.byClass(s.item(STEP_A), 'roster-add-person')[0].props.onClick(); });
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
