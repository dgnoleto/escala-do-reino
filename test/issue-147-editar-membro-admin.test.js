import { describe, test } from 'node:test';
import assert from 'node:assert/strict';
import { build } from 'esbuild';
import React from 'react';
import TestRenderer, { act } from 'react-test-renderer';
import { pathToFileURL } from 'node:url';
import path from 'node:path';
import fs from 'node:fs';
import {
  validateMemberEmail,
  validateMemberUpdateReceipt,
  dispatchMemberUpdate,
  isDefinitiveServerError,
} from '../src/utils/memberCommandService.js';

const CHURCH_ID = '00000000-0000-4000-8000-000000000147';
const ADMIN_UID = '00000000-0000-4000-8000-000000000010';
const MEMBER_UNVALIDATED_ID = '00000000-0000-4000-8000-000000000021';
const MEMBER_VALIDATED_ID = '00000000-0000-4000-8000-000000000022';

const cacheDir = path.resolve('node_modules/.cache');
fs.mkdirSync(cacheDir, { recursive: true });
const bundlePath = path.join(cacheDir, `issue-147-members-edit-${Date.now()}.bundle.mjs`);

if (typeof globalThis.window === 'undefined') {
  globalThis.window = {
    addEventListener: () => {},
    removeEventListener: () => {},
    sessionStorage: {
      getItem: () => null,
      setItem: () => {},
      removeItem: () => {},
      key: () => null,
      length: 0,
    },
    location: { search: '', href: 'https://teste.plataformadoreino.com/', pathname: '/' },
    history: { replaceState: () => {} },
  };
}
if (typeof globalThis.navigator === 'undefined') {
  globalThis.navigator = { onLine: true };
} else {
  Object.defineProperty(globalThis.navigator, 'onLine', { value: true, configurable: true });
}

let activeRpcHandler = async () => ({ data: [], error: null });
let activeAuthValue = {
  session: { user: { id: ADMIN_UID } },
  churchAccess: { church_id: CHURCH_ID, church_name: 'Teste A', is_admin: true, member_id: 'm-admin', display_name: 'Admin' },
  authState: 'access_granted',
  getAuthSnapshot: () => ({ userId: ADMIN_UID, churchId: CHURCH_ID }),
  getLiveChurchAccess: () => activeAuthValue.churchAccess,
};

globalThis.__ISSUE_147_MOCK__ = {
  getAuth: () => activeAuthValue,
  getSupabase: () => ({
    schema: () => ({
      rpc: (fn, params) => activeRpcHandler(fn, params),
    }),
  }),
};

await build({
  stdin: {
    contents: `export { default as MembersPage } from './src/components/MembersPage.jsx';`,
    resolveDir: process.cwd(),
    loader: 'jsx',
  },
  bundle: true,
  format: 'esm',
  platform: 'node',
  outfile: bundlePath,
  external: ['react', 'react-dom', 'lucide-react', '@supabase/supabase-js'],
  jsx: 'automatic',
  plugins: [
    {
      name: 'mock-auth-and-supabase-147',
      setup(buildObj) {
        buildObj.onResolve({ filter: /context\/AuthContext$/ }, () => ({ path: 'mock-auth', namespace: 'mock' }));
        buildObj.onResolve({ filter: /lib\/supabaseClient$/ }, () => ({ path: 'mock-supabase', namespace: 'mock' }));
        buildObj.onLoad({ filter: /^mock-auth$/, namespace: 'mock' }, () => ({
          contents: `export const useAuth = () => globalThis.__ISSUE_147_MOCK__.getAuth();`,
          loader: 'js',
        }));
        buildObj.onLoad({ filter: /^mock-supabase$/, namespace: 'mock' }, () => ({
          contents: `export const supabase = new Proxy({}, { get: (_, prop) => globalThis.__ISSUE_147_MOCK__.getSupabase()[prop] });`,
          loader: 'js',
        }));
      },
    },
  ],
});

const { MembersPage } = await import(pathToFileURL(bundlePath).href);

