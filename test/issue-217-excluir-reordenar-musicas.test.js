import { describe, test } from 'node:test';
import assert from 'node:assert/strict';
import { act } from 'react-test-renderer';
import { createServer, music, openDevice, simulateBrowser, textOf } from './helpers/musicas-tela.js';

const label = (n) => String(n.props?.['aria-label'] || '');
const controls = (s, start) => s.root.findAll(n => n.type === 'button' && label(n).startsWith(start));
const handle = (s, name) => controls(s, `Mudar a ordem de ${name},`)[0];
const visible = (s) => s.chips().map(c => textOf(c.findByType('strong')));
const alertText = (s) => s.root.findAll(n => n.props?.className === 'music-list-error').map(textOf).join('');

async function withThree(status = 'pending') {
  const server = createServer();
  server.items[0].musics = [music(1), music(2), music(3)];
  server.items[0].status = status;
  return { server, s: await openDevice(server) };
}

// Linhas de 40px: Música 1 em 0-40, Música 2 em 40-80, Música 3 em 80-120
async function drag(s, name, fromY, toY, finish = 'onPointerUp') {
  const target = { setPointerCapture: () => {} };
  act(() => { handle(s, name).props.onPointerDown({ pointerType: 'touch', pointerId: 1, clientY: fromY, currentTarget: target }); });
  act(() => { handle(s, name).props.onPointerMove({ clientY: toY }); });
  await act(async () => { await handle(s, name).props[finish]({}); });
}

