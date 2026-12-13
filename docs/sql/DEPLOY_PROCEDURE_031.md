# Procedimento de Deploy e Janela de Manutenção — Migração 031 (Issue #147)

Escopo aprovado pela product owner (opção 1): deploy em janela de manutenção controlada, tendo backup ou PITR do Supabase como caminho de volta (sem reversão por script SQL).

## 1. Janelas e regras fixas

- **Janela A (equalização do banco, sem front):** sábado, sem movimentação de usuários declarada pelo responsável.
  - Janela A escolhida: `[janela A escolhida pelo operador]`.
- **Janela B (deploy do front, banco já na versão nova):** dentro da mesma semana, em janela de manutenção.
  - Janela B agendada (obrigatória antes de iniciar a Janela A): `[janela B agendada pelo operador]`.
- **Regras fixas:**
  - A `030` e a `031` **nunca** entram na mesma janela. Se uma das duas falhar, a outra não entra.
  - A Janela A da `030` acontece primeiro; a Janela A da `031` só começa depois que a da `030` estiver aprovada.
  - As duas Janelas A ocorrem na mesma semana e antes da Janela B.
  - Cada Janela A tem seu próprio backup ou PITR marcado antes de qualquer escrita, garantindo pontos de recuperação independentes.
  - A Janela B só começa com as duas Janelas A aprovadas.
  - O caminho de volta por backup/PITR segue estritamente a Seção 4 (somente após `COMMIT` confirmado ou inconclusivo nas Janelas A).

## 2. Pré-condições

1. **Backup ou PITR do Supabase confirmado:** confirmar backup ou ponto de recuperação (PITR) com marca de tempo anterior ao deploy.
   - Campo a preencher pelo operador: `[retenção confirmada pela product owner]`.
2. **Manutenção do front-end (`#156`) implementada e testada:** a issue `#156` implementada e testada é pré-requisito obrigatório da **Janela A e da Janela B**. Em cada janela, ativar a manutenção antes de qualquer ação e desativar ao fim da janela (mesmo quando aprovada).
3. **DDL congelado durante a janela:** garantir operacionalmente que nenhuma outra alteração estrutural (`CREATE`, `ALTER`, `DROP`, `GRANT`, `REVOKE`, `supabase db push` ou SQL Editor) ocorra durante a janela.
4. **`search_path` verificado na conexão executora:** conferir `show search_path` na mesma conexão que executará a migração, após qualquer troca de papel (`SET ROLE`). Atribuir eventual falha de preflight a `search_path` somente depois de identificar a constraint divergente e a diferença de representação (`REFERENCES users(id)` vs `REFERENCES auth.users(id)`), conforme evidência de laboratório local em base descartável (não é leitura do piloto). Não alterar o `026` nem o baseline.

## 3. Sequência

### Janela A — Equalização do banco (sem deploy de front)

- **Pré-condições da Janela A:**
  - Modo de manutenção do front-end (issue `#156`) implementado e testado.
  - Backup ou PITR marcado antes de qualquer escrita, com retenção a confirmar pelo responsável em `[retenção confirmada pela product owner]`. A retenção deve cobrir do backup até o fim da Janela B mais uma margem.
  - DDL congelado durante toda a janela.
  - Janela B agendada na mesma semana (`[janela B agendada pelo operador]`). Sem essa data, a Janela A não começa.
  - Conferir `show search_path` na mesma conexão que executará a migração, após qualquer troca de papel (`SET ROLE`), conforme a pré-condição 4 da Seção 2.
- **Sequência da Janela A:**
  1. Ativar o modo de manutenção no front-end (`#156`) antes de qualquer alteração no banco.
  2. **Conferência da 026 e aplicação exclusiva da 031** *(evidência: `026 confirmado aplicado no piloto em 2026-12-13 por consulta de leitura`)*:
     - a) Conferir no alvo que a `026` está presente com resolução positiva das duas assinaturas usando `to_regprocedure`:
       ```sql
       select
         to_regprocedure('public.update_event_item(uuid,uuid,uuid,uuid,text,integer,integer,uuid,uuid,timestamptz)') as update_event_item,
         to_regprocedure('public.remove_event_item(uuid,uuid,uuid,uuid,timestamptz)') as remove_event_item;
       ```
       - Esperado: as duas colunas não nulas. Se qualquer uma for nula, parar sem alterar nada. Se a consulta falhar, parar sem alterar nada (a `026` deve ser tratada em janela separada, fora do escopo deste procedimento).
     - b) Conferir `show search_path` na mesma conexão que executará a migração, após qualquer troca de papel (`SET ROLE`), conforme a pré-condição 4 da Seção 2.
     - c) Aplicar somente `docs/sql/031_update_church_member_admin.sql` (não executar a `026` nem a `030`; uma execução bem-sucedida da `031` **não** libera a `030` na mesma janela).
  3. Rodar `docs/sql/031_verify_update_church_member_admin.sql` e exigir `exit 0` com `APROVADO` (`VERIFY 031 (#147) APROVADO`). Se falhar, **parar** e seguir a Seção 4.
  4. Registrar a checagem de catálogo pós-migração. **Não** fazer deploy de front-end nesta janela.
  5. Desativar o modo de manutenção no front-end ao fim da Janela A, mesmo que a verificação tenha sido aprovada.
