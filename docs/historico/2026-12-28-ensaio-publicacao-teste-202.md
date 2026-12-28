# Ensaio de publicação por branch própria no TESTE (28/12/2026, issue #202)

- **Site:** `teste.plataformadoreino.com`. O piloto não foi acessado.
- **Executor:** Claude, pela API da Hostinger. **Autorização:** do PO, em 28/12/2026, para uma execução.
- **Pergunta:** quando e em qual branch a Hostinger religa o deploy automático ao publicar com `hosting_nodejs_start-build`?

## Leituras

Horários em UTC, dos campos do próprio build.

| Momento | Build | Estado do build | Deploy automático |
| --- | --- | --- | --- |
| Antes | `01a2b9d3-3f88-7a6a-858f-79a1a21eff48` (`c23ff7f`) | concluído | `main` |
| Disparo de `prod/rollback-7101b9a`, 22:29:20 | `01a2bec5-c10d-75a5-b59f-4840978430f6` | em execução, sem commit lido | ainda `main` |
| Depois do fim desse build, 22:29:32 | o mesmo, commit `7101b9a` | concluído | `prod/rollback-7101b9a` |
| Depois da remoção | o mesmo | concluído | nulo |
| Disparo de `main`, 22:29:51 | `01a2bec6-37bc-707e-bd95-14862d8100ff` | pendente | ainda nulo |
| Durante esse build | o mesmo, commit `c23ff7f` já clonado | em execução | `main` |
| Depois do fim desse build, 22:30:04 | o mesmo | concluído | `main` |

## Conclusões

1. O deploy automático é religado **na branch publicada**, mesmo quando a configuração anterior apontava para outra.
2. Ele é religado **durante o build**, e não no disparo. Uma remoção feita logo após o disparo pode ler nulo e ser desfeita em seguida.
3. Se a configuração anterior aponta para outra branch, ela continua valendo até o build trocá-la. Por isso o deploy automático precisa estar nulo **antes** do disparo.
4. O log traz o nome do arquivo principal. Os dois builds de `c23ff7f`, de 27/12 e de 28/12, geraram o mesmo nome: `index-Cr9NqFsq.js`. O de `7101b9a` gerou `index-DB8hzBnN.js`.

## Estado final

O site de teste voltou à `main` em `c23ff7f`, com o mesmo arquivo principal e o deploy automático em `main`, como estava antes.

## Limites

- Uma execução de cada caso. O instante exato da troca não foi medido, só o intervalo entre leituras.
- Não foram ensaiados disparo sem resposta, build com falha nem push em branch bloqueada.
- A página servida não foi comparada com o log, porque a rede do executor não alcança o site.
