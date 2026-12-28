# Aplicação das migrações 032 a 035 no piloto

Instrução sem campos a preencher, conforme a seção 3.3 do [`README.md`](README.md). O que for executado vai para um arquivo novo em `docs/historico/`.

**O que entra**, tudo em funções do banco; nenhuma tabela e nenhum dado mudam na aplicação:

| Migração | Efeito para quem usa | Issue |
| --- | --- | --- |
| `032` | Reenvio de um comando de administrador passa a conferir de novo se a pessoa ainda é administradora | #148 |
| `033` | "Excluir função" e "Inativar função" passam a funcionar | #152 |
| `034` | Escalar alguém sem escolher uma atividade deixa de falhar | #178 |
| `035` | Modelos de culto recusam tipo de evento ou atividade de outra igreja | #170 |

As quatro mexem em funções diferentes e não dependem umas das outras. O front que está no ar já é compatível com o antes e com o depois.

**Uma só conferência.** [`conferencia_032_035.sql`](conferencia_032_035.sql) é somente leitura e compara por igualdade as dez funções, as três auxiliares e as 19 tabelas de que elas dependem com o que foi lido no TESTE. Roda antes e depois. Ela substitui, nesta janela, o `verify` por trechos e o par manifesto e comparador da `030` e da `031`.

## 1. Antes da janela

Se qualquer item falhar, a janela não começa.

1. O Codex revisou este arquivo, a conferência e as quatro migrações, sem ressalva Média ou superior.
2. O PO aprovou este arquivo em issue, com caminho, commit e SHA-256, e autorizou a janela nomeando o operador, o commit e o horário. A autorização cobre as leituras, o dump e a aplicação das quatro migrações.
3. O horário fica fora do domingo das 18h às 21h, que é o período de uso do app.
4. O operador está na raiz de um checkout do commit autorizado, com a árvore limpa, e o SHA-256 confere com o aprovado:

   ```bash
   git status --short
   git rev-parse HEAD
   git show HEAD:docs/sql/DEPLOY_PROCEDURE_032_035.md | sha256sum
   ```

5. `psql` e `pg_dump` são da versão 17. A conexão é a direta do piloto (`db.jvpctgqudvjealzileib.supabase.co`, porta `5432`), sem pooler e sem o editor SQL do Supabase. Onde aparece `<conexão>`, usar a conexão sem gravar a senha em arquivo nem no registro.
6. Ninguém mais altera o banco do piloto durante a janela.

## 2. Aplicação

No PowerShell, em uma só janela de terminal. Depois de cada comando, conferir `$LASTEXITCODE`: tem de ser `0`.

1. Fixar a codificação:

   ```powershell
   $env:PGCLIENTENCODING = 'UTF8'
   ```

2. Fazer o dump, fora do repositório, e anotar tamanho e SHA-256:

   ```powershell
   pg_dump "<conexão>" -Fc -f "<pasta fora do repositório>\piloto-antes-032-035.dump"
   Get-FileHash "<pasta fora do repositório>\piloto-antes-032-035.dump" -Algorithm SHA256
   ```

3. Conferir o ponto de partida. Exigir `CONFERENCIA 032-035 (antes) APROVADA: 32 de 32 objetos`:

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

5. Conferir o resultado. Exigir `CONFERENCIA 032-035 (depois) APROVADA: 32 de 32 objetos`:

   ```powershell
   psql -X "<conexão>" -v ON_ERROR_STOP=1 -v momento=depois -f docs/sql/conferencia_032_035.sql
   ```

## 3. Se algo falhar

**Parar, não repetir o comando e chamar o PO.** Registrar a saída completa.

- **Na conferência de antes:** nada foi alterado. O piloto está diferente do esperado, e a causa precisa ser entendida antes de nova janela.
- **Em uma migração:** cada uma é uma transação única. A que falhou não deixa efeito, e as anteriores continuam válidas, porque são independentes. Se a conexão cair sem mostrar `COMMIT` nem erro, o estado é desconhecido até a conferência: rodar a de depois, que lista função por função o que falta.
- **Na conferência de depois:** ela lista cada objeto divergente. A correção é para frente, com nova autorização. Reaplicar o mesmo arquivo é seguro, porque ele só redefine as mesmas funções.

O dump é seguro extra. Restaurá-lo apagaria o que foi gravado depois dele, então não faz parte deste procedimento.

## 4. Verificação funcional

Feita pelo PO, com a própria conta de administrador, em `plataformadoreino.com`:

1. Criar uma função técnica de teste em uma equipe e excluí-la.
2. Criar outra, inativá-la e conferir que ela sai das opções de escala.
3. Abrir a lista de modelos de culto e um modelo existente, se houver.
4. Escalar alguém em um evento de teste sem escolher atividade, se a tela oferecer essa opção.

A `032` não tem efeito visível na tela. A prova dela é a conferência de depois.

## 5. Encerramento

A janela encerra com a conferência de depois aprovada e a decisão do PO registrada sobre a verificação funcional. O registro em `docs/historico/` traz operador, horários, commit, SHA-256 conferidos, dump, saídas dos comandos e o que não foi verificado. É ele que cumpre o item "Banco do piloto" do [procedimento de publicação do front](../operacao/PUBLICACAO-E-RETORNO-DO-FRONT.md).
