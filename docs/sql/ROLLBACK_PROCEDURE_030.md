# Procedimento de Janela de Manutenção — Rollback 030 (Issue #150)

Escopo aprovado pela product owner (opção 2): janela de manutenção com congelamento de DDL como pré-condição operacional, sem barreira de ACL, sem verificador automático e sem suspensão exaustiva.

## 1. Pré-condições obrigatórias

1. **Modo de manutenção ativo no front-end antes de qualquer ação:**
   - A aplicação web deve exibir aviso de manutenção e bloquear novas ações de escrita pela interface de usuário antes do início da janela no banco.
   - *(Esta pré-condição é operacional e depende da implementação tratada na issue de manutenção do front-end; não está implementada no código desta etapa.)*
2. **DDL congelado durante toda a janela:**
   - É responsabilidade operacional de quem executa garantir que nenhuma alteração estrutural (`CREATE`, `ALTER`, `DROP`, `GRANT`, `REVOKE`) ocorra durante a janela.
   - **Como garantir no Supabase hospedado:** suspender qualquer deploy de banco, execução do Supabase CLI (`supabase db push`), edição via SQL Editor/Studio e pipelines de migração até o encerramento formal da janela.
3. **Verificação de `search_path` antes de instalar o 026:**
   - Conferir `show search_path` na mesma conexão que executará o `026`, após qualquer troca de papel (`SET ROLE`).
   - Atribuir a falha de preflight a `search_path` somente depois de identificar a constraint divergente e a diferença de representação (`REFERENCES users(id)` vs `REFERENCES auth.users(id)`), registrada no diagnóstico (`docs/sql/concurrency/2026-12-13-diagnostico-preflight-026.txt`). Não altere o `026` nem o baseline.

## 2. Conferência antes da execução

1. **Pré-verificação (`verify`) antes do rollback:**
   - Executar `docs/sql/030_verify_church_liturgy_leaders.sql` na base onde o `026` e a migração `030` já estão instalados.
   - **Esperado:** `exit 0` e a mensagem `APROVADO` do `verify` (`VERIFY 030 (#150) APROVADO`).
   - **Bloqueio:** se o `verify` não passar, o rollback **não** deve ser executado.
2. **Consultas simples de existência (sem comparação de ACL automatizada):**

```sql
select
  to_regclass('app_private.church_liturgy_leaders') as tbl_liturgy_leaders,
  to_regprocedure('public.list_church_liturgy_leaders(uuid)') as fn_list,
  to_regprocedure('public.add_church_liturgy_leader(uuid, uuid, uuid)') as fn_add,
  to_regprocedure('public.remove_church_liturgy_leader(uuid, uuid, uuid)') as fn_remove,
  to_regprocedure('public.create_church_event_edition(uuid, uuid, text, text, timestamptz, timestamptz, uuid, text)') as fn_create_edition,
  to_regprocedure('public.create_church_event(uuid, uuid, text, text, timestamptz, timestamptz, uuid)') as fn_create_event,
  to_regprocedure('public.assign_event_liturgy_leader(uuid, uuid, uuid, uuid, integer)') as fn_assign;
```

Esperado antes do rollback: todas as colunas retornam identificador não nulo.

## 3. Passos do rollback

1. Confirmar pré-condições da Seção 1 (manutenção ativa no front-end e DDL congelado).
2. Executar a conferência prévia da Seção 2.
3. Executar o script transacional de reversão:
   - Arquivo: `docs/sql/030_rollback_church_liturgy_leaders.sql`
   - O script roda em transação única sob `READ COMMITTED`, trava as tabelas envolvidas, verifica ausência de dados dependentes em `app_private.church_liturgy_leaders`, `command_receipts` e `audit_entries` (abortando com `P0001` se houver dados), restaura `create_church_event_edition`, `create_church_event` e `assign_event_liturgy_leader` e remove os objetos da 030.
4. Executar a conferência pós-rollback da Seção 4 (incluindo `has_function_privilege('authenticated', ..., 'EXECUTE') = true`).
5. **Verificação funcional antes de reabrir o front-end (executada exclusivamente por operador/PO):** o operador executa chamada funcional com papel real de `authenticated` em ambiente de teste autorizado pela product owner, ou no piloto pela própria product owner. O agente **não** executa este passo.
6. Encerrar a janela de manutenção no front-end e liberar o congelamento de DDL somente após todas as conferências e a verificação funcional passarem.

## 4. Conferência depois da execução

```sql
select
  to_regclass('app_private.church_liturgy_leaders') as tbl_liturgy_leaders_must_be_null,
  to_regprocedure('public.list_church_liturgy_leaders(uuid)') as fn_list_must_be_null,
  to_regprocedure('public.add_church_liturgy_leader(uuid, uuid, uuid)') as fn_add_must_be_null,
  to_regprocedure('public.remove_church_liturgy_leader(uuid, uuid, uuid)') as fn_remove_must_be_null,
  to_regprocedure('public.create_church_event_edition(uuid, uuid, text, text, timestamptz, timestamptz, uuid, text)') as fn_create_edition_restored,
  to_regprocedure('public.create_church_event(uuid, uuid, text, text, timestamptz, timestamptz, uuid)') as fn_create_event_restored,
  to_regprocedure('public.assign_event_liturgy_leader(uuid, uuid, uuid, uuid, integer)') as fn_assign_restored,
  has_function_privilege('authenticated', 'public.create_church_event_edition(uuid, uuid, text, text, timestamptz, timestamptz, uuid, text)', 'EXECUTE') as priv_create_edition_auth,
  has_function_privilege('authenticated', 'public.create_church_event(uuid, uuid, text, text, timestamptz, timestamptz, uuid)', 'EXECUTE') as priv_create_event_auth,
  has_function_privilege('authenticated', 'public.assign_event_liturgy_leader(uuid, uuid, uuid, uuid, integer)', 'EXECUTE') as priv_assign_auth;
```

Esperado após o rollback: os quatro primeiros campos são `NULL`, os três seguintes são não nulos e as três verificações de permissão (`priv_*_auth`) são `true`.

## 5. Critério de parada e de retorno

- **Parada:** se houver dados dependentes (`P0001`), falha de lock (`55P03`) ou qualquer erro SQL no passo 3, a transação sofre `ROLLBACK` automático. **Não** reabrir o front-end nem prosseguir; escalar para conciliação explícita dos dados.
- **Retorno:** se a conferência pós-rollback da Seção 4 ou a verificação funcional do passo 5 falhar (objeto esperado ausente, permissão `authenticated` ausente ou objeto da 030 remanescente), manter o front-end em manutenção, preservar os logs de execução e restaurar/reaplicar `docs/sql/030_church_liturgy_leaders.sql` somente após análise do responsável.

## 6. Risco residual aceito

Clientes que acessam a API diretamente fora da aplicação web (por exemplo, chamadas com `service_role`, scripts externos ou integrações diretas) **não** são bloqueados pelo modo de manutenção do front-end durante a janela. Esse risco residual é conhecido e **aceito pela product owner**.
