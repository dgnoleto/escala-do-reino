# #91 — Instalação do endurecimento do incremento 021 no piloto — 30/11/2026

**Registro de execução.** Autorizada pelo responsável em 30/11/2026, após o parecer do Codex com veredito **Aceito com Ressalvas** ([parecer](2026-11-30-parecer-codex-91-revisao-independente.md)) e a reconfirmação da base imediatamente antes da operação.

**Redigido por:** Claude Code (execução complementar). Modelo não confirmado.

## 1. Artefato instalado

Quatro `create or replace function` do arquivo [`evidencias-91/01-aplicacao-4-funcoes-main-8743f7d.sql`](evidencias-91/01-aplicacao-4-funcoes-main-8743f7d.sql), sem os `begin`/`commit` do arquivo, envolvidos em uma transação única com duas verificações de bloqueio:

1. **Pré-check:** os quatro corpos precisam coincidir com o baseline antigo (`80a159c`/`2690ba3`). Se algum não coincidir, a transação aborta sem aplicar.
2. **Pós-check:** os quatro corpos precisam coincidir com o repositório (`8743f7d`/`main`), com dono `postgres`, `SECURITY DEFINER`, volatilidade esperada e ACL esperada. Se algum não coincidir, a transação é revertida.

## 2. Base reconfirmada antes da operação (somente leitura)

| Função | Hash MD5 do corpo | Dono | DEFINER | Volatilidade | ACL |
|---|---|---|---|---|---|
| `app_private.is_event_type_used(uuid,uuid,text)` | `4cc649f14ed654baf091b50f1f074662` | postgres | sim | s | `{postgres=X/postgres}` |
| `app_private.is_standard_activity_used(uuid,uuid,text)` | `742317345cad3e3504d2babc91a0ebef` | postgres | sim | s | `{postgres=X/postgres}` |
| `public.delete_event_type(uuid,uuid,uuid)` | `6abfc98d628d4ea6d0628987f136fd1b` | postgres | sim | v | `{postgres=X/postgres,authenticated=X/postgres}` |
| `public.delete_standard_activity(uuid,uuid,uuid)` | `617c45805f69f81ed16d4c4e1fea29c0` | postgres | sim | v | `{postgres=X/postgres,authenticated=X/postgres}` |

Dependências, também conferidas: tabelas `app_private.service_templates`, `events`, `audit_entries`, `event_items`, `event_types`, `standard_activities` e `event_type_activity_receipts` existem. A FK `service_templates_event_type_id_fkey` continua como `ON DELETE SET NULL`. Cada função tem uma única assinatura. Nenhuma divergência.

## 3. Operação

- Uma única chamada de execução SQL, em transação (`begin` … `commit`), com pré-check, quatro substituições e pós-check.
- A chamada não retornou erro. A transação foi confirmada.

## 4. Verificação após o commit (leitura independente)

| Função | Hash MD5 após | Esperado (`8743f7d`) | Dono | DEFINER | Volatilidade | ACL |
|---|---|---|---|---|---|---|
| `is_event_type_used` | `1706da6fcdb89b856d5e70ccf267bfe3` | igual | postgres | sim | s | `{postgres=X/postgres}` |
| `is_standard_activity_used` | `9a9f11d961ba92cfc6b8c02291e785eb` | igual | postgres | sim | s | `{postgres=X/postgres}` |
| `delete_event_type` | `58ad2f44178fd205fa457706cc2a5f45` | igual | postgres | sim | v | `{postgres=X/postgres,authenticated=X/postgres}` |
| `delete_standard_activity` | `4ad3ee0cb24293bf28ffa2bc40d78f1d` | igual | postgres | sim | v | `{postgres=X/postgres,authenticated=X/postgres}` |

`search_path=""` e `statement_timeout=5s` preservados nas quatro.

## 5. Efeito

As duas RPCs públicas (`delete_event_type` e `delete_standard_activity`) passam a bloquear a exclusão física, com erro `23503`, também quando não há prova de desuso. O replay de recibos históricos continua válido quando compatível. Desativação segue como caminho disponível.

## 6. Limites

- Não foi feita chamada funcional nem HTTP/PostgREST com JWT real no piloto.
- Não foi verificado se houve exclusões físicas anteriores que tenham causado perda de vínculo com modelos de culto em dados reais.
- O restante do catálogo do piloto não foi comparado novamente nesta rodada.
- O ensaio de referência está em `escala-ensaio-021` (`127.0.0.1:55802`), mantido para comparação, conforme decisão do responsável.

## 7. Pendências

- Publicação deste registro e do parecer: PR desta branch, sem merge até autorização.
- Comentário na issue #91.
- Os hashes de `05`, `06` e o transcript de ensaio são de ensaio, não do piloto.
