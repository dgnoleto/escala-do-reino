-- ==============================================================================
-- 036_event_item_musics.sql
-- Migração 036 — Issue #218 (31/12/2026)
-- Gravar no servidor as músicas de cada etapa litúrgica.
--
-- 1. app_private.event_items ganha a coluna musics: lista ordenada em jsonb.
-- 2. public.get_event_program (base: 026) devolve musics em cada item. É a única mudança nela.
-- 3. public.set_event_item_musics (nova) grava a lista inteira da etapa. Incluir, excluir e
--    reordenar são a mesma operação. Autoridade, estados, locks, recibo e concorrência
--    otimista seguem public.update_event_item (026).
--
-- Mudança só aditiva: o site anterior ignora a chave nova e continua funcionando.
--
-- Aplicação, em sessão nova e a partir da raiz do checkout, com PGCLIENTENCODING=UTF8:
--   psql -X -v ON_ERROR_STOP=1 "<conexão>" -f docs/sql/036_event_item_musics.sql
--
-- ATENÇÃO: tem COMMIT próprio. Não envolver em BEGIN ... ROLLBACK para ensaiar.
-- Ensaio em banco descartável: 036_rehearsal_event_item_musics.sql, depois desta migração.
-- NÃO executar em TESTE ou PILOTO sem revisão do Codex e autorização expressa.
-- ==============================================================================

begin;

