# Procedimento de Deploy — Migração 030 (Issue #150)

> **Registro histórico encerrado.** As Janelas A (`030` e `031`) e a Janela B foram executadas em **27/12/2026**. Resultados: [Janela A](../historico/2026-12-27-janela-a-030-031-piloto.md) e [Janela B](../historico/2026-12-27-janela-b-deploy-front-piloto.md). Os horários e limites efetivos das janelas não constam desses registros.
>
> **Não usar este arquivo para aplicar migrações de novo.** Só a Seção 4(c), de retorno do front-end, continua utilizável, junto com a sequência (a) a (f) da Janela B que ela manda aplicar.
>
> **Não editar este arquivo.** Toda execução futura da Seção 4(c) se registra em `docs/historico/`, inclusive onde o texto abaixo manda registrar. O teste da issue #150 confere o SHA-256 do arquivo inteiro; mudá-lo exige nova aprovação do PO na issue #199.

Escopo aprovado pela product owner: deploy em janelas controladas, com transação única (`BEGIN`/`COMMIT`) e correção para frente após `COMMIT` como caminho de volta (sem restauração de banco). O dump manual via `pg_dump` (formato custom) é executado apenas como seguro extra, sem afirmar garantia de retorno ao estado anterior. Plano Free do Supabase: sem backup gerenciado nem recuperação pontual (PITR).

## 1. Janelas e regras fixas

- **Janela A (equalização do banco, sem front):** executada em **27/12/2026**, sem deploy de front-end *(previsão original, não executada: sábado 26/12/2026, com a `030` às 10:30 e limite de conclusão da `031` às 11:00)*:
  - A `030` começa no horário definido para a janela.
  - A `031` só começa após o `verify` da `030` aprovado e após o dump manual da `031`, respeitando o limite de encerramento definido para a janela.
  - Se a `031` não puder ser concluída dentro desse limite, ela **não** é aplicada naquele dia e fica reagendada *(não ocorreu: a `031` foi aplicada em 27/12/2026)*.
- **Janela B (deploy do front-end, banco já na versão nova):** executada em **27/12/2026**, deploy normal do front-end *(previsão original: 28/12/2026 às 19:00)*.
- **Regras fixas:**
  - A `030` e a `031` **nunca** entram na mesma janela. Se uma das duas falhar, a outra não entra.
  - A Janela A da `030` acontece primeiro; a Janela A da `031` só começa depois que a da `030` estiver aprovada (com `verify` da `030` aprovado) e após o dump manual da `031`, respeitando o limite definido para a janela.
  - As duas Janelas A ocorrem antes da Janela B.
  - Cada Janela A tem seu próprio dump manual (`pg_dump` em formato custom) executado antes de qualquer escrita, com SHA-256 registrado fora do repositório, apenas como seguro extra (sem garantia de retorno ao estado anterior).
  - A Janela B só começa com as duas Janelas A aprovadas.
  - O caminho de volta segue estritamente a Seção 4 (desfazimento automático antes do `COMMIT` e correção para frente após `COMMIT`, sem restauração de banco).

## 2. Pré-condições

