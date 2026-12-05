# Ambientes da Escala do Reino

> Referência única sobre quais ambientes existem, qual banco Supabase cada um usa e o que é permitido em cada um.
> Relacionada à issue #124 (ambiente de teste separado do piloto).
> Última atualização: 05/12/2026.

## Projetos Supabase (identificação obrigatória)

Todo prompt, tarefa ou configuração que envolva Supabase deve citar o identificador do projeto, e não só o nome.

| Papel | Projeto | Identificador | Regra |
|---|---|---|---|
| **Produção (piloto)** | `jvpctgqudvjealzileib` | `jvpctgqudvjealzileib` | Dados reais. Somente leitura e apenas com autorização expressa. Escrita, SQL, migração, deploy e branching exigem autorização própria. |
| **Teste** | `teste-plataforma-do-reino` | `yshmtmjqwwsjrclhaqaf` | Dados fictícios. Escrita permitida apenas em tarefas expressamente autorizadas. |

Linha de identificação para prompts: `Supabase produção = jvpctgqudvjealzileib; teste = yshmtmjqwwsjrclhaqaf.`

## Matriz de ambientes

| Ambiente | Endereço | Supabase | Dados | Autenticação | Status |
|---|---|---|---|---|---|
| Piloto | plataformadoreino.com | `jvpctgqudvjealzileib` | Reais (Ministério Shalom) | Ligada, com confirmação de e-mail; cadastro público fechado | Em produção |
| Teste | teste.plataformadoreino.com | `yshmtmjqwwsjrclhaqaf` | Fictícios (personas) | Cadastro ligado; confirmação de e-mail desligada apenas aqui | Publicado no endereço temporário; schema não aplicado; domínio pendente (#124) |
| Laboratório | Local / ambientes descartáveis | Projetos de laboratório | Fixtures | Conforme cada laboratório | Ver `LABORATORIOS.md` |

## Regras

1. O piloto guarda dados reais. Nenhum teste manual, automatizado ou de carga é feito nele.
2. A confirmação de e-mail só é desligada no ambiente de teste. No piloto ela continua ligada.
3. Personas e senhas de teste nunca são gravadas no repositório. Ficam no projeto de teste, fora do versionamento.
4. Schema é aplicado por migrations versionadas, nos dois ambientes.
5. SQL, migração e deploy seguem a regra de escopo do AGENTS.md: exigem autorização expressa.
6. Variáveis `VITE_*` são fixadas no build. Trocar a variável exige novo build.
7. Conectores e servidores MCP de agentes devem ser configurados para apontar a um único projeto por vez, com o identificador explícito (issue #72).

## Rótulos no GitHub

| Rótulo | Significado |
|---|---|
| `ambiente:piloto` | A issue ou PR afeta o piloto ou seus dados reais |
| `ambiente:teste` | A issue ou PR afeta o ambiente de teste |
| `ambiente:laboratorio` | A issue ou PR afeta laboratórios e fixtures |

## Pendências da implementação do ambiente de teste (#124)

- [x] Criar projeto Supabase de teste (`yshmtmjqwwsjrclhaqaf`, região São Paulo)
- [x] Publicar o app de teste na Hostinger, no endereço temporário
- [ ] Aplicar schema por migrations versionadas (depende de autorização expressa)
- [x] Desligar confirmação de e-mail somente no projeto de teste
- [ ] Criar personas de teste fora do repositório
- [ ] Configurar o callback do Google para o projeto de teste
- [ ] Conectar `teste.plataformadoreino.com` ao app de teste na Hostinger, com DNS e SSL
- [ ] Restringir o conector Supabase de produção no claude.ai e os servidores MCP do piloto (issue #72)

## Referências

- `docs/ambientes/LABORATORIOS.md`: regras dos laboratórios locais
- `docs/operacao/GUIA-TRABALHO-GITHUB.md`: uso dos rótulos
- Issue #124 e issue #72
