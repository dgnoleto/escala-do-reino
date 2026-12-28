# Publicação do front-end no piloto e retorno ao build anterior

Procedimento vivo. Não contém campos a preencher nem commits fixos: os valores de cada publicação vão para o registro em `docs/historico/`.

## 1. Aprovação, conferência e registro

- **Aprovação:** o PO aprova este arquivo na issue #202, nomeando o commit e o SHA-256 do conteúdo. Qualquer edição posterior exige nova aprovação.
- **Conferência:** antes de abrir a janela, o operador calcula o SHA-256 no commit em uso e o compara com o aprovado. Se divergir, ou se não houver aprovação, a janela **não** começa. No Git Bash, a partir da raiz do repositório:

  ```bash
  git show HEAD:docs/operacao/PUBLICACAO-E-RETORNO-DO-FRONT.md | sha256sum
  ```

- **Registro:** o operador abre um arquivo novo em `docs/historico/` antes da janela e anota nele tudo o que este documento manda registrar.
- **Sem proteção automática:** nenhum teste confere este arquivo. Se a conferência for pulada, nada detecta.

**Papéis:** o operador é o Claude (Claude Code), conforme a seção 2.9 do `AGENTS.md`. O PO autoriza cada publicação e faz a verificação funcional.

## 2. Antes de disparar

Se qualquer item falhar, **não disparar**.

1. **Há o que publicar.** O front do commit a publicar é diferente do que está no ar.
2. **O banco do piloto atende o front.** Toda função de banco que o código do commit a publicar chama existe no piloto, e toda migração de que ele depende está aplicada e verificada. O operador lista as chamadas `rpc(...)` em `src/` nesse commit e confere no catálogo do piloto, por leitura autorizada.
3. **Registro do que está no ar**, por leitura: identificador do build, commit, nome do arquivo principal servido (`/assets/index-….js`) e estado do deploy automático, que deve ser nulo.
4. **Ponto de retorno pronto.** A branch `prod/rollback-<7 primeiros caracteres do commit>` existe no `origin` e aponta para o commit registrado no item 3. É sempre o build que está no ar, e não um commit antigo. Se a branch não existir, criá-la exige autorização do PO.
5. **O retorno ainda serve.** O item 2 também vale para o commit do ponto de retorno. Se houver função ausente, o PO decide antes de abrir a janela se aceita voltar com essa limitação, e a decisão vai para o registro.
6. **Pushes e merges suspensos.** O PO confirma que ninguém fará push nem merge no repositório até o operador avisar o fim da suspensão. O PO fica disponível durante toda a janela.

## 3. Publicação

Partir do princípio de que **disparar a publicação religa o deploy automático**. Foi o que ocorreu em 27/12/2026. A suspensão de pushes protege esse intervalo.

1. **Disparar uma única vez**, com a branch e o commit autorizados. Anotar o horário.
2. **Logo em seguida, sem esperar o build**, ler o estado do deploy automático, removê-lo se estiver ativo e ler de novo para confirmar que está nulo. Isso vale mesmo que o disparo tenha dado erro ou ficado sem resposta.
3. **Se o deploy automático não puder ser confirmado como nulo**, por erro, falta de resposta ou leitura contraditória: **parar e chamar o PO na hora**, sem esperar o build. O PO desliga o deploy automático no painel da Hostinger. A suspensão de pushes continua até uma leitura mostrar nulo.
4. **Se a resposta do disparo for ambígua, não disparar de novo.** Consultar a lista de builds e procurar um build criado depois do horário anotado:
   - se houver exatamente um, com o commit esperado, seguir com ele;
   - se não houver nenhum, houver mais de um ou o commit for outro, parar e chamar o PO.
5. **Acompanhar o build até o fim.** Ele precisa concluir com o commit esperado. Se falhar ou divergir, parar e chamar o PO.
6. **Provar o que está no ar.** Numa mesma conferência, por leitura nova:
   - o build acompanhado é o mais recente concluído do site;
   - o arquivo principal servido é diferente do registrado antes, e o `last-modified` dele é posterior ao disparo;
   - o endereço do Supabase dentro desse arquivo é o do projeto do piloto;
   - o deploy automático está nulo.

   Se qualquer ponto não fechar, parar e chamar o PO.
7. **Encerrar a suspensão de pushes**, só depois de o deploy automático estar confirmado como nulo.
8. **Verificação funcional pelo PO**, com a própria conta: entrar, abrir a lista de membros, abrir a programação e usar cada função nova desta publicação. O operador não executa este passo.
9. **Decisão do PO, registrada:** aprovada, a janela encerra; reprovada, seguir a Seção 4.

Registrar o nome do arquivo principal servido ao fim da publicação. É ele que prova um retorno futuro a este build.

## 4. Retorno ao build anterior

Usar quando a publicação for reprovada ou quando o PO decidir voltar. Exige autorização do PO para essa ação. Não altera o banco.

1. Conferir que a branch de retorno ainda aponta para o commit registrado no item 3 da Seção 2 e que a configuração de build do site não mudou desde aquele build. Suspender pushes e merges outra vez.
2. Seguir os itens 1 a 5 da Seção 3, com o commit do ponto de retorno.
3. **Provar o retorno:** o arquivo principal servido tem **exatamente o mesmo nome** registrado para o build anterior. O nome é derivado do conteúdo, então nome igual indica o mesmo front. Confirmar também que o endereço do Supabase é o do piloto e que o deploy automático está nulo.
4. **Se o nome for diferente**, o retorno **não** está provado: chamar o PO e registrar a diferença. Não disparar outra vez sem nova autorização.
5. Encerrar a suspensão de pushes, só com o deploy automático confirmado como nulo.
6. **Verificação funcional pelo PO**, com a própria conta: entrar, abrir a lista de membros, abrir a programação e confirmar que o problema que motivou o retorno sumiu. O retorno só está concluído com essa aprovação registrada.
