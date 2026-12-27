import { describe, test } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';

// COBERTURA DESTE TESTE: arquivos .sql de docs/sql e subpastas. A função de cada um é definida pelo
// nome (número de 3 dígitos, na raiz de docs/sql) e, para auxiliares, conferida pelo efeito.
// SQL fora de docs/sql não é visto. A regra é lista de PERMISSÃO: o que não for reconhecido reprova.
const SQL_DIR = path.resolve('docs/sql');
const PRIMEIRA_EXIGIDA = 32;
const PASSO_032 = 'docs/sql/032_manage_church_admin_replay_auth.sql';

// Arquivos sem número ou em subpasta que já existiam. Um arquivo novo nessas condições reprova até
// ser classificado aqui de forma consciente (ou renomeado para a convenção numérica).
const FORA_DA_CONVENCAO = new Set([
  'bootstrap_lab_environment.sql', 'verify_codificacao.sql', 'run_030.sql', 'run_031.sql',
  'concurrency/011_concurrency_session_a.sql', 'concurrency/011_concurrency_session_b.sql',
  'concurrency/013_concurrency_session_a.sql', 'concurrency/013_concurrency_session_b.sql',
  'concurrency/015_authority_isolation.sql', 'concurrency/015_authority_wait_session_a.sql',
  'concurrency/015_authority_wait_session_c.sql', 'concurrency/015_concurrency_fixtures.sql',
  'concurrency/015_concurrency_guard.sql', 'concurrency/015_concurrency_session_a.sql',
  'concurrency/015_concurrency_session_b.sql',
  'ensaio/ensaio_030_transacional.sql', 'ensaio/ensaio_031_transacional.sql',
  'src_011/01_preflight_guard.sql', 'src_011/02_evolve_receipts.sql',
  'src_011/03_rpcs/01_issue_church_invitation.sql', 'src_011/03_rpcs/02_get_invitation_details.sql',
  'src_011/03_rpcs/03_redeem_invitation_confirm_name.sql', 'src_011/03_rpcs/04_redeem_invitation_propose_name.sql',
  'src_011/03_rpcs/05_get_my_access_request.sql', 'src_011/03_rpcs/06_list_church_invitations.sql',
  'src_011/03_rpcs/07_list_church_access_requests.sql', 'src_011/03_rpcs/08_decide_access_request.sql',
  'src_011/03_rpcs/09_get_invitation_command_receipt.sql', 'src_011/04_grants_and_security.sql',
  'src_011/05_tests/01_fixtures_helpers.sql', 'src_011/05_tests/02_scenarios_01_to_10.sql',
  'src_011/05_tests/03_scenarios_11_to_20.sql', 'src_011/05_tests/04_scenarios_21_to_25.sql'
]);

const AUXILIAR = /^\d{3}[a-z]?_(verify|preflight|validate|rehearsal|comparacao|manifesto|baseline)(_|\.)/;
const RUNNER = /^run_(\d{3})\.sql$/;

const CONDICAO = "  if current_setting('server_encoding') <> 'UTF8' or pg_client_encoding() <> 'UTF8' then\n";
// Comparada byte a byte, inclusive maiúsculas: <> 'utf8' seria sempre verdadeiro e abortaria sempre.
const GUARDA =
  'do $trava$\nbegin\n' + CONDICAO +
  '    create temp table trava_codificacao (\n' +
  '      x integer constraint sessao_fora_de_utf8_nada_foi_gravado unique deferrable initially deferred\n' +
  '    );\n    insert into pg_temp.trava_codificacao values (1), (1);\n  end if;\nend;\n$trava$;\n' +
  '\n-- 2) Aborto com mensagem.\n' +
  'do $preflight$\nbegin\n' + CONDICAO +
  "    raise exception 'Banco e conexao precisam usar UTF8 (client_encoding=%).', pg_client_encoding();\n" +
  '  end if;\nend;\n$preflight$;\n';

const COMANDOS_PERMITIDOS =
  /^(create|alter|drop|grant|revoke|comment on|do|insert into|update|delete from|select|notify|set local (lock_timeout|statement_timeout))\b/;

