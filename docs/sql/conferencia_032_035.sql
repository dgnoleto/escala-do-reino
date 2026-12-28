-- ============================================================================
-- conferencia_032_035.sql
-- Confere o banco antes e depois da aplicacao das migracoes 032 a 035.
-- Somente leitura: transacao READ ONLY encerrada em ROLLBACK.
--
-- Uso, em sessao nova:
--   psql -X "<conexao>" -v ON_ERROR_STOP=1 -v momento=antes  -f docs/sql/conferencia_032_035.sql
--   psql -X "<conexao>" -v ON_ERROR_STOP=1 -v momento=depois -f docs/sql/conferencia_032_035.sql
--
-- Compara objetos inteiros por igualdade, e nao trechos:
--   antes   sete funcoes com o corpo da versao anterior e as tres da 033 ausentes;
--           dependencias iguais as do TESTE.
--   depois  as dez funcoes com a definicao completa igual a do TESTE;
--           dependencias iguais as do TESTE.
-- Nos dois momentos: uma so assinatura por funcao, dono postgres e EXECUTE so
-- para postgres e authenticated.
-- Dependencias: colunas, constraints e triggers das 19 tabelas usadas pelas dez
-- funcoes, e a definicao das tres funcoes auxiliares.
--
-- Os valores esperados sao md5, sem CR, e foram lidos no TESTE em 28/12/2026,
-- PostgreSQL 17. Os corpos anteriores conferem com 015, 018, 022 e 024.
-- ESTE ARQUIVO E ASCII PURO: nao depende da codificacao da sessao.
-- Limite: nao compara indices, policies nem dados de tabelas.
-- ============================================================================

begin transaction read only;
set local search_path = '';
select pg_catalog.set_config('conferencia.momento', :'momento', true);

do $conferencia$
declare
  v_momento text := pg_catalog.current_setting('conferencia.momento');
  v_erros text;
  v_conferidos integer;
