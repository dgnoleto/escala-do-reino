// Issue #87: quem pode ler a programação do culto e o que a tela mostra a quem não pode
import { describe, test } from 'node:test';
import assert from 'node:assert/strict';
import { act } from 'react-test-renderer';
import { createServer, openDevice, simulateBrowser, textOf } from './helpers/musicas-tela.js';
import { mountHome } from './helpers/home-tela.js';

describe('Issue #87 — tela de Planejamento', () => {
  simulateBrowser();
  const denied = { code: '42501', message: 'Permissão insuficiente para visualizar a programação deste evento.' };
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
