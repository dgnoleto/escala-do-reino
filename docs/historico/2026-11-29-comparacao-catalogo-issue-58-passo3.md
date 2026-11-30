# #58 — Comparação piloto ↔ repositório (catálogo), passo 3 — 29/11/2026

Ambiente de ensaio: contêiner `supabase_db_ensaio-58` (projeto `ensaio-58`, PostgreSQL 17, portas 5642x, isolado do laboratório de convites e do EscalaReinoLab). Cadeia 001–022, 024 (transação), 025 (instalador atômico), 026 aplicada a partir de `origin/main` em `3262e39`.

Piloto: `jvpctgqudvjealzileib`, somente leitura (consultas de catálogo, sem escrita).

## Resultado (agregados por categoria, schemas app_private e public)

| Categoria | Objetos | Piloto (md5 agregado) | Ensaio (md5 agregado) | Resultado |
|---|---|---|---|---|
| ACL de tabelas (`relacl`) | 26 | c6738a31abbcf941146f45b9855114d7 | c6738a31abbcf941146f45b9855114d7 | Idêntico |
| Índices (`pg_get_indexdef`) | 26 | d534f9ba4bd656c0e975a86823038b97 | d534f9ba4bd656c0e975a86823038b97 | Idêntico |
| Constraints (`pg_get_constraintdef`) | 26 | 34ea855ae3b5e80f2a6f7f5dfb917d0a | 34ea855ae3b5e80f2a6f7f5dfb917d0a | Idêntico |
| ACL de funções (`proacl`) | 2 schemas | 8c7fed22a6187006abfc4eab690a4b1f | 8c7fed22a6187006abfc4eab690a4b1f | Idêntico |
| Sequências | 0 | — | — | Nenhuma sequência nos dois lados |

## Limites

- Os corpos das funções não foram recomparados nesta rodada. Na comparação de 22/11/2026 (corpo normalizado), 81 de 87 funções eram idênticas ao repositório, e 6 divergiam (`list_church_members_admin` e `manage_church_admin`, do #86; `is_event_type_used`, `is_standard_activity_used`, `delete_event_type` e `delete_standard_activity`, do incremento 021, do #91). Esses 6 são o objeto do passo 4, e divergem do ensaio pelo mesmo motivo que divergem do repositório.
- Esta comparação não cobre dados, privilégios efetivos de roles, nem grants de colunas.
- Não há pacote de endurecimento do #91 aplicado no ensaio; o ensaio reflete o repositório, não o piloto nesses seis objetos.
