// Issue #87: quem pode ler a programação do culto e o que a tela mostra a quem não pode
import { describe, test } from 'node:test';
import assert from 'node:assert/strict';
import { act } from 'react-test-renderer';
import { createServer, openDevice, simulateBrowser, textOf } from './helpers/musicas-tela.js';
import { mountHome } from './helpers/home-tela.js';

describe('Issue #87 — tela de Planejamento', () => {
  simulateBrowser();
  const denied = { code: '42501', message: 'Permissão insuficiente para visualizar a programação deste evento.', details: 'EVENT_PROGRAM_READ_DENIED' };
  const withProgram = (server, answer) => {
    const { rpc } = server.client;
    server.client.rpc = async (fn, p) => (fn === 'get_event_program' ? answer() ?? rpc(fn, p) : rpc(fn, p));
    return server;
  };

  test('sem acesso: aviso neutro, sem falha, sem etapas vazias e com o seletor de culto', async () => {
    const device = await openDevice(withProgram(createServer(), () => ({ data: null, error: denied })));
    assert.match(textOf(device.root.findByProps({ id: 'notice-program-access-denied' })), /líderes de equipe, os responsáveis pelas etapas e as pessoas escaladas/);
    assert.equal(device.has('banner-program-load-error'), false);
    assert.equal(device.has('tab-planning-etapas'), false);
    assert.equal(device.has('badge-program-status'), false);
    assert.equal(device.root.findByProps({ id: 'panel-planning-etapas' }).props.hidden, true);
    assert.equal(device.root.findByProps({ id: 'panel-planning-culto' }).props.hidden, false);
    assert.equal(device.has('select-current-event'), true);
  });

  test('falha de verdade continua aparecendo como falha, com a opção de recarregar', async () => {
    const device = await openDevice(withProgram(createServer(), () => ({ data: null, error: { message: 'Failed to fetch' } })));
    assert.equal(device.has('banner-program-load-error'), true);
    assert.equal(device.has('btn-retry-load-program'), true);
    assert.equal(device.has('notice-program-access-denied'), false);
  });

  test('42501 sem o marcador da RPC é falha do servidor, não falta de acesso', async () => {
    const infra = { code: '42501', message: 'permission denied for function get_event_program', details: null };
    const device = await openDevice(withProgram(createServer(), () => ({ data: null, error: infra })));
    assert.equal(device.has('notice-program-access-denied'), false);
    assert.match(textOf(device.root.findByProps({ id: 'banner-program-load-error' })), /servidor recusou a leitura/);
    assert.equal(device.has('btn-retry-load-program'), true);
  });

  // Dois cultos abertos na mesma sessão; volta ao primeiro com a resposta que o servidor der agora
  const reopenFirst = async (device, setAnswer, answer) => {
    const first = device.ref.app.event.id;
    const other = '66666666-6666-4666-8666-666666666666';
    await act(async () => {
      device.ref.app.setEvents(prev => [...prev, { ...prev[0], id: other, title: 'Outro culto' }]);
    });
    await act(async () => { device.ref.app.selectEvent(other); });
    assert.equal(device.ref.app.event.id, other);
    setAnswer(answer);
    await act(async () => { device.ref.app.selectEvent(first); });
    assert.equal(device.ref.app.event.id, first);
  };

  test('perdeu o papel na mesma sessão: voltar ao culto não mostra a programação guardada', async () => {
    let answer = null;
    const device = await openDevice(withProgram(createServer(), () => answer));
    assert.equal(device.ref.app.event.activities.length, 2);
    await reopenFirst(device, a => { answer = a; }, { data: null, error: denied });
    assert.equal(device.has('notice-program-access-denied'), true);
    assert.deepEqual(device.ref.app.event.activities, []);
    assert.doesNotMatch(textOf(device.root), /Louvor/);
    assert.equal(device.has('select-current-event'), true);
  });

  test('enquanto o servidor não confirma, ou se a releitura falha, os detalhes ficam ocultos', async () => {
    let answer = null;
    let release;
    const device = await openDevice(withProgram(createServer(), () => answer));
    await reopenFirst(device, a => { answer = a; }, new Promise(resolve => { release = resolve; }));
    assert.equal(device.has('notice-program-checking'), true);
    assert.equal(device.has('tab-planning-etapas'), false);
    assert.equal(device.root.findByProps({ id: 'panel-planning-etapas' }).props.hidden, true);
    await act(async () => { release({ data: null, error: { message: 'Failed to fetch' } }); });
    assert.equal(device.has('banner-program-load-error'), true);
    assert.equal(device.has('tab-planning-etapas'), false);
    answer = null;
    await act(async () => { device.root.findByProps({ id: 'btn-retry-load-program' }).props.onClick(); });
    assert.equal(device.has('tab-planning-etapas'), true);
    assert.equal(device.ref.app.event.activities.length, 2);
  });

  test('sem a lista de membros, os responsáveis aparecem pelo nome que vem na programação', async () => {
    const who = { nominal_leader_member_id: '77777777-7777-4777-8777-777777777777', nominal_leader_name: 'Gilbson' };
    const server = createServer();
    Object.assign(server.items[0], who);
    server.items.push({
      ...server.items[1], ...who, id: '88888888-8888-4888-8888-888888888888', title: 'Transmissão', item_nature: 'parallel_support',
    });
    const device = await openDevice(server);
    act(() => { device.ref.app.setMembers([]); });
    assert.equal(textOf(device.root.findByProps({ className: 'planning-act-meta' })), 'Direção no altar: Gilbson');
    assert.equal(textOf(device.root.findByProps({ className: 'parallel-service-leader' })), 'Responsável: Gilbson');
  });

  for (const late of ['antes', 'depois']) {
    test(`três consultas do mesmo culto: a primeira resposta, chegando ${late} da vigente, não vale`, async () => {
      const device = await openDevice(createServer());
      const { rpc } = device.server.client;
      const first = device.ref.app.event.id;
      const old = await rpc('get_event_program', {});
      const pending = [];
      device.server.client.rpc = (fn, p) => (fn === 'get_event_program'
        ? new Promise(resolve => { pending.push(resolve); }) : rpc(fn, p));
      const select = () => act(async () => { device.ref.app.selectEvent(first); });
      const answer = (n, value) => act(async () => { pending[n](value); });

      await select();
      await select();
      await answer(1, old);
      assert.equal(device.has('tab-planning-etapas'), true);
      await select();
      assert.equal(pending.length, 3);

      if (late === 'antes') {
        await answer(0, old);
        assert.equal(device.has('notice-program-checking'), true);
        assert.equal(device.has('tab-planning-etapas'), false);
        assert.equal(device.ref.app.event.isProgramLoading, true);
      }
      await answer(2, { data: null, error: denied });
      if (late === 'depois') await answer(0, old);
      assert.equal(device.has('notice-program-access-denied'), true);
      assert.equal(device.has('tab-planning-etapas'), false);
      assert.deepEqual(device.ref.app.event.activities, []);
      assert.equal(device.ref.app.event.isProgramLoading, false);
    });
  }

  // Consultas de escala com resposta controlada; n identifica a alocação devolvida
  const controlAssignments = (device) => {
    const { rpc } = device.server.client;
    const pending = [];
    device.server.client.rpc = (fn, p) => (fn === 'list_event_assignments'
      ? new Promise(resolve => { pending.push(resolve); }) : rpc(fn, p));
    const id = device.ref.app.event.id;
    return {
      pending,
      load: () => act(async () => { device.ref.app.loadEventAssignments(id); }),
      answer: (k, n) => act(async () => { pending[k]({ data: [{ assignments: [{ id: `escala-${n}`, status: 'active' }] }], error: null }); }),
      ids: () => (device.ref.app.event.assignments || []).map(a => a.id),
    };
  };

  test('escalas em ordem inversa: a resposta antiga não substitui a mais recente', async () => {
    const device = await openDevice(createServer());
    const scale = controlAssignments(device);
    await scale.load();
    await scale.load();
    await scale.answer(1, 'nova');
    assert.deepEqual(scale.ids(), ['escala-nova']);
    await scale.answer(0, 'antiga');
    assert.deepEqual(scale.ids(), ['escala-nova']);
  });

  test('escalas pedidas antes da recusa não voltam, nem quando o acesso é reconquistado', async () => {
    let answer = null;
    const device = await openDevice(withProgram(createServer(), () => answer));
    const scale = controlAssignments(device);
    const reload = () => act(async () => { await device.ref.app.loadEventProgram(device.ref.app.event.id, null, { force: true }); });
    await scale.load();
    answer = { data: null, error: denied };
    await reload();
    answer = null;
    await reload();
    await scale.answer(0, 'antiga');
    assert.deepEqual(scale.ids(), []);
  });

  test('ao ganhar acesso, recarregar mostra a programação', async () => {
    let answer = { data: null, error: denied };
    const device = await openDevice(withProgram(createServer(), () => answer));
    answer = null;
    await act(async () => { await device.ref.app.loadEventProgram(device.ref.app.event.id, null, { force: true }); });
    assert.equal(device.has('notice-program-access-denied'), false);
    assert.equal(device.has('tab-planning-etapas'), true);
    assert.equal(device.ref.app.event.activities.length, 2);
  });
});

