-- Runner de procedimento para aplicacao da migracao 031 (Issue #147 / #164 — edicao de nome de membro, assinatura 5 args)
-- Uso: psql "<conexao>" -v ON_ERROR_STOP=1 -f docs/sql/run_031.sql
-- Arquivo de procedimento (nao e migracao). Sem credenciais e sem dados.
-- Executa conferencia de papel e search_path e aplica a 031 na mesma conexao dedicada.

\set ON_ERROR_STOP on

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

\ir 031_update_church_member_admin.sql
