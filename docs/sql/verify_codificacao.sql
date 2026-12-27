-- ============================================================================
-- verify_codificacao.sql
-- Detecta texto corrompido por codificacao nos objetos do banco (issue #195).
-- Somente leitura: consulta o catalogo e nao cria, altera nem remove nada.
--
-- Uso, depois de qualquer migracao:
--   psql -X "<conexao>" -v ON_ERROR_STOP=1 -f docs/sql/verify_codificacao.sql
-- Aprova com o NOTICE "VERIFY CODIFICACAO APROVADO". Reprova com excecao que
-- lista cada objeto, o padrao encontrado e o trecho.
--
-- ESTE ARQUIVO E ASCII PURO, DE PROPOSITO. Um padrao escrito com acento literal
-- seria corrompido junto com o resto em sessao WIN1252 e deixaria de detectar.
-- Os caracteres procurados sao escritos com escapes \uXXXX, interpretados pelo
-- motor de expressao regular no servidor.
--
-- Padroes procurados:
--   dupla    dupla codificacao: byte inicial UTF-8 lido como caractere, seguido
--            dos bytes de continuacao lidos como LATIN1 ou WIN1252. Iniciais:
--            C2 C3 (acentos), C4 C5 (latim estendido), CC (acento combinante),
--            CE CF (grego), E2 (travessao, aspas), EF (BOM e o proprio U+FFFD
--            recodificado: U+00EF U+00BF U+00BD) e F0 (emoji).
--   perda    U+FFFD, o caractere de substituicao.
--   interrog acento trocado por "?" ANTES de chegar ao banco, como faz o pipe do
--            Windows PowerShell 5.1: "?" entre letras, "??" junto de letra, ou
--            "?" iniciando palavra. URLs sao descartadas antes da busca. A guarda
--            das migracoes nao enxerga este caso.
--
-- Limites:
--   - Heuristico. Pode acusar texto legitimo: U+00C3 maiusculo seguido de aspas
--     curvas ou de espaco nao separavel; "?" junto de letra em expressao regular.
--     Conferir o trecho antes de concluir.
--   - Um unico "?" no fim da palavra ou isolado NAO e detectado: nao se distingue
--     de uma pergunta.
--   - Iniciais que sao letras maiusculas ou minusculas do portugues (C0, C1, C7,
--     C9, CA, CD, D3, D4, D5, DA, E0, E1, E3, E7, E9, EA, ED) ficam fora de
--     proposito: acusariam texto correto seguido de aspas ou reticencias.
--   - Cobre, em public e app_private: funcoes (corpo, SQL padrao e defaults),
--     constraints, defaults, enums, policies, views, views materializadas,
--     triggers e indices; as policies de storage; e os comentarios de todo
--     objeto criado por usuario no banco.
--   - NAO cobre dados de tabelas, nomes de objetos, nem definicoes de outros
--     schemas.
--   - NAO cobre comentarios de objetos compartilhados do cluster (bancos,
--     papeis e tablespaces), que ficam em pg_shdescription.
--   - Aprovacao nao prova igualdade com o fonte; para isso, comparar manifesto.
-- ============================================================================

do $verify$
declare
  -- Bytes 0x80-0xBF lidos como LATIN1 (U+0080-U+00BF) ou como WIN1252.
  c_cont constant text :=
    '[\u0080-\u00BF\u0152\u0153\u0160\u0161\u0178\u017D\u017E\u0192\u02C6\u02DC'
    || '\u2013\u2014\u2018-\u201A\u201C-\u201E\u2020-\u2022\u2026\u2030\u2039'
    || '\u203A\u20AC\u2122]';
  c_dupla constant text := '(?:[\u00C2-\u00C5\u00CC\u00CE\u00CF]' || c_cont
    || '|[\u00E2\u00EF]' || c_cont || '{2}|\u00F0' || c_cont || '{3})';
  c_perda constant text := '\uFFFD';
  c_interrog constant text := '(?:[A-Za-z]\?+[A-Za-z]|[A-Za-z]\?{2,}|\?{2,}[A-Za-z]|(?:^|[[:space:]''"])\?[A-Za-z])';
  c_url constant text := '[A-Za-z][A-Za-z0-9+.-]*://[^[:space:]''"<>]*';
  v_schemas constant oid[] := array(
    select n.oid from pg_catalog.pg_namespace n where n.nspname in ('public', 'app_private'));
  v_funcoes integer;
  v_objetos integer;
  v_achados integer;
  v_lista text;
begin
  if current_setting('server_encoding') <> 'UTF8' then
    raise exception 'VERIFY CODIFICACAO FALHOU: server_encoding=% (esperado UTF8).',
      current_setting('server_encoding');
  end if;

  with objetos(tipo, nome, txt) as (
    select 'funcao', p.oid::regprocedure::text,
           p.prosrc || ' ' || coalesce(pg_catalog.pg_get_function_sqlbody(p.oid), '')
             || ' ' || coalesce(pg_catalog.pg_get_expr(p.proargdefaults, 0), '')
      from pg_catalog.pg_proc p where p.pronamespace = any(v_schemas)
    union all
    select 'comentario', pg_catalog.pg_describe_object(d.classoid, d.objoid, d.objsubid), d.description
      from pg_catalog.pg_description d
     -- 16384 e o primeiro oid de objeto de usuario; abaixo dele, so os schemas do projeto.
     where d.objoid >= 16384
        or (d.classoid = 'pg_catalog.pg_namespace'::regclass and d.objoid = any(v_schemas))
    union all
    select 'constraint', k.conname::text, pg_catalog.pg_get_constraintdef(k.oid)
      from pg_catalog.pg_constraint k where k.connamespace = any(v_schemas)
    union all
    select 'default', a.adrelid::regclass::text, pg_catalog.pg_get_expr(a.adbin, a.adrelid)
      from pg_catalog.pg_attrdef a join pg_catalog.pg_class c on c.oid = a.adrelid
     where c.relnamespace = any(v_schemas)
    union all
    select 'enum', e.enumtypid::regtype::text, string_agg(e.enumlabel::text, ' | ' order by e.enumsortorder)
      from pg_catalog.pg_enum e join pg_catalog.pg_type t on t.oid = e.enumtypid
     where t.typnamespace = any(v_schemas)
     group by e.enumtypid
    union all
    select 'policy', o.polname::text,
           coalesce(pg_catalog.pg_get_expr(o.polqual, o.polrelid), '') || ' '
           || coalesce(pg_catalog.pg_get_expr(o.polwithcheck, o.polrelid), '')
      from pg_catalog.pg_policy o join pg_catalog.pg_class c on c.oid = o.polrelid
      join pg_catalog.pg_namespace n on n.oid = c.relnamespace
     where n.nspname in ('public', 'app_private', 'storage')
    union all
    select 'view', c.oid::regclass::text, pg_catalog.pg_get_viewdef(c.oid)
      from pg_catalog.pg_class c where c.relnamespace = any(v_schemas) and c.relkind in ('v', 'm')
    union all
    select 'trigger', t.tgname::text, pg_catalog.pg_get_triggerdef(t.oid)
      from pg_catalog.pg_trigger t join pg_catalog.pg_class c on c.oid = t.tgrelid
     where not t.tgisinternal and c.relnamespace = any(v_schemas)
    union all
    select 'indice', i.indexrelid::regclass::text, pg_catalog.pg_get_indexdef(i.indexrelid)
      from pg_catalog.pg_index i join pg_catalog.pg_class c on c.oid = i.indexrelid
     where c.relnamespace = any(v_schemas)
  ),
  achados as (
    select o.tipo, o.nome, r.padrao,
           (select count(*) from regexp_matches(b.txt, r.re, 'g')) as ocorrencias,
           substring(b.txt from '(.{0,20}' || r.re || '.{0,20})') as trecho
      from objetos o
      cross join (values ('dupla', c_dupla), ('perda', c_perda), ('interrog', c_interrog)) as r(padrao, re)
      cross join lateral (
        select case when r.padrao = 'interrog' then regexp_replace(o.txt, c_url, ' ', 'g') else o.txt end
      ) as b(txt)
     where b.txt ~ r.re
  )
  select (select count(*) from objetos where tipo = 'funcao'),
         (select count(*) from objetos),
         (select count(*) from achados),
         (select string_agg(
                   format(E'\n  [%s] %s %s: %s ocorrencia(s), trecho: %s',
                     a.padrao, a.tipo, a.nome, a.ocorrencias,
                     -- Trecho em ASCII, para a mensagem sair igual em qualquer sessao.
                     (select string_agg(case when ascii(x.c) between 32 and 126 then x.c
                                             when ascii(x.c) < 32 then ' '
                                             else '<U+' || upper(lpad(to_hex(ascii(x.c)), 4, '0')) || '>' end,
                                        '' order by x.n)
                        from regexp_split_to_table(a.trecho, '') with ordinality as x(c, n))),
                   '' order by a.tipo, a.nome, a.padrao)
            from achados a)
    into v_funcoes, v_objetos, v_achados, v_lista;

  -- Zero funcoes indica banco errado ou schema ausente, nao aprovacao.
  if v_funcoes = 0 then
    raise exception 'VERIFY CODIFICACAO FALHOU: nenhuma funcao encontrada em public e app_private.';
  end if;

  if v_achados > 0 then
    raise exception 'VERIFY CODIFICACAO FALHOU: % achado(s) em % objetos. Conferir cada trecho:%',
      v_achados, v_objetos, v_lista;
  end if;

  raise notice 'VERIFY CODIFICACAO APROVADO: % objetos conferidos (% funcoes), 0 achados.',
    v_objetos, v_funcoes;
end;
$verify$;