describe('Issue #87 — tela inicial', () => {
  const allowed = (data) => async () => ({ data, error: null });

  test('membro com acesso vê o atalho', async () => {
    const home = await mountHome({ planning: allowed(true) });
    assert.equal(home.has('btn-goto-planning'), true);
    assert.deepEqual(home.planningCalls, [{ p_church_id: home.churchId }]);
    await home.unmount();
  });

  test('voltar à tela inicial consulta de novo: o atalho some ou aparece conforme o acesso atual', async () => {
    let answer = true;
    const home = await mountHome({ planning: async () => ({ data: answer, error: null }) });
    answer = false;
    await home.click('btn-goto-teams');
    await home.goHome();
    assert.equal(home.has('btn-goto-planning'), false);
    answer = true;
    await home.click('btn-goto-teams');
    await home.goHome();
    assert.equal(home.has('btn-goto-planning'), true);
    assert.equal(home.planningCalls.length, 3);
    await home.unmount();
  });

  test('enquanto a consulta da visita atual não volta, a autorização antiga não mostra o atalho', async () => {
    const pending = [];
    const home = await mountHome({ planning: () => new Promise(resolve => { pending.push(resolve); }) });
    const answer = (n, data) => act(async () => { pending[n]({ data, error: null }); });
    assert.equal(home.has('btn-goto-planning'), false);
    await answer(0, true);
    assert.equal(home.has('btn-goto-planning'), true);
    await home.click('btn-goto-teams');
    await home.goHome();
    assert.equal(home.has('btn-goto-planning'), false);
    assert.doesNotMatch(home.text(), /programações de cultos/);
    // Sai e volta com a segunda ainda pendente: ela não responde pela terceira
    await home.click('btn-goto-teams');
    await home.goHome();
    await answer(1, true);
    assert.equal(home.has('btn-goto-planning'), false);
    await answer(2, false);
    assert.equal(home.has('btn-goto-planning'), false);
    assert.equal(home.has('notice-planning-access-failed'), false);
    await home.unmount();
  });

  test('demais membros não veem o atalho, o texto nem aviso de falha', async () => {
    const home = await mountHome({ planning: allowed(false) });
    assert.equal(home.has('btn-goto-planning'), false);
    assert.equal(home.has('notice-planning-access-failed'), false);
    assert.doesNotMatch(home.text(), /programações de cultos/);
    await home.unmount();
  });

  test('administrador vê o atalho sem depender da consulta', async () => {
    const home = await mountHome({ admin: true, planning: allowed(false) });
    assert.equal(home.has('btn-goto-planning'), true);
    assert.equal(home.planningCalls.length, 0);
    await home.unmount();
  });

  test('falha na consulta oferece nova tentativa', async () => {
    let answer = { data: null, error: { code: 'PGRST202', message: 'Could not find the function' } };
    const home = await mountHome({ planning: async () => answer });
    assert.equal(home.has('btn-goto-planning'), false);
    assert.equal(home.has('notice-planning-access-failed'), true);
    answer = { data: true, error: null };
    await home.click('btn-retry-planning-access');
    assert.equal(home.has('btn-goto-planning'), true);
    assert.equal(home.has('notice-planning-access-failed'), false);
    await home.unmount();
  });
});
