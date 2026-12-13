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

  // Reprova regressão caso Seções 1, 3 ou 4 sejam alteradas (ex.: aplicar 026, omitir to_regprocedure,
  // reordenar Janela A/B ou etapas, juntar 030 e 031 na mesma janela ou omitir restauração condicionada ao COMMIT).
  test('Contrato de ordem e condições de DEPLOY_PROCEDURE_031.md (#147)', () => {
    const proc = fs.readFileSync(path.resolve('docs/sql/DEPLOY_PROCEDURE_031.md'), 'utf8').replace(/\r\n/g, '\n');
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
    const sec3 = proc.slice(sec3Start, sec4Start);
    const sec4 = proc.slice(sec4Start, sec5Start);

    // Texto exato da Seção 1 (reprova se janelas ou regras fixas forem alteradas)
    const expectedSec1 = [
      '## 1. Janelas e regras fixas',
      '',
      '- **Janela A (equalização do banco, sem front):** sábado **26/12/2026**, sem deploy de front-end:',
      '  - A `030` começa às **10:30**.',
      '  - A `031` só começa após o `verify` da `030` aprovado e após o dump manual da `031`, e precisa estar concluída até **11:00**.',
      '  - Se a `031` não puder ser concluída até **11:00**, ela **não** é aplicada naquele dia e fica reagendada (`[reagendamento da 031 a registrar pelo operador]`).',
      '- **Janela B (deploy do front-end, banco já na versão nova):** segunda-feira **28/12/2026 às 19:00**, deploy normal do front-end.',
      '- **Regras fixas:**',
      '  - A `030` e a `031` **nunca** entram na mesma janela. Se uma das duas falhar, a outra não entra.',
      '  - A Janela A da `030` acontece primeiro; a Janela A da `031` só começa depois que a da `030` estiver aprovada (com `verify` da `030` aprovado) e após o dump manual da `031`, respeitando o limite das **11:00**.',
      '  - As duas Janelas A ocorrem antes da Janela B.',
      '  - Cada Janela A tem seu próprio dump manual (`pg_dump` em formato custom) executado antes de qualquer escrita, com SHA-256 registrado fora do repositório, apenas como seguro extra (sem garantia de retorno ao estado anterior).',
      '  - A Janela B só começa com as duas Janelas A aprovadas.',
      '  - O caminho de volta segue estritamente a Seção 4 (desfazimento automático antes do `COMMIT` e correção para frente após `COMMIT`, sem restauração de banco).',
    ].join('\n');
    assert.ok(sec1.includes(expectedSec1), 'Seção 1 deve corresponder exatamente ao texto aprovado');

    // a) Texto exato da Seção 3, Etapa 2 da Janela A (reprova se 026 voltar a ser aplicada ou to_regprocedure mudar)
    const expectedStep2 = [
      '  2. **Conferência da 026 e aplicação exclusiva da 031** *(evidência: `026 confirmado aplicado no piloto em 2026-12-13 por consulta de leitura`)*:',
      '     - a) Conferir no alvo que a `026` está presente com resolução positiva das duas assinaturas usando `to_regprocedure`:',
      '       ```sql',
      '       select',
      '         to_regprocedure(\'public.update_event_item(uuid,uuid,uuid,uuid,text,integer,integer,uuid,uuid,timestamptz)\') as update_event_item,',
      '         to_regprocedure(\'public.remove_event_item(uuid,uuid,uuid,uuid,timestamptz)\') as remove_event_item;',
      '       ```',
      '       - Esperado: as duas colunas não nulas. Se qualquer uma for nula, parar sem alterar nada. Se a consulta falhar, parar sem alterar nada (a `026` deve ser tratada em janela separada, fora do escopo deste procedimento).',
      '     - b) **Execução única (checagem + aplicação) pelo `psql` na máquina do operador via runner `docs/sql/run_031.sql`:** executar a partir da **raiz do checkout revisado**, usando uma única invocação do `psql` exclusivamente com a **conexão direta ao banco** (`db.<ref>.supabase.co`, porta `5432`) que se encerra ao fim do comando, sem `SET ROLE` nem `SET search_path` fora do runner. Pooler, em qualquer modo (sessão ou transação, nem porta `6543`), é **proibido** para este procedimento, porque checagem e aplicação precisam estar na mesma sessão PostgreSQL. Usar `<conexão>` sem credenciais no texto; o editor SQL do Supabase fica **proibido** para aplicar a migração; não executar a `026` nem a `030`, e o sucesso da `031` **não** libera a `030` na mesma janela:',
      '       ```bash',
      '       psql "<conexão>" -v ON_ERROR_STOP=1 -f docs/sql/run_031.sql',
      '       ```',
      '       - Conteúdo esperado de `docs/sql/run_031.sql` (arquivo de procedimento, sem credenciais nem dados): `\\set ON_ERROR_STOP on`, bloco `DO $$ ... $$` que valida `current_user = \'postgres\'` e `search_path` (incluindo `public` e sem `auth`), abortando com `RAISE EXCEPTION` antes de qualquer alteração caso divergente, seguido de `\\ir 031_update_church_member_admin.sql` (caminho relativo ao próprio runner).',
      '       - A migração mantém seus próprios `BEGIN` e `COMMIT` (sem `--single-transaction`): uma falha antes do `COMMIT` interrompe o arquivo e o encerramento da conexão descarta a transação não confirmada; nenhum SQL é executado depois do `COMMIT` na mesma invocação.',
      '     - c) **Conferir o código de saída do `psql` antes de rodar o `verify`:** no PowerShell (Windows), executar `echo $LASTEXITCODE` imediatamente após o `psql` e confirmar `0`; no Bash/sh (Linux/macOS), executar `echo $?` e confirmar `0`. Se o código de saída for diferente de `0` (erro), **não** rodar o `verify`, **não** rodar nenhum outro SQL e seguir a Seção 4.',
    ].join('\n');
    assert.ok(sec3.includes(expectedStep2), 'Etapa 2 da Janela A deve corresponder exatamente ao texto aprovado');

    // b) Texto exato da Seção 4 (reprova se perder desfazimento antes do COMMIT, parada em COMMIT inconclusivo, correção para frente após COMMIT, ou não restauração de banco)
    const expectedSec4 = [
      '## 4. Caminho de volta',
      '',
      '- **(a) Parada por pré-condição antes de qualquer alteração no banco** (por exemplo, falta de confirmação da product owner sobre sessões ativas, atividade recente no banco, horário incompatível com conclusão até **11:00**, `026` ausente ou divergente, ou `search_path` incompatível): encerra a tentativa sem alteração no banco e **sem** restauração (e registra o reagendamento da `031` quando aplicável).',
      '- **(b) Falha ou problema descoberto no banco após o início da execução nas Janelas A:**',
      '  - **Antes do `COMMIT`:** a migração executa em transação única (`BEGIN`/`COMMIT`); se a falha ocorrer antes do `COMMIT`, a transação é desfeita automaticamente, sem nenhuma ação adicional de restauração.',
      '  - **Perda de conexão ou resultado indefinido no `COMMIT` (inconclusivo):** o operador **não executa nenhum SQL** — nem de correção, nem de conferência — até obter **autorização explícita da product owner**. A leitura do estado, quando autorizada, é **somente leitura** e feita por ação autorizada. A decisão entre nova migração e reversão vem **depois** da identificação do estado, da revisão da mudança proposta e de autorização específica para executá-la.',
      '  - **Depois do `COMMIT` confirmado:** a correção é para frente — nova migração revisada ou script de reversão, decidido caso a caso após revisão e autorização específica. **Não** há restauração de banco como caminho de volta.',
      '  - O dump manual (`pg_dump`) realizado antes de cada janela, com SHA-256 registrado fora do repositório, permanece apenas como seguro extra; este procedimento não afirma que o dump garante o estado anterior.',
      '  - Caso o front-end novo já esteja publicado e incompatível, reverter o front-end para o último build conhecido (`7101b9a`).',
      '- **(c) Falha ou reprovação na Janela B (deploy do front-end):** reimplantar o último build de produção conhecido (commit `7101b9a`) e confirmar. **Não** há restauração de banco, porque a Janela B não altera o banco.',
    ].join('\n');
    assert.ok(sec4.includes(expectedSec4), 'Seção 4 deve corresponder exatamente ao texto aprovado');

    // c) Ordem das etapas da Seção 3 por índice: Janela A -> confirmar pré-condições -> 026 -> 031 -> verify -> Janela B -> deploy front -> verificação funcional
    const posJanelaA = sec3.indexOf('### Janela A — Equalização do banco (sem deploy de front)');
    const posPrecondA = sec3.indexOf('Confirmar pré-condições (`verify` da `030` aprovado, horário compatível com conclusão até **11:00**, confirmação da product owner sobre ausência de outras sessões ativas na base piloto, checagem de atividade recente sem atividade, DDL congelado e dump manual da `031` concluído com SHA-256 registrado fora do repositório).');
    const pos026Check = sec3.indexOf('to_regprocedure(\'public.update_event_item(uuid,uuid,uuid,uuid,text,integer,integer,uuid,uuid,timestamptz)\')');
    const posApply031 = sec3.indexOf('psql "<conexão>" -v ON_ERROR_STOP=1 -f docs/sql/run_031.sql');
    const posVerify = sec3.indexOf('Somente após confirmar código de saída `0` do `psql`, rodar `docs/sql/031_verify_update_church_member_admin.sql`');
    const posJanelaB = sec3.indexOf('### Janela B — Deploy do front-end (banco já na versão nova)');
    const posFront = sec3.indexOf('Fazer o deploy normal do front-end novo correspondente.');
    const posFunc = sec3.indexOf('Executar a verificação funcional imediatamente depois, pela product owner com a própria conta (`authenticated`)');
    assert.ok(
      posJanelaA > -1 && posPrecondA > posJanelaA && pos026Check > posPrecondA && posApply031 > pos026Check && posVerify > posApply031 && posJanelaB > posVerify && posFront > posJanelaB && posFunc > posFront,
      'Seção 3 deve preservar a ordem completa da Janela A e da Janela B'
    );

    // d) Seção 3 não contém a migração do outro PR como ação (reprova se 030 aparecer como script na Seção 3)
    assert.equal(sec3.includes('docs/sql/030_church_liturgy_leaders.sql'), false, 'Seção 3 do 031 não pode conter o script da 030');

    // Estado autorizado entre as janelas da Seção 3 (reprova se mencionar P0020/líderes ou omitir compatibilidade estática da 031 e referência à 030)
    const expectedInterWindowState = '- **Estado autorizado entre as janelas:** banco na versão nova e front antigo no ar, com compatibilidade verificada por leitura estática do front (`list_church_members_admin` mantém assinatura e retorno, e as chamadas em `MembersPage.jsx` e `TeamsPage.jsx` seguem válidas), ficando a verificação funcional com o front antigo marcada como pendente. A `030` permanece instalada durante a Janela A da `031`, mantendo-se vigente a restrição de eventos definida em `docs/sql/DEPLOY_PROCEDURE_030.md`.';
    assert.ok(sec3.includes(expectedInterWindowState), 'Estado autorizado entre as janelas da 031 deve corresponder ao texto aprovado');
    assert.equal(proc.includes('P0020'), false, 'DEPLOY_PROCEDURE_031.md não deve mencionar P0020');

    // e) Runner docs/sql/run_031.sql existe, valida exatamente os predicados de current_user e search_path seguidos de RAISE EXCEPTION antes de \ir 031, sem SQL após \ir e sem --single-transaction no comando
    const rolePredicate = "if v_user <> 'postgres' then";
    const roleRaise = "raise exception 'Papel executor inesperado: current_user=% (esperado: postgres). Abortando antes de qualquer alteracao.', v_user;";
    const searchPathPredicate = "if 'auth' = any(current_schemas(false)) or not ('public' = any(current_schemas(false))) then";
    const searchPathRaise = "raise exception 'search_path incompativel na conexao executora: search_path=% (esperado: incluir public e nao incluir auth). Abortando antes de qualquer alteracao.', v_search_path;";
    const includeLine = '\\ir 031_update_church_member_admin.sql';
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
    const runner031 = fs.readFileSync(path.resolve('docs/sql/run_031.sql'), 'utf8').replace(/\r\n/g, '\n');
    assert.equal(
      hasValidRunnerGuards(runner031),
      true,
      'docs/sql/run_031.sql deve configurar ON_ERROR_STOP, validar predicados exatos de current_user e search_path com seus RAISE EXCEPTION e incluir 031 via \\ir sem SQL posterior'
    );
    // Testes negativos em memória (sem alterar arquivo em disco): desativar qualquer guarda deve reprovar
    assert.equal(
      hasValidRunnerGuards(runner031.replace(rolePredicate, 'if false then')),
      false,
      'Teste negativo: desativar guarda de papel com if false then deve reprovar'
    );
    assert.equal(
      hasValidRunnerGuards(runner031.replace(searchPathPredicate, 'if false then')),
      false,
      'Teste negativo: desativar guarda de search_path com if false then deve reprovar'
    );
    assert.equal(
      sec3.includes('psql "<conexão>" --single-transaction'),
      false,
      'Comando psql da Seção 3 não pode usar --single-transaction'
    );
  });

  // Reprova se a Janela B aparecer antes da Janela A no documento DEPLOY_PROCEDURE_031.md
  // (caso reprovado: texto com "### Janela B" antes de "### Janela A").
  test('Ordem estrita Janela A antes da Janela B em DEPLOY_PROCEDURE_031.md (#147)', () => {
    const hasJanelaABeforeB = (text) => {
      const idxA = text.indexOf('### Janela A');
      const idxB = text.indexOf('### Janela B');
      return idxA > -1 && idxB > -1 && idxA < idxB;
    };
    const proc = fs.readFileSync(path.resolve('docs/sql/DEPLOY_PROCEDURE_031.md'), 'utf8');
    assert.equal(hasJanelaABeforeB(proc), true, 'Janela A deve preceder Janela B em DEPLOY_PROCEDURE_031.md');
    assert.equal(hasJanelaABeforeB('### Janela B\n...\n### Janela A\n'), false, 'Deve reprovar quando Janela B aparece antes de Janela A');
  });

  // Reprova se a Janela A da 031 aparecer antes da Janela A da 030 na Seção 1,
  // ou se a Janela B aparecer antes de qualquer uma das duas
  // (casos reprovados: "A Janela A da 031 ... A Janela A da 030" e "Janela B ... Janela A da 030 ... Janela A da 031").
  test('Ordem das duas Janelas A (030 antes da 031) e Janela B depois na Seção 1 de DEPLOY_PROCEDURE_031.md (#147)', () => {
    const hasValidWindowOrder = (sec1Text) => {
      const idxA030 = sec1Text.indexOf('A Janela A da `030`');
      const idxA031 = sec1Text.indexOf('a Janela A da `031`');
      const idxB = sec1Text.indexOf('A Janela B só começa com as duas Janelas A aprovadas.');
      return idxA030 > -1 && idxA031 > idxA030 && idxB > idxA031;
    };
    const proc = fs.readFileSync(path.resolve('docs/sql/DEPLOY_PROCEDURE_031.md'), 'utf8').replace(/\r\n/g, '\n');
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

  // Verificação integral por SHA-256 do procedimento aprovado:
  // Qualquer alteração em docs/sql/DEPLOY_PROCEDURE_031.md exige nova aprovação e novo registro do hash SHA-256.
  test('Integridade SHA-256 do arquivo inteiro DEPLOY_PROCEDURE_031.md (#147)', () => {
    const APPROVED_SHA256 = 'e8b45a94daf4bb14c1bc09d7865ec0dcaebaa6848fd6f314d55a519a6dfae647';
    const APPROVED_RUNNER_SHA256 = '66cdefa7adb9a1c0bc5e868587dbc8b3542798c069bb46819a83fd3b11fd0947';
    const sha256 = (text) => crypto.createHash('sha256').update(text.replace(/\r\n/g, '\n'), 'utf8').digest('hex');

    const proc = fs.readFileSync(path.resolve('docs/sql/DEPLOY_PROCEDURE_031.md'), 'utf8');
    assert.equal(
      sha256(proc),
      APPROVED_SHA256,
      'DEPLOY_PROCEDURE_031.md diverge do hash SHA-256 aprovado; qualquer alteração exige nova aprovação e atualização do hash'
    );
    const runner = fs.readFileSync(path.resolve('docs/sql/run_031.sql'), 'utf8');
    assert.equal(
      sha256(runner),
      APPROVED_RUNNER_SHA256,
      'docs/sql/run_031.sql diverge do hash SHA-256 aprovado; qualquer alteração exige nova aprovação e atualização do hash'
    );
  });
});
