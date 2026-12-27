# Registro da coleta do manifesto da 031

Proveniência dos valores de `docs/sql/031_manifesto_teste.sql`.

## Coleta

- Data: 2026-12-27
- Origem: ambiente de TESTE (`yshmtmjqwwsjrclhaqaf`), leitura somente leitura do catálogo.
- Executor da leitura: Antigravity, pela conexão MCP exclusiva do TESTE.
- `search_path` da sessão de coleta: `public`, pelo mesmo motivo registrado para a 030: `pg_get_constraintdef` renderiza chaves estrangeiras conforme o caminho de busca.
- Chaves no manifesto: 91.

**O manifesto não foi transcrito.** A consulta de coleta emite as próprias linhas do `INSERT`, e o arquivo foi montado com o cabeçalho mais essa saída, trocando apenas a vírgula final da última linha por ponto e vírgula. Isso elimina a etapa de transcrição manual que existiu na coleta da 030.

### Consulta geradora

Executada em uma única chamada no TESTE, com `search_path = public`. A projeção final emite as próprias linhas do `INSERT` do manifesto: o arquivo é o cabeçalho mais essa saída, com a vírgula da última linha trocada por ponto e vírgula. Para reconferir a coleta, basta executá-la no TESTE e comparar com `docs/sql/031_manifesto_teste.sql`.

```sql
set search_path = public;

with tabelas as (
  select c.oid, c.relname::text as nome, c.relowner, c.relrowsecurity, c.relforcerowsecurity,
         coalesce(c.relacl, pg_catalog.acldefault('r', c.relowner)) as relacl_efetiva
  from pg_class c join pg_namespace n on n.oid = c.relnamespace
  where n.nspname = 'app_private' and c.relname in ('members', 'church_access')
),
funcs as (
  select p.oid, n.nspname::text as esquema, p.proname::text as nome,
         p.proowner, p.prosecdef, p.proconfig, p.proacl
  from pg_proc p join pg_namespace n on n.oid = p.pronamespace
  where (n.nspname = 'public' and p.proname in ('update_church_member_admin', 'list_church_members_admin'))
     or (n.nspname = 'app_private' and p.proname = 'touch_member_updated_at')
),
pares as (
  select 'meta.search_path'::text as chave, current_setting('search_path')::text as valor
  union all
  select 'meta.server_version_major'::text, (current_setting('server_version_num')::int / 10000)::text
  union all
  select ('func.' || f.esquema || '.' || f.nome || '.args')::text, pg_get_function_identity_arguments(f.oid)::text from funcs f
  union all
  select ('func.' || f.esquema || '.' || f.nome || '.dono')::text, pg_get_userbyid(f.proowner)::text from funcs f
  union all
  select ('func.' || f.esquema || '.' || f.nome || '.secdef')::text, f.prosecdef::text from funcs f
  union all
  select ('func.' || f.esquema || '.' || f.nome || '.config')::text, coalesce(array_to_string(f.proconfig, ','), '(null)')::text from funcs f
  union all
  select ('func.' || f.esquema || '.' || f.nome || '.proacl')::text, coalesce(array_to_string(f.proacl::text[], ','), '(null)')::text from funcs f
  union all
  select ('func.' || f.esquema || '.' || f.nome || '.md5')::text,
         md5(btrim(regexp_replace(replace(pg_get_functiondef(f.oid), E'\r', ''), '[[:space:]]+', ' ', 'g')))::text from funcs f
  union all
  select ('trigger.' || t.nome || '.' || tg.tgname || '.def')::text, pg_get_triggerdef(tg.oid)::text
  from pg_trigger tg join tabelas t on t.oid = tg.tgrelid where not tg.tgisinternal
  union all
  select ('trigger.' || t.nome || '.' || tg.tgname || '.tgtype')::text, tg.tgtype::int::text
  from pg_trigger tg join tabelas t on t.oid = tg.tgrelid where not tg.tgisinternal
  union all
  select ('trigger.' || t.nome || '.' || tg.tgname || '.tgenabled')::text, tg.tgenabled::text
  from pg_trigger tg join tabelas t on t.oid = tg.tgrelid where not tg.tgisinternal
  union all
  select ('tabela.' || t.nome || '.dono')::text, pg_get_userbyid(t.relowner)::text from tabelas t
  union all
  select ('tabela.' || t.nome || '.rls')::text, t.relrowsecurity::text from tabelas t
  union all
  select ('tabela.' || t.nome || '.force_rls')::text, t.relforcerowsecurity::text from tabelas t
  union all
  select ('tabela.' || t.nome || '.relacl_efetiva')::text, array_to_string(t.relacl_efetiva::text[], ',')::text from tabelas t
  union all
  select ('tabela.' || t.nome || '.policies.count')::text, (select count(*) from pg_policy pol where pol.polrelid = t.oid)::text from tabelas t
  union all
  select ('tabela.' || t.nome || '.coluna.' || a.attname)::text,
         (format_type(a.atttypid, a.atttypmod) || '|ordem=' || a.attnum::text
          || '|notnull=' || a.attnotnull::text
          || '|default=' || coalesce(pg_get_expr(d.adbin, d.adrelid), '(none)'))::text
  from pg_attribute a join tabelas t on t.oid = a.attrelid
  left join pg_attrdef d on d.adrelid = a.attrelid and d.adnum = a.attnum
  where a.attnum > 0 and not a.attisdropped
  union all
  select ('tabela.' || t.nome || '.constraint.' || con.conname)::text, pg_get_constraintdef(con.oid)::text
  from pg_constraint con join tabelas t on t.oid = con.conrelid
  union all
  select ('tabela.' || t.nome || '.indice.' || i.relname)::text, pg_get_indexdef(x.indexrelid)::text
  from pg_index x join pg_class i on i.oid = x.indexrelid join tabelas t on t.oid = x.indrelid
)
select '  (''' || chave || ''', ''' || replace(valor, '''', '''''') || '''),' as linha
from pares
order by chave;
```

