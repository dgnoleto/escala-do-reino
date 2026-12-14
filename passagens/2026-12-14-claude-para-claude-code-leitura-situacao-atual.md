# Passagem: leitura da situação atual do projeto (somente leitura)

AGENTE RESPONSÁVEL: Claude Code
Se você não for esse agente, PARE e reporte; não execute nenhum passo.

Autor: Claude (app, sessão do projeto "Escala do reino"), 14/12/2026, 20:45 (America/Sao_Paulo)
Status: aberta
Issue / PR relacionados: #147, #150 (PRs #154, #155, #158, #159)

## 1. Pedido ao destinatário
Fazer uma leitura da situação atual do projeto e das passagens, sem alterar nada. Ao final, apresentar um relatório com o estado de cada item abaixo e uma proposta de próximos passos, sem executar nenhum deles.

## 2. Contexto mínimo
- Registro de 13/12/2026: migrações 030 e 031 em main (PRs #154 e #155), produção sem mudança, janela de migrações em 26/12 (10:30) e janela de front em 28/12 (19:00).
- Passagem de 14/12 sobre o quadro da Sprint 5: o Antigravity confirmou que #147 e #150 estavam com os PRs mergeados e alterou o status no Project 2 para Concluído. Resposta registrada pelo PR #159, já mesclado na main.
- Issue #157 (criação da pasta passagens/) fechada como concluída.
- Issues #147 e #150 continuam abertas no GitHub. Não serão fechadas agora.

## 3. O que foi feito
- [VERIFICADO] Merge do PR #158 (pasta passagens/) em main, commit fafccef.
- [VERIFICADO] Merge do PR #159 (resposta da passagem de teste) em main, commit 1656255.
- [DECLARADO] Alteração do status de #147 e #150 para Concluído no Project 2, feita pelo Antigravity.
- [NÃO VERIFICADO] Conteúdo e estado atual do Project 2 após as alterações. Confira.

## 4. Itens a ler (somente leitura)
a) Estado de #147 e #150 no GitHub (abertas ou fechadas) e do status de cada uma no Project 2.
b) Estado dos PRs #154, #155, #158 e #159.
c) Conteúdo de passagens/README.md na main: passagens ativas e encerradas.
d) Pendências da seção 5 do registro de 13/12, para cada uma: se já foi feita, se está pendente, e quem precisa agir.
   1. Hashes de catálogo do piloto, a recalcular antes de 26/12.
   2. Ensaio de run_030.sql e run_031.sql em Postgres descartável.
   3. Sessões ativas no piloto antes de 26/12.
   4. Conferência de current_user e search_path na conexão do operador.
e) Pendências da seção 6 do registro: worktrees com alterações não publicadas, stash@{0}, comentário da #156 e configuração do Hostinger.

## 5. Autorizações concedidas
- Somente leitura: git show, git log, git status, leitura de arquivos, consulta ao GitHub (gh issue view, gh pr view, gh pr list) e leitura do Project 2.
- Se precisar atualizar a referência remota, use git fetch origin main. Se o SSL falhar, use a mesma opção temporária -c http.sslBackend=openssl, sem alterar configuração.
- Não autorizado: qualquer escrita, commit, push, merge, fechamento de issue, comentário, alteração de Project, deploy, e acesso à base piloto ou à base de teste.

## 6. Pendências e riscos
- Não confie apenas nesta passagem. Ela é ponto de entrada, não prova. Confira o estado real antes de afirmar qualquer coisa.
- Se houver conflito entre a passagem e o registro de 13/12, aponte o conflito no relatório e não resolva sozinho.
- O checkout em D:\Github\escala-do-reino está na branch fix/issue-85-elegibilidade-criar-igreja, com alterações não commitadas e stash@{0}. Não troque de branch nem faça pull nesse checkout. Use git show origin/main ou uma worktree própria.

## 7. Não fazer
- Não acessar a base piloto (jvpctgqudvjealzileib) nem a base de teste (yshmtmjqwwsjrclhaqaf).
- Não usar nem registrar credenciais, tokens ou referências de projetos Supabase.
- Não executar SQL, migrações ou scripts de banco.
- Não rodar npm test (issue #69).
- Não rodar git worktree prune, não tocar em stash@{0} nem em .git/objects/maintenance.lock.

## 8. Resposta do destinatário
Preencher ao terminar, no próprio arquivo, ou no relatório que você enviar ao chat: estado de cada item da seção 4, conflitos encontrados e próximos passos propostos, sem execução.
