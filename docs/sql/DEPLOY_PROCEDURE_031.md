# Procedimento de Deploy — Migração 031 (Issue #147 / #164)

> **Registro histórico encerrado.** As Janelas A (`030` e `031`) e a Janela B foram executadas em **27/12/2026**. Resultados: [Janela A](../historico/2026-12-27-janela-a-030-031-piloto.md) e [Janela B](../historico/2026-12-27-janela-b-deploy-front-piloto.md). Os horários e limites efetivos das janelas não constam desses registros.
>
> **Não usar este arquivo para aplicar migrações de novo.** Só a Seção 4(c), de retorno do front-end, continua utilizável, junto com a sequência (a) a (f) da Janela B que ela manda aplicar.
>
> **Não editar este arquivo.** Toda execução futura da Seção 4(c) se registra em `docs/historico/`, inclusive onde o texto abaixo manda registrar. O teste da issue #147 confere o SHA-256 do arquivo inteiro; mudá-lo exige nova aprovação do PO na issue #199.

Escopo funcional da migração `docs/sql/031_update_church_member_admin.sql` (SHA-256: `f2ed8d9d5906b0976e19587a79aaa5ac0c36c76201e2846158407e53d8786cab`): edição exclusiva do **nome** de membro por administrador ativo da igreja (`public.update_church_member_admin(uuid, uuid, uuid, text, text)`, 5 argumentos — mudança de assinatura registrada com retirada da edição de e-mail e de qualquer alteração em convites, conforme Issue #164). Não cria coluna adicional em `app_private.members` e não altera `public.list_church_members_admin`.

Escopo operacional aprovado pela product owner: deploy em janelas controladas, com transação única (`BEGIN`/`COMMIT`) e correção para frente após `COMMIT` como caminho de volta (sem restauração de banco). O dump manual via `pg_dump` (formato custom) é executado apenas como seguro extra, sem afirmar garantia de retorno ao estado anterior. Plano Free do Supabase: sem backup gerenciado nem recuperação pontual (PITR).

## 1. Janelas e regras fixas

- **Data da Janela A (equalização do banco, sem front):** 27/12/2026
- **Data da Janela B (deploy do front-end, banco já na versão nova):** 27/12/2026
- **Data do registro desta alteração:** 26/12/2026 (data em que o procedimento foi revisado; não é data de execução da janela).
- **Janela A (equalização do banco, sem front):** executada em **27/12/2026** *(previsão original, não executada: sábado 26/12/2026, com `030` às 10:30 e limite de conclusão da `031` às 11:00)*:
  - A `030` é executada primeiro, no horário definido para a janela.
  - A `031` só começa após o `verify` da `030` aprovado e após o dump manual da `031`, respeitando o limite de encerramento definido para a janela.
  - Se a `031` não puder ser concluída dentro do limite definido para a janela, ela **não** é aplicada naquele dia e fica reagendada *(não ocorreu: a `031` foi aplicada em 27/12/2026)*.
- **Janela B (deploy do front-end, banco já na versão nova):** executada em **27/12/2026** *(previsão original: segunda-feira 28/12/2026 às 19:00)*, deploy normal do front-end.
- **Regras fixas (ordem preservada: `030` → `031` → front):**
  - A `030` e a `031` **nunca** entram na mesma janela. Se uma das duas falhar, a outra não entra.
  - A Janela A da `030` acontece primeiro; a Janela A da `031` só começa depois que a da `030` estiver aprovada (com `verify` da `030` aprovado) e após o dump manual da `031`, respeitando o limite definido para a janela.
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
8. **Ensaio transacional da 031 no PILOTO (gate obrigatório; substitui o baseline de catálogo).** Antes de executar, revalidar a `026` no alvo (as duas assinaturas resolvendo por `to_regprocedure`) e capturar por leitura os hashes normalizados atuais de `app_private.touch_member_updated_at()` e `public.list_church_members_admin`, que servem de referência depois do `ROLLBACK`. O ensaio executa a migração dentro da transação, então essas duas conferências não podem ficar para depois dele. Em seguida, o responsável autoriza expressamente um ensaio único, executado numa transação que termina em `ROLLBACK`, aplicando a `031`, o `verify` e a comparação com o manifesto do TESTE (`docs/sql/031_manifesto_teste.sql` e `docs/sql/031_comparacao_manifesto.sql`). O ensaio só avança se retornar `ENSAIO_031_VERIFY_E_MANIFESTO_APROVADOS_ANTES_DO_ROLLBACK` e se a leitura posterior confirmar 0 overloads de `public.update_church_member_admin`, os hashes capturados antes inalterados e o trigger `members_touch_updated_at` ativo. O SQL executado deve ser o arquivo de ensaio revisado pelo Codex, e o SHA-256 do arquivo submetido é obrigatório no registro: o marcador sozinho não identifica a versão executada. Qualquer falha interrompe a janela.
   - Data do ensaio: 2026-12-27
   - Responsável: Danilo G. Noleto
   - SHA-256 do arquivo executado: `3829068615D0EFDE5214E86B3B251680FB8784B448334CD1AFE67125E99EA222`
   - `026` revalidada antes do ensaio: `[x] sim` / `[ ] não (não avançar)`
   - Hashes capturados antes do ensaio: `app_private.touch_member_updated_at()` `ce35bcc53e5842fff32bf07f2d7215c8`, `public.list_church_members_admin` `170b64dec27d70d63d9431513cee1e17`
   - Resultado: `[x] aprovado (marcador retornado e nada persistido)` / `[ ] reprovado (não avançar)`
   - Registro completo: `docs/sql/ensaio/registro_ensaio_031.md`, seção "Segunda execução — 2026-12-27"
   - Se o ensaio for executado pelo SQL Editor do Supabase, o editor detecta `CREATE TABLE` sem RLS (as tabelas temporárias do próprio ensaio) e oferece "Run and enable RLS". Essa opção acrescenta comandos ao final da consulta, depois do `ROLLBACK`, e falha com `relation "_manifesto_031" does not exist`, substituindo o resultado real por um erro alheio ao arquivo. Usar "Run without RLS", que não altera a consulta.
9. **Conferência manual de schemas expostos na API (fora do verify).** O verify não confere mais a configuração do PostgREST, porque ela não fica no banco. Antes do runner, o responsável deve abrir no painel do Supabase do projeto PILOTO (`jvpctgqudvjealzileib`) a lista **Exposed schemas** da API e registrar o resultado abaixo. A janela não avança se a lista divergir de `public` e `graphql_public`, ou se `app_private` aparecer como exposto.
   - Data da leitura: 2026-12-27
   - Responsável pela leitura: Danilo G. Noleto
   - Lista exibida no painel: 2 de 3 schemas expostos — `public` e `graphql_public` marcados, `app_private` não marcado. No mesmo painel: "Automatically expose new tables" desligado.
   - Resultado: `[x] conforme (public, graphql_public; app_private fora)` / `[ ] divergente (não avançar)`
   - Antes do runner, o registro desta leitura (data, responsável e lista) deve estar preenchido e conforme; se faltar ou divergir, parar.
10. **Codificação do cliente em UTF-8 (gate obrigatório imediatamente antes de executar):** os arquivos `.sql` do repositório estão em UTF-8. Quando a entrada e a saída padrão são terminais, o `psql` seleciona o `client_encoding` a partir da codificação associada ao locale do cliente, que no Windows pode não coincidir com a página de código do console (por exemplo `WIN1252`, que não é `LATIN1`). Se o `client_encoding` declarado não for UTF-8, os bytes UTF-8 enviados são interpretados sob essa codificação: quando a conversão para a codificação do servidor é possível, ela ocorre em silêncio e grava texto acentuado corrompido dentro das funções; quando não é, a execução falha com erro de conversão. Os dois desfechos são indesejados, e o segundo não é garantido. Antes de qualquer execução que escreva, definir `PGCLIENTENCODING=UTF8` na sessão de terminal e confirmar por leitura:

    ```bash
    psql "<conexão>" -c "show client_encoding;"
    ```

    - Exigir o retorno exato `UTF8`. Sem essa confirmação, a janela **não** começa.
    - `SHOW` informa a sessão consultada, não as seguintes. A confirmação só vale para a execução se for feita na **mesma sessão de terminal**, com a variável de ambiente já definida nela, e com os **mesmos parâmetros de conexão** usados pelo runner. Ao abrir outro terminal, redefinir e reconfirmar.
    - **Não usar a aparência dos acentos no console como indicador.** A aparência das mensagens de `NOTICE` depende da codificação de saída e da configuração do terminal. No terminal usado na janela de 27/12/2026, com `client_encoding = UTF8` os acentos apareciam errados enquanto os dados gravados estavam corretos, e com `WIN1252` apareciam corretos enquanto os dados estavam sendo corrompidos. O indicador é `show client_encoding;` e, depois da aplicação, a comparação pós-aplicação.

### Nota sobre hashes canônicos de baseline e checagem de schemas expostos (PostgREST)

- **Origem dos hashes das funções preservadas:** os hashes MD5 normalizados usados em `docs/sql/031_baseline_readonly_check.sql` (`ce35bcc53e5842fff32bf07f2d7215c8` para `app_private.touch_member_updated_at()`, origem `docs/sql/013_member_lifecycle.sql` linha 70; e `170b64dec27d70d63d9431513cee1e17` para `public.list_church_members_admin(uuid,text,integer,integer)`, origem `docs/sql/018_manage_church_admin.sql` linha 38) foram obtidos exclusivamente em laboratório PostgreSQL 17.12 sobre a cadeia canônica pré-031 com dados fictícios (normalização: remoção de CR, colapso de sequências de espaços em branco para um único espaço e `btrim`). O baseline de catálogo deixou de ser gate obrigatório; ver item 8 das pré-condições.
- **Checagem de schemas expostos no PostgREST:** não é mais conferida pelo `verify`, porque a configuração do serviço fica no painel do Supabase e não no catálogo PostgreSQL. Ela é feita manualmente antes do runner, conforme o item 9 das pré-condições, e o responsável deve registrar a lista exibida no painel.

### Nota sobre o manifesto de catálogo (`docs/sql/preflight/manifest-catalogo.json`) vs `verify 031`

Os totais do manifesto de catálogo (`docs/sql/preflight/manifest-catalogo.json`) e as contagens do `verify 031` representam agregados diferentes e não devem ser comparados diretamente como se fossem a mesma métrica:

- No manifesto: `constraints = 26` é agregado por tabela (26 tabelas auditadas em `app_private`) e `function_acl = 2` é agregado por esquema (`app_private` e `public`).
- No `verify 031`: conferem-se 18 constraints individuais (6 em `app_private.members` + 12 em `app_private.church_access`), uma assinatura por nome em `public` (`update_church_member_admin` com 5 argumentos e `list_church_members_admin`) e o inventário dinâmico do universo `SECURITY DEFINER` em `public` e `app_private`.
- Se for preciso afirmar paridade entre ambientes ou contra o manifesto, usar comparação de hash da mesma consulta sobre o mesmo escopo.

## 3. Sequência

### Janela A — Equalização do banco (sem deploy de front)

- **Pré-condições da Janela A:**
  - **Data da Janela A:** executada em 27/12/2026 *(previsão original, não executada: sábado 26/12/2026, `030` às 10:30 e limite da `031` às 11:00)*. A `031` só começa após o `verify` da `030` aprovado e após o dump manual da `031`, respeitando o limite definido para a janela. Se não puder concluir nesse limite, a `031` não é aplicada nesse dia e registra-se o reagendamento *(não ocorreu)*.
  - Autorização expressa do responsável registrada antes do início da execução.
  - Product owner confirma, imediatamente antes de iniciar, que nenhum usuário além do operador e das personas de teste está com sessão ativa na base piloto (se não confirmar, a janela não começa).
  - Checagem de atividade recente no banco executada pelo operador (com autorização explícita por ação) imediatamente antes de iniciar; se houver atividade, adiar.
  - DDL congelado durante toda a janela.
  - Dump manual (`pg_dump` em formato custom) executado pelo operador com autorização explícita por ação antes de qualquer escrita, com SHA-256 registrado e arquivo guardado fora do repositório, apenas como seguro extra.
  - Preflight 031 (`docs/sql/031_preflight_update_church_member_admin.sql`) aprovado com `has_monotonic_trigger_fn = true`, `has_active_monotonic_trigger = true`, `has_list_members_admin_rpc = true` e `legacy_6arg_receipts_count = 0`.
  - Ensaio transacional da 031 no PILOTO aprovado antes do `run_031.sql` (item 8 das pré-condições), com o `verify` editado e o SQL do ensaio revisado pelo Codex.
  - Janela B agendada *(executada em 27/12/2026; previsão original: 28/12/2026 às 19:00)*.
  - Execução dedicada pelo runner `docs/sql/run_031.sql` a partir da raiz do checkout revisado, exclusivamente pela **conexão direta ao banco** (`db.<ref>.supabase.co`, porta `5432`; pooler em qualquer modo e porta `6543` proibidos, porque checagem e aplicação precisam estar na mesma sessão PostgreSQL; sem `SET ROLE` nem `SET search_path` fora do runner, conforme a pré-condição 6 da Seção 2).
- **Sequência da Janela A:**
  1. Confirmar pré-condições (autorização expressa do responsável, `verify` da `030` aprovado, horário compatível com o limite definido para a janela, confirmação da product owner sobre ausência de outras sessões ativas na base piloto, checagem de atividade recente sem atividade, DDL congelado e dump manual da `031` concluído com SHA-256 registrado fora do repositório).
  2. **Preflight 031 (somente leitura, antes de qualquer escrita):** executar `docs/sql/031_preflight_update_church_member_admin.sql` e exigir os três indicadores esperados (`has_monotonic_trigger_fn = true`, `has_active_monotonic_trigger = true`, `has_list_members_admin_rpc = true`) e `legacy_6arg_receipts_count = 0` (`OK`). Sem esse resultado integral, a janela **não** começa.
     ```bash
     psql "<conexão>" -v ON_ERROR_STOP=1 -f docs/sql/031_preflight_update_church_member_admin.sql
     ```
  3. **Conferência do ensaio transacional (item 8):** confirmar que o ensaio aprovado é o da data registrada e que o SQL executado é o arquivo revisado pelo Codex. Não repetir nenhuma parte do ensaio dentro da janela.
  4. Confirmar o registro do item 9 (`public` e `graphql_public` exibidos, `app_private` fora). Se faltar ou divergir, parar antes do runner.
  5. **Conferência da 026 e aplicação exclusiva da 031** *(evidência: `026 confirmado aplicado no piloto em 2026-12-13 por consulta de leitura`)*:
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
  6. Somente após confirmar código de saída `0` do `psql`, rodar o `verify` com `-v ON_ERROR_STOP=1` e exigir `exit 0` com `APROVADO` (`VERIFY 031 (#147) APROVADO`), sem conferir schemas expostos, que já foram conferidos no painel conforme o item 9 das pré-condições. Se falhar, **parar** e seguir a Seção 4:
     ```bash
     psql "<conexão>" -v ON_ERROR_STOP=1 -f docs/sql/031_verify_update_church_member_admin.sql
     ```
  7. **Comparação pós-aplicação com o manifesto do TESTE:** somente após o `verify` aprovado, executar pelo `psql`, a partir da raiz do checkout revisado:
     ```bash
     psql "<conexão>" -v ON_ERROR_STOP=1 -f docs/sql/031_comparacao_posaplicacao.sql
     ```
     - O script é somente leitura: abre transação, carrega o manifesto e o comparador em tabelas temporárias e termina em `ROLLBACK`.
     - Exigir código de saída `0` e o retorno de `COMPARACAO_031_POS_APLICACAO_APROVADA`. Qualquer divergência interrompe com exceção que lista cada chave e sai com código diferente de `0`.
     - Se a reprovação apontar apenas chaves de ACL ou de configuração (`tabela.*.relacl_efetiva`, `func.*.proacl`, `func.*.config`), conferir a equivalência dos conjuntos antes de atribuir a divergência à ordem de serialização: a comparação é textual e uma permutação equivalente também reprova. Essa parada ocorre com a `031` já aplicada.
     - Registrar data, responsável, o SHA-256 de `docs/sql/031_manifesto_teste.sql` usado e o resultado.
     - Se reprovar, **parar** e seguir a Seção 4(b): a `031` já está aplicada, então a correção é para frente.
  8. Registrar a checagem de catálogo pós-migração dentro do limite definido para a janela. **Não** fazer deploy de front-end nesta janela.
- **Critério de encerramento da Janela A:** `verify` aprovado (`APROVADO`) **e** comparação pós-aplicação aprovada (`COMPARACAO_031_POS_APLICACAO_APROVADA`), dentro do limite definido para a janela. Se qualquer um dos dois não aprovar, seguir a Seção 4.
- **Estado autorizado entre as janelas:** banco na versão nova e front antigo no ar, com compatibilidade verificada por leitura estática do front (`list_church_members_admin` mantém assinatura e retorno, e as chamadas em `MembersPage.jsx` e `TeamsPage.jsx` seguem válidas), ficando a verificação funcional com o front antigo marcada como pendente. A `030` permanece instalada durante a Janela A da `031`, mantendo-se vigente a restrição de eventos definida em `docs/sql/DEPLOY_PROCEDURE_030.md`.

### Janela B — Deploy do front-end (banco já na versão nova)

- **Pré-condições da Janela B:**
  - As duas Janelas A aprovadas (`030` e `031`).
  - Ponto de retorno publicável criado: uma branch fixada no último build de produção conhecido. Em 27/12/2026 foi criada a branch `prod/rollback-7101b9a`, apontando para o commit `7101b9a2a4f794b4fda6bbd8af299b18fb932406` (merge do PR #136). No fluxo de publicação por reconstrução a partir do Git, que é o usado neste projeto, a publicação parte de uma branch e não de um commit avulso: sem uma branch assim, republicar esse estado exigiria reverter `main`. A branch fixa a referência do fonte; reproduzir o artefato publicado depende também da configuração de build usada.
- **Sequência da Janela B:**
  1. Publicar o front-end novo. O site `plataformadoreino.com` é hospedado na Hostinger e construído por ela a partir do repositório, com as variáveis `VITE_*` guardadas no painel e fixadas no build. O deploy automático por push permanece **desativado** por decisão de governança: cada publicação é disparada sob autorização expressa. **Partir do princípio de que disparar a publicação reativa o deploy automático.** Em 27/12/2026 isso ocorreu com a operação `hosting_nodejs_start-build` da API da Hostinger; a operação `hosting_deploy` declara na própria descrição que passa a construir a cada push quando a origem é uma branch Git de um site Node.js. Entre as operações expostas pelo conector consultado para esse fluxo não foi identificada nenhuma que publique sem esse efeito. A sequência abaixo é obrigatória e **a ordem importa**: cada item existe para que uma falha seja detectada antes de poder causar dano, e nenhum deles pode ser adiado para depois do item seguinte.
     - a) **Antes de disparar**, registrar três coisas: a branch de origem e o SHA que se espera publicar; o build atualmente publicado e o commit que a API atribui a ele; e o bundle atualmente servido. Sem esses registros não há, depois, como distinguir o que mudou do que já estava no ar.
     - b) Disparar a publicação.
     - c) **Assim que o disparo retornar, antes de esperar o build terminar**, ler o estado do deploy automático e removê-lo se estiver ativo. Fazer isso independentemente de o build vir a concluir, falhar ou divergir: a ativação ocorre no disparo, e enquanto ela existir qualquer push publica sem autorização.
     - d) Acompanhar o build até concluir ou falhar e conferir o commit que a API atribui a ele contra o SHA registrado em (a). Se o build falhar, ou se o commit divergir, **não** prosseguir para a verificação funcional; ainda assim completar o item (e), porque o estado do deploy automático precisa ficar confirmado de todo modo.
     - e) Confirmar, por leitura nova e numa mesma conferência, as três coisas: que o deploy automático está em nulo; que o conteúdo servido mudou em relação ao bundle registrado em (a); e que o alvo do conteúdo servido é o projeto do piloto.
     - f) **Parar antes da verificação funcional** e registrar o resultado se a remoção do item (c) não tiver sido possível, se o item (d) tiver falhado ou divergido, ou se qualquer uma das três confirmações do item (e) não fechar.
  2. Executar a verificação funcional imediatamente depois, pela product owner com a própria conta (`authenticated`), em ambiente autorizado. O agente **não** executa esse passo.
  3. Decisão registrada pela product owner:
     - **Aprovada:** encerra o deploy e libera a aplicação.
     - **Reprovada:** republicar o último build de produção conhecido a partir da branch `prod/rollback-7101b9a` (commit `7101b9a`) e confirmar que funciona (conforme a Seção 4(c)). Não há restauração de banco nesta janela.
