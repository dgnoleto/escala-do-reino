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
   - Antes de instalar o `026`, verifique `show search_path`. Se o valor incluir `auth`, use o papel `postgres` ou uma sessão com `search_path` sem `auth`.
   - Se o preflight falhar com `Matriz de constraints ... diverge do baseline`, a causa provável é o `search_path`. Não altere o `026` nem o baseline. Registre a falha e pare.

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
4. Executar a conferência pós-rollback da Seção 4.
5. Encerrar a janela de manutenção no front-end e liberar o congelamento de DDL somente após todas as conferências passarem.

## 4. Conferência depois da execução

```sql
select
  to_regclass('app_private.church_liturgy_leaders') as tbl_liturgy_leaders_must_be_null,
  to_regprocedure('public.list_church_liturgy_leaders(uuid)') as fn_list_must_be_null,
  to_regprocedure('public.add_church_liturgy_leader(uuid, uuid, uuid)') as fn_add_must_be_null,
  to_regprocedure('public.remove_church_liturgy_leader(uuid, uuid, uuid)') as fn_remove_must_be_null,
  to_regprocedure('public.create_church_event_edition(uuid, uuid, text, text, timestamptz, timestamptz, uuid, text)') as fn_create_edition_restored,
  to_regprocedure('public.create_church_event(uuid, uuid, text, text, timestamptz, timestamptz, uuid)') as fn_create_event_restored,
  to_regprocedure('public.assign_event_liturgy_leader(uuid, uuid, uuid, uuid, integer)') as fn_assign_restored;
```

Esperado após o rollback: os quatro primeiros campos são `NULL` e os três últimos são não nulos.

## 5. Critério de parada e de retorno

- **Parada:** se houver dados dependentes (`P0001`), falha de lock (`55P03`) ou qualquer erro SQL no passo 3, a transação sofre `ROLLBACK` automático. **Não** reabrir o front-end nem prosseguir; escalar para conciliação explícita dos dados.
- **Retorno:** se a conferência pós-rollback da Seção 4 falhar (objeto esperado ausente ou objeto da 030 remanescente), manter o front-end em manutenção, preservar os logs de execução e restaurar/reaplicar `docs/sql/030_church_liturgy_leaders.sql` somente após análise do responsável.

## 6. Risco residual aceito

Clientes que acessam a API diretamente fora da aplicação web (por exemplo, chamadas com `service_role`, scripts externos ou integrações diretas) **não** são bloqueados pelo modo de manutenção do front-end durante a janela. Esse risco residual é conhecido e **aceito pela product owner**.
