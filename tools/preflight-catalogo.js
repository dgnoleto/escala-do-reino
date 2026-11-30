#!/usr/bin/env node

/**
 * tools/preflight-catalogo.js
 *
 * Verificação prévia de integridade de catálogo de banco de dados (Issue #58 - Passo 4).
 *
 * Regras Operacionais e de Governança (AGENTS.md):
 * 1. Opera em modo fail-closed: recusa instalação futura se o catálogo divergir do manifesto.
 * 2. Somente leitura estrita no cliente: executa psql com -X (sem .psqlrc), -q (quiet),
 *    e impõe 'set session characteristics as transaction read only' e
 *    'set search_path = pg_catalog, public' na mesma sessão antes da consulta.
 * 3. Validação estrita do manifesto e da saída: exige exatamente as 4 categorias obrigatórias
 *    (constraints, function_acl, indexes, table_acl), recusando manifesto vazio,
 *    saída vazia, campos extras, inteiros com sufixo ou categorias duplicadas.
 * 4. Validação estrita do banco-alvo (--banco): aceita apenas escala_rehearsal_[a-z0-9_]{1,40} ou postgres.
 * 5. Usuário restrito: fixado estritamente em 'postgres'.
 * 6. Bloqueio fail-safe contra alvos de produção/piloto remotos.
 * 7. Não executa nenhum SQL de instalação.
 */

import fs from 'node:fs';
import path from 'node:path';
import { spawn } from 'node:child_process';
import { pathToFileURL } from 'node:url';

export const MANDATORY_CATEGORIES = Object.freeze([
  'constraints',
  'function_acl',
  'indexes',
  'table_acl',
]);

export const ALLOWED_USERS = Object.freeze(['postgres']);
export const ALLOWED_POSTGRES_CONTAINERS = Object.freeze(['supabase_db_ensaio-58']);

export const ALLOWED_DB_PATTERN = /^(escala_rehearsal_[a-z0-9_]{1,40}|postgres)$/;
export const ALLOWED_CONTAINER_PATTERN = /^[a-zA-Z0-9_\-\.]{1,63}$/;

export const FORBIDDEN_CONTAINER_SUBSTRINGS = [
  'jvpctgqudvjealzileib',
  'pilot',
  'escalareinolab',
  'supabase_db_escala-convites-http-lab',
];

export const DEFAULT_MANIFEST_PATH = 'docs/sql/preflight/manifest-catalogo.json';

export const DEFAULT_INTERNAL_HOST = '127.0.0.1';
export const DEFAULT_INTERNAL_PORT = '5432';

export const DEFAULT_CONTAINER_PATH =
  '/nix/var/nix/profiles/default/bin:/usr/lib/postgresql/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin';

export const SESSION_READ_ONLY_CMD = 'set session characteristics as transaction read only';
export const SESSION_SEARCH_PATH_CMD = 'set search_path = pg_catalog, public';

export const CATALOG_QUERY = `select cat, count(*) n, md5(string_agg(k||h, ';' order by k)) agg from (select 'table_acl' cat, n.nspname||'.'||c.relname k, md5(coalesce(c.relacl::text,'')) h from pg_class c join pg_namespace n on n.oid=c.relnamespace where n.nspname in ('app_private','public') and c.relkind='r' union all select 'indexes', n.nspname||'.'||c.relname, md5(coalesce(string_agg(pg_get_indexdef(i.indexrelid), ' | ' order by pg_get_indexdef(i.indexrelid)),'')) from pg_class c join pg_namespace n on n.oid=c.relnamespace left join pg_index i on i.indrelid=c.oid where n.nspname in ('app_private','public') and c.relkind='r' group by n.nspname, c.relname union all select 'constraints', n.nspname||'.'||c.relname, md5(coalesce(string_agg(pg_get_constraintdef(k.oid), ' | ' order by pg_get_constraintdef(k.oid)),'')) from pg_class c join pg_namespace n on n.oid=c.relnamespace left join pg_constraint k on k.conrelid=c.oid where n.nspname in ('app_private','public') and c.relkind='r' group by n.nspname, c.relname union all select 'sequences', s.schemaname, md5(coalesce(string_agg(s.sequencename||s.data_type::text||s.start_value::text||s.increment_by::text||s.min_value::text||s.max_value::text||s.cache_size::text||(s.cycle)::text, '|' order by s.sequencename),'')) from pg_sequences s where s.schemaname in ('app_private','public') group by s.schemaname union all select 'function_acl', n.nspname, md5(coalesce(string_agg(p.oid::regprocedure::text||coalesce(p.proacl::text,''), '|' order by p.oid::regprocedure::text),'')) from pg_proc p join pg_namespace n on n.oid=p.pronamespace where n.nspname in ('app_private','public') group by n.nspname) x group by cat order by cat;`;