// Divide em comandos de topo. Falha fechada: qualquer construção que psql e este leitor possam
// interpretar de forma diferente é recusada, em vez de adivinhada.
function lerComandos(sql) {
  const token = /--[^\n]*|'(?:[^']|'')*'|(\$(?:[A-Za-z_][A-Za-z_0-9]*)?\$)[\s\S]*?\1|::|[\s\S]/g;
  const comandos = [];
  let atual = '';
  let anterior = '';
  for (const [parte] of sql.matchAll(token)) {
    if (parte === '\\') return { erro: 'metacomando do psql (barra invertida) fora de string' };
    if (parte === ':') return { erro: 'interpolação de variável do psql (:nome)' };
    if (parte === "'" || parte === '"' || parte === '$') return { erro: `delimitador não reconhecido: ${parte}` };
    if (parte === '*' && anterior === '/') return { erro: 'comentário de bloco (o PostgreSQL aninha; usar --)' };
    if (/^['$]/.test(parte) && /[A-Za-z0-9_$&]/.test(anterior)) return { erro: 'string com prefixo (E, U&, B, X) ou tag colada a identificador' };
    if (parte.startsWith('--')) {
      atual += ' ';
    } else if (parte === ';') {
      comandos.push(atual.replace(/\s+/g, ' ').trim());
      atual = '';
    } else {
      atual += parte;
    }
    anterior = parte.at(-1);
  }
  if (atual.trim()) return { erro: 'comando sem ponto e vírgula no fim do arquivo' };
  return { comandos };
}

// null quando a migração está protegida; caso contrário, o motivo.
function reprovaMigracao(bytes) {
  let sql;
  try {
    sql = new TextDecoder('utf-8', { fatal: true, ignoreBOM: true }).decode(bytes).replace(/\r\n/g, '\n');
  } catch {
    return 'o arquivo não é UTF-8 válido';
  }
  if (sql.startsWith('\uFEFF')) return 'o arquivo tem BOM: fora de UTF-8 ele invalida o begin';
  if (sql.includes('\uFFFD')) return 'o arquivo contém U+FFFD (texto já perdido)';

  // Antes do begin só pode haver comentário de linha: nada consegue desviar, engolir ou pular a guarda.
  const inicio = sql.match(/^(?:--[^\n]*\n|\n)*begin;\n(?:--[^\n]*\n|\n)*/);
  if (!inicio) return 'antes de begin; só são aceitos comentários -- e linhas vazias';
  if (!sql.startsWith(GUARDA, inicio[0].length)) return 'a guarda precisa vir logo após begin; e ser idêntica à aprovada';

  const resto = sql.slice(inicio[0].length + GUARDA.length);
  if (/client_encoding|set\s+names|trava_codificacao|pg_temp|set\s+constraints/i.test(resto)) {
    return 'depois da guarda não se pode alterar a codificação nem a trava';
  }
  const { erro, comandos } = lerComandos(resto);
  if (erro) return erro;
  if (comandos.at(-1)?.toLowerCase() !== 'commit') return 'o último comando precisa ser commit;';
  const estranho = comandos.slice(0, -1).find((c) => !COMANDOS_PERMITIDOS.test(c.toLowerCase()));
  if (estranho !== undefined) return `comando fora da lista de permissão: ${estranho.slice(0, 60)}`;
  return null;
}

// Auxiliar é isento pelo EFEITO, não pelo nome: ou desfaz tudo (begin ... rollback) ou não contém
// comando de escrita. Limite: não segue o que uma função chamada por ele faz.
function reprovaAuxiliar(texto) {
  const sql = texto.replace(/\r\n/g, '\n');
  const { erro, comandos } = lerComandos(sql);
  if (erro) return `auxiliar: ${erro}`;
  const [primeiro, ...meio] = comandos.map((c) => c.toLowerCase());
  const ultimo = meio.pop();
  const transacao = /^(begin|start|commit|end|rollback|abort|prepare|savepoint|release)\b/;
  if (primeiro === 'begin' && ultimo === 'rollback' && !meio.some((c) => transacao.test(c))) return null;
  const semTexto = sql.replace(/--[^\n]*|'(?:[^']|'')*'/g, ' ');
  const escrita = semTexto.match(/\b(insert|update|delete|merge|create|alter|drop|truncate|grant|revoke|comment\s+on|execute|copy|call|set_config|nextval|setval|commit)\b/i);
  return escrita ? `auxiliar escreve (${escrita[0]}) sem begin ... rollback` : null;
}

