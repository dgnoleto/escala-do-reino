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