export function validateDatabaseName(banco) {
  if (!banco || typeof banco !== 'string') {
    return {
      valid: false,
      error: 'Parâmetro --banco é obrigatório. Informe --banco=escala_rehearsal_<nome> ou --banco=postgres.',
    };
  }
  const trimmed = banco.trim();
  if (!ALLOWED_DB_PATTERN.test(trimmed)) {
    return {
      valid: false,
      error: `Nome de banco '${trimmed}' recusado pela regra estrita. Permitidos: escala_rehearsal_<nome> (letras minúsculas, dígitos, sublinhado, até 40 chars) ou 'postgres' (banco isolado de ensaio).`,
    };
  }
  return { valid: true, value: trimmed };
}

export function validateContainerName(container) {
  if (!container || typeof container !== 'string') {
    return { valid: false, error: 'Nome de contêiner não pode ser vazio.' };
  }
  const trimmed = container.trim();
  if (!ALLOWED_CONTAINER_PATTERN.test(trimmed)) {
    return {
      valid: false,
      error: `Nome de contêiner '${trimmed}' inválido pelo padrão de segurança.`,
    };
  }
  const lower = trimmed.toLowerCase();
  for (const forbidden of FORBIDDEN_CONTAINER_SUBSTRINGS) {
    if (lower.includes(forbidden.toLowerCase())) {
      return {
        valid: false,
        error: `Acesso ao contêiner/alvo '${trimmed}' estritamente proibido por regra de governança.`,
      };
    }
  }
  return { valid: true, value: trimmed };
}

export function validateContainerForDatabase(container, banco) {
  if (banco === 'postgres') {
    if (!ALLOWED_POSTGRES_CONTAINERS.includes(container)) {
      return {
        valid: false,
        error: `O banco 'postgres' só pode ser verificado no contêiner de ensaio autorizado (${ALLOWED_POSTGRES_CONTAINERS.join(', ')}). Contêiner '${container}' não autorizado para o banco 'postgres'.`,
      };
    }
  }
  return { valid: true };
}

export function validateUser(user) {
  const targetUser = user || 'postgres';
  if (!ALLOWED_USERS.includes(targetUser)) {
    return {
      valid: false,
      error: `Usuário '${targetUser}' não autorizado. Usuários permitidos: ${ALLOWED_USERS.join(', ')}.`,
    };
  }
  return { valid: true, value: targetUser };
}

