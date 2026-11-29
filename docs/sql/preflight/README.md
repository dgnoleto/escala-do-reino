# Preflight de Catálogo de Banco de Dados

## 1. Contexto e Objetivo

No âmbito da **Issue #58** (Gate 3 SQL 024, reconciliação de baseline) e como requisito prévio para pacotes futuros como a **Issue #91** (endurecimento do incremento 021), este preflight tem a finalidade de **recusar a instalação de SQL futuro** se o catálogo do banco-alvo divergir do estado esperado.

A ferramenta opera em modelo **fail-closed**: qualquer divergência de contagem ou hash agregado em relação ao manifesto canônico interrompe o processo com código de saída diferente de zero.

---

## 2. Manifesto de Catálogo (`docs/sql/preflight/manifest-catalogo.json`)

O manifesto registra o baseline canônico extraído do banco de ensaio `ensaio-58` (PostgreSQL 17, migrações 001–022, 024, 025 e 026 aplicadas):

| Categoria | Contagem ($n$) | Hash MD5 do Agregado (`agg`) |
|---|---|---|
| `constraints` | 26 | `34ea855ae3b5e80f2a6f7f5dfb917d0a` |
| `function_acl` | 2 | `8c7fed22a6187006abfc4eab690a4b1f` |
| `indexes` | 26 | `d534f9ba4bd656c0e975a86823038b97` |
| `table_acl` | 26 | `c6738a31abbcf941146f45b9855114d7` |

*Nota: Em sequências (`sequences`), ambos os esquemas (`app_private` e `public`) contêm 0 registros, não compondo linha no agrupamento final.*

---

## 3. Consulta de Catálogo (Somente Leitura)

A ferramenta executa exclusivamente uma única consulta `SELECT` sobre os metadados do PostgreSQL (`pg_class`, `pg_namespace`, `pg_index`, `pg_constraint`, `pg_sequences`, `pg_proc`), sem qualquer comando `SET`, DDL ou DML:

```sql
select cat, count(*) n, md5(string_agg(k||h, ';' order by k)) agg from (
  select 'table_acl' cat, n.nspname||'.'||c.relname k, md5(coalesce(c.relacl::text,'')) h
  from pg_class c join pg_namespace n on n.oid=c.relnamespace
  where n.nspname in ('app_private','public') and c.relkind='r'
  union all
  select 'indexes', n.nspname||'.'||c.relname, md5(coalesce(string_agg(pg_get_indexdef(i.indexrelid), ' | ' order by pg_get_indexdef(i.indexrelid)),''))
  from pg_class c join pg_namespace n on n.oid=c.relnamespace
  left join pg_index i on i.indrelid=c.oid
  where n.nspname in ('app_private','public') and c.relkind='r'
  group by n.nspname, c.relname
  union all
  select 'constraints', n.nspname||'.'||c.relname, md5(coalesce(string_agg(pg_get_constraintdef(k.oid), ' | ' order by pg_get_constraintdef(k.oid)),''))
  from pg_class c join pg_namespace n on n.oid=c.relnamespace
  left join pg_constraint k on k.conrelid=c.oid
  where n.nspname in ('app_private','public') and c.relkind='r'
  group by n.nspname, c.relname
  union all
  select 'sequences', s.schemaname, md5(coalesce(string_agg(s.sequencename||s.data_type::text||s.start_value::text||s.increment_by::text||s.min_value::text||s.max_value::text||s.cache_size::text||(s.cycle)::text, '|' order by s.sequencename),''))
  from pg_sequences s
  where s.schemaname in ('app_private','public')
  group by s.schemaname
  union all
  select 'function_acl', n.nspname, md5(coalesce(string_agg(p.oid::regprocedure::text||coalesce(p.proacl::text,''), '|' order by p.oid::regprocedure::text),''))
  from pg_proc p join pg_namespace n on n.oid=p.pronamespace
  where n.nspname in ('app_private','public')
  group by n.nspname
) x group by cat order by cat;
```

---

## 4. Regras Estritas de Nomes de Banco (`--banco`)

Para garantir segurança operacional e prevenir conexões acidentais a alvos indevidos:
- O parâmetro `--banco=<nome>` é **obrigatório**.
- São aceitos estritamente:
  1. Bancos de ensaio: `^escala_rehearsal_[a-z0-9_]{1,40}$` (ex.: `escala_rehearsal_deploy`, `escala_rehearsal_024`);
  2. Banco de contêiner dedicado de ensaio: `^postgres$` (utilizado em contêineres descartáveis dedicados como `supabase_db_ensaio-58`).
- Qualquer outro nome (ex.: `template0`, `template1`, `test`, `prod`, `jvpctgqudvjealzileib` ou tentativas de injeção de comandos) é rejeitado imediatamente antes de qualquer interação com o banco, retornando código de saída `2`.

---

## 5. Códigos de Saída (Fail-Closed)

- **`0`**: Sucesso. Todas as categorias presentes no manifesto coincidem perfeitamente em contagem e hash.
- **`1`**: Divergência de catálogo detectada (contagem divergente, hash divergente ou categoria faltante/extra). Instalações de SQL subsequentes devem ser abortadas.
- **`2`**: Erro de validação de argumentos, banco não autorizado, falha de parsing do manifesto ou erro na execução do comando.

---

## 6. Limite Conhecido do Preflight

> [!WARNING]
> **Esta verificação de catálogo afere:**
> - Permissões de tabela (`table_acl`) nos esquemas `app_private` e `public`;
> - Definições de índices (`indexes`);
> - Definições de constraints (`constraints`);
> - Permissões de funções (`function_acl`).
>
> **NÃO afere:**
> - Corpos de funções SQL / PLpgSQL.
>
> **Divergência conhecida no piloto:**
> O piloto diverge do repositório no corpo de 6 funções:
> - **#86:** `list_church_members_admin`, `manage_church_admin`;
> - **#91:** `is_event_type_used`, `is_standard_activity_used`, `delete_event_type`, `delete_standard_activity`.
>
> Portanto, este preflight **não constitui prova de paridade de corpos de função**, limitando-se à validação estrita do catálogo estrutural e de permissões.

---

## 7. Exemplos de Execução

Execução contra contêiner dedicado de ensaio via Docker:
```bash
node tools/preflight-catalogo.js --banco=postgres --container=supabase_db_ensaio-58
```

Execução especificando manifesto customizado:
```bash
node tools/preflight-catalogo.js --banco=escala_rehearsal_deploy --container=supabase_db_ensaio-58 --manifesto=docs/sql/preflight/manifest-catalogo.json
```
