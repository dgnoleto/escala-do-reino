-- 029_verify: somente leitura.
-- Esperado: a linha de tabelas (r) criada por postgres não contém anon com D, x, t ou m.
select defaclrole::regrole as criado_por, defaclobjtype as tipo, defaclacl as permissoes_padrao
from pg_default_acl
where defaclnamespace = 'public'::regnamespace
  and defaclrole = 'postgres'::regrole
  and defaclobjtype = 'r';

-- Esperado: 0 linhas (nenhuma tabela em public com grant a anon).
select table_name, privilege_type
from information_schema.role_table_grants
where table_schema = 'public' and grantee = 'anon';

-- Esperado: 0 linhas (tabela nova dentro de transação, sem grant a anon; rollback ao final).
begin;
create table public.teste_029_tmp (id int);
select table_name, privilege_type
from information_schema.role_table_grants
where table_schema = 'public' and table_name = 'teste_029_tmp' and grantee = 'anon';
rollback;