export function validateManifestData(manifestData) {
  if (!manifestData || typeof manifestData !== 'object' || Array.isArray(manifestData)) {
    return {
      valid: false,
      error: 'Manifesto deve ser um objeto JSON válido.',
    };
  }

  const aggregates = manifestData.aggregates;
  if (!Array.isArray(aggregates)) {
    return {
      valid: false,
      error: "Campo 'aggregates' não encontrado ou não é um array no manifesto.",
    };
  }

  if (aggregates.length !== MANDATORY_CATEGORIES.length) {
    return {
      valid: false,
      error: `Manifesto inválido: esperado exatamente ${MANDATORY_CATEGORIES.length} agregados obrigatórios (${MANDATORY_CATEGORIES.join(', ')}), mas encontrados ${aggregates.length}.`,
    };
  }

  const seenCategories = new Set();
  const allowedKeys = new Set(['category', 'count', 'hash']);

  for (let i = 0; i < aggregates.length; i++) {
    const item = aggregates[i];
    if (!item || typeof item !== 'object' || Array.isArray(item)) {
      return {
        valid: false,
        error: `Item ${i} em aggregates não é um objeto válido.`,
      };
    }

    // Recusa campos excedentes
    const itemKeys = Object.keys(item);
    for (const key of itemKeys) {
      if (!allowedKeys.has(key)) {
        return {
          valid: false,
          error: `Item ${i} em aggregates contém campo excedente não autorizado: '${key}'.`,
        };
      }
    }

    const { category, count, hash } = item;

    if (!category || typeof category !== 'string' || !MANDATORY_CATEGORIES.includes(category)) {
      return {
        valid: false,
        error: `Categoria inválida ou não obrigatória no item ${i}: '${category}'.`,
      };
    }

    if (seenCategories.has(category)) {
      return {
        valid: false,
        error: `Categoria duplicada no manifesto: '${category}'.`,
      };
    }
    seenCategories.add(category);

    if (typeof count !== 'number' || !Number.isInteger(count) || count < 0) {
      return {
        valid: false,
        error: `Contagem 'count' inválida no item '${category}': deve ser inteiro não-negativo.`,
      };
    }

    if (typeof hash !== 'string' || !/^[0-9a-f]{32}$/i.test(hash.trim())) {
      return {
        valid: false,
        error: `Hash 'hash' inválido no item '${category}': deve ser hash MD5 hexadecimal com exatamente 32 caracteres.`,
      };
    }
  }

  // Confirma que todas as 4 obrigatórias estão presentes
  for (const mandatory of MANDATORY_CATEGORIES) {
    if (!seenCategories.has(mandatory)) {
      return {
        valid: false,
        error: `Categoria obrigatória ausente no manifesto: '${mandatory}'.`,
      };
    }
  }

  return { valid: true, value: aggregates };
}

export function parseCatalogOutput(rawText) {
  if (!rawText || typeof rawText !== 'string' || rawText.trim().length === 0) {
    return {
      success: false,
      error: 'Saída do psql vazia ou sem registros de catálogo.',
    };
  }

  const lines = rawText
    .split(/\r?\n/)
    .map(line => line.trim())
    .filter(line => line.length > 0 && !line.startsWith('--'));

  if (lines.length === 0) {
    return {
      success: false,
      error: 'Nenhum registro retornado pelo catálogo após filtragem.',
    };
  }

  const records = [];
  const seenCategories = new Set();

  for (const line of lines) {
    const parts = line.split('|');
    if (parts.length !== 3) {
      return {
        success: false,
        error: `Linha malformada na saída do catálogo (esperados exatamente 3 campos delimitados por '|', obtidos ${parts.length}): '${line}'`,
      };
    }

    const category = parts[0].trim();
    const countStr = parts[1].trim();
    const hash = parts[2].trim();

    if (!category || !/^[a-z_]{1,30}$/.test(category)) {
      return {
        success: false,
        error: `Nome de categoria inválido na saída: '${category}'`,
      };
    }

    if (seenCategories.has(category)) {
      return {
        success: false,
        error: `Categoria duplicada '${category}' detectada na saída do catálogo.`,
      };
    }
    seenCategories.add(category);

    // Validação estrita de inteiro sem sufixos (ex: rejeita '26abc' ou '26.0')
    if (!/^\d+$/.test(countStr)) {
      return {
        success: false,
        error: `Contagem não-inteira estrita na saída para categoria '${category}': '${countStr}'`,
      };
    }
    const count = Number.parseInt(countStr, 10);

    // Validação estrita de hash MD5 de 32 chars
    if (!/^[0-9a-f]{32}$/i.test(hash)) {
      return {
        success: false,
        error: `Hash MD5 inválido na saída para categoria '${category}': '${hash}'`,
      };
    }

    records.push({ category, count, hash });
  }

  return { success: true, records };
}

