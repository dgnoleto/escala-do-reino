#!/usr/bin/env node

/**
 * tools/preflight-catalogo.js
 *
 * Verificação prévia de integridade de catálogo de banco de dados (Issue #58 - Passo 4).
 *
 * Regras Operacionais e de Governança (AGENTS.md):
 * 1. Opera em modo fail-closed: recusa instalação futura se o catálogo divergir do manifesto.
 * 2. Somente leitura: executa exclusivamente uma consulta SELECT sobre pg_catalog / information_schema.
 *    Sem SET de estado, sem DDL e sem DML.
 * 3. Validação estrita do banco-alvo (--banco): aceita apenas escala_rehearsal_[a-z0-9_]{1,40} ou postgres.
 * 4. Bloqueio fail-safe contra alvos de produção/piloto remotos.
 * 5. Não executa nenhum SQL de instalação.
 */

import fs from 'node:fs';
import path from 'node:path';
import { spawn } from 'node:child_process';
import { pathToFileURL } from 'node:url';

export const ALLOWED_DB_PATTERN = /^(escala_rehearsal_[a-z0-9_]{1,40}|postgres)$/;
export const ALLOWED_CONTAINER_PATTERN = /^[a-zA-Z0-9_\-\.]{1,63}$/;

export const FORBIDDEN_CONTAINER_SUBSTRINGS = [
  'jvpctgqudvjealzileib',
  'pilot',
  'escalareinolab',
  'supabase_db_escala-convites-http-lab',
];

export const DEFAULT_MANIFEST_PATH = 'docs/sql/preflight/manifest-catalogo.json';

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

export function parseCatalogOutput(rawText) {
  if (!rawText || typeof rawText !== 'string') {
    return [];
  }
  const lines = rawText
    .split(/\r?\n/)
    .map(line => line.trim())
    .filter(line => line.length > 0 && !line.startsWith('--'));

  const records = [];
  for (const line of lines) {
    const parts = line.split('|').map(p => p.trim());
    if (parts.length >= 3) {
      const category = parts[0];
      const count = Number.parseInt(parts[1], 10);
      const hash = parts[2];
      if (category && !Number.isNaN(count) && hash) {
        records.push({ category, count, hash });
      }
    }
  }
  return records;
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

  const allCategories = Array.from(
    new Set([...expectedMap.keys(), ...actualMap.keys()])
  ).sort();

  let allMatch = true;
  const categoriesResult = {};
  const divergenceList = [];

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
      catResult.diffs.push(`Categoria ausente no banco-alvo: esperada contagem ${exp.count} e hash ${exp.hash}.`);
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
    summary = `APROVADO: Todos os agregados do catálogo (${allCategories.length} categorias) coincidem com o manifesto canônico.`;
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
    modo: 'docker',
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
    } else if (arg.startsWith('--modo=')) {
      options.modo = arg.slice('--modo='.length);
    } else if (arg.startsWith('--user=')) {
      options.user = arg.slice('--user='.length);
    }
  }

  return options;
}

export async function executeQueryInDocker(container, banco, user, sql) {
  return new Promise((resolve, reject) => {
    const proc = spawn(
      'docker',
      [
        'exec',
        '-i',
        container,
        'psql',
        '-U',
        user,
        '-d',
        banco,
        '-v',
        'ON_ERROR_STOP=1',
        '-P',
        'pager=off',
        '-t',
        '-A',
        '-F',
        '|',
        '-c',
        sql,
      ],
      { stdio: ['pipe', 'pipe', 'pipe'] }
    );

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

  if (!manifestData.aggregates || !Array.isArray(manifestData.aggregates)) {
    return {
      code: 2,
      success: false,
      error: `Formato de manifesto inválido: array 'aggregates' não encontrado em ${manifestPath}`,
    };
  }

  const queryExecutor = execFn || (async () => executeQueryInDocker(container, banco, options.user || 'postgres', CATALOG_QUERY));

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

  const actualAggregates = parseCatalogOutput(queryResult.stdout);
  const comparison = compareCatalog(manifestData.aggregates, actualAggregates);

  return {
    code: comparison.match ? 0 : 1,
    success: comparison.match,
    comparison,
    actualAggregates,
    expectedAggregates: manifestData.aggregates,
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
  --help, -h             Exibe esta mensagem de ajuda.

Códigos de saída:
  0: Sucesso. Catálogo coincide com o manifesto.
  1: Divergência de catálogo detectada (fail-closed).
  2: Erro de parâmetro, segurança ou execução.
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
  console.log(`Manifesto:    ${options.manifesto}`);
  console.log('Executando consulta estrita de catálogo (somente leitura SELECT)...');

  const result = await runPreflightCatalog(options);

  if (result.code === 2) {
    console.error(`\n[ERRO OPERACIONAL] ${result.error}`);
    process.exit(2);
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
