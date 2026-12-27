import { describe, test } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';

const SQL_DIR = path.resolve('docs/sql');
const PRIMEIRA_EXIGIDA = 32;

// Auxiliares que não são aplicados de forma permanente. A palavra precisa vir logo após o número.
// Reversões (rollback/reversao) NÃO entram aqui: elas regravam funções e precisam da guarda.
const AUXILIAR = /^\d{3}[a-z]?_(verify|preflight|validate|rehearsal|comparacao|manifesto|baseline)(_|\.)/;

const GUARDA = [
  "if current_setting('server_encoding') <> 'utf8' or pg_client_encoding() <> 'utf8' then",
  "raise exception 'banco e conexao precisam usar utf8 (client_encoding=%).', pg_client_encoding();",
  'end if;'
].join(' ');

function listarMigracoesExigidas() {
  return fs
    .readdirSync(SQL_DIR)
    .filter((nome) => /^\d{3}.*\.sql$/.test(nome))
    .filter((nome) => Number(nome.slice(0, 3)) >= PRIMEIRA_EXIGIDA && !AUXILIAR.test(nome))
    .sort();
}

// Separa os comandos de nível superior, ignorando comentários e respeitando aspas e dollar-quoting.
function comandosDeTopo(sql) {
  const token = /--[^\n]*|\/\*[\s\S]*?\*\/|'(?:[^']|'')*'|"(?:[^"]|"")*"|(\$[A-Za-z_0-9]*\$)[\s\S]*?\1|;|[^;'"$/-]+|[\s\S]/g;
  const comandos = [];
  let atual = '';
  for (const [parte] of sql.replace(/\r\n/g, '\n').replace(/^\\.*$/gm, '').matchAll(token)) {
    if (parte.startsWith('--') || parte.startsWith('/*')) {
      atual += ' ';
    } else if (parte === ';') {
      comandos.push(atual.trim());
      atual = '';
    } else {
      atual += parte;
    }
  }
  if (atual.trim()) comandos.push(atual.trim());
  return comandos.filter(Boolean);
}

const normalizar = (texto) =>
  texto.replace(/--[^\n]*/g, ' ').replace(/\s+/g, ' ').trim().toLowerCase();

// Devolve null quando a migração está protegida, ou o motivo da reprovação.
function motivoReprovacao(sql) {
  const comandos = comandosDeTopo(sql);
  const curtos = comandos.map(normalizar);

  if (curtos[0] !== 'begin') return 'o primeiro comando precisa ser begin;';
  if (curtos.at(-1) !== 'commit') return 'o último comando precisa ser commit;';
  const controle = curtos.slice(1, -1).find((c) =>
    /^(begin|start transaction|commit|end|rollback|abort|savepoint|prepare transaction)\b/.test(c));
  if (controle) return `controle de transação no meio do arquivo: ${controle}`;
  if (curtos.some((c) => /^set\b.*(client_encoding|\bnames\b)/.test(c))) {
    return 'a migração não pode redefinir client_encoding';
  }

  // A guarda precisa ser o segundo comando: nada é executado antes dela.
  const bloco = curtos[1].match(/^do (\$[a-z_0-9]*\$) begin (.*) end;? \1$/);
  if (!bloco) return 'o segundo comando precisa ser o bloco DO da guarda de codificação';
  if (bloco[2] !== GUARDA) return 'o bloco da guarda diverge da forma aprovada na issue #195';
  return null;
}