export function validateCatalogOutputCategories(records) {
  if (!Array.isArray(records) || records.length === 0) {
    return {
      valid: false,
      code: 1,
      error: 'Divergência de catálogo: nenhum registro de categoria retornado pelo catálogo.',
    };
  }

  const seen = new Set();
  const present = [];

  for (const item of records) {
    const cat = item.category;
    if (seen.has(cat)) {
      return {
        valid: false,
        code: 2,
        error: `Saída malformada: categoria duplicada '${cat}' detectada na saída do catálogo.`,
      };
    }
    seen.add(cat);
    present.push(cat);
  }

  const extra = present.filter(c => !MANDATORY_CATEGORIES.includes(c));
  if (extra.length > 0) {
    return {
      valid: false,
      code: 1,
      error: `Divergência de catálogo: categoria(s) extra(s) não autorizada(s) encontrada(s) no banco: ${extra.join(', ')}.`,
      diffs: extra.map(c => `Categoria extra presente no banco-alvo: '${c}'.`),
    };
  }

  const missing = MANDATORY_CATEGORIES.filter(c => !seen.has(c));
  if (missing.length > 0) {
    return {
      valid: false,
      code: 1,
      error: `Divergência de catálogo: categoria(s) obrigatória(s) ausente(s) no banco: ${missing.join(', ')}.`,
      diffs: missing.map(c => `Categoria obrigatória ausente no banco-alvo: '${c}'.`),
    };
  }

  if (records.length !== MANDATORY_CATEGORIES.length) {
    return {
      valid: false,
      code: 1,
      error: `Divergência de catálogo: esperado exatamente ${MANDATORY_CATEGORIES.length} categorias, obtidas ${records.length}.`,
    };
  }

  return { valid: true };
}

export function compareCatalog(expectedAggregates, actualAggregates) {
  const expectedMap = new Map();
  for (const item of expectedAggregates || []) {
    expectedMap.set(item.category, { count: item.count, hash: item.hash });
  }

  const actualMap = new Map();
  for (const item of actualAggregates || []) {
    actualMap.set(item.category, { count: item.count, hash: item.hash });
  }

  // Verifica obrigatoriedade das 4 categorias
  let allMatch = true;
  const categoriesResult = {};
  const divergenceList = [];

  const allCategories = Array.from(
    new Set([...MANDATORY_CATEGORIES, ...actualMap.keys()])
  ).sort();

  for (const cat of allCategories) {
    const exp = expectedMap.get(cat);
    const act = actualMap.get(cat);

    const catResult = {
      expected: exp || null,
      actual: act || null,
      match: false,
      diffs: [],
    };

    if (!exp) {
      catResult.diffs.push(`Categoria extra presente no banco-alvo: não esperada no manifesto.`);
      allMatch = false;
    } else if (!act) {
      catResult.diffs.push(`Categoria obrigatória ausente no banco-alvo: esperada contagem ${exp.count} e hash ${exp.hash}.`);
      allMatch = false;
    } else {
      if (exp.count !== act.count) {
        catResult.diffs.push(`Contagem divergente: esperado ${exp.count}, obtido ${act.count}.`);
      }
      if (exp.hash.toLowerCase() !== act.hash.toLowerCase()) {
        catResult.diffs.push(`Hash MD5 divergente: esperado ${exp.hash}, obtido ${act.hash}.`);
      }
      if (catResult.diffs.length === 0) {
        catResult.match = true;
      } else {
        allMatch = false;
      }
    }

    categoriesResult[cat] = catResult;
    if (!catResult.match) {
      divergenceList.push({ category: cat, diffs: catResult.diffs });
    }
  }

  let summary = '';
  if (allMatch) {
    summary = `APROVADO: Todos os agregados do catálogo (${MANDATORY_CATEGORIES.length} categorias obrigatórias) coincidem perfeitamente com o manifesto canônico.`;
  } else {
    summary = `RECUSADO: Divergência de catálogo detectada em ${divergenceList.length} categoria(s). Instalação de SQL futuro proibida.`;
  }

  return {
    match: allMatch,
    categories: categoriesResult,
    divergences: divergenceList,
    summary,
  };
}

export function parseCliArgs(argv) {
  const args = argv.slice(2);
  const options = {
    banco: null,
    container: 'supabase_db_ensaio-58',
    manifesto: DEFAULT_MANIFEST_PATH,
    user: 'postgres',
    help: false,
  };

  for (const arg of args) {
    if (arg === '--help' || arg === '-h') {
      options.help = true;
    } else if (arg.startsWith('--banco=')) {
      options.banco = arg.slice('--banco='.length);
    } else if (arg.startsWith('--container=')) {
      options.container = arg.slice('--container='.length);
    } else if (arg.startsWith('--manifesto=')) {
      options.manifesto = arg.slice('--manifesto='.length);
    } else if (arg.startsWith('--user=')) {
      options.user = arg.slice('--user='.length);
    }
  }

  return options;
}

export function sanitizeLibpqEnv(sourceEnv = process.env) {
  const cleanEnv = {};
  for (const [key, val] of Object.entries(sourceEnv)) {
    if (!/^PG/i.test(key)) {
      cleanEnv[key] = val;
    }
  }
  return cleanEnv;
}