- **Critério de encerramento da Janela B:** verificação funcional aprovada pela product owner. Se reprovada, republicar a partir da branch `prod/rollback-7101b9a` e confirmar (conforme a Seção 4(c), sem alteração nem volta de banco).

## 4. Caminho de volta

- **(a) Parada por pré-condição antes de qualquer alteração no banco** (por exemplo, falta de autorização expressa do responsável, falta de confirmação da product owner sobre sessões ativas, atividade recente no banco, horário incompatível com o limite definido para a janela, falha no preflight `031`, falha no ensaio transacional da 031 (item 8), ausência ou divergência do registro do item 9, `026` ausente ou divergente, ou `search_path` incompatível): encerra a tentativa sem alteração no banco e **sem** restauração (e registra o reagendamento da `031` quando aplicável).
- **(b) Falha ou problema descoberto no banco após o início da execução nas Janelas A:**
  - **Antes do `COMMIT`:** a migração executa em transação única (`BEGIN`/`COMMIT`); se a falha ocorrer antes do `COMMIT`, a transação é desfeita automaticamente, sem nenhuma ação adicional de restauração.
  - **Perda de conexão ou resultado indefinido no `COMMIT` (inconclusivo):** o operador **não executa nenhum SQL** — nem de correção, nem de conferência — até obter **autorização explícita da product owner**. A leitura do estado, quando autorizada, é **somente leitura** e feita por ação autorizada. A decisão entre nova migração e reversão vem **depois** da identificação do estado, da revisão da mudança proposta e de autorização específica para executá-la.
  - **Depois do `COMMIT` confirmado:** a correção é para frente — nova migração revisada ou script de reversão, decidido caso a caso após revisão e autorização específica. **Não** há restauração de banco como caminho de volta. Reprovação do `verify` ou da comparação pós-aplicação com o manifesto do TESTE cai neste caso, porque a `031` já está aplicada.
  - O dump manual (`pg_dump`) realizado antes de cada janela, com SHA-256 registrado fora do repositório, permanece apenas como seguro extra; este procedimento não afirma que o dump garante o estado anterior.
  - Caso o front-end novo já esteja publicado e incompatível, reverter o front-end para o último build conhecido (`7101b9a`).