1. **Confirmação de ausência de sessões ativas:** a product owner confirma, imediatamente antes de iniciar, que nenhum usuário além do operador e das personas de teste está com sessão ativa na base piloto. Se não puder confirmar, a janela **não** começa.
2. **Checagem de atividade recente no banco:** verificação executada por ação autorizada pelo operador imediatamente antes de iniciar a Janela A. Se houver atividade recente, **adiar** a janela.
3. **Dump manual antes de cada Janela A (seguro extra):** executar `pg_dump` em formato custom (`-Fc`), pelo operador com autorização explícita por ação (nunca pelo Antigravity), como seguro extra. Registrar apenas o SHA-256 do dump e guardá-lo fora do repositório; nunca copiar, comprimir ou citar o conteúdo do dump. Este procedimento não afirma que o dump garante o estado anterior.
4. **DDL congelado durante a janela:** garantir operacionalmente que nenhuma outra alteração estrutural (`CREATE`, `ALTER`, `DROP`, `GRANT`, `REVOKE`, `supabase db push` ou SQL Editor) ocorra durante a janela.
5. **`search_path` e papel (`current_user`) verificados na mesma conexão direta e dedicada via runner (`docs/sql/run_030.sql`):** o comando só pode ser executado com a **conexão direta ao banco** (host `db.<ref>.supabase.co`, porta `5432`); pooler, em qualquer modo (sessão ou transação, nem porta `6543`), é **proibido** para este procedimento, porque checagem e aplicação precisam estar na mesma sessão PostgreSQL. A conferência de `search_path` e `current_user` ocorre dentro do próprio arquivo de execução (`docs/sql/run_030.sql`) na mesma conexão dedicada que aplica a migração, sem `SET ROLE` nem `SET search_path` fora do runner. Atribuir eventual falha de preflight a `search_path` somente depois de identificar a constraint divergente e a diferença de representação (`REFERENCES users(id)` vs `REFERENCES auth.users(id)`), registrada em `docs/sql/concurrency/2026-12-13-diagnostico-preflight-026.txt`. Não alterar o `026` nem o baseline.
6. **Conferência manual de schemas expostos na API (fora do verify):** no painel do Supabase do alvo, em Exposed schemas, confirmar que a lista é exatamente `public` e `graphql_public`, com `app_private` fora. Registrar:
   - Data da leitura: 2026-12-27
   - Responsável pela leitura: Danilo G. Noleto
   - Lista exibida no painel: 2 de 3 schemas expostos — `public` e `graphql_public` marcados, `app_private` não marcado. No mesmo painel: "Automatically expose new tables" desligado.
   - Resultado: `[x] conforme (public, graphql_public; app_private fora)` / `[ ] divergente (não avançar)`
   - Antes do runner, o registro desta leitura (data, responsável e lista) deve estar preenchido e conforme; se faltar ou divergir, parar.
7. **Ensaio transacional da 030 no alvo (gate obrigatório):** antes de executar, revalidar a `026` no alvo (as duas assinaturas resolvendo por `to_regprocedure`) e capturar por leitura os hashes normalizados atuais das três RPCs alteradas (`assign_event_liturgy_leader`, `create_church_event`, `create_church_event_edition`), que servem de referência depois do `ROLLBACK`. O ensaio executa a migração dentro da transação, então essas duas conferências não podem ficar para depois dele. Em seguida, executar `docs/sql/ensaio/ensaio_030_transacional.sql` no alvo, em `BEGIN` ... `ROLLBACK`, com autorização expressa do responsável e em uma única execução, exigindo o retorno do marcador `ENSAIO_030_VERIFY_E_HASHES_APROVADOS_ANTES_DO_ROLLBACK`. Depois, confirmar por leitura que nada persistiu: `app_private.church_liturgy_leaders` ausente e as três RPCs com os hashes capturados antes. Se o ensaio falhar, ou se o registro abaixo faltar ou divergir, parar antes do runner. O marcador sozinho não identifica a versão executada: o SHA-256 do arquivo submetido é obrigatório.
   - Data do ensaio: 2026-12-27
   - Responsável: Danilo G. Noleto
   - SHA-256 do arquivo executado: `72DBED79661F3FC57205AAE5D600F5D86EC0CE5B33416E026033C71E3E78C3BC`
   - `026` revalidada antes do ensaio: `[x] sim` / `[ ] não (não avançar)`
   - Hashes das três RPCs capturados antes do ensaio: `assign_event_liturgy_leader` `3a40e5d585e1a4829c7f46bf551ad3f2`, `create_church_event` `4b25b42660eb98c86f913a4d3a71f518`, `create_church_event_edition` `45b05554e9616643759900b454f106e3`
   - Resultado: `[x] aprovado (marcador retornado e nada persistido)` / `[ ] reprovado (não avançar)`
   - Registro completo: `docs/sql/ensaio/registro_ensaio_030.md`
   - Se o ensaio for executado pelo SQL Editor do Supabase, o editor detecta `CREATE TABLE` sem RLS (as tabelas temporárias do próprio ensaio) e oferece "Run and enable RLS". Essa opção acrescenta comandos ao final da consulta, depois do `ROLLBACK`, e falha com `relation "_manifesto_030" does not exist`, substituindo o resultado real por um erro alheio ao arquivo. Usar "Run without RLS", que não altera a consulta: a RLS da tabela é habilitada pela própria migração e conferida pelo verify.
