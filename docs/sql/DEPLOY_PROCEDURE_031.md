# Procedimento de Deploy — Migração 031 (Issue #147 / #164)

Escopo funcional da migração `docs/sql/031_update_church_member_admin.sql` (SHA-256: `f2ed8d9d5906b0976e19587a79aaa5ac0c36c76201e2846158407e53d8786cab`): edição exclusiva do **nome** de membro por administrador ativo da igreja (`public.update_church_member_admin(uuid, uuid, uuid, text, text)`, 5 argumentos — mudança de assinatura registrada com retirada da edição de e-mail e de qualquer alteração em convites, conforme Issue #164). Não cria coluna adicional em `app_private.members` e não altera `public.list_church_members_admin`.

Escopo operacional aprovado pela product owner: deploy em janelas controladas, com transação única (`BEGIN`/`COMMIT`) e correção para frente após `COMMIT` como caminho de volta (sem restauração de banco). O dump manual via `pg_dump` (formato custom) é executado apenas como seguro extra, sem afirmar garantia de retorno ao estado anterior. Plano Free do Supabase: sem backup gerenciado nem recuperação pontual (PITR).

## 1. Janelas e regras fixas

- **Nova data da Janela A (equalização do banco, sem front):** `[DATA A DEFINIR PELO PO]`
- **Nova data da Janela B (deploy do front-end, banco já na versão nova):** `[DATA A DEFINIR PELO PO]`
- **Data do registro desta alteração:** 26/12/2026 (data em que o procedimento foi revisado; não é data de execução da janela).
- **Janela A (equalização do banco, sem front):** `[DATA A DEFINIR PELO PO]` *(referência histórica da janela anterior não executada: sábado 26/12/2026, com `030` às 10:30 e limite de conclusão da `031` às 11:00 — não constituem data nem horários vigentes)*:
  - A `030` é executada primeiro, no horário definido em `[DATA A DEFINIR PELO PO]`.
  - A `031` só começa após o `verify` da `030` aprovado e após o dump manual da `031`, respeitando o limite de encerramento definido em `[DATA A DEFINIR PELO PO]`.
  - Se a `031` não puder ser concluída dentro do limite definido em `[DATA A DEFINIR PELO PO]`, ela **não** é aplicada naquele dia e fica reagendada (`[reagendamento da 031 a registrar pelo operador]`).
- **Janela B (deploy do front-end, banco já na versão nova):** `[DATA A DEFINIR PELO PO]` *(referência histórica da janela anterior não executada: segunda-feira 28/12/2026 às 19:00 — não vigente)*, deploy normal do front-end.
- **Regras fixas (ordem preservada: `030` → `031` → front):**
  - A `030` e a `031` **nunca** entram na mesma janela. Se uma das duas falhar, a outra não entra.
  - A Janela A da `030` acontece primeiro; a Janela A da `031` só começa depois que a da `030` estiver aprovada (com `verify` da `030` aprovado) e após o dump manual da `031`, respeitando o limite definido em `[DATA A DEFINIR PELO PO]`.
  - As duas Janelas A ocorrem antes da Janela B.
  - Cada Janela A tem seu próprio dump manual (`pg_dump` em formato custom) executado antes de qualquer escrita, com SHA-256 registrado fora do repositório, apenas como seguro extra (sem garantia de retorno ao estado anterior).
  - A Janela B só começa com as duas Janelas A aprovadas.
  - O caminho de volta segue estritamente a Seção 4 (desfazimento automático antes do `COMMIT` e correção para frente após `COMMIT`, sem restauração de banco).

## 2. Pré-condições

1. **Autorização expressa do responsável:** a product owner registra autorização expressa e específica para a janela da `031` antes do início da execução. Sem autorização expressa, a janela **não** começa.
2. **Confirmação de ausência de sessões ativas:** a product owner confirma, imediatamente antes de iniciar, que nenhum usuário além do operador e das personas de teste está com sessão ativa na base piloto. Se não puder confirmar, a janela **não** começa.
3. **Checagem de atividade recente no banco:** verificação executada por ação autorizada pelo operador imediatamente antes de iniciar a Janela A. Se houver atividade recente, **adiar** a janela.
4. **Dump manual antes de cada Janela A (seguro extra):** executar `pg_dump` em formato custom (`-Fc`), pelo operador com autorização explícita por ação (nunca pelo Antigravity), como seguro extra. Registrar apenas o SHA-256 do dump e guardá-lo fora do repositório; nunca copiar, comprimir ou citar o conteúdo do dump. Este procedimento não afirma que o dump garante o estado anterior.
5. **DDL congelado durante a janela:** garantir operacionalmente que nenhuma outra alteração estrutural (`CREATE`, `ALTER`, `DROP`, `GRANT`, `REVOKE`, `supabase db push` ou SQL Editor) ocorra durante a janela.
6. **`search_path` e papel (`current_user`) verificados na mesma conexão direta e dedicada via runner (`docs/sql/run_031.sql`):** o comando só pode ser executado com a **conexão direta ao banco** (host `db.<ref>.supabase.co`, porta `5432`); pooler, em qualquer modo (sessão ou transação, nem porta `6543`), é **proibido** para este procedimento, porque checagem e aplicação precisam estar na mesma sessão PostgreSQL. A conferência de `search_path` e `current_user` ocorre dentro do próprio arquivo de execução (`docs/sql/run_031.sql`) na mesma conexão dedicada que aplica a migração, sem `SET ROLE` nem `SET search_path` fora do runner. Atribuir eventual falha de preflight a `search_path` somente depois de identificar a constraint divergente e a diferença de representação (`REFERENCES users(id)` vs `REFERENCES auth.users(id)`), conforme evidência de laboratório local em base descartável (não é leitura do piloto). Não alterar o `026` nem o baseline.
7. **Preflight 031 obrigatório (`docs/sql/031_preflight_update_church_member_admin.sql`):** antes de iniciar a janela, executar o preflight somente leitura e confirmar obrigatoriamente os três indicadores esperados (`has_monotonic_trigger_fn = true`, `has_active_monotonic_trigger = true` e `has_list_members_admin_rpc = true`) e `legacy_6arg_receipts_count = 0` (`OK`, confirmando a condição de instalação inicial sem recibos pré-existentes da assinatura antiga de 6 argumentos em `app_private.command_receipts`). Sem esses quatro resultados, a janela **não** começa; se qualquer indicador divergir ou `legacy_6arg_receipts_count > 0`, parar sem alterar nada e avaliar previamente antes de prosseguir.
8. **Conferência de baseline somente leitura (`docs/sql/031_baseline_readonly_check.sql`):** antes de executar `docs/sql/run_031.sql`, executar o script de baseline somente leitura e exigir saída `OK` em todos os checks (`exit 0` com `BASELINE 031 APROVADO`), confirmando todas as condições de catálogo antes de qualquer escrita: definições das 18 constraints (6 de `app_private.members` e 12 de `app_private.church_access`), ligação exata do trigger `members_touch_updated_at`, ausência de sobrecargas da função, ACLs esperadas (incluindo ausência de privilégios efetivos — inclusive `MAINTAIN` — para `PUBLIC`, `anon`, `authenticated` e `service_role` em todas as relações de `app_private`, e ausência de `PUBLIC` ou `proacl` nulo no universo `SECURITY DEFINER` de `public` e `app_private`) e comparação por hash normalizado das duas funções preservadas (`app_private.touch_member_updated_at()` e `public.list_church_members_admin(uuid,text,integer,integer)`). Qualquer divergência interrompe a janela imediatamente.
9. **Conferência manual de schemas expostos na API (fora do verify).** O verify não confere mais a configuração do PostgREST, porque ela não fica no banco. Antes do runner, o responsável deve abrir no painel do Supabase do projeto PILOTO (`jvpctgqudvjealzileib`) a lista **Exposed schemas** da API e registrar o resultado abaixo. A janela não avança se a lista divergir de `public` e `graphql_public`, ou se `app_private` aparecer como exposto.
   - Data da leitura: `[preencher]`
   - Responsável pela leitura: `[preencher]`
   - Lista exibida no painel: `[preencher]`
   - Resultado: `[ ] conforme (public, graphql_public; app_private fora)` / `[ ] divergente (não avançar)`

### Nota sobre hashes canônicos de baseline e checagem de schemas expostos (PostgREST)

- **Origem dos hashes das funções preservadas:** os hashes MD5 normalizados usados em `docs/sql/031_baseline_readonly_check.sql` (`ce35bcc53e5842fff32bf07f2d7215c8` para `app_private.touch_member_updated_at()`, origem `docs/sql/013_member_lifecycle.sql` linha 70; e `170b64dec27d70d63d9431513cee1e17` para `public.list_church_members_admin(uuid,text,integer,integer)`, origem `docs/sql/018_manage_church_admin.sql` linha 38) foram obtidos exclusivamente em laboratório PostgreSQL 17.12 sobre a cadeia canônica pré-031 com dados fictícios (normalização: remoção de CR, colapso de sequências de espaços em branco para um único espaço e `btrim`). A conferência contra o PILOTO exige execução somente leitura com autorização específica do responsável, ainda não concedida.
- **Checagem de schemas expostos no PostgREST:** não é mais conferida pelo `verify`, porque a configuração do serviço fica no painel do Supabase e não no catálogo PostgreSQL. Ela é feita manualmente antes do runner, conforme o item 9 das pré-condições, e o responsável deve registrar a lista exibida no painel.

### Nota sobre o manifesto de catálogo (`docs/sql/preflight/manifest-catalogo.json`) vs `verify 031`

Os totais do manifesto de catálogo (`docs/sql/preflight/manifest-catalogo.json`) e as contagens do `verify 031` representam agregados diferentes e não devem ser comparados diretamente como se fossem a mesma métrica:

- No manifesto: `constraints = 26` é agregado por tabela (26 tabelas auditadas em `app_private`) e `function_acl = 2` é agregado por esquema (`app_private` e `public`).
- No `verify 031`: conferem-se 18 constraints individuais (6 em `app_private.members` + 12 em `app_private.church_access`), uma assinatura por nome em `public` (`update_church_member_admin` com 5 argumentos e `list_church_members_admin`) e o inventário dinâmico do universo `SECURITY DEFINER` em `public` e `app_private`.
- Se for preciso afirmar paridade entre ambientes ou contra o manifesto, usar comparação de hash da mesma consulta sobre o mesmo escopo.

## 3. Sequência

### Janela A — Equalização do banco (sem deploy de front)

- **Pré-condições da Janela A:**
  - **Nova data e horários da Janela A:** `[DATA A DEFINIR PELO PO]` *(referência histórica da janela anterior não executada: sábado 26/12/2026, `030` às 10:30 e limite da `031` às 11:00 — não vigentes)*. A `031` só começa após o `verify` da `030` aprovado e após o dump manual da `031`, respeitando o limite definido em `[DATA A DEFINIR PELO PO]`. Se não puder concluir nesse limite, a `031` não é aplicada nesse dia e registra-se o reagendamento (`[reagendamento da 031 a registrar pelo operador]`).
  - Autorização expressa do responsável registrada antes do início da execução.
  - Product owner confirma, imediatamente antes de iniciar, que nenhum usuário além do operador e das personas de teste está com sessão ativa na base piloto (se não confirmar, a janela não começa).
  - Checagem de atividade recente no banco executada pelo operador (com autorização explícita por ação) imediatamente antes de iniciar; se houver atividade, adiar.
  - DDL congelado durante toda a janela.
  - Dump manual (`pg_dump` em formato custom) executado pelo operador com autorização explícita por ação antes de qualquer escrita, com SHA-256 registrado e arquivo guardado fora do repositório, apenas como seguro extra.
  - Preflight 031 (`docs/sql/031_preflight_update_church_member_admin.sql`) aprovado com `has_monotonic_trigger_fn = true`, `has_active_monotonic_trigger = true`, `has_list_members_admin_rpc = true` e `legacy_6arg_receipts_count = 0`.
  - Conferência de baseline somente leitura (`docs/sql/031_baseline_readonly_check.sql`) aprovada antes do `run_031.sql` (incluindo 18 constraints, trigger, sobrecargas, ACLs, ausência de `MAINTAIN`/`PUBLIC` em `app_private`, universo `SECURITY DEFINER` e hashes das duas funções preservadas).
  - Janela B agendada (`[DATA A DEFINIR PELO PO]`; referência histórica não vigente: `28/12/2026 às 19:00`).
  - Execução dedicada pelo runner `docs/sql/run_031.sql` a partir da raiz do checkout revisado, exclusivamente pela **conexão direta ao banco** (`db.<ref>.supabase.co`, porta `5432`; pooler em qualquer modo e porta `6543` proibidos, porque checagem e aplicação precisam estar na mesma sessão PostgreSQL; sem `SET ROLE` nem `SET search_path` fora do runner, conforme a pré-condição 6 da Seção 2).
- **Sequência da Janela A:**
  1. Confirmar pré-condições (autorização expressa do responsável, `verify` da `030` aprovado, horário compatível com o limite definido em `[DATA A DEFINIR PELO PO]`, confirmação da product owner sobre ausência de outras sessões ativas na base piloto, checagem de atividade recente sem atividade, DDL congelado e dump manual da `031` concluído com SHA-256 registrado fora do repositório).
  2. **Preflight 031 (somente leitura, antes de qualquer escrita):** executar `docs/sql/031_preflight_update_church_member_admin.sql` e exigir os três indicadores esperados (`has_monotonic_trigger_fn = true`, `has_active_monotonic_trigger = true`, `has_list_members_admin_rpc = true`) e `legacy_6arg_receipts_count = 0` (`OK`). Sem esse resultado integral, a janela **não** começa.
     ```bash
     psql "<conexão>" -v ON_ERROR_STOP=1 -f docs/sql/031_preflight_update_church_member_admin.sql
     ```
  3. **Conferência de baseline somente leitura (antes do `run_031.sql`):** executar `docs/sql/031_baseline_readonly_check.sql` para confirmar todas as checagens de catálogo antes de qualquer escrita: definições das 18 constraints (6 de `app_private.members` e 12 de `app_private.church_access`), ligação exata do trigger `members_touch_updated_at`, ausência de sobrecargas da função, ACLs esperadas (incluindo ausência de `MAINTAIN` e de privilégios para `PUBLIC`, `anon`, `authenticated` e `service_role` em todas as relações de `app_private`, além de ausência de `PUBLIC` ou `proacl` nulo no universo `SECURITY DEFINER`) e hashes normalizados das duas funções preservadas (`app_private.touch_member_updated_at()` e `public.list_church_members_admin(uuid,text,integer,integer)`). Qualquer divergência dispara `RAISE EXCEPTION` e **interrompe a janela** antes de qualquer escrita:
     ```bash
     psql "<conexão>" -v ON_ERROR_STOP=1 -f docs/sql/031_baseline_readonly_check.sql
     ```
  4. **Conferência da 026 e aplicação exclusiva da 031** *(evidência: `026 confirmado aplicado no piloto em 2026-12-13 por consulta de leitura`)*:
     - a) Conferir no alvo que a `026` está presente com resolução positiva das duas assinaturas usando `to_regprocedure`:
       ```sql
       select
         to_regprocedure('public.update_event_item(uuid,uuid,uuid,uuid,text,integer,integer,uuid,uuid,timestamptz)') as update_event_item,
         to_regprocedure('public.remove_event_item(uuid,uuid,uuid,uuid,timestamptz)') as remove_event_item;
       ```
       - Esperado: as duas colunas não nulas. Se qualquer uma for nula, parar sem alterar nada. Se a consulta falhar, parar sem alterar nada (a `026` deve ser tratada em janela separada, fora do escopo deste procedimento).
     - b) **Execução única (checagem + aplicação) pelo `psql` na máquina do operador via runner `docs/sql/run_031.sql`:** executar a partir da **raiz do checkout revisado**, usando uma única invocação do `psql` exclusivamente com a **conexão direta ao banco** (`db.<ref>.supabase.co`, porta `5432`) que se encerra ao fim do comando, sem `SET ROLE` nem `SET search_path` fora do runner. Pooler, em qualquer modo (sessão ou transação, nem porta `6543`), é **proibido** para este procedimento, porque checagem e aplicação precisam estar na mesma sessão PostgreSQL. Usar `<conexão>` sem credenciais no texto; o editor SQL do Supabase fica **proibido** para aplicar a migração; não executar a `026` nem a `030`, e o sucesso da `031` **não** libera a `030` na mesma janela:
       ```bash
       psql "<conexão>" -v ON_ERROR_STOP=1 -f docs/sql/run_031.sql
       ```
       - Conteúdo esperado de `docs/sql/run_031.sql` (arquivo de procedimento, sem credenciais nem dados): `\set ON_ERROR_STOP on`, bloco `DO $$ ... $$` que valida `current_user = 'postgres'` e `search_path` (incluindo `public` e sem `auth`), abortando com `RAISE EXCEPTION` antes de qualquer alteração caso divergente, seguido de `\ir 031_update_church_member_admin.sql` (caminho relativo ao próprio runner).
       - A migração mantém seus próprios `BEGIN` e `COMMIT` (sem `--single-transaction`): uma falha antes do `COMMIT` interrompe o arquivo e o encerramento da conexão descarta a transação não confirmada; nenhum SQL é executado depois do `COMMIT` na mesma invocação.
     - c) **Conferir o código de saída do `psql` antes de rodar o `verify`:** no PowerShell (Windows), executar `echo $LASTEXITCODE` imediatamente após o `psql` e confirmar `0`; no Bash/sh (Linux/macOS), executar `echo $?` e confirmar `0`. Se o código de saída for diferente de `0` (erro), **não** rodar o `verify`, **não** rodar nenhum outro SQL e seguir a Seção 4.
  5. Somente após confirmar código de saída `0` do `psql`, rodar o `verify` com `-v ON_ERROR_STOP=1` e exigir `exit 0` com `APROVADO` (`VERIFY 031 (#147) APROVADO`), sem conferir schemas expostos, que já foram conferidos no painel conforme o item 9 das pré-condições. Se falhar, **parar** e seguir a Seção 4:
     ```bash
     psql "<conexão>" -v ON_ERROR_STOP=1 -f docs/sql/031_verify_update_church_member_admin.sql
     ```
  6. Registrar a checagem de catálogo pós-migração dentro do limite definido em `[DATA A DEFINIR PELO PO]`. **Não** fazer deploy de front-end nesta janela.
