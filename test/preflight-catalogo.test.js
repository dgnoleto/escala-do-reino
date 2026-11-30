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
  MANDATORY_CATEGORIES,
  ALLOWED_USERS,
  ALLOWED_POSTGRES_CONTAINERS,
  ALLOWED_DB_PATTERN,
  ALLOWED_CONTAINER_PATTERN,
  FORBIDDEN_CONTAINER_SUBSTRINGS,
  DEFAULT_MANIFEST_PATH,
  DEFAULT_INTERNAL_HOST,
  DEFAULT_INTERNAL_PORT,
  DEFAULT_CONTAINER_PATH,
  SESSION_READ_ONLY_CMD,
  SESSION_SEARCH_PATH_CMD,
  CATALOG_QUERY,
  validateDatabaseName,
  validateContainerName,
  validateContainerForDatabase,
  validateUser,
  validateManifestData,
  parseCatalogOutput,
  validateCatalogOutputCategories,
  compareCatalog,
  sanitizeLibpqEnv,
  buildPsqlArgs,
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

describe('Restrição de Contêiner para Banco postgres (Achado 4)', () => {
  test('permite banco postgres exclusivamente para contêiner autorizado supabase_db_ensaio-58', () => {
    const res = validateContainerForDatabase('supabase_db_ensaio-58', 'postgres');
    assert.equal(res.valid, true);
    assert.deepEqual(ALLOWED_POSTGRES_CONTAINERS, ['supabase_db_ensaio-58']);
  });

  test('rejeita banco postgres para qualquer outro contêiner com mensagem explicativa', () => {
    const invalidContainers = [
      'supabase_db_local',
      'supabase_db_dev',
      'outro_container',
      'my_pg_instance',
    ];
    for (const cont of invalidContainers) {
      const res = validateContainerForDatabase(cont, 'postgres');
      assert.equal(res.valid, false, `Deveria rejeitar contêiner '${cont}' para banco postgres`);
      assert.match(res.error, /só pode ser verificado no contêiner de ensaio autorizado/i);
      assert.match(res.error, /supabase_db_ensaio-58/);
    }
  });

  test('preserva permissão de contêineres válidos para bancos escala_rehearsal_<nome>', () => {
    const containers = [
      'supabase_db_ensaio-58',
      'supabase_db_local',
      'meu_container_de_teste',
    ];
    for (const cont of containers) {
      const res = validateContainerForDatabase(cont, 'escala_rehearsal_024');
      assert.equal(res.valid, true, `Deveria aceitar '${cont}' para banco escala_rehearsal_024`);
    }
  });

  test('runPreflightCatalog retorna código 2 sem chamar executor se banco postgres for usado em contêiner não autorizado', async () => {
    let called = false;
    const res = await runPreflightCatalog(
      {
        banco: 'postgres',
        container: 'supabase_db_local',
        manifesto: DEFAULT_MANIFEST_PATH,
        user: 'postgres',
      },
      async () => {
        called = true;
        return { code: 0, stdout: '', stderr: '' };
      }
    );
    assert.equal(res.code, 2);
    assert.equal(res.success, false);
    assert.equal(called, false);
    assert.match(res.error, /só pode ser verificado no contêiner de ensaio autorizado/i);
  });
});

describe('Validação de Usuário (Achado 2)', () => {
  test('aceita usuário padrão postgres', () => {
    assert.equal(validateUser('postgres').valid, true);
    assert.equal(validateUser(null).valid, true); // padrão
    assert.equal(validateUser(undefined).valid, true);
  });

  test('recusa usuários não autorizados fora da lista fechada', () => {
    const unauthorized = ['root', 'admin', 'supabase_admin', 'usuario_aleatorio', 'postgres; drop'];
    for (const u of unauthorized) {
      const res = validateUser(u);
      assert.equal(res.valid, false);
      assert.match(res.error, /não autorizado/i);
    }
  });
});

