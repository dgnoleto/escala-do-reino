# #91 — Ensaio do endurecimento do incremento 021 (passos 3.1 a 3.4) — 30/11/2026

**Status:** registro de ensaio em banco descartável. **Não é instalação no piloto e não é aceite.** O passo 3.5 (revisão do Codex) e o passo 3.6 (instalação no piloto) não foram executados.

**Redigido por:** Claude Code (planejamento, execução complementar). Modelo não confirmado.

## 1. Pré-check no piloto (somente leitura, passo 3.1)

Consulta `set transaction read only` no piloto `jvpctgqudvjealzileib`. Hash MD5 do corpo de cada função (texto entre `AS $function$` e `$function$`, preservado pelo Postgres).

| Função | Piloto | Repositório (`main`, `8743f7d`) | Versões antigas (commits) |
|---|---|---|---|
| `app_private.is_event_type_used` | `4cc649f14ed654baf091b50f1f074662` | `1706da6fcdb89b856d5e70ccf267bfe3` | `defcb58`, `80a159c`, `2690ba3` = `4cc649f1…` |
| `app_private.is_standard_activity_used` | `742317345cad3e3504d2babc91a0ebef` | `9a9f11d961ba92cfc6b8c02291e785eb` | `defcb58`, `80a159c`, `2690ba3` = `74231734…` |
| `public.delete_event_type` | `6abfc98d628d4ea6d0628987f136fd1b` | `58ad2f44178fd205fa457706cc2a5f45` | `80a159c`, `2690ba3` = `6abfc98d…` (**não** `defcb58`, que é `293fb8ad…`) |
| `public.delete_standard_activity` | `617c45805f69f81ed16d4c4e1fea29c0` | `4ad3ee0cb24293bf28ffa2bc40d78f1d` | `80a159c`, `2690ba3` = `617c4580…` (**não** `defcb58`, que é `1bb8ad25…`) |

**Conclusão:** o piloto está nas versões de `80a159c`/`2690ba3`, confirmadas por hash. Essa conclusão corrige um ponto da issue #91, que cita `defcb58` como uma das origens das versões do piloto. Para as duas funções `delete_*`, `defcb58` não coincide.

ACL no piloto: `is_event_type_used` e `is_standard_activity_used` com `{postgres=X/postgres}`; `delete_event_type` e `delete_standard_activity` com `{postgres=X/postgres,authenticated=X/postgres}`.

## 2. Ensaio (passo 3.2)

- Contêiner local `escala-ensaio-021`, PostgreSQL 17.12, publicado só em `127.0.0.1:55802`, healthy.
- Banco descartável `escala_rehearsal_021`.
- Cadeia 001–026 a partir de `origin/main`, com `bootstrap_lab_environment.sql` e os mesmos passos do ensaio-058. Todos com código 0.
- Ajustes de ambiente (não alteram o repositório):
  1. Stub de Storage (`storage.buckets`, `storage.objects`), necessário ao `017`.
  2. `pgcrypto` no schema `extensions`, convenção do Supabase.
  3. Colunas `raw_app_meta_data` e `raw_user_meta_data` em `auth.users`, usadas pelos casos de ensaio `021_rehearsal_cases.sql` e ausentes no stub de Auth do bootstrap.
- Estado de partida reproduzido ao piloto: as quatro funções aplicadas a partir de `80a159c`. Hashes no ensaio: **iguais** aos do piloto nas quatro.

## 3. Aplicação da correção e ensaio (passo 3.3)

- Aplicação das quatro funções a partir de `main` (`8743f7d`), em uma transação com `commit`. Hashes do ensaio = hashes do repositório.
- Casos de ensaio `021_rehearsal_cases.sql`, dentro de `begin; … rollback;`: saída 0, sem erro. Fixtures revertidos: 0 igrejas de teste restantes.
- `021_verify.sql` (somente leitura): `t|t|t|t`.
- ACL após a correção: igual ao piloto nas quatro funções (ver seção 1).

## 4. Reversão testada (passo 3.4)

- A reversão **não** é o `021_rollback.sql` existente: ele remove tabelas e RPCs e não serve a este pacote.
- Reversão aplicada: as quatro funções de `80a159c`. Hashes voltaram exatamente aos do piloto.
- Reaplicação de `main`: hashes voltaram aos do repositório. O ensaio termina na versão do repositório, para comparação.

## 5. Limites

- O ensaio cobre as quatro funções e os casos do `021_rehearsal_cases.sql`. Não cobre as funções do #86 (`list_church_members_admin`, `manage_church_admin`), que ficam fora deste pacote.
- Não cobre dados reais, nem o serviço Storage e o Auth reais. O stub de Storage e as colunas de Auth são locais ao ensaio.
- Não foi comparado o restante do catálogo do piloto com o ensaio nesta rodada. A comparação de catálogo do #58 foi feita antes.
- O ensaio não confirma ocorrência de exclusões indevidas em dados reais do piloto (issue #91, seção "Efeito").

## 6. Pendências

- **3.5:** revisão independente do Codex antes de qualquer instalação. Obrigatória (AGENTS, seção 3, item 1).
- **3.6:** instalação no piloto, só com autorização expressa do responsável e parecer do Codex. Não autorizada.
- Ambiente `escala-ensaio-021` segue no ar para comparação, até decisão de remoção.
