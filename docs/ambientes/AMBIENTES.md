# Ambientes da Escala do Reino

> Referência única sobre quais ambientes existem, qual banco Supabase cada um usa e o que é permitido em cada um.
> Relacionada à issue #124 (ambiente de teste separado do piloto).
> Última atualização: 06/12/2026.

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
7. O acesso dos agentes aos projetos Supabase é definido pelo responsável e registrado no `AGENTS.md` v1.6.0 (PR #132). O Claude tem acesso total aos dois projetos (teste e piloto). Antigravity e Codex têm acesso somente ao projeto de teste (`yshmtmjqwwsjrclhaqaf`). O conector do Claude não é restrito por decisão do responsável em 06/12/2026; a contenção de acesso ao piloto continua em aberto na issue #72.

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
- [x] Decidir o acesso do conector Claude ao piloto (06/12/2026): acesso total mantido. Antigravity e Codex restritos ao projeto de teste (PR #132). Contenção definitiva segue na issue #72.

## Referências

- `docs/ambientes/LABORATORIOS.md`: regras dos laboratórios locais
- `docs/operacao/GUIA-TRABALHO-GITHUB.md`: uso dos rótulos
- Issue #124 e issue #72
