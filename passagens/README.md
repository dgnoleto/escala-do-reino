# Passagens entre agentes

Registro versionado de passagens de contexto entre os agentes do projeto **Escala do Reino** (Claude, Codex, Antigravity e Claude Code).

Issue de criação: #157

## Convenções

- **Nome do arquivo:** `AAAA-MM-DD-autor-para-destinatario-assunto.md`
- **Modelo obrigatório:** [`MODELO-PASSAGEM.md`](./MODELO-PASSAGEM.md)
- **Vínculo com issue:** toda passagem deve citar a issue relacionada no cabeçalho. Sem issue vinculada, o Antigravity não executa, conforme `AGENTS.md`.
- **Rótulos de verificação:** toda afirmação na passagem deve usar `[VERIFICADO]`, `[DECLARADO]` ou `[NÃO VERIFICADO]`.
- **Atualização do estado atual:** `docs/ESTADO-ATUAL.md` só é alterado no PR que fecha a passagem, e apenas com itens `[VERIFICADO]`.

## Passagens ativas

| Data | Autor | Destinatário | Assunto | Issue | Status |
| --- | --- | --- | --- | --- | --- |
| 2026-12-14 | Claude | Antigravity | Quadro Sprint 5 | #147, #150 | respondida |
| 2026-12-14 | Claude | Claude Code | Leitura da situação atual | #147, #150 | aberta |

## Passagens encerradas (`passagens/arquivo/`)

As passagens concluídas ou arquivadas são movidas para [`passagens/arquivo/`](./arquivo/).

- Nenhuma passagem encerrada registrada ainda.

## Regras de operação da pasta
- Ciclo de PR: cada ciclo começa com uma branch nova a partir de origin/main. Branch já mesclada não é reutilizada.
- Estado atual: atualizado conforme docs/operacao/GUIA-TRABALHO-GITHUB.md (seção 8) e o checkpoint de docs/ESTADO-ATUAL.md. A atualização não fica restrita ao PR de encerramento da passagem.
- Dados sensíveis e bases de dados: seguem as regras já existentes do projeto e as autorizações por ação do responsável.