O bloco `pares` desta consulta é idêntico, chave por chave, à projeção que `docs/sql/031_comparacao_manifesto.sql` calcula no alvo. Essa simetria é o que garante que uma divergência relatada seja diferença real, e não diferença de consulta.

## Escopo coberto

Objetos que a 031 cria ou altera, mais as dependências que o verify da 031 declara no seu escopo:

- `public.update_church_member_admin` (criada pela 031), `public.list_church_members_admin` e `app_private.touch_member_updated_at`: assinatura, dono, `prosecdef`, `proconfig`, `proacl` e corpo normalizado.
- `app_private.members` e `app_private.church_access`: dono, RLS, FORCE RLS, ACL efetiva, contagem de policies, colunas com tipo, ordem, nulidade e default, constraints por definição e índices por definição.
- Todos os triggers não internos das duas tabelas, com definição, `tgtype` e `tgenabled`: `members_touch_updated_at`, `members_protect_last_admin`, `church_access_touch_updated_at` e `church_access_protect_last_admin`.

## Comparação entre PILOTO e TESTE feita antes de construir o manifesto

As duas tabelas do escopo da 031 são anteriores a ela e são tocadas por outras migrações, ao contrário da tabela criada pela 030. Por isso os dois ambientes foram lidos e comparados **antes** de o manifesto existir, para não descobrir divergência alheia à 031 dentro da janela.

- Chaves no TESTE: 91. Chaves no PILOTO: 85.
- As 6 chaves presentes só no TESTE são as de `func.public.update_church_member_admin`, isto é, exatamente o que a 031 cria.
- Das 85 chaves comuns, 83 têm valor idêntico.
- Divergiram duas: `tabela.members.relacl` e `tabela.church_access.relacl`.

### A divergência de ACL

| Chave | TESTE | PILOTO |
|---|---|---|
| `relacl` cru de `app_private.members` | `(null)` | `postgres=arwdDxtm/postgres` |
| `relacl` cru de `app_private.church_access` | `(null)` | `postgres=arwdDxtm/postgres` |

`relacl` nulo é a ACL padrão: o dono tem tudo e ninguém mais tem nada. O valor explícito é a mesma ACL materializada por algum `REVOKE` ou `GRANT`. Leitura dirigida nos dois ambientes confirmou que a **ACL efetiva**, `coalesce(relacl, acldefault('r', relowner))`, é `postgres=arwdDxtm/postgres` nos dois, e que não há nenhum grant fora de `postgres` em nenhum dos dois.

