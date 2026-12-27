import { describe, test } from 'node:test';
import assert from 'node:assert/strict';
import crypto from 'node:crypto';
import fs from 'node:fs';
import path from 'node:path';

// O QUE CADA CHECAGEM FAZ. Todo .sql em docs/sql e subpastas cai em exatamente um destes casos:
//   1. runner: conteúdo inteiro idêntico ao modelo;
//   2. arquivo sem guarda: conteúdo inteiro igual ao SHA-256 declarado em DECLARADOS. A declaração é
//      uma decisão humana revisada, não prova de que o arquivo não escreve;
//   3. migração com a guarda: bytes proibidos (barra invertida, CR, NUL), UTF-8 válido, prefixo
//      (comentários -- e a guarda exata) e sufixo (commit;).
// O MIOLO SQL DAS MIGRAÇÕES NÃO É CONFERIDO e depende de revisão humana: passam, por exemplo, um
// commit intermediário, uma mudança de client_encoding, uma variável :nome do psql ou um commit;
// final dentro de comentário de bloco não fechado. Também não garante que a guarda será executada:
// isso depende da invocação. Não interpreta SQL de propósito: um segundo analisador nunca seria
// equivalente ao do psql. Nome, número e pasta não isentam ninguém.
// Regras para quem escreve migrações: docs/sql/README.md, seção 3.
const SQL_DIR = path.resolve('docs/sql');
const DECLARADOS = path.resolve('test/issue-195-sql-sem-guarda.txt');
const MIGRACOES = [
  '032_manage_church_admin_replay_auth.sql',
  '033_team_role_delete_inactivate_history.sql',
  '034_assign_event_participant_item_nulo.sql',
  '035_service_template_church_validation.sql'
];

const GUARDA = `begin;

-- Guarda de codificação (issue #195): aborta a transação antes de qualquer escrita.
do $preflight$
begin
  if current_setting('server_encoding') <> 'UTF8' or pg_client_encoding() <> 'UTF8' then
    raise exception 'Banco e conexao precisam usar UTF8 (client_encoding=%).', pg_client_encoding();
  end if;
end;
$preflight$;
`;

// null quando os bytes atendem às regras; caso contrário, o motivo.
function reprovaMigracao(bytes) {
  if (bytes.includes(0x5c)) return 'contém barra invertida: nenhum metacomando do psql é admitido';
  if (bytes.includes(0x0d)) return 'contém CR: só LF é admitido como fim de linha';
  if (bytes.includes(0x00)) return 'contém NUL: o psql descarta o resto da linha e pode engolir o begin;';
  const texto = bytes.toString('utf8');
  if (!Buffer.from(texto, 'utf8').equals(bytes)) return 'não é UTF-8 válido';
  // Sem CR e sem NUL, uma linha iniciada por -- é comentário até o LF.
  const cabecalho = texto.match(/^(?:--[^\n]*\n|\n)*/)[0];
  if (!texto.startsWith(GUARDA, cabecalho.length)) return 'depois do cabeçalho de comentários precisa vir a guarda, idêntica à aprovada';
  if (!texto.endsWith('\ncommit;\n')) return 'os últimos bytes precisam ser commit;';
  return null;
}

const modeloRunner = (migracao) => {
  const numero = migracao.slice(0, 3);
  return String.raw`-- Runner da migracao ${numero}: contrato de invocacao (Issue #195).
-- Uso, em sessao nova: psql -X "<conexao>" -f docs/sql/run_${numero}.sql
-- Arquivo de procedimento (nao e migracao). Sem credenciais e sem dados. Nao autoriza execucao.
-- Os runners sao iguais, exceto pelo numero e pelo arquivo incluido.

\set ON_ERROR_STOP on
\set ON_ERROR_ROLLBACK off
\set AUTOCOMMIT on
\set SINGLELINE off
\set SINGLESTEP off

do $$
declare
  v_user text := current_user;
  v_search_path text := current_setting('search_path');
begin
  if v_user <> 'postgres' then
    raise exception 'Papel executor inesperado: current_user=% (esperado: postgres). Abortando antes de qualquer alteracao.', v_user;
  end if;

  if current_setting('server_encoding') <> 'UTF8' or pg_client_encoding() <> 'UTF8' then
    raise exception 'Banco e conexao precisam usar UTF8 (client_encoding=%). Definir PGCLIENTENCODING=UTF8. Abortando antes de qualquer alteracao.', pg_client_encoding();
  end if;

  if 'auth' = any(current_schemas(false)) or not ('public' = any(current_schemas(false))) then
    raise exception 'search_path incompativel na conexao executora: search_path=% (esperado: incluir public e nao incluir auth). Abortando antes de qualquer alteracao.', v_search_path;
  end if;
end
$$;

\ir ${migracao}
`;
};

const sha256 = (bytes) => crypto.createHash('sha256').update(bytes).digest('hex');
// Só para os declarados: alguns checkouts antigos no Windows têm CRLF em disco e LF no Git.
const semCRLF = (bytes) => Buffer.from(bytes.toString('latin1').replaceAll('\r\n', '\n'), 'latin1');

function auditar(arquivos, declarados) {
  const falhas = [];
  for (const { nome, bytes } of arquivos) {
    const runnerDe = MIGRACOES.find((m) => nome === `run_${m.slice(0, 3)}.sql`);
    let motivo;
    if (declarados.has(nome)) {
      motivo = declarados.get(nome) === sha256(semCRLF(bytes)) ? null : 'declarado sem guarda, mas o conteúdo mudou';
    } else if (runnerDe) {
      motivo = bytes.equals(Buffer.from(modeloRunner(runnerDe))) ? null : 'o runner difere do modelo';
    } else {
      motivo = reprovaMigracao(bytes);
    }
    if (motivo) falhas.push(`${nome}: ${motivo}`);
  }
  return falhas;
}

