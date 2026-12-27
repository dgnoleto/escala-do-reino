-- ============================================================================
-- 031_comparacao_posaplicacao.sql
-- Compara o estado PERSISTIDO do alvo com o manifesto homologado do TESTE,
-- depois do COMMIT da 031 e depois do verify aprovado.
--
-- Somente leitura: abre uma transação, carrega o manifesto e o comparador em
-- tabelas temporárias e termina em ROLLBACK. Não cria, altera nem remove
-- nenhum objeto permanente.
--
-- Executar pelo psql, a partir da raiz do checkout revisado:
--   psql "<conexão>" -v ON_ERROR_STOP=1 -f docs/sql/031_comparacao_posaplicacao.sql
-- Os caminhos usam \ir, relativo a este arquivo. O editor SQL do Supabase não
-- interpreta \ir e portanto não executa este script.
--
-- Aprovado quando retorna COMPARACAO_031_POS_APLICACAO_APROVADA. Qualquer
-- divergência interrompe com exceção que lista cada chave divergente.
-- ============================================================================

\set ON_ERROR_STOP on

begin;

\ir 031_manifesto_teste.sql
\ir 031_comparacao_manifesto.sql

select 'COMPARACAO_031_POS_APLICACAO_APROVADA' as resultado;

rollback;
