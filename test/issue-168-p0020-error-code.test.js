import test from 'node:test';
import assert from 'node:assert/strict';

import {
  extractRpcErrorInfo,
  mapLiturgyP0020ErrorMessage,
} from '../src/utils/rpcErrorUtils.js';
import {
  isDefinitiveLiturgicalError,
  assignEventLiturgyLeader,
} from '../src/utils/liturgicalCommandService.js';
import {
  addChurchLiturgyLeaderRemote,
  removeChurchLiturgyLeaderRemote,
} from '../src/utils/liturgyLeaderService.js';
import { eventPlanningErrorMessage } from '../src/utils/eventPlanningService.js';

const REAL_TESTE_P0020_RAW_BODY =
  '{"code":"P0020","details":null,"hint":null,"message":"Membro já está ativo na lista de líderes de liturgia desta igreja."}';

test('Issue #168 — extractRpcErrorInfo cobre raiz, corpo JSON, HTTP 500 real e não-JSON', async (t) => {
  await t.test('1. P0020 com code na raiz (objeto real capturado no TESTE com status 500)', () => {
    const info = extractRpcErrorInfo({
      code: 'P0020',
      message: 'Membro já está ativo na lista de líderes de liturgia desta igreja.',
      details: null,
      hint: null,
      status: 500,
    });
    assert.deepEqual(info, {
      code: 'P0020',
      message: 'Membro já está ativo na lista de líderes de liturgia desta igreja.',
      status: 500,
    });
  });

  await t.test('2. P0020 somente no corpo JSON (string em body, objeto em body, context.body e message JSON)', () => {
    const fromBodyString = extractRpcErrorInfo({
      status: 500,
      body: REAL_TESTE_P0020_RAW_BODY,
    });
    assert.equal(fromBodyString.code, 'P0020');
    assert.equal(fromBodyString.message, 'Membro já está ativo na lista de líderes de liturgia desta igreja.');
    assert.equal(fromBodyString.status, 500);

    const fromBodyObject = extractRpcErrorInfo({
      status: 500,
      body: { code: 'P0020', details: null, hint: null, message: 'Novo líder de liturgia não está ativo na lista de líderes de liturgia desta igreja.' },
    });
    assert.equal(fromBodyObject.code, 'P0020');
    assert.match(fromBodyObject.message, /não está ativo na lista de líderes de liturgia/i);
    assert.equal(fromBodyObject.status, 500);

    const fromContextBody = extractRpcErrorInfo({
      status: 500,
      context: { body: REAL_TESTE_P0020_RAW_BODY },
    });
    assert.equal(fromContextBody.code, 'P0020');
    assert.equal(fromContextBody.status, 500);

    const fromJsonMessage = extractRpcErrorInfo({
      status: 500,
      message: REAL_TESTE_P0020_RAW_BODY,
    });
    assert.equal(fromJsonMessage.code, 'P0020');
    assert.equal(fromJsonMessage.message, 'Membro já está ativo na lista de líderes de liturgia desta igreja.');
    assert.equal(fromJsonMessage.status, 500);
  });

  await t.test('3. Corpo que não é JSON não lança exceção e preserva comportamento', () => {
    assert.deepEqual(extractRpcErrorInfo({ status: 500, body: 'Internal Server Error' }), {
      code: '',
      message: '',
      status: 500,
    });
    assert.deepEqual(extractRpcErrorInfo({ status: 502, message: '<html>502 Bad Gateway</html>' }), {
      code: '',
      message: '<html>502 Bad Gateway</html>',
      status: 502,
    });
    assert.deepEqual(extractRpcErrorInfo({ status: 500, body: '{invalid json' }), {
      code: '',
      message: '',
      status: 500,
    });
    assert.deepEqual(extractRpcErrorInfo(null), { code: '', message: '', status: 0 });
    assert.deepEqual(extractRpcErrorInfo(undefined), { code: '', message: '', status: 0 });
  });
});

