/**
 * test/preflight-catalogo.test.js
 *
 * Testes unitários para o preflight de catálogo (Issue #58 - Passo 4).
 *
 * Governança estrita:
 * - Não abre conexões a banco de dados real.
 * - Não executa comandos docker nem psql (sem subprocessos de banco).
 * - Utiliza fixtures fictícias em memória para testar todos os cenários.
 */

import { test, describe } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import {
  ALLOWED_DB_PATTERN,
  ALLOWED_CONTAINER_PATTERN,
  FORBIDDEN_CONTAINER_SUBSTRINGS,
  CATALOG_QUERY,
  DEFAULT_MANIFEST_PATH,
  validateDatabaseName,
  validateContainerName,
  parseCatalogOutput,
  compareCatalog,
  runPreflightCatalog,
  parseCliArgs,
} from '../tools/preflight-catalogo.js';

describe('Validação Estrita de Regras de Nome de Banco (--banco)', () => {
  test('aceita nomes de bancos de ensaio no formato escala_rehearsal_<nome>', () => {
    const validNames = [
      'escala_rehearsal_deploy',
      'escala_rehearsal_024',
      'escala_rehearsal_step4',
      'escala_rehearsal_catalog_check',
    ];
    for (const name of validNames) {
      const res = validateDatabaseName(name);
      assert.equal(res.valid, true, `Deveria aceitar '${name}'`);
      assert.equal(res.value, name);
    }
  });

  test('aceita o banco postgres para contêiner de ensaio dedicado isolado', () => {
    const res = validateDatabaseName('postgres');
    assert.equal(res.valid, true);
    assert.equal(res.value, 'postgres');
  });

  test('rejeita banco não informado, nulo, vazio ou somente espaços', () => {
    assert.equal(validateDatabaseName(null).valid, false);
    assert.equal(validateDatabaseName(undefined).valid, false);
    assert.equal(validateDatabaseName('').valid, false);
    assert.equal(validateDatabaseName('   ').valid, false);
  });

  test('rejeita bancos fora do padrão autorizado (ex.: prod, template1, teste)', () => {
    const invalidNames = [
      'prod',
      'production',
      'template0',
      'template1',
      'test',
      'app_db',
      'escala_prod',
      'jvpctgqudvjealzileib',
    ];
    for (const name of invalidNames) {
      const res = validateDatabaseName(name);
      assert.equal(res.valid, false, `Deveria rejeitar '${name}'`);
      assert.match(res.error, /recusado pela regra estrita/i);
    }
  });

  test('rejeita tentativas de injeção ou caracteres inválidos', () => {
    const dangerousNames = [
      'postgres; DROP TABLE app_private.members;',
      'escala_rehearsal_024; SELECT 1',
      'escala_rehearsal_$(whoami)',
      'escala_rehearsal_`id`',
      'escala_rehearsal_invalid!char',
      'escala_rehearsal_' + 'a'.repeat(45), // excesso de tamanho
    ];
    for (const name of dangerousNames) {
      const res = validateDatabaseName(name);
      assert.equal(res.valid, false, `Deveria rejeitar '${name}'`);
    }
  });
});

describe('Validação de Contêiner e Bloqueio de Alvos Proibidos', () => {
  test('aceita contêineres de ensaio válidos', () => {
    const validContainers = [
      'supabase_db_ensaio-58',
      'ensaio-test-runner',
      'local-postgres-17',
    ];
    for (const c of validContainers) {
      const res = validateContainerName(c);
      assert.equal(res.valid, true);
      assert.equal(res.value, c);
    }
  });

  test('bloqueia estritamente contêineres e identificadores proibidos', () => {
    const forbidden = [
      'jvpctgqudvjealzileib',
      'pilot-db',
      'supabase_pilot_server',
      'EscalaReinoLab',
      'supabase_db_escala-convites-http-lab',
    ];
    for (const f of forbidden) {
      const res = validateContainerName(f);
      assert.equal(res.valid, false, `Deveria bloquear alvo proibido '${f}'`);
      assert.match(res.error, /proibido por regra de governança/i);
    }
  });

  test('rejeita caracteres perigosos no nome de contêiner', () => {
    assert.equal(validateContainerName('container; rm -rf /').valid, false);
    assert.equal(validateContainerName('cont&echo 1').valid, false);
  });
});