8. **Codificação do cliente em UTF-8 (gate obrigatório imediatamente antes de executar):** os arquivos `.sql` do repositório estão em UTF-8. Quando a entrada e a saída padrão são terminais, o `psql` seleciona o `client_encoding` a partir da codificação associada ao locale do cliente, que no Windows pode não coincidir com a página de código do console (por exemplo `WIN1252`, que não é `LATIN1`). Se o `client_encoding` declarado não for UTF-8, os bytes UTF-8 enviados são interpretados sob essa codificação: quando a conversão para a codificação do servidor é possível, ela ocorre em silêncio e grava texto acentuado corrompido dentro das funções; quando não é, a execução falha com erro de conversão. Os dois desfechos são indesejados, e o segundo não é garantido. Antes de qualquer execução que escreva, definir `PGCLIENTENCODING=UTF8` na sessão de terminal e confirmar por leitura:

   ```bash
   psql "<conexão>" -c "show client_encoding;"
   ```

   - Exigir o retorno exato `UTF8`. Sem essa confirmação, a janela **não** começa.
   - `SHOW` informa a sessão consultada, não as seguintes. A confirmação só vale para a execução se for feita na **mesma sessão de terminal**, com a variável de ambiente já definida nela, e com os **mesmos parâmetros de conexão** usados pelo runner. Ao abrir outro terminal, redefinir e reconfirmar.
   - **Não usar a aparência dos acentos no console como indicador.** A aparência das mensagens de `NOTICE` depende da codificação de saída e da configuração do terminal. No terminal usado na janela de 27/12/2026, com `client_encoding = UTF8` os acentos apareciam errados enquanto os dados gravados estavam corretos, e com `WIN1252` apareciam corretos enquanto os dados estavam sendo corrompidos. O indicador é `show client_encoding;` e, depois da aplicação, a comparação pós-aplicação.

## 3. Sequência

### Janela A — Equalização do banco (sem deploy de front)

- **Pré-condições da Janela A:**
  - Início no horário definido para a janela (com a `031` condicionada ao `verify` aprovado da `030`, ao dump manual da `031` e à conclusão dentro do limite definido para a janela; caso contrário, não aplicar a `031` nesse dia e registrar reagendamento).
  - Product owner confirma, imediatamente antes de iniciar, que nenhum usuário além do operador e das personas de teste está com sessão ativa na base piloto (se não confirmar, a janela não começa).
  - Checagem de atividade recente no banco executada pelo operador (com autorização explícita por ação) imediatamente antes de iniciar; se houver atividade, adiar.
  - DDL congelado durante toda a janela.
  - Dump manual (`pg_dump` em formato custom) executado pelo operador com autorização explícita por ação antes de qualquer escrita, com SHA-256 registrado e arquivo guardado fora do repositório, apenas como seguro extra.
  - Janela B agendada *(executada em 27/12/2026)*.
  - Execução dedicada pelo runner `docs/sql/run_030.sql` a partir da raiz do checkout revisado, exclusivamente pela **conexão direta ao banco** (`db.<ref>.supabase.co`, porta `5432`; pooler em qualquer modo e porta `6543` proibidos, porque checagem e aplicação precisam estar na mesma sessão PostgreSQL; sem `SET ROLE` nem `SET search_path` fora do runner, conforme a pré-condição 5 da Seção 2).
