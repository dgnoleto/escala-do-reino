# Scripts e Roteiros SQL — Escala do Reino

Índice dos scripts SQL versionados em `docs/sql/` (`000` a `029`), seus artefatos auxiliares e as regras operacionais vigentes para o script `029`.

> Identificação de ambientes: `Supabase produção (piloto) = jvpctgqudvjealzileib; teste = yshmtmjqwwsjrclhaqaf.`
> Qualquer execução de SQL em banco exige autorização expressa do responsável pelo produto (`AGENTS.md`).

---

## 1. Índice dos scripts (`000` a `029`)

| Faixa | Finalidade | Arquivos em `docs/sql/` |
|---|---|---|
| `000` | Preflight inicial de ambiente | `000_preflight.sql` |
| `001`–`002` | Estrutura inicial de acesso, validação e verificação | `001_initial_access_structure.sql`, `001_validate_initial_structure.sql`, `002_verify_initial_structure.sql` |
| `003`–`004` | Solicitações de acesso e auditoria (preflight, aplicação, validação e verificação) | `003_preflight_access_requests.sql`, `003_access_requests_and_audit.sql`, `003_validate_access_requests_and_audit.sql`, `004_verify_access_requests_and_audit.sql` |
| `005`–`006` | Consulta de acesso à igreja (`get_my_church_access`) | `005_get_my_church_access.sql`, `005_validate_get_my_church_access.sql`, `006_verify_get_my_church_access.sql` |
| `007`–`008` | Gestão de membros (preflight, aplicação, validação e verificação) | `007_preflight_member_management.sql`, `007_member_management.sql`, `007_validate_member_management.sql`, `008_verify_member_management.sql` |
| `009`–`010` | Criação atômica de igreja (`create_my_church`) | `009_preflight_create_my_church.sql`, `009_create_my_church.sql`, `009_validate_create_my_church.sql`, `010_verify_create_my_church.sql` |
| `011`–`012` | Convites e solicitações de acesso (inclui roteiro de concorrência e fontes em `src_011/`) | `011_preflight_invitations.sql`, `011_invitations_and_requests.sql`, `011_validate_invitations.sql`, `011_concurrency_rehearsal_guide.md`, `012_verify_invitations.sql` |
| `013`–`014` | Ciclo de vida de membros (guias, preflight, aplicação, validação e verificação) | `013_preflight_member_lifecycle.sql`, `013_member_lifecycle.sql`, `013_validate_member_lifecycle.sql`, `013_concurrency_rehearsal_guide.md`, `013_installation_and_rollback_guide.md`, `014_verify_member_lifecycle.sql` |
| `015` | Dependências litúrgicas (preflight, aplicação, ensaio, validação e verificação) | `015_preflight_liturgical_dependencies.sql`, `015_liturgical_dependencies.sql`, `015_rehearsal_simple_registration.sql`, `015_validate_liturgical_dependencies.sql`, `015_verify_liturgical_dependencies.sql` |
| `016` | Ciclo de vida efetivo de membros (guia, fixtures, asserções, preflight, aplicação, validação e verificação) | `016_preflight_member_lifecycle_effective.sql`, `016_member_lifecycle_effective.sql`, `016_validate_member_lifecycle_effective.sql`, `016_verify_member_lifecycle_effective.sql`, `016_rehearsal_guide.md`, `016_rehearsal_fixtures.sql`, `016_rehearsal_assertions.sql` |
| `017` | Configurações da igreja (`church_settings`) e casos de ensaio | `017_church_settings.sql`, `017_rehearsal_cases.sql` |
| `018` | Gestão administrativa da igreja (`manage_church_admin`) e casos de ensaio | `018_manage_church_admin.sql`, `018_rehearsal_cases.sql` |
| `019` | Atualização do nome da igreja (`church_name_update`) e casos de ensaio | `019_church_name_update.sql`, `019_rehearsal_cases.sql` |
| `020` | Motivos de cancelamento (aplicação, ensaio, verificação e rollback) | `020_cancellation_reasons.sql`, `020_rehearsal_cases.sql`, `020_verify.sql`, `020_rollback.sql` |
| `021` | Tipos de evento e atividades (aplicação, ensaio, verificação e rollback) | `021_event_types_and_activities.sql`, `021_rehearsal_cases.sql`, `021_verify.sql`, `021_rollback.sql` |
| `022` | Modelos de culto (aplicação, ensaio, verificação e rollback) | `022_service_templates.sql`, `022_rehearsal_cases.sql`, `022_verify.sql`, `022_rollback.sql` |
| `023` (`023a`, `023b`) | Planejamento de eventos, durações e endurecimento estrutural/segurança | `023_event_planning_and_durations.sql`, `023a_event_planning_structural.sql`, `023b_event_creation_security_hardening.sql`, `023_rehearsal_cases.sql`, `023_verify.sql`, `023_rollback.sql` |
| `024` | Segurança de instanciação de modelos de culto (preflight, aplicação, ensaios, verificação e rollback) | `024_preflight.sql`, `024_service_template_instantiation_security.sql`, `024_rehearsal_cases.sql`, `024_rehearsal_consolidated.sql`, `024_verify.sql`, `024_rollback.sql` |
| `025` | Instalador atômico e endurecimento de segurança do planejamento de eventos | `025_atomic_event_planning_installer.sql`, `025_event_planning_security_hardening.sql` |
| `026` | Edição de programação de evento (aplicação, ensaio, verificação e rollback) | `026_event_program_editing.sql`, `026_rehearsal_cases.sql`, `026_verify.sql`, `026_rollback.sql` |
| `027`–`028` | Elegibilidade sem vínculo/convite e trava efetiva do 016 (pacote e reversão) | `027_elegibilidade_sem_vinculo_ou_convite.sql`, `028_elegibilidade_trava_efetiva_016.sql`, `027_028_instalacao_pacote.sql`, `027_028_reversao.sql` |
| `029` | Revogação de privilégios padrão (`TRUNCATE`, `REFERENCES`, `TRIGGER`, `MAINTAIN`) de `anon` em tabelas futuras de `public` criadas por `postgres` | `029_revogar_privilegios_anon_public.sql`, `029_verify_revogar_privilegios_anon_public.sql`, `029_rollback_revogar_privilegios_anon_public.sql` |

