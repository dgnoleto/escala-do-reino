# Parecer técnico independente — issue #91, passo 3.5

**Veredito — Aceito com Ressalvas.** As quatro definições de `main` implementam a contenção prevista para o incremento 021. As duas RPCs bloqueiam novas exclusões físicas e mantêm o replay de recibos históricos compatíveis. O catálogo do piloto contém os quatro corpos antigos e o laboratório contém os quatro corpos corrigidos, com os mesmos proprietários, propriedades de execução e ACLs. O passo 3.6 fica condicionado à inspeção do SQL exato de instalação e reversão e à comprovação do ensaio funcional.

**Agente:** Codex. **Papel:** revisor técnico independente. **Interface:** sessão Codex. **Modelo:** família GPT‑6. **Base:** `main` em `6aac36db3b1f4cea82a67cf90e612e5ed1bd9ff2`, checkout e índice limpos. Escopo conferido na [issue #91](https://github.com/dgnoleto/escala-do-reino/issues/91), em `docs/PRD.md:152` e em `docs/produto/CADASTRO-TIPOS-ATIVIDADES.md:30`.

## Verificação das nove alegações

1. **Confirmado — versões no piloto.** Consulta a `pg_proc` e `pg_get_functiondef` em transação somente leitura. MD5 recalculado a partir de `git show <rev>:docs/sql/021_event_types_and_activities.sql`, excluindo a quebra de linha inicial após o delimitador de abertura. Os corpos de `80a159c` e `2690ba3` coincidem com o piloto. Os de `8743f7d` coincidem com `main` e com o catálogo atual do laboratório.

   | Função | Piloto, 80a159c e 2690ba3 | Laboratório, 8743f7d e main |
   |---|---|---|
   | is_event_type_used | 4cc649f14ed654baf091b50f1f074662 | 1706da6fcdb89b856d5e70ccf267bfe3 |
   | is_standard_activity_used | 742317345cad3e3504d2babc91a0ebef | 9a9f11d961ba92cfc6b8c02291e785eb |
   | delete_event_type | 6abfc98d628d4ea6d0628987f136fd1b | 58ad2f44178fd205fa457706cc2a5f45 |
   | delete_standard_activity | 617c45805f69f81ed16d4c4e1fea29c0 | 4ad3ee0cb24293bf28ffa2bc40d78f1d |

   Em `defcb58`, apenas as auxiliares coincidem com o piloto. As RPCs têm respectivamente os MD5 `293fb8adf223a275b3864dd71c9d3375` e `1bb8ad250a83aa240c5748fa72cc116f`.

2. **Confirmado — delta de 8743f7d.** O diff do SQL principal altera os quatro corpos e um comentário de seção. Permanecem assinaturas, parâmetros, retornos, ausência de defaults, linguagem, volatilidade, `SECURITY DEFINER`, `search_path = ''`, `statement_timeout = '5s'`, ACL e instruções de proprietário. O commit também altera os casos de ensaio e os testes estáticos em `test/sql-artifacts.test.js:1090`.

3. **Não verificado — SQL efetivo de aplicação.** É possível isolar as quatro definições canônicas como quatro instruções `CREATE OR REPLACE FUNCTION`. As fontes disponibilizadas contêm o SQL integral do incremento, com outras funções, tabelas e ACLs, e o relato de extração. O comando ou arquivo exato aplicado ficou sem evidência direta. Referência em `docs/sql/021_event_types_and_activities.sql:103`.

4. **Confirmado — ACL e proprietário nos estados observados.** As auxiliares têm `{postgres=X/postgres}` e as RPCs têm `{postgres=X/postgres,authenticated=X/postgres}` no piloto e no laboratório. As quatro pertencem a `postgres`. `has_function_privilege` confirmou EXECUTE efetivo de `authenticated` apenas nas RPCs e ausência para `anon` e `service_role` nas quatro. A substituição de uma função existente preserva proprietário e permissões. Conferir a existência prévia das assinaturas exatas antes de instalar. [Documentação do PostgreSQL](https://www.postgresql.org/docs/17/sql-createfunction.html)

5. **Não verificado integralmente — sequência histórica do ensaio.** Confirmei o estado corrigido no laboratório e executei diretamente `021_verify.sql` em transação somente leitura, com resultado `t|t|t|t`. O verificador cobre presença das RPCs, tabelas com RLS, segurança e privilégios das RPCs públicas. Corpos e ACL efetiva das auxiliares foram conferidos separadamente. T09/T18 cobrem contenção sem dependências conhecidas, T10c/T19c cobrem evidência histórica insuficiente e T10d/T19d cobrem referências por UUID quando as tabelas de modelos existem. Estado inicial, execução histórica dos casos, reversão e reaplicação ficaram sem transcript bruto para confirmação independente. Referências em `docs/sql/021_rehearsal_cases.sql:131` e `docs/sql/021_verify.sql:21`.

6. **Confirmado — proteção do vínculo com modelo de culto.** `pg_get_constraintdef` confirmou `service_templates_event_type_id_fkey` com `ON DELETE SET NULL` no piloto e no laboratório. A auxiliar reconhece o vínculo por UUID e igreja. A RPC retorna `23503` tanto quando encontra uso quanto quando falta prova de desuso. Sem exclusão física por essa RPC, a ação referencial fica sem evento que a dispare. T10d insere o modelo vinculado, exige o erro específico de uso e verifica que o tipo permanece cadastrado. A checagem de `service_templates.event_type_id` é indireta. Referências em `docs/sql/022_service_templates.sql:37` e `docs/sql/021_rehearsal_cases.sql:216`.

7. **Confirmado — alcance dos ajustes do laboratório.** Storage e a localização de `pgcrypto` viabilizam a montagem da cadeia. Os quatro corpos dispensam chamadas a ambos. As colunas de metadados atendem às fixtures de Auth. A autorização usa `auth.uid()` e a função de acesso, que verifica vínculo ativo, administração, onboarding e estado da conta. O laboratório lê `request.jwt.claim.sub`, configurado diretamente pelo ensaio. O piloto também lê o `sub` de `request.jwt.claims`. Os corpos de `has_church_settings_access` correspondem após desconsiderar a diferença de quebra de linha. Referências em `docs/sql/021_rehearsal_cases.sql:7` e `docs/sql/017_church_settings.sql:43`.

8. **Não verificado integralmente — reversão executada.** O relatório identifica as quatro definições de `80a159c`. Os corpos coincidem com o piloto e os cabeçalhos são compatíveis. Esse recorte restaura as quatro definições se o SQL efetivo corresponder ao baseline observado. A execução histórica e seu pós-check ficaram sem saída bruta. O `021_rollback.sql` remove funções e tabelas e deve ficar fora da operação da #91. Restaurar os corpos antigos reintroduz o comportamento que motivou a issue.

9. **Confirmado — segurança do delta.** As RPCs exigem `auth.uid()`, validam parâmetros e verificam administração na igreja antes da leitura do recibo. O alvo é filtrado por igreja. O replay busca recibo por usuário e `command_id`, exige igreja, ação e alvo compatíveis e valida `status = 'ok'` e `deleted` verdadeiro. Recibos incompatíveis seguem para `23505`. Os demais erros distinguem falta de autenticação (`28000`), entrada inválida (`22023`), falta de permissão (`42501`), alvo ausente (`P0002`) e contenção (`23503`). As referências da aplicação são qualificadas por esquema. O catálogo confirmou `SECURITY DEFINER`, `search_path` vazio e ausência de EXECUTE de `authenticated` nas auxiliares. Referências em `docs/sql/021_event_types_and_activities.sql:583` e `:1035`.

## Achados e divergências

| Prioridade | Evidência e impacto | Tratamento e verificação |
|---|---|---|
| Alta — impede liberar o passo 3.6 | O SQL exato de aplicação e reversão ficou sem inspeção direta. Usar o SQL integral ou o rollback do incremento por engano alteraria objetos fora da #91. | Apresentar os dois artefatos e conferir quatro substituições por artefato, assinaturas exatas, cabeçalhos e hashes. |
| Média — ensaio funcional sem comprovação direta | O fragmento depende da transação que o envolve. T10d/T19d são condicionais. O estado final e o código de saída relatado deixam em aberto a sequência histórica e a execução dos ramos de modelos. | Vincular comando e saída bruta com parada em erro, execução dos casos de modelos, encerramento por ROLLBACK e catálogo da reversão. Se o registro não tiver sido preservado, repetir o ensaio focal em ambiente autorizado. |
| Baixa — divergência documental confirmada | A issue cita `defcb58`, que corresponde apenas às auxiliares. O plano indica `021_rollback.sql` no passo 3.3, enquanto o relatório registra reversão focal por quatro definições de `80a159c`. | Registrar a origem correta por função e alinhar o passo 3.3 ao artefato focal de reversão. |

O laboratório usa PostgreSQL 17.12 na imagem `17.12.0.002`. O piloto informa 17.11. A leitura direta dos dois catálogos sustenta a comparação de ACL, proprietário, `search_path`, assinaturas, FK e colunas e tipos consultados das dependências focais. A diferença em `auth.uid()` delimita a evidência funcional do laboratório. A paridade focal basta para o parecer sobre o delta. Antes da instalação, deve ser reconfirmada no baseline vigente. O preflight em `tools/preflight-catalogo.js:58` é complementar e precisa de uma verificação explícita dos corpos.

## Condições para o passo 3.6

1. Inspecionar e fixar os artefatos exatos de aplicação e reversão, resolver a divergência do plano e vincular a evidência bruta do ensaio focal.
2. Imediatamente antes da operação, reconfirmar as quatro assinaturas existentes, hashes antigos, proprietário, propriedades de execução, ACL efetiva e dependências focais. Suspender a instalação se houver divergência nessa base.
3. Obter autorização expressa do responsável. Aplicar as quatro substituições em uma única transação. Conferir hashes novos, propriedades e permissões antes do COMMIT. Uma divergência exige ROLLBACK. Confirmar o estado após o commit em leitura independente.

## Limites

O parecer comprova o catálogo observado, o delta no Git e o resultado atual do verificador no laboratório. Permanecem sem comprovação ocorrência de perda de vínculos em dados reais, comportamento HTTP/PostgREST com JWT real e execução integral do ensaio histórico. A revisão foi feita somente por leitura. O registro na issue permanece pendente de autorização de publicação.