describe('Issue #195 — guarda de codificação nas migrações', () => {
  const migracoes = listarMigracoesExigidas();

  test('A varredura encontra as migrações 032 a 035', () => {
    for (const numero of ['032', '033', '034', '035']) {
      assert.ok(migracoes.some((nome) => nome.startsWith(`${numero}_`)), `Migração ${numero} não encontrada pela varredura`);
    }
  });

  for (const nome of migracoes) {
    test(`${nome} aborta em sessão fora de UTF-8, dentro da própria transação`, () => {
      const motivo = motivoReprovacao(fs.readFileSync(path.join(SQL_DIR, nome), 'utf8'));
      assert.equal(motivo, null, `${nome}: ${motivo}. Copiar o bloco $preflight$ da migração 032 logo após o begin;`);
    });
  }

  test('Contraprovas em memória: cada forma de perder a proteção é reprovada', () => {
    const sql = fs
      .readFileSync(path.join(SQL_DIR, '035_service_template_church_validation.sql'), 'utf8')
      .replace(/\r\n/g, '\n');
    const guarda = sql.match(/do \$preflight\$[\s\S]*?\$preflight\$;\n/)[0];
    assert.equal(motivoReprovacao(sql), null, 'Controle: o arquivo original precisa ser aprovado');

    const adulteracoes = {
      'guarda removida': sql.replace(guarda, ''),
      'guarda comentada': sql.replace(guarda, guarda.replace(/^/gm, '-- ')),
      'guarda antes do begin': sql.replace(guarda, '').replace('\nbegin;\n', `\n${guarda}begin;\n`),
      'guarda no fim': sql.replace(guarda, '').replace(/\ncommit;\n$/, `\n${guarda}commit;\n`),
      'condição neutralizada': sql.replace("if current_setting('server_encoding')", "if false and current_setting('server_encoding')"),
      'or trocado por and': sql.replace("<> 'UTF8' or pg_client_encoding()", "<> 'UTF8' and pg_client_encoding()"),
      'raise rebaixado a notice': sql.replace("raise exception 'Banco e conexao", "raise notice 'Banco e conexao"),
      'exceção engolida': sql.replace(guarda, guarda.replace('end;\n$preflight$', 'exception when others then null;\nend;\n$preflight$')),
      'sem begin': sql.replace('\nbegin;\n', '\n'),
      'sem commit': sql.replace(/\ncommit;\n$/, '\n'),
      'commit no meio': sql.replace(guarda, `${guarda}commit;\nbegin;\n`),
      'comando depois do commit': `${sql}select 1;\n`,
      'redefine client_encoding': sql.replace(guarda, `${guarda}set local client_encoding to 'WIN1252';\n`)
    };
    for (const [caso, texto] of Object.entries(adulteracoes)) {
      assert.notEqual(texto, sql, `Contraprova sem efeito: ${caso}`);
      assert.notEqual(motivoReprovacao(texto), null, `Deveria reprovar: ${caso}`);
    }
  });

  test('Auxiliares ficam fora da exigência, mas reversões não', () => {
    assert.ok(AUXILIAR.test('036_verify.sql'));
    assert.ok(AUXILIAR.test('036_rehearsal_exemplo.sql'));
    assert.equal(AUXILIAR.test('036_rollback.sql'), false);
    assert.equal(AUXILIAR.test('036_exemplo_verify_no_nome.sql'), false);
  });
});

describe('Issue #195 — verify_codificacao.sql', () => {
  const bytes = fs.readFileSync(path.join(SQL_DIR, 'verify_codificacao.sql'));
  const sql = bytes.toString('latin1');

  test('É ASCII puro, para não ser corrompido junto em sessão WIN1252', () => {
    assert.equal(bytes.findIndex((b) => b > 0x7f), -1, 'Usar escapes \\uXXXX no lugar de caracteres acentuados');
  });

  test('É um único bloco DO, sem comandos de escrita', () => {
    const comandos = comandosDeTopo(sql);
    assert.equal(comandos.length, 1);
    assert.match(comandos[0], /^do \$verify\$/);
    const semLiterais = normalizar(sql).replace(/'(?:[^']|'')*'/g, "''");
    assert.doesNotMatch(
      semLiterais,
      /\b(insert|update|delete|merge|create|alter|drop|truncate|grant|revoke|comment on|execute|copy|commit|call|perform)\b/
    );
  });
});
