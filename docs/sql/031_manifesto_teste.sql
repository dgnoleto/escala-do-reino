-- ============================================================================
-- 031_manifesto_teste.sql
-- Manifesto do estado homologado da 031 no ambiente de TESTE
-- (yshmtmjqwwsjrclhaqaf), lido em 2026-12-27 com search_path = public.
--
-- Gerado pela consulta registrada em
-- docs/sql/ensaio/registro_coleta_manifesto_031.md, que emite as próprias
-- linhas do INSERT abaixo. Nenhum valor foi transcrito à mão.
--
-- A chave relacl é a ACL EFETIVA, coalesce(relacl, acldefault('r', relowner)),
-- e não a crua. O TESTE tem relacl nula nas duas tabelas e o PILOTO tem a mesma
-- ACL materializada; as duas são equivalentes em privilégio. O verify da 031
-- usa esse mesmo critério.
--
-- Uso: carregado dentro do ensaio transacional, antes da comparação, e também
-- por docs/sql/031_comparacao_posaplicacao.sql. Cria a tabela temporária
-- _manifesto_031 e não altera nenhum objeto permanente.
-- ============================================================================

create temporary table _manifesto_031 (
  chave text primary key,
  valor text not null
) on commit drop;

insert into _manifesto_031 (chave, valor) values
  ('func.app_private.touch_member_updated_at.args', ''),
  ('func.app_private.touch_member_updated_at.config', 'search_path=""'),
  ('func.app_private.touch_member_updated_at.dono', 'postgres'),
  ('func.app_private.touch_member_updated_at.md5', 'ce35bcc53e5842fff32bf07f2d7215c8'),
  ('func.app_private.touch_member_updated_at.proacl', '(null)'),
  ('func.app_private.touch_member_updated_at.secdef', 'false'),
  ('func.public.list_church_members_admin.args', 'p_church_id uuid, p_status_filter text, p_limit integer, p_offset integer'),
  ('func.public.list_church_members_admin.config', 'search_path="",statement_timeout=5s'),
  ('func.public.list_church_members_admin.dono', 'postgres'),
  ('func.public.list_church_members_admin.md5', '170b64dec27d70d63d9431513cee1e17'),
  ('func.public.list_church_members_admin.proacl', 'postgres=X/postgres,authenticated=X/postgres'),
  ('func.public.list_church_members_admin.secdef', 'true'),
  ('func.public.update_church_member_admin.args', 'p_church_id uuid, p_command_id uuid, p_member_id uuid, p_display_name text, p_expected_updated_at text'),
  ('func.public.update_church_member_admin.config', 'search_path="",statement_timeout=5s'),
  ('func.public.update_church_member_admin.dono', 'postgres'),
  ('func.public.update_church_member_admin.md5', 'afeb11a2a37d8e1e06582307253941e5'),
  ('func.public.update_church_member_admin.proacl', 'postgres=X/postgres,authenticated=X/postgres'),
  ('func.public.update_church_member_admin.secdef', 'true'),
  ('meta.search_path', 'public'),
  ('meta.server_version_major', '17'),
  ('tabela.church_access.coluna.church_id', 'uuid|ordem=2|notnull=true|default=(none)'),
  ('tabela.church_access.coluna.created_at', 'timestamp with time zone|ordem=12|notnull=true|default=statement_timestamp()'),
  ('tabela.church_access.coluna.granted_at', 'timestamp with time zone|ordem=9|notnull=true|default=statement_timestamp()'),
  ('tabela.church_access.coluna.granted_by_user_id', 'uuid|ordem=8|notnull=true|default=(none)'),
  ('tabela.church_access.coluna.id', 'uuid|ordem=1|notnull=true|default=gen_random_uuid()'),
  ('tabela.church_access.coluna.is_admin', 'boolean|ordem=6|notnull=true|default=false'),
  ('tabela.church_access.coluna.member_id', 'uuid|ordem=4|notnull=true|default=(none)'),
  ('tabela.church_access.coluna.onboarding_completed_at', 'timestamp with time zone|ordem=7|notnull=false|default=(none)'),
  ('tabela.church_access.coluna.revoked_at', 'timestamp with time zone|ordem=11|notnull=false|default=(none)'),
  ('tabela.church_access.coluna.revoked_by_user_id', 'uuid|ordem=10|notnull=false|default=(none)'),
  ('tabela.church_access.coluna.status', 'text|ordem=5|notnull=true|default=''active''::text'),
  ('tabela.church_access.coluna.updated_at', 'timestamp with time zone|ordem=13|notnull=true|default=statement_timestamp()'),
  ('tabela.church_access.coluna.user_id', 'uuid|ordem=3|notnull=true|default=(none)'),
  ('tabela.church_access.constraint.church_access_church_id_fkey', 'FOREIGN KEY (church_id) REFERENCES app_private.churches(id) ON DELETE RESTRICT'),
  ('tabela.church_access.constraint.church_access_granted_by_user_id_fkey', 'FOREIGN KEY (granted_by_user_id) REFERENCES auth.users(id) ON DELETE RESTRICT'),
  ('tabela.church_access.constraint.church_access_member_fk', 'FOREIGN KEY (church_id, member_id) REFERENCES app_private.members(church_id, id) ON DELETE RESTRICT'),
  ('tabela.church_access.constraint.church_access_member_unique', 'UNIQUE (church_id, member_id)'),
  ('tabela.church_access.constraint.church_access_onboarding_required', 'CHECK (((status <> ''active''::text) OR (onboarding_completed_at IS NOT NULL)))'),
  ('tabela.church_access.constraint.church_access_pkey', 'PRIMARY KEY (id)'),
  ('tabela.church_access.constraint.church_access_revocation_state', 'CHECK ((((status = ''active''::text) AND (revoked_at IS NULL) AND (revoked_by_user_id IS NULL)) OR ((status = ''revoked''::text) AND (revoked_at IS NOT NULL) AND (revoked_by_user_id IS NOT NULL))))'),
  ('tabela.church_access.constraint.church_access_revocation_time', 'CHECK ((revoked_at >= granted_at))'),
  ('tabela.church_access.constraint.church_access_revoked_by_user_id_fkey', 'FOREIGN KEY (revoked_by_user_id) REFERENCES auth.users(id) ON DELETE RESTRICT'),
  ('tabela.church_access.constraint.church_access_status_check', 'CHECK ((status = ANY (ARRAY[''active''::text, ''revoked''::text])))'),
  ('tabela.church_access.constraint.church_access_user_id_fkey', 'FOREIGN KEY (user_id) REFERENCES auth.users(id) ON DELETE RESTRICT'),
  ('tabela.church_access.constraint.church_access_user_unique', 'UNIQUE (church_id, user_id)'),
  ('tabela.church_access.dono', 'postgres'),
  ('tabela.church_access.force_rls', 'false'),
  ('tabela.church_access.indice.church_access_grantor_idx', 'CREATE INDEX church_access_grantor_idx ON app_private.church_access USING btree (granted_by_user_id)'),
  ('tabela.church_access.indice.church_access_member_unique', 'CREATE UNIQUE INDEX church_access_member_unique ON app_private.church_access USING btree (church_id, member_id)'),
  ('tabela.church_access.indice.church_access_pkey', 'CREATE UNIQUE INDEX church_access_pkey ON app_private.church_access USING btree (id)'),
  ('tabela.church_access.indice.church_access_revoker_idx', 'CREATE INDEX church_access_revoker_idx ON app_private.church_access USING btree (revoked_by_user_id) WHERE (revoked_by_user_id IS NOT NULL)'),
  ('tabela.church_access.indice.church_access_single_active_admin_idx', 'CREATE UNIQUE INDEX church_access_single_active_admin_idx ON app_private.church_access USING btree (user_id) WHERE ((is_admin = true) AND (status = ''active''::text))'),
  ('tabela.church_access.indice.church_access_user_idx', 'CREATE INDEX church_access_user_idx ON app_private.church_access USING btree (user_id)'),
  ('tabela.church_access.indice.church_access_user_unique', 'CREATE UNIQUE INDEX church_access_user_unique ON app_private.church_access USING btree (church_id, user_id)'),
  ('tabela.church_access.policies.count', '0'),
  ('tabela.church_access.relacl_efetiva', 'postgres=arwdDxtm/postgres'),
  ('tabela.church_access.rls', 'true'),
  ('tabela.members.coluna.church_id', 'uuid|ordem=2|notnull=true|default=(none)'),
  ('tabela.members.coluna.created_at', 'timestamp with time zone|ordem=6|notnull=true|default=statement_timestamp()'),
  ('tabela.members.coluna.created_by_user_id', 'uuid|ordem=5|notnull=true|default=(none)'),
  ('tabela.members.coluna.display_name', 'text|ordem=3|notnull=true|default=(none)'),
  ('tabela.members.coluna.id', 'uuid|ordem=1|notnull=true|default=gen_random_uuid()'),
  ('tabela.members.coluna.status', 'text|ordem=4|notnull=true|default=''active''::text'),
  ('tabela.members.coluna.updated_at', 'timestamp with time zone|ordem=7|notnull=true|default=statement_timestamp()'),
  ('tabela.members.constraint.members_church_id_fkey', 'FOREIGN KEY (church_id) REFERENCES app_private.churches(id) ON DELETE RESTRICT'),
  ('tabela.members.constraint.members_church_id_id_unique', 'UNIQUE (church_id, id)'),
  ('tabela.members.constraint.members_created_by_user_id_fkey', 'FOREIGN KEY (created_by_user_id) REFERENCES auth.users(id) ON DELETE RESTRICT'),
  ('tabela.members.constraint.members_display_name_valid', 'CHECK (((display_name = btrim(display_name)) AND ((char_length(display_name) >= 1) AND (char_length(display_name) <= 120))))'),
  ('tabela.members.constraint.members_pkey', 'PRIMARY KEY (id)'),
  ('tabela.members.constraint.members_status_check', 'CHECK ((status = ANY (ARRAY[''active''::text, ''inactive''::text])))'),
  ('tabela.members.dono', 'postgres'),
  ('tabela.members.force_rls', 'false'),
  ('tabela.members.indice.members_author_idx', 'CREATE INDEX members_author_idx ON app_private.members USING btree (created_by_user_id)'),
  ('tabela.members.indice.members_church_id_id_unique', 'CREATE UNIQUE INDEX members_church_id_id_unique ON app_private.members USING btree (church_id, id)'),
  ('tabela.members.indice.members_church_status_idx', 'CREATE INDEX members_church_status_idx ON app_private.members USING btree (church_id, status)'),
  ('tabela.members.indice.members_pkey', 'CREATE UNIQUE INDEX members_pkey ON app_private.members USING btree (id)'),
  ('tabela.members.policies.count', '0'),
  ('tabela.members.relacl_efetiva', 'postgres=arwdDxtm/postgres'),
  ('tabela.members.rls', 'true'),
  ('trigger.church_access.church_access_protect_last_admin.def', 'CREATE TRIGGER church_access_protect_last_admin BEFORE DELETE OR UPDATE ON app_private.church_access FOR EACH ROW EXECUTE FUNCTION app_private.protect_last_active_admin()'),
  ('trigger.church_access.church_access_protect_last_admin.tgenabled', 'O'),
  ('trigger.church_access.church_access_protect_last_admin.tgtype', '27'),
  ('trigger.church_access.church_access_touch_updated_at.def', 'CREATE TRIGGER church_access_touch_updated_at BEFORE UPDATE ON app_private.church_access FOR EACH ROW EXECUTE FUNCTION app_private.touch_updated_at()'),
  ('trigger.church_access.church_access_touch_updated_at.tgenabled', 'O'),
  ('trigger.church_access.church_access_touch_updated_at.tgtype', '19'),
  ('trigger.members.members_protect_last_admin.def', 'CREATE TRIGGER members_protect_last_admin BEFORE DELETE OR UPDATE ON app_private.members FOR EACH ROW EXECUTE FUNCTION app_private.protect_last_active_admin_member()'),
  ('trigger.members.members_protect_last_admin.tgenabled', 'O'),
  ('trigger.members.members_protect_last_admin.tgtype', '27'),
  ('trigger.members.members_touch_updated_at.def', 'CREATE TRIGGER members_touch_updated_at BEFORE UPDATE ON app_private.members FOR EACH ROW EXECUTE FUNCTION app_private.touch_member_updated_at()'),
  ('trigger.members.members_touch_updated_at.tgenabled', 'O'),
  ('trigger.members.members_touch_updated_at.tgtype', '19');
