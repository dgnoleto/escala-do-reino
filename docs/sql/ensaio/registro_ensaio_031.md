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

Este registro descreve a execução de 2026-12-26, com o arquivo cujo SHA-256 era `7D2B0A58F7B80864A14FF7576EBB91E973D32A4D2CE708A7B60313DE29B8BA26`. Em 2026-12-27 o `docs/sql/ensaio/ensaio_031_transacional.sql` foi regerado para embutir o manifesto do TESTE e a comparação por objeto, e passou a retornar o marcador `ENSAIO_031_VERIFY_E_MANIFESTO_APROVADOS_ANTES_DO_ROLLBACK`. O SHA-256 e o marcador acima referem-se, portanto, à versão anterior do arquivo, e não à que está hoje nesse caminho. A execução da nova versão fica registrada em seção própria, quando ocorrer.
