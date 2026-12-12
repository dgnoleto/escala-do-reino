### Registro documental de migração — Issue #86 (correção de 01/12/2026)

- **Origem da correção:** a aplicação executada em **01/12/2026** no piloto (`jvpctgqudvjealzileib`, via `execute_sql`, fora do histórico automático de migrações) corresponde integralmente ao arquivo versionado `docs/sql/018_manage_church_admin.sql`.
- **Objetos e hashes MD5 confirmados pós-aplicação (`pg_get_functiondef`):**
  - `public.list_church_members_admin(uuid,text,integer,integer)`: `84475c22e6f9a6bd13c247e051d6b8b4`
  - `public.manage_church_admin(uuid,uuid,text,uuid)`: `d3991e5799a337bd711b18ea6870e664`
- **Referência de rastreabilidade:** Issue #86 (comentários de aplicação e parecer técnico independente do Codex de 01/12/2026). Este registro documenta a correspondência entre o estado aplicado e o script versionado, sem alterar o banco de dados.
