# Procedimento de Deploy — Migração 031 (Issue #147)

Escopo aprovado pela product owner: deploy em janelas controladas, tendo dump manual via `pg_dump` (formato custom) como caminho de volta (sem reversão por script SQL). Plano Free do Supabase: sem backup gerenciado nem recuperação pontual (PITR).

## 1. Janelas e regras fixas

- **Janela A (equalização do banco, sem front):** sábado **26/12/2026 às 10:30**, sem deploy de front-end.
- **Janela B (deploy do front-end, banco já na versão nova):** segunda-feira **28/12/2026 às 19:00**, deploy normal do front-end.
- **Regras fixas:**
  - A `030` e a `031` **nunca** entram na mesma janela. Se uma das duas falhar, a outra não entra.
  - A Janela A da `030` acontece primeiro; a Janela A da `031` só começa depois que a da `030` estiver aprovada.
  - As duas Janelas A ocorrem antes da Janela B.
  - Cada Janela A tem seu próprio dump manual (`pg_dump` em formato custom) executado antes de qualquer escrita, garantindo pontos de recuperação independentes.
  - A Janela B só começa com as duas Janelas A aprovadas.
  - O caminho de volta por dump manual segue estritamente a Seção 4 (somente após `COMMIT` confirmado ou inconclusivo nas Janelas A).

## 2. Pré-condições

1. **Aviso prévio aos usuários:** comunicado enviado com antecedência aos usuários.
   - Texto do aviso (placeholder a definir pela product owner): `[aviso aos usuários com antecedência — texto a ser definido pela product owner]`.
2. **Checagem de atividade recente no banco:** verificação executada por ação autorizada pelo operador imediatamente antes de iniciar a Janela A. Se houver atividade recente, **adiar** a janela.
3. **Dump manual antes de cada Janela A:** executar `pg_dump` em formato custom (`-Fc`), pelo operador com autorização explícita por ação (nunca pelo Antigravity). Registrar apenas o SHA-256 do dump e guardá-lo fora do repositório; nunca copiar, comprimir ou citar o conteúdo do dump.
4. **DDL congelado durante a janela:** garantir operacionalmente que nenhuma outra alteração estrutural (`CREATE`, `ALTER`, `DROP`, `GRANT`, `REVOKE`, `supabase db push` ou SQL Editor) ocorra durante a janela.
5. **`search_path` verificado na conexão executora:** conferir `show search_path` na mesma conexão que executará a migração, após qualquer troca de papel (`SET ROLE`). Atribuir eventual falha de preflight a `search_path` somente depois de identificar a constraint divergente e a diferença de representação (`REFERENCES users(id)` vs `REFERENCES auth.users(id)`), conforme evidência de laboratório local em base descartável (não é leitura do piloto). Não alterar o `026` nem o baseline.

## 3. Sequência

### Janela A — Equalização do banco (sem deploy de front)

- **Pré-condições da Janela A:**
  - Aviso aos usuários enviado com antecedência (`[aviso aos usuários com antecedência — texto a ser definido pela product owner]`).
  - Checagem de atividade recente no banco executada pelo operador (com autorização explícita por ação) imediatamente antes de iniciar; se houver atividade, adiar.
  - DDL congelado durante toda a janela.
  - Dump manual (`pg_dump` em formato custom) executado pelo operador com autorização explícita por ação antes de qualquer escrita, com SHA-256 registrado e arquivo guardado fora do repositório.
  - Janela B agendada (`28/12/2026 às 19:00`).
  - Conferir `show search_path` na mesma conexão que executará a migração, após qualquer troca de papel (`SET ROLE`), conforme a pré-condição 5 da Seção 2.
