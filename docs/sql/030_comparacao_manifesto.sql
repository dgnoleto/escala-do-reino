-- ============================================================================
-- 030_comparacao_manifesto.sql
-- Compara o estado do alvo com o manifesto homologado do TESTE
-- (docs/sql/030_manifesto_teste.sql), que precisa ter sido carregado antes na
-- mesma transação.
--
-- Usado em dois momentos: dentro do ensaio transacional, antes do ROLLBACK, e
-- depois da aplicação, por docs/sql/030_comparacao_posaplicacao.sql. Não altera
-- nenhum objeto permanente: cria apenas a tabela temporária _observado_030.
--
-- O search_path é fixado em `public` porque o manifesto foi lido com esse
-- mesmo valor e pg_get_constraintdef depende dele.
-- ============================================================================

set local search_path = public;

create temporary table _observado_030 on commit drop as
with alvo_tabela as (
  select c.oid, c.relowner, c.relrowsecurity, c.relforcerowsecurity, c.relacl
  from pg_class c
  join pg_namespace n on n.oid = c.relnamespace
  where n.nspname = 'app_private' and c.relname = 'church_liturgy_leaders'
),
rpcs as (
  select p.oid, p.proname, p.proowner, p.prosecdef, p.proconfig, p.proacl
  from pg_proc p
  join pg_namespace n on n.oid = p.pronamespace
  where n.nspname = 'public'
    and p.proname in (
      'list_church_liturgy_leaders', 'add_church_liturgy_leader', 'remove_church_liturgy_leader',
      'create_church_event_edition', 'create_church_event', 'assign_event_liturgy_leader'
    )
)
select chave, valor from (
  select 'meta.search_path'::text as chave, current_setting('search_path')::text as valor
  union all
  select 'meta.server_version_major'::text, (current_setting('server_version_num')::int / 10000)::text
  union all
  select 'tabela.dono'::text, pg_get_userbyid(t.relowner)::text from alvo_tabela t
  union all
  select 'tabela.rls'::text, t.relrowsecurity::text from alvo_tabela t
  union all
  select 'tabela.force_rls'::text, t.relforcerowsecurity::text from alvo_tabela t
  union all
  select 'tabela.relacl'::text, coalesce(array_to_string(t.relacl::text[], ','), '(null)')::text from alvo_tabela t
  union all
  select 'tabela.policies.count'::text, (select count(*) from pg_policy pol where pol.polrelid = t.oid)::text from alvo_tabela t
  union all
  select ('tabela.coluna.' || a.attname)::text,
         (format_type(a.atttypid, a.atttypmod) || '|ordem=' || a.attnum::text
          || '|notnull=' || a.attnotnull::text
          || '|default=' || coalesce(pg_get_expr(d.adbin, d.adrelid), '(none)'))::text
  from pg_attribute a
  join alvo_tabela t on t.oid = a.attrelid
  left join pg_attrdef d on d.adrelid = a.attrelid and d.adnum = a.attnum
  where a.attnum > 0 and not a.attisdropped
  union all
  select ('tabela.constraint.' || con.conname)::text, pg_get_constraintdef(con.oid)::text
  from pg_constraint con join alvo_tabela t on t.oid = con.conrelid
  union all
  select ('tabela.indice.' || i.relname)::text, pg_get_indexdef(x.indexrelid)::text
  from pg_index x
  join pg_class i on i.oid = x.indexrelid
  join alvo_tabela t on t.oid = x.indrelid
  union all
  select ('rpc.' || r.proname || '.args')::text, pg_get_function_identity_arguments(r.oid)::text from rpcs r
  union all
  select ('rpc.' || r.proname || '.dono')::text, pg_get_userbyid(r.proowner)::text from rpcs r
  union all
  select ('rpc.' || r.proname || '.secdef')::text, r.prosecdef::text from rpcs r
  union all
  select ('rpc.' || r.proname || '.config')::text, coalesce(array_to_string(r.proconfig, ','), '(null)')::text from rpcs r
  union all
  select ('rpc.' || r.proname || '.proacl')::text, coalesce(array_to_string(r.proacl::text[], ','), '(null)')::text from rpcs r
  union all
  select ('rpc.' || r.proname || '.md5')::text,
         md5(btrim(regexp_replace(replace(pg_get_functiondef(r.oid), E'\r', ''), '[[:space:]]+', ' ', 'g')))::text
  from rpcs r
) s;

-- Relatório visível da comparação (alvo x manifesto do TESTE)
select
  coalesce(m.chave, o.chave) as chave,
  m.valor as esperado_teste,
  o.valor as obtido_alvo,
  case
    when m.chave is null then 'EXTRA NO ALVO'
    when o.chave is null then 'AUSENTE NO ALVO'
    when m.valor is distinct from o.valor then 'DIVERGENTE'
    else 'OK'
  end as situacao
from _manifesto_030 m
full join _observado_030 o on o.chave = m.chave
order by 4, 1;

do $$
declare
  v_diffs text;
  v_total integer;
begin
  select count(*) into v_total from _manifesto_030;
  if v_total <> 59 then
    raise exception 'COMPARACAO 030 FALHOU: manifesto do TESTE com % chaves (esperado=59).', v_total;
  end if;

  if exists (select 1 from _observado_030 where valor is null) then
    raise exception 'COMPARACAO 030 FALHOU: estado observado com chave de valor nulo.';
  end if;

  if (select count(*) from _observado_030) <> (select count(distinct chave) from _observado_030) then
    raise exception 'COMPARACAO 030 FALHOU: chaves duplicadas no estado observado.';
  end if;

  select string_agg(
    format('%s [esperado=%s | obtido=%s]',
           coalesce(m.chave, o.chave),
           coalesce(m.valor, '(ausente)'),
           coalesce(o.valor, '(ausente)')),
    E'\n  ' order by coalesce(m.chave, o.chave)
  )
  into v_diffs
  from _manifesto_030 m
  full join _observado_030 o on o.chave = m.chave
  where m.chave is null or o.chave is null or m.valor is distinct from o.valor;

  if v_diffs is not null then
    raise exception E'COMPARACAO 030 FALHOU: divergencias entre o alvo e o manifesto do TESTE:\n  %', v_diffs;
  end if;
end
$$;
