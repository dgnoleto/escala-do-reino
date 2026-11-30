# #58 — Comparação de catálogo: piloto ↔ banco de ensaio `escala_rehearsal_058` — 30/11/2026

Plano: [2026-11-30-plano-58-recuperacao-laboratorio.md](2026-11-30-plano-58-recuperacao-laboratorio.md) (PR #115, mesclado), passos 4.2 e 4.3.

## 1. Ambiente de ensaio

- Contêiner dedicado local `escala-ensaio-058`, imagem `public.ecr.aws/supabase/postgres:17.12.0.002` (PostgreSQL 17.12), publicado somente em `127.0.0.1:55801`.
- Banco descartável `escala_rehearsal_058`, criado no contêiner. Não é o contêiner de convites, não é o `escala_rehearsal_024` e não é o projeto Supabase na nuvem.
- Cadeia aplicada a partir de `origin/main` (`13ec29c`), com `ON_ERROR_STOP=1`, na ordem: `bootstrap_lab_environment.sql`, `001`, `003`, `005`, `007`, `009`, `011`, `013`, `015`, `016`, `017`, `018`, `019`, `020`, `021`, `022`, `024_service_template_instantiation_security`, `025_atomic_event_planning_installer` (que inclui `023a` e `023b`), `026`. Todos os passos terminaram com código 0.

## 2. Ajustes de ambiente (não alteram o repositório)

1. **Storage local (stub).** O `017` exige `storage.buckets` e `storage.objects`, que o contêiner não tem. Criado um stub com as colunas usadas pelos SQLs `017` e `019`, com RLS e grants. Não é o serviço Storage real.
2. **Extensão `pgcrypto` movida para o schema `extensions`.** O bootstrap instalou `pgcrypto` em `public`, o que adicionava 36 funções ao agregado `function_acl`. Isso causou a primeira recusa do preflight (hash `1022080ced05ae5d0a914ff331283c2f`, esperado `8c7fed22a6187006abfc4eab690a4b1f`). Após `ALTER EXTENSION pgcrypto SET SCHEMA extensions`, o preflight aprovou. Verificado que as 8 funções do repositório que chamam `pgcrypto` sem schema continuam resolvendo, porque o `search_path` do contêiner inclui `extensions`.

## 3. Resultados

### 3.1 Preflight contra o manifesto canônico (`docs/sql/preflight/manifest-catalogo.json`)

| Categoria | n | Hash | Resultado |
|---|---|---|---|
| constraints | 26 | `34ea855ae3b5e80f2a6f7f5dfb917d0a` | OK |
| function_acl | 2 | `8c7fed22a6187006abfc4eab690a4b1f` | OK (após o ajuste 2) |
| indexes | 26 | `d534f9ba4bd656c0e975a86823038b97` | OK |
| table_acl | 26 | `c6738a31abbcf941146f45b9855114d7` | OK |

Status: APROVADO (código 0).

### 3.2 Comparação direta com o piloto (`jvpctgqudvjealzileib`, somente leitura)

A mesma consulta de catálogo do preflight, executada no piloto em `set transaction read only`:

| Categoria | Piloto | Ensaio `escala_rehearsal_058` | Resultado |
|---|---|---|---|
| constraints | `34ea855ae3b5e80f2a6f7f5dfb917d0a` (26) | `34ea855ae3b5e80f2a6f7f5dfb917d0a` (26) | Idêntico |
| function_acl | `8c7fed22a6187006abfc4eab690a4b1f` (2) | `8c7fed22a6187006abfc4eab690a4b1f` (2) | Idêntico |
| indexes | `d534f9ba4bd656c0e975a86823038b97` (26) | `d534f9ba4bd656c0e975a86823038b97` (26) | Idêntico |
| table_acl | `c6738a31abbcf941146f45b9855114d7` (26) | `c6738a31abbcf941146f45b9855114d7` (26) | Idêntico |

## 4. Limites

- A comparação cobre ACL de tabelas, índices, constraints e ACL de funções, nos schemas `app_private` e `public`. Não cobre corpos de funções, dados, privilégios efetivos de roles, grants de colunas nem o serviço Storage real.
- Os corpos das seis funções divergentes do repositório (`list_church_members_admin`, `manage_church_admin`, `is_event_type_used`, `is_standard_activity_used`, `delete_event_type`, `delete_standard_activity`) não foram comparados nesta rodada. Seguem com #86 e #91, conforme a decisão 4 do plano.
- O plano (passo 4.2) previa `ROLLBACK` ao fim do ensaio. Esse texto estava errado: o banco precisa permanecer para a comparação. Nada foi revertido; o banco foi mantido íntegro.
- O banco e o contêiner `escala-ensaio-058` continuam no ar, aguardando a autorização do passo 4.4 (remoção).
