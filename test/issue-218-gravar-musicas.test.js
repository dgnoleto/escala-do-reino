import { describe, test } from 'node:test';
import assert from 'node:assert/strict';
import { act } from 'react-test-renderer';
import {
  STEP_A, STEP_B, createServer, music, normalizeYoutubeUrl, openDevice, simulateBrowser, textOf,
} from './helpers/musicas-tela.js';

describe('Issue #218 — Gravar as músicas no servidor', () => {
  simulateBrowser();

  test('CA01: a música cadastrada na tela aparece completa e na ordem em outro aparelho', async () => {
    const server = createServer();
    const s = await openDevice(server);
    await s.add({ name: ' Bondade de Deus ', artist: 'Isaías Saad', url: ' YouTu.be/dQw4w9WgXcQ ', notes: 'Suave' }, { key: 'A' });
    assert.equal(s.has('btn-save-music'), false, 'a janela fecha depois de gravar');
    await s.add({ name: 'A Bênção' });

    const other = await openDevice(server);
    const [first, second] = other.ref.app.event.activities[0].musics;
    assert.deepEqual({ ...first, id: null }, {
      id: null, name: 'Bondade de Deus', artist: 'Isaías Saad', key: 'A', youtubeUrl: 'https://www.youtube.com/watch?v=dQw4w9WgXcQ', notes: 'Suave',
    });
    assert.equal(second.name, 'A Bênção');
    assert.match(textOf(other.chips()[0]), /Bondade de Deus.*Tom A.*Isaías Saad.*Suave/);
    assert.deepEqual(other.names(STEP_B), []);
  });

  test('CA02: mudar a ordem das etapas ou editar uma etapa preserva as músicas', async () => {
    const server = createServer();
    const s = await openDevice(server);
    await s.add({ name: 'Primeira' });
    await act(async () => { assert.equal((await s.ref.app.moveActivityDownInEvent(STEP_A)).success, true); });
    assert.deepEqual(s.ref.app.event.activities.map(a => a.id), [STEP_B, STEP_A]);
    assert.deepEqual(s.names(), ['Primeira']);

    // Editar a etapa e, em seguida, mexer nas músicas não pode acusar conflito falso
    await act(async () => { assert.equal((await s.ref.app.updateActivityInEvent(STEP_A, { title: 'Louvor 2' })).success, true); });
    const musics = s.ref.app.event.activities[1].musics;
    await act(async () => {
      const res = await s.ref.app.saveActivityMusics(STEP_A, [...musics, { ...music(2), name: 'Segunda' }]);
      assert.equal(res.success, true, res.error);
    });
    assert.deepEqual((await openDevice(server)).names(), ['Primeira', 'Segunda']);
  });

  test('CA03: a lista sem uma música e em outra ordem fica gravada', async () => {
    const server = createServer();
    server.items[0].musics = [music(1), music(2), music(3)];
    const s = await openDevice(server);
    const [a, , c] = s.ref.app.event.activities[0].musics;
    await act(async () => { assert.equal((await s.ref.app.saveActivityMusics(STEP_A, [c, a])).success, true); });
    assert.deepEqual((await openDevice(server)).names(), ['Música 3', 'Música 1']);
  });

  test('CA04 e CA06: recusa do servidor aparece na janela e a música não entra na lista', async () => {
    const server = createServer();
    const s = await openDevice(server);
    server.fail = 'recusa';
    await s.add({ name: 'Não grava' });
    assert.match(s.error(), /antes de a etapa começar/);
    assert.deepEqual(s.names(), []);
  });

  test('CA04: sem confirmação, vale o que está no servidor', async () => {
    const server = createServer();
    const s = await openDevice(server);
    server.fail = 'perdida';
    await s.add({ name: 'Sem rede' });
    assert.match(s.error(), /não confirmou/);
    assert.deepEqual(s.names(), []);

    // Gravou, mas a resposta se perdeu: a releitura confirma e nada é duplicado
    server.fail = 'resposta perdida';
    await s.save();
    assert.equal(s.error(), null);
    assert.deepEqual(s.names(), ['Sem rede']);
    assert.equal(server.items[0].musics.length, 1);

    // Nem a releitura funciona: avisa e bloqueia novas alterações
    server.fail = 'offline';
    await s.add({ name: 'Offline' });
    assert.match(s.error(), /Recarregue a página/);
    assert.equal(s.root.findByProps({ id: 'btn-save-music' }).props.disabled, true);
  });

  test('CA04: resposta incerta só é confirmada com a lista idêntica e a etapa existente', async () => {
    const server = createServer();
    server.items[0].musics = [music(1)];
    const s = await openDevice(server);
    server.fail = 'perdida';
    const [saved] = s.ref.app.event.activities[0].musics;
    const send = async (list) => {
      let res;
      await act(async () => { res = await s.ref.app.saveActivityMusics(STEP_A, list); });
      return res;
    };
    assert.equal((await send([{ ...saved, notes: 'Mudou' }])).success, false, 'mesmo id com outro valor');
    server.items.shift();
    const res = await send([]);
    assert.equal(res.success, false, 'etapa ausente não confirma exclusão da última música');
    assert.match(res.error, /não existe mais/);
  });

  test('link: só vídeo do YouTube é aceito, e a recusa não chama o servidor', async () => {
    const id = 'dQw4w9WgXcQ';
    assert.equal(normalizeYoutubeUrl(''), '');
    const canonical = `https://www.youtube.com/watch?v=${id}`;
    for (const url of [canonical, `HTTP://WWW.YouTube.com/watch?v=${id}&t=1`, `m.youtube.com/watch?app=desktop&v=${id}`,
      `music.youtube.com/watch?v=${id}&list=x`, `https://youtube.com/shorts/${id}?si=x`, `https://www.youtube.com/live/${id}`,
      `https://www.youtube.com/embed/${id}`, `youtu.be/${id}?si=x`]) {
      assert.equal(normalizeYoutubeUrl(url), canonical, url);
    }
    for (const url of ['javascript:alert(1)', 'https://', `https://exemplo.com/watch?v=${id}`,
      `https://youtube.com.exemplo.com/watch?v=${id}`, `https://youtube.com@exemplo.com/watch?v=${id}`,
      `https://exemplo.com@youtube.com/watch?v=${id}`, 'https://www.youtube.com/', 'https://www.youtube.com/playlist?list=x',
      `https://www.youtube.com/watch?v=invalid&v=${id}`, `https://www.youtube.com/watch?v=${id}&v=${id}`,
      `https://www.youtube.com/watch/extra?v=${id}`, `https://youtu.be/${id}/extra`, `https://youtu.be/${id}longo`,
      `https://www.youtube.com/shorts/${id}/extra`]) {
      assert.equal(normalizeYoutubeUrl(url), null, url);
    }
    const server = createServer();
    const s = await openDevice(server);
    await s.add({ name: 'Link errado', url: 'https://exemplo.com/video' });
    assert.match(s.error(), /vídeo do YouTube/);
    assert.equal(server.calls.length, 0);
  });

  test('CA05 e CA06: etapa iniciada é recusada antes de chamar o servidor', async () => {
    const server = createServer();
    server.items[0].status = 'in_progress';
    const s = await openDevice(server);
    await s.add({ name: 'Tarde demais' });
    assert.match(s.error(), /antes de a etapa começar/);
    assert.equal(server.calls.length, 0);
  });

  test('CA07: duas pessoas na mesma etapa não apagam o trabalho uma da outra', async () => {
    const server = createServer();
    const ana = await openDevice(server);
    const bia = await openDevice(server);
    await ana.add({ name: 'Da Ana' });
    await bia.add({ name: 'Da Bia' });
    assert.match(bia.error(), /Outra pessoa alterou/);
    assert.deepEqual(bia.names(), ['Da Ana'], 'a lista de quem perdeu a corrida é atualizada');
    await bia.save();
    assert.equal(bia.error(), null);
    assert.deepEqual((await openDevice(server)).names(), ['Da Ana', 'Da Bia']);
  });

  test('CA08: tom é opcional e a tela não mostra "Tom" vazio', async () => {
    const server = createServer();
    const s = await openDevice(server);
    await s.add({ name: 'Dança' }, { key: '' });
    assert.equal(server.items[0].musics[0].key, null);
    assert.equal(textOf(s.chips()[0]), 'Dança');
  });

  test('servidor ainda sem a migração 036: a etapa carrega com a lista vazia', async () => {
    const server = createServer();
    server.items.forEach(it => { delete it.musics; });
    assert.deepEqual((await openDevice(server)).names(), []);
  });
});
