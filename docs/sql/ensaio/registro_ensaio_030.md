# Registro do ensaio transacional da 030 (#150/#167)

- Data: 2026-12-27
- Projeto: PILOTO (`jvpctgqudvjealzileib`), PostgreSQL 17.12
- Arquivo executado: `docs/sql/ensaio/ensaio_030_transacional.sql`
- SHA-256 do arquivo executado: `72DBED79661F3FC57205AAE5D600F5D86EC0CE5B33416E026033C71E3E78C3BC`
- Branch e commit do arquivo: `fix/verify-030-postgrest`, `c2c9260fa3c2c354bb1d496dd4eea982f7521bf8`
- Forma de execução: SQL Editor do projeto, com o conteúdo colado inteiro e sem edições, pelo responsável, em uma única execução.
- Resultado: retornou a linha `ENSAIO_030_VERIFY_E_HASHES_APROVADOS_ANTES_DO_ROLLBACK`.
- Persistência: nenhuma. O ensaio é `BEGIN` ... `ROLLBACK`, sem `COMMIT`.

## Conferências antes do ensaio (pré-condição 7)

Leituras somente leitura, em 2026-12-27, imediatamente antes da execução.

- `026` revalidada: `update_event_item(uuid,uuid,uuid,uuid,text,integer,integer,uuid,uuid,timestamptz)` e `remove_event_item(uuid,uuid,uuid,uuid,timestamptz)` resolveram por `to_regprocedure`.
- `app_private.church_liturgy_leaders`: ausente.
- Hashes normalizados capturados das três RPCs alteradas:

| Função | Hash normalizado |
|---|---|
| `assign_event_liturgy_leader` | `3a40e5d585e1a4829c7f46bf551ad3f2` |
| `create_church_event` | `4b25b42660eb98c86f913a4d3a71f518` |
| `create_church_event_edition` | `45b05554e9616643759900b454f106e3` |

## Tentativa descartada

A primeira execução usou a opção "Run and enable RLS" do SQL Editor, que acrescenta comandos ao final da consulta. O resultado real foi substituído pelo erro `relation "_manifesto_030" does not exist`, originado de um comando acrescentado pelo editor depois do `ROLLBACK`, quando as tabelas temporárias já não existiam. Leitura imediata confirmou que nada havia persistido. A execução foi refeita com "Run without RLS", que não altera a consulta.

## Conferências após o ensaio

Leituras somente leitura, imediatamente após a execução.

| Conferência | Esperado | Obtido |
|---|---|---|
| `app_private.church_liturgy_leaders` | ausente | ausente |
| RPCs novas da 030 em `public` | 0 | 0 |
| `assign_event_liturgy_leader` | `3a40e5d585e1a4829c7f46bf551ad3f2` | igual |
| `create_church_event` | `4b25b42660eb98c86f913a4d3a71f518` | igual |
| `create_church_event_edition` | `45b05554e9616643759900b454f106e3` | igual |
| Relações com `liturgy` em `app_private` | 0 | 0 |
| Tabelas temporárias `_manifesto_030` e `_observado_030` | 0 | 0 |
| Sessões em `idle in transaction` | 0 | 0 |

## O que este ensaio demonstra

O marcador só é retornado se o verify aprovar e se a comparação de `docs/sql/030_comparacao_manifesto.sql` não encontrar divergência, porque qualquer uma das duas interrompe a execução com exceção. Portanto, dentro da transação e com a 030 aplicada, as 59 chaves do manifesto do TESTE conferiram no PILOTO e o verify da 030 aprovou.

Em outras palavras: no ensaio, com a 030 do repositório aplicada dentro da transação, o PILOTO ficou idêntico ao estado homologado do TESTE nas 59 chaves cobertas pelo manifesto. Isso é evidência para o critério de aceite da issue #167 na parcela da 030, obtida antes da janela. A paridade do estado efetivamente persistido continua sujeita ao verify e à comparação pós-aplicação do passo 6 da Janela A. A comparação confere a versão maior `17`; a versão exata `17.12` dos dois ambientes vem das leituras registradas acima, não do comparador.

Fica fora deste ensaio o que o manifesto não cobre, listado em `docs/sql/ensaio/registro_coleta_manifesto_030.md`, e os objetos da 031, que exigem manifesto e janela próprios.

## Estado após o registro

- A migração 030 não foi aplicada no PILOTO.
- A janela continua com `[DATA A DEFINIR PELO PO]`.
- A PR #186 segue aberta.
