# Registro da coleta do manifesto da 030

Proveniência dos valores de `docs/sql/030_manifesto_teste.sql`.

## Coleta

- Data: 2026-12-26
- Origem: ambiente de TESTE (`yshmtmjqwwsjrclhaqaf`), leitura somente leitura do catálogo.
- Executor da leitura: Antigravity, pela conexão MCP exclusiva do TESTE.
- `search_path` da sessão de coleta: `public`. Fixado porque `pg_get_constraintdef` renderiza chaves estrangeiras como `auth.users(id)` ou `users(id)` conforme o caminho de busca (ver `docs/sql/concurrency/2026-12-13-diagnostico-preflight-026.txt`).
- Linhas retornadas na coleta: 58. O manifesto versionado tem 59 chaves, porque `meta.server_version_major` foi acrescentada depois, a partir das leituras de versão registradas abaixo.

Uma primeira tentativa de coleta foi descartada. A consulta projetava `pg_get_userbyid()` (tipo `name`, 63 bytes) no primeiro ramo do `UNION ALL`, o que tipava a coluna de valores como `name` e truncava em 63 caracteres as definições de constraint e de índice, as assinaturas e os defaults. A consulta foi corrigida com `::text` explícito em cada ramo e a coleta foi refeita.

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

## Limites deste registro

- A conferência de laboratório não cobre os corpos das seis RPCs.
- A coleta é um retrato do TESTE na data acima. Se o TESTE mudar, o manifesto precisa ser recoletado antes de servir como referência.
- O manifesto não cobre ACLs por coluna, validade de índices nem ACLs de schema, e não cobre os objetos da 031, que exigem manifesto próprio na janela da 031.
