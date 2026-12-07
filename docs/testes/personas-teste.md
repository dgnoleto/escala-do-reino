# Personas de teste — Escala do Reino

Projeto de teste: teste-plataforma-do-reino (ref yshmtmjqwwsjrclhaqaf)
Site: teste.plataformadoreino.com
Atualizado em: 06/12/2026

## Regras
- Somente dados fictícios. Nenhum dado real do Ministério Shalom.
- Senhas NÃO ficam neste arquivo. Cada conta tem senha própria, guardada no gerenciador de senhas do responsável.
- E-mails no domínio exemplo.com (reservado para testes).
- Ao incluir uma persona nova, adicione uma linha na seção certa e registre a data.

## A. Personas ativas (testes funcionais de permissões e isolamento)

1. Administrador A — teste.admin.a@exemplo.com. Cria a igreja "Teste A" e emite convites. Status (06/12/2026): criada; ex-admin da "Teste A" (is_admin = false), ainda membro.
2. Administrador B (aparece no app como "Administrador 2") — teste.admin.b@exemplo.com. Recebeu a administração da "Teste A" por convite. Status: admin da "Teste A" (is_admin = true no banco).
3. Líder de Liturgia (Willian) — lider.liturgia@exemplo.com. Senha: (gerenciador de senhas). Papel: papel intermediário dentro da Igreja Teste A. Status (07/12/2026): conta criada e vinculada à Igreja Teste A como membro ativo (is_admin = false), com onboarding concluído. Testes de permissão pela aplicação: pendentes.
4. Liderado (Gilbson) — liderado@exemplo.com. Senha: (gerenciador de senhas). Papel: papel mais restrito dentro da Igreja Teste A. Status (07/12/2026): conta criada e vinculada à Igreja Teste A como membro ativo (is_admin = false), com onboarding concluído. Testes de permissão pela aplicação: pendentes.
5. Convidado — convidado.teste@exemplo.com. Resgata o convite emitido pelo Administrador A. Status: convite usado em 06/12/2026, nome "Convidado A", entrou como Membro da "Teste A". Sem opção de criar igreja (comportamento esperado). Não vê a opção de criar igreja. Cadastro do zero mostra a opção.
5b. Administrador C — teste.admin.c@exemplo.com. Cadastrado sem convite e criou a igreja "Teste B" no primeiro acesso. Usado no teste de isolamento. Status: admin da "Teste B".
6. Sem sessão — nenhuma conta. Testa o acesso sem login (logos, páginas restritas). Status (06/12/2026): testado. Aba anônima mostra a tela de login.

## B. Personas para testes de volume (escala), a incluir depois

Líder e equipe de louvor: Líder Louvor (lider.louvor@exemplo.com), Ministro Louvor A, Ministro Louvor B, Baterista A, Baterista B, Guitarrista A, Guitarrista B, Backvocal A, Backvocal B, Backvocal C.

Dança: Líder Dança, Ministra da Dança A, Ministra da Dança B, Ministra da Dança C, Ministra da Dança D, Dançarina A, Dançarina B, Dançarina C.

Transmissão, projeção e som: Transmissão A, Transmissão B, Transmissão C, Projeção A, Projeção B, Projeção C, Sonoplasta A, Sonoplasta B, Sonoplasta C.

Recepção, segurança e pregação: Recepção A, Recepção B, Recepção C, Segurança A, Segurança B, Segurança C, Pregador A, Pregador B, Pregador C.

Outros: Oportunidade A, Oportunidade B, Oportunidade C (a confirmar o que significa).

## C. Histórico de testes

06/12/2026: lista criada com 6 personas ativas e a lista de volume. Confirmação de e-mail desligada no projeto de teste.
06/12/2026: Administrador A cadastrado e igreja "Teste A" criada sem erro.
06/12/2026: convite para Administrador B gerado e usado. Administração da "Teste A" transferida para o Administrador B. Confirmado no banco: is_admin true para B e false para A. Após recarregar, A aparece só como Membro.
06/12/2026 (observação de interface): logo após renunciar, a tela de membros de A ficou com botões de admin e a contagem desatualizada até recarregar. O servidor bloqueou a lista. Registrar como ajuste de interface.
06/12/2026: Administrador C cadastrado sem convite e igreja "Teste B" criada no primeiro acesso.
06/12/2026: quem entra por convite não vê a opção de criar igreja. Comportamento intencional.
06/12/2026: teste do convidado APROVADO. Convite recebido, nome confirmado como "Convidado A", acesso de Membro à "Teste A".
06/12/2026: ISOLAMENTO COMPROVADO no banco, com simulação de sessão, em quatro funções do app:
  1) list_church_members (Teste B): controle admin C = 1 linha; admin B = erro 42501.
  2) get_church_settings (Teste B): controle admin C = 1 linha; admin B = erro 42501.
  3) list_church_invitations (Teste A): controle admin B = 2 linhas; admin C = erro 42501.
  4) list_church_teams (Teste B): controle admin C = 1 linha; admin B = erro 42501.
Método: cada erro veio do bloco de tentativa, porque o controle do mesmo teste funcionou.
Observação: o teste feito só pela URL e pela tela não provava isolamento; foi substituído pelo teste no banco.
06/12/2026: teste de acesso cruzado APROVADO. O link de membros da Teste A não abre na Teste B (Administrador B).
06/12/2026: teste sem sessão APROVADO. Aba anônima mostra a tela de login.
06/12/2026: teste do convidado APROVADO (cadastro do zero mostra opção de criar igreja; convite não mostra).
07/12/2026: contas criadas para Líder de Liturgia (Willian) e Liderado (Gilbson), ambas vinculadas à Igreja Teste A como membros ativos, confirmadas no banco. Pendente: testes de permissão pela aplicação para as duas personas.
Pendente: testes de permissão pela aplicação para Líder de Liturgia e Liderado; list_team_members e permissões de líder de equipe.