- **Sequência da Janela A:**
  1. Confirmar pré-condições (confirmação da product owner sobre ausência de outras sessões ativas na base piloto, checagem de atividade recente sem atividade, DDL congelado e dump manual da `030` concluído com SHA-256 registrado fora do repositório).
  2. Confirmar o registro da pré-condição 6 (lista exata `public` e `graphql_public`, com `app_private` fora). Se faltar ou divergir, parar antes do runner.
  3. Confirmar o registro do ensaio transacional (pré-condição 7): marcador retornado, nada persistido e SHA-256 do arquivo executado igual ao do arquivo revisado. Se faltar ou divergir, parar antes do runner.
  4. **Conferência da 026 e aplicação exclusiva da 030** *(evidência: `026 confirmado aplicado no piloto em 2026-12-13 por consulta de leitura`)*:
     - a) Conferir no alvo que a `026` está presente com resolução positiva das duas assinaturas usando `to_regprocedure`:
       ```sql
       select
         to_regprocedure('public.update_event_item(uuid,uuid,uuid,uuid,text,integer,integer,uuid,uuid,timestamptz)') as update_event_item,
         to_regprocedure('public.remove_event_item(uuid,uuid,uuid,uuid,timestamptz)') as remove_event_item;
       ```
       - Esperado: as duas colunas não nulas. Se qualquer uma for nula, parar sem alterar nada. Se a consulta falhar, parar sem alterar nada (a `026` deve ser tratada em janela separada, fora do escopo deste procedimento).
     - b) **Execução única (checagem + aplicação) pelo `psql` na máquina do operador via runner `docs/sql/run_030.sql`:** executar a partir da **raiz do checkout revisado**, usando uma única invocação do `psql` exclusivamente com a **conexão direta ao banco** (`db.<ref>.supabase.co`, porta `5432`) que se encerra ao fim do comando, sem `SET ROLE` nem `SET search_path` fora do runner. Pooler, em qualquer modo (sessão ou transação, nem porta `6543`), é **proibido** para este procedimento, porque checagem e aplicação precisam estar na mesma sessão PostgreSQL. Usar `<conexão>` sem credenciais no texto; o editor SQL do Supabase fica **proibido** para aplicar a migração; não executar a `026` nem a `031`, e o sucesso da `030` **não** libera a `031` na mesma janela:
       ```bash
       psql "<conexão>" -v ON_ERROR_STOP=1 -f docs/sql/run_030.sql
       ```
       - Conteúdo esperado de `docs/sql/run_030.sql` (arquivo de procedimento, sem credenciais nem dados): `\set ON_ERROR_STOP on`, bloco `DO $$ ... $$` que valida `current_user = 'postgres'` e `search_path` (incluindo `public` e sem `auth`), abortando com `RAISE EXCEPTION` antes de qualquer alteração caso divergente, seguido de `\ir 030_church_liturgy_leaders.sql` (caminho relativo ao próprio runner).
       - A migração mantém seus próprios `BEGIN` e `COMMIT` (sem `--single-transaction`): uma falha antes do `COMMIT` interrompe o arquivo e o encerramento da conexão descarta a transação não confirmada; nenhum SQL é executado depois do `COMMIT` na mesma invocação.
     - c) **Conferir o código de saída do `psql` antes de rodar o `verify`:** no PowerShell (Windows), executar `echo $LASTEXITCODE` imediatamente após o `psql` e confirmar `0`; no Bash/sh (Linux/macOS), executar `echo $?` e confirmar `0`. Se o código de saída for diferente de `0` (erro), **não** rodar o `verify`, **não** rodar nenhum outro SQL e seguir a Seção 4.
  5. Somente após confirmar código de saída `0` do `psql`, rodar `docs/sql/030_verify_church_liturgy_leaders.sql` e exigir `exit 0` com `APROVADO` (`VERIFY 030 (#150) APROVADO`). Se falhar, **parar** e seguir a Seção 4.
  6. **Comparação pós-aplicação com o manifesto do TESTE:** somente após o `verify` aprovado, executar pelo `psql`, a partir da raiz do checkout revisado:
     ```bash
     psql "<conexão>" -v ON_ERROR_STOP=1 -f docs/sql/030_comparacao_posaplicacao.sql
     ```
     - O script é somente leitura: abre transação, carrega o manifesto e o comparador em tabelas temporárias e termina em `ROLLBACK`.
     - Exigir código de saída `0` e o retorno de `COMPARACAO_030_POS_APLICACAO_APROVADA`. Qualquer divergência interrompe com exceção que lista cada chave e sai com código diferente de `0`.
     - Se a reprovação apontar apenas chaves de ACL ou de configuração (`tabela.relacl`, `rpc.*.proacl`, `rpc.*.config`), conferir a equivalência dos conjuntos antes de atribuir a divergência à ordem de serialização: a comparação é textual e uma permutação equivalente também reprova. Essa parada ocorre com a `030` já aplicada.
     - Registrar data, responsável, o SHA-256 de `docs/sql/030_manifesto_teste.sql` usado e o resultado.
     - Se reprovar, **parar** e seguir a Seção 4(b): a `030` já está aplicada, então a correção é para frente.
  7. Registrar a checagem de catálogo pós-migração. **Não** fazer deploy de front-end nesta janela.
