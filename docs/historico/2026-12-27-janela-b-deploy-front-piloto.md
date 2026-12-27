# Janela B — publicação do front-end no PILOTO (27/12/2026)

- **Alvo:** site `plataformadoreino.com` (vhost principal), hospedado na Hostinger, falando com o projeto Supabase do piloto (`jvpctgqudvjealzileib`).
- **Pré-condição:** as duas Janelas A aprovadas no mesmo dia, registradas em [`2026-12-27-janela-a-030-031-piloto.md`](2026-12-27-janela-a-030-031-piloto.md).
- **Autorização:** expressa e por ação, registrada no canal de orquestração.

## 1. Estado antes

| Item | Valor |
| --- | --- |
| Build publicado | `01a252dc-e47c-7167-a589-da1eee7e3cbe`, criado em 07/12/2026 23:35 UTC |
| Commit publicado | `7101b9a2a4f794b4fda6bbd8af299b18fb932406` (merge do PR #136) |
| Bundle | `/assets/index-B7ujVV1g.js` |
| Deploy automático por push | não configurado (`gitAutoDeployment` nulo) |

Leitura feita pela API da Hostinger. O front publicado não continha as chamadas `add_church_liturgy_leader`, `list_church_liturgy_leaders`, `remove_church_liturgy_leader` nem `update_church_member_admin`, confirmando que era anterior à `030` e à `031`, ainda que o PR #165 já estivesse em `main` desde 24/12. A ordem prevista pelos procedimentos — banco primeiro, front depois — foi portanto preservada.

## 2. Ponto de retorno criado antes de publicar

Os procedimentos mandavam, em caso de reprovação, "reimplantar o último build de produção conhecido (commit `7101b9a`)". Essa instrução não era executável como estava: a publicação parte de uma branch, e nenhuma branch apontava para esse commit — `7101b9a` é o commit de merge do PR #136, e a branch de origem daquele PR aponta para antes do merge.

Antes de publicar foi criada e enviada a branch `prod/rollback-7101b9a`, fixada em `7101b9a2a4f794b4fda6bbd8af299b18fb932406`, sem alterar `main`. Com ela, republicar o estado anterior é uma operação equivalente à de ida.

## 3. Publicação

| Item | Valor |
| --- | --- |
| Build | `01a2b814-6731-72cc-a2cf-6e01498c226f`, estado `completed` |
| Commit | `429393f445f94e28916b8a37aa57ed1d140f3881` (merge do PR #189) |
| Início e fim | 27/12/2026 15:17:54 UTC a 15:18:07 UTC |
| Bundle publicado | `/assets/index-B51Um2ai.js`, `last-modified` 27/12/2026 15:18:05 UTC |
| Configuração de build | node 22, vite, script `build`, saída `dist`, npm, runtime node |

Conferência da publicação, por leitura do bundle servido em produção: as quatro chamadas ausentes antes (`add_church_liturgy_leader`, `list_church_liturgy_leaders`, `remove_church_liturgy_leader`, `update_church_member_admin`) passaram a estar presentes, e a URL do Supabase no bundle resolve para `jvpctgqudvjealzileib`. Os valores das variáveis de ambiente não podem ser lidos pela API, que os devolve mascarados; a conferência do alvo foi feita sobre o bundle publicado, não sobre a variável.

### Reativação indevida do deploy automático, e correção

A operação usada para disparar o build **reativou o deploy automático por push**, que estava desativado antes dela: `gitAutoDeployment` passou de nulo para habilitado na branch `main`. Isso contraria a regra de governança do projeto, pela qual cada publicação exige autorização expressa por ação, e não era o efeito previsto quando a operação foi escolhida.

A configuração foi removida logo em seguida, com autorização do PO, e `gitAutoDeployment` voltou a ser nulo. A remoção não altera o conteúdo publicado: foi conferido depois dela que o site continuava servindo o mesmo bundle `/assets/index-B51Um2ai.js`, com a mesma data de publicação e apontando para o piloto.

## 4. Verificação funcional pela product owner

Executada pela product owner com a própria conta, em `plataformadoreino.com`. O agente não executou nenhum passo desta seção.

| Item | Resultado |
| --- | --- |
| Cadastrar membro na lista de líderes de liturgia | aprovado |
| Listar a lista e conferir o membro | aprovado |
| Criar edição de culto com esse líder | aprovado |
| Criar edição de culto com membro ativo fora da lista | **cobertura parcial** (ver limites) |
| Remover o membro da lista | aprovado |
| Editar o nome de um membro como administrador | aprovado |

Confirmação por leitura do banco do piloto, feita após a verificação: `app_private.church_liturgy_leaders` com 1 linha em status `inactive` (cadastro seguido de remoção, que é lógica e não exclusão); a edição de culto criada presente, com líder designado; o membro renomeado presente; 4 recibos em `app_private.command_receipts` na hora da verificação, indicando que as RPCs gravaram recibo de comando.

A tela de membros do Ministério Shallom exibiu 5 membros enquanto o banco tem 7 membros ativos. A diferença não é defeito: os 7 estão distribuídos em três igrejas, e o Ministério Shallom tem exatamente 5. O isolamento por igreja funcionou na leitura.

## 5. Limites deste registro

- O item de criar edição de culto com membro fora da lista teve **cobertura parcial**. No piloto foi verificado o filtro do front: com a lista vazia, o seletor de líder não oferece nenhum membro, de modo que a situação não é alcançável pela navegação normal. A **recusa do servidor** (`P0020` na função legada e `23503` na edição) **não foi exercitada no piloto**; ela foi verificada no ambiente de teste em 23/12/2026, conforme registrado no comentário de fechamento da issue #147. Reproduzi-la no piloto exigiria a corrida entre abrir o formulário com o líder na lista e salvá-lo depois da remoção.
- A conferência da publicação cobre o bundle servido e o projeto Supabase que ele referencia. Não cobre o conteúdo das variáveis de ambiente guardadas no painel, que a API devolve mascaradas.
- Este registro não afirma nada sobre a `029`, que segue fora de escopo e tratada na issue #166.
