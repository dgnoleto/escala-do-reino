# Publicação do front-end no piloto e retorno ao build anterior

> **NÃO USAR ainda.** Dois pontos estão abertos na [issue #202](https://github.com/dgnoleto/escala-do-reino/issues/202):
>
> 1. **Passo 1(c) da Seção 2:** se o disparo, a leitura ou a remoção do deploy automático ficar inconclusiva, nada exige parar ali. Um push nesse intervalo publica sem autorização.
> 2. **Seção 3:** as conferências também são satisfeitas por outro build do mesmo site. Falta provar que o site serve o build do retorno e falta uma checagem funcional com responsável.
>
> Este aviso só sai com a correção dos dois, revisão independente do Codex e aprovação do PO.

Procedimento vivo, e não registro histórico, extraído em 27/12/2026 dos procedimentos de deploy da [`030`](../sql/DEPLOY_PROCEDURE_030.md) e da [`031`](../sql/DEPLOY_PROCEDURE_031.md), que passaram a ser registro histórico (issue #199). O texto das Seções 2 e 3 foi movido sem mudança de conteúdo; só as referências entre seções foram ajustadas.

## 1. Aprovação, conferência e registro

- **Aprovação:** o PO aprova este arquivo em issue, nomeando o commit e o SHA-256 do conteúdo. Qualquer edição posterior exige nova aprovação.
- **Conferência:** antes de abrir a janela, o operador calcula o SHA-256 do arquivo no commit em uso e o compara com o aprovado. Se divergir, ou se não houver aprovação, a janela **não** começa. No Git Bash, a partir da raiz do repositório:

  ```bash
  git show HEAD:docs/operacao/PUBLICACAO-E-RETORNO-DO-FRONT.md | sha256sum
  ```

- **Registro:** o que for executado, inclusive o resultado dessa conferência, vai para um arquivo novo em `docs/historico/`. Nada se preenche aqui.
- **Sem proteção automática:** nenhum teste da suíte confere este arquivo. Se a conferência for pulada, nada detecta uma mudança não aprovada.

## 2. Publicação do front-end

- **Pré-condições:**
  - Ponto de retorno publicável criado: uma branch fixada no último build de produção conhecido. Em 27/12/2026 foi criada a branch `prod/rollback-7101b9a`, apontando para o commit `7101b9a2a4f794b4fda6bbd8af299b18fb932406` (merge do PR #136). No fluxo de publicação por reconstrução a partir do Git, que é o usado neste projeto, a publicação parte de uma branch e não de um commit avulso: sem uma branch assim, republicar esse estado exigiria reverter `main`. A branch fixa a referência do fonte; reproduzir o artefato publicado depende também da configuração de build usada.
- **Sequência:**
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
     - **Reprovada:** republicar o último build de produção conhecido a partir da branch `prod/rollback-7101b9a` (commit `7101b9a`) e confirmar que funciona (conforme a Seção 3). Não há restauração de banco nesta janela.
- **Critério de encerramento:** verificação funcional aprovada pela product owner. Se reprovada, republicar a partir da branch `prod/rollback-7101b9a` e confirmar (conforme a Seção 3, sem alteração nem volta de banco).

## 3. Retorno ao build anterior

**Falha ou reprovação na publicação do front-end:** republicar o último build de produção conhecido a partir da branch `prod/rollback-7101b9a`, fixada no commit `7101b9a2a4f794b4fda6bbd8af299b18fb932406`. **Antes de disparar**, conferir que a branch ainda aponta para esse SHA e que a configuração de build a ser usada é a mesma do site (node 22, vite, script `build`, saída `dist`, npm). A partir daí, aplicar integralmente a mesma sequência (a) a (f) do passo 1 da Seção 2, com o SHA esperado sendo o do commit acima: registrar antes o build e o bundle então publicados; disparar; ler e remover o deploy automático assim que o disparo retornar, qualquer que venha a ser o resultado do build; conferir o commit atribuído ao build concluído; e só dar o retorno por concluído depois da confirmação conjunta de que o deploy automático está em nulo, de que o bundle servido mudou em relação ao registrado antes e de que ele aponta para o projeto do piloto. Se o build do retorno falhar, se o commit divergir, ou se qualquer dessas confirmações não fechar, **parar** e registrar. **Não** há restauração de banco, porque a publicação do front-end não altera o banco.
