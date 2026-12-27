# Registro da coleta do manifesto da 030

Proveniência dos valores de `docs/sql/030_manifesto_teste.sql`.

## Coleta

- Data: 2026-12-26
- Origem: ambiente de TESTE (`yshmtmjqwwsjrclhaqaf`), leitura somente leitura do catálogo.
- Executor da leitura: Antigravity, pela conexão MCP exclusiva do TESTE.
- `search_path` da sessão de coleta: `public`. Fixado porque `pg_get_constraintdef` renderiza chaves estrangeiras como `auth.users(id)` ou `users(id)` conforme o caminho de busca (ver `docs/sql/concurrency/2026-12-13-diagnostico-preflight-026.txt`).
- Linhas retornadas na coleta: 58. O manifesto versionado tem 59 chaves, porque `meta.server_version_major` foi acrescentada depois, a partir das leituras de versão registradas abaixo.

Uma primeira tentativa de coleta foi descartada. A consulta projetava `pg_get_userbyid()` (tipo `name`, 63 bytes) no primeiro ramo do `UNION ALL`, o que tipava a coluna de valores como `name` e truncava em 63 caracteres as definições de constraint e de índice, as assinaturas e os defaults. A consulta foi corrigida com `::text` explícito em cada ramo e a coleta foi refeita.

### Consulta usada na coleta

Executada em uma única chamada, para que o `set` valesse para a consulta:

```sql
set search_path = public;

with alvo_tabela as (
  select c.oid, c.relowner, c.relrowsecurity, c.relforcerowsecurity, c.relacl
  from pg_class c
  join pg_namespace n on n.oid = c.relnamespace
  where n.nspname = 'app_private' and c.relname = 'church_liturgy_leaders'
),
rpcs as (
  select p.oid, p.proname, p.proowner, p.prosecdef, p.proconfig, p.proacl
  from pg_proc p
  join pg_namespace n on n.oid = p.pronamespace
  where n.nspname = 'public'
    and p.proname in (
      'list_church_liturgy_leaders', 'add_church_liturgy_leader', 'remove_church_liturgy_leader',
      'create_church_event_edition', 'create_church_event', 'assign_event_liturgy_leader'
    )
)
select chave, valor from (
  select 'meta.search_path'::text as chave, current_setting('search_path')::text as valor
  union all
  select 'tabela.dono'::text, pg_get_userbyid(t.relowner)::text from alvo_tabela t
  union all
  select 'tabela.rls'::text, t.relrowsecurity::text from alvo_tabela t
  union all
  select 'tabela.force_rls'::text, t.relforcerowsecurity::text from alvo_tabela t
  union all
  select 'tabela.relacl'::text, coalesce(array_to_string(t.relacl::text[], ','), '(null)')::text from alvo_tabela t
  union all
  select 'tabela.policies.count'::text, (select count(*) from pg_policy pol where pol.polrelid = t.oid)::text from alvo_tabela t
  union all
  select ('tabela.coluna.' || a.attname)::text,
         (format_type(a.atttypid, a.atttypmod) || '|ordem=' || a.attnum::text
          || '|notnull=' || a.attnotnull::text
          || '|default=' || coalesce(pg_get_expr(d.adbin, d.adrelid), '(none)'))::text
  from pg_attribute a
  join alvo_tabela t on t.oid = a.attrelid
  left join pg_attrdef d on d.adrelid = a.attrelid and d.adnum = a.attnum
  where a.attnum > 0 and not a.attisdropped
  union all
  select ('tabela.constraint.' || con.conname)::text, pg_get_constraintdef(con.oid)::text
  from pg_constraint con join alvo_tabela t on t.oid = con.conrelid
  union all
  select ('tabela.indice.' || i.relname)::text, pg_get_indexdef(x.indexrelid)::text
  from pg_index x
  join pg_class i on i.oid = x.indexrelid
  join alvo_tabela t on t.oid = x.indrelid
  union all
  select ('rpc.' || r.proname || '.args')::text, pg_get_function_identity_arguments(r.oid)::text from rpcs r
  union all
  select ('rpc.' || r.proname || '.dono')::text, pg_get_userbyid(r.proowner)::text from rpcs r
  union all
  select ('rpc.' || r.proname || '.secdef')::text, r.prosecdef::text from rpcs r
  union all
  select ('rpc.' || r.proname || '.config')::text, coalesce(array_to_string(r.proconfig, ','), '(null)')::text from rpcs r
  union all
  select ('rpc.' || r.proname || '.proacl')::text, coalesce(array_to_string(r.proacl::text[], ','), '(null)')::text from rpcs r
  union all
  select ('rpc.' || r.proname || '.md5')::text,
         md5(btrim(regexp_replace(replace(pg_get_functiondef(r.oid), E'\r', ''), '[[:space:]]+', ' ', 'g')))::text
  from rpcs r
) s
order by chave;
```

