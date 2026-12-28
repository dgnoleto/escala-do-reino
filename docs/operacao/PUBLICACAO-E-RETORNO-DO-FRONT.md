# Publicação do front-end no piloto e retorno ao build anterior

Procedimento vivo. Não contém campos a preencher nem commits fixos: os valores de cada publicação vão para o registro em `docs/historico/`.

**A ideia central:** cada publicação sai de uma branch própria, criada para um único commit e que não recebe mais nada. Disparar a publicação religa o deploy automático **na branch publicada**. Como essa branch não muda, um push ou merge em `main` não publica nada no piloto.

## 1. Aprovação, conferência e registro

- **Aprovação:** depois de revisão independente do Codex sem ressalva Média ou superior, o PO aprova este arquivo na issue #202, nomeando o commit e o SHA-256 do conteúdo. Qualquer edição posterior exige nova revisão e nova aprovação.
- **Conferência:** antes de abrir a janela, o operador calcula o SHA-256 no commit em uso e o compara com o aprovado. Se divergir, ou se não houver aprovação, a janela **não** começa. No Git Bash, a partir da raiz do repositório:

  ```bash
  git show HEAD:docs/operacao/PUBLICACAO-E-RETORNO-DO-FRONT.md | sha256sum
  ```

- **Registro:** o operador abre um arquivo novo em `docs/historico/` antes da janela e anota nele tudo o que este documento manda registrar.
- **Papéis:** o operador é o Claude (Claude Code), conforme a seção 2.9 do `AGENTS.md`. O PO autoriza cada publicação e cada retorno, e faz a verificação funcional.
- **Sem proteção automática:** nenhum teste confere este arquivo. Se a conferência for pulada, nada detecta.

**Site e operações.** Site: `plataformadoreino.com`, na Hostinger. Operações da API da Hostinger:

| Para | Operação |
| --- | --- |
| Ler, numa só resposta, o último build, o commit, a configuração, o log e o deploy automático | `hosting_get-deployment` |
| Disparar | `hosting_nodejs_start-build`, com `source_type` igual a `git` |
| Remover o deploy automático | `hosting_git_delete-auto-deployment-settings` |

## 2. Antes de disparar

Se qualquer item falhar, **não disparar**.

1. **Autorização e revisão.** O PO autorizou esta publicação, nomeando o commit, e as mudanças que ela leva têm a revisão que a seção 3 do `AGENTS.md` exige.
2. **Registro do que está no ar.** Ler o estado atual e anotar: identificador do build, commit, configuração do build, nome do arquivo principal (`index-….js`) que aparece no log e deploy automático, que deve estar nulo. Conferir que a página inicial do site usa esse mesmo arquivo.
3. **Banco do piloto.** Cada migração de `docs/sql/` a partir da `030`, presente no commit a publicar, tem registro de aplicação e de verificação aprovada **no piloto** em `docs/historico/`. Se faltar alguma, o PO decide se publica assim mesmo, e o registro diz qual falta e o que não vai funcionar.
4. **Branch da publicação.** Criar no `origin` a branch `prod/<7 primeiros caracteres do commit>`, apontando para o commit autorizado, e conferir o apontamento. Depois disso ela não recebe push nem merge.
5. **Branch do retorno.** Conferir que existe uma branch `prod/…` apontando para o commit anotado no item 2. Se não existir, criá-la da mesma forma. O retorno é sempre para o build que estava no ar, e a regra do item 3 vale também para ele.

A autorização do PO para a publicação inclui a criação dessas duas branches.

## 3. Publicação

1. **Disparar uma única vez**, a partir da branch da publicação e com a mesma configuração de build anotada na Seção 2.
2. **Remover o deploy automático** logo em seguida, sem esperar o build, mesmo que o disparo tenha dado erro. Ler de novo e confirmar que está nulo. Se não for possível confirmar, chamar o PO na hora, que o desliga no painel da Hostinger. A janela não encerra antes disso.
3. **Se o disparo der erro ou ficar dois minutos sem resposta, não disparar de novo.** Ler o último build. Se o identificador for diferente do anotado na Seção 2 e o commit for o autorizado, é o build deste disparo: seguir com ele. Caso contrário, repetir a leitura depois de cinco minutos. Se continuar sem o build esperado, parar e chamar o PO.
4. **Acompanhar o build até concluir.** Se falhar, ou se o commit não for o autorizado, parar e chamar o PO.
5. **Provar o que está no ar.** Numa mesma conferência:
   - o último build do site é o que foi acompanhado;
   - o arquivo principal que a página inicial usa tem **exatamente o mesmo nome** que aparece no log desse build;
   - o endereço do Supabase dentro desse arquivo é o do projeto do piloto;
   - o deploy automático está nulo.

   O nome do arquivo é derivado do conteúdo, então nome igual liga o que está no ar ao build acompanhado. Se a página ainda usar o arquivo antigo, repetir a leitura depois de cinco minutos. Se qualquer ponto continuar sem fechar, parar e chamar o PO.
6. **Verificação funcional pelo PO**, com a própria conta: entrar, abrir a lista de membros, abrir a programação e usar cada função nova desta publicação. O operador não executa este passo.
7. **Decisão do PO, registrada:** aprovada, a janela encerra; reprovada, seguir a Seção 4.

## 4. Retorno ao build anterior

Usar quando a publicação for reprovada ou quando o PO decidir voltar, sempre com autorização do PO para essa ação. Não altera o banco.

1. Conferir que a branch do retorno ainda aponta para o commit anotado no item 2 da Seção 2.
2. Seguir os itens 1 a 5 da Seção 3, usando a branch e o commit do retorno e, como referência do item 3, o identificador do build que está no ar agora.
3. Conferir também que o arquivo principal tem **exatamente o mesmo nome** anotado no item 2 da Seção 2. Se for diferente, o site não voltou ao mesmo conteúdo: parar e chamar o PO.
4. **Verificação funcional pelo PO**, com a própria conta: entrar, abrir a lista de membros, abrir a programação e confirmar que o problema que motivou o retorno sumiu. O retorno só está concluído com essa aprovação registrada.
