-- ============================================================================
-- 030_manifesto_teste.sql
-- Manifesto do estado homologado da 030 no ambiente de TESTE
-- (yshmtmjqwwsjrclhaqaf), lido em 2026-12-26 por consulta somente leitura do
-- catálogo, com search_path = public.
--
-- Uso: carregado dentro do ensaio transacional, antes da comparação. Cria a
-- tabela temporária _manifesto_030 com os pares (chave, valor) esperados e não
-- altera nenhum objeto permanente.
--
-- O search_path consta como chave do próprio manifesto porque
-- pg_get_constraintdef renderiza chaves estrangeiras de forma diferente
-- conforme o caminho de busca (ver docs/sql/concurrency/2026-12-13-diagnostico-preflight-026.txt).
-- ============================================================================

create temporary table _manifesto_030 (
  chave text primary key,
  valor text not null
) on commit drop;

insert into _manifesto_030 (chave, valor) values
  ('meta.search_path', 'public'),
  ('meta.server_version_major', '17'),
  ('rpc.add_church_liturgy_leader.args', 'p_church_id uuid, p_command_id uuid, p_member_id uuid'),
  ('rpc.add_church_liturgy_leader.config', 'search_path="",statement_timeout=5s'),
  ('rpc.add_church_liturgy_leader.dono', 'postgres'),
  ('rpc.add_church_liturgy_leader.md5', '61a107ae8b105c5ed58376fe428bfcf8'),
  ('rpc.add_church_liturgy_leader.proacl', 'postgres=X/postgres,authenticated=X/postgres'),
  ('rpc.add_church_liturgy_leader.secdef', 'true'),
  ('rpc.assign_event_liturgy_leader.args', 'p_church_id uuid, p_command_id uuid, p_event_id uuid, p_new_liturgy_leader_member_id uuid, p_expected_version integer'),
  ('rpc.assign_event_liturgy_leader.config', 'search_path="",statement_timeout=5s'),
  ('rpc.assign_event_liturgy_leader.dono', 'postgres'),
  ('rpc.assign_event_liturgy_leader.md5', '84eff43fab5463e95ad4426794237a8b'),
  ('rpc.assign_event_liturgy_leader.proacl', 'postgres=X/postgres,authenticated=X/postgres'),
  ('rpc.assign_event_liturgy_leader.secdef', 'true'),
  ('rpc.create_church_event.args', 'p_church_id uuid, p_command_id uuid, p_title text, p_event_type text, p_planned_start_at timestamp with time zone, p_planned_end_at timestamp with time zone, p_liturgy_leader_member_id uuid'),
  ('rpc.create_church_event.config', 'search_path="",statement_timeout=5s'),
  ('rpc.create_church_event.dono', 'postgres'),
  ('rpc.create_church_event.md5', '9f175180c38b1acb8dd581a96283b2af'),
  ('rpc.create_church_event.proacl', 'postgres=X/postgres,authenticated=X/postgres'),
  ('rpc.create_church_event.secdef', 'true'),
  ('rpc.create_church_event_edition.args', 'p_church_id uuid, p_command_id uuid, p_title text, p_event_type text, p_planned_start_at timestamp with time zone, p_planned_end_at timestamp with time zone, p_liturgy_leader_member_id uuid, p_duration_policy text'),
  ('rpc.create_church_event_edition.config', 'search_path="",statement_timeout=5s'),
  ('rpc.create_church_event_edition.dono', 'postgres'),
  ('rpc.create_church_event_edition.md5', '6d620723e90f5f3d7f6569cf1a096e3b'),
  ('rpc.create_church_event_edition.proacl', 'postgres=X/postgres,authenticated=X/postgres'),
  ('rpc.create_church_event_edition.secdef', 'true'),
  ('rpc.list_church_liturgy_leaders.args', 'p_church_id uuid'),
  ('rpc.list_church_liturgy_leaders.config', 'search_path="",statement_timeout=5s'),
  ('rpc.list_church_liturgy_leaders.dono', 'postgres'),
  ('rpc.list_church_liturgy_leaders.md5', '744907e8280a6b3d639c314dbcaf4e72'),
  ('rpc.list_church_liturgy_leaders.proacl', 'postgres=X/postgres,authenticated=X/postgres'),
  ('rpc.list_church_liturgy_leaders.secdef', 'true'),
  ('rpc.remove_church_liturgy_leader.args', 'p_church_id uuid, p_command_id uuid, p_member_id uuid'),
  ('rpc.remove_church_liturgy_leader.config', 'search_path="",statement_timeout=5s'),
  ('rpc.remove_church_liturgy_leader.dono', 'postgres'),
  ('rpc.remove_church_liturgy_leader.md5', '5de722a1fbc11869644a9b0415a85725'),
  ('rpc.remove_church_liturgy_leader.proacl', 'postgres=X/postgres,authenticated=X/postgres'),
  ('rpc.remove_church_liturgy_leader.secdef', 'true'),
  ('tabela.coluna.added_by_user_id', 'uuid|ordem=5|notnull=true|default=(none)'),
  ('tabela.coluna.church_id', 'uuid|ordem=2|notnull=true|default=(none)'),
  ('tabela.coluna.created_at', 'timestamp with time zone|ordem=6|notnull=true|default=clock_timestamp()'),
  ('tabela.coluna.id', 'uuid|ordem=1|notnull=true|default=gen_random_uuid()'),
  ('tabela.coluna.member_id', 'uuid|ordem=3|notnull=true|default=(none)'),
  ('tabela.coluna.status', 'text|ordem=4|notnull=true|default=''active''::text'),
  ('tabela.coluna.updated_at', 'timestamp with time zone|ordem=7|notnull=true|default=clock_timestamp()'),
  ('tabela.constraint.church_liturgy_leaders_added_by_user_id_fkey', 'FOREIGN KEY (added_by_user_id) REFERENCES auth.users(id) ON DELETE RESTRICT'),
  ('tabela.constraint.church_liturgy_leaders_church_id_fkey', 'FOREIGN KEY (church_id) REFERENCES app_private.churches(id) ON DELETE RESTRICT'),
  ('tabela.constraint.church_liturgy_leaders_church_member_fkey', 'FOREIGN KEY (church_id, member_id) REFERENCES app_private.members(church_id, id) ON DELETE RESTRICT'),
  ('tabela.constraint.church_liturgy_leaders_church_member_unique', 'UNIQUE (church_id, member_id)'),
  ('tabela.constraint.church_liturgy_leaders_pkey', 'PRIMARY KEY (id)'),
  ('tabela.constraint.church_liturgy_leaders_status_check', 'CHECK ((status = ANY (ARRAY[''active''::text, ''inactive''::text])))'),
  ('tabela.dono', 'postgres'),
  ('tabela.force_rls', 'true'),
  ('tabela.indice.church_liturgy_leaders_church_active_idx', 'CREATE INDEX church_liturgy_leaders_church_active_idx ON app_private.church_liturgy_leaders USING btree (church_id, member_id) WHERE (status = ''active''::text)'),
  ('tabela.indice.church_liturgy_leaders_church_member_unique', 'CREATE UNIQUE INDEX church_liturgy_leaders_church_member_unique ON app_private.church_liturgy_leaders USING btree (church_id, member_id)'),
  ('tabela.indice.church_liturgy_leaders_pkey', 'CREATE UNIQUE INDEX church_liturgy_leaders_pkey ON app_private.church_liturgy_leaders USING btree (id)'),
  ('tabela.policies.count', '0'),
  ('tabela.relacl', 'postgres=arwdDxtm/postgres'),
  ('tabela.rls', 'true');