describe('Auditoria de Segurança da Consulta de Catálogo (Sem DDL / Sem DML)', () => {
  test('a consulta CATALOG_QUERY inicia estritamente com SELECT', () => {
    const trimmed = CATALOG_QUERY.trim().toLowerCase();
    assert.match(trimmed, /^select\b/);
  });

  test('a consulta não contém nenhuma instrução DDL', () => {
    const ddlKeywords = [
      /\bcreate\s+/i,
      /\balter\s+/i,
      /\bdrop\s+/i,
      /\btruncate\s+/i,
    ];
    for (const pattern of ddlKeywords) {
      assert.doesNotMatch(
        CATALOG_QUERY,
        pattern,
        `Consulta contém DDL não autorizado: ${pattern}`
      );
    }
  });

  test('a consulta não contém nenhuma instrução DML nem de controle de transação', () => {
    const dmlKeywords = [
      /\binsert\s+into\b/i,
      /\bupdate\s+\w+\s+set\b/i,
      /\bdelete\s+from\b/i,
      /\bmerge\s+into\b/i,
      /\bcommit\b/i,
      /\brollback\b/i,
      /\bset\s+search_path\b/i,
      /\bset\s+role\b/i,
    ];
    for (const pattern of dmlKeywords) {
      assert.doesNotMatch(
        CATALOG_QUERY,
        pattern,
        `Consulta contém DML ou transação proibida: ${pattern}`
      );
    }
  });

  test('a consulta não executa nenhum SQL de instalação', () => {
    assert.doesNotMatch(CATALOG_QUERY, /\binstall\b/i);
    assert.doesNotMatch(CATALOG_QUERY, /\bexecute\s+immediate\b/i);
  });
});

describe('Parser de Saída Delimitada do Catálogo', () => {
  test('interpreta corretamente linhas delimitadas por pipe', () => {
    const raw = `
constraints|26|34ea855ae3b5e80f2a6f7f5dfb917d0a
function_acl|2|8c7fed22a6187006abfc4eab690a4b1f
indexes|26|d534f9ba4bd656c0e975a86823038b97
table_acl|26|c6738a31abbcf941146f45b9855114d7
`;
    const parsed = parseCatalogOutput(raw);
    assert.equal(parsed.length, 4);
    assert.deepEqual(parsed[0], {
      category: 'constraints',
      count: 26,
      hash: '34ea855ae3b5e80f2a6f7f5dfb917d0a',
    });
    assert.deepEqual(parsed[1], {
      category: 'function_acl',
      count: 2,
      hash: '8c7fed22a6187006abfc4eab690a4b1f',
    });
    assert.deepEqual(parsed[2], {
      category: 'indexes',
      count: 26,
      hash: 'd534f9ba4bd656c0e975a86823038b97',
    });
    assert.deepEqual(parsed[3], {
      category: 'table_acl',
      count: 26,
      hash: 'c6738a31abbcf941146f45b9855114d7',
    });
  });

  test('ignora linhas vazias e comentários', () => {
    const raw = `
-- comentário de saída
   
constraints|10|abc12345
`;
    const parsed = parseCatalogOutput(raw);
    assert.equal(parsed.length, 1);
    assert.deepEqual(parsed[0], {
      category: 'constraints',
      count: 10,
      hash: 'abc12345',
    });
  });

  test('retorna array vazio para entradas inválidas ou nulas', () => {
    assert.deepEqual(parseCatalogOutput(''), []);
    assert.deepEqual(parseCatalogOutput(null), []);
    assert.deepEqual(parseCatalogOutput(undefined), []);
  });
});

