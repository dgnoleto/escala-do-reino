-- 029 verificação: privilégios de anon em tabelas futuras de public (role postgres)
-- Ambiente: TESTE (yshmtmjqwwsjrclhaqaf). No piloto, rodar apenas os blocos 0 e 1 e só com autorização expressa.
-- Blocos 0 e 1: somente leitura.
-- Bloco 2: cria uma tabela de ensaio dentro de transação e desfaz com ROLLBACK. Não é somente leitura.
-- Executar como postgres.

-- BLOCO 0: pré-condições (somente leitura)
select current_user as papel_atual, current_setting('server_version_num')::int as versao;

-- BLOCO 1: inventário (somente leitura)
-- 1a. ACLs padrão de tabelas criadas por postgres, em escopo global e em public.
select coalesce(n.nspname, '(global)') as escopo,
       a.privilege_type,
       a.is_grantable
from pg_default_acl d
join pg_roles r on r.oid = d.defaclrole and r.rolname = 'postgres'
left join pg_namespace n on n.oid = d.defaclnamespace
cross join lateral aclexplode(d.defaclacl) a
where d.defaclobjtype = 'r'
  and (d.defaclnamespace = 0 or n.nspname = 'public')
  and a.grantee in (0, coalesce((select oid from pg_roles where rolname = 'anon'), -1))
  and a.privilege_type in ('TRUNCATE', 'REFERENCES', 'TRIGGER', 'MAINTAIN')
order by 1, 2;

-- 1b. Privilégios efetivos de anon nos objetos existentes de public (inventário).
select c.relname,
       p.priv
from pg_class c
join pg_namespace n on n.oid = c.relnamespace and n.nspname = 'public'
cross join unnest(array['TRUNCATE', 'REFERENCES', 'TRIGGER', 'MAINTAIN']) as p(priv)
where c.relkind in ('r', 'p', 'v', 'm', 'f')
  and has_table_privilege('anon', c.oid, p.priv)
order by 1, 2;

-- BLOCO 2: teste de efeito em tabela nova (DDL transacional, desfeito ao final)
begin;

do \$\$
begin
  if current_user <> 'postgres' then
    raise exception 'Executar como postgres; papel atual: %', current_user;
  end if;
end \$\$;

create table public.teste_029_ensaio (id int);

select
  has_table_privilege('anon', 'public.teste_029_ensaio', 'TRUNCATE')   as anon_truncate,
  has_table_privilege('anon', 'public.teste_029_ensaio', 'REFERENCES') as anon_references,
  has_table_privilege('anon', 'public.teste_029_ensaio', 'TRIGGER')    as anon_trigger,
  has_table_privilege('anon', 'public.teste_029_ensaio', 'MAINTAIN')   as anon_maintain,
  has_table_privilege('authenticated', 'public.teste_029_ensaio', 'TRUNCATE') as authenticated_truncate,
  has_table_privilege('service_role',  'public.teste_029_ensaio', 'TRUNCATE') as service_role_truncate;

rollback;