A saída dessa consulta é exatamente o conteúdo de `docs/sql/030_manifesto_teste.sql`, salvo `meta.server_version_major`, acrescentada depois. Para reconferir a coleta, basta executar a consulta acima no TESTE e comparar com o manifesto.

### Saídas das leituras de versão

```text
PILOTO (jvpctgqudvjealzileib)
 server_version | server_version_num
----------------+--------------------
 17.12          | 170012

TESTE (yshmtmjqwwsjrclhaqaf)
 server_version | server_version_num
----------------+--------------------
 17.12          | 170012
```

## Versões do PostgreSQL

Leituras independentes, somente leitura:

- PILOTO (`jvpctgqudvjealzileib`): `server_version = 17.12`, `server_version_num = 170012`.
- TESTE (`yshmtmjqwwsjrclhaqaf`): `server_version = 17.12`, `server_version_num = 170012`.

A chave `meta.server_version_major` existe porque `tabela.relacl` depende da versão maior: o privilégio `MAINTAIN` (letra `m` no `aclitem`) só existe a partir do PostgreSQL 17. Em versão anterior, o mesmo objeto renderiza `arwdDxt` em vez de `arwdDxtm`. Sem essa chave, uma diferença de versão apareceria como divergência de ACL, sem explicação.

## Conferência do DDL em laboratório

O DDL da tabela em `docs/sql/030_church_liturgy_leaders.sql` foi executado em cluster PostgreSQL 16 efêmero, com dados fictícios e objetos de pré-requisito mínimos (`auth.users`, `app_private.churches`, `app_private.members`), e comparado com o manifesto.

- Chaves comparáveis nesse laboratório: 23 (as 21 da tabela mais `meta.search_path` e `meta.server_version_major`). As 36 chaves das seis RPCs ficaram fora, porque as funções não foram criadas no laboratório.
- Resultado: 21 iguais e 2 divergentes.
- Divergências: `meta.server_version_major` (esperado `17`, obtido `16`) e `tabela.relacl` (esperado `postgres=arwdDxtm/postgres`, obtido `postgres=arwdDxt/postgres`), ambas explicadas pela versão 16 do laboratório.

Colunas, ordem, tipos, defaults, as seis constraints por definição, os três índices por definição, dono, RLS, FORCE RLS e contagem de policies igual a zero reproduziram exatamente os valores do manifesto.

## Registros do laboratório

Cluster PostgreSQL 16.16 efêmero, criado e descartado na própria sessão, com dados fictícios e objetos de pré-requisito mínimos.

**(a) Comparação das 23 chaves cobertas, contra a tabela criada com o DDL real:**

```text
 meta.server_version_major | 17                         | 16                        | DIVERGENTE
 tabela.relacl             | postgres=arwdDxtm/postgres | postgres=arwdDxt/postgres | DIVERGENTE
 (as 21 demais chaves: OK)

 iguais | diferentes
--------+------------
     21 |          2
```

**(b) Execução de `030_comparacao_posaplicacao.sql` por `psql`, contra estado persistido:**

```text
$ psql ... -v ON_ERROR_STOP=1 -f 030_comparacao_posaplicacao.sql
  ...
  tabela.relacl [esperado=postgres=arwdDxtm/postgres | obtido=postgres=arwdDxt/postgres]
CONTEXT:  PL/pgSQL function inline_code_block line 32 at RAISE
exit code: 3
```

As 36 chaves das RPCs apareceram como ausentes porque as seis funções não foram criadas no laboratório. O `\ir` resolveu os dois arquivos a partir do diretório do script, a comparação correu contra o estado persistido e a reprovação devolveu código diferente de `0`.

**(c) Caminho de sucesso:**

Verificado com um script sintético de mesma estrutura (transação, manifesto e observado em tabelas temporárias iguais, asserção, marcador, `ROLLBACK`), e não com os arquivos reais, porque no laboratório em PostgreSQL 16 eles reprovam por construção.

```text
 COMPARACAO_030_POS_APLICACAO_APROVADA
(1 row)
ROLLBACK
exit code: 0
```

**(d) Tabelas temporárias remanescentes após o `ROLLBACK`:** 0.

## Limites deste registro

- A conferência de laboratório não cobre os corpos das seis RPCs.
- A coleta é um retrato do TESTE na data acima. Se o TESTE mudar, o manifesto precisa ser recoletado antes de servir como referência.
- O manifesto não cobre ACLs por coluna, validade de índices nem ACLs de schema, e não cobre os objetos da 031, que exigem manifesto próprio na janela da 031.
- Os registros do laboratório foram produzidos em PostgreSQL 16 e validam a mecânica (resolução do `\ir`, comparação contra estado persistido, códigos de saída e limpeza das tabelas temporárias), não os valores do manifesto, que são de PostgreSQL 17.