describe('Mecanismo de Comparação Fail-Closed (Fixtures Fictícias)', () => {
  const CANONICAL_FIXTURES = [
    { category: 'constraints', count: 26, hash: '34ea855ae3b5e80f2a6f7f5dfb917d0a' },
    { category: 'function_acl', count: 2, hash: '8c7fed22a6187006abfc4eab690a4b1f' },
    { category: 'indexes', count: 26, hash: 'd534f9ba4bd656c0e975a86823038b97' },
    { category: 'table_acl', count: 26, hash: 'c6738a31abbcf941146f45b9855114d7' },
  ];

  test('aprova com código 0 quando todas as categorias coincidem perfeitamente', () => {
    const actual = [
      { category: 'constraints', count: 26, hash: '34ea855ae3b5e80f2a6f7f5dfb917d0a' },
      { category: 'function_acl', count: 2, hash: '8c7fed22a6187006abfc4eab690a4b1f' },
      { category: 'indexes', count: 26, hash: 'd534f9ba4bd656c0e975a86823038b97' },
      { category: 'table_acl', count: 26, hash: 'c6738a31abbcf941146f45b9855114d7' },
    ];
    const comp = compareCatalog(CANONICAL_FIXTURES, actual);
    assert.equal(comp.match, true);
    assert.equal(comp.divergences.length, 0);
    assert.match(comp.summary, /APROVADO/);
    assert.equal(comp.categories.constraints.match, true);
    assert.equal(comp.categories.function_acl.match, true);
    assert.equal(comp.categories.indexes.match, true);
    assert.equal(comp.categories.table_acl.match, true);
  });

  test('detecta divergência na categoria constraints (contagem diferente)', () => {
    const actual = [
      { category: 'constraints', count: 25, hash: '34ea855ae3b5e80f2a6f7f5dfb917d0a' },
      { category: 'function_acl', count: 2, hash: '8c7fed22a6187006abfc4eab690a4b1f' },
      { category: 'indexes', count: 26, hash: 'd534f9ba4bd656c0e975a86823038b97' },
      { category: 'table_acl', count: 26, hash: 'c6738a31abbcf941146f45b9855114d7' },
    ];
    const comp = compareCatalog(CANONICAL_FIXTURES, actual);
    assert.equal(comp.match, false);
    assert.equal(comp.divergences.length, 1);
    assert.equal(comp.divergences[0].category, 'constraints');
    assert.match(comp.divergences[0].diffs[0], /Contagem divergente/i);
    assert.match(comp.summary, /RECUSADO/);
  });

  test('detecta divergência na categoria constraints (hash MD5 diferente)', () => {
    const actual = [
      { category: 'constraints', count: 26, hash: 'ffffffffffffffffffffffffffffffff' },
      { category: 'function_acl', count: 2, hash: '8c7fed22a6187006abfc4eab690a4b1f' },
      { category: 'indexes', count: 26, hash: 'd534f9ba4bd656c0e975a86823038b97' },
      { category: 'table_acl', count: 26, hash: 'c6738a31abbcf941146f45b9855114d7' },
    ];
    const comp = compareCatalog(CANONICAL_FIXTURES, actual);
    assert.equal(comp.match, false);
    assert.equal(comp.divergences.length, 1);
    assert.equal(comp.divergences[0].category, 'constraints');
    assert.match(comp.divergences[0].diffs[0], /Hash MD5 divergente/i);
  });

  test('detecta divergência na categoria function_acl (contagem ou hash)', () => {
    const actual = [
      { category: 'constraints', count: 26, hash: '34ea855ae3b5e80f2a6f7f5dfb917d0a' },
      { category: 'function_acl', count: 3, hash: '00000000000000000000000000000000' },
      { category: 'indexes', count: 26, hash: 'd534f9ba4bd656c0e975a86823038b97' },
      { category: 'table_acl', count: 26, hash: 'c6738a31abbcf941146f45b9855114d7' },
    ];
    const comp = compareCatalog(CANONICAL_FIXTURES, actual);
    assert.equal(comp.match, false);
    assert.equal(comp.categories.function_acl.match, false);
    assert.equal(comp.categories.function_acl.diffs.length, 2);
  });

  test('detecta divergência na categoria indexes', () => {
    const actual = [
      { category: 'constraints', count: 26, hash: '34ea855ae3b5e80f2a6f7f5dfb917d0a' },
      { category: 'function_acl', count: 2, hash: '8c7fed22a6187006abfc4eab690a4b1f' },
      { category: 'indexes', count: 27, hash: 'd534f9ba4bd656c0e975a86823038b97' },
      { category: 'table_acl', count: 26, hash: 'c6738a31abbcf941146f45b9855114d7' },
    ];
    const comp = compareCatalog(CANONICAL_FIXTURES, actual);
    assert.equal(comp.match, false);
    assert.equal(comp.categories.indexes.match, false);
  });

  test('detecta divergência na categoria table_acl', () => {
    const actual = [
      { category: 'constraints', count: 26, hash: '34ea855ae3b5e80f2a6f7f5dfb917d0a' },
      { category: 'function_acl', count: 2, hash: '8c7fed22a6187006abfc4eab690a4b1f' },
      { category: 'indexes', count: 26, hash: 'd534f9ba4bd656c0e975a86823038b97' },
      { category: 'table_acl', count: 26, hash: 'e9999999999999999999999999999999' },
    ];
    const comp = compareCatalog(CANONICAL_FIXTURES, actual);
    assert.equal(comp.match, false);
    assert.equal(comp.categories.table_acl.match, false);
  });

  test('detecta categoria ausente no alvo', () => {
    const actual = [
      { category: 'constraints', count: 26, hash: '34ea855ae3b5e80f2a6f7f5dfb917d0a' },
      { category: 'function_acl', count: 2, hash: '8c7fed22a6187006abfc4eab690a4b1f' },
      { category: 'indexes', count: 26, hash: 'd534f9ba4bd656c0e975a86823038b97' },
      // table_acl ausente
    ];
    const comp = compareCatalog(CANONICAL_FIXTURES, actual);
    assert.equal(comp.match, false);
    assert.match(comp.categories.table_acl.diffs[0], /Categoria ausente no banco-alvo/i);
  });

  test('detecta categoria extra inesperada no alvo (ex.: sequences com rows)', () => {
    const actual = [
      ...CANONICAL_FIXTURES,
      { category: 'sequences', count: 1, hash: '11111111111111111111111111111111' },
    ];
    const comp = compareCatalog(CANONICAL_FIXTURES, actual);
    assert.equal(comp.match, false);
    assert.match(comp.categories.sequences.diffs[0], /Categoria extra presente/i);
  });
});

