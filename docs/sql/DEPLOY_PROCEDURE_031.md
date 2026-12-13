# Procedimento de Deploy e Janela de Manutenção — Migração 031 (Issue #147)

Escopo aprovado pela product owner (opção 1): deploy em janela de manutenção controlada, tendo backup ou PITR do Supabase como caminho de volta (sem reversão por script SQL).

## 1. Janela

- Executar **segunda-feira antes do primeiro acesso do dia** ou **terça-feira à noite**.
- **Não** executar no domingo entre 18h e 21h, nem em qualquer horário de uso contínuo.
- Registrar a janela escolhida no momento do deploy: `[janela escolhida pelo operador]`.

## 2. Pré-condições

1. **Backup ou PITR do Supabase confirmado:** confirmar backup ou ponto de recuperação (PITR) com marca de tempo anterior ao deploy.
   - Campo a preencher pelo operador: `[retenção confirmada pela product owner]`.
2. **Manutenção ativa no front-end:** ativar o modo de manutenção no front-end antes de qualquer alteração de banco. A implementação da manutenção está na issue `#156`.
3. **DDL congelado durante a janela:** garantir operacionalmente que nenhuma outra alteração estrutural (`CREATE`, `ALTER`, `DROP`, `GRANT`, `REVOKE`, `supabase db push` ou SQL Editor) ocorra durante a janela.
4. **`search_path` verificado na conexão executora:** conferir `show search_path` na mesma conexão que executará a migração, após qualquer troca de papel (`SET ROLE`). Atribuir eventual falha de preflight a `search_path` somente depois de identificar a constraint divergente e a diferença de representação (`REFERENCES users(id)` vs `REFERENCES auth.users(id)`), registrada em `docs/sql/concurrency/2026-12-13-diagnostico-preflight-026.txt`. Não alterar o `026` nem o baseline.

## 3. Sequência

1. **Conferência do 026 e aplicação exclusiva da 031** *(evidência: `026 confirmado aplicado no piloto em 2026-12-13 por consulta de leitura`)*:
   - a) Conferir no alvo que o `026` está presente (`update_event_item` e `remove_event_item` em `public`). Se estiver, **não** reaplicar o `026`. Se não estiver, **parar**: o `026` deve ser aplicado em janela separada e este procedimento não cobre isso.
   - b) Aplicar somente a `031` (`docs/sql/031_update_church_member_admin.sql`).
   - c) Manter a conferência de `search_path` na mesma conexão que executará a migração, após qualquer troca de papel (`SET ROLE`), conforme a pré-condição 4 da Seção 2.
2. Rodar `docs/sql/031_verify_update_church_member_admin.sql` e exigir `exit 0` com `APROVADO` (`VERIFY 031 (#147) APROVADO`). Se falhar, **não** seguir.
3. Fazer o deploy do front-end correspondente.
4. Executar a verificação funcional com papel real de `authenticated`, pela product owner, em ambiente autorizado. O agente **não** executa esse passo.
5. Só então encerrar a manutenção no front-end e liberar o congelamento de DDL.

## 4. Caminho de volta

- Se qualquer passo falhar, **não** tentar reverter por SQL.
- Restaurar o backup ou PITR anterior ao deploy.
- Reverter o front-end para a versão anterior.
- Encerrar a manutenção somente depois de o operador confirmar que o aplicativo antigo funciona normalmente com o banco restaurado.

## 5. Risco residual

- Clientes que acessam a API fora da aplicação (chave de serviço, integrações diretas) não são bloqueados pela manutenção do front-end.
- Perdas possíveis: escritas realizadas entre a marca de tempo do backup/PITR e a restauração.
- Risco conhecido e **aceito pela product owner**.
