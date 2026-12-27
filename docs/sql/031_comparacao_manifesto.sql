-- ============================================================================
-- 031_comparacao_manifesto.sql
-- Compara o estado do alvo com o manifesto homologado do TESTE
-- (docs/sql/031_manifesto_teste.sql), que precisa ter sido carregado antes na
-- mesma transação.
--
-- Usado em dois momentos: dentro do ensaio transacional, antes do ROLLBACK, e
-- depois da aplicação, por docs/sql/031_comparacao_posaplicacao.sql. Não altera
-- nenhum objeto permanente: cria apenas a tabela temporária _observado_031.
--
-- O search_path é fixado em `public` porque o manifesto foi lido com esse
-- mesmo valor e pg_get_constraintdef depende dele. A ACL comparada é a
-- EFETIVA, coalesce(relacl, acldefault('r', relowner)), como no verify da 031.
-- ============================================================================

set local search_path = public;

create temporary table _observado_031 on commit drop as
with tabelas as (
  select c.oid, c.relname::text as nome, c.relowner, c.relrowsecurity, c.relforcerowsecurity,
         coalesce(c.relacl, pg_catalog.acldefault('r', c.relowner)) as relacl_efetiva
  from pg_class c join pg_namespace n on n.oid = c.relnamespace
  where n.nspname = 'app_private' and c.relname in ('members', 'church_access')
),
funcs as (
  select p.oid, n.nspname::text as esquema, p.proname::text as nome,
         p.proowner, p.prosecdef, p.proconfig, p.proacl
  from pg_proc p join pg_namespace n on n.oid = p.pronamespace
  where (n.nspname = 'public' and p.proname in ('update_church_member_admin', 'list_church_members_admin'))
     or (n.nspname = 'app_private' and p.proname = 'touch_member_updated_at')
)
select chave, valor from (
  select 'meta.search_path'::text as chave, current_setting('search_path')::text as valor
  union all
  select 'meta.server_version_major'::text, (current_setting('server_version_num')::int / 10000)::text
  union all
  select ('func.' || f.esquema || '.' || f.nome || '.args')::text, pg_get_function_identity_arguments(f.oid)::text from funcs f
  union all
  select ('func.' || f.esquema || '.' || f.nome || '.dono')::text, pg_get_userbyid(f.proowner)::text from funcs f
  union all
  select ('func.' || f.esquema || '.' || f.nome || '.secdef')::text, f.prosecdef::text from funcs f
  union all
  select ('func.' || f.esquema || '.' || f.nome || '.config')::text, coalesce(array_to_string(f.proconfig, ','), '(null)')::text from funcs f
  union all
  select ('func.' || f.esquema || '.' || f.nome || '.proacl')::text, coalesce(array_to_string(f.proacl::text[], ','), '(null)')::text from funcs f
  union all
  select ('func.' || f.esquema || '.' || f.nome || '.md5')::text,
         md5(btrim(regexp_replace(replace(pg_get_functiondef(f.oid), E'\r', ''), '[[:space:]]+', ' ', 'g')))::text from funcs f
  union all
  select ('trigger.' || t.nome || '.' || tg.tgname || '.def')::text, pg_get_triggerdef(tg.oid)::text
  from pg_trigger tg join tabelas t on t.oid = tg.tgrelid where not tg.tgisinternal
  union all
  select ('trigger.' || t.nome || '.' || tg.tgname || '.tgtype')::text, tg.tgtype::int::text
  from pg_trigger tg join tabelas t on t.oid = tg.tgrelid where not tg.tgisinternal
  union all
  select ('trigger.' || t.nome || '.' || tg.tgname || '.tgenabled')::text, tg.tgenabled::text
  from pg_trigger tg join tabelas t on t.oid = tg.tgrelid where not tg.tgisinternal
  union all
  select ('tabela.' || t.nome || '.dono')::text, pg_get_userbyid(t.relowner)::text from tabelas t
  union all
  select ('tabela.' || t.nome || '.rls')::text, t.relrowsecurity::text from tabelas t
  union all
  select ('tabela.' || t.nome || '.force_rls')::text, t.relforcerowsecurity::text from tabelas t
  union all
  select ('tabela.' || t.nome || '.relacl_efetiva')::text, array_to_string(t.relacl_efetiva::text[], ',')::text from tabelas t
  union all
  select ('tabela.' || t.nome || '.policies.count')::text, (select count(*) from pg_policy pol where pol.polrelid = t.oid)::text from tabelas t
  union all
  select ('tabela.' || t.nome || '.coluna.' || a.attname)::text,
         (format_type(a.atttypid, a.atttypmod) || '|ordem=' || a.attnum::text
          || '|notnull=' || a.attnotnull::text
          || '|default=' || coalesce(pg_get_expr(d.adbin, d.adrelid), '(none)'))::text
  from pg_attribute a join tabelas t on t.oid = a.attrelid
  left join pg_attrdef d on d.adrelid = a.attrelid and d.adnum = a.attnum
  where a.attnum > 0 and not a.attisdropped
  union all
  select ('tabela.' || t.nome || '.constraint.' || con.conname)::text, pg_get_constraintdef(con.oid)::text
  from pg_constraint con join tabelas t on t.oid = con.conrelid
  union all
  select ('tabela.' || t.nome || '.indice.' || i.relname)::text, pg_get_indexdef(x.indexrelid)::text
  from pg_index x join pg_class i on i.oid = x.indexrelid join tabelas t on t.oid = x.indrelid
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
from _manifesto_031 m
full join _observado_031 o on o.chave = m.chave
order by 4, 1;

do $$
declare
  v_diffs text;
  v_total integer;
begin
  select count(*) into v_total from _manifesto_031;
  if v_total <> 91 then
    raise exception 'COMPARACAO 031 FALHOU: manifesto do TESTE com % chaves (esperado=91).', v_total;
  end if;

  if exists (select 1 from _observado_031 where valor is null) then
    raise exception 'COMPARACAO 031 FALHOU: estado observado com chave de valor nulo.';
  end if;

  if (select count(*) from _observado_031) <> (select count(distinct chave) from _observado_031) then
    raise exception 'COMPARACAO 031 FALHOU: chaves duplicadas no estado observado.';
  end if;

  select string_agg(
    format('%s [esperado=%s | obtido=%s]',
           coalesce(m.chave, o.chave),
           coalesce(m.valor, '(ausente)'),
           coalesce(o.valor, '(ausente)')),
    E'\n  ' order by coalesce(m.chave, o.chave)
  )
  into v_diffs
  from _manifesto_031 m
  full join _observado_031 o on o.chave = m.chave
  where m.chave is null or o.chave is null or m.valor is distinct from o.valor;

  if v_diffs is not null then
    raise exception E'COMPARACAO 031 FALHOU: divergencias entre o alvo e o manifesto do TESTE:\n  %', v_diffs;
  end if;
end
$$;