// O runner é inteiro conhecido: tirando os comentários, só pode ser exatamente isto.
function runnerEsperado(migracao) {
  return [
    '\\set ON_ERROR_STOP on', '\\set ON_ERROR_ROLLBACK off', '\\set AUTOCOMMIT on',
    '\\set SINGLELINE off', '\\set SINGLESTEP off',
    'do $$', 'declare', '  v_user text := current_user;', "  v_search_path text := current_setting('search_path');", 'begin',
    "  if v_user <> 'postgres' then",
    "    raise exception 'Papel executor inesperado: current_user=% (esperado: postgres). Abortando antes de qualquer alteracao.', v_user;",
    '  end if;',
    CONDICAO.trimEnd(),
    "    raise exception 'Banco e conexao precisam usar UTF8 (client_encoding=%). Definir PGCLIENTENCODING=UTF8. Abortando antes de qualquer alteracao.', pg_client_encoding();",
    '  end if;',
    "  if 'auth' = any(current_schemas(false)) or not ('public' = any(current_schemas(false))) then",
    "    raise exception 'search_path incompativel na conexao executora: search_path=% (esperado: incluir public e nao incluir auth). Abortando antes de qualquer alteracao.', v_search_path;",
    '  end if;', 'end', '$$;',
    `\\ir ${migracao}`
  ].join('\n');
}
const semComentarios = (texto) =>
  texto.replace(/\r\n/g, '\n').split('\n').filter((l) => l !== '' && !l.startsWith('--')).join('\n');

// Classifica todos os .sql de uma lista de { nome, bytes } e devolve as reprovações.
function auditar(arquivos) {
  const falhas = [];
  const nomes = new Set(arquivos.map((a) => a.nome));
  for (const { nome, bytes } of arquivos) {
    const numero = /^\d{3}[^/]*$/.test(nome) ? Number(nome.slice(0, 3)) : null;
    const runner = nome.match(RUNNER);
    let motivo = null;
    if (FORA_DA_CONVENCAO.has(nome)) continue;
    if (runner && Number(runner[1]) >= PRIMEIRA_EXIGIDA) {
      const alvo = [...nomes].filter((n) => n.startsWith(`${runner[1]}_`) && !AUXILIAR.test(n));
      motivo = alvo.length === 1 && semComentarios(bytes.toString('utf8')) === runnerEsperado(alvo[0])
        ? null : 'o runner diverge da forma aprovada';
    } else if (numero === null) {
      motivo = 'nome fora da convenção (NNN_ na raiz de docs/sql): classificar em FORA_DA_CONVENCAO ou renomear';
    } else if (numero >= PRIMEIRA_EXIGIDA) {
      motivo = AUXILIAR.test(nome) ? reprovaAuxiliar(bytes.toString('utf8')) : reprovaMigracao(bytes);
    }
    if (motivo) falhas.push(`${nome}: ${motivo}`);
  }
  return falhas;
}

const arquivosReais = fs
  .readdirSync(SQL_DIR, { recursive: true })
  .map((nome) => String(nome).replaceAll('\\', '/'))
  .filter((nome) => /\.sql$/i.test(nome))
  .map((nome) => ({ nome, bytes: fs.readFileSync(path.join(SQL_DIR, nome)) }));

const migracao032 = fs.readFileSync(path.resolve(PASSO_032), 'utf8').replace(/\r\n/g, '\n');
const reprovaTexto = (texto) => reprovaMigracao(Buffer.from(texto, 'utf8'));