### Recursos auxiliares em `docs/sql/`

- `bootstrap_lab_environment.sql`: inicialização de ambiente descartável de laboratório.
- `concurrency/`: scripts de sessões concorrentes e guia de ensaio de concorrência (`011`, `013` e `015`).
- `preflight/`: [documentação de preflight de catálogo](preflight/README.md) e `manifest-catalogo.json`.
- `src_011/`: fontes modulares, manifesto de ações e testes do incremento `011`.

---

## 2. Script 029 — Status, verificação e regras de execução

### 2.1 Status atual (06/12/2026)

- **TESTE (`yshmtmjqwwsjrclhaqaf`):** aplicado em **06/12/2026**. Verificação aprovada nos blocos **0, 1a, 1b e 2**.
- **Branch `main`:** mesclado pelo **PR #127** (commit `20347c1`), antes da conclusão da revisão.
- **PILOTO (`jvpctgqudvjealzileib`):** **não aplicado**. Qualquer aplicação no piloto exige autorização expressa do responsável e nova revisão.
- **Script de verificação corrigido:** **PR #129** mesclado na `main` (commit de merge `06ab64b`; commit do arquivo `c93be2476cc305d6410b9d7c722ad37e41c683af`).
  - Arquivo: `docs/sql/029_verify_revogar_privilegios_anon_public.sql`
  - SHA-256: `c0cc9713692015a877ad32c88ccd87d76eaf2343f3deabcd254c33751a3a68fb`
- **Documentação do 029:** **PR #130** mesclado na `main` (commit `c8a8a96`).
- **Reversão do 029:** **PR #128** fechado sem merge em 06/12/2026, por decisão do responsável; não houve reversão na `main`. Branch `revert/029-revogar-anon-public` mantida no repositório.
- **Parecer do Codex sobre o 029:** aceito com ressalvas:
  1. Verificação incompleta — corrigida no **PR #129**.
  2. Rollback (`029_rollback_revogar_privilegios_anon_public.sql`) não exato se o piloto tiver grants parciais ou com `WITH GRANT OPTION` — registrado como **pré-condição obrigatória para o piloto** antes de qualquer aplicação ou reversão nesse ambiente.