begin
  if v_momento not in ('antes', 'depois') then
    raise exception 'momento deve ser antes ou depois (recebido: %).', v_momento;
  end if;

  with esperado(nome, corpo_antes, def_depois) as (values
    ('assign_event_participant',       '263aa3655a089b105734f154b496c0f9', '5e41301a105e95442188a0caa95cd405'),
    ('create_service_template',        '16f32ca556a4e77b68084248c6f1d3a2', 'd0a4c672c2d55bd197b629ec45237c72'),
    ('delete_team_role',               null,                               'ed534609524250346255f4756e5e5228'),
    ('get_service_template',           '90f472b5699e45f887e569c16b07a441', '57a1cee593a62e32325fd19f27f3d2cb'),
    ('inactivate_team_role',           null,                               'ee0c76ef3745cde6b2d8138e69f03f9e'),
    ('instantiate_service_template',   '8113f5dac0caf1a663207f5b9ee130d7', '6eea09a81b811ebbcfc4d801659990f0'),
    ('list_church_team_roles_history', null,                               '45dc4f2b95e79c0c6fdb065bb7744415'),
    ('list_service_templates',         'ba84a6b80576f72808f945fecea69f73', '62689b46378dbaa32cc4e2de8588db64'),
    ('manage_church_admin',            '7a0d2fd368d8de5d5c52680ecd077515', 'ecec782286ebc37922363591879e5009'),
    ('update_service_template',        'cec63134b5fd2cd442237c8945e7883f', 'c28069a28282f89a9827e096077dd672')
  ),
  funcao as (
    select p.proname::text as nome,
      pg_catalog.md5(pg_catalog.replace(p.prosrc, pg_catalog.chr(13), '')) as corpo,
      pg_catalog.md5(pg_catalog.replace(pg_catalog.pg_get_functiondef(p.oid), pg_catalog.chr(13), '')) as def,
      pg_catalog.pg_get_userbyid(p.proowner)::text as dono,
      (select pg_catalog.string_agg(coalesce(g.rolname::text, 'PUBLIC') || ':' || a.privilege_type, ','
                order by coalesce(g.rolname::text, 'PUBLIC') collate "C")
         from pg_catalog.aclexplode(p.proacl) a
         left join pg_catalog.pg_roles g on g.oid = a.grantee) as acl
    from pg_catalog.pg_proc p
    join pg_catalog.pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'public' and p.proname in (select e.nome from esperado e)
  ),
  resumo as (
    select e.nome, e.corpo_antes, e.def_depois,
      (select pg_catalog.count(*) from funcao f where f.nome = e.nome) as qtd,
      (select pg_catalog.min(f.corpo) from funcao f where f.nome = e.nome) as corpo,
      (select pg_catalog.min(f.def) from funcao f where f.nome = e.nome) as def,
      (select pg_catalog.min(f.dono) from funcao f where f.nome = e.nome) as dono,
      (select pg_catalog.min(f.acl) from funcao f where f.nome = e.nome) as acl
    from esperado e
  ),
  avaliacao as (
    select r.nome,
      case
        when v_momento = 'antes' and r.corpo_antes is null then
          case when r.qtd = 0 then null else 'deveria estar ausente' end
        when r.qtd <> 1 then 'quantidade de assinaturas: ' || r.qtd
        when v_momento = 'antes' and r.corpo is distinct from r.corpo_antes then 'corpo diferente da versao anterior'
        when v_momento = 'depois' and r.def is distinct from r.def_depois then 'definicao diferente da do TESTE'
        when r.dono is distinct from 'postgres' then 'dono: ' || coalesce(r.dono, 'nulo')
        when r.acl is distinct from 'authenticated:EXECUTE,postgres:EXECUTE' then 'permissoes: ' || coalesce(r.acl, 'padrao')
      end as erro
    from resumo r
  ),
  dep_esperada(nome, valor) as (values
    ('has_church_settings_access',         '0784e981be75084ae8c1e639372e8ed0'),
    ('is_service_template_used',           '2fafeaf4c2bc108a99f70d5fcea1619a'),
    ('protect_last_active_admin',          '8e8feb68ba6a8695119771c952834c4c'),
    ('assignments',                        '8b7846fbecca7274429e1420b613cd17'),
    ('audit_entries',                      'b32ea741cbd47fa5bc4125c55e8e7847'),
    ('church_access',                      'b03f304b6e0cce3cb959d91886f43e71'),
    ('churches',                           'e02043b8d90159ee58ac6cf16d3b5fe5'),
    ('command_receipts',                   'd89941cd745b96fed6905fe502e54c21'),
    ('event_items',                        'd2f2e4c2e453a1094791cee60a1df3d4'),
    ('event_types',                        '2d0ef17a72b5b31030476466f3be7b1a'),
    ('events',                             '92deeb1485d79dc4694e3a96dbff4af1'),
    ('member_permission_receipts',         '20358a9c048ee7efbf000e9e3e495a04'),
    ('member_qualifications',              '2da82e8e401cd33cfe1d86bccd5404a5'),
    ('members',                            'b243de3fc17d0931585d09ead1a64893'),
    ('service_template_activities',        'f5ab178bc2584f8c8b9228f85c73f221'),
    ('service_template_parallel_services', '37ddeb7736c3155c63b34d9111018e01'),
    ('service_template_receipts',          '798862e8ae6b4ea772c78ca9e00faf3e'),
    ('service_templates',                  '1193360ea934c0abad1bde088951b957'),
    ('standard_activities',                'c1b25bb3c5ceda9ce6c5b33b568c8ae7'),
    ('team_memberships',                   '71797e78396f1b038ba7f493c466840f'),
    ('team_roles',                         '2aa4c2545c842cda1706073ca2384266'),
    ('teams',                              '3978e7c548a22c2129cd12fda0221ccf')
  ),
  dep_lida as (
    select c.relname::text as nome, pg_catalog.md5(
      (select pg_catalog.string_agg(a.attname || ' ' || pg_catalog.format_type(a.atttypid, a.atttypmod) || ' ' || a.attnotnull
                || ' ' || coalesce(pg_catalog.pg_get_expr(d.adbin, d.adrelid), ''), ';' order by a.attname collate "C")
         from pg_catalog.pg_attribute a
         left join pg_catalog.pg_attrdef d on d.adrelid = a.attrelid and d.adnum = a.attnum
         where a.attrelid = c.oid and a.attnum > 0 and not a.attisdropped)
      || '|' || coalesce((select pg_catalog.string_agg(k.conname || ' ' || pg_catalog.pg_get_constraintdef(k.oid), ';' order by k.conname collate "C")
         from pg_catalog.pg_constraint k where k.conrelid = c.oid), '')
      || '|' || coalesce((select pg_catalog.string_agg(g.tgname || ' ' || g.tgenabled::text || ' ' || pg_catalog.pg_get_triggerdef(g.oid), ';' order by g.tgname collate "C")
         from pg_catalog.pg_trigger g where g.tgrelid = c.oid and not g.tgisinternal), '')) as valor
    from pg_catalog.pg_class c
    join pg_catalog.pg_namespace n on n.oid = c.relnamespace
    where n.nspname = 'app_private' and c.relkind = 'r'
    union all
    select p.proname::text, pg_catalog.md5(pg_catalog.replace(pg_catalog.pg_get_functiondef(p.oid), pg_catalog.chr(13), ''))
    from pg_catalog.pg_proc p
    join pg_catalog.pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'app_private'
      and p.proname in ('has_church_settings_access', 'is_service_template_used', 'protect_last_active_admin')
  ),
  tudo as (
    select a.nome, a.erro from avaliacao a
    union all
    select e.nome,
      case when (select pg_catalog.count(*) from dep_lida l where l.nome = e.nome) <> 1 then 'dependencia ausente ou repetida'
           when (select l.valor from dep_lida l where l.nome = e.nome) is distinct from e.valor then 'dependencia diferente da do TESTE' end
    from dep_esperada e
  )
  select pg_catalog.string_agg(t.nome || ': ' || t.erro, E'\n' order by t.nome) filter (where t.erro is not null),
         pg_catalog.count(*)
  into v_erros, v_conferidos
  from tudo t;

  if v_erros is not null then
    raise exception E'CONFERENCIA 032-035 (%) REPROVADA:\n%', v_momento, v_erros;
  end if;
  raise notice 'CONFERENCIA 032-035 (%) APROVADA: % de 32 objetos.', v_momento, v_conferidos;
end;
$conferencia$;

rollback;