describe('Validação Estrita do Manifesto (Achado 1)', () => {
  const validCanonicalAggs = [
    { category: 'constraints', count: 26, hash: '34ea855ae3b5e80f2a6f7f5dfb917d0a' },
    { category: 'function_acl', count: 2, hash: '8c7fed22a6187006abfc4eab690a4b1f' },
    { category: 'indexes', count: 26, hash: 'd534f9ba4bd656c0e975a86823038b97' },
    { category: 'table_acl', count: 26, hash: 'c6738a31abbcf941146f45b9855114d7' },
  ];

  test('aprova manifesto canônico completo com as 4 categorias obrigatórias', () => {
    const res = validateManifestData({ aggregates: validCanonicalAggs });
    assert.equal(res.valid, true);
    assert.equal(res.value.length, 4);
  });

  test('rejeita manifesto nulo, não-objeto ou array', () => {
    assert.equal(validateManifestData(null).valid, false);
    assert.equal(validateManifestData(undefined).valid, false);
    assert.equal(validateManifestData([]).valid, false);
    assert.equal(validateManifestData('texto').valid, false);
  });

  test('rejeita manifesto com aggregates vazio (falso positivo impedido)', () => {
    const res = validateManifestData({ aggregates: [] });
    assert.equal(res.valid, false);
    assert.match(res.error, /esperado exatamente 4 agregados/i);
  });

  test('rejeita manifesto com categorias a menos ou a mais', () => {
    // 3 categorias
    const incomplete = validCanonicalAggs.slice(0, 3);
    assert.equal(validateManifestData({ aggregates: incomplete }).valid, false);

    // 5 categorias
    const extra = [
      ...validCanonicalAggs,
      { category: 'sequences', count: 0, hash: '00000000000000000000000000000000' },
    ];
    assert.equal(validateManifestData({ aggregates: extra }).valid, false);
  });

  test('rejeita manifesto com categorias duplicadas (sobrescrita impedida)', () => {
    const dup = [
      { category: 'constraints', count: 26, hash: '34ea855ae3b5e80f2a6f7f5dfb917d0a' },
      { category: 'constraints', count: 26, hash: '34ea855ae3b5e80f2a6f7f5dfb917d0a' },
      { category: 'indexes', count: 26, hash: 'd534f9ba4bd656c0e975a86823038b97' },
      { category: 'table_acl', count: 26, hash: 'c6738a31abbcf941146f45b9855114d7' },
    ];
    const res = validateManifestData({ aggregates: dup });
    assert.equal(res.valid, false);
    assert.match(res.error, /Categoria duplicada no manifesto/i);
  });

  test('rejeita manifesto com campos extras não autorizados em item', () => {
    const withExtraField = [
      { category: 'constraints', count: 26, hash: '34ea855ae3b5e80f2a6f7f5dfb917d0a', campo_espúrio: true },
      { category: 'function_acl', count: 2, hash: '8c7fed22a6187006abfc4eab690a4b1f' },
      { category: 'indexes', count: 26, hash: 'd534f9ba4bd656c0e975a86823038b97' },
      { category: 'table_acl', count: 26, hash: 'c6738a31abbcf941146f45b9855114d7' },
    ];
    const res = validateManifestData({ aggregates: withExtraField });
    assert.equal(res.valid, false);
    assert.match(res.error, /campo excedente não autorizado/i);
  });

  test('rejeita contagem não-inteira ou negativa e hash não-MD5', () => {
    const invalidCount = [
      { category: 'constraints', count: -1, hash: '34ea855ae3b5e80f2a6f7f5dfb917d0a' },
      ...validCanonicalAggs.slice(1),
    ];
    assert.equal(validateManifestData({ aggregates: invalidCount }).valid, false);

    const invalidHash = [
      { category: 'constraints', count: 26, hash: 'hash_invalido_curto' },
      ...validCanonicalAggs.slice(1),
    ];
    assert.equal(validateManifestData({ aggregates: invalidHash }).valid, false);
  });
});

