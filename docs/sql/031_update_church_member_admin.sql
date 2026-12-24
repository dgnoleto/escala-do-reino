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

begin;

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

commit;
