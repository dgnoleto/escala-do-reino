-- ============================================================================
-- ensaio_031_transacional.sql
-- Ensaio transacional da migração 031 (#147), somente para execução com
-- autorização expressa do responsável, sem COMMIT (encerra em ROLLBACK).
-- Origens concatenadas (sem alteração):
--   * docs/sql/031_update_church_member_admin.sql
--     SHA-256: F2ED8D9D5906B0976E19587A79AAA5AC0C36C76201E2846158407E53D8786CAB
--   * docs/sql/031_verify_update_church_member_admin.sql
--     SHA-256: 50F014DA4EA869E94B9CD1A536A3F52B51C57D93806EC72C0AAFDFED9D43BE80
-- ============================================================================

begin;

do $$
declare
  v_user text := current_user;
  v_search_path text := current_setting('search_path');
begin
  if v_user <> 'postgres' then
    raise exception 'Papel executor inesperado: current_user=% (esperado: postgres). Abortando antes de qualquer alteracao.', v_user;
  end if;

  if 'auth' = any(current_schemas(false)) or not ('public' = any(current_schemas(false))) then
    raise exception 'search_path incompativel na conexao executora: search_path=% (esperado: incluir public e nao incluir auth). Abortando antes de qualquer alteracao.', v_search_path;
  end if;
end
$$;

-- ============================================================================
-- 031_update_church_member_admin.sql
-- Issue #147: Editar nome de membro somente para administrador
-- Revisão corretiva 5 — remoção da edição de e-mail e alteração de convites
-- conforme Issue #164 (Backlog), mantendo edição de nome e recusas de servidor.
--
-- REGISTRO DE NUMERAÇÃO E MUDANÇA DE ASSINATURA:
--   - A assinatura de `public.update_church_member_admin` mudou de 6 argumentos
--     `(uuid, uuid, uuid, text, text, text)` para 5 argumentos
--     `(uuid, uuid, uuid, text, text)` com a retirada do parâmetro de e-mail.
--   - A numeração `031` é mantida com registro explícito porque a migração 031
--     ainda não foi aplicada no ambiente piloto (`jvpctgqudvjealzileib`).
--   - Por segurança operacional (idempotência caso a assinatura antiga de 6
--     argumentos tenha existido em laboratório), executa `DROP FUNCTION IF EXISTS`
--     da assinatura antiga antes de criar a assinatura canônica de 5 argumentos.
--
-- Ambiente alvo: teste (yshmtmjqwwsjrclhaqaf) — NÃO aplicar no piloto
-- (jvpctgqudvjealzileib) sem preflight agregado autorizado (031_preflight),
-- revisão independente do Codex e autorização expressa do responsável.
--
-- MECANISMO DE REVISÃO OTIMISTA MONOTÔNICA:
--   - Avança estritamente `app_private.members.updated_at` com
--     `greatest(clock_timestamp(), m.updated_at + interval '1 microsecond')`,
--     alinhado ao trigger monotônico já existente da SQL 013
--     (`members_touch_updated_at` -> `app_private.touch_member_updated_at()`),
--     mantendo o contrato `p_expected_updated_at` consumido pela UI e pelas
--     RPCs 013/016/018.
--   - Não depende de `statement_timestamp()`: mesmo em chamadas consecutivas
--     no mesmo comando SQL ou no mesmo microssegundo, `m.updated_at` avança no
--     mínimo +1 µs.
--   - Defesa em profundidade: o avanço monotônico é aplicado no próprio UPDATE,
--     reforçado pelo trigger `members_touch_updated_at` (verificado em `031_verify`),
--     devolvido via `RETURNING m.updated_at INTO v_now`, e protegido por guarda
--     em tempo de execução (`if v_now <= v_target_member.updated_at then raise`).
--
-- REGRA DE NOME OBRIGATÓRIO (alinhada a src/utils/memberCommandService.js):
--   - Normaliza em Unicode NFC (`normalize(p_display_name, NFC)`).
--   - Remove espaços em branco Unicode nas bordas (incluindo espaço ASCII,
--     tabulação `\t`, quebras de linha `\n`/`\r`, `\f`, tabulação vertical `\u000B`,
--     NBSP `\u00A0`, espaços Unicode `\u1680`, `\u2000-\u200A`, `\u2028`, `\u2029`,
--     `\u202F`, `\u205F`, `\u3000` e BOM `\uFEFF`), equivalente a `String.prototype.trim()`.
--   - Conta o comprimento em Unicode code points (`char_length(v_name_clean)`),
--     exigindo entre 1 e 120 code points (alinhado a `Array.from(...).length`).
--
-- ORDEM FÍSICA GLOBAL DE LOCKS (que sustentam a autoridade administrativa):
--   0. Pré-checagem somente leitura de autoridade administrativa (sem locks -> 42501 uniforme)
--   1. pg_advisory_xact_lock(hashtext(v_user_id::text), hashtext(p_command_id::text))          [Comando]
--   2. pg_advisory_xact_lock(hashtext('church_admin_continuity'), hashtext(p_church_id::text)) [Continuidade 016/028]
--   3. auth.users (conta do operador, FOR SHARE)                                                [Conta operador]
--   4. app_private.churches (igreja ativa, FOR SHARE)                                           [Igreja]
--   5. app_private.members (membro do operador, FOR SHARE ou FOR UPDATE em autoedição)          [Membro operador]
--   6. app_private.church_access (vínculo do operador, FOR SHARE) -> revalidação 42501          [Vínculo operador]
--   7. Verificação de recibo idempotente em app_private.command_receipts (após autoridade)
--   8. app_private.members (membro alvo, FOR UPDATE, se <> operador)                            [Membro alvo]
--
-- GARANTIAS DE ESCOPO:
--   - NUNCA altera `auth.users`.
--   - NUNCA lê nem altera `app_private.access_invitations` (convites pendentes,
--     expirados ou revogados permanecem estritamente intocados).
--   - NÃO altera `public.list_church_members_admin` (mantém a baseline 018/#86).
-- ============================================================================


-- Remove eventual assinatura anterior (6 argumentos) para evitar sobrecarga órfã
drop function if exists public.update_church_member_admin(uuid, uuid, uuid, text, text, text);

-- ----------------------------------------------------------------------------
-- public.update_church_member_admin(...)
-- Edição exclusiva de nome de membro por administrador ativo da igreja.
-- - Nunca altera auth.users nem app_private.access_invitations.
-- - Precondição otimista p_expected_updated_at obrigatória.
-- ----------------------------------------------------------------------------
create or replace function public.update_church_member_admin(
  p_church_id uuid,
  p_command_id uuid,
  p_member_id uuid,
  p_display_name text,
  p_expected_updated_at text
)
returns table (
  command_id uuid,
  action text,
  church_id uuid,
  result_member_id uuid,
  result_payload jsonb,
  created_at timestamptz
)
language plpgsql
security definer
set search_path = ''
set statement_timeout = '5s'
as $$
declare
  v_user_id uuid;
  v_caller_member_id uuid;
  v_caller_access_ok boolean := false;
  v_name_clean text;
  v_expected_ver text;
  v_caller_member app_private.members%rowtype;
  v_target_member app_private.members%rowtype;
  v_params_hash bytea;
  v_existing_receipt record;
  v_current_updated_at_iso text;
  v_now timestamptz;
  v_payload jsonb;
  c_action constant text := 'update_church_member_admin';
  c_auth_err constant text := 'Acesso administrativo não autorizado nesta igreja.';
begin
  if current_setting('transaction_isolation') <> 'read committed' then
    raise exception 'Esta operação exige READ COMMITTED.' using errcode = '42501';
  end if;

  v_user_id := (select auth.uid());
  if v_user_id is null then
    raise exception 'Não autenticado.' using errcode = '28000';
  end if;

  if p_church_id is null or p_command_id is null or p_member_id is null or p_display_name is null then
    raise exception 'Parâmetros obrigatórios ausentes.' using errcode = '22004';
  end if;

  v_expected_ver := btrim(coalesce(p_expected_updated_at, ''));
  if char_length(v_expected_ver) = 0 then
    raise exception 'Precondição de versão (p_expected_updated_at) é obrigatória.' using errcode = '22004';
  end if;

  -- Normalização Unicode NFC + remoção de espaços em branco Unicode nas bordas (incluindo tabulação)
  -- e contagem em Unicode code points (char_length), alinhada a src/utils/memberCommandService.js.
  v_name_clean := pg_catalog.regexp_replace(
    normalize(p_display_name, NFC),
    E'^[ \t\n\r\f\u000B\u00A0\u1680\u2000-\u200A\u2028\u2029\u202F\u205F\u3000\uFEFF]+|[ \t\n\r\f\u000B\u00A0\u1680\u2000-\u200A\u2028\u2029\u202F\u205F\u3000\uFEFF]+$',
    '',
    'g'
  );
  if char_length(v_name_clean) < 1 or char_length(v_name_clean) > 120 then
    raise exception 'O nome do membro deve ter entre 1 e 120 caracteres.' using errcode = '23514';
  end if;

  -- [Passo 0] Pré-checagem somente leitura sem locks: igreja inexistente, inativa ou não-admin -> 42501 uniforme
  select ca.member_id
  into v_caller_member_id
  from app_private.church_access ca
  join auth.users u on u.id = ca.user_id
  join app_private.churches c on c.id = ca.church_id
  join app_private.members m on m.church_id = ca.church_id and m.id = ca.member_id
  where ca.church_id = p_church_id
    and ca.user_id = v_user_id
    and ca.is_admin = true
    and ca.status = 'active'
    and ca.onboarding_completed_at is not null
    and c.status = 'active'
    and m.status = 'active'
    and u.email_confirmed_at is not null
    and u.deleted_at is null
    and not coalesce(u.is_anonymous, false)
    and (u.banned_until is null or u.banned_until <= clock_timestamp());

  if v_caller_member_id is null then
    raise exception '%', c_auth_err using errcode = '42501';
  end if;

  -- [Lock 1] Advisory lock de idempotência do comando
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtext(v_user_id::text), pg_catalog.hashtext(p_command_id::text));

  -- [Lock 2] Gate global de continuidade administrativa da igreja (SQL 016 / 028)
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtext('church_admin_continuity'), pg_catalog.hashtext(p_church_id::text));

  -- [Lock 3] Conta Auth do operador (FOR SHARE)
  perform 1
  from auth.users u
  where u.id = v_user_id
    and u.email_confirmed_at is not null
    and u.deleted_at is null
    and not coalesce(u.is_anonymous, false)
    and (u.banned_until is null or u.banned_until <= clock_timestamp())
  for share;

  if not found then
    raise exception '%', c_auth_err using errcode = '42501';
  end if;

  -- [Lock 4] Igreja ativa (FOR SHARE)
  perform 1
  from app_private.churches c
  where c.id = p_church_id
    and c.status = 'active'
  for share;

  if not found then
    raise exception '%', c_auth_err using errcode = '42501';
  end if;

  -- Releitura do member_id do operador após o gate administrativo
  select ca.member_id
  into v_caller_member_id
  from app_private.church_access ca
  where ca.church_id = p_church_id
    and ca.user_id = v_user_id
    and ca.is_admin = true
    and ca.status = 'active'
    and ca.onboarding_completed_at is not null;

  if v_caller_member_id is null then
    raise exception '%', c_auth_err using errcode = '42501';
  end if;

  -- [Lock 5] Membro do operador (membro ANTES do vínculo; FOR UPDATE direto se autoedição)
  if p_member_id = v_caller_member_id then
    select m.* into v_caller_member
    from app_private.members m
    where m.church_id = p_church_id
      and m.id = v_caller_member_id
    for update;
  else
    select m.* into v_caller_member
    from app_private.members m
    where m.church_id = p_church_id
      and m.id = v_caller_member_id
    for share;
  end if;

  if v_caller_member.id is null or v_caller_member.status <> 'active' then
    raise exception '%', c_auth_err using errcode = '42501';
  end if;

  -- [Lock 6] Vínculo de acesso do operador (FOR SHARE)
  select true
  into v_caller_access_ok
  from app_private.church_access ca
  where ca.church_id = p_church_id
    and ca.user_id = v_user_id
    and ca.member_id = v_caller_member_id
    and ca.is_admin = true
    and ca.status = 'active'
    and ca.onboarding_completed_at is not null
  for share;

  if not coalesce(v_caller_access_ok, false) then
    raise exception '%', c_auth_err using errcode = '42501';
  end if;

  -- [Passo 7] Idempotência após confirmação definitiva da autoridade vigente (hash sem e-mail)
  v_params_hash := pg_catalog.sha256(convert_to(jsonb_build_object(
    'action', c_action,
    'church_id', p_church_id,
    'member_id', p_member_id,
    'display_name', v_name_clean,
    'expected_updated_at', v_expected_ver
  )::text, 'UTF8'));

  select cr.command_id, cr.action, cr.church_id, cr.result_member_id, cr.result_payload, cr.created_at, cr.params_hash
  into v_existing_receipt
  from app_private.command_receipts cr
  where cr.user_id = v_user_id
    and cr.command_id = p_command_id;

  if v_existing_receipt.command_id is not null then
    if v_existing_receipt.action <> c_action
       or v_existing_receipt.church_id <> p_church_id
       or v_existing_receipt.params_hash <> v_params_hash then
      raise exception 'Comando já utilizado com parâmetros diferentes.' using errcode = '23505';
    end if;

    return query
    select v_existing_receipt.command_id,
           v_existing_receipt.action,
           v_existing_receipt.church_id,
           v_existing_receipt.result_member_id,
           v_existing_receipt.result_payload,
           v_existing_receipt.created_at;
    return;
  end if;

  -- [Lock 8] Membro alvo (somente após autorização e não-replay)
  if p_member_id = v_caller_member_id then
    v_target_member := v_caller_member;
  else
    select m.* into v_target_member
    from app_private.members m
    where m.church_id = p_church_id
      and m.id = p_member_id
    for update;
  end if;

  if v_target_member.id is null then
    raise exception 'Membro não encontrado nesta igreja.' using errcode = 'P0002';
  end if;

  if v_target_member.status <> 'active' then
    raise exception 'Não é possível editar um membro inativo. Restaure-o antes de editar.' using errcode = 'P0019';
  end if;

  -- Controle de concorrência otimista obrigatório
  v_current_updated_at_iso := to_char(v_target_member.updated_at at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US"Z"');
  if v_current_updated_at_iso <> v_expected_ver then
    raise exception 'Cadastro do membro foi modificado por outro operador. Recarregue a lista antes de salvar.' using errcode = 'P0019';
  end if;

  -- Avanço monotônico estrito da revisão efetiva do membro (independente de statement_timestamp()):
  -- garante que múltiplas chamadas dentro do mesmo comando SQL/bloco DO sempre avancem
  -- updated_at em pelo menos +1 microssegundo, fazendo qualquer reutilização da versão
  -- anterior falhar com P0019.
  update app_private.members as m
  set display_name = v_name_clean,
      updated_at = greatest(clock_timestamp(), m.updated_at + interval '1 microsecond')
  where m.church_id = p_church_id
    and m.id = p_member_id
  returning m.updated_at into v_now;

  if v_now is null or v_now <= v_target_member.updated_at then
    raise exception 'Falha interna: revisão monotônica updated_at não avançou após atualização.' using errcode = 'P0001';
  end if;

  -- Recibo canônico da edição de nome
  v_payload := jsonb_build_object(
    'member_id', p_member_id,
    'display_name', v_name_clean,
    'status', v_target_member.status,
    'updated_at', to_char(v_now at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US"Z"')
  );

  insert into app_private.audit_entries (
    church_id,
    action,
    actor_user_id,
    actor_source,
    maintenance_operator,
    target_type,
    target_id,
    details,
    occurred_at
  ) values (
    p_church_id,
    c_action,
    v_user_id,
    'application',
    null,
    'member',
    p_member_id,
    jsonb_build_object(
      'member_id', p_member_id,
      'previous_display_name', v_target_member.display_name,
      'new_display_name', v_name_clean,
      'updated_at', to_char(v_now at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US"Z"')
    ),
    v_now
  );

  insert into app_private.command_receipts (
    church_id,
    user_id,
    command_id,
    action,
    params_hash,
    result_member_id,
    result_entity_id,
    result_payload,
    created_at
  ) values (
    p_church_id,
    v_user_id,
    p_command_id,
    c_action,
    v_params_hash,
    p_member_id,
    p_member_id,
    v_payload,
    v_now
  );

  return query
  select p_command_id, c_action, p_church_id, p_member_id, v_payload, v_now;
end;
$$;

alter function public.update_church_member_admin(uuid, uuid, uuid, text, text) owner to postgres;
revoke all on function public.update_church_member_admin(uuid, uuid, uuid, text, text) from public, anon, service_role;
grant execute on function public.update_church_member_admin(uuid, uuid, uuid, text, text) to authenticated;


-- ============================================================================
-- 031_verify_update_church_member_admin.sql
-- Verificação assertiva (allowlist + conjunto completo de constraints do escopo)
-- Migration 031 (Issue #147 / #164) — Revisão corretiva 5 (somente edição de nome)
--
-- DELIMITAÇÃO EXPLÍCITA DE ESCOPO COBERTO POR ESTE VERIFY:
--   Cobre 100% dos objetos alterados ou diretamente dependentes da migração 031:
--     1. Conjunto COMPLETO de constraints (contagem exata + `pg_get_constraintdef`)
--        nas 2 tabelas no escopo da 031:
--        - `app_private.members`: 6/6 constraints da baseline (sem coluna adicional);
--        - `app_private.church_access`: 12/12 constraints (incluindo
--          `church_access_revocation_time`).
--     2. Trigger monotônico `members_touch_updated_at` (`tgenabled = 'O'`) e função
--        `app_private.touch_member_updated_at()` garantindo avanço de `updated_at`
--        independente de `statement_timestamp()`.
--     3. RLS e `relacl` de `app_private.members` sob allowlist ESTRITA `('postgres')`
--        (`relacl` efetivo = `{postgres=arwdDxtm/postgres}`). Nenhuma exceção
--        não confirmada para `supabase_admin` é aceita silenciosamente.
--     4. Conjunto completo das 2 RPCs verificadas (`update_church_member_admin` com
--        assinatura canônica de 5 argumentos e `list_church_members_admin`):
--        sobrecargas = 1, assinatura canônica, dono `postgres`, `SECURITY DEFINER`,
--        `search_path=""`, `statement_timeout=5s`, `proacl` exato
--        `{postgres=X/postgres,authenticated=X/postgres}` e ausência absoluta de
--        `UPDATE auth.users` ou escrita em `app_private.access_invitations`.
--     5. Inventário exaustivo do universo `SECURITY DEFINER` em `public` e
--        `app_private` + checagem de `MAINTAIN`, privilégios de tabela (incluindo
--        `service_role`).
--   Fora do escopo deste verify: tabelas e RPCs de outros módulos (cobertos pelos
--   respectivos scripts de verify do baseline e pelo preflight de catálogo #58).
-- ============================================================================

do $$
declare
  v_oid oid;
  v_owner text;
  v_secdef boolean;
  v_config text[];
  v_proacl aclitem[];
  v_relrowsec boolean;
  v_relowner_oid oid;
  v_relacl aclitem[];
  v_effective_relacl aclitem[];
  v_overload_count integer;
  v_unexpected_grants text;
  v_actual_def text;
  v_actual_count integer;
  v_expected_tgfoid oid;
  v_actual_tgtype smallint;
  v_actual_tgfoid oid;
  v_actual_tgdef text;
  v_trigger_fn_def text;
  v_update_fn_def text;
  v_inventory_count integer := 0;
  v_uncovered_writers text;
  v_fn_name text;
  v_fn_sig text;
  v_con record;
  v_tbl_count record;
  v_expected_names text[] := array[
    'update_church_member_admin',
    'list_church_members_admin'
  ];
  v_expected_sigs text[] := array[
    'public.update_church_member_admin(uuid,uuid,uuid,text,text)',
    'public.list_church_members_admin(uuid,text,integer,integer)'
  ];
begin
  -- 1. Contagem total de constraints por tabela (garante 100% de cobertura sem constraints extras não auditadas)
  for v_tbl_count in
    select * from (values
      ('app_private.members', 6),
      ('app_private.church_access', 12)
    ) as tc(tbl_name, expected_total)
  loop
    select count(*) into v_actual_count
    from pg_constraint
    where conrelid = v_tbl_count.tbl_name::regclass;

    if v_actual_count <> v_tbl_count.expected_total then
      raise exception 'VERIFY 031 FALHOU: contagem de constraints divergente em % (esperado=%, obtido=%).',
        v_tbl_count.tbl_name, v_tbl_count.expected_total, v_actual_count;
    end if;
  end loop;

  -- 2. Definições exatas de TODAS as 18 constraints (6 members + 12 church_access)
  for v_con in
    select *
    from (values
      -- app_private.members (6/6 — baseline intacta)
      ('app_private.members', 'members_pkey', 'p',
       'PRIMARY KEY (id)'),
      ('app_private.members', 'members_church_id_fkey', 'f',
       'FOREIGN KEY (church_id) REFERENCES app_private.churches(id) ON DELETE RESTRICT'),
      ('app_private.members', 'members_church_id_id_unique', 'u',
       'UNIQUE (church_id, id)'),
      ('app_private.members', 'members_created_by_user_id_fkey', 'f',
       'FOREIGN KEY (created_by_user_id) REFERENCES auth.users(id) ON DELETE RESTRICT'),
      ('app_private.members', 'members_display_name_valid', 'c',
       'CHECK (((display_name = btrim(display_name)) AND ((char_length(display_name) >= 1) AND (char_length(display_name) <= 120))))'),
      ('app_private.members', 'members_status_check', 'c',
       'CHECK ((status = ANY (ARRAY[''active''::text, ''inactive''::text])))'),
      -- app_private.church_access (12/12)
      ('app_private.church_access', 'church_access_pkey', 'p',
       'PRIMARY KEY (id)'),
      ('app_private.church_access', 'church_access_church_id_fkey', 'f',
       'FOREIGN KEY (church_id) REFERENCES app_private.churches(id) ON DELETE RESTRICT'),
      ('app_private.church_access', 'church_access_granted_by_user_id_fkey', 'f',
       'FOREIGN KEY (granted_by_user_id) REFERENCES auth.users(id) ON DELETE RESTRICT'),
      ('app_private.church_access', 'church_access_member_fk', 'f',
       'FOREIGN KEY (church_id, member_id) REFERENCES app_private.members(church_id, id) ON DELETE RESTRICT'),
      ('app_private.church_access', 'church_access_revoked_by_user_id_fkey', 'f',
       'FOREIGN KEY (revoked_by_user_id) REFERENCES auth.users(id) ON DELETE RESTRICT'),
      ('app_private.church_access', 'church_access_user_id_fkey', 'f',
       'FOREIGN KEY (user_id) REFERENCES auth.users(id) ON DELETE RESTRICT'),
      ('app_private.church_access', 'church_access_member_unique', 'u',
       'UNIQUE (church_id, member_id)'),
      ('app_private.church_access', 'church_access_user_unique', 'u',
       'UNIQUE (church_id, user_id)'),
      ('app_private.church_access', 'church_access_onboarding_required', 'c',
       'CHECK (((status <> ''active''::text) OR (onboarding_completed_at IS NOT NULL)))'),
      ('app_private.church_access', 'church_access_revocation_state', 'c',
       'CHECK ((((status = ''active''::text) AND (revoked_at IS NULL) AND (revoked_by_user_id IS NULL)) OR ((status = ''revoked''::text) AND (revoked_at IS NOT NULL) AND (revoked_by_user_id IS NOT NULL))))'),
      ('app_private.church_access', 'church_access_revocation_time', 'c',
       'CHECK ((revoked_at >= granted_at))'),
      ('app_private.church_access', 'church_access_status_check', 'c',
       'CHECK ((status = ANY (ARRAY[''active''::text, ''revoked''::text])))')
    ) as t(tbl_name, con_name, con_type, expected_def)
  loop
    select pg_get_constraintdef(c.oid)
    into v_actual_def
    from pg_constraint c
    where c.conrelid = v_con.tbl_name::regclass
      and c.conname = v_con.con_name
      and c.contype = v_con.con_type
      and c.convalidated = true;

    if v_actual_def is null then
      raise exception 'VERIFY 031 FALHOU: constraint %.% (tipo %) ausente ou não validada.',
        v_con.tbl_name, v_con.con_name, v_con.con_type;
    end if;

    if v_actual_def <> v_con.expected_def then
      raise exception 'VERIFY 031 FALHOU: definição divergente em %.%. Esperado=[%] Obtido=[%].',
        v_con.tbl_name, v_con.con_name, v_con.expected_def, v_actual_def;
    end if;
  end loop;

  -- 3. Trigger monotônico members_touch_updated_at:
  --    Confere BEFORE UPDATE FOR EACH ROW (tgtype = 19), tgenabled = 'O',
  --    ligação exata de tgfoid à função canônica app_private.touch_member_updated_at() (SQL 013),
  --    definição exata de pg_get_triggerdef e corpo monotônico com clock_timestamp().
  v_expected_tgfoid := to_regprocedure('app_private.touch_member_updated_at()');
  if v_expected_tgfoid is null then
    raise exception 'VERIFY 031 FALHOU: função canônica app_private.touch_member_updated_at() ausente no catálogo.';
  end if;

  select tg.tgtype, tg.tgfoid, pg_get_triggerdef(tg.oid)
  into v_actual_tgtype, v_actual_tgfoid, v_actual_tgdef
  from pg_trigger tg
  where tg.tgrelid = 'app_private.members'::regclass
    and tg.tgname = 'members_touch_updated_at'
    and tg.tgenabled = 'O'
    and not tg.tgisinternal;

  if not found then
    raise exception 'VERIFY 031 FALHOU: trigger members_touch_updated_at ausente ou desabilitado em app_private.members.';
  end if;

  if v_actual_tgtype <> 19 then
    raise exception 'VERIFY 031 FALHOU: trigger members_touch_updated_at não é BEFORE UPDATE FOR EACH ROW (tgtype esperado=19, obtido=%).', v_actual_tgtype;
  end if;

  if v_actual_tgfoid <> v_expected_tgfoid then
    raise exception 'VERIFY 031 FALHOU: trigger members_touch_updated_at ligado a função divergente (tgfoid esperado=% [%], obtido=% [%]).',
      v_expected_tgfoid, v_expected_tgfoid::regprocedure, v_actual_tgfoid, v_actual_tgfoid::regprocedure;
  end if;

  if v_actual_tgdef <> 'CREATE TRIGGER members_touch_updated_at BEFORE UPDATE ON app_private.members FOR EACH ROW EXECUTE FUNCTION app_private.touch_member_updated_at()' then
    raise exception 'VERIFY 031 FALHOU: definição divergente do trigger members_touch_updated_at: %', v_actual_tgdef;
  end if;

  select pg_get_functiondef(v_expected_tgfoid) into v_trigger_fn_def;
  if v_trigger_fn_def !~* 'greatest\(clock_timestamp\(\),\s*old\.updated_at\s*\+\s*interval\s*''1 microsecond''\)' then
    raise exception 'VERIFY 031 FALHOU: app_private.touch_member_updated_at() não aplica avanço monotônico estrito com clock_timestamp().';
  end if;

  -- 4. RLS e ACL efetiva sob allowlist ESTRITA ('postgres') em app_private.members
  select c.relowner, c.relrowsecurity, c.relacl
  into v_relowner_oid, v_relrowsec, v_relacl
  from pg_class c
  join pg_namespace n on n.oid = c.relnamespace
  where n.nspname = 'app_private'
    and c.relname = 'members';

  if pg_get_userbyid(v_relowner_oid) <> 'postgres' then
    raise exception 'VERIFY 031 FALHOU: dono de app_private.members deve ser postgres, obtido %.', pg_get_userbyid(v_relowner_oid);
  end if;

  if not coalesce(v_relrowsec, false) then
    raise exception 'VERIFY 031 FALHOU: RLS não habilitado em app_private.members.';
  end if;

  v_effective_relacl := coalesce(v_relacl, pg_catalog.acldefault('r', v_relowner_oid));

  select string_agg(
    case when a.grantee = 0 then 'PUBLIC' else a.grantee::regrole::text end || ':' || a.privilege_type,
    ', '
  )
  into v_unexpected_grants
  from aclexplode(v_effective_relacl) a
  where a.grantee = 0
     or a.grantee::regrole::text <> 'postgres';

  if v_unexpected_grants is not null then
    raise exception 'VERIFY 031 FALHOU: grants fora da allowlist estrita (somente postgres) em app_private.members (relacl): %', v_unexpected_grants;
  end if;

  -- 5. Guarda contra sobrecargas inesperadas (exatamente 1 assinatura por nome em public)
  foreach v_fn_name in array v_expected_names loop
    select count(*)
    into v_overload_count
    from pg_proc p
    join pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'public'
      and p.proname = v_fn_name;

    if v_overload_count <> 1 then
      raise exception 'VERIFY 031 FALHOU: quantidade de sobrecargas inesperada para public.% (esperado=1, obtido=%).', v_fn_name, v_overload_count;
    end if;
  end loop;

  -- 6. Assinatura exata, dono, SECURITY DEFINER, config e allowlist estrita em proacl
  foreach v_fn_sig in array v_expected_sigs loop
    begin
      v_oid := v_fn_sig::regprocedure;
    exception when others then
      raise exception 'VERIFY 031 FALHOU: assinatura canônica % não encontrada.', v_fn_sig;
    end;

    select pg_get_userbyid(p.proowner), p.prosecdef, p.proconfig, p.proacl
    into v_owner, v_secdef, v_config, v_proacl
    from pg_proc p
    where p.oid = v_oid;

    if v_owner <> 'postgres' then
      raise exception 'VERIFY 031 FALHOU: dono de % deve ser postgres, obtido %.', v_fn_sig, v_owner;
    end if;

    if not coalesce(v_secdef, false) then
      raise exception 'VERIFY 031 FALHOU: % deve ser SECURITY DEFINER.', v_fn_sig;
    end if;

    if not exists (
      select 1
      from unnest(coalesce(v_config, array[]::text[])) as cfg
      where cfg in ('search_path=""', 'search_path=')
    ) then
      raise exception 'VERIFY 031 FALHOU: % sem SET search_path = '''' (config=%).', v_fn_sig, v_config;
    end if;

    if not ('statement_timeout=5s' = any(coalesce(v_config, array[]::text[]))) then
      raise exception 'VERIFY 031 FALHOU: % sem SET statement_timeout = ''5s'' (config=%).', v_fn_sig, v_config;
    end if;

    if v_proacl is null then
      raise exception 'VERIFY 031 FALHOU: proacl NULL em % (concede EXECUTE implícito a PUBLIC).', v_fn_sig;
    end if;

    -- Allowlist estrita comparada com ACL aprovada do ambiente: {postgres=X/postgres,authenticated=X/postgres}
    select string_agg(
      case when a.grantee = 0 then 'PUBLIC' else a.grantee::regrole::text end
      || ':' || a.privilege_type
      || case when a.is_grantable then '(GRANTABLE)' else '' end,
      ', '
    )
    into v_unexpected_grants
    from aclexplode(v_proacl) a
    where a.grantee = 0
       or a.grantee::regrole::text not in ('postgres', 'authenticated')
       or (a.grantee::regrole::text = 'authenticated' and (a.privilege_type <> 'EXECUTE' or a.is_grantable));

    if v_unexpected_grants is not null then
      raise exception 'VERIFY 031 FALHOU: grants fora da allowlist aprovada em %: %', v_fn_sig, v_unexpected_grants;
    end if;

    if not has_function_privilege('authenticated', v_oid, 'EXECUTE') then
      raise exception 'VERIFY 031 FALHOU: % não possui EXECUTE concedido a authenticated.', v_fn_sig;
    end if;
  end loop;

  -- 7. Confirma ausência absoluta de UPDATE auth.users e de qualquer escrita em access_invitations
  v_update_fn_def := pg_get_functiondef('public.update_church_member_admin(uuid,uuid,uuid,text,text)'::regprocedure);
  if v_update_fn_def ~* 'update\s+auth\.users' then
    raise exception 'VERIFY 031 FALHOU: update_church_member_admin não pode conter UPDATE auth.users.';
  end if;
  if v_update_fn_def ~* '(insert\s+into|update\s+(only\s+)?|delete\s+from)\s*(app_private\.)?access_invitations' then
    raise exception 'VERIFY 031 FALHOU: update_church_member_admin não pode alterar app_private.access_invitations.';
  end if;

  -- 8. Cobertura 100% do universo SECURITY DEFINER (exaustiva, sem filtro textual):
  --    Garante que nenhuma função SECURITY DEFINER em public ou app_private possui
  --    proacl NULL ou EXECUTE concedido a PUBLIC (grantee = 0).
  select
    count(*),
    string_agg(n.nspname || '.' || p.proname || '(' || pg_get_function_identity_arguments(p.oid) || ')', ', ' order by 1)
      filter (where p.proacl is null or exists (select 1 from aclexplode(p.proacl) a where a.grantee = 0))
  into v_inventory_count, v_uncovered_writers
  from pg_proc p
  join pg_namespace n on n.oid = p.pronamespace
  where n.nspname in ('public', 'app_private')
    and p.prosecdef = true;

  if v_uncovered_writers is not null then
    raise exception 'VERIFY 031 FALHOU: função(ões) SECURITY DEFINER com proacl NULL ou EXECUTE para PUBLIC: %', v_uncovered_writers;
  end if;

  if v_inventory_count = 0 then
    raise exception 'VERIFY 031 FALHOU: universo SECURITY DEFINER retornou 0 funções.';
  end if;

  -- 9. Bloco 4.1 & 4.2: MAINTAIN e privilégios de tabela em app_private (incluindo service_role). Schemas expostos são conferidos manualmente no painel (DEPLOY_PROCEDURE_031.md, item 9).
  declare
    v_rel_priv_leaks text;
  begin
    select string_agg(n.nspname || '.' || c.relname, ', ' order by 1)
      into v_rel_priv_leaks
    from pg_class c
    join pg_namespace n on n.oid = c.relnamespace
    where n.nspname = 'app_private'
      and c.relkind in ('r', 'p', 'v', 'm', 'f')
      and (
        has_table_privilege('authenticated', c.oid, 'SELECT, INSERT, UPDATE, DELETE, TRUNCATE, REFERENCES, TRIGGER, MAINTAIN')
        or has_table_privilege('anon', c.oid, 'SELECT, INSERT, UPDATE, DELETE, TRUNCATE, REFERENCES, TRIGGER, MAINTAIN')
        or has_table_privilege('public', c.oid, 'SELECT, INSERT, UPDATE, DELETE, TRUNCATE, REFERENCES, TRIGGER, MAINTAIN')
        or has_table_privilege('service_role', c.oid, 'SELECT, INSERT, UPDATE, DELETE, TRUNCATE, REFERENCES, TRIGGER, MAINTAIN')
      );

    if v_rel_priv_leaks is not null then
      raise exception 'VERIFY 031 FALHOU: privilégio indevido (incl. MAINTAIN) em relação(ões) de app_private: %', v_rel_priv_leaks;
    end if;
  end;

  raise notice 'VERIFY 031 (#147) APROVADO: 18/18 constraints conferidas por definição (6 members + 12 church_access), trigger monotônico (tgfoid+tgtype=19), sobrecargas=1 (assinatura 5 args), allowlist ACL estrita, RLS, ausência de escrita em convites/auth.users, MAINTAIN e privilégios de tabela (incluindo service_role) e universo SECURITY DEFINER (% funções, 0 com PUBLIC/NULL) conferidos.', v_inventory_count;
end;
$$;

select 'ENSAIO_031_VERIFY_EDITADO_APROVADO_ANTES_DO_ROLLBACK' as resultado;

rollback;
