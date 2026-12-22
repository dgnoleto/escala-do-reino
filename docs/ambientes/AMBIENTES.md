# Ambientes da Escala do Reino

> Referência única sobre quais ambientes existem, qual banco Supabase cada um usa e o que é permitido em cada um.
> Relacionada à issue #124 (ambiente de teste separado do piloto) e à issue #72 (contenção de acesso MCP ao piloto).
> Última atualização: 21/12/2026.

## Projetos Supabase (identificação obrigatória)

Todo prompt, tarefa ou configuração que envolva Supabase deve citar o identificador do projeto, e não só o nome.

| Papel | Projeto | Identificador | Regra |
|---|---|---|---|
| **Produção (piloto)** | `jvpctgqudvjealzileib` | `jvpctgqudvjealzileib` | Dados reais. Acesso restrito ao Claude (PR #132, `AGENTS.md` v1.6.0); Antigravity e Codex não têm acesso. Toda ação (inclusive leituras, SQL, migração, deploy e branching) exige autorização expressa. |
| **Teste** | `teste-plataforma-do-reino` | `yshmtmjqwwsjrclhaqaf` | Dados fictícios. Acesso para Claude, Antigravity e Codex (PR #132, `AGENTS.md` v1.6.0). Escrita permitida apenas em tarefas expressamente autorizadas. |

Linha de identificação para prompts: `Supabase produção = jvpctgqudvjealzileib; teste = yshmtmjqwwsjrclhaqaf.`

## Matriz de ambientes

| Ambiente | Endereço | Supabase | Dados | Autenticação | Status |
|---|---|---|---|---|---|
| Piloto | plataformadoreino.com | `jvpctgqudvjealzileib` | Reais (Ministério Shalom) | Ligada, com confirmação de e-mail; cadastro público fechado | Em produção |
| Teste | teste.plataformadoreino.com | `yshmtmjqwwsjrclhaqaf` | Fictícios (personas) | Cadastro ligado; confirmação de e-mail desligada apenas aqui | No ar em `teste.plataformadoreino.com`; schema aplicado; personas versionadas sem credenciais em `docs/testes/personas-teste.md` (PR #133); pendentes da #124: proposta em `docs/`, diff de schema e testes de Líder de Liturgia e Liderado |
| Laboratório | Local / ambientes descartáveis | Projetos de laboratório | Fixtures | Conforme cada laboratório | Ver `LABORATORIOS.md` |

## Regras

1. O piloto guarda dados reais. Nenhum teste manual, automatizado ou de carga é feito nele.
2. A confirmação de e-mail só é desligada no ambiente de teste. No piloto ela continua ligada.
3. Senhas e credenciais de teste nunca são gravadas no repositório. O registro de personas fictícias (sem credenciais) é versionado em `docs/testes/personas-teste.md` (PR #133).
4. Schema é aplicado por migrations versionadas, nos dois ambientes.
5. SQL, migração e deploy seguem a regra de escopo do AGENTS.md: exigem autorização expressa.
6. Variáveis `VITE_*` são fixadas no build. Trocar a variável exige novo build.
7. O acesso dos agentes aos projetos Supabase é definido pelo responsável e registrado no `AGENTS.md` v1.6.0 (PR #132). Por decisão final de contenção da issue #72 (12/12/2026), o conector Supabase da conta `claude.ai` permanece disponível ao Claude; Antigravity e Codex seguem restritos ao projeto de teste (`yshmtmjqwwsjrclhaqaf`); e toda ação no piloto — inclusive leitura — exige autorização expressa do responsável registrada antes da execução (ver seção abaixo).

## Contenção e acesso sob demanda ao piloto (#72)

### Decisão final de contenção (12/12/2026)

- O conector Supabase da conta `claude.ai` é mantido disponível ao Claude, para que pelo menos um dos três agentes tenha acesso ao projeto piloto (`jvpctgqudvjealzileib`) para comparações e análises futuras.
- Antigravity e Codex seguem restritos exclusivamente ao projeto de teste (`yshmtmjqwwsjrclhaqaf`), conforme `AGENTS.md` v1.6.0, seção 2.9.
- Toda ação no piloto — inclusive leitura — exige autorização expressa do responsável, registrada antes da execução.

### Procedimento de acesso sob demanda ao piloto

1. **Pedido prévio:** descrever claramente a ação pretendida e o motivo antes de qualquer acesso.
2. **Autorização expressa:** obter autorização expressa do responsável na conversa antes de executar a ação.
3. **Execução delimitada:** executar somente a ação autorizada, pelo Claude, via conector Supabase da conta `claude.ai`.
4. **Registro de evidência:** registrar a evidência em comentário na issue #72 ou na issue específica da ação, sem dados pessoais e sem credenciais.
5. **Ausência de vínculo persistente:** garantir que nenhuma configuração persistente fique apontando para o piloto ao final.

### Reabilitação de MCP local para o piloto

- **Não aplicável por padrão.** Os servidores MCP locais (Claude Code, Antigravity e Codex) não apontam para o piloto (`jvpctgqudvjealzileib`).
- Qualquer uso ou reabilitação de MCP local apontando para o piloto exige nova decisão expressa do responsável, registrada na issue #72.

### Estado local verificado

- No checkout local, `.env.local` e `supabase/.temp/project-ref` devem apontar exclusivamente para o projeto de teste (`yshmtmjqwwsjrclhaqaf`).
- Qualquer alteração desses arquivos locais para apontar ao piloto exige a mesma autorização expressa prévia do responsável.

### Tokens de acesso ao Supabase (#72)

1. **Antigravity e Codex:** não recebem token com acesso ao projeto piloto (`jvpctgqudvjealzileib`), nem para leitura. Utilizam somente um token de escopo restrito ao projeto de teste (`yshmtmjqwwsjrclhaqaf`), com permissão de leitura e escrita de banco (`Database read-write`) apenas quando necessário para o teste.
2. **Acesso ao piloto pelo Claude:** o acesso ao piloto (`jvpctgqudvjealzileib`) fica restrito somente ao Claude, exclusivamente pelo conector da conta `claude.ai`, com autorização expressa por ação (sem emissão de token de acesso ao piloto).
3. **Proibição de tokens de conta inteira (`legacy`):** tokens de conta inteira (`legacy`) não podem ser usados pelos agentes. Qualquer token com acesso à conta inteira deve ser revogado quando não tiver uso justificado.
4. **Verificação prévia obrigatória (Antigravity e Codex):** antes de usar um token destinado ao Antigravity ou ao Codex, verificar no detalhe dele, na tela de tokens do Supabase, que o projeto piloto (`jvpctgqudvjealzileib`) aparece como inalcançável.

## Rótulos no GitHub

| Rótulo | Significado |
|---|---|
| `ambiente:piloto` | A issue ou PR afeta o piloto ou seus dados reais |
| `ambiente:teste` | A issue ou PR afeta o ambiente de teste |
| `ambiente:laboratorio` | A issue ou PR afeta laboratórios e fixtures |

## Pendências da implementação do ambiente de teste (#124)

- [x] Criar projeto Supabase de teste (`yshmtmjqwwsjrclhaqaf`, região São Paulo)
- [x] Publicar o app de teste na Hostinger, no endereço temporário
- [ ] Aplicar schema no projeto de teste (`yshmtmjqwwsjrclhaqaf`): aplicado; falta registrar o diff de schema entre teste e piloto no repositório (#124)
- [x] Desligar confirmação de e-mail somente no projeto de teste
- [x] Versionar personas de teste sem credenciais em `docs/testes/personas-teste.md` (PR #133) — pendentes criação e testes de Líder de Liturgia e Liderado
- [ ] Configurar o callback do Google para o projeto de teste
- [x] Conectar `teste.plataformadoreino.com` ao app de teste na Hostinger (site no ar; issue #124)
- [x] Decidir o acesso do conector Claude ao piloto (06/12/2026, consolidado em 12/12/2026): conector mantido disponível ao Claude com autorização expressa por ação; Antigravity e Codex restritos ao projeto de teste (PR #132). Decisão final de contenção e procedimento sob demanda documentados neste arquivo (issue #72).

## Comparação de estrutura: teste × piloto (21/12/2026)

Leitura somente de catálogo nos projetos de teste (`yshmtmjqwwsjrclhaqaf`) e piloto (`jvpctgqudvjealzileib`):

- **Colunas das tabelas comuns** (exceto `church_liturgy_leaders`): idênticas nos dois ambientes (`249` colunas, mesmo hash).
- **Permissões de tabela** (`SELECT`, `INSERT`, `UPDATE`, `DELETE`, `TRUNCATE`, `REFERENCES`, `TRIGGER`, `MAINTAIN`) para `anon`, `authenticated` e `service_role`: nenhum privilégio nos dois ambientes.
- **Papéis, `USAGE` no schema e `BYPASSRLS`:** iguais nos dois ambientes.
- **Políticas de linha e RLS:** zero políticas nos dois ambientes; RLS ativo em todas as tabelas.
- **Funções em `public`:** 75 de 78 idênticas no corpo e nos privilégios de execução. As 3 diferentes são `create_church_event`, `create_church_event_edition` e `assign_event_liturgy_leader` (substituídas pela `030`). Funções novas presentes só no teste: as 4 criadas pelas migrations `030` e `031`.
- **Diferenças esperadas:**
  - **(a)** Tabela `app_private.church_liturgy_leaders` (migration `030`) existe só no teste, com `FORCE RLS` ligado (a confirmar se é intencional na `030`).
  - **(b)** Privilégios padrão de tabelas novas em `public` criadas por `postgres`: o piloto concede a `anon` `MAINTAIN`, `REFERENCES`, `TRIGGER` e `TRUNCATE`; o teste não. Atribuído à migration `029`.
- **Diferença não explicada:**
  - **(c)** Privilégios padrão de sequências novas em `public` criadas por `postgres`: o piloto concede `UPDATE` a `anon`, `authenticated` e `service_role`; o teste não. A `029` não altera sequências. Não há sequências em `public` nem em `app_private` nos dois ambientes. Não bloqueante para janela de deploy, desde que o pacote não crie nem dependa de sequência (`030` e `031` não criam). Pendente de revisão futura.

### Pendências em aberto (21/12/2026)

- Confirmar se o `FORCE RLS` da `app_private.church_liturgy_leaders` é intencional na `030`.
- Explicar a origem do padrão de `UPDATE` em sequências novas no piloto.
- Testes de tela pendentes (líder fora da lista; criação de evento), dependentes da tela de líder de liturgia.
- Decisão do PO sobre o merge do PR #165.

## Referências

- `docs/ambientes/LABORATORIOS.md`: regras dos laboratórios locais
- `docs/operacao/GUIA-TRABALHO-GITHUB.md`: uso dos rótulos
- Issue #124 e issue #72