describe('Validação e Parser Estrito de Saída do Catálogo (Achado 1)', () => {
  test('interpreta corretamente as 4 categorias em linhas delimitadas por pipe', () => {
    const raw = `
constraints|26|34ea855ae3b5e80f2a6f7f5dfb917d0a
function_acl|2|8c7fed22a6187006abfc4eab690a4b1f
indexes|26|d534f9ba4bd656c0e975a86823038b97
table_acl|26|c6738a31abbcf941146f45b9855114d7
`;
    const res = parseCatalogOutput(raw);
    assert.equal(res.success, true);
    assert.equal(res.records.length, 4);
    assert.deepEqual(res.records[0], {
      category: 'constraints',
      count: 26,
      hash: '34ea855ae3b5e80f2a6f7f5dfb917d0a',
    });
  });

  test('rejeita saída vazia ou contendo apenas espaços/comentários', () => {
    assert.equal(parseCatalogOutput('').success, false);
    assert.equal(parseCatalogOutput('   \n  \t  ').success, false);
    assert.equal(parseCatalogOutput('-- apenas comentário\n-- outro').success, false);
    assert.equal(parseCatalogOutput(null).success, false);
  });

  test('rejeita linhas com campos a mais ou a menos (excedentes)', () => {
    const extraField = 'constraints|26|34ea855ae3b5e80f2a6f7f5dfb917d0a|campo_extra';
    const resExtra = parseCatalogOutput(extraField);
    assert.equal(resExtra.success, false);
    assert.match(resExtra.error, /esperados exatamente 3 campos/i);

    const missingField = 'constraints|26';
    const resMissing = parseCatalogOutput(missingField);
    assert.equal(resMissing.success, false);
    assert.match(resMissing.error, /esperados exatamente 3 campos/i);
  });

  test('rejeita contagens não-inteiras estritas ou inteiros com sufixo', () => {
    const suffix = 'constraints|26abc|34ea855ae3b5e80f2a6f7f5dfb917d0a';
    const resSuffix = parseCatalogOutput(suffix);
    assert.equal(resSuffix.success, false);
    assert.match(resSuffix.error, /Contagem não-inteira estrita/i);

    const floatVal = 'constraints|26.5|34ea855ae3b5e80f2a6f7f5dfb917d0a';
    assert.equal(parseCatalogOutput(floatVal).success, false);
  });

  test('rejeita categorias duplicadas na saída (sobrescrita impedida)', () => {
    const rawDup = `
constraints|26|34ea855ae3b5e80f2a6f7f5dfb917d0a
constraints|26|34ea855ae3b5e80f2a6f7f5dfb917d0a
indexes|26|d534f9ba4bd656c0e975a86823038b97
table_acl|26|c6738a31abbcf941146f45b9855114d7
`;
    const res = parseCatalogOutput(rawDup);
    assert.equal(res.success, false);
    assert.match(res.error, /Categoria duplicada 'constraints' detectada/i);
  });

  test('rejeita hash MD5 inválido ou malformado na saída', () => {
    const badHash = 'constraints|26|hash_curto_invalido';
    const res = parseCatalogOutput(badHash);
    assert.equal(res.success, false);
    assert.match(res.error, /Hash MD5 inválido/i);
  });
});

describe('Validação Estrita do Conjunto de Categorias da Saída do Catálogo (Achado 1)', () => {
  const validRecords = [
    { category: 'constraints', count: 26, hash: '34ea855ae3b5e80f2a6f7f5dfb917d0a' },
    { category: 'function_acl', count: 2, hash: '8c7fed22a6187006abfc4eab690a4b1f' },
    { category: 'indexes', count: 26, hash: 'd534f9ba4bd656c0e975a86823038b97' },
    { category: 'table_acl', count: 26, hash: 'c6738a31abbcf941146f45b9855114d7' },
  ];

  test('aprova conjunto que contém exatamente as 4 categorias obrigatórias', () => {
    const res = validateCatalogOutputCategories(validRecords);
    assert.equal(res.valid, true);
  });

  test('rejeita saída vazia ou não array com código 1 (divergência de catálogo)', () => {
    const resEmpty = validateCatalogOutputCategories([]);
    assert.equal(resEmpty.valid, false);
    assert.equal(resEmpty.code, 1);
    assert.match(resEmpty.error, /nenhum registro de categoria/i);

    const resNull = validateCatalogOutputCategories(null);
    assert.equal(resNull.valid, false);
    assert.equal(resNull.code, 1);
  });

  test('rejeita categoria extra com código 1 (divergência de catálogo)', () => {
    const withExtra = [
      ...validRecords,
      { category: 'sequences', count: 5, hash: '0123456789abcdef0123456789abcdef' },
    ];
    const res = validateCatalogOutputCategories(withExtra);
    assert.equal(res.valid, false);
    assert.equal(res.code, 1);
    assert.match(res.error, /categoria\(s\) extra\(s\) não autorizada\(s\)/i);
    assert.ok(Array.isArray(res.diffs));
    assert.equal(res.diffs.length, 1);
    assert.match(res.diffs[0], /sequences/);
  });

  test('rejeita categoria obrigatória ausente com código 1 (divergência de catálogo)', () => {
    const missingOne = validRecords.filter(r => r.category !== 'function_acl');
    const res = validateCatalogOutputCategories(missingOne);
    assert.equal(res.valid, false);
    assert.equal(res.code, 1);
    assert.match(res.error, /categoria\(s\) obrigatória\(s\) ausente\(s\)/i);
    assert.ok(Array.isArray(res.diffs));
    assert.equal(res.diffs.length, 1);
    assert.match(res.diffs[0], /function_acl/);
  });

  test('rejeita categoria duplicada na lista com código 2 (erro de formato)', () => {
    const withDuplicate = [
      ...validRecords,
      { category: 'constraints', count: 26, hash: '34ea855ae3b5e80f2a6f7f5dfb917d0a' },
    ];
    const res = validateCatalogOutputCategories(withDuplicate);
    assert.equal(res.valid, false);
    assert.equal(res.code, 2);
    assert.match(res.error, /categoria duplicada/i);
  });
});