Por isso o manifesto registra a chave `relacl_efetiva`, e não o `relacl` cru. É o mesmo critério que o verify da 031 já aplica, em `coalesce(v_relacl, pg_catalog.acldefault('r', v_relowner_oid))`. A comparação continua cobrindo quem tem privilégio; o que deixa de ser comparado é a representação. A escolha também evita um efeito perverso, pelo motivo explicado a seguir: comparar a representação crua reprovaria o PILOTO, cuja ACL é compatível com o que a `001` produz, contra um TESTE em que essa materialização está ausente.

### Origem da divergência

A `001_initial_access_structure.sql` cria `app_private.members` e `app_private.church_access` (linhas 44 e 58) e, na linha 180, executa:

```sql
revoke all on all tables in schema app_private from public, anon, authenticated, service_role;
```

Em PostgreSQL, um `REVOKE` materializa a `relacl` mesmo quando não retira privilégio nenhum. Verificado em cluster efêmero:

```text
depois do create           | (NULL)
depois do revoke em schema | {postgres=arwdDxt/postgres}
```

O resultado é `arwdDxt` em PostgreSQL 16; em 17 a mesma operação produz `arwdDxtm`, por causa do privilégio `MAINTAIN`.

Logo, a ACL materializada do PILOTO nessas duas tabelas é compatível com o efeito desse `REVOKE`, e a `relacl` nula do TESTE indica que essa materialização está ausente no estado observado lá. A evidência são duas ACLs lidas num instante, e não sustenta afirmação mais ampla: não diz como a ACL do PILOTO foi parar lá, nem qual foi o histórico do TESTE. Entre as trajetórias possíveis estão a `001` não ter sido executada como está escrita no TESTE e as tabelas terem sido recriadas depois sem repetir o comando, mas existem outras, e nada aqui escolhe entre elas.

Fica registrada uma pendência, independente da 031: aplicar esse `REVOKE` no TESTE faria os dois ambientes convergirem também na representação.

Um segundo fato, também independente da 031: os dois verifies adotam critérios opostos para `relacl` nulo. O da 030 trata como falha, exigindo `REVOKE` explícito, porque a tabela é criada pela própria migração. O da 031 aceita, resolvendo pela ACL padrão. Nenhum dos dois documenta a escolha.

## Versões do PostgreSQL

Leituras independentes, somente leitura, em 2026-12-27:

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

A chave `meta.server_version_major` existe pelo mesmo motivo da 030: a ACL depende da versão maior, porque o privilégio `MAINTAIN` só existe a partir do PostgreSQL 17.

## Registro do laboratório

Cluster PostgreSQL 16.16 efêmero, criado e descartado na própria sessão.

`docs/sql/031_comparacao_posaplicacao.sql` foi executado por `psql` contra um cluster sem os objetos. O `\ir` resolveu os dois arquivos, o manifesto carregou, a comparação correu e a reprovação devolveu código de saída `3`, listando cada chave ausente.

```text
$ psql ... -v ON_ERROR_STOP=1 -f 031_comparacao_posaplicacao.sql
  ...
  trigger.members.members_touch_updated_at.tgtype [esperado=19 | obtido=(ausente)]
CONTEXT:  PL/pgSQL function inline_code_block line 32 at RAISE
exit code: 3
```

Esse teste valida a mecânica — resolução do `\ir`, carga do manifesto, comparação e código de saída — e não os valores, que são de PostgreSQL 17.

## Limites deste registro

- A coleta é um retrato do TESTE na data acima. Se o TESTE mudar, o manifesto precisa ser recoletado antes de servir como referência.
- O manifesto não cobre ACLs por coluna, validade de índices nem ACLs de schema.
- O manifesto compara a ACL efetiva, não a representação; uma diferença apenas de representação, como a registrada acima, não é acusada.
- A aprovação dos arquivos reais contra os valores de PostgreSQL 17 não é demonstrada por este registro. Isso só fica demonstrado pelo ensaio transacional no alvo.
- A comparação de `proacl` e `proconfig` é textual: uma permutação equivalente reprova. O efeito é parada indevida, nunca aprovação falsa.