describe('Execução Isolada com Executor Injetado (Mocks em Memória)', () => {
  const validManifestPath = path.resolve(process.cwd(), DEFAULT_MANIFEST_PATH);

  test('retorna código 0 quando o executor injetado retorna saída idêntica ao manifesto', async () => {
    const mockOutput = `constraints|26|34ea855ae3b5e80f2a6f7f5dfb917d0a
function_acl|2|8c7fed22a6187006abfc4eab690a4b1f
indexes|26|d534f9ba4bd656c0e975a86823038b97
table_acl|26|c6738a31abbcf941146f45b9855114d7`;

    const mockExec = async () => ({
      code: 0,
      stdout: mockOutput,
      stderr: '',
    });

    const res = await runPreflightCatalog(
      {
        banco: 'postgres',
        container: 'supabase_db_ensaio-58',
        manifesto: DEFAULT_MANIFEST_PATH,
      },
      mockExec
    );

    assert.equal(res.code, 0);
    assert.equal(res.success, true);
    assert.equal(res.comparison.match, true);
  });

  test('retorna código 1 (fail-closed) quando o executor injetado retorna saída com divergência', async () => {
    const mockDivergent = `constraints|26|34ea855ae3b5e80f2a6f7f5dfb917d0a
function_acl|2|8c7fed22a6187006abfc4eab690a4b1f
indexes|25|00000000000000000000000000000000
table_acl|26|c6738a31abbcf941146f45b9855114d7`;

    const mockExec = async () => ({
      code: 0,
      stdout: mockDivergent,
      stderr: '',
    });

    const res = await runPreflightCatalog(
      {
        banco: 'escala_rehearsal_deploy',
        container: 'supabase_db_ensaio-58',
        manifesto: DEFAULT_MANIFEST_PATH,
      },
      mockExec
    );

    assert.equal(res.code, 1);
    assert.equal(res.success, false);
    assert.equal(res.comparison.match, false);
  });

  test('retorna código 2 sem chamar executor se o nome do banco for recusado', async () => {
    let called = false;
    const mockExec = async () => {
      called = true;
      return { code: 0, stdout: '', stderr: '' };
    };

    const res = await runPreflightCatalog(
      {
        banco: 'banco_proibido_prod',
        container: 'supabase_db_ensaio-58',
        manifesto: DEFAULT_MANIFEST_PATH,
      },
      mockExec
    );

    assert.equal(res.code, 2);
    assert.equal(res.success, false);
    assert.equal(called, false);
    assert.match(res.error, /recusado pela regra estrita/i);
  });

  test('retorna código 2 sem chamar executor se o contêiner for proibido', async () => {
    let called = false;
    const mockExec = async () => {
      called = true;
      return { code: 0, stdout: '', stderr: '' };
    };

    const res = await runPreflightCatalog(
      {
        banco: 'postgres',
        container: 'jvpctgqudvjealzileib',
        manifesto: DEFAULT_MANIFEST_PATH,
      },
      mockExec
    );

    assert.equal(res.code, 2);
    assert.equal(res.success, false);
    assert.equal(called, false);
    assert.match(res.error, /estritamente proibido por regra de governança/i);
  });
});