-- Guarda de codificação (issue #195): aborta a transação antes de qualquer escrita.
do $preflight$
begin
  if current_setting('server_encoding') <> 'UTF8' or pg_client_encoding() <> 'UTF8' then
    raise exception 'Banco e conexao precisam usar UTF8 (client_encoding=%).', pg_client_encoding();
  end if;
end;
$preflight$;

set local lock_timeout = '5s';

-- Pré-condição: get_event_program precisa ter o corpo da 026. Se tiver sido alterada por fora,
-- parar em vez de sobrescrever. chr(13) é ignorado para não depender do fim de linha.
do $base$
declare
  v_hash text;
begin
  select md5(replace(p.prosrc, chr(13), '')) into v_hash
  from pg_catalog.pg_proc p
  where p.oid = to_regprocedure('public.get_event_program(uuid, uuid)');

  if v_hash is distinct from '91346a3c9723a8d2bbd6b0b01400175b' then
    raise exception 'public.get_event_program ausente ou diferente da 026 (md5=%). Parar e conferir.', v_hash;
  end if;
end;
$base$;

-- ------------------------------------------------------------------------------
-- 1. Coluna
-- ------------------------------------------------------------------------------
alter table app_private.event_items
  add column musics jsonb not null default '[]'::jsonb,
  add constraint ei_musics_array check (jsonb_typeof(musics) = 'array');

-- ------------------------------------------------------------------------------
-- 2. Leitura: public.get_event_program
-- ------------------------------------------------------------------------------
create or replace function public.get_event_program(
  p_church_id uuid,
  p_event_id uuid
)
returns table (
  event jsonb,
  items jsonb
)
language plpgsql
stable
security definer
set search_path = ''
set statement_timeout = '5s'
as $function$
declare
  v_user_id uuid;
  v_caller_member_id uuid;
  v_is_admin boolean;
  v_event app_private.events%rowtype;
  v_liturgy_leader_name text;
  v_event_json jsonb;
  v_items_json jsonb;
begin
  -- 1. Autenticação obrigatória
  v_user_id := (select auth.uid());
  if v_user_id is null then
    raise exception 'Não autenticado.' using errcode = '28000';
  end if;

  -- 2. Parâmetros obrigatórios
  if p_church_id is null or p_event_id is null then
    raise exception 'Parâmetros obrigatórios ausentes.' using errcode = '22004';
  end if;

  -- 3. Verificação de vínculo ativo do chamador na igreja
  select ca.member_id, coalesce(ca.is_admin, false)
  into v_caller_member_id, v_is_admin
  from app_private.church_access ca
  join auth.users u on u.id = ca.user_id
  join app_private.churches c on c.id = ca.church_id
  join app_private.members m on m.id = ca.member_id and m.church_id = ca.church_id
  where ca.user_id = v_user_id
    and ca.church_id = p_church_id
    and ca.status = 'active'
    and ca.onboarding_completed_at is not null
    and c.status = 'active'
    and m.status = 'active'
    and u.email_confirmed_at is not null
    and u.deleted_at is null
    and not coalesce(u.is_anonymous, false)
    and (u.banned_until is null or u.banned_until <= clock_timestamp());

  if v_caller_member_id is null then
    raise exception 'Usuário sem vínculo ativo com a igreja.' using errcode = '42501';
  end if;

  -- 4. Busca do evento com isolamento estrito por church_id
  select e.*
  into v_event
  from app_private.events e
  where e.church_id = p_church_id
    and e.id = p_event_id;

  if v_event.id is null then
    raise exception 'Evento não encontrado.' using errcode = 'P0002';
  end if;

  -- 4.1 Nome do dirigente de liturgia, consultado somente após o evento existir
  select m.display_name
  into v_liturgy_leader_name
  from app_private.members m
  where m.id = v_event.liturgy_leader_member_id
    and m.church_id = v_event.church_id;

  -- 5. Autorização: Administrador ativo ou líder de liturgia deste evento
  if not (
    coalesce(v_is_admin, false) = true
    or (
      v_event.liturgy_leader_member_id is not null
      and v_event.liturgy_leader_member_id = v_caller_member_id
    )
  ) then
    raise exception 'Permissão insuficiente para visualizar a programação deste evento.' using errcode = '42501';
  end if;

  -- 6. Construção do objeto do evento
  v_event_json := jsonb_build_object(
    'id', v_event.id,
    'church_id', v_event.church_id,
    'title', v_event.title,
    'event_type', v_event.event_type,
    'timezone', v_event.timezone,
    'status', v_event.status,
    'planned_start_at', v_event.planned_start_at,
    'planned_end_at', v_event.planned_end_at,
    'actual_start_at', v_event.actual_start_at,
    'actual_end_at', v_event.actual_end_at,
    'liturgy_leader_member_id', v_event.liturgy_leader_member_id,
    'liturgy_leader_name', v_liturgy_leader_name,
    'version', v_event.version,
    'cancel_reason', v_event.cancel_reason,
    'duration_policy', v_event.duration_policy,
    'program_status', v_event.program_status,
    'program_version', v_event.program_version,
    'published_at', v_event.published_at,
    'published_by_member_id', v_event.published_by_member_id,
    'created_at', v_event.created_at,
    'updated_at', v_event.updated_at
  );

  -- 7. Construção dos itens ordenados por natureza (liturgical primeiro), ordem, criação e id
  select coalesce(
    jsonb_agg(
      jsonb_build_object(
        'id', ei.id,
        'church_id', ei.church_id,
        'event_id', ei.event_id,
        'title', ei.title,
        'item_nature', ei.item_nature,
        'sequence_order', ei.sequence_order,
        'planned_duration_seconds', ei.planned_duration_seconds,
        'prep_required_minutes', ei.prep_required_minutes,
        'status', ei.status,
        'designated_team_id', ei.designated_team_id,
        'designated_team_name', t.name,
        'nominal_leader_member_id', ei.nominal_leader_member_id,
        'nominal_leader_name', m.display_name,
        'actual_start_at', ei.actual_start_at,
        'actual_end_at', ei.actual_end_at,
        'cancel_reason', ei.cancel_reason,
        'musics', ei.musics,
        'created_at', ei.created_at,
        'updated_at', ei.updated_at
      )
      order by
        case when ei.item_nature = 'liturgical' then 1 else 2 end,
        ei.sequence_order asc,
        ei.created_at asc,
        ei.id asc
    ),
    '[]'::jsonb
  )
  into v_items_json
  from app_private.event_items ei
  left join app_private.teams t on t.id = ei.designated_team_id and t.church_id = ei.church_id
  left join app_private.members m on m.id = ei.nominal_leader_member_id and m.church_id = ei.church_id
  where ei.church_id = p_church_id
    and ei.event_id = p_event_id;

  return query select v_event_json, v_items_json;
end;
$function$;

-- ------------------------------------------------------------------------------
-- 3. Gravação: public.set_event_item_musics
-- ------------------------------------------------------------------------------
create or replace function public.set_event_item_musics(
  p_church_id uuid,
  p_command_id uuid,
  p_event_id uuid,
  p_item_id uuid,
  p_musics jsonb,
  p_expected_updated_at timestamptz
)
returns table (
  command_id uuid,
  action text,
  church_id uuid,
  result_entity_id uuid,
  result_payload jsonb,
  created_at timestamptz
)
language plpgsql
security definer
set search_path = ''
set statement_timeout = '5s'
as $function$
declare
  v_user_id uuid;
  v_preliminary_member_id uuid;
  v_caller_member_id uuid;
  v_is_admin boolean;
  v_event app_private.events%rowtype;
  v_item app_private.event_items%rowtype;
  v_music jsonb;
  v_id text;
  v_name text;
  v_artist text;
  v_key text;
  v_url text;
  v_notes text;
  v_musics_clean jsonb := '[]'::jsonb;
  v_persisted_updated_at timestamptz;
  v_payload jsonb;
  v_existing_receipt app_private.event_planning_receipts%rowtype;
  v_params jsonb;
  c_action constant text := 'set_event_item_musics';
begin
  if current_setting('transaction_isolation') <> 'read committed' then
    raise exception 'Esta operação exige READ COMMITTED.' using errcode = '42501';
  end if;

  v_user_id := (select auth.uid());
  if v_user_id is null then
    raise exception 'Não autenticado.' using errcode = '28000';
  end if;

  if p_church_id is null or p_command_id is null or p_event_id is null
     or p_item_id is null or p_musics is null or p_expected_updated_at is null then
    raise exception 'Parâmetros obrigatórios ausentes.' using errcode = '22004';
  end if;

  -- Validação e normalização da lista. Só as chaves conhecidas são gravadas.
  if jsonb_typeof(p_musics) <> 'array' then
    raise exception 'A lista de músicas é inválida.' using errcode = '22000';
  end if;
  if jsonb_array_length(p_musics) > 30 then
    raise exception 'Cada etapa aceita no máximo 30 músicas.' using errcode = '22000';
  end if;

  for v_music in
    select e.value from jsonb_array_elements(p_musics) with ordinality as e(value, ord) order by e.ord
  loop
    if jsonb_typeof(v_music) <> 'object' then
      raise exception 'A lista de músicas é inválida.' using errcode = '22000';
    end if;
    -- O operador ->> converteria número, lista ou objeto em texto: só texto ou nulo são aceitos.
    if exists (
      select 1 from jsonb_each(v_music) as f(key, value)
      where f.key in ('id', 'name', 'artist', 'key', 'youtube_url', 'notes')
        and jsonb_typeof(f.value) not in ('string', 'null')
    ) then
      raise exception 'Os dados da música devem ser texto.' using errcode = '22000';
    end if;

    v_id := lower(v_music->>'id');
    v_name := nullif(btrim(normalize(v_music->>'name', NFC)), '');
    v_artist := nullif(btrim(normalize(v_music->>'artist', NFC)), '');
    v_key := nullif(btrim(normalize(v_music->>'key', NFC)), '');
    v_url := nullif(btrim(v_music->>'youtube_url'), '');
    v_notes := nullif(btrim(normalize(v_music->>'notes', NFC)), '');

    if v_id is null or v_id !~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then
      raise exception 'Identificador de música inválido.' using errcode = '22000';
    end if;
    if exists (select 1 from jsonb_array_elements(v_musics_clean) as x(value) where x.value->>'id' = v_id) then
      raise exception 'Música repetida na lista.' using errcode = '22000';
    end if;
    if v_name is null or char_length(v_name) > 200 then
      raise exception 'O nome da música deve ter entre 1 e 200 caracteres.' using errcode = '22000';
    end if;
    if char_length(v_artist) > 200 then
      raise exception 'O intérprete deve ter no máximo 200 caracteres.' using errcode = '22000';
    end if;
    if char_length(v_key) > 10 then
      raise exception 'O tom deve ter no máximo 10 caracteres.' using errcode = '22000';
    end if;
    -- O link vira um endereço clicável na tela: só vídeo do YouTube, com o identificador de 11 caracteres.
    if v_url is not null and (char_length(v_url) > 500 or v_url !~
      '^https://(((www|m|music)[.])?youtube[.]com/(watch[?]([^#[:space:]]*&)?v=|(shorts|live|embed)/)|youtu[.]be/)[A-Za-z0-9_-]{11}([?&#/][^[:space:]]*)?$'
    ) then
      raise exception 'O link deve ser de um vídeo do YouTube e ter no máximo 500 caracteres.' using errcode = '22000';
    end if;
    if char_length(v_notes) > 500 then
      raise exception 'A observação da música deve ter no máximo 500 caracteres.' using errcode = '22000';
    end if;

    v_musics_clean := v_musics_clean || jsonb_build_array(jsonb_build_object(
      'id', v_id,
      'name', v_name,
      'artist', v_artist,
      'key', v_key,
      'youtube_url', v_url,
      'notes', v_notes
    ));
  end loop;

  -- Checagem preliminar fail-fast
  select ca.member_id, coalesce(ca.is_admin, false)
  into v_preliminary_member_id, v_is_admin
  from app_private.church_access ca
  join auth.users u on u.id = ca.user_id
  join app_private.churches c on c.id = ca.church_id
  join app_private.members m on m.id = ca.member_id and m.church_id = ca.church_id
  where ca.church_id = p_church_id
    and ca.user_id = v_user_id
    and ca.status = 'active'
    and ca.onboarding_completed_at is not null
    and c.status = 'active'
    and m.status = 'active'
    and u.email_confirmed_at is not null
    and u.deleted_at is null
    and not coalesce(u.is_anonymous, false)
    and (u.banned_until is null or u.banned_until <= clock_timestamp());

  if v_preliminary_member_id is null then
    raise exception 'Usuário sem vínculo ativo com a igreja.' using errcode = '42501';
  end if;

  v_params := jsonb_build_object(
    'event_id', p_event_id,
    'item_id', p_item_id,
    'musics', v_musics_clean,
    'expected_updated_at', p_expected_updated_at
  );

  -- 1º: Lock advisory de idempotência
  perform pg_catalog.pg_advisory_xact_lock(hashtext(v_user_id::text), hashtext(p_command_id::text));

  select r.* into v_existing_receipt
  from app_private.event_planning_receipts r
  where r.user_id = v_user_id and r.command_id = p_command_id;

  if found then
    if v_existing_receipt.church_id <> p_church_id
       or v_existing_receipt.action <> c_action
       or v_existing_receipt.params <> v_params then
      raise exception 'Comando já utilizado com outros parâmetros.' using errcode = '23505';
    end if;
  end if;

  -- 2º: Lock Igreja FOR SHARE
  perform 1 from app_private.churches c where c.id = p_church_id and c.status = 'active' for share;
  if not found then
    raise exception 'Igreja inativa ou inexistente.' using errcode = '42501';
  end if;

  -- 3º: Lock Acesso FOR SHARE
  select ca.member_id, coalesce(ca.is_admin, false)
  into v_caller_member_id, v_is_admin
  from app_private.church_access ca
  where ca.church_id = p_church_id
    and ca.user_id = v_user_id
    and ca.status = 'active'
    and ca.onboarding_completed_at is not null
  for share;

  if v_caller_member_id is null or v_caller_member_id <> v_preliminary_member_id then
    raise exception 'Vínculo de acesso inativo ou revogado nesta igreja.' using errcode = '42501';
  end if;

  -- 4º: Lock Membro FOR SHARE
  perform 1 from app_private.members m
  where m.church_id = p_church_id and m.id = v_caller_member_id and m.status = 'active'
  for share;
  if not found then
    raise exception 'Membro inativo ou inexistente nesta igreja.' using errcode = '42501';
  end if;

  -- 5º: Lock Auth User FOR SHARE
  perform 1 from auth.users u
  where u.id = v_user_id
    and u.email_confirmed_at is not null
    and u.deleted_at is null
    and not coalesce(u.is_anonymous, false)
    and (u.banned_until is null or u.banned_until <= clock_timestamp())
  for share;
  if not found then
    raise exception 'Conta de usuário inativa, não confirmada ou suspensa.' using errcode = '42501';
  end if;

  -- 6º: Lock Evento FOR UPDATE
  select * into v_event
  from app_private.events e
  where e.church_id = p_church_id and e.id = p_event_id
  for update;

  if not found then
    raise exception 'Evento não encontrado.' using errcode = 'P0002';
  end if;

  -- Revalidação de autoridade pós-espera de locks
  select ca.member_id, coalesce(ca.is_admin, false)
  into v_caller_member_id, v_is_admin
  from app_private.church_access ca
  join app_private.members m on m.id = ca.member_id and m.church_id = ca.church_id
  join auth.users u on u.id = ca.user_id
  join app_private.churches c on c.id = ca.church_id
  where ca.church_id = p_church_id
    and ca.user_id = v_user_id
    and ca.status = 'active'
    and ca.onboarding_completed_at is not null
    and c.status = 'active'
    and m.status = 'active'
    and u.email_confirmed_at is not null
    and u.deleted_at is null
    and not coalesce(u.is_anonymous, false)
    and (u.banned_until is null or u.banned_until <= clock_timestamp());

  if v_caller_member_id is null then
    raise exception 'Acesso revogado durante a espera pelo evento.' using errcode = '42501';
  end if;

  if not (
    coalesce(v_is_admin, false) = true
    or (
      v_event.liturgy_leader_member_id is not null
      and v_event.liturgy_leader_member_id = v_caller_member_id
    )
  ) then
    raise exception 'Permissão insuficiente para alterar as músicas deste evento.' using errcode = '42501';
  end if;

  -- PROTOCOLO C2: Replay devolvido aqui após revalidação de autoridade, sem exigir existência do item
  if v_existing_receipt.command_id is not null then
    return query select
      p_command_id,
      c_action,
      p_church_id,
      (v_existing_receipt.result->>'item_id')::uuid,
      v_existing_receipt.result,
      v_existing_receipt.created_at;
    return;
  end if;

  -- Somente em comando novo localizar e bloquear o item (7º lock)
  select * into v_item
  from app_private.event_items ei
  where ei.church_id = p_church_id and ei.event_id = p_event_id and ei.id = p_item_id
  for update;

  if not found then
    raise exception 'Item não encontrado neste evento.' using errcode = 'P0002';
  end if;

  -- Pré-condições de estado
  if v_event.status <> 'scheduled' or v_event.program_status <> 'draft' then
    raise exception 'As músicas só podem ser alteradas em culto agendado e com a programação em rascunho.' using errcode = 'P0020';
  end if;

  if v_item.status <> 'pending' then
    raise exception 'As músicas só podem ser alteradas antes de a etapa começar.' using errcode = 'P0020';
  end if;

  -- Concorrência otimista (conflito 40001)
  if v_item.updated_at <> p_expected_updated_at then
    raise exception 'Conflito de concorrência: o item foi alterado por outro usuário.' using errcode = '40001';
  end if;

  if v_item.item_nature <> 'liturgical' then
    raise exception 'Apoios paralelos não têm músicas.' using errcode = '22000';
  end if;

  -- PROTOCOLO C3: Atualização deixando o trigger determinar updated_at e capturando com RETURNING
  update app_private.event_items ei
  set musics = v_musics_clean
  where ei.church_id = p_church_id and ei.event_id = p_event_id and ei.id = p_item_id
  returning ei.updated_at into v_persisted_updated_at;

  update app_private.events e
  set updated_at = default
  where e.church_id = p_church_id and e.id = p_event_id;

  -- Só contagens: audit_entries.details aceita até 4096 bytes. A lista gravada fica em
  -- event_planning_receipts.params, localizada pelo command_id.
  v_payload := jsonb_build_object(
    'item_id', p_item_id,
    'event_id', p_event_id,
    'command_id', p_command_id,
    'musics_count_before', jsonb_array_length(v_item.musics),
    'musics_count_after', jsonb_array_length(v_musics_clean),
    'updated_at', v_persisted_updated_at
  );

  insert into app_private.event_planning_receipts (
    user_id, command_id, church_id, action, params, result, created_at
  ) values (
    v_user_id, p_command_id, p_church_id, c_action, v_params, v_payload, v_persisted_updated_at
  );

  insert into app_private.audit_entries (
    church_id, action, actor_user_id, actor_source, target_type, target_id, details, occurred_at
  ) values (
    p_church_id, c_action, v_user_id, 'application', 'event_item', p_item_id, v_payload, v_persisted_updated_at
  );

  return query select
    p_command_id,
    c_action,
    p_church_id,
    p_item_id,
    v_payload,
    v_persisted_updated_at;
end;
$function$;

revoke all on function public.set_event_item_musics(uuid, uuid, uuid, uuid, jsonb, timestamptz) from public, anon, service_role;
grant execute on function public.set_event_item_musics(uuid, uuid, uuid, uuid, jsonb, timestamptz) to authenticated;
alter function public.set_event_item_musics(uuid, uuid, uuid, uuid, jsonb, timestamptz) owner to postgres;

commit;