- **Critério de encerramento da Janela A:** `verify` aprovado (`APROVADO`) e manutenção desativada ao fim da janela. Se não aprovado, seguir a Seção 4.
- **Estado autorizado entre as janelas:** banco na versão nova e front antigo no ar, com compatibilidade verificada por leitura estática do front (`list_church_members_admin` mantém assinatura e retorno, e as chamadas em `MembersPage.jsx` e `TeamsPage.jsx` seguem válidas), ficando a verificação funcional com o front antigo marcada como pendente. A `030` permanece instalada durante a Janela A da `031`, mantendo-se vigente a restrição de eventos definida em `docs/sql/DEPLOY_PROCEDURE_030.md`.

### Janela B — Deploy do front-end (banco já na versão nova)

- **Pré-condições da Janela B:**
  - Modo de manutenção do front-end (issue `#156`) implementado e testado.
  - As duas Janelas A aprovadas (`030` e `031`).
- **Sequência da Janela B:**
  1. Ativar o modo de manutenção no front-end (`#156`).
  2. Fazer o deploy do front-end novo correspondente.
  3. Executar a verificação funcional com papel real de `authenticated`, pela product owner, em ambiente autorizado. O agente **não** executa esse passo.
  4. Decisão registrada pela product owner:
     - **Aprovada:** desativar o modo de manutenção e liberar a aplicação.
     - **Reprovada:** manter o modo de manutenção ativo, reimplantar o front-end anterior (conforme a Seção 4(c)), confirmar que ele funciona, e só então desativar o modo de manutenção.
- **Critério de encerramento da Janela B:** verificação funcional aprovada pela product owner. Se reprovada, reimplantar o front-end anterior com manutenção ativa durante a reimplantação (conforme a Seção 4(c), sem alteração nem volta de banco).

## 4. Caminho de volta

- **(a) Parada por pré-condição antes de qualquer alteração no banco** (por exemplo, `026` ausente ou divergente, ou `search_path` incompatível): encerra a tentativa e **não** restaura backup ou PITR.
- **(b) Falha ou problema descoberto no banco após as Janelas A** (a restauração de backup/PITR só vale se a migração tiver feito `COMMIT`, ou se o resultado do `COMMIT` for inconclusivo):
  - Se a migração falhar antes do `COMMIT`, a transação é desfeita e o banco não muda: encerrar a tentativa sem restaurar backup ou PITR.
  - Quando o resultado do `COMMIT` for inconclusivo, fazer a conferência de estado antes de decidir.
  - Ponto de recuperação a escolher caso seja necessário restaurar:
    - Para retirar apenas a `031` (mantendo a `030`): restaurar o ponto de backup/PITR marcado imediatamente antes da Janela A da `031`.
    - Para retirar a `030` (ou ambas `030` e `031`): restaurar o ponto de backup/PITR marcado imediatamente antes da Janela A da `030`.
  - Após qualquer restauração de banco, as aprovações das Janelas A afetadas devem ser refeitas antes de prosseguir.
  - **Não** tentar reverter por SQL; reverter o front-end caso já esteja publicado e encerrar a manutenção somente depois de o operador confirmar que o aplicativo compatível funciona normalmente com o banco restaurado.
- **(c) Falha ou reprovação na Janela B (deploy do front-end):** reimplantar o front-end anterior, com manutenção ativa durante a reimplantação. **Não** restaurar backup, porque a Janela B não altera o banco.

## 5. Risco residual

- Clientes que acessam a API fora da aplicação (chave de serviço, integrações diretas) não são bloqueados pela manutenção do front-end.
- Perdas possíveis: escritas realizadas entre a marca de tempo do backup/PITR e a restauração.
- Risco conhecido e **aceito pela product owner**.
