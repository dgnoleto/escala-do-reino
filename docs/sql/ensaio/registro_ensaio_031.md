# Registro do ensaio transacional da 031 (#147)

- Data: 2026-12-26
- Projeto: PILOTO (`jvpctgqudvjealzileib`)
- Arquivo executado: `docs/sql/ensaio/ensaio_031_transacional.sql`
- SHA-256 do arquivo executado: `7D2B0A58F7B80864A14FF7576EBB91E973D32A4D2CE708A7B60313DE29B8BA26`
- Forma de execução: uma única vez, no SQL Editor do projeto, com o conteúdo colado inteiro e sem edições, pelo responsável.
- Resultado: retornou a linha `ENSAIO_031_VERIFY_EDITADO_APROVADO_ANTES_DO_ROLLBACK`.
- Persistência: nenhuma. O ensaio é `BEGIN` ... `ROLLBACK`, sem `COMMIT`.

## Leituras de conferência após o ensaio

Somente leitura, feitas em 2026-12-26 após a execução.

| Conferência | Esperado | Obtido |
|---|---|---|
| Constraints em `app_private.members` | 6 | 6 |
| Constraints em `app_private.church_access` | 12 | 12 |
| Trigger `members_touch_updated_at` | `O` | `O` |
| Sobrecargas de `public.update_church_member_admin` | 0 | 0 |
| Sobrecargas de `public.list_church_members_admin` | 1 | 1 |
| Hash normalizado de `app_private.touch_member_updated_at()` | `ce35bcc53e5842fff32bf07f2d7215c8` | `ce35bcc53e5842fff32bf07f2d7215c8` |
| Hash normalizado de `public.list_church_members_admin` | `170b64dec27d70d63d9431513cee1e17` | `170b64dec27d70d63d9431513cee1e17` |
| Sessões em `idle in transaction` | 0 | 0 |

Os hashes foram calculados com a normalização de `docs/sql/031_baseline_readonly_check.sql`.

## Estado após o registro

- A migração 031 não foi aplicada no PILOTO.
- A janela continua com `[DATA A DEFINIR PELO PO]`.
- A PR #185 segue aberta e não mesclada.

## Nota sobre a versão do arquivo

Este registro descreve a execução de 2026-12-26, com o arquivo cujo SHA-256 era `7D2B0A58F7B80864A14FF7576EBB91E973D32A4D2CE708A7B60313DE29B8BA26`. Em 2026-12-27 o `docs/sql/ensaio/ensaio_031_transacional.sql` foi regerado para embutir o manifesto do TESTE e a comparação por objeto, e passou a retornar o marcador `ENSAIO_031_VERIFY_E_MANIFESTO_APROVADOS_ANTES_DO_ROLLBACK`. O SHA-256 e o marcador acima referem-se, portanto, à versão anterior do arquivo, e não à que está hoje nesse caminho. A execução da nova versão fica registrada na seção "Segunda execução", abaixo.

## Segunda execução — 2026-12-27

- Data: 2026-12-27
- Projeto: PILOTO (`jvpctgqudvjealzileib`), PostgreSQL 17.12
- Arquivo executado: `docs/sql/ensaio/ensaio_031_transacional.sql`, na versão que embute o manifesto do TESTE e a comparação por objeto
- SHA-256 do arquivo executado: `3829068615D0EFDE5214E86B3B251680FB8784B448334CD1AFE67125E99EA222`
- Branch e commit: `feat/manifesto-031`, `2fe0b4f03439b5fe78373c3439f6cf5266030625`
- Forma de execução: SQL Editor do projeto, conteúdo colado inteiro e sem edições, pelo responsável, em uma única execução, com a opção "Run without RLS" conforme a pré-condição 8.
- Resultado: retornou a linha `ENSAIO_031_VERIFY_E_MANIFESTO_APROVADOS_ANTES_DO_ROLLBACK`.
- Persistência: nenhuma. O ensaio é `BEGIN` ... `ROLLBACK`, sem `COMMIT`.

### Conferências antes do ensaio (pré-condição 8)

Leituras somente leitura, imediatamente antes da execução.

- `026` revalidada: `update_event_item(uuid,uuid,uuid,uuid,text,integer,integer,uuid,uuid,timestamptz)` e `remove_event_item(uuid,uuid,uuid,uuid,timestamptz)` resolveram por `to_regprocedure`.
- Sobrecargas: `update_church_member_admin` = 0, `list_church_members_admin` = 1.
- Trigger `members_touch_updated_at`: `tgenabled = O`, `tgtype = 19`.
- Hashes normalizados capturados:

| Função | Hash normalizado |
|---|---|
| `app_private.touch_member_updated_at()` | `ce35bcc53e5842fff32bf07f2d7215c8` |
| `public.list_church_members_admin` | `170b64dec27d70d63d9431513cee1e17` |

Os dois hashes coincidem com os registrados no manifesto coletado do TESTE, ou seja, as definições normalizadas dessas duas funções já coincidiam nos dois ambientes antes do ensaio. A medição é apenas do corpo normalizado; dono, `proacl`, `config` e demais atributos são comparados separadamente, dentro do ensaio.

### Conferências após o ensaio

Leituras somente leitura, imediatamente após a execução.

| Conferência | Esperado | Obtido |
|---|---|---|
| Sobrecargas de `public.update_church_member_admin` | 0 | 0 |
| Sobrecargas de `public.list_church_members_admin` | 1 | 1 |
| `app_private.touch_member_updated_at()` | `ce35bcc53e5842fff32bf07f2d7215c8` | igual |
| `public.list_church_members_admin` | `170b64dec27d70d63d9431513cee1e17` | igual |
| Trigger `members_touch_updated_at` | `O` | `O` |
| Constraints em `app_private.members` | 6 | 6 |
| Constraints em `app_private.church_access` | 12 | 12 |
| Tabelas temporárias `_manifesto_031` e `_observado_031` | 0 | 0 |
| Sessões em `idle in transaction` | 0 | 0 |

### O que esta execução demonstra

O marcador só é retornado se o verify aprovar e se a comparação de `docs/sql/031_comparacao_manifesto.sql` não encontrar divergência, porque qualquer uma das duas interrompe a execução com exceção. Portanto, dentro da transação e com a `031` aplicada, as 91 chaves do manifesto do TESTE conferiram no PILOTO e o verify da `031` aprovou.

Isso é evidência para o critério de aceite da issue #167 na parcela da `031`, obtida antes da janela. A paridade do estado efetivamente persistido continua sujeita ao verify e à comparação pós-aplicação do passo 7 da Janela A. A comparação confere a versão maior `17`; a versão exata `17.12` dos dois ambientes vem das leituras registradas, não do comparador.

Fica fora deste ensaio o que o manifesto não cobre, listado em `docs/sql/ensaio/registro_coleta_manifesto_031.md`.

### Estado após o registro

- A migração `031` não foi aplicada no PILOTO.
- A janela continua com `[DATA A DEFINIR PELO PO]`.
- A PR #187 segue aberta.
