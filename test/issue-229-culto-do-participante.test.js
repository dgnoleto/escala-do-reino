// Issue #229: o Planejamento abre no culto de que a pessoa participa
import { describe, test } from 'node:test';
import assert from 'node:assert/strict';
import { act } from 'react-test-renderer';
import { createServer, openFromServer, simulateBrowser } from './helpers/musicas-tela.js';
import { pickInitialEventId, toPlanningEventFromServer } from '../src/utils/eventPlanningService.js';

const DAY = 86400000;
const NOW = Date.now();
const id = (n) => `99999999-9999-4999-8999-${String(n).padStart(12, '0')}`;

// Evento como o servidor devolve; days conta a partir de hoje
const row = (n, days, extra = {}) => ({
  id: id(n), title: `Culto ${n}`, timezone: 'America/Sao_Paulo', status: 'scheduled',
  planned_start_at: new Date(NOW + days * DAY).toISOString(),
  planned_end_at: new Date(NOW + days * DAY + 7200000).toISOString(),
  ...extra,
});
const mine = { caller_participates: true };

describe('Issue #229 — escolha do culto', () => {
  // O servidor manda do mais distante para o mais antigo
  const pick = (...rows) => pickInitialEventId(rows.map(r => toPlanningEventFromServer(r)), NOW);

  test('abre no próximo culto de que a pessoa participa, não no mais distante', () => {
    assert.equal(pick(row(5, 30), row(4, 21, mine), row(3, 14, mine), row(2, 7), row(1, -7, mine)), id(3));
  });

  test('o culto de hoje vale até a hora prevista para terminar', () => {
    assert.equal(pick(row(2, 7, mine), row(1, -1 / 24, mine)), id(1));
    assert.equal(pick(row(2, 7, mine), row(1, -3 / 24, mine)), id(2));
  });

  test('o culto em andamento vem antes do próximo, mesmo depois da hora prevista', () => {
    assert.equal(pick(row(2, 7, mine), row(1, -0.5, { ...mine, status: 'in_progress' })), id(1));
  });

  test('se todos já passaram, abre no mais recente', () => {
    assert.equal(pick(row(4, 7), row(3, -7, mine), row(2, -14, { ...mine, status: 'completed' })), id(3));
  });

  test('culto cancelado só abre se todos os da pessoa estiverem cancelados, e aí vale o de data mais distante', () => {
    const cancelled = row(3, 3, { ...mine, status: 'cancelled' });
    assert.equal(pick(row(4, 7), cancelled, row(2, -7, mine)), id(2));
    assert.equal(pick(row(4, 7), cancelled), id(3));
    assert.equal(pick(row(4, 7), cancelled, row(1, -7, { ...mine, status: 'cancelled' })), id(3));
  });

  test('quem não participa, ou servidor sem a 039, continua no primeiro da lista', () => {
    assert.equal(pick(row(2, 7, { caller_participates: false }), row(1, 1, { caller_participates: false })), id(2));
    assert.equal(pick(row(2, 7), row(1, 1)), id(2));
    assert.equal(pick(), null);
  });
});

describe('Issue #229 — tela de Planejamento', () => {
  simulateBrowser();

  const serverWith = (rows) => {
    const server = createServer();
    const { rpc } = server.client;
    server.rows = rows;
    server.programs = [];
    server.client.rpc = async (fn, p) => {
      if (fn === 'list_church_events') return { data: [{ events: structuredClone(server.rows), total_count: server.rows.length }], error: null };
      if (fn === 'get_event_program') server.programs.push(p.p_event_id);
      return rpc(fn, p);
    };
    return server;
  };

  test('carrega direto o culto da pessoa, sem consultar outro antes', async () => {
    const device = await openFromServer(serverWith([row(3, 14), row(2, 7, mine), row(1, -7)]));
    assert.equal(device.ref.app.event.id, id(2));
    assert.equal(device.root.findByProps({ id: 'select-current-event' }).props.value, id(2));
    assert.deepEqual([...new Set(device.server.programs)], [id(2)]);
  });

  test('atualizar os dados mantém o culto que a pessoa escolheu', async () => {
    const device = await openFromServer(serverWith([row(3, 14), row(2, 7, mine)]));
    await act(async () => { device.root.findByProps({ id: 'select-current-event' }).props.onChange({ target: { value: id(3) } }); });
    device.server.rows = [row(3, 14), row(2, 7, mine), row(1, 1, mine)];
    await act(async () => { await device.ref.app.reloadRemoteData(); });
    assert.equal(device.ref.app.events.length, 3);
    assert.equal(device.ref.app.event.id, id(3));
  });
});