describe('Issue #195 — guarda de codificação nas migrações', () => {
  test('Todo .sql de docs/sql está classificado e, a partir da 032, protegido', () => {
    assert.deepEqual(auditar(arquivosReais), []);
  });

  test('A varredura alcança as migrações 032 a 035, os auxiliares e o runner da 032', () => {
    const nomes = arquivosReais.map((a) => a.nome);
    for (const numero of ['032', '033', '034', '035']) {
      assert.ok(nomes.some((n) => n.startsWith(`${numero}_`) && !AUXILIAR.test(n)), `Migração ${numero} não encontrada`);
    }
    assert.ok(nomes.includes('run_032.sql'), 'O runner da 032 é obrigatório: é nele que as flags do psql ficam versionadas');
    assert.ok(nomes.some((n) => n.includes('/')), 'A varredura precisa entrar nas subpastas');
    for (const nome of FORA_DA_CONVENCAO) assert.ok(nomes.includes(nome), `Exceção obsoleta em FORA_DA_CONVENCAO: ${nome}`);
  });

  test('Contraprovas: a guarda não executada, ou contornada, é reprovada', () => {
    assert.equal(reprovaTexto(migracao032), null, 'Controle: a forma íntegra precisa ser aprovada');
    const trocar = (de, para) => migracao032.replace(de, () => para);
    const casos = {
      // Metacomandos do psql
      '\\if false em volta da guarda': trocar(GUARDA, `\\if false\n${GUARDA}\\endif\n`),
      '\\if false só no aborto': trocar('do $preflight$', '\\if false\ndo $preflight$').replace('$preflight$;\n', () => '$preflight$;\n\\endif\n'),
      '\\r descarta a guarda': trocar('$preflight$;\n', '$preflight$ \\r\n'),
      '\\set antes do begin': trocar('\nbegin;\n', '\n\\set ON_ERROR_STOP off\nbegin;\n'),
      '\\c depois da guarda': trocar(GUARDA, `${GUARDA}\\c\n`),
      '\\encoding depois da guarda': trocar(GUARDA, `${GUARDA}\\encoding WIN1252\n`),
      '\\i no meio do arquivo': trocar(GUARDA, `${GUARDA}\\ir outro.sql\n`),
      'metacomando no fim de uma linha de SQL': trocar(GUARDA, `${GUARDA}select 1 \\gexec\n`),
      'variável do psql': trocar(GUARDA, `${GUARDA}:comando;\n`),
      // Guarda comentada, ausente, deslocada ou alterada
      'guarda removida': trocar(GUARDA, ''),
      'guarda em comentário de linha': trocar(GUARDA, GUARDA.replace(/^/gm, '-- ')),
      'guarda em comentário aninhado': trocar(GUARDA, `/* /* */\n${GUARDA}*/\n`),
      'guarda depois de outro comando': trocar(GUARDA, `select 1;\n${GUARDA}`),
      'guarda antes do begin': trocar(GUARDA, '').replace('\nbegin;\n', () => `\n${GUARDA}begin;\n`),
      'sem a trava': trocar(/do \$trava\$[\s\S]*?\$trava\$;\n/, ''),
      'sem o aborto': trocar(/do \$preflight\$[\s\S]*?\$preflight\$;\n/, ''),
      'literal em minúsculas (abortaria sempre)': migracao032.replaceAll("<> 'UTF8'", "<> 'utf8'"),
      'literal em minúsculas em um só ponto': trocar("<> 'UTF8'", "<> 'utf8'"),
      'condição neutralizada': trocar('  if current_setting', '  if false and current_setting'),
      'or trocado por and': trocar("'UTF8' or pg_client", "'UTF8' and pg_client"),
      'raise rebaixado a notice': trocar('raise exception \'Banco', 'raise notice \'Banco'),
      'exceção engolida': trocar('end;\n$preflight$', 'exception when others then null;\nend;\n$preflight$'),
      // Transação
      'sem begin': trocar('\nbegin;\n', '\n'),
      'sem commit': trocar(/\ncommit;\n$/, '\n'),
      'commit no meio': trocar(GUARDA, `${GUARDA}commit;\nbegin;\n`),
      'savepoint no meio': trocar(GUARDA, `${GUARDA}savepoint a;\n`),
      'comando depois do commit': `${migracao032}select 1;\n`,
      'commit escondido por aspas': trocar(/\ncommit;\n$/, "\nselect E'\\'; commit; --';\ncommit;\n"),
      // Codificação alterada depois da guarda
      'redefine client_encoding': trocar(GUARDA, `${GUARDA}set local client_encoding to 'WIN1252';\n`),
      'set names': trocar(GUARDA, `${GUARDA}set names 'WIN1252';\n`),
      'desfaz a trava': trocar(GUARDA, `${GUARDA}drop table pg_temp.trava_codificacao;\n`),
      // Bytes do arquivo
      'BOM': `\uFEFF${migracao032}`,
      'U+FFFD no fonte': trocar('Não', 'N\uFFFDo')
    };
    for (const [caso, texto] of Object.entries(casos)) {
      assert.notEqual(texto, migracao032, `Contraprova sem efeito: ${caso}`);
      assert.notEqual(reprovaTexto(texto), null, `Deveria reprovar: ${caso}`);
    }
    assert.notEqual(reprovaMigracao(Buffer.from(migracao032, 'latin1')), null, 'Deveria reprovar: arquivo salvo em LATIN1');
    assert.equal(reprovaTexto(migracao032.replaceAll('\n', '\r\n')), null, 'Fim de linha CRLF não é defeito');
  });

  test('Contraprovas: arquivo novo não escapa pelo nome nem pela pasta', () => {
    const arquivo = (nome, texto) => [{ nome, bytes: Buffer.from(texto, 'utf8') }];
    const desprotegida = migracao032.replace(GUARDA, () => '');
    const dml = 'begin;\nupdate app_private.members set status = status;\ncommit;\n';
    for (const [nome, texto] of [
      ['036_nova.sql', desprotegida],
      ['036_rollback.sql', desprotegida],
      ['036_NOVA.SQL', desprotegida],
      ['036_validate_dados.sql', dml],
      ['036_validate_dados.sql', 'update app_private.members set status = status;\n'],
      ['036_verify.sql', "do $$ begin execute 'drop table x'; end $$;\n"],
      ['036_rehearsal_x.sql', 'begin;\ndrop table x;\ncommit;\nbegin;\nrollback;\n'],
      ['036_rehearsal_x.sql', 'begin;\ndrop table x;\nend;\nbegin;\nrollback;\n'],
      ['aplicar_036.sql', migracao032],
      ['novos/036_nova.sql', migracao032]
    ]) {
      assert.equal(auditar(arquivo(nome, texto)).length, 1, `Deveria reprovar: ${nome}`);
    }
    assert.deepEqual(auditar(arquivo('036_nova.sql', migracao032)), []);
    assert.deepEqual(auditar(arquivo('036_rehearsal_x.sql', 'begin;\ndrop table x;\nrollback;\n')), []);
  });

  test('Contraprovas: o runner só passa na forma exata', () => {
    const runner = fs.readFileSync(path.join(SQL_DIR, 'run_032.sql'), 'utf8').replace(/\r\n/g, '\n');
    const audita = (texto) => auditar([
      { nome: path.basename(PASSO_032), bytes: Buffer.from(migracao032) },
      { nome: 'run_032.sql', bytes: Buffer.from(texto) }
    ]);
    assert.deepEqual(audita(runner), []);
    const casos = {
      'sem ON_ERROR_STOP': runner.replace('\\set ON_ERROR_STOP on\n', ''),
      'ON_ERROR_STOP desligado depois': runner.replace('\\ir ', '\\set ON_ERROR_STOP off\n\\ir '),
      'ON_ERROR_ROLLBACK ligado': runner.replace('ON_ERROR_ROLLBACK off', 'ON_ERROR_ROLLBACK on'),
      '\\if false na conferência': runner.replace('do $$', () => '\\if false\ndo $$').replace('$$;\n', () => '$$;\n\\endif\n'),
      'literal em minúsculas': runner.replace("<> 'UTF8'", "<> 'utf8'"),
      'inclui outro arquivo': runner.replace('\\ir 032_manage_church_admin_replay_auth.sql', '\\ir 031_update_church_member_admin.sql'),
      'SQL depois da migração': `${runner}select 1;\n`
    };
    for (const [caso, texto] of Object.entries(casos)) {
      assert.notEqual(texto, runner, `Contraprova sem efeito: ${caso}`);
      assert.equal(audita(texto).length, 1, `Deveria reprovar: ${caso}`);
    }
  });
});

describe('Issue #195 — verify_codificacao.sql', () => {
  const bytes = fs.readFileSync(path.join(SQL_DIR, 'verify_codificacao.sql'));

  test('É ASCII puro, para não ser corrompido junto em sessão WIN1252', () => {
    assert.equal(bytes.findIndex((b) => b > 0x7f), -1, 'Usar escapes \\uXXXX no lugar de caracteres acentuados');
  });

  test('É um único bloco DO, sem comandos de escrita', () => {
    const { erro, comandos } = lerComandos(bytes.toString('latin1').replace(/\r\n/g, '\n'));
    assert.equal(erro, undefined);
    assert.equal(comandos.length, 1);
    assert.match(comandos[0], /^do \$verify\$/);
    assert.equal(reprovaAuxiliar(bytes.toString('latin1')), null);
  });
});
