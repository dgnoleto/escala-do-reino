# Registro da coleta do manifesto da 031

Proveniência dos valores de `docs/sql/031_manifesto_teste.sql`.

## Coleta

- Data: 2026-12-27
- Origem: ambiente de TESTE (`yshmtmjqwwsjrclhaqaf`), leitura somente leitura do catálogo.
- Executor da leitura: Antigravity, pela conexão MCP exclusiva do TESTE.
- `search_path` da sessão de coleta: `public`, pelo mesmo motivo registrado para a 030: `pg_get_constraintdef` renderiza chaves estrangeiras conforme o caminho de busca.
- Chaves no manifesto: 91.

**O manifesto não foi transcrito.** A consulta de coleta emite as próprias linhas do `INSERT`, e o arquivo foi montado com o cabeçalho mais essa saída, trocando apenas a vírgula final da última linha por ponto e vírgula. Isso elimina a etapa de transcrição manual que existiu na coleta da 030.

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

Por isso o manifesto registra a chave `relacl_efetiva`, e não o `relacl` cru. É o mesmo critério que o verify da 031 já aplica, em `coalesce(v_relacl, pg_catalog.acldefault('r', v_relowner_oid))`. A comparação continua cobrindo quem tem privilégio; o que deixa de ser comparado é a representação.

Dois fatos registrados por causa disso, ambos independentes da 031:

1. Não existe `REVOKE` nem `GRANT` sobre `app_private.members` ou `app_private.church_access` em nenhum arquivo de `docs/sql`. A ACL materializada do PILOTO não veio das migrações do repositório.
2. Os dois verifies adotam critérios opostos para `relacl` nulo. O da 030 trata como falha, exigindo `REVOKE` explícito, porque a tabela é criada pela própria migração. O da 031 aceita, resolvendo pela ACL padrão. Nenhum dos dois documenta a escolha.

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