test('Issue #168 — isDefinitiveLiturgicalError trata P0020 com HTTP 500 como definitivo sem retentativa', () => {
  // P0020 na raiz com status 500
  assert.equal(
    isDefinitiveLiturgicalError({
      code: 'P0020',
      message: 'Membro já está ativo na lista de líderes de liturgia desta igreja.',
      details: null,
      hint: null,
      status: 500,
    }),
    true
  );

  // P0020 somente no corpo JSON com status 500 (sem code na raiz)
  assert.equal(
    isDefinitiveLiturgicalError({
      status: 500,
      body: REAL_TESTE_P0020_RAW_BODY,
    }),
    true
  );

  // HTTP 500 genérico sem P0020 continua incerto (não muda outros erros)
  assert.equal(
    isDefinitiveLiturgicalError({
      status: 500,
      message: 'Internal Server Error',
    }),
    false
  );
});

test('Issue #168 — serviços de liturgia e edição de culto mapeiam P0020 sem alterar outros erros', async (t) => {
  await t.test('addChurchLiturgyLeaderRemote devolve uncertain: false e mensagem clara para P0020 (HTTP 500)', async () => {
    const fakeSupabase = {
      rpc: async () => ({
        data: null,
        status: 500,
        error: {
          status: 500,
          body: REAL_TESTE_P0020_RAW_BODY,
        },
      }),
    };
    const res = await addChurchLiturgyLeaderRemote(fakeSupabase, 'church-1', 'member-1', 'cmd-1');
    assert.equal(res.success, false);
    assert.equal(res.uncertain, false);
    assert.equal(res.code, 'P0020');
    assert.match(res.error, /já está ativo na lista de líderes de liturgia/i);
  });

  await t.test('removeChurchLiturgyLeaderRemote devolve uncertain: false para P0020 (HTTP 500)', async () => {
    const fakeSupabase = {
      rpc: async () => ({
        data: null,
        status: 500,
        error: {
          code: 'P0020',
          details: null,
          hint: null,
          message: 'Membro não está ativo na lista de líderes de liturgia desta igreja.',
          status: 500,
        },
      }),
    };
    const res = await removeChurchLiturgyLeaderRemote(fakeSupabase, 'church-1', 'member-1', 'cmd-2');
    assert.equal(res.success, false);
    assert.equal(res.uncertain, false);
    assert.equal(res.code, 'P0020');
    assert.match(res.error, /lista/i);
  });

  await t.test('assignEventLiturgyLeader devolve DEFINITIVE_ERROR com code P0020 mesmo quando code vem só no corpo', async () => {
    const fakeSupabase = {
      rpc: async () => ({
        data: null,
        error: {
          status: 500,
          body: JSON.stringify({
            code: 'P0020',
            details: null,
            hint: null,
            message: 'Novo líder de liturgia não está ativo na lista de líderes de liturgia desta igreja.',
          }),
        },
      }),
    };
    const res = await assignEventLiturgyLeader({
      supabase: fakeSupabase,
      churchId: 'church-1',
      commandId: 'cmd-3',
      eventId: 'event-1',
      newLiturgyLeaderMemberId: 'member-2',
      expectedVersion: 1,
    });
    assert.equal(res.status, 'DEFINITIVE_ERROR');
    assert.equal(res.code, 'P0020');
    assert.match(
      mapLiturgyP0020ErrorMessage(res),
      /líder de liturgia indicado precisa estar ativo na lista/i
    );
  });

  await t.test('eventPlanningErrorMessage mapeia P0020 e preserva todos os demais códigos', () => {
    const p0020Msg = eventPlanningErrorMessage({
      status: 500,
      body: JSON.stringify({
        code: 'P0020',
        details: null,
        hint: null,
        message: 'Líder de liturgia indicado não está ativo na lista de líderes de liturgia desta igreja.',
      }),
    });
    assert.match(p0020Msg, /líder de liturgia indicado precisa estar ativo na lista/i);

    // Outros erros não mudam de comportamento
    assert.equal(
      eventPlanningErrorMessage({ code: '42501', message: 'Forbidden' }),
      'Permissão insuficiente. Apenas administradores ou líderes da liturgia autorizados podem executar esta ação.'
    );
    assert.equal(
      eventPlanningErrorMessage({ code: 'P0002', message: 'Not found' }),
      'Evento litúrgico não encontrado.'
    );
    assert.equal(
      eventPlanningErrorMessage({ code: '22004', message: 'Missing' }),
      'Parâmetros obrigatórios ausentes para a operação de evento.'
    );
    assert.equal(mapLiturgyP0020ErrorMessage({ code: '42501', message: 'Forbidden' }), null);
  });
});