- **Critério de encerramento da Janela A:** `verify` aprovado (`APROVADO`) **e** comparação pós-aplicação aprovada (`COMPARACAO_030_POS_APLICACAO_APROVADA`). Se qualquer um dos dois não aprovar, seguir a Seção 4.
- **Estado autorizado entre as janelas:** banco na versão nova e front antigo no ar. Enquanto a lista de líderes da `030` estiver vazia, criar evento com líder falha no front antigo: `create_church_event` (legada) retorna `P0020` e `create_church_event_edition` retorna `23503` quando o membro indicado está ativo e fora da lista. Nesse intervalo, o operador deve comunicar a equipe e **não** cadastrar nem alterar evento com líder até a Janela B (ou seguir o texto que o responsável definir).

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

- **(a) Parada por pré-condição antes de qualquer alteração no banco** (por exemplo, falta de confirmação da product owner sobre sessões ativas, atividade recente no banco, ausência ou divergência do registro da pré-condição 6, falha ou ausência de registro do ensaio transacional (pré-condição 7), `026` ausente ou divergente, ou `search_path` incompatível): encerra a tentativa sem alteração no banco e **sem** restauração.
- **(b) Falha ou problema descoberto no banco após o início da execução nas Janelas A:**
  - **Antes do `COMMIT`:** a migração executa em transação única (`BEGIN`/`COMMIT`); se a falha ocorrer antes do `COMMIT`, a transação é desfeita automaticamente, sem nenhuma ação adicional de restauração.
  - **Perda de conexão ou resultado indefinido no `COMMIT` (inconclusivo):** o operador **não executa nenhum SQL** — nem de correção, nem de conferência — até obter **autorização explícita da product owner**. A leitura do estado, quando autorizada, é **somente leitura** e feita por ação autorizada. A decisão entre nova migração e reversão vem **depois** da identificação do estado, da revisão da mudança proposta e de autorização específica para executá-la.
  - **Depois do `COMMIT` confirmado:** a correção é para frente — nova migração revisada ou script de reversão, decidido caso a caso após revisão e autorização específica. **Não** há restauração de banco como caminho de volta. Reprovação do `verify` ou da comparação pós-aplicação com o manifesto do TESTE cai neste caso, porque a `030` já está aplicada.
  - O dump manual (`pg_dump`) realizado antes de cada janela, com SHA-256 registrado fora do repositório, permanece apenas como seguro extra; este procedimento não afirma que o dump garante o estado anterior.
  - Caso o front-end novo já esteja publicado e incompatível, reverter o front-end para o último build conhecido (`7101b9a`).
- **(c) Falha ou reprovação na Janela B (deploy do front-end):** republicar o último build de produção conhecido a partir da branch `prod/rollback-7101b9a`, fixada no commit `7101b9a2a4f794b4fda6bbd8af299b18fb932406`. **Antes de disparar**, conferir que a branch ainda aponta para esse SHA e que a configuração de build a ser usada é a mesma do site (node 22, vite, script `build`, saída `dist`, npm). A partir daí, aplicar integralmente a mesma sequência (a) a (f) do passo 1 da Janela B, com o SHA esperado sendo o do commit acima: registrar antes o build e o bundle então publicados; disparar; ler e remover o deploy automático assim que o disparo retornar, qualquer que venha a ser o resultado do build; conferir o commit atribuído ao build concluído; e só dar o retorno por concluído depois da confirmação conjunta de que o deploy automático está em nulo, de que o bundle servido mudou em relação ao registrado antes e de que ele aponta para o projeto do piloto. Se o build do retorno falhar, se o commit divergir, ou se qualquer dessas confirmações não fechar, **parar** e registrar. **Não** há restauração de banco, porque a Janela B não altera o banco.

## 5. Risco residual

- Clientes que acessam a API ou o aplicativo durante a Janela A podem realizar escritas antes da conclusão.
- O dump manual serve apenas como seguro extra e não garante retorno ao estado anterior; após `COMMIT`, eventual correção exige nova migração revisada ou script de reversão decidido caso a caso.
- Risco conhecido e **aceito pela product owner**.