export function buildPsqlArgs({
  container,
  banco,
  user,
  host = DEFAULT_INTERNAL_HOST,
  port = DEFAULT_INTERNAL_PORT,
  sql,
  isDocker = true,
  containerPath = DEFAULT_CONTAINER_PATH,
}) {
  const psqlBaseArgs = [
    'psql',
    '-X', // Ignora .psqlrc (garantia contra configurações externas)
    '-q', // Modo quiet (silencia respostas de SET)
    '-h', host,
    '-p', String(port),
    '-U', user,
    '-d', banco,
    '-v', 'ON_ERROR_STOP=1',
    '-P', 'pager=off',
    '-t', // Tuplas apenas
    '-A', // Desalinhado
    '-F', '|', // Separador por pipe
    '-c', SESSION_READ_ONLY_CMD, // Impõe transação somente leitura no início da sessão
    '-c', SESSION_SEARCH_PATH_CMD, // Fixa contexto de serialização de regprocedure
    '-c', sql,
  ];

  if (isDocker) {
    return [
      'exec',
      '-i',
      container,
      'env',
      '-i',
      `PATH=${containerPath}`,
      ...psqlBaseArgs,
    ];
  }
  return psqlBaseArgs;
}

export async function executeQueryInDocker(container, banco, user, sql) {
  const spawnArgs = buildPsqlArgs({ container, banco, user, sql, isDocker: true });
  const cleanEnv = sanitizeLibpqEnv(process.env);
  return new Promise((resolve, reject) => {
    const proc = spawn('docker', spawnArgs, {
      env: cleanEnv,
      stdio: ['pipe', 'pipe', 'pipe'],
    });

    let stdout = '';
    let stderr = '';

    proc.stdout.on('data', d => {
      stdout += d.toString();
    });
    proc.stderr.on('data', d => {
      stderr += d.toString();
    });

    proc.on('close', code => {
      resolve({ code, stdout: stdout.trim(), stderr: stderr.trim() });
    });

    proc.on('error', err => {
      reject(err);
    });
  });
}

export async function runPreflightCatalog(options, execFn = null) {
  const dbVal = validateDatabaseName(options.banco);
  if (!dbVal.valid) {
    return {
      code: 2,
      success: false,
      error: dbVal.error,
    };
  }
  const banco = dbVal.value;

  const contVal = validateContainerName(options.container);
  if (!contVal.valid) {
    return {
      code: 2,
      success: false,
      error: contVal.error,
    };
  }
  const container = contVal.value;

  const userVal = validateUser(options.user);
  if (!userVal.valid) {
    return {
      code: 2,
      success: false,
      error: userVal.error,
    };
  }
  const user = userVal.value;

  const crossVal = validateContainerForDatabase(container, banco);
  if (!crossVal.valid) {
    return {
      code: 2,
      success: false,
      error: crossVal.error,
    };
  }

  const manifestPath = path.resolve(process.cwd(), options.manifesto);
  if (!fs.existsSync(manifestPath)) {
    return {
      code: 2,
      success: false,
      error: `Manifesto não encontrado no caminho especificado: ${manifestPath}`,
    };
  }

  let manifestData;
  try {
    const rawContent = fs.readFileSync(manifestPath, 'utf8');
    manifestData = JSON.parse(rawContent);
  } catch (err) {
    return {
      code: 2,
      success: false,
      error: `Falha ao ler ou interpretar JSON do manifesto (${manifestPath}): ${err.message}`,
    };
  }

  const manifestValidation = validateManifestData(manifestData);
  if (!manifestValidation.valid) {
    return {
      code: 2,
      success: false,
      error: manifestValidation.error,
    };
  }
  const expectedAggregates = manifestValidation.value;

  const queryExecutor = execFn || (async () => executeQueryInDocker(container, banco, user, CATALOG_QUERY));

  let queryResult;
  try {
    queryResult = await queryExecutor();
  } catch (err) {
    return {
      code: 2,
      success: false,
      error: `Falha ao executar consulta de catálogo no banco: ${err.message}`,
    };
  }

  if (queryResult.code !== 0) {
    return {
      code: 2,
      success: false,
      error: `Execução psql retornou código de erro ${queryResult.code}: ${queryResult.stderr}`,
    };
  }

  const parseResult = parseCatalogOutput(queryResult.stdout);
  if (!parseResult.success) {
    return {
      code: 2,
      success: false,
      error: parseResult.error,
    };
  }
  const actualAggregates = parseResult.records;

  const categoryValidation = validateCatalogOutputCategories(actualAggregates);
  if (!categoryValidation.valid) {
    return {
      code: categoryValidation.code,
      success: false,
      error: categoryValidation.error,
      divergences: categoryValidation.diffs || [],
    };
  }

  const comparison = compareCatalog(expectedAggregates, actualAggregates);

  return {
    code: comparison.match ? 0 : 1,
    success: comparison.match,
    comparison,
    actualAggregates,
    expectedAggregates,
  };
}

