import { describe, test } from 'node:test';
import assert from 'node:assert/strict';
import { act } from 'react-test-renderer';
import { createServer, openDevice, simulateBrowser, textOf } from './helpers/musicas-tela.js';

const id = (n) => `66666666-6666-4666-8666-${String(n).padStart(12, '0')}`;
const [ANA, BIA, SOM, DANCA, SUPPORT] = [1, 2, 3, 4, 5].map(id);

// Servidor com a regra da 026: responsável e equipe precisam estar ativos
async function openWithInactive({ leader = null, team = null } = {}) {
  const server = createServer();
  if (leader || team) {
    server.items.push({
      id: SUPPORT, title: 'Transmissão', item_nature: 'parallel_support', planned_duration_seconds: 3600,
      prep_required_minutes: 15, status: 'pending', updated_at: server.tick(),
      nominal_leader_member_id: leader, designated_team_id: team,
    });
  }
  const sent = [];
  const { rpc } = server.client;
  server.client.rpc = async (fn, p) => {
    if (fn === 'list_church_teams') {
      return { data: [{ teams: [{ id: DANCA, name: 'Dança', status: 'inactive' }, { id: SOM, name: 'Som', status: 'active' }] }], error: null };
    }
    if (fn !== 'create_event_item' && fn !== 'update_event_item') return rpc(fn, p);
    sent.push(p);
    if (p.p_nominal_leader_member_id === BIA) {
      return { data: null, error: { code: 'P0020', message: 'Responsável nominal não encontrado ou inativo nesta igreja.' } };
    }
    return {
      data: [{
        command_id: p.p_command_id, action: fn, church_id: p.p_church_id, result_entity_id: p.p_item_id || SUPPORT,
        result_payload: { updated_at: server.tick() }, created_at: '2026-12-31T12:00:00Z',
      }],
      error: null,
    };
  };
  const s = await openDevice(server);
  act(() => { s.ref.app.setMembers(prev => [...prev, { id: BIA, name: 'Bia', active: false }, { id: ANA, name: 'Ana', active: true }]); });
  const select = (name) => s.root.findByProps({ id: `select-parallel-${name}` });
  return {
    s, sent, select,
    names: (node) => node.findAll(n => n.type === 'option' && [ANA, BIA, SOM, DANCA].includes(n.props.value)).map(textOf),
    choose: (name, value) => act(() => { select(name).props.onChange({ target: { value } }); }),
    submit: () => act(async () => {
      await s.root.findAll(n => n.type === 'form' && n.findAll(c => c.props?.id === 'btn-save-parallel-service').length)[0]
        .props.onSubmit({ preventDefault: () => {} });
    }),
    edit: () => act(() => { s.buttons('Editar').at(-1).props.onClick(); }),
  };
}

describe('Issue #220 — Responsável ou equipe inativa na etapa e no apoio paralelo', () => {
  simulateBrowser();

  test('apoio novo: só pessoas e equipes ativas aparecem, e o apoio é gravado', async () => {
    const t = await openWithInactive();
    act(() => { t.s.buttons('Adicionar Apoio Paralelo')[0].props.onClick(); });
    assert.deepEqual(t.names(t.select('leader')), ['Ana']);
    assert.deepEqual(t.names(t.select('team')), ['Som']);
    assert.equal(t.select('team').props.value, SOM);
    act(() => { t.s.root.findByProps({ id: 'input-parallel-title' }).props.onChange({ target: { value: 'Transmissão' } }); });
    t.choose('leader', ANA);
    await t.submit();
    assert.equal(t.sent[0].p_nominal_leader_member_id, ANA);
    assert.equal(t.s.ref.app.event.parallelServices.length, 1);
    assert.equal(t.s.has('btn-save-parallel-service'), false, 'a janela fecha');
  });

  test('apoio com responsável que ficou inativo: aparece identificado e pode ser retirado', async () => {
    const t = await openWithInactive({ leader: BIA, team: DANCA });
    t.edit();
    assert.deepEqual(t.names(t.select('leader')), ['Bia (inativo)', 'Ana']);
    assert.deepEqual(t.names(t.select('team')), ['Dança (inativa)', 'Som']);
    t.choose('leader', '');
    t.choose('team', '');
    await t.submit();
    assert.deepEqual([t.sent[0].p_nominal_leader_member_id, t.sent[0].p_designated_team_id], [null, null]);
    assert.equal(t.s.ref.app.event.parallelServices[0].leaderId, null);
  });

  test('etapa nova: pessoa inativa não aparece entre os responsáveis', async () => {
    const t = await openWithInactive();
    act(() => { t.s.buttons('Adicionar Nova Etapa')[0].props.onClick(); });
    const options = t.s.root.findAll(n => n.type === 'option').map(textOf);
    assert.ok(options.includes('Ana'));
    assert.ok(!options.some(o => o.startsWith('Bia')));
  });
});