describe('Garantia de Somente Leitura e Argumentos do Cliente psql (Achado 2)', () => {
  test('buildPsqlArgs inclui -X para desabilitar .psqlrc', () => {
    const args = buildPsqlArgs({
      container: 'supabase_db_ensaio-58',
      banco: 'postgres',
      user: 'postgres',
      sql: CATALOG_QUERY,
      isDocker: true,
    });
    assert.ok(args.includes('-X'), "Deve conter a flag '-X' para ignorar .psqlrc");
  });

  test('buildPsqlArgs inclui -q para modo silencioso', () => {
    const args = buildPsqlArgs({
      container: 'supabase_db_ensaio-58',
      banco: 'postgres',
      user: 'postgres',
      sql: CATALOG_QUERY,
      isDocker: true,
    });
    assert.ok(args.includes('-q'), "Deve conter a flag '-q' para silenciar respostas de SET");
  });

  test('buildPsqlArgs injeta transação somente leitura no início da sessão', () => {
    const args = buildPsqlArgs({
      container: 'supabase_db_ensaio-58',
      banco: 'postgres',
      user: 'postgres',
      sql: CATALOG_QUERY,
      isDocker: true,
    });
    const cIndices = args.reduce((acc, arg, i) => (arg === '-c' ? [...acc, i] : acc), []);
    assert.ok(cIndices.length >= 3, 'Deve conter pelo menos 3 chamadas -c');

    const firstCmd = args[cIndices[0] + 1];
    assert.equal(firstCmd, SESSION_READ_ONLY_CMD);
    assert.equal(SESSION_READ_ONLY_CMD, 'set session characteristics as transaction read only');
  });

  test('buildPsqlArgs injeta fixação de search_path na mesma sessão (Achado 3)', () => {
    const args = buildPsqlArgs({
      container: 'supabase_db_ensaio-58',
      banco: 'postgres',
      user: 'postgres',
      sql: CATALOG_QUERY,
      isDocker: true,
    });
    const cIndices = args.reduce((acc, arg, i) => (arg === '-c' ? [...acc, i] : acc), []);
    const secondCmd = args[cIndices[1] + 1];
    assert.equal(secondCmd, SESSION_SEARCH_PATH_CMD);
    assert.equal(SESSION_SEARCH_PATH_CMD, 'set search_path = pg_catalog, public');

    const thirdCmd = args[cIndices[2] + 1];
    assert.equal(thirdCmd, CATALOG_QUERY);
  });

  test('buildPsqlArgs formata execução docker com docker exec -i e isolamento env -i (Achado 2)', () => {
    const args = buildPsqlArgs({
      container: 'supabase_db_ensaio-58',
      banco: 'postgres',
      user: 'postgres',
      sql: CATALOG_QUERY,
      isDocker: true,
    });
    assert.equal(args[0], 'exec');
    assert.equal(args[1], '-i');
    assert.equal(args[2], 'supabase_db_ensaio-58');
    assert.equal(args[3], 'env');
    assert.equal(args[4], '-i');
    assert.equal(args[5], `PATH=${DEFAULT_CONTAINER_PATH}`);
    assert.equal(args[6], 'psql');
  });

  test('garante montagem com wrapper env -i sem herança de variáveis internas (Achado 2 Rodada 3)', () => {
    // Teste estrito sem conexão: inspeciona exclusivamente a montagem dos argumentos
    const customPath = '/usr/bin:/bin';
    const args = buildPsqlArgs({
      container: 'supabase_db_ensaio-58',
      banco: 'escala_rehearsal_test',
      user: 'postgres',
      sql: 'SELECT 1;',
      isDocker: true,
      containerPath: customPath,
    });

    // 1. O comando interno no contêiner inicia com 'env' '-i'
    const envIdx = args.indexOf('env');
    assert.ok(envIdx !== -1, "Deve invocar o binário 'env'");
    assert.equal(args[envIdx + 1], '-i', "Deve passar a flag '-i' para limpar completamente o ambiente herdado");
    assert.equal(args[envIdx + 2], `PATH=${customPath}`, 'Deve repassar apenas a variável PATH controlada');
    assert.equal(args[envIdx + 3], 'psql', "O cliente psql deve ser invocado imediatamente após 'env -i PATH=...'");

    // 2. Não utiliza a flag -e do docker exec (que não neutralizaria variáveis preexistentes)
    assert.equal(args.includes('-e'), false, "Não deve utilizar a flag '-e' do docker exec");

    // 3. Nenhum parâmetro libpq (PG*) é injetado como variável de ambiente no comando do contêiner
    const psqlIdx = args.indexOf('psql');
    const envVars = args.slice(envIdx + 2, psqlIdx);
    assert.equal(envVars.length, 1, "Apenas a variável PATH deve ser repassada ao wrapper 'env -i'");
    assert.match(envVars[0], /^PATH=/, `Apenas PATH deve ser configurado no wrapper env -i, encontrado: ${envVars[0]}`);

    // Garante que nenhuma flag ou argumento contenha PG* em formato de variável de ambiente
    for (const token of args) {
      if (token.includes('=')) {
        assert.equal(/^PG/i.test(token), false, `Nenhuma variável PG* pode ser configurada: ${token}`);
      }
    }
  });

  test('buildPsqlArgs fixa explicitamente host e porta internos padrão (Achado 2)', () => {
    const args = buildPsqlArgs({
      container: 'supabase_db_ensaio-58',
      banco: 'postgres',
      user: 'postgres',
      sql: CATALOG_QUERY,
      isDocker: true,
    });
    const hIndex = args.indexOf('-h');
    assert.ok(hIndex !== -1, "Deve conter a flag '-h'");
    assert.equal(args[hIndex + 1], DEFAULT_INTERNAL_HOST);
    assert.equal(DEFAULT_INTERNAL_HOST, '127.0.0.1');

    const pIndex = args.indexOf('-p');
    assert.ok(pIndex !== -1, "Deve conter a flag '-p'");
    assert.equal(args[pIndex + 1], DEFAULT_INTERNAL_PORT);
    assert.equal(DEFAULT_INTERNAL_PORT, '5432');
  });

  test('buildPsqlArgs permite customizar host e port se fornecidos (Achado 2)', () => {
    const args = buildPsqlArgs({
      container: 'supabase_db_ensaio-58',
      banco: 'postgres',
      user: 'postgres',
      host: 'localhost',
      port: 5433,
      sql: CATALOG_QUERY,
      isDocker: false,
    });
    const hIndex = args.indexOf('-h');
    assert.equal(args[hIndex + 1], 'localhost');
    const pIndex = args.indexOf('-p');
    assert.equal(args[pIndex + 1], '5433');
  });

  test('sanitizeLibpqEnv remove todas as variáveis PG* e preserva variáveis padrão (Achado 2)', () => {
    const mockEnv = {
      PATH: '/usr/bin:/bin',
      NODE_ENV: 'test',
      PGHOST: 'remote.evil.com',
      PGHOSTADDR: '10.0.0.1',
      PGPORT: '5433',
      PGDATABASE: 'production',
      PGUSER: 'superuser',
      PGPASSWORD: 'secretpassword',
      PGPASSFILE: '/tmp/.pgpass',
      PGSERVICE: 'prodsrv',
      PGSERVICEFILE: '/tmp/pg_service.conf',
      pgcustom: 'lowercase_pg_var',
      HOME: '/home/runner',
    };

    const clean = sanitizeLibpqEnv(mockEnv);

    assert.equal(clean.PATH, '/usr/bin:/bin');
    assert.equal(clean.NODE_ENV, 'test');
    assert.equal(clean.HOME, '/home/runner');

    assert.equal(clean.PGHOST, undefined);
    assert.equal(clean.PGHOSTADDR, undefined);
    assert.equal(clean.PGPORT, undefined);
    assert.equal(clean.PGDATABASE, undefined);
    assert.equal(clean.PGUSER, undefined);
    assert.equal(clean.PGPASSWORD, undefined);
    assert.equal(clean.PGPASSFILE, undefined);
    assert.equal(clean.PGSERVICE, undefined);
    assert.equal(clean.PGSERVICEFILE, undefined);
    assert.equal(clean.pgcustom, undefined);

    // Não deve conter nenhuma chave iniciada por PG (case-insensitive)
    for (const key of Object.keys(clean)) {
      assert.equal(/^PG/i.test(key), false, `Chave ${key} não deveria estar no ambiente sanitizado`);
    }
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

describe('Regressão de search_path na ACL de Funções (Achado 3)', () => {
  test('comprovado que search_path divergente altera hash e DEVE ser recusado', () => {
    const manifestAggs = [
      { category: 'constraints', count: 26, hash: '34ea855ae3b5e80f2a6f7f5dfb917d0a' },
      { category: 'function_acl', count: 2, hash: '8c7fed22a6187006abfc4eab690a4b1f' },
      { category: 'indexes', count: 26, hash: 'd534f9ba4bd656c0e975a86823038b97' },
      { category: 'table_acl', count: 26, hash: 'c6738a31abbcf941146f45b9855114d7' },
    ];

    // Saída obtida quando search_path = pg_catalog (sem public)
    const divergentActual = [
      { category: 'constraints', count: 26, hash: '34ea855ae3b5e80f2a6f7f5dfb917d0a' },
      { category: 'function_acl', count: 2, hash: 'a2182131f245df9b605df18fcaa9d783' },
      { category: 'indexes', count: 26, hash: 'd534f9ba4bd656c0e975a86823038b97' },
      { category: 'table_acl', count: 26, hash: 'c6738a31abbcf941146f45b9855114d7' },
    ];

    const comp = compareCatalog(manifestAggs, divergentActual);
    assert.equal(comp.match, false);
    assert.equal(comp.categories.function_acl.match, false);
    assert.match(comp.categories.function_acl.diffs[0], /Hash MD5 divergente/);
  });
});

describe('Mecanismo de Comparação Fail-Closed (Fixtures Fictícias)', () => {
  const CANONICAL_FIXTURES = [
    { category: 'constraints', count: 26, hash: '34ea855ae3b5e80f2a6f7f5dfb917d0a' },
    { category: 'function_acl', count: 2, hash: '8c7fed22a6187006abfc4eab690a4b1f' },
    { category: 'indexes', count: 26, hash: 'd534f9ba4bd656c0e975a86823038b97' },
    { category: 'table_acl', count: 26, hash: 'c6738a31abbcf941146f45b9855114d7' },
  ];

  test('aprova com código 0 quando todas as 4 categorias coincidem perfeitamente', () => {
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

  test('detecta categoria obrigatória ausente no alvo', () => {
    const actual = [
      { category: 'constraints', count: 26, hash: '34ea855ae3b5e80f2a6f7f5dfb917d0a' },
      { category: 'function_acl', count: 2, hash: '8c7fed22a6187006abfc4eab690a4b1f' },
      { category: 'indexes', count: 26, hash: 'd534f9ba4bd656c0e975a86823038b97' },
      // table_acl ausente
    ];
    const comp = compareCatalog(CANONICAL_FIXTURES, actual);
    assert.equal(comp.match, false);
    assert.match(comp.categories.table_acl.diffs[0], /Categoria obrigatória ausente/i);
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
        user: 'postgres',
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
        user: 'postgres',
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
        user: 'postgres',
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
        user: 'postgres',
      },
      mockExec
    );

    assert.equal(res.code, 2);
    assert.equal(res.success, false);
    assert.equal(called, false);
    assert.match(res.error, /estritamente proibido por regra de governança/i);
  });

  test('retorna código 2 sem chamar executor se o usuário não for autorizado', async () => {
    let called = false;
    const mockExec = async () => {
      called = true;
      return { code: 0, stdout: '', stderr: '' };
    };

    const res = await runPreflightCatalog(
      {
        banco: 'postgres',
        container: 'supabase_db_ensaio-58',
        manifesto: DEFAULT_MANIFEST_PATH,
        user: 'usuario_invalido',
      },
      mockExec
    );

    assert.equal(res.code, 2);
    assert.equal(res.success, false);
    assert.equal(called, false);
    assert.match(res.error, /Usuário 'usuario_invalido' não autorizado/i);
  });

  test('retorna código 2 se a saída for vazia ou malformada (Achado 1)', async () => {
    // Saída vazia
    const resEmpty = await runPreflightCatalog(
      {
        banco: 'postgres',
        container: 'supabase_db_ensaio-58',
        manifesto: DEFAULT_MANIFEST_PATH,
        user: 'postgres',
      },
      async () => ({ code: 0, stdout: '', stderr: '' })
    );
    assert.equal(resEmpty.code, 2);
    assert.match(resEmpty.error, /Saída do psql vazia/i);

    // Saída malformada (campo extra)
    const resMalformed = await runPreflightCatalog(
      {
        banco: 'postgres',
        container: 'supabase_db_ensaio-58',
        manifesto: DEFAULT_MANIFEST_PATH,
        user: 'postgres',
      },
      async () => ({ code: 0, stdout: 'constraints|26|34ea855ae3b5e80f2a6f7f5dfb917d0a|extra', stderr: '' })
    );
    assert.equal(resMalformed.code, 2);
    assert.match(resMalformed.error, /Linha malformada/i);

    // Saída com categoria duplicada
    const resDup = await runPreflightCatalog(
      {
        banco: 'postgres',
        container: 'supabase_db_ensaio-58',
        manifesto: DEFAULT_MANIFEST_PATH,
        user: 'postgres',
      },
      async () => ({
        code: 0,
        stdout: `constraints|26|34ea855ae3b5e80f2a6f7f5dfb917d0a\nconstraints|26|34ea855ae3b5e80f2a6f7f5dfb917d0a\nindexes|26|d534f9ba4bd656c0e975a86823038b97\ntable_acl|26|c6738a31abbcf941146f45b9855114d7`,
        stderr: '',
      })
    );
    assert.equal(resDup.code, 2);
    assert.match(resDup.error, /Categoria duplicada/i);
  });

  test('retorna código 1 se a saída contiver categorias extras ou faltantes (Achado 1)', async () => {
    // Categoria extra na saída
    const resExtra = await runPreflightCatalog(
      {
        banco: 'postgres',
        container: 'supabase_db_ensaio-58',
        manifesto: DEFAULT_MANIFEST_PATH,
        user: 'postgres',
      },
      async () => ({
        code: 0,
        stdout: [
          'constraints|26|34ea855ae3b5e80f2a6f7f5dfb917d0a',
          'function_acl|2|8c7fed22a6187006abfc4eab690a4b1f',
          'indexes|26|d534f9ba4bd656c0e975a86823038b97',
          'sequences|5|0123456789abcdef0123456789abcdef',
          'table_acl|26|c6738a31abbcf941146f45b9855114d7',
        ].join('\n'),
        stderr: '',
      })
    );
    assert.equal(resExtra.code, 1);
    assert.equal(resExtra.success, false);
    assert.match(resExtra.error, /categoria\(s\) extra\(s\) não autorizada\(s\)/i);
    assert.ok(Array.isArray(resExtra.divergences));
    assert.equal(resExtra.divergences.length, 1);

    // Categoria faltante na saída
    const resMissing = await runPreflightCatalog(
      {
        banco: 'postgres',
        container: 'supabase_db_ensaio-58',
        manifesto: DEFAULT_MANIFEST_PATH,
        user: 'postgres',
      },
      async () => ({
        code: 0,
        stdout: [
          'constraints|26|34ea855ae3b5e80f2a6f7f5dfb917d0a',
          'indexes|26|d534f9ba4bd656c0e975a86823038b97',
          'table_acl|26|c6738a31abbcf941146f45b9855114d7',
        ].join('\n'),
        stderr: '',
      })
    );
    assert.equal(resMissing.code, 1);
    assert.equal(resMissing.success, false);
    assert.match(resMissing.error, /categoria\(s\) obrigatória\(s\) ausente\(s\)/i);
    assert.ok(Array.isArray(resMissing.divergences));
    assert.equal(resMissing.divergences.length, 1);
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

    const validRes = validateManifestData(data);
    assert.equal(validRes.valid, true, `Validação estrita do manifesto deve passar: ${validRes.error}`);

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