// Recibo canônico SEM e-mail em texto puro (Achado #9 Codex)
function makeUpdateReceipt(params, isValidated = false) {
  return {
    data: [{
      command_id: params.p_command_id,
      action: 'update_church_member_admin',
      church_id: params.p_church_id,
      result_member_id: params.p_member_id,
      result_payload: {
        member_id: params.p_member_id,
        display_name: params.p_display_name,
        email_changed: Boolean(params.p_email),
        pending_invitations_updated: params.p_email ? 1 : 0,
        email_locked: isValidated,
        status: 'active',
        updated_at: '2026-12-12T20:20:00.000000Z',
      },
      created_at: '2026-12-12T20:20:00Z',
    }],
    error: null,
  };
}

describe('Issue #147 — Editar dados de membro somente para administrador (pós-revisão Codex)', () => {
  test('Validações puras: e-mail em branco = sem alteração, versão obrigatória, recibo sem e-mail puro, erros 42501/P0026 e limite de 120 caracteres', async () => {
    const blankEmail = validateMemberEmail('   ');
    assert.equal(blankEmail.valid, true);
    assert.equal(blankEmail.normalized, null);
    assert.equal(blankEmail.unchanged, true);
    assert.equal(validateMemberEmail('  Teste.User@Exemplo.COM  ').normalized, 'teste.user@exemplo.com');
    assert.equal(validateMemberEmail('email-invalido').valid, false);

    assert.equal(isDefinitiveServerError({ code: '42501', message: 'Acesso administrativo não autorizado nesta igreja.' }), true);
    assert.equal(isDefinitiveServerError({ code: 'P0026', message: 'E-mail travado após resgate do convite' }), true);

    const calls = [];
    const mockSupabase = {
      schema: () => ({
        rpc: async (fn, params) => {
          calls.push({ fn, params });
          return { data: null, error: { code: '42501', message: 'Acesso administrativo não autorizado nesta igreja.' } };
        },
      }),
    };

    // Sem precondição de versão (expectedUpdatedAt) -> bloqueado antes da RPC
    const noVersion = await dispatchMemberUpdate({
      supabase: mockSupabase,
      churchId: CHURCH_ID,
      memberId: MEMBER_UNVALIDATED_ID,
      displayName: 'Nome Válido',
      expectedUpdatedAt: '',
    });
    assert.equal(noVersion.success, false);
    assert.equal(calls.length, 0);

    // Nome > 120 caracteres -> bloqueado antes da RPC
    const tooLong = await dispatchMemberUpdate({
      supabase: mockSupabase,
      churchId: CHURCH_ID,
      memberId: MEMBER_UNVALIDATED_ID,
      displayName: 'A'.repeat(121),
      expectedUpdatedAt: '2026-12-12T10:00:00.000000Z',
    });
    assert.equal(tooLong.success, false);
    assert.equal(calls.length, 0);

    // Chamada direta recusada pelo servidor com 42501 uniforme
    const forbidden = await dispatchMemberUpdate({
      supabase: mockSupabase,
      churchId: CHURCH_ID,
      memberId: MEMBER_UNVALIDATED_ID,
      displayName: 'Nome Válido',
      email: 'novo@exemplo.com',
      expectedUpdatedAt: '2026-12-12T10:00:00.000000Z',
      commandId: 'cmd-42501',
    });
    assert.equal(forbidden.success, false);
    assert.equal(forbidden.uncertain, false);
    assert.equal(forbidden.code, '42501');
    assert.equal(calls.length, 1);

    // Recibo sem updated_at ou email_changed é rejeitado
    assert.equal(validateMemberUpdateReceipt([], 'cmd-1', CHURCH_ID, MEMBER_UNVALIDATED_ID), null);
  });

  test('MembersPage: admin edita nome e e-mail pré-resgate (recarregando lista autorizada); e-mail em branco envia null; membro resgatado trava e-mail e avisa sobre não herdar histórico e liderança em evento aberto', async () => {
    const rpcCalls = [];
    const membersDb = [
      {
        member_id: MEMBER_UNVALIDATED_ID,
        display_name: 'Membro Pendente',
        email: 'antigo@exemplo.com',
        status: 'active',
        updated_at: '2026-12-12T10:00:00.000000Z',
        is_validated: false,
        email_locked: false,
        has_redeemed_invitation: false,
        has_active_access: false,
        is_admin: false,
        is_current_user: false,
      },
      {
        member_id: MEMBER_VALIDATED_ID,
        display_name: 'Membro Resgatado',
        email: 'resgatado@exemplo.com',
        status: 'active',
        updated_at: '2026-12-12T10:00:00.000000Z',
        is_validated: true,
        email_locked: true,
        has_redeemed_invitation: true,
        has_active_access: true,
        is_admin: false,
        is_current_user: false,
      },
    ];

    activeAuthValue = {
      session: { user: { id: ADMIN_UID } },
      churchAccess: { church_id: CHURCH_ID, church_name: 'Teste A', is_admin: true, member_id: 'm-admin', display_name: 'Admin' },
      authState: 'access_granted',
      getAuthSnapshot: () => ({ userId: ADMIN_UID, churchId: CHURCH_ID }),
      getLiveChurchAccess: () => activeAuthValue.churchAccess,
    };

    activeRpcHandler = async (fn, params) => {
      rpcCalls.push({ fn, params });
      if (fn === 'list_church_members_admin') {
        return { data: [{ items: membersDb.map(m => ({ ...m })), total_count: membersDb.length }], error: null };
      }
      if (fn === 'update_church_member_admin') {
        const target = membersDb.find(m => m.member_id === params.p_member_id);
        target.display_name = params.p_display_name;
        if (!target.email_locked && params.p_email !== null) {
          target.email = params.p_email;
        }
        target.updated_at = '2026-12-12T20:20:00.000000Z';
        return makeUpdateReceipt(params, target.email_locked);
      }
      return { data: [], error: null };
    };

    let renderer;
    await act(async () => {
      renderer = TestRenderer.create(React.createElement(MembersPage, { onBack: () => {} }));
    });

    // 1. Admin edita nome e e-mail do membro não resgatado
    const editBtnPending = renderer.root.findByProps({ id: `btn-edit-member-${MEMBER_UNVALIDATED_ID}` });
    await act(async () => {
      editBtnPending.props.onClick();
    });

    const nameInput = renderer.root.findByProps({ id: 'edit-member-name' });
    const emailInput = renderer.root.findByProps({ id: 'edit-member-email' });
    assert.equal(emailInput.props.disabled, false);
    assert.match(JSON.stringify(renderer.root.findByProps({ id: 'notice-edit-email-unlocked' }).children), /em branco/i);

    await act(async () => {
      nameInput.props.onChange({ target: { value: 'Membro Pendente Editado' } });
      emailInput.props.onChange({ target: { value: 'novo.pendente@exemplo.com' } });
    });

    const modalForm = renderer.root.findByProps({ id: 'modal-edit-member' }).findByType('form');
    await act(async () => {
      await modalForm.props.onSubmit({ preventDefault: () => {} });
    });

    const updateCall = rpcCalls.find(c => c.fn === 'update_church_member_admin' && c.params.p_member_id === MEMBER_UNVALIDATED_ID);
    assert.ok(updateCall);
    assert.equal(updateCall.params.p_display_name, 'Membro Pendente Editado');
    assert.equal(updateCall.params.p_email, 'novo.pendente@exemplo.com');
    assert.equal(updateCall.params.p_expected_updated_at, '2026-12-12T10:00:00.000000Z');

    const treeJson = JSON.stringify(renderer.toJSON());
    assert.match(treeJson, /Membro Pendente Editado/);
    assert.match(treeJson, /novo\.pendente@exemplo\.com/);

    // 2. Membro com convite resgatado: e-mail travado + aviso explícito de histórico não herdado + evento aberto
    const editBtnValidated = renderer.root.findByProps({ id: `btn-edit-member-${MEMBER_VALIDATED_ID}` });
    await act(async () => {
      editBtnValidated.props.onClick();
    });

    const lockedEmailInput = renderer.root.findByProps({ id: 'edit-member-email' });
    assert.equal(lockedEmailInput.props.disabled, true);
    const lockedTreeText = JSON.stringify(renderer.toJSON());
    assert.match(lockedTreeText, /não herda o histórico/i);
    assert.match(lockedTreeText, /líder de liturgia/i);
    assert.match(lockedTreeText, /remova-o do evento antes/i);

    // Salva apenas o nome do membro resgatado -> envia p_email: null ("sem alteração")
    const lockedNameInput = renderer.root.findByProps({ id: 'edit-member-name' });
    await act(async () => {
      lockedNameInput.props.onChange({ target: { value: 'Membro Resgatado Renomeado' } });
    });
    const modalForm2 = renderer.root.findByProps({ id: 'modal-edit-member' }).findByType('form');
    await act(async () => {
      await modalForm2.props.onSubmit({ preventDefault: () => {} });
    });
    const updateValidatedCall = rpcCalls.find(c => c.fn === 'update_church_member_admin' && c.params.p_member_id === MEMBER_VALIDATED_ID);
    assert.ok(updateValidatedCall);
    assert.equal(updateValidatedCall.params.p_email, null, 'Membro travado deve enviar p_email null (sem alteração)');
  });

  test('MembersPage (CA3): membro comum e líder de equipe (is_admin: false) NÃO veem ação Editar', async () => {
    activeAuthValue = {
      session: { user: { id: '00000000-0000-4000-8000-000000000099' } },
      churchAccess: { church_id: CHURCH_ID, church_name: 'Teste A', is_admin: false, member_id: 'm-comum', display_name: 'Membro Comum' },
      authState: 'access_granted',
      getAuthSnapshot: () => ({ userId: '00000000-0000-4000-8000-000000000099', churchId: CHURCH_ID }),
      getLiveChurchAccess: () => activeAuthValue.churchAccess,
    };

    let renderer;
    await act(async () => {
      renderer = TestRenderer.create(React.createElement(MembersPage, { onBack: () => {} }));
    });

    const editBtns = renderer.root.findAll(n => n.type === 'button' && String(n.props?.id || '').startsWith('btn-edit-member-'));
    assert.equal(editBtns.length, 0);
    assert.match(JSON.stringify(renderer.toJSON()), /Acesso Restrito/);
  });

  test('Contrato SQL 031, verify e preflight (#147)', () => {
    const sql = fs.readFileSync(path.resolve('docs/sql/031_update_church_member_admin.sql'), 'utf8');
    const verifySql = fs.readFileSync(path.resolve('docs/sql/031_verify_update_church_member_admin.sql'), 'utf8');
    const rehearsalSql = fs.readFileSync(path.resolve('docs/sql/031_rehearsal_update_church_member_admin.sql'), 'utf8');
    const preflightSql = fs.readFileSync(path.resolve('docs/sql/031_preflight_update_church_member_admin.sql'), 'utf8');

    // Achado #1 (2ª rodada): ZERO UPDATE auth.users + predicado unificado 5 condições em listagem e mutação
    assert.equal(/update\s+auth\.users/i.test(sql), false, 'SQL 031 não pode alterar auth.users');
    assert.match(sql, /redeemed_at is not null/i);
    assert.match(sql, /errcode = 'P0026'/i);
    const listSection = sql.slice(sql.indexOf('create or replace function public.list_church_members_admin'), sql.indexOf('create or replace function public.update_church_member_admin'));
    const mutSection = sql.slice(sql.indexOf('create or replace function public.update_church_member_admin'));
    assert.match(listSection, /ai\.recipient_email[\s\S]*auth\.users/i, 'list_church_members_admin deve verificar recipient_email de convite pendente em auth.users');
    assert.match(listSection, /m\.contact_email[\s\S]*ai\.recipient_email/i, 'list_church_members_admin deve verificar divergência contact_email vs recipient_email');
    assert.match(mutSection, /ai\.recipient_email[\s\S]*auth\.users/i, 'update_church_member_admin deve verificar recipient_email de convite pendente em auth.users');
    assert.match(mutSection, /v_target_member\.contact_email[\s\S]*ai\.recipient_email/i, 'update_church_member_admin deve verificar divergência contact_email vs recipient_email');

    // Achado #2 (3ª/4ª rodada): ordem física alinhada à SQL 028 + revisão monotônica independente de statement_timestamp()
    assert.match(sql, /church_admin_continuity/);
    assert.match(sql, /escala_elegibilidade_email:/);
    assert.match(sql, /escala_elegibilidade_usuario:/);
    assert.match(sql, /ORDEM FÍSICA GLOBAL DE LOCKS/i);
    assert.match(sql, /JUSTIFICATIVA DE COMPATIBILIDADE DE LOCKS COM O RESGATE DA SQL 028/i);
    const authSharePos = mutSection.search(/from auth\.users u[\s\S]{0,350}for share;/i);
    const emailAdvPos = mutSection.indexOf("escala_elegibilidade_email:");
    assert.ok(authSharePos > -1 && emailAdvPos > -1 && authSharePos < emailAdvPos, 'auth.users FOR SHARE deve preceder advisories de e-mail/usuário (alinhado à SQL 028)');
    assert.match(mutSection, /greatest\(clock_timestamp\(\),\s*m\.updated_at\s*\+\s*interval\s*'1 microsecond'\)/i);
    assert.match(mutSection, /returning m\.updated_at into v_now/i);
    assert.match(mutSection, /v_now <= v_target_member\.updated_at/i);

    // Achado #4 (4ª/5ª rodada): fixtures canônicas + 2 admins + ensaio mesmo comando
    assert.match(rehearsalSql, /insert into app_private\.churches \(id, name, timezone, default_duration_policy, status\)/i);
    assert.match(rehearsalSql, /v_admin2_user/);
    assert.match(rehearsalSql, /granted_by_user_id/);
    assert.match(rehearsalSql, /interval '72 hours'/);
    assert.match(rehearsalSql, /SAME_STATEMENT_MONOTONIC_P0019_OK/);
    assert.match(rehearsalSql, /Replay após revogação/i);
    assert.match(rehearsalSql, /divergente/i);

    // Achado #6 (4ª/5ª/6ª rodada): verify cobre 35/35 constraints, trigger BEFORE UPDATE FOR EACH ROW ligado a tgfoid canônico, allowlist estrita postgres e 100% do inventário automático
    assert.match(verifySql, /raise exception 'VERIFY 031 FALHOU/i);
    assert.match(verifySql, /DELIMITAÇÃO EXPLÍCITA DE ESCOPO/i);
    assert.match(verifySql, /pg_get_constraintdef/i);
    assert.match(verifySql, /access_invitations_redemption_time/);
    assert.match(verifySql, /access_invitations_revocation_time/);
    assert.match(verifySql, /church_access_revocation_time/);
    assert.match(verifySql, /members_touch_updated_at/);
    assert.match(verifySql, /v_actual_tgtype <> 19/);
    assert.match(verifySql, /v_actual_tgfoid <> v_expected_tgfoid/);
    assert.match(verifySql, /a\.grantee::regrole::text <> 'postgres'/i);
    assert.match(verifySql, /v_overload_count <> 1/i);
    assert.match(verifySql, /aclexplode\(v_proacl\)/i);
    assert.match(verifySql, /aclexplode\(v_effective_relacl\)/i);
    assert.match(verifySql, /universo SECURITY DEFINER/i);
    assert.match(verifySql, /MAINTAIN/);
    assert.match(verifySql, /pgrst\.db\\_schemas/i);

    // Achado #7 (4ª rodada): preflight executável PRÉ e PÓS-031 via to_jsonb(m)->>'contact_email'
    assert.match(preflightSql, /PRE_031_SEM_CONTACT_EMAIL/);
    assert.match(preflightSql, /POS_031_COM_CONTACT_EMAIL/);
    assert.match(preflightSql, /to_jsonb\(m\)->>'contact_email'/);
    assert.match(preflightSql, /open_invitations_linked_to_auth_users/);
    assert.match(preflightSql, /members_with_contact_diverging_from_open_invitation/);
    assert.match(preflightSql, /diagnostic_open_invitations_without_contact_email/);
    assert.match(preflightSql, /NÃO extrapolar/i);

    // Garantias preservadas da 1ª rodada
    assert.match(sql, /p_expected_updated_at text\s*\)/);
    assert.match(sql, /Precondição de versão \(p_expected_updated_at\) é obrigatória/i);
    assert.match(sql, /c_auth_err constant text := 'Acesso administrativo não autorizado nesta igreja\.'/);
    assert.equal(/'email', case when v_email_changed/i.test(sql), false);
  });

  test('Contrato de ordem e condições de DEPLOY_PROCEDURE_031.md (#147)', () => {
    const proc = fs.readFileSync(path.resolve('docs/sql/DEPLOY_PROCEDURE_031.md'), 'utf8');
    const sec3Start = proc.indexOf('## 3. Sequência');
    const sec4Start = proc.indexOf('## 4. Caminho de volta');
    assert.ok(sec3Start > -1 && sec4Start > sec3Start, 'Seções 3 e 4 devem existir em ordem');
    const sec3 = proc.slice(sec3Start, sec4Start);
    const step1End = sec3.indexOf('\n2. ');
    assert.ok(step1End > -1, 'Etapa 1 e Etapa 2 devem existir na Seção 3');
    const step1 = sec3.slice(0, step1End);

    // a) Conferência da 026 antes de qualquer aplicação de migration
    const pos026Check = step1.indexOf('pg_get_function_identity_arguments');
    const posApply031 = step1.indexOf('docs/sql/031_update_church_member_admin.sql');
    assert.ok(pos026Check > -1 && posApply031 > pos026Check, 'Conferência da 026 deve preceder aplicação da 031');

    // b) Etapa 1 não contém instrução de aplicar a 026
    const instructsApply026 = (text) => text
      .split(/\r?\n/)
      .map(line => line.replace(/(?:não|nao)\s+(?:executar|reaplicar|aplicar)[^)\r\n]*\)?/gi, ''))
      .some(line => /\baplicar\b/i.test(line) && /(?:^|[\s`/]|(?:\b(?:a|o)\s+))026(?!\d)/i.test(line));
    assert.equal(instructsApply026(sec3), false, 'Seção 3 não pode instruir aplicar a 026');
    for (const forbidden of [
      '1. Aplicar `docs/sql/026_event_program_editing.sql` e `docs/sql/030_church_liturgy_leaders.sql`.',
      'Aplicar 026 e 030.',
      'Aplicar a 026.',
      'Aplicar o 026 antes da 030.',
    ]) {
      assert.equal(instructsApply026(forbidden), true, `Deveria detectar instrução proibida: ${forbidden}`);
    }
    for (const allowed of [
      '- c) Aplicar somente docs/sql/030_church_liturgy_leaders.sql (não executar a 026 nem a 031).',
      'Conferir que o 026 está presente sem reaplicá-lo.',
      'Se não estiver, parar: o `026` deve ser aplicado em janela separada.',
    ]) {
      assert.equal(instructsApply026(allowed), false, `Não deveria rejeitar texto permitido: ${allowed}`);
    }

    // c) Parada explícita quando 026 ausente ou divergente
    assert.match(step1, /\bparar\b/i);

    // d) Etapa 1 aplica somente a 031 (e não o arquivo da 030)
    assert.ok(posApply031 > -1);
    assert.equal(step1.includes('030_church_liturgy_leaders.sql'), false);

    // e) Ordem na Seção 3: conferência 026 -> aplicação 031 -> verify 031 -> deploy front-end -> verificação funcional
    const posVerify = sec3.indexOf('031_verify_update_church_member_admin.sql');
    const posFront = sec3.indexOf('deploy do front-end');
    const posFunc = sec3.indexOf('verificação funcional');
    assert.ok(
      pos026Check < posApply031 && posApply031 < posVerify && posVerify < posFront && posFront < posFunc,
      'Seção 3 deve preservar a ordem: conferência 026 -> 031 -> verify 031 -> front-end -> verificação funcional'
    );

    // f) Seção 3 não contém "restaurar" nem "backup" na pré-condição de parada
    assert.equal(/\brestaurar\b|\bbackup\b/i.test(sec3), false, 'Restauração/backup pertencem apenas à Seção 4');

    // g) Conferência de search_path aparece na Etapa 1
    assert.match(step1, /show search_path/i);
  });
});