const ler = (nome) => fs.readFileSync(path.join(SQL_DIR, nome));
const arquivosReais = fs
  .readdirSync(SQL_DIR, { recursive: true })
  .map((nome) => String(nome).replaceAll('\\', '/'))
  .filter((nome) => /\.sql$/i.test(nome))
  .map((nome) => ({ nome, bytes: ler(nome) }));
const declarados = new Map(
  fs.readFileSync(DECLARADOS, 'utf8').split(/\r?\n/).filter((l) => l && !l.startsWith('#'))
    .map((l) => [l.slice(66), l.slice(0, 64)])
);

describe('Issue #195 — guarda de codificação nos arquivos do repositório', () => {
  test('Todo .sql de docs/sql tem a guarda, é runner do modelo ou está declarado', () => {
    assert.deepEqual(auditar(arquivosReais, declarados), []);
  });

  test('As migrações 032 a 035 têm a guarda e um runner; nenhuma está declarada', () => {
    const nomes = new Set(arquivosReais.map((a) => a.nome));
    for (const migracao of MIGRACOES) {
      assert.equal(reprovaMigracao(ler(migracao)), null, migracao);
      const runner = `run_${migracao.slice(0, 3)}.sql`;
      assert.ok(nomes.has(runner), `Falta ${runner}`);
      assert.ok(!declarados.has(migracao) && !declarados.has(runner), `${migracao} não pode ser declarada sem guarda`);
    }
    for (const nome of declarados.keys()) assert.ok(nomes.has(nome), `Declaração sem arquivo: ${nome}`);
  });

  test('Contraprovas de bytes', () => {
    for (const migracao of MIGRACOES) {
      const integra = ler(migracao).toString('utf8');
      const casos = {
        'barra: \\if false em volta da guarda': integra.replace(GUARDA, () => `\\if false\n${GUARDA}\\endif\n`),
        'barra dentro de comentário': `-- \\\n${integra}`,
        'barra em literal, depois da guarda': integra.replace(/commit;\n$/, "select '\\';\ncommit;\n"),
        'CR encerrando comentário do cabeçalho': `-- a\rcommit;\n${integra}`,
        'CRLF no arquivo inteiro': integra.replaceAll('\n', '\r\n'),
        'NUL no comentário antes do begin: engole o begin e custa a atomicidade': integra.replace('\nbegin;\n', '\n-- a\0\nbegin;\n'),
        'NUL depois da guarda': integra.replace(/commit;\n$/, '-- a\0\ncommit;\n'),
        'BOM': `\uFEFF${integra}`,
        'literal em caixa trocada': integra.replace("<> 'UTF8'", "<> 'utf8'"),
        'guarda removida': integra.replace(GUARDA, 'begin;\n'),
        'comando antes do begin': integra.replace(GUARDA, () => `select 1;\n${GUARDA}`),
        'comentário de bloco antes do begin': integra.replace(GUARDA, () => `/*\n${GUARDA}*/\n`),
        'sem commit no fim': integra.replace(/commit;\n$/, '')
      };
      for (const [caso, texto] of Object.entries(casos)) {
        assert.notEqual(texto, integra, `Contraprova sem efeito: ${caso}`);
        assert.notEqual(reprovaMigracao(Buffer.from(texto)), null, `${migracao} deveria reprovar: ${caso}`);
      }
      // Cada byte proibido é acusado pela própria regra, não por outra que venha depois.
      for (const [byte, motivo] of [['\\', /barra/], ['\r', /CR/], ['\0', /NUL/]]) {
        assert.match(reprovaMigracao(Buffer.from(`-- a${byte}\n${integra}`)), motivo);
      }
      assert.notEqual(reprovaMigracao(Buffer.from(integra, 'latin1')), null, 'Arquivo salvo em LATIN1');
    }
  });

  test('Contraprovas de isenção: nem o nome nem o conteúdo alterado passam', () => {
    const novo = (nome, texto) => auditar([{ nome, bytes: Buffer.from(texto) }], declarados).length;
    for (const nome of ['036_verify_x.sql', '036_rehearsal_x.sql', '005_x.sql', 'run_036.sql', 'ensaio/x.sql', 'X.SQL']) {
      assert.equal(novo(nome, 'select 1 as id into exemplo;\n'), 1, `select into em ${nome}`);
      assert.equal(novo(nome, "notify pgrst, 'reload schema';\n"), 1, `notify em ${nome}`);
      assert.equal(novo(nome, 'select 1;\n'), 1, `Não declarado: ${nome}`);
    }
    for (const nome of declarados.keys()) {
      const original = ler(nome).toString('latin1');
      for (const acrescimo of ['select 1 as id into exemplo;\n', "notify pgrst, 'reload schema';\n"]) {
        const bytes = Buffer.from(original + acrescimo, 'latin1');
        assert.equal(auditar([{ nome, bytes }], declarados).length, 1, `${nome} + ${acrescimo}`);
      }
    }
  });

  test('Contraprova do runner: qualquer byte diferente reprova', () => {
    for (const migracao of MIGRACOES) {
      const nome = `run_${migracao.slice(0, 3)}.sql`;
      const texto = ler(nome).toString('utf8');
      for (const alterado of [texto.replace('ON_ERROR_STOP on', 'ON_ERROR_STOP off'), `${texto}select 1;\n`]) {
        assert.equal(auditar([{ nome, bytes: Buffer.from(alterado) }], declarados).length, 1);
      }
    }
  });

  test('verify_codificacao.sql é ASCII puro, para não ser corrompido em sessão WIN1252', () => {
    assert.equal(ler('verify_codificacao.sql').findIndex((b) => b > 0x7f), -1);
  });
});
