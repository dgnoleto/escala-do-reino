# Publicação do front-end no piloto e retorno ao build anterior

Procedimento vivo. Não contém campos a preencher nem commits fixos: os valores de cada publicação vão para o registro em `docs/historico/`.

**A ideia central:** cada publicação sai de uma branch `prod/…` própria, criada para um único commit e bloqueada contra alteração. Durante o build, a Hostinger religa o deploy automático **na branch publicada**. Como essa branch não pode mudar, um push ou merge em `main` não publica nada no piloto. O comportamento foi medido no TESTE em 28/12/2026: [registro do ensaio](../historico/2026-12-28-ensaio-publicacao-teste-202.md).

## 1. Aprovação, conferência e registro

- **Aprovação:** depois de revisão independente do Codex sem ressalva Média ou superior, o PO aprova este arquivo na issue #202, nomeando o commit e o SHA-256 do conteúdo. Qualquer edição posterior exige nova revisão e nova aprovação.
- **Conferência:** antes de abrir a janela, o operador calcula o SHA-256 no commit em uso e o compara com o aprovado. Se divergir, ou se não houver aprovação, a janela **não** começa. No Git Bash, a partir da raiz do repositório:

  ```bash
  git show HEAD:docs/operacao/PUBLICACAO-E-RETORNO-DO-FRONT.md | sha256sum
  ```

- **Registro:** o operador abre um arquivo novo em `docs/historico/` antes da janela e anota nele tudo o que este documento manda registrar.
- **Papéis:** o operador é o Claude (Claude Code), conforme a seção 2.9 do `AGENTS.md`. O PO autoriza cada publicação e cada retorno, e faz a verificação funcional.
- **O que a autorização cobre:** o PO nomeia o commit. A autorização inclui criar as branches `prod/…` da janela, disparar uma vez e remover o deploy automático, inclusive repetir a remoção. O retorno exige autorização própria, com o mesmo alcance.
- **Sem proteção automática:** nenhum teste confere este arquivo. Se a conferência for pulada, nada detecta.

**Site e operações.** Site: `plataformadoreino.com`, na Hostinger. Operações da API da Hostinger:

| Para | Operação |
| --- | --- |
| Ler, numa só resposta, o último build, o commit, a configuração, o log e o deploy automático | `hosting_get-deployment` |
| Disparar | `hosting_nodejs_start-build`, com `source_type` igual a `git` |
| Remover o deploy automático | `hosting_git_delete-auto-deployment-settings` |

## 2. Antes de abrir a janela

Se qualquer item falhar, **não abrir**. Não há exceção dentro deste procedimento: publicar com um item em falta exige outro plano, decidido pelo PO fora daqui.

1. **Autorização e revisão.** O PO autorizou esta publicação, e as mudanças que ela leva têm a revisão que a seção 3 do `AGENTS.md` exige.
2. **Bloqueio das branches.** A regra do GitHub que impede alterar, forçar ou apagar qualquer branch `prod/*` está ativa e sem exceções.
3. **Registro do que está no ar.** Anotar: identificador do build, commit, configuração do build e nome do arquivo principal (`index-….js`) que aparece no log. Conferir que a página inicial do site usa esse mesmo arquivo.
4. **Variáveis do site.** O PO confirma que as variáveis de ambiente do site não mudaram desde o build que está no ar, e ninguém as altera durante a janela. Se mudaram, o retorno não reproduziria o que está no ar.
5. **Banco do piloto.** Cada migração de `docs/sql/` a partir da `030`, presente no commit a publicar, tem registro de aplicação e de verificação aprovada **no piloto** em `docs/historico/`. A base anterior à `030` é a comparação entre teste e piloto de 12/12/2026 (commit `9287f74`, issues #124 e #86); a `029` segue na #166.
6. **Branch da publicação.** Criar no `origin` a branch `prod/<7 primeiros caracteres do commit>`, apontando para o commit autorizado, e conferir o apontamento.
7. **Branch do retorno.** Conferir que existe uma branch `prod/…` apontando para o commit anotado no item 3. Se não existir, criá-la da mesma forma. O retorno é sempre para o build que estava no ar, e a regra do item 5 vale também para ele.

## 3. Publicação

1. **Conferir a entrada**, imediatamente antes de disparar. Vale para a publicação e para o retorno:
   - o último build da API está terminado, e o identificador dele fica anotado;
   - nenhum outro build está pendente ou em execução. A API só mostra o último build, então o PO confere o histórico de implantações do site no painel da Hostinger, e o registro guarda o horário e o que o painel mostrou;
   - o deploy automático está nulo;
   - o bloqueio de `prod/*` está ativo;
   - as variáveis do site continuam as mesmas, confirmado pelo PO;
   - ninguém mais vai disparar build neste site durante a janela, nem pelo painel, confirmado pelo PO.

   Se qualquer ponto falhar, ou se houver dúvida sobre outro build pendente, não disparar e chamar o PO.
2. **Disparar uma única vez**, a partir da branch da publicação e com a configuração de build anotada na Seção 2. A resposta traz o identificador do build deste disparo.
3. **Se o disparo der erro ou ficar dois minutos sem resposta, não disparar de novo.** Ler o último build. Se o identificador for diferente do anotado no item 1 e a branch for a da publicação, é o build deste disparo. Caso contrário, repetir a leitura depois de cinco minutos. Se ele ainda não aparecer, chamar o PO e manter a janela aberta: um build atrasado só pode publicar o commit autorizado, mas ainda religa o deploy automático.
4. **Acompanhar o build até terminar.** Se falhar, ou se o commit não for o autorizado, fazer o item 5, parar e chamar o PO.
5. **Remover o deploy automático depois que o build terminar**, e não antes: ele é religado durante o build, e uma remoção antecipada seria desfeita. Ler de novo e confirmar que está nulo. Se não for possível confirmar, chamar o PO, que o desliga no painel da Hostinger.
6. **Provar o que está no ar.** Numa mesma conferência:
   - o último build do site é o que foi acompanhado;
   - o arquivo principal que a página inicial usa tem **exatamente o mesmo nome** que aparece no log desse build;
   - o endereço do Supabase dentro desse arquivo é o do projeto do piloto;
   - o deploy automático está nulo.

   O nome do arquivo é derivado do conteúdo, então nome igual liga o que está no ar ao build acompanhado. Se qualquer ponto não fechar, parar e chamar o PO.
7. **Verificação funcional pelo PO**, com a própria conta: entrar, abrir a lista de membros, abrir a programação e usar cada função nova desta publicação. O operador não executa este passo.
8. **Decisão do PO, registrada:** aprovada, a janela encerra; reprovada, seguir a Seção 4.

**A janela só encerra** com o build deste disparo terminado e o deploy automático lido como nulo depois disso.

## 4. Retorno ao build anterior

Usar quando a publicação for reprovada ou quando o PO decidir voltar. Não altera o banco.

1. Conferir que a branch do retorno aponta para o commit anotado no item 3 da Seção 2.
2. Seguir os itens 1 a 6 da Seção 3, com a branch e o commit do retorno.
3. Conferir também que o arquivo principal tem **exatamente o mesmo nome** anotado no item 3 da Seção 2. Se for diferente, o site não voltou ao mesmo conteúdo: parar e chamar o PO.
4. **Verificação funcional pelo PO**, com a própria conta: entrar, abrir a lista de membros, abrir a programação e confirmar que o problema que motivou o retorno sumiu. O retorno só está concluído com essa aprovação registrada.
