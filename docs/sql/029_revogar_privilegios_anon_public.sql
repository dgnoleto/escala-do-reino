-- 029_revogar_privilegios_anon_public.sql
-- Objetivo: remover de anon os privilégios TRUNCATE, REFERENCES, TRIGGER e MAINTAIN
--           em tabelas futuras de public criadas pelo role postgres.
-- Motivo: a default ACL da plataforma concede Dxtm a anon nessas tabelas.
--         O script 001 já revoga o mesmo padrão em app_private, mas não em public.
-- Efeito: não altera tabelas existentes (no ensaio de 06/12/2026 não havia grant a anon em public).
-- Execução: uma vez, pelo role postgres, com psql -X -v ON_ERROR_STOP=1 -f

begin;

alter default privileges for role postgres in schema public
  revoke truncate, references, trigger, maintain on tables from anon;

commit;