### 2.2 Regra de execução do script de verificação (`029_verify_revogar_privilegios_anon_public.sql`)

- **Blocos 0 e 1 (1a e 1b):** são **somente leitura** (pré-condições de papel/versão e inventário de `pg_default_acl` e privilégios efetivos existentes em `public`).
- **Bloco 2:** cria uma tabela de ensaio (`public.teste_029_ensaio`) dentro de transação e a desfaz com `ROLLBACK`. **Não é somente leitura.**
- **Sessão limpa obrigatória para o bloco 2:** executar o bloco 2 em **sessão nova, sem transação pendente**. Se a sessão já tiver transação aberta, o `ROLLBACK` também desfaz o trabalho anterior dela.
- **Regra para o PILOTO (`jvpctgqudvjealzileib`):** executar **somente os blocos 0 e 1**, e **somente com autorização expressa**.

### 2.3 Escopos não cobertos pelo 029 (risco residual)

Os pontos abaixo estão fora do escopo do script `029` e permanecem registrados como risco residual, sem alteração por este script:

- **`authenticated` e `service_role`:** fora do `029`; dependem de item próprio.
- **`supabase_admin`:** fora do `029`; ACLs padrão possuem configuração própria da plataforma.

---

## 3. Migrações a partir da `032`: convenção de autoria e aplicação (issue #195)

### 3.1 Regras para escrever uma migração

Cobradas por `test/issue-195-guarda-codificacao.test.js`:

- **Três bytes proibidos no arquivo inteiro, inclusive em comentários e literais:**
  - **barra invertida (`\`):** impede qualquer metacomando do `psql`. Também impede usos legítimos, como escapes em expressão regular; preferir classes como `[0-9]` ou `[[:space:]]`;
  - **CR:** o `psql` encerra comentário em CR ou em LF. Usar só LF; o `.gitattributes` da raiz mantém isso no checkout do Windows;
  - **NUL:** o `psql` descarta o resto da linha, o que pode engolir o `begin;` e deixar a migração sem transação.
- **UTF-8 válido, sem BOM.**
- **Início:** só comentários `--` e linhas vazias e, em seguida, `begin;` e a guarda de codificação, copiados sem nenhuma alteração da migração mais recente.
- **Fim:** `commit;` como última linha.
- **Nome:** `NNN_descricao.sql`, com três dígitos, na raiz de `docs/sql/`. O nome não isenta das regras, mas é por ele que o `.gitattributes` reconhece o arquivo.

**O miolo SQL não é conferido por teste e depende de revisão humana.** Conferir que não há `commit` intermediário, mudança de `client_encoding`, variável `:nome` do `psql` nem comentário de bloco aberto.

**Arquivo `.sql` sem a guarda** (verificação, ensaio, reversão, runner fora do modelo): declarar o caminho e o SHA-256 em `test/issue-195-sql-sem-guarda.txt`. É uma decisão de revisão, não prova de que o arquivo não escreve. Alterar um arquivo declarado exige atualizar o hash no mesmo commit.

### 3.2 Aplicação da `032`, `033`, `034` e `035`

- **Invocação exata**, a partir da raiz do checkout revisado e com `PGCLIENTENCODING=UTF8` no ambiente:

  ```
  psql -X "<conexão>" -f docs/sql/run_NNN.sql
  ```

- **Sessão nova**, sem transação aberta: um `psql` por migração.
- Fora dessa invocação não há garantia de que uma sessão em outra codificação pare antes de gravar.
- O procedimento de deploy de cada janela deve repetir a invocação e a exigência de sessão nova, e apontar para esta seção. A invocação não autoriza a execução.
- **No piloto:** seguir [`DEPLOY_PROCEDURE_032_035.md`](DEPLOY_PROCEDURE_032_035.md), com a conferência única [`conferencia_032_035.sql`](conferencia_032_035.sql) antes e depois.

**Passar nas regras da seção 3.1 não cria nem exige um runner para uma migração futura.** O contrato acima vale só para as quatro migrações que têm runner; para outra, a forma de aplicação é decidida e revisada na própria frente.

### 3.3 Procedimento de deploy: instrução e registro em arquivos separados (issue #199)

Vale para todo procedimento de deploy novo, a começar pelo da `032`. Os da `030` e da `031` misturavam instrução e registro: preencher os campos exigidos mudava o arquivo aprovado.

1. **A instrução fica em um arquivo sem campos a preencher.** Ela diz o que fazer, o que registrar e quando parar. Data da janela, responsável, leituras, SHA-256 do que foi executado e resultados não entram nela.
2. **O registro fica em `docs/historico/`**, em um arquivo novo por execução. É aberto antes da janela, porque recebe também a conferência do item 4 e as pré-condições que a instrução mandar registrar.
3. **O PO aprova a instrução em issue**, nomeando o caminho, o commit e o SHA-256. Qualquer edição posterior exige nova aprovação. Um hash guardado no repositório não prova aprovação, porque quem edita o arquivo pode trocá-lo na mesma PR; a prova é o registro na issue.
4. **O operador da janela confere o SHA-256 antes de abri-la.** O operador é a pessoa nomeada na autorização da janela. Com a árvore limpa e no commit que será usado, ele compara o resultado com o valor aprovado na issue e anota no registro o próprio nome, o valor obtido e o resultado:

   ```bash
   git status --short
   git show HEAD:<caminho da instrução> | sha256sum
   ```

   **Se o valor divergir, ou se não houver aprovação, a janela não começa.**

**Se a conferência for pulada, nada a detecta.** Procedimento em uso não é coberto por teste: a proteção depende de o operador cumprir o item 4.

[`PUBLICACAO-E-RETORNO-DO-FRONT.md`](../operacao/PUBLICACAO-E-RETORNO-DO-FRONT.md) já segue esta forma e serve de modelo de estrutura. Cada versão só vale com o SHA-256 aprovado pelo PO na issue #202.

### 3.4 Reuso de migrações antigas e reversões (issue #197)

Vale para a **aplicação definitiva e autorizada**, em uma recuperação, de arquivo que grava no banco e não tem a guarda da seção 3.1: as migrações anteriores à `032` e os arquivos `*rollback*` e `*reversao*`. **Eles não são editados para receber a guarda.** A proteção é a invocação, em sessão nova e a partir da raiz do checkout:

```
psql -X "<conexão>" -v ON_ERROR_STOP=1 -c "set client_encoding to 'UTF8'" -f docs/sql/<arquivo>.sql
```

**Ensaio não usa esta invocação.** Ele segue a instrução do próprio arquivo e termina em `ROLLBACK`, mesmo quando dá certo.

- **O `-c` antes do `-f` é obrigatório.** Ele fixa UTF-8 na mesma sessão que lê o arquivo, qualquer que seja a configuração do terminal. Sem ele, uma sessão em `WIN1252` pode gravar texto corrompido e terminar com código `0`.
- **`<arquivo>` é o ponto de entrada, nunca um componente:**
  - para aplicação da cadeia `023a`, `023b` e `025`: `025_atomic_event_planning_installer.sql`, sem `-1`;
  - `027` e `028`: `027_028_instalacao_pacote.sql`;
  - `030` e `031`: `run_030.sql` e `run_031.sql`.
- **Acrescentar `-1` depois de `ON_ERROR_STOP=1` só nestes três**, que não têm `begin;` próprio, para que uma falha desfaça tudo: `024_rollback.sql`, `024_service_template_instantiation_security.sql` e, somente com autorização expressa para aplicação isolada, `025_event_planning_security_hardening.sql`. Com `-1`, o sucesso grava em definitivo.
- Na aplicação definitiva, esta invocação prevalece sobre os comandos escritos nos arquivos antigos e em `DEPLOY_PROCEDURE_030.md` e `DEPLOY_PROCEDURE_031.md`. As demais condições deles continuam valendo, inclusive a conexão direta e dedicada.
- Depois de aplicar, rodar `verify_codificacao.sql`.
- A invocação não autoriza a execução.