describe('Integridade do Manifesto Canônico Versionado (Disco)', () => {
  const manifestPath = path.resolve(process.cwd(), DEFAULT_MANIFEST_PATH);

  test('o manifesto canônico existe em docs/sql/preflight/manifest-catalogo.json', () => {
    assert.equal(fs.existsSync(manifestPath), true);
  });

  test('o manifesto canônico contém estrutura válida e os 4 agregados de ensaio-58', () => {
    const raw = fs.readFileSync(manifestPath, 'utf8');
    const data = JSON.parse(raw);

    assert.equal(data.version, '1.0.0');
    assert.ok(data.source.includes('ensaio-58'));
    assert.deepEqual(data.schemas, ['app_private', 'public']);

    const aggs = data.aggregates;
    assert.equal(aggs.length, 4);

    const aggMap = new Map(aggs.map(a => [a.category, a]));
    assert.deepEqual(aggMap.get('constraints'), {
      category: 'constraints',
      count: 26,
      hash: '34ea855ae3b5e80f2a6f7f5dfb917d0a',
    });
    assert.deepEqual(aggMap.get('function_acl'), {
      category: 'function_acl',
      count: 2,
      hash: '8c7fed22a6187006abfc4eab690a4b1f',
    });
    assert.deepEqual(aggMap.get('indexes'), {
      category: 'indexes',
      count: 26,
      hash: 'd534f9ba4bd656c0e975a86823038b97',
    });
    assert.deepEqual(aggMap.get('table_acl'), {
      category: 'table_acl',
      count: 26,
      hash: 'c6738a31abbcf941146f45b9855114d7',
    });

    assert.equal(data.objects.tables.length, 26);
    assert.ok(data.limitation, 'Deve conter campo de limitação documentado');
    assert.match(data.limitation, /NÃO compara corpos de função/i);
    assert.match(data.limitation, /#86/i);
    assert.match(data.limitation, /#91/i);
  });
});