describe('Issue #217 — Excluir e reordenar músicas na etapa', () => {
  simulateBrowser();

  test('CA01 e CA02: excluir pede confirmação com o nome, e cancelar não muda nada', async () => {
    const { server, s } = await withThree();
    const open = () => act(() => { controls(s, 'Excluir Música 2')[0].props.onClick(); });
    const dialog = () => s.root.findAll(n => n.type === 'div' && n.props.role === 'alertdialog');
    const press = (text) => act(async () => { await dialog()[0].findAll(n => n.type === 'button' && textOf(n) === text)[0].props.onClick(); });

    open();
    assert.match(textOf(dialog()[0]), /Excluir a música Música 2\?/);
    await press('Cancelar');
    assert.equal(dialog().length, 0);
    assert.equal(server.calls.length, 0);

    open();
    await press('Excluir');
    assert.deepEqual(visible(s), ['Música 1', 'Música 3']);
    assert.deepEqual((await openDevice(server)).names(), ['Música 1', 'Música 3'], 'continua assim em outro aparelho');
  });

  test('CA03: arrastar muda a posição e a ordem fica gravada', async () => {
    const { server, s } = await withThree();
    await drag(s, 'Música 1', 20, 110);
    assert.deepEqual(visible(s), ['Música 2', 'Música 3', 'Música 1']);
    await drag(s, 'Música 1', 100, 50);
    assert.deepEqual(visible(s), ['Música 2', 'Música 1', 'Música 3']);
    assert.deepEqual((await openDevice(server)).names(), ['Música 2', 'Música 1', 'Música 3']);
  });

  test('CA03: soltar no mesmo lugar ou interromper o arraste não grava nada', async () => {
    const { server, s } = await withThree();
    await drag(s, 'Música 1', 20, 30);
    await drag(s, 'Música 1', 20, 110, 'onPointerCancel');
    assert.equal(server.calls.length, 0);
    assert.deepEqual(visible(s), ['Música 1', 'Música 2', 'Música 3']);
  });

  test('CA03: com uma só música não há alça de arrastar, mas dá para excluir', async () => {
    const server = createServer();
    server.items[0].musics = [music(1)];
    const s = await openDevice(server);
    assert.equal(controls(s, 'Mudar a ordem').length, 0);
    assert.equal(controls(s, 'Excluir Música 1').length, 1);
  });

  test('CA05: com a etapa iniciada ou o culto encerrado, não há como mudar as músicas', async () => {
    const started = (await withThree('in_progress')).s;
    const { s: finished } = await withThree();
    act(() => { finished.ref.app.setEvents(prev => prev.map(ev => ({ ...ev, status: 'completed' }))); });
    for (const s of [started, finished]) {
      assert.equal(visible(s).length, 3);
      assert.equal(controls(s, 'Mudar a ordem').length + controls(s, 'Excluir Música').length, 0);
    }
    assert.equal(finished.buttons('Adicionar Música')[0].props.disabled, true);
  });

  test('programação publicada, culto iniciado ou terminado no servidor: após a releitura, a tela explica e não oferece nem envia alterações', async () => {
    for (const [change, reason] of [
      [{ program_status: 'published' }, /Salvar Rascunho na guia Publicar/],
      [{ status: 'in_progress' }, /antes de o culto começar/],
      [{ status: 'completed' }, /terminou ou foi cancelado/],
      [{ status: 'cancelled' }, /terminou ou foi cancelado/],
    ]) {
      const { server, s } = await withThree();
      assert.equal(controls(s, 'Mudar a ordem').length, 3);
      Object.assign(server.event, change);
      await act(async () => { await s.ref.app.loadEventProgram(s.ref.app.event.id, null, { force: true }); });
      assert.equal(controls(s, 'Mudar a ordem').length + controls(s, 'Excluir Música').length, 0);
      assert.equal(s.buttons('Adicionar Música')[0].props.disabled, true);
      assert.match(textOf(s.root.findAll(n => n.props?.className === 'musics-lock-reason')[0]), reason);
      await act(async () => {
        const res = await s.ref.app.saveActivityMusics(s.ref.app.event.activities[0].id, []);
        assert.match(res.error, reason);
      });
      assert.equal(server.calls.length, 0);
    }
  });

  test('CA06: quem não pode alterar as etapas só consulta', async () => {
    const { s } = await withThree();
    act(() => { s.ref.app.setCurrentUserId('beatriz'); });
    assert.equal(s.ref.app.isAdmin || s.ref.app.isLiturgyLeader, false);
    assert.equal(controls(s, 'Mudar a ordem').length + controls(s, 'Excluir Música').length, 0);
  });

  test('CA08: as setas do teclado mudam a ordem e o foco acompanha a música', async () => {
    const { server, s } = await withThree();
    const key = (name, k) => act(async () => { await handle(s, name).props.onKeyDown({ key: k, preventDefault: () => {} }); });
    await key('Música 1', 'ArrowUp');
    assert.equal(server.calls.length, 0, 'a primeira não sobe');
    await key('Música 1', 'ArrowDown');
    assert.deepEqual(visible(s), ['Música 2', 'Música 1', 'Música 3']);
    assert.match(s.ref.focused, /Música 1, posição 2 de 3/);
  });

  test('CA09: não há botão de editar música', async () => {
    const { s } = await withThree();
    for (const chip of s.chips()) assert.doesNotMatch(textOf(chip), /editar/i);
  });

  test('se o servidor recusar, a ordem volta e a tela avisa', async () => {
    const { server, s } = await withThree();
    server.fail = 'recusa';
    await drag(s, 'Música 1', 20, 110);
    assert.deepEqual(visible(s), ['Música 1', 'Música 2', 'Música 3']);
    assert.match(alertText(s), /antes de a etapa começar/);
  });

  // O servidor não guarda estes campos da etapa: eles só existem na sessão
  const sessionOnly = { category: 'Louvor', notes: 'Começar baixo', requiresPlayback: true, roster: [{ memberId: 'ana', role: 'Voz' }] };
  const setSessionOnly = (s) => act(() => {
    s.ref.app.setEvents(prev => prev.map(ev => ({ ...ev, activities: ev.activities.map((a, i) => (i ? a : { ...a, ...sessionOnly })) })));
  });
  const assertSessionOnly = (s) => {
    const { category, notes, requiresPlayback, roster } = s.ref.app.event.activities[0];
    assert.deepEqual({ category, notes, requiresPlayback, roster }, sessionOnly);
  };

  test('dados recusados (22000): mostra a recusa sem reler o programa', async () => {
    const { server, s } = await withThree();
    setSessionOnly(s);
    const reads = server.reads;
    server.fail = 'dados inválidos';
    await drag(s, 'Música 1', 20, 110);
    assert.match(alertText(s), /no máximo 30 músicas/);
    assert.equal(server.reads, reads);
    assertSessionOnly(s);
  });

  test('culto iniciado em outro aparelho: a recusa atualiza a tela sem apagar os dados da sessão', async () => {
    const { server, s } = await withThree();
    setSessionOnly(s);
    server.event.status = 'in_progress';
    server.fail = 'recusa';
    await drag(s, 'Música 1', 20, 110);
    assert.match(alertText(s), /antes de a etapa começar/);
    assert.match(textOf(s.root.findAll(n => n.props?.className === 'musics-lock-reason')[0]), /antes de o culto começar/);
    assert.equal(controls(s, 'Mudar a ordem').length + controls(s, 'Excluir Música').length, 0);
    assert.equal(server.calls.length, 1);
    assertSessionOnly(s);
  });
});