- **(c) Falha ou reprovação na Janela B (deploy do front-end):** republicar o último build de produção conhecido a partir da branch `prod/rollback-7101b9a`, fixada no commit `7101b9a2a4f794b4fda6bbd8af299b18fb932406`. **Antes de disparar**, conferir que a branch ainda aponta para esse SHA e que a configuração de build a ser usada é a mesma do site (node 22, vite, script `build`, saída `dist`, npm). A partir daí, aplicar integralmente a mesma sequência (a) a (f) do passo 1 da Janela B, com o SHA esperado sendo o do commit acima: registrar antes o build e o bundle então publicados; disparar; ler e remover o deploy automático assim que o disparo retornar, qualquer que venha a ser o resultado do build; conferir o commit atribuído ao build concluído; e só dar o retorno por concluído depois da confirmação conjunta de que o deploy automático está em nulo, de que o bundle servido mudou em relação ao registrado antes e de que ele aponta para o projeto do piloto. Se o build do retorno falhar, se o commit divergir, ou se qualquer dessas confirmações não fechar, **parar** e registrar. **Não** há restauração de banco, porque a Janela B não altera o banco.

## 5. Risco residual

- Clientes que acessam a API ou o aplicativo durante a Janela A podem realizar escritas antes da conclusão.
- O dump manual serve apenas como seguro extra e não garante retorno ao estado anterior; após `COMMIT`, eventual correção exige nova migração revisada ou script de reversão decidido caso a caso.
- Risco conhecido e **aceito pela product owner**.