- **Critério de encerramento da Janela A:** `verify` aprovado (`APROVADO`) dentro do limite definido em `[DATA A DEFINIR PELO PO]`. Se não aprovado, seguir a Seção 4.
- **Estado autorizado entre as janelas:** banco na versão nova e front antigo no ar, com compatibilidade verificada por leitura estática do front (`list_church_members_admin` mantém assinatura e retorno, e as chamadas em `MembersPage.jsx` e `TeamsPage.jsx` seguem válidas), ficando a verificação funcional com o front antigo marcada como pendente. A `030` permanece instalada durante a Janela A da `031`, mantendo-se vigente a restrição de eventos definida em `docs/sql/DEPLOY_PROCEDURE_030.md`.

### Janela B — Deploy do front-end (banco já na versão nova)

- **Pré-condições da Janela B:**
  - As duas Janelas A aprovadas (`030` e `031`).
- **Sequência da Janela B:**
  1. Fazer o deploy normal do front-end novo correspondente.
  2. Executar a verificação funcional imediatamente depois, pela product owner com a própria conta (`authenticated`), em ambiente autorizado. O agente **não** executa esse passo.
  3. Decisão registrada pela product owner:
     - **Aprovada:** encerra o deploy e libera a aplicação.
     - **Reprovada:** reimplantar o último build de produção conhecido (commit `7101b9a`) e confirmar que funciona (conforme a Seção 4(c)). Não há restauração de banco nesta janela.
