import { describe, test } from 'node:test';
import assert from 'node:assert/strict';
import { act } from 'react-test-renderer';
import { createServer, openDevice, simulateBrowser, textOf } from './helpers/musicas-tela.js';

const id = (n) => `77777777-7777-4777-8777-${String(n).padStart(12, '0')}`;
const [SOM, ANA, OTHER] = [1, 2, 3].map(id);

describe('Issue #222 — Cartão do apoio paralelo mostra nomes, nunca o código', () => {
  simulateBrowser();

  for (const [title, team, leader, badge, person] of [
    ['com equipe e responsável', SOM, ANA, 'Som', 'Responsável: Ana'],
    ['sem equipe e sem responsável', null, null, null, 'Sem responsável'],
    ['equipe e pessoa que a tela não conhece', OTHER, OTHER, 'Equipe não identificada', 'Responsável: não identificado'],
  ]) {
    test(title, async () => {
      const server = createServer();
      server.items.push({
        id: id(9), title: 'Transmissão', item_nature: 'parallel_support', planned_duration_seconds: 3600,
        prep_required_minutes: 15, status: 'pending', updated_at: server.tick(),
        nominal_leader_member_id: leader, designated_team_id: team,
      });
      const { rpc } = server.client;
      server.client.rpc = async (fn, p) => (fn === 'list_church_teams'
        ? { data: [{ teams: [{ id: SOM, name: 'Som', status: 'active' }] }], error: null }
        : rpc(fn, p));
      const s = await openDevice(server);
      act(() => { s.ref.app.setMembers(prev => [...prev, { id: ANA, name: 'Ana', active: true }]); });

      const leaderLine = s.root.findByProps({ className: 'parallel-service-leader' });
      assert.equal(textOf(leaderLine), person);
      const badges = leaderLine.parent.findAll(n => n.type === 'span' && n.props.className === 'badge badge-secondary');
      assert.deepEqual(badges.map(textOf), badge ? [badge] : []);
      assert.doesNotMatch(textOf(leaderLine.parent), /77777777/);
    });
  }
});
