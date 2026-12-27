import { describe, test } from 'node:test';
import assert from 'node:assert/strict';
import { build } from 'esbuild';
import React from 'react';
import TestRenderer, { act } from 'react-test-renderer';
import { pathToFileURL } from 'node:url';
import path from 'node:path';
import fs from 'node:fs';
import crypto from 'node:crypto';
import {
  extractChurchLiturgyLeadersFromRpc,
  validateChurchLiturgyLeaderReceipt,
  filterSelectableLiturgyLeaders,
  getEligibleMembersForLiturgyLeaderList,
  addChurchLiturgyLeaderRemote,
  removeChurchLiturgyLeaderRemote,
} from '../src/utils/liturgyLeaderService.js';

const CHURCH_ID = '00000000-0000-4000-8000-000000000150';
const EVENT_ID = '00000000-0000-4000-8000-000000000151';

const cacheDir = path.resolve('node_modules/.cache');
fs.mkdirSync(cacheDir, { recursive: true });
const bundlePath = path.join(cacheDir, `issue-150-liturgy-leaders-${Date.now()}.bundle.mjs`);

await build({
  stdin: {
    contents: `
      export { AppProvider, useApp } from './src/context/AppContext.jsx';
      export { default as AdminView } from './src/components/AdminView.jsx';
      export { default as PlanningView } from './src/components/PlanningView.jsx';
    `,
    resolveDir: process.cwd(),
    loader: 'jsx',
  },
  bundle: true,
  format: 'esm',
  platform: 'node',
  outfile: bundlePath,
  external: ['react', 'react-dom', 'lucide-react', '@supabase/supabase-js'],
  jsx: 'automatic',
});

const { AppProvider, useApp, AdminView, PlanningView } = await import(pathToFileURL(bundlePath).href);

function makeCanonicalReceipt(action, params, entryId = 'cll-entry-1') {
  return {
    data: [{
      command_id: params.p_command_id,
      action,
      church_id: params.p_church_id,
      result_entity_id: entryId,
      result_payload: {
        liturgy_leader_entry_id: entryId,
        member_id: params.p_member_id,
        status: action === 'add_church_liturgy_leader' ? 'active' : 'inactive',
      },
      created_at: '2026-12-12T20:00:00Z',
    }],
    error: null,
  };
}

function makeCreateEventReceipt(params, eventId = 'evt-lit-1') {
  return {
    data: [{
      command_id: params.p_command_id,
      action: 'create_church_event_edition',
      church_id: params.p_church_id,
      result_entity_id: eventId,
      result_payload: { event_id: eventId },
      created_at: '2026-12-12T20:10:00Z',
    }],
    error: null,
  };
}

