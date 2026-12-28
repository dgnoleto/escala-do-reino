# Aplicação das migrações 032 a 035 no piloto

Instrução sem campos a preencher, conforme as seções 3.2 e 3.3 do [`README.md`](README.md). O que for executado vai para um registro novo em `docs/historico/`.

**O que entra**, tudo em funções do banco; nenhuma tabela e nenhum dado mudam na aplicação:

| Migração | Efeito para quem usa | Issue |
| --- | --- | --- |
| `032` | Reenvio de um comando de administrador passa a conferir de novo se a pessoa ainda é administradora | #148 |
| `033` | "Excluir função" e "Inativar função" passam a funcionar | #152 |
| `034` | Escalar alguém sem escolher uma atividade deixa de falhar | #178 |
| `035` | Modelos de culto recusam tipo de evento ou atividade de outra igreja | #170 |

As quatro mexem em funções diferentes e não dependem umas das outras.

**O site que está no ar (`429393f`) já chama as funções da `033`.** Antes da janela, excluir e inativar função falham, e escalar sem atividade também. As demais ações usam assinaturas que não mudam. Depois da janela, o esperado é que as três passem a funcionar, sem publicar o site. A Seção 4 confirma isso na tela.

**Uma só conferência.** [`conferencia_032_035.sql`](conferencia_032_035.sql) é somente leitura e compara por igualdade as dez funções, com assinatura e permissões, e as três auxiliares e 19 tabelas de que elas dependem. Também confere que os papéis da API não têm acesso direto às tabelas. O que fica de fora está no cabeçalho dela. Roda antes e depois. Ela substitui, nesta janela, o `verify` por trechos e o par manifesto e comparador da `030` e da `031`.

## 1. Antes da janela

Se qualquer item falhar, a janela não começa.

1. O Codex revisou este arquivo, a conferência e as quatro migrações, sem ressalva Média ou superior.
2. O PO aprovou este arquivo em issue, com caminho, commit e SHA-256, e autorizou a janela nomeando o operador, o commit e o horário. A autorização cobre as leituras, o dump e a aplicação das quatro migrações.
3. O horário fica fora do domingo das 18h às 21h, que é o período de uso do app.
4. O registro da janela está aberto em `docs/historico/`, ainda sem commit e fora do checkout usado na aplicação. Ele recebe tudo o que vem a seguir.
5. O operador está na raiz de um checkout do commit autorizado, com a árvore limpa, e o SHA-256 confere com o aprovado:

   ```bash
   git status --short
   git rev-parse HEAD
   git show HEAD:docs/sql/DEPLOY_PROCEDURE_032_035.md | sha256sum
   ```

6. `psql` e `pg_dump` são da versão 17. A conexão é a direta do piloto (`db.jvpctgqudvjealzileib.supabase.co`, porta `5432`), sem pooler e sem o editor SQL do Supabase. Onde aparece `<conexão>`, usar a conexão sem gravar a senha em arquivo nem no registro.
7. Ninguém mais altera o banco do piloto durante a janela.

## 2. Aplicação

No PowerShell, um comando por vez. Cada linha `psql` abre uma sessão nova, como exige a seção 3.2 do README: não aplicar de dentro de um `psql` já aberto. Depois de cada `psql` e do `pg_dump`, conferir `$LASTEXITCODE`: tem de ser `0`.

1. Fixar a codificação:

   ```powershell
   $env:PGCLIENTENCODING = 'UTF8'
   ```

2. Fazer o dump, fora do repositório, e anotar tamanho e SHA-256:

   ```powershell
   pg_dump "<conexão>" -Fc -f "<pasta fora do repositório>\piloto-antes-032-035.dump"
   Get-FileHash "<pasta fora do repositório>\piloto-antes-032-035.dump" -Algorithm SHA256
   ```

3. Conferir o ponto de partida. Exigir `CONFERENCIA 032-035 (antes) APROVADA: 36 de 36 itens`:

   ```powershell
   psql -X "<conexão>" -v ON_ERROR_STOP=1 -v momento=antes -f docs/sql/conferencia_032_035.sql
   ```

4. Aplicar, uma por vez e nesta ordem. Só passar para a próxima com `COMMIT` na saída e código `0`:

   ```powershell
   psql -X "<conexão>" -f docs/sql/run_032.sql
   psql -X "<conexão>" -f docs/sql/run_033.sql
   psql -X "<conexão>" -f docs/sql/run_034.sql
   psql -X "<conexão>" -f docs/sql/run_035.sql
   ```

5. Conferir o resultado. Exigir `CONFERENCIA 032-035 (depois) APROVADA: 36 de 36 itens`:

   ```powershell
   psql -X "<conexão>" -v ON_ERROR_STOP=1 -v momento=depois -f docs/sql/conferencia_032_035.sql
   ```

## 3. Se algo falhar

**Parar, não repetir o comando e chamar o PO.** Registrar a saída completa.

- **Na conferência de antes:** nada foi alterado. O piloto está diferente do esperado, e a causa precisa ser entendida antes de nova janela.
- **Em uma migração, com erro de SQL informado pelo servidor e sem `COMMIT` na saída:** a transação foi desfeita, e essa migração não deixou efeito. As anteriores continuam aplicadas.
- **Em uma migração, com queda de conexão ou qualquer saída sem `COMMIT` e sem erro de SQL:** o resultado é desconhecido, mesmo que o `psql` mostre um erro de conexão. O servidor pode ter gravado antes da queda. Reconectar só para rodar a conferência de depois, que lista função por função o que difere.
- **Na conferência de depois:** ela lista cada item divergente.

Nos três últimos casos, só se retoma depois do diagnóstico e com nova decisão do PO. A correção é para frente.

O dump é seguro extra. Restaurá-lo apagaria o que foi gravado depois dele, então não faz parte deste procedimento.

## 4. Verificação funcional

Feita pelo PO, com a própria conta de administrador, em `plataformadoreino.com`:

1. Criar uma função técnica de teste em uma equipe e excluí-la.
2. Criar outra, inativá-la e conferir que ela sai das opções de escala.
3. Criar um modelo de culto de teste com tipo de evento e atividade da própria igreja, editá-lo e abri-lo de novo.
4. Escalar alguém em um evento de teste sem escolher atividade, se a tela oferecer essa opção.

O registro diz quais itens foram feitos. O reenvio de comando da `032` e a recusa, pela `035`, de item de outra igreja não são exercitados por este roteiro: a conferência de depois comprova que as funções foram instaladas, e o registro anota esses dois comportamentos como sem verificação funcional na janela.

## 5. Encerramento

A janela encerra com a conferência de depois aprovada e a decisão do PO registrada sobre a verificação funcional. O registro traz operador, horários, commit, SHA-256 conferidos, dump, saídas dos comandos e o que não foi verificado. É ele que cumpre o item "Banco do piloto" do [procedimento de publicação do front](../operacao/PUBLICACAO-E-RETORNO-DO-FRONT.md).
