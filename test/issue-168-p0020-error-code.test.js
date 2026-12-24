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
    assert.equal(res.error, 'O membro indicado não está na lista de líderes de liturgia desta igreja.');
    assert.notEqual(
      res.error,
      'O líder de liturgia indicado precisa estar ativo na lista desta igreja. Escolha outro líder ou peça a um administrador para atualizar a lista.'
    );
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

test('Issue #168 — mapeamento exato de todos os 14 textos de P0020 da migração 030', async (t) => {
  const EVENT_LEADER_NOT_IN_LIST_MSG =
    'O líder de liturgia indicado precisa estar ativo na lista desta igreja. Escolha outro líder ou peça a um administrador para atualizar a lista.';
  const COMMAND_CONFLICT_MSG =
    'Esta operação já foi registrada com outros dados. Recarregue os dados antes de tentar novamente.';

  const cases = [
    {
      name: '01. add_church_liturgy_leader (L308) — membro não encontrado ou inativo',
      dbMessage: 'Membro não encontrado ou inativo nesta igreja.',
      expected: 'O membro indicado não foi encontrado ou está inativo nesta igreja.',
    },
    {
      name: '02. add_church_liturgy_leader (L323) — membro já ativo na lista',
      dbMessage: 'Membro já está ativo na lista de líderes de liturgia desta igreja.',
      expected: 'Este membro já está ativo na lista de líderes de liturgia desta igreja.',
    },
    {
      name: '03. remove_church_liturgy_leader (L588) — membro não ativo na lista',
      dbMessage: 'Membro não está ativo na lista de líderes de liturgia desta igreja.',
      expected: 'O membro indicado não está na lista de líderes de liturgia desta igreja.',
    },
    {
      name: '04. create_church_event (L1146) — command_id usado em outra operação',
      dbMessage: 'Identificador de comando já utilizado para outra operação.',
      expected: COMMAND_CONFLICT_MSG,
    },
    {
      name: '05. create_church_event (L1149) — parâmetros divergentes',
      dbMessage: 'Comando já executado com parâmetros divergentes.',
      expected: COMMAND_CONFLICT_MSG,
    },
    {
      name: '06. create_church_event (L1163) — líder indicado não encontrado ou inativo',
      dbMessage: 'Líder de liturgia indicado não encontrado ou inativo nesta igreja.',
      expected: 'O membro indicado não foi encontrado ou está inativo nesta igreja.',
    },
    {
      name: '07. create_church_event (L1170) — líder indicado fora da lista',
      dbMessage: 'Líder de liturgia indicado não está ativo na lista de líderes de liturgia desta igreja.',
      expected: EVENT_LEADER_NOT_IN_LIST_MSG,
    },
    {
      name: '08. assign_event_liturgy_leader (L1364) — command_id usado em outra operação',
      dbMessage: 'Identificador de comando já utilizado para outra operação.',
      expected: COMMAND_CONFLICT_MSG,
    },
    {
      name: '09. assign_event_liturgy_leader (L1367) — parâmetros divergentes',
      dbMessage: 'Comando já executado com parâmetros divergentes.',
      expected: COMMAND_CONFLICT_MSG,
    },
    {
      name: '10. assign_event_liturgy_leader (L1381) — novo líder não encontrado ou inativo',
      dbMessage: 'Novo líder de liturgia não encontrado ou inativo nesta igreja.',
      expected: 'O membro indicado não foi encontrado ou está inativo nesta igreja.',
    },
    {
      name: '11. assign_event_liturgy_leader (L1392) — novo líder fora da lista',
      dbMessage: 'Novo líder de liturgia não está ativo na lista de líderes de liturgia desta igreja.',
      expected: EVENT_LEADER_NOT_IN_LIST_MSG,
    },
    {
      name: '12. assign_event_liturgy_leader (L1403) — evento não encontrado',
      dbMessage: 'Evento não encontrado nesta igreja.',
      expected: 'Evento não encontrado nesta igreja.',
    },
    {
      name: '13. assign_event_liturgy_leader (L1407) — evento finalizado ou cancelado',
      dbMessage: 'Não é possível alterar a liturgia de um evento finalizado ou cancelado.',
      expected: 'Não é possível alterar a liturgia de um evento finalizado ou cancelado.',
    },
    {
      name: '14. assign_event_liturgy_leader (L1411) — versão esperada divergente',
      dbMessage: 'Versão esperada divergente da versão atual do evento.',
      expected: 'Versão esperada divergente da versão atual do evento. Recarregue os dados e tente novamente.',
    },
  ];

  for (const c of cases) {
    await t.test(c.name, () => {
      const actual = mapLiturgyP0020ErrorMessage({
        status: 500,
        body: JSON.stringify({ code: 'P0020', details: null, hint: null, message: c.dbMessage }),
      });
      assert.equal(actual, c.expected);
    });
  }

  await t.test('remove_church_liturgy_leader (L588) não retorna mensagem de líder de evento', () => {
    const actual = mapLiturgyP0020ErrorMessage({
      code: 'P0020',
      message: 'Membro não está ativo na lista de líderes de liturgia desta igreja.',
      status: 500,
    });
    assert.equal(actual, 'O membro indicado não está na lista de líderes de liturgia desta igreja.');
    assert.notEqual(actual, EVENT_LEADER_NOT_IN_LIST_MSG);
  });

  await t.test('eventPlanningErrorMessage lê P0020 do corpo JSON e mantém escopo restrito para outros códigos', () => {
    const p0020FromBody = eventPlanningErrorMessage({
      status: 500,
      body: JSON.stringify({
        code: 'P0020',
        details: null,
        hint: null,
        message: 'Comando já executado com parâmetros divergentes.',
      }),
    });
    assert.equal(p0020FromBody, COMMAND_CONFLICT_MSG);

    // Código diferente de P0020 apenas no corpo JSON não altera o comportamento anterior
    const nonP0020OnlyInBody = eventPlanningErrorMessage({
      status: 500,
      message: 'Erro genérico original',
      body: JSON.stringify({ code: '42501', message: 'Forbidden no corpo' }),
    });
    assert.equal(nonP0020OnlyInBody, 'Erro genérico original');
  });

  await t.test('eventPlanningErrorMessage preserva erro passado como string e fallback para null', () => {
    assert.equal(eventPlanningErrorMessage('Erro qualquer de texto'), 'Erro qualquer de texto');
    assert.equal(eventPlanningErrorMessage(null), 'Ocorreu um erro ao processar o planejamento do evento.');
  });
});