- **Critério de encerramento da Janela B:** verificação funcional aprovada pela product owner. Se reprovada, reimplantar o último build de produção conhecido (commit `7101b9a`) e confirmar (conforme a Seção 4(c), sem alteração nem volta de banco).

## 4. Caminho de volta

- **(a) Parada por pré-condição antes de qualquer alteração no banco** (por exemplo, falta de autorização expressa do responsável, falta de confirmação da product owner sobre sessões ativas, atividade recente no banco, horário incompatível com o limite definido em `[DATA A DEFINIR PELO PO]`, falha no preflight `031`, divergência na conferência de baseline `031_baseline_readonly_check.sql`, `026` ausente ou divergente, ou `search_path` incompatível): encerra a tentativa sem alteração no banco e **sem** restauração (e registra o reagendamento da `031` quando aplicável).
- **(b) Falha ou problema descoberto no banco após o início da execução nas Janelas A:**
  - **Antes do `COMMIT`:** a migração executa em transação única (`BEGIN`/`COMMIT`); se a falha ocorrer antes do `COMMIT`, a transação é desfeita automaticamente, sem nenhuma ação adicional de restauração.
  - **Perda de conexão ou resultado indefinido no `COMMIT` (inconclusivo):** o operador **não executa nenhum SQL** — nem de correção, nem de conferência — até obter **autorização explícita da product owner**. A leitura do estado, quando autorizada, é **somente leitura** e feita por ação autorizada. A decisão entre nova migração e reversão vem **depois** da identificação do estado, da revisão da mudança proposta e de autorização específica para executá-la.
  - **Depois do `COMMIT` confirmado:** a correção é para frente — nova migração revisada ou script de reversão, decidido caso a caso após revisão e autorização específica. **Não** há restauração de banco como caminho de volta.
  - O dump manual (`pg_dump`) realizado antes de cada janela, com SHA-256 registrado fora do repositório, permanece apenas como seguro extra; este procedimento não afirma que o dump garante o estado anterior.
  - Caso o front-end novo já esteja publicado e incompatível, reverter o front-end para o último build conhecido (`7101b9a`).
- **(c) Falha ou reprovação na Janela B (deploy do front-end):** reimplantar o último build de produção conhecido (commit `7101b9a`) e confirmar. **Não** há restauração de banco, porque a Janela B não altera o banco.

## 5. Risco residual

- Clientes que acessam a API ou o aplicativo durante a Janela A podem realizar escritas antes da conclusão.
- O dump manual serve apenas como seguro extra e não garante retorno ao estado anterior; após `COMMIT`, eventual correção exige nova migração revisada ou script de reversão decidido caso a caso.
- Risco conhecido e **aceito pela product owner**.
