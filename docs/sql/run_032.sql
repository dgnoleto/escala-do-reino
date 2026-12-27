-- Runner de procedimento para aplicacao da migracao 032 (Issue #148; guarda da Issue #195)
-- Uso: psql -X "<conexao>" -f docs/sql/run_032.sql
-- Arquivo de procedimento (nao e migracao). Sem credenciais e sem dados. Nao autoriza execucao.
-- Os \set abaixo valem sobre o psqlrc e sobre as opcoes -v: a protecao nao depende de quem digita.
-- O -X e reforco: evita que o psqlrc execute algo antes deste arquivo.

\set ON_ERROR_STOP on
\set ON_ERROR_ROLLBACK off
\set AUTOCOMMIT on
\set SINGLELINE off
\set SINGLESTEP off

do $$
declare
  v_user text := current_user;
  v_search_path text := current_setting('search_path');
begin
  if v_user <> 'postgres' then
    raise exception 'Papel executor inesperado: current_user=% (esperado: postgres). Abortando antes de qualquer alteracao.', v_user;
  end if;

  if current_setting('server_encoding') <> 'UTF8' or pg_client_encoding() <> 'UTF8' then
    raise exception 'Banco e conexao precisam usar UTF8 (client_encoding=%). Definir PGCLIENTENCODING=UTF8. Abortando antes de qualquer alteracao.', pg_client_encoding();
  end if;

  if 'auth' = any(current_schemas(false)) or not ('public' = any(current_schemas(false))) then
    raise exception 'search_path incompativel na conexao executora: search_path=% (esperado: incluir public e nao incluir auth). Abortando antes de qualquer alteracao.', v_search_path;
  end if;
end
$$;

\ir 032_manage_church_admin_replay_auth.sql
