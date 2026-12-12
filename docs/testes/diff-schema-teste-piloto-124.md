# Diff de schema: teste x piloto (#124)

Data: 12/12/2026
Método: consulta somente leitura nos catálogos (information_schema e pg_*), sem leitura de linhas de dados. Executada em 12/12/2026 pelo Claude, com autorização expressa do responsável para leitura do schema do piloto.
Bancos: teste (yshmtmjqwwsjrclhaqaf) e piloto (jvpctgqudvjealzileib).
Escopo: esquemas public e app_private. Corpos de função não entram neste diff (tratados na #86 e na #91).

## Resultado (hash MD5 agregado por categoria)

| Categoria | Teste (n) | Teste (hash) | Piloto (n) | Piloto (hash) | Resultado |
|---|---|---|---|---|---|
| Colunas | 249 | a4ccb419d339085d42ab167940733a4a | 249 | a4ccb419d339085d42ab167940733a4a | Idêntico |
| Constraints | 190 | 2f2444419a7d2dacd499e1934b873692 | 190 | 2f2444419a7d2dacd499e1934b873692 | Idêntico |
| Índices | 90 | ae09be675b5ffe09db53ffde0fcd3b7d | 90 | ae09be675b5ffe09db53ffde0fcd3b7d | Idêntico |
| RLS habilitado por tabela | 26 | 1d81a0de8d16b701b188721658808f4d | 26 | 1d81a0de8d16b701b188721658808f4d | Idêntico |
| Triggers | 32 | 90271db27ffed6836d6215c653669653 | 32 | 90271db27ffed6836d6215c653669653 | Idêntico |
| Policies de RLS | 0 | (sem hash) | 0 | (sem hash) | Idêntico (nenhuma policy nos dois) |

## Observação

Há 26 tabelas com RLS habilitado e nenhuma policy, nos dois ambientes. Com isso, anon e authenticated não acessam as tabelas diretamente; o acesso passa por funções. Confirmar se é intencional.

## Limites

- Compara estrutura, não dados.
- Não compara corpos de função nem ACL de funções.
- Diferença só de comentário não aparece nos hashes acima.