export function printHelp() {
  console.log(`
Uso:
  node tools/preflight-catalogo.js --banco=<nome> [opções]

Parâmetros:
  --banco=<nome>         Obrigatório. Nome do banco-alvo. Deve ser escala_rehearsal_<nome> ou 'postgres'.
  --container=<nome>     Nome do contêiner Docker (padrão: supabase_db_ensaio-58).
  --manifesto=<caminho>  Caminho do manifesto de catálogo (padrão: docs/sql/preflight/manifest-catalogo.json).
  --user=<usuario>       Usuário do PostgreSQL (restrito estritamente a 'postgres').
  --help, -h             Exibe esta mensagem de ajuda.

Códigos de saída:
  0: Sucesso. Catálogo coincide integralmente com as 4 categorias obrigatórias do manifesto.
  1: Divergência de catálogo detectada (fail-closed).
  2: Erro operacional, parâmetro inválido, manifesto inválido, saída malformada ou falha de execução.
`);
}

async function main() {
  const options = parseCliArgs(process.argv);
  if (options.help) {
    printHelp();
    process.exit(0);
  }

  console.log('--- PREFLIGHT DE CATÁLOGO (ISSUE #58) ---');
  console.log(`Banco-alvo:   ${options.banco || '(não informado)'}`);
  console.log(`Contêiner:    ${options.container}`);
  console.log(`Usuário:      ${options.user || 'postgres'}`);
  console.log(`Manifesto:    ${options.manifesto}`);
  console.log('Executando consulta estrita de catálogo (somente leitura -X, transaction_read_only, search_path fixado)...');

  const result = await runPreflightCatalog(options);

  if (result.code === 2) {
    console.error(`\n[ERRO OPERACIONAL] ${result.error}`);
    process.exit(2);
  }

  if (!result.comparison) {
    console.log('\n--- RESULTADOS POR CATEGORIA ---');
    console.log(`  [DIVERGÊNCIA] ${result.error}`);
    for (const diff of (result.divergences || [])) {
      console.log(`       - ${diff}`);
    }
    console.log('\n----------------------------------------');
    console.log(`STATUS: RECUSADO: Divergência no conjunto de categorias do catálogo. Instalação de SQL futuro proibida.`);
    console.log('----------------------------------------');
    process.exit(1);
  }

  console.log('\n--- RESULTADOS POR CATEGORIA ---');
  for (const [cat, detail] of Object.entries(result.comparison.categories)) {
    if (detail.match) {
      console.log(`  [OK] ${cat.padEnd(14)}: n=${detail.actual.count}, hash=${detail.actual.hash}`);
    } else {
      console.log(`  [DIVERGÊNCIA] ${cat.padEnd(14)}:`);
      for (const diff of detail.diffs) {
        console.log(`       - ${diff}`);
      }
      if (detail.expected) {
        console.log(`       - Esperado: n=${detail.expected.count}, hash=${detail.expected.hash}`);
      }
      if (detail.actual) {
        console.log(`       - Obtido:   n=${detail.actual.count}, hash=${detail.actual.hash}`);
      }
    }
  }

  console.log('\n----------------------------------------');
  console.log(`STATUS: ${result.comparison.summary}`);
  console.log('----------------------------------------');

  process.exit(result.code);
}

// Execução via CLI direta
if (process.argv[1] && import.meta.url === pathToFileURL(fs.realpathSync(process.argv[1])).href) {
  main().catch(err => {
    console.error(`Erro inesperado: ${err.message}`);
    process.exit(2);
  });
}