- **Sequência da Janela A:**
  1. Confirmar pré-condições (aviso aos usuários, checagem de atividade recente sem atividade, DDL congelado e dump manual da `031` concluído com SHA-256 registrado fora do repositório).
  2. **Conferência da 026 e aplicação exclusiva da 031** *(evidência: `026 confirmado aplicado no piloto em 2026-12-13 por consulta de leitura`)*:
     - a) Conferir no alvo que a `026` está presente com resolução positiva das duas assinaturas usando `to_regprocedure`:
       ```sql
       select
         to_regprocedure('public.update_event_item(uuid,uuid,uuid,uuid,text,integer,integer,uuid,uuid,timestamptz)') as update_event_item,
         to_regprocedure('public.remove_event_item(uuid,uuid,uuid,uuid,timestamptz)') as remove_event_item;
       ```
       - Esperado: as duas colunas não nulas. Se qualquer uma for nula, parar sem alterar nada. Se a consulta falhar, parar sem alterar nada (a `026` deve ser tratada em janela separada, fora do escopo deste procedimento).
     - b) Conferir `show search_path` na mesma conexão que executará a migração, após qualquer troca de papel (`SET ROLE`), conforme a pré-condição 5 da Seção 2.
     - c) Aplicar somente `docs/sql/031_update_church_member_admin.sql` (não executar a `026` nem a `030`; uma execução bem-sucedida da `031` **não** libera a `030` na mesma janela).
  3. Rodar `docs/sql/031_verify_update_church_member_admin.sql` e exigir `exit 0` com `APROVADO` (`VERIFY 031 (#147) APROVADO`). Se falhar, **parar** e seguir a Seção 4.
  4. Registrar a checagem de catálogo pós-migração. **Não** fazer deploy de front-end nesta janela.
- **Critério de encerramento da Janela A:** `verify` aprovado (`APROVADO`). Se não aprovado, seguir a Seção 4.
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

- **(a) Parada por pré-condição antes de qualquer alteração no banco** (por exemplo, atividade recente no banco, `026` ausente ou divergente, ou `search_path` incompatível): encerra a tentativa e **não** restaura dump.
- **(b) Falha ou problema descoberto no banco após as Janelas A** (a restauração por dump manual só vale se a migração tiver feito `COMMIT`, ou se o resultado do `COMMIT` for inconclusivo):
  - Se a migração falhar antes do `COMMIT`, a transação é desfeita e o banco não muda: encerrar a tentativa sem restaurar dump.
  - Quando o resultado do `COMMIT` for inconclusivo, fazer a conferência de estado antes de decidir.
  - Dump a escolher caso seja necessário restaurar:
    - Para retirar apenas a `031` (mantendo a `030`): restaurar o dump manual gerado imediatamente antes da Janela A da `031`.
    - Para retirar a `030` (ou ambas `030` e `031`): restaurar o dump manual gerado imediatamente antes da Janela A da `030`.
  - **Método de restauração (status: não ensaiado até rehearsal em laboratório):**
    - A rehearsal de restauração deve usar **banco de laboratório descartável** (nunca o piloto) e depende de autorização expressa da product owner.
    - Sequência prevista pelo operador com autorização explícita por ação: validar o SHA-256 do arquivo de dump correspondente -> confirmar alvo e congelamento de DDL -> executar `pg_restore --clean --if-exists --no-owner --no-privileges -d <db_url> <arquivo_dump>` -> conferir integridade e reexecutar verificações aplicáveis.
  - Após qualquer restauração de banco, as aprovações das Janelas A afetadas devem ser refeitas antes de prosseguir.
  - **Não** tentar reverter por SQL; reverter o front-end caso já esteja publicado (último build conhecido em `7101b9a`) e confirmar que o aplicativo compatível funciona normalmente com o banco restaurado.
- **(c) Falha ou reprovação na Janela B (deploy do front-end):** reimplantar o último build de produção conhecido (commit `7101b9a`) e confirmar. **Não** restaurar dump, porque a Janela B não altera o banco.

## 5. Risco residual

- Clientes que acessam a API ou o aplicativo durante a Janela A podem realizar escritas antes da conclusão ou entre o dump manual e uma eventual restauração.
- Método de restauração por `pg_restore` marcado como **não ensaiado** até a execução de rehearsal em banco de laboratório descartável autorizada pela product owner.
- Risco conhecido e **aceito pela product owner**.
