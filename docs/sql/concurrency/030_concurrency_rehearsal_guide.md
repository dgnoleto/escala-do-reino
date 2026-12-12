# Concorrência, Rollback e Checklist HTTP/PostgREST — Migration 030 (Issue #150)

Este roteiro define a montagem da **base descartável a partir do baseline canônico**, as provas concorrentes em **duas sessões independentes**, a **pré-condição de quiescência e os ensaios de rollback** e a matriz de **testes HTTP/PostgREST** exigida antes do merge do PR #154.

> **STATUS DE EXECUÇÃO (transparência obrigatória):**
> - **NÃO EXECUTADO FISICAMENTE AINDA (PENDENTE):** provas de duas sessões com `COMMIT` (`030_concurrency_session_a/b.sql`), provas concorrentes do rollback com escritor ativo (`P0001`, `55P03` e observação de `40P01`) e testes HTTP/PostgREST contra `yshmtmjqwwsjrclhaqaf`. Nenhum desses comportamentos é declarado como demonstrado neste documento até a execução autorizada na base descartável e no ambiente de teste.
> - **Nenhuma migração foi aplicada** no banco de teste (`yshmtmjqwwsjrclhaqaf`) ou no piloto (`jvpctgqudvjealzileib`).

---

## 1. Montagem da base descartável (baseline canônico — NUNCA usar banco de teste)

As provas físicas com `COMMIT` devem rodar exclusivamente em uma **base descartável local** (`escala_rehearsal_030`) montada a partir do dump somente-schema do baseline canônico no contêiner de laboratório (ex.: `supabase_db_escala-convites-http-lab`), **nunca** contra o banco de teste (`yshmtmjqwwsjrclhaqaf`) nem contra o piloto (`jvpctgqudvjealzileib`):

1. Obter autorização expressa do responsável para criar e descartar `escala_rehearsal_030`.
2. Produzir dump somente-schema (`pg_dump --schema-only`) do baseline canônico (sem dados, sem senhas/tokens).
3. Criar `escala_rehearsal_030`, restaurar o schema canônico, confirmar 0 registros em `app_private.churches` e instalar `030_church_liturgy_leaders.sql` + rodar `030_verify_church_liturgy_leaders.sql`.
4. Provisionar base limpa separada para cada cenário destrutivo/concorrente abaixo; descartar `escala_rehearsal_030` ao final sem `FORCE`.

---

## 2. Concorrência em duas sessões independentes (`assign_event_liturgy_leader` — `WAIT_OBSERVED` → `P0020`)

Arquivos executáveis (argumentos nomeados + identificação específica de `escala_conc_030_session_b` + inspeção de `pg_locks`):
- [`030_concurrency_session_a.sql`](030_concurrency_session_a.sql)
- [`030_concurrency_session_b.sql`](030_concurrency_session_b.sql)

Procedimento (pendente de execução autorizada em `escala_rehearsal_030`):
1. Iniciar `030_concurrency_session_a.sql` (`psql -X -v ON_ERROR_STOP=1 ...`). Aguarde `SESSION_A_READY_HOLDING_LOCK`.
2. Iniciar `030_concurrency_session_b.sql` em segunda sessão independente.
3. Registrar na saída, **nesta ordem**:
   - Na Sessão A: `WAIT_OBSERVED session_b_pid=... session_b_app=escala_conc_030_session_b blocked_by_pid=... lock_type=... lock_mode=... lock_target=...` (comprovando qual lock físico bloqueou exatamente a Sessão B) e `PASS_SESSION_A preserved_leader=... preserved_version=2`.
   - Na Sessão B: `PASS_SESSION_B_P0020 sqlstate=P0020 final_leader=... version=2` (preservando integralmente o resultado da Sessão A).

---

## 3. Pré-condição de quiescência e ensaios do rollback (`030_rollback_church_liturgy_leaders.sql`)

### 3.1 Pré-condição operacional de quiescência

O rollback alinha os locks à ordem dos escritores canônicos (`church_liturgy_leaders` → `events` → `event_planning_receipts` → `audit_entries` → `command_receipts`), mas como escritores externos à 030 (ex.: membros, convites, equipes, programação) podem gravar em `audit_entries`/`command_receipts` por outros caminhos, a **quiescência comprovada** é pré-condição operacional antes do rollback em ambiente compartilhado:

```sql
select pid, application_name, state, wait_event_type, wait_event, query_start
from pg_stat_activity
where datname = current_database()
  and pid <> pg_backend_pid()
  and state in ('active', 'idle in transaction', 'idle in transaction (aborted)');
-- Esperado: 0 linhas antes de iniciar o rollback.
```

### 3.2 Cenários de ensaio do rollback (a provar na base descartável com dados reais)

1. **Cenário R1 — Reversão vazia:** tabela `app_private.church_liturgy_leaders` vazia e nenhum recibo/auditoria de `add_church_liturgy_leader` / `remove_church_liturgy_leader`. Executar `030_rollback_church_liturgy_leaders.sql`. Critério: `COMMIT` limpo; `create_church_event_edition` (023b via 025), `create_church_event` (016 verbatim) e `assign_event_liturgy_leader` (016) restauradas com ACLs canônicas.
2. **Cenário R2 — Reversão com dados dependentes (bloqueio imediato):** 1 execução commitada de `add_church_liturgy_leader`. Executar `030_rollback_church_liturgy_leaders.sql`. Critério: falha `P0001` (`ROLLBACK 030 BLOQUEADO`), zero perda de dados.
3. **Cenário R3a — Escritor concorrente commita antes de 5s (espera seguida de `P0001`):**
   - Sessão A (`application_name = 'escala_rb_030_writer'`): `BEGIN; SELECT * FROM public.add_church_liturgy_leader(...);` (segura por ~2s enquanto Sessão B entra).
   - Sessão B: executa `030_rollback_church_liturgy_leaders.sql`.
   - Sessão A observa Sessão B esperando em `pg_blocking_pids` (`lock_type=relation`, `mode=AccessExclusiveLock` em `app_private.church_liturgy_leaders`), então executa `COMMIT`.
   - **Registrar evidência bruta:** se Sessão B retorna `P0001` após esperar, se ocorre `40P01` (deadlock — deve ser `NÃO`) e contagem de dados preservados.
4. **Cenário R3b — Escritor concorrente segura por > 5s (timeout `55P03`):**
   - Sessão A mantém transação aberta por > 6s; Sessão B executa `030_rollback_church_liturgy_leaders.sql` (`lock_timeout = '5s'`).
   - **Registrar evidência bruta:** se Sessão B falha com `55P03` (`lock_not_available`), se ocorre `40P01` (deadlock — deve ser `NÃO`) e confirmação de integridade após `COMMIT` de A.

---

## 4. Checklist de testes HTTP / PostgREST (executar somente após aplicação autorizada no banco de teste)

Registrar **Status HTTP** e **código/SQLSTATE do corpo da resposta** em colunas separadas e cruzar com o catálogo (`030_verify_church_liturgy_leaders.sql`):

| # | Cenário HTTP/PostgREST | RPCs | Status HTTP esperado | Código / SQLSTATE esperado no corpo | Resultado (Pendente) |
|---|---|---|---|---|---|
| H1 | Admin: listagem, inclusão, remoção, criação (2 RPCs) e designação | Todas as 6 RPCs | `200` | `00000` (sem erro) | Pendente |
| H2 | Líder da lista (não admin): listagem OK; inclusão/remoção recusadas; criação (2 RPCs) indicando outro líder da lista OK; designação posterior recusada | Todas as 6 RPCs | `200` (leitura/criação) / `403` ou `400` (recusas) | `00000` / `42501` | Pendente |
| H3 | Líder de equipe fora da lista: criação (2 RPCs), inclusão, remoção e designação recusadas | 5 RPCs de escrita | `403` / `400` | `42501` | Pendente |
| H4 | Membro comum: criação (2 RPCs), inclusão, remoção e designação recusadas | 5 RPCs de escrita | `403` / `400` | `42501` | Pendente |
| H5 | Conta de outra igreja: todas as 6 RPCs recusadas uniformemente (sem vazar `P0020`) | Todas as 6 RPCs | `403` / `400` | `42501` | Pendente |
| H6 | Replay autorizado (sem efeito duplicado) e replay pós-revogação/remoção da lista | Criação (2 RPCs), lista e designação | `200` / `403` ou `400` | `00000` / `42501` | Pendente |
| H7 | Inspeção de catálogo pós-instalação (`030_verify_church_liturgy_leaders.sql`) | Catálogo | — | `00000` | Pendente |