describe('Issue #150 — Lista simples de líderes de liturgia da igreja e filtro de seletores', () => {
  test('Serviço pure helpers: filtra estritamente pela lista da igreja e não exige liderança de equipe (CA2, CA4)', () => {
    const members = [
      { id: 'm-admin', name: 'Admin', roles: ['admin'], active: true },
      { id: 'm-dom', name: 'Líder Domingo', roles: ['membro'], active: true },
      { id: 'm-qua', name: 'Líder Quarta', roles: ['membro'], active: true },
      { id: 'm-sab1', name: 'Líder Sábado 1', roles: ['membro'], active: true },
      { id: 'm-sab2', name: 'Líder Sábado 2', roles: ['membro'], active: true },
      { id: 'm-sab3', name: 'Líder Sábado 3', roles: ['membro'], active: true },
      { id: 'm-comum', name: 'Membro Fora', roles: ['membro'], active: true },
      { id: 'm-inativo', name: 'Membro Inativo', roles: ['membro'], active: false },
    ];
    const leaders = [
      { memberId: 'm-dom', name: 'Líder Domingo' },
      { memberId: 'm-qua', name: 'Líder Quarta' },
      { memberId: 'm-sab1', name: 'Líder Sábado 1' },
      { memberId: 'm-sab2', name: 'Líder Sábado 2' },
      { memberId: 'm-sab3', name: 'Líder Sábado 3' },
    ];

    const selectable = filterSelectableLiturgyLeaders(leaders, members);
    assert.equal(selectable.length, 5);
    assert.deepEqual(selectable.map(s => s.id), ['m-dom', 'm-qua', 'm-sab1', 'm-sab2', 'm-sab3']);

    // Lista vazia nunca faz fallback para todos os membros
    assert.deepEqual(filterSelectableLiturgyLeaders([], members), []);

    // Membros elegíveis para adição incluem membros comuns ativos (não exige líder de equipe) e excluem inativos e já listados
    const eligible = getEligibleMembersForLiturgyLeaderList(members, leaders);
    assert.deepEqual(eligible.map(m => m.id), ['m-admin', 'm-comum']);
  });

  test('Validação de recibo e classificação de erro 42501 para líder da lista não-admin (CA3)', async () => {
    const mockForbiddenClient = {
      rpc: async () => ({
        data: null,
        error: { code: '42501', message: 'Apenas administradores ativos podem adicionar líderes de liturgia.' },
      }),
    };

    const addRes = await addChurchLiturgyLeaderRemote(mockForbiddenClient, CHURCH_ID, 'm-1', 'cmd-1');
    assert.equal(addRes.success, false);
    assert.equal(addRes.uncertain, false);
    assert.equal(addRes.code, '42501');
    assert.match(addRes.error, /administradores/i);

    const remRes = await removeChurchLiturgyLeaderRemote(mockForbiddenClient, CHURCH_ID, 'm-1', 'cmd-2');
    assert.equal(remRes.success, false);
    assert.equal(remRes.uncertain, false);
    assert.equal(remRes.code, '42501');

    assert.equal(validateChurchLiturgyLeaderReceipt([], 'cmd-1', CHURCH_ID, 'add_church_liturgy_leader', 'm-1'), null);
    // Achado #7 Codex: rejeita recibo com member_id divergente, status divergente ou sem liturgy_leader_entry_id
    assert.equal(
      validateChurchLiturgyLeaderReceipt([{
        command_id: 'cmd-1',
        action: 'add_church_liturgy_leader',
        church_id: CHURCH_ID,
        result_entity_id: 'entry-1',
        result_payload: { liturgy_leader_entry_id: 'entry-1', member_id: 'm-outro', status: 'active' },
        created_at: '2026-12-12T20:00:00Z',
      }], 'cmd-1', CHURCH_ID, 'add_church_liturgy_leader', 'm-1'),
      null,
      'Recibo com member_id diferente do alvo deve ser rejeitado'
    );
    assert.equal(
      validateChurchLiturgyLeaderReceipt([{
        command_id: 'cmd-1',
        action: 'remove_church_liturgy_leader',
        church_id: CHURCH_ID,
        result_entity_id: 'entry-1',
        result_payload: { liturgy_leader_entry_id: 'entry-1', member_id: 'm-1', status: 'active' },
        created_at: '2026-12-12T20:00:00Z',
      }], 'cmd-1', CHURCH_ID, 'remove_church_liturgy_leader', 'm-1'),
      null,
      'Recibo de remoção com status active deve ser rejeitado'
    );
    assert.equal(
      validateChurchLiturgyLeaderReceipt([{
        command_id: 'cmd-1',
        action: 'add_church_liturgy_leader',
        church_id: CHURCH_ID,
        result_entity_id: 'entry-1',
        result_payload: { member_id: 'm-1', status: 'active' },
        created_at: '2026-12-12T20:00:00Z',
      }], 'cmd-1', CHURCH_ID, 'add_church_liturgy_leader', 'm-1'),
      null,
      'Recibo sem liturgy_leader_entry_id deve ser rejeitado'
    );
    assert.equal(extractChurchLiturgyLeadersFromRpc(null), null);
  });

  test('AdminView (CA1, CA2, CA4, CA7): gerencia 5 líderes na lista simples e filtra seletor de designação por evento', async () => {
    const rpcCalls = [];
    const leadersState = [
      { member_id: 'm-dom', display_name: 'Líder Domingo', created_at: '2026-12-12T10:00:00Z', updated_at: '2026-12-12T10:00:00Z' },
      { member_id: 'm-qua', display_name: 'Líder Quarta', created_at: '2026-12-12T10:00:00Z', updated_at: '2026-12-12T10:00:00Z' },
      { member_id: 'm-sab1', display_name: 'Líder Sábado 1', created_at: '2026-12-12T10:00:00Z', updated_at: '2026-12-12T10:00:00Z' },
      { member_id: 'm-sab2', display_name: 'Líder Sábado 2', created_at: '2026-12-12T10:00:00Z', updated_at: '2026-12-12T10:00:00Z' },
    ];

    const allMembers = [
      { member_id: 'marcos', display_name: 'Marcos Admin', status: 'active' },
      { member_id: 'm-dom', display_name: 'Líder Domingo', status: 'active' },
      { member_id: 'm-qua', display_name: 'Líder Quarta', status: 'active' },
      { member_id: 'm-sab1', display_name: 'Líder Sábado 1', status: 'active' },
      { member_id: 'm-sab2', display_name: 'Líder Sábado 2', status: 'active' },
      { member_id: 'm-sab3', display_name: 'Líder Sábado 3', status: 'active' },
      { member_id: 'm-comum', display_name: 'Membro Fora da Lista', status: 'active' },
    ];

    const mockClient = {
      rpc: async (fn, params) => {
        rpcCalls.push({ fn, params });
        if (fn === 'list_church_members') return { data: allMembers, error: null };
        if (fn === 'list_church_liturgy_leaders') return { data: [...leadersState], error: null };
        if (fn === 'list_church_events') {
          return {
            data: [{
              events: [{
                id: EVENT_ID,
                church_id: CHURCH_ID,
                title: 'Culto de Domingo',
                event_type: 'Culto',
                timezone: 'America/Sao_Paulo',
                status: 'scheduled',
                liturgy_leader_member_id: 'm-dom',
                liturgy_leader_name: 'Líder Domingo',
                version: 1,
                planned_start_at: '2026-12-20T22:00:00Z',
                planned_end_at: '2026-12-21T00:00:00Z',
              }],
              total_count: 1,
            }],
            error: null,
          };
        }
        if (fn === 'add_church_liturgy_leader') {
          const found = allMembers.find(m => m.member_id === params.p_member_id);
          leadersState.push({
            member_id: params.p_member_id,
            display_name: found?.display_name || 'Membro',
            created_at: '2026-12-12T20:00:00Z',
            updated_at: '2026-12-12T20:00:00Z',
          });
          return makeCanonicalReceipt('add_church_liturgy_leader', params, 'cll-5');
        }
        if (fn === 'remove_church_liturgy_leader') {
          const idx = leadersState.findIndex(l => l.member_id === params.p_member_id);
          if (idx >= 0) leadersState.splice(idx, 1);
          return makeCanonicalReceipt('remove_church_liturgy_leader', params, 'cll-5');
        }
        return { data: [], error: null };
      },
    };

    let renderer;
    await act(async () => {
      renderer = TestRenderer.create(
        React.createElement(AppProvider, {
          initialUserId: 'marcos',
          churchId: CHURCH_ID,
          supabaseClient: mockClient,
          allowMemoryFallback: false,
          authContextOverride: {
            churchAccess: {
              church_id: CHURCH_ID,
              church_name: 'Teste A',
              member_id: 'marcos',
              display_name: 'Marcos Admin',
              is_admin: true,
              timezone: 'America/Sao_Paulo',
            },
          },
        }, React.createElement(AdminView, { initialTab: 'liturgy' }))
      );
    });

    // Adiciona o 5º líder (m-sab3, membro comum — não precisa ser líder de equipe)
    const addSelect = renderer.root.findByProps({ id: 'select-add-church-liturgy-leader' });
    await act(async () => {
      addSelect.props.onChange({ target: { value: 'm-sab3' } });
    });
    const addForm = renderer.root.find(n => n.type === 'form' && n.props?.className === 'designation-form-row');
    await act(async () => {
      await addForm.props.onSubmit({ preventDefault: () => {} });
    });

    assert.ok(rpcCalls.some(c => c.fn === 'add_church_liturgy_leader' && c.params.p_member_id === 'm-sab3'));

    // Verifica que o seletor de designação por evento lista APENAS os 5 líderes da lista (nunca m-comum)
    const eventLeaderSelect = renderer.root.findByProps({ id: 'select-admin-liturgy-leader' });
    const optionValues = eventLeaderSelect.findAllByType('option').map(o => o.props.value).filter(Boolean);
    assert.equal(optionValues.length, 5);
    assert.equal(optionValues.includes('m-comum'), false, 'Membro fora da lista não pode aparecer no seletor');
    assert.equal(optionValues.includes('m-sab3'), true);

    // Remove o 5º líder
    const removeBtn = renderer.root.findByProps({ id: 'btn-remove-liturgy-leader-m-sab3' });
    await act(async () => {
      await removeBtn.props.onClick();
    });
    assert.ok(rpcCalls.some(c => c.fn === 'remove_church_liturgy_leader' && c.params.p_member_id === 'm-sab3'));
    const optionValuesAfter = renderer.root.findByProps({ id: 'select-admin-liturgy-leader' })
      .findAllByType('option').map(o => o.props.value).filter(Boolean);
    assert.equal(optionValuesAfter.length, 4);
    assert.equal(optionValuesAfter.includes('m-sab3'), false);
  });

  test('PlanningView (CA4, CA5): membro da lista cria evento; líder de equipe fora da lista NÃO vê botão nem cria; seletor filtra pela lista', async () => {
    const liturgyList = [
      { member_id: 'carlos', display_name: 'Carlos Oliveira', created_at: '2026-12-12T10:00:00Z', updated_at: '2026-12-12T10:00:00Z' },
      { member_id: 'm-lit-2', display_name: 'Líder Liturgia 2', created_at: '2026-12-12T10:00:00Z', updated_at: '2026-12-12T10:00:00Z' },
    ];

    function makeClient(rpcCalls) {
      return {
        rpc: async (fn, params) => {
          rpcCalls.push({ fn, params });
          if (fn === 'list_church_liturgy_leaders') return { data: liturgyList, error: null };
          if (fn === 'list_event_types') return { data: [{ id: 't1', name: 'Culto', active: true }], error: null };
          if (fn === 'list_church_teams') return { data: [{ teams: [{ id: 'team-1', name: 'Louvor', leader_member_id: 'mariana' }] }], error: null };
          if (fn === 'list_church_events') return { data: [{ events: [], total_count: 0 }], error: null };
          if (fn === 'create_church_event_edition') return makeCreateEventReceipt(params, 'evt-created-by-lit');
          return { data: [], error: null };
        },
      };
    }

    // 1. Líder de equipe FORA da lista ('mariana'): NÃO vê botão Nova Edição de Culto e contexto recusa criação
    const teamLeaderCalls = [];
    let teamLeaderApp = null;
    function TeamLeaderHarness() {
      teamLeaderApp = useApp();
      return React.createElement(PlanningView);
    }
    let teamLeaderTree;
    await act(async () => {
      teamLeaderTree = TestRenderer.create(
        React.createElement(AppProvider, {
          initialUserId: 'mariana',
          churchId: CHURCH_ID,
          supabaseClient: makeClient(teamLeaderCalls),
          allowMemoryFallback: false,
        }, React.createElement(TeamLeaderHarness))
      );
    });
    assert.equal(teamLeaderTree.root.findAll(n => n.type === 'button' && n.props?.id === 'btn-open-create-event-modal').length, 0);
    let teamLeaderCreateRes;
    await act(async () => {
      teamLeaderCreateRes = await teamLeaderApp.createEventEdition({
        title: 'Culto Indevido',
        type: 'Culto',
        plannedStartAt: '2026-12-20T19:00',
        plannedEndAt: '2026-12-20T21:00',
        liturgyLeaderId: null,
      });
    });
    assert.equal(teamLeaderCreateRes.success, false);
    assert.match(teamLeaderCreateRes.error, /líderes de liturgia/i);
    assert.equal(teamLeaderCalls.filter(c => c.fn === 'create_church_event_edition').length, 0);

    // 2. Membro NA lista ('carlos', NÃO admin e NÃO líder de equipe): vê botão, seletor mostra só os 2 líderes da lista, e cria evento!
    const litLeaderCalls = [];
    let litLeaderApp = null;
    function LitLeaderHarness() {
      litLeaderApp = useApp();
      return React.createElement(PlanningView);
    }
    let litLeaderTree;
    await act(async () => {
      litLeaderTree = TestRenderer.create(
        React.createElement(AppProvider, {
          initialUserId: 'carlos',
          churchId: CHURCH_ID,
          supabaseClient: makeClient(litLeaderCalls),
          allowMemoryFallback: false,
        }, React.createElement(LitLeaderHarness))
      );
    });

    assert.equal(litLeaderApp.isAdmin, false);
    assert.equal(litLeaderApp.isChurchLiturgyLeader, true);

    const openBtn = litLeaderTree.root.findByProps({ id: 'btn-open-create-event-modal' });
    assert.ok(openBtn);
    await act(async () => {
      openBtn.props.onClick();
    });

    const modalSelect = litLeaderTree.root.findByProps({ id: 'event-liturgy-leader' });
    assert.equal(modalSelect.props.disabled, false);
    const modalOptions = modalSelect.findAllByType('option').map(o => o.props.value).filter(Boolean);
    assert.deepEqual(modalOptions, ['carlos', 'm-lit-2']);

    // Contrato confirmado pelo responsável (12/12/2026): líder da lista pode indicar OUTRO membro da lista ao criar evento
    let createRes;
    await act(async () => {
      createRes = await litLeaderApp.createEventEdition({
        title: 'Culto Criado por Líder de Liturgia',
        type: 'Culto',
        plannedStartAt: '2026-12-20T19:00',
        plannedEndAt: '2026-12-20T21:00',
        liturgyLeaderId: 'm-lit-2',
      });
    });
    assert.equal(createRes.success, true);
    const createCall = litLeaderCalls.find(c => c.fn === 'create_church_event_edition');
    assert.ok(createCall);
    assert.equal(createCall.params.p_liturgy_leader_member_id, 'm-lit-2');

    // Líder da lista (não admin) tentando adicionar/remover na lista via contexto é recusado
    let addDenied;
    await act(async () => {
      addDenied = await litLeaderApp.addChurchLiturgyLeader('mariana');
    });
    assert.equal(addDenied.success, false);
    assert.equal(litLeaderCalls.filter(c => c.fn === 'add_church_liturgy_leader').length, 0);

    let removeDenied;
    await act(async () => {
      removeDenied = await litLeaderApp.removeChurchLiturgyLeader('carlos');
    });
    assert.equal(removeDenied.success, false);
    assert.equal(litLeaderCalls.filter(c => c.fn === 'remove_church_liturgy_leader').length, 0);
  });

  test('Contrato SQL 030, verify e preflight (#150)', () => {
    const sql = fs.readFileSync(path.resolve('docs/sql/030_church_liturgy_leaders.sql'), 'utf8');
    const verifySql = fs.readFileSync(path.resolve('docs/sql/030_verify_church_liturgy_leaders.sql'), 'utf8');
    const rehearsalSql = fs.readFileSync(path.resolve('docs/sql/030_rehearsal_church_liturgy_leaders.sql'), 'utf8');

    assert.match(sql, /create table if not exists app_private\.church_liturgy_leaders/i);
    assert.match(sql, /alter table app_private\.church_liturgy_leaders enable row level security/i);
    assert.match(sql, /alter table app_private\.church_liturgy_leaders force row level security/i);
    assert.match(sql, /revoke all on table app_private\.church_liturgy_leaders from public, anon, authenticated, service_role/i);
    assert.match(sql, /c_auth_err constant text := 'Acesso administrativo não autorizado nesta igreja\.'/);

    for (const fn of [
      'list_church_liturgy_leaders',
      'add_church_liturgy_leader',
      'remove_church_liturgy_leader',
      'create_church_event_edition',
      'create_church_event',
      'assign_event_liturgy_leader',
    ]) {
      assert.match(sql, new RegExp(`create or replace function public\\.${fn}`, 'i'), `Função ${fn} ausente`);
      assert.match(sql, new RegExp(`revoke all on function public\\.${fn}\\([^)]+\\) from public, anon, service_role`, 'i'), `Revoke ausente em ${fn}`);
      assert.match(sql, new RegExp(`grant execute on function public\\.${fn}\\([^)]+\\) to authenticated`, 'i'), `Grant ausente em ${fn}`);
    }

    assert.match(sql, /set search_path = ''/i);
    assert.match(sql, /insert into app_private\.audit_entries/i);
    assert.match(sql, /'add_church_liturgy_leader'/);
    assert.match(sql, /'remove_church_liturgy_leader'/);

    // Achado #2 (2ª rodada): referência à SQL 023b (incorporada pelo instalador 025)
    assert.match(sql, /023b_event_creation_security_hardening\.sql/);

    // Achado #4 (4ª/5ª rodada): fixtures canônicas + 2 admins + RPC legada
    assert.match(rehearsalSql, /insert into app_private\.churches \(id, name, timezone, default_duration_policy, status\)/i);
    assert.match(rehearsalSql, /v_admin2_user/);
    assert.match(rehearsalSql, /granted_by_user_id/);
    assert.match(rehearsalSql, /public\.create_church_event\(/);
    assert.match(rehearsalSql, /Replay após revogação/i);
    assert.match(rehearsalSql, /P0020 vazou/i);

    // Achado #5 (3ª/4ª/6ª rodada): verify cobre 17/17 constraints, allowlist estrita postgres e 100% do inventário automático
    assert.match(verifySql, /raise exception 'VERIFY 030 FALHOU/i);
    assert.match(verifySql, /DELIMITAÇÃO EXPLÍCITA DE ESCOPO/i);
    assert.match(verifySql, /pg_get_constraintdef/i);
    assert.match(verifySql, /events_church_id_id_unique/);
    assert.match(verifySql, /a\.grantee::regrole::text <> 'postgres'/i);
    assert.match(verifySql, /v_overload_count <> 1/i);
    assert.match(verifySql, /aclexplode\(v_proacl\)/i);
    assert.match(verifySql, /aclexplode\(v_effective_relacl\)/i);
    assert.match(verifySql, /universo SECURITY DEFINER/i);
    assert.match(verifySql, /MAINTAIN/);
  });

  // Reprova se o procedimento perder uma cláusula de segurança ou trocar a ordem das etapas.
  test('Contrato de ordem e condições de DEPLOY_PROCEDURE_030.md (#150)', () => {
    const proc = fs.readFileSync(path.resolve('docs/sql/DEPLOY_PROCEDURE_030.md'), 'utf8').replace(/\r\n/g, '\n');
    const sec1Start = proc.indexOf('## 1. Janelas e regras fixas\n');
    const sec2Start = proc.indexOf('## 2. Pré-condições\n');
    const sec3Start = proc.indexOf('## 3. Sequência\n');
    const sec4Start = proc.indexOf('## 4. Caminho de volta\n');
    const sec5Start = proc.indexOf('## 5. Risco residual\n');
    assert.ok(
      sec1Start > -1 && sec2Start > sec1Start && sec3Start > sec2Start && sec4Start > sec3Start && sec5Start > sec4Start,
      'Seções 1 a 5 devem existir em ordem'
    );
    const sec1 = proc.slice(sec1Start, sec2Start);
    const sec2 = proc.slice(sec2Start, sec3Start);
    const sec3 = proc.slice(sec3Start, sec4Start);
    const sec4 = proc.slice(sec4Start, sec5Start);

    // Cláusulas que o procedimento não pode perder (#199). São trechos curtos: datas, numeração, campos
    // de registro da execução e redação ao redor podem mudar sem reprovar. Isto não prova aprovação do PO.
    const clausulas = [
      [sec1, '030 e 031 em janelas separadas', 'A `030` e a `031` **nunca** entram na mesma janela.'],
      [sec1, 'Janelas A antes da Janela B', 'As duas Janelas A ocorrem antes da Janela B.'],
      [sec1, 'dump antes de qualquer escrita', 'executado antes de qualquer escrita, com SHA-256 registrado fora do repositório'],
      [sec2, 'conferência manual de schemas expostos', '**Conferência manual de schemas expostos na API (fora do verify)'],
      [sec3, 'parar se a 026 não resolver', 'Se qualquer uma for nula, parar sem alterar nada.'],
      [sec3, 'só conexão direta, sem pooler', 'Pooler, em qualquer modo (sessão ou transação, nem porta `6543`), é **proibido**'],
      [sec3, 'editor SQL proibido', 'o editor SQL do Supabase fica **proibido** para aplicar a migração'],
      [sec3, 'uma migração não libera a outra', 'não executar a `026` nem a `031`, e o sucesso da `030` **não** libera a `031` na mesma janela'],
      [sec3, 'transação da própria migração', 'A migração mantém seus próprios `BEGIN` e `COMMIT` (sem `--single-transaction`)'],
      [sec3, 'parar se o psql falhar', '**não** rodar o `verify`, **não** rodar nenhum outro SQL e seguir a Seção 4.'],
      [sec4, 'desfazimento antes do COMMIT', 'se a falha ocorrer antes do `COMMIT`, a transação é desfeita automaticamente'],
      [sec4, 'COMMIT inconclusivo', 'o operador **não executa nenhum SQL** — nem de correção, nem de conferência — até obter **autorização explícita da product owner**'],
      [sec4, 'correção para frente após COMMIT', 'a correção é para frente'],
      [sec4, 'sem restauração de banco', '**Não** há restauração de banco como caminho de volta.'],
      [sec4, 'retorno do front por branch e commit fixos', '`prod/rollback-7101b9a`, fixada no commit `7101b9a2a4f794b4fda6bbd8af299b18fb932406`'],
    ];
    for (const [secao, nome, trecho] of clausulas) {
      assert.ok(secao.includes(trecho), `DEPLOY_PROCEDURE_030.md perdeu a cláusula: ${nome}`);
    }

    // c) Ordem das etapas da Seção 3 por índice: Janela A -> confirmar pré-condições -> 026 -> 030 -> verify -> Janela B -> deploy front -> verificação funcional
    const posJanelaA = sec3.indexOf('### Janela A — Equalização do banco (sem deploy de front)');
    const posPrecondA = sec3.indexOf('Confirmar pré-condições (');
    const pos026Check = sec3.indexOf('to_regprocedure(\'public.update_event_item(uuid,uuid,uuid,uuid,text,integer,integer,uuid,uuid,timestamptz)\')');
    const posApply030 = sec3.indexOf('psql "<conexão>" -v ON_ERROR_STOP=1 -f docs/sql/run_030.sql');
    const posVerify = sec3.indexOf('Somente após confirmar código de saída `0` do `psql`, rodar `docs/sql/030_verify_church_liturgy_leaders.sql`');
    const posJanelaB = sec3.indexOf('### Janela B — Deploy do front-end (banco já na versão nova)');
    const posFront = sec3.indexOf('Publicar o front-end novo.');
    const posFunc = sec3.indexOf('Executar a verificação funcional imediatamente depois, pela product owner com a própria conta (`authenticated`)');
    assert.ok(
      posJanelaA > -1 && posPrecondA > posJanelaA && pos026Check > posPrecondA && posApply030 > pos026Check && posVerify > posApply030 && posJanelaB > posVerify && posFront > posJanelaB && posFunc > posFront,
      'Seção 3 deve preservar a ordem: Janela A -> pré-condições -> conferência 026 -> aplicação 030 -> verify 030 -> Janela B -> deploy front -> verificação funcional'
    );

    // d) Seção 3 não contém a migração do outro PR (reprova se 031 aparecer como script na Seção 3)
    assert.equal(sec3.includes('docs/sql/031_update_church_member_admin.sql'), false, 'Seção 3 do 030 não pode conter o script da 031');

    // e) Runner docs/sql/run_030.sql existe, valida exatamente os predicados de current_user e search_path seguidos de RAISE EXCEPTION antes de \ir 030, sem SQL após \ir e sem --single-transaction no comando
    const rolePredicate = "if v_user <> 'postgres' then";
    const roleRaise = "raise exception 'Papel executor inesperado: current_user=% (esperado: postgres). Abortando antes de qualquer alteracao.', v_user;";
    const searchPathPredicate = "if 'auth' = any(current_schemas(false)) or not ('public' = any(current_schemas(false))) then";
    const searchPathRaise = "raise exception 'search_path incompativel na conexao executora: search_path=% (esperado: incluir public e nao incluir auth). Abortando antes de qualquer alteracao.', v_search_path;";
    const includeLine = '\\ir 030_church_liturgy_leaders.sql';
    const hasValidRunnerGuards = (text) => {
      const posOnErrorStop = text.indexOf('\\set ON_ERROR_STOP on');
      const posRolePred = text.indexOf(rolePredicate);
      const posRoleRaise = text.indexOf(roleRaise);
      const posSpPred = text.indexOf(searchPathPredicate);
      const posSpRaise = text.indexOf(searchPathRaise);
      const posInclude = text.indexOf(includeLine);
      if (
        posOnErrorStop === -1 ||
        posRolePred <= posOnErrorStop ||
        posRoleRaise <= posRolePred ||
        posSpPred <= posRoleRaise ||
        posSpRaise <= posSpPred ||
        posInclude <= posSpRaise
      ) {
        return false;
      }
      return text.slice(posInclude + includeLine.length).trim() === '';
    };
    const runner030 = fs.readFileSync(path.resolve('docs/sql/run_030.sql'), 'utf8').replace(/\r\n/g, '\n');
    assert.equal(
      hasValidRunnerGuards(runner030),
      true,
      'docs/sql/run_030.sql deve configurar ON_ERROR_STOP, validar predicados exatos de current_user e search_path com seus RAISE EXCEPTION e incluir 030 via \\ir sem SQL posterior'
    );
    // Testes negativos em memória (sem alterar arquivo em disco): desativar qualquer guarda deve reprovar
    assert.equal(
      hasValidRunnerGuards(runner030.replace(rolePredicate, 'if false then')),
      false,
      'Teste negativo: desativar guarda de papel com if false then deve reprovar'
    );
    assert.equal(
      hasValidRunnerGuards(runner030.replace(searchPathPredicate, 'if false then')),
      false,
      'Teste negativo: desativar guarda de search_path com if false then deve reprovar'
    );
    assert.equal(
      sec3.includes('psql "<conexão>" --single-transaction'),
      false,
      'Comando psql da Seção 3 não pode usar --single-transaction'
    );

    // f) Estado autorizado entre as janelas registra os dois códigos por RPC (P0020 para create_church_event e 23503 para create_church_event_edition)
    assert.ok(
      sec3.includes('`create_church_event` (legada) retorna `P0020`') && sec3.includes('`create_church_event_edition` retorna `23503`'),
      'Estado entre janelas da 030 deve registrar P0020 para create_church_event e 23503 para create_church_event_edition'
    );
  });

  // Reprova se a Janela B aparecer antes da Janela A no documento DEPLOY_PROCEDURE_030.md
  // (caso reprovado: texto com "### Janela B" antes de "### Janela A").
  test('Ordem estrita Janela A antes da Janela B em DEPLOY_PROCEDURE_030.md (#150)', () => {
    const hasJanelaABeforeB = (text) => {
      const idxA = text.indexOf('### Janela A');
      const idxB = text.indexOf('### Janela B');
      return idxA > -1 && idxB > -1 && idxA < idxB;
    };
    const proc = fs.readFileSync(path.resolve('docs/sql/DEPLOY_PROCEDURE_030.md'), 'utf8');
    assert.equal(hasJanelaABeforeB(proc), true, 'Janela A deve preceder Janela B em DEPLOY_PROCEDURE_030.md');
    assert.equal(hasJanelaABeforeB('### Janela B\n...\n### Janela A\n'), false, 'Deve reprovar quando Janela B aparece antes de Janela A');
  });

  // Reprova se a Janela A da 031 aparecer antes da Janela A da 030 na Seção 1,
  // ou se a Janela B aparecer antes de qualquer uma das duas
  // (casos reprovados: "A Janela A da 031 ... A Janela A da 030" e "Janela B ... Janela A da 030 ... Janela A da 031").
  test('Ordem das duas Janelas A (030 antes da 031) e Janela B depois na Seção 1 de DEPLOY_PROCEDURE_030.md (#150)', () => {
    const hasValidWindowOrder = (sec1Text) => {
      const idxA030 = sec1Text.indexOf('A Janela A da `030`');
      const idxA031 = sec1Text.indexOf('a Janela A da `031`');
      const idxB = sec1Text.indexOf('A Janela B só começa com as duas Janelas A aprovadas.');
      return idxA030 > -1 && idxA031 > idxA030 && idxB > idxA031;
    };
    const proc = fs.readFileSync(path.resolve('docs/sql/DEPLOY_PROCEDURE_030.md'), 'utf8').replace(/\r\n/g, '\n');
    const sec1 = proc.slice(proc.indexOf('## 1. Janelas e regras fixas\n'), proc.indexOf('## 2. Pré-condições\n'));
    assert.equal(hasValidWindowOrder(sec1), true, 'Seção 1 deve ordenar Janela A da 030 -> Janela A da 031 -> Janela B');
    assert.equal(
      hasValidWindowOrder('a Janela A da `031` ... A Janela A da `030` ... A Janela B só começa com as duas Janelas A aprovadas.'),
      false,
      'Deve reprovar se Janela A da 031 aparecer antes da Janela A da 030'
    );
    assert.equal(
      hasValidWindowOrder('A Janela B só começa com as duas Janelas A aprovadas. ... A Janela A da `030` ... a Janela A da `031`'),
      false,
      'Deve reprovar se Janela B aparecer antes de qualquer das duas Janelas A'
    );
  });

  // Hash só do que não deve mudar. O procedimento saiu daqui na #199: ele recebe registros da execução,
  // então segui-lo mudava o hash. A aprovação do PO fica registrada na issue, com o SHA-256 do texto.
  test('Integridade SHA-256 do arquivo run_030.sql (#150)', () => {
    const APPROVED_RUNNER_SHA256 = 'bf44a11817b27291ec3af30ba25188d4d412cd99b2a8f8e7aa7cd2c43d72610c';
    const sha256 = (text) => crypto.createHash('sha256').update(text.replace(/\r\n/g, '\n'), 'utf8').digest('hex');

    const runner = fs.readFileSync(path.resolve('docs/sql/run_030.sql'), 'utf8');
    assert.equal(
      sha256(runner),
      APPROVED_RUNNER_SHA256,
      'docs/sql/run_030.sql diverge do hash SHA-256 aprovado; qualquer alteração exige nova aprovação e atualização do hash'
    );
  });
});
