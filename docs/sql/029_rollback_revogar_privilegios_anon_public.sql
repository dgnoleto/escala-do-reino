-- 029_rollback: restaura o padrão anterior da plataforma (somente se for necessário reverter).
begin;

alter default privileges for role postgres in schema public
  grant truncate, references, trigger, maintain on tables to anon;

commit;
