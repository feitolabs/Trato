# Checklist de lançamento — os 7 bloqueios da V2

> Fonte: Auditoria e Escopo V2, seção 7 (29/10/2026), vale por D13. "Antes do primeiro pagamento real, resolver estes
> pontos em uma fonte de verdade e assinar responsáveis e datas." **Esta é essa fonte de verdade (rascunho).**
> Não é parecer jurídico. Donos abaixo são os **sugeridos pela V2**; nomes e datas: `[A DEFINIR: João]` (P19).
> Status revisto em 05/12/2026 contra os arquivos do repositório (sem conferir produção, banco real, Stripe ou contratos).
> Legenda: 🔴 aberto · 🟡 em andamento (rascunho existe) · 🟢 resolvido.

## Resumo

| # | Bloqueio | Dono (V2) | Responsável / data | Status |
|---|---|---|---|---|
| 1 | Fluxo financeiro | Financeiro + jurídico + parceiro | `[A DEFINIR]` | 🟡 |
| 2 | Preço e margem | Negócio + financeiro | `[A DEFINIR]` | 🟡 |
| 3 | Regra única de serviço | Produto + jurídico + operações | `[A DEFINIR]` | 🟡 |
| 4 | Responsabilidade e promessa | Jurídico | `[A DEFINIR]` | 🟡 |
| 5 | Dados e verificação | Privacidade + segurança | `[A DEFINIR]` | 🟡 |
| 6 | Atendimento | Operações + jurídico | `[A DEFINIR]` | 🔴 |
| 7 | Escopo geográfico | Operações + crescimento | `[A DEFINIR]` | 🟡 |

**Nenhum pagamento real até todos ficarem 🟢.** Hoje nenhum está.

---

## 1. Fluxo financeiro

**Definição exigida (V2):** parceiro contratado; titularidade/contas; split; liquidação; fundos insuficientes; reembolso; chargeback; prazo; suporte e conciliação. Não chamar de custódia protegida sem base contratual e regulatória.

| Já existe | O que falta |
|---|---|
| D15 e D16: **Stripe**, caminho A (ledger só espelha o parceiro; sem saldo próprio nem saque) | Contrato e confirmação por escrito do Stripe: não há registro nos arquivos |
| Comparação pública dos provedores: `docs/provedores-pagamento.md` | Confirmar se a proposta de 2 provedores (P16) ainda é exigida, já que o Stripe foi escolhido |
| Rascunho `docs/juridico/politica-de-pagamentos.md` | Confirmar por contrato: retenção/split, saldo negativo, chargeback, reembolso, KYC (P7) |
| Backend "pago só após o provedor" (V2.2) | Parecer do Adv. pagamentos sobre split ≠ custódia e enquadramento (itens 1 e 11 de `docs/advogado-e-contador.md`) |
| | Conciliação diária com o relatório do parceiro (tarefa V2.5) |
| | Conferir se a F3.5 refeita para o caminho A está aplicada no banco (não conferido nesta revisão) |

## 2. Preço e margem

**Definição exigida:** take rate inicial, mínimo se houver, método aceito, parcelamento, quem absorve custo, simulação por ticket/canal. Retirar do texto as decisões antigas conflitantes.

| Já existe | O que falta |
|---|---|
| **App gratuito, sem taxa do Trato** (João, 18/11/2026; substitui D2, D16/P2 e D17) | Orçamento do custo do Stripe, que o Trato assume no Pix e no cartão à vista (parcelamento: cliente) |
| P2, P3 e P5 encerradas pela decisão de 18/11 (`harness/PENDENCIAS.md`) | Custo de parcelamento ainda não cadastrado: falta confirmar parcelamento em BRL com o Stripe (PROGRESSO 28/11, BE-62) |
| Simulador `trato/margem/` removido (`5906fa7`); `docs/simulacao-margem.md` é histórico | Pedido mínimo: sem decisão registrada |
| | Revisar textos de tela e docs antigos que ainda citem taxa (não conferido nesta revisão) |
| | Como sustentar o custo sem receita: sem decisão registrada |

## 3. Regra única de serviço

**Definição exigida:** aceite, prazo para pagar, falta, remarcação, cancelamento, confirmação automática, disputa que congela repasse e retrabalho; distinção entre política da plataforma e direito legal.

| Já existe | O que falta |
|---|---|
| **P1 decidida** (D16): 48 h para o cliente confirmar + 7 dias de janela de reclamação, prazos separados | Demais prazos e regras de P17 com o jurídico |
| Prazos em tabela de configuração; rascunho `docs/juridico/politica-de-cancelamento-e-disputa.md` | Adv. consumidor revisa: arrependimento, serviço iniciado, garantia legal (itens 5 e 6) |
| Máquina de estados (F4.1) | Parceiro confirma se aceita pausar o repasse em disputa (P7) |
| | Textos de tela alinhados à política (V2.1 ajudou; revisar Conclusão e Relatar problema) |
| | Aprovação conjunta de Produto, jurídico e Operações; versão e data de vigência |

## 4. Responsabilidade e promessa

**Definição exigida:** papel do marketplace, relação de consumo, responsabilidade por profissional, limites da garantia e texto comercial. Não confiar em cláusula genérica de isenção.

| Já existe | O que falta |
|---|---|
| Termos v1.2 em `docs/juridico/publicacao-v1.2/termos-de-uso-v1.2.md`, **não publicados**: 20 marcas `[PREENCHER]`; o código ainda registra a versão 1.1 | Preencher as marcas (`publicacao-v1.2/pendencias.md`); Adv. consumidor: papel do Trato, responsabilidade, regresso (item 3) |
| Textos proibidos barrados no app pelo `harness/verificar` (D13) | Adv. trabalhista: níveis, avaliações, recusa, risco de vínculo (item 4) |
| Sem garantia financiada pelo Trato (D13/P8) | Contrato do profissional (autonomia, aceite, sem exclusividade) |
| | João confirma os textos de onboarding (P14) sem promessas proibidas |
| | Texto comercial final (promessa de lançamento da V2, seção 8) revisado |

## 5. Dados e verificação

**Definição exigida:** mapa de dados, propósito/base legal, fornecedor, acesso, prazo de retenção, exclusão, incidentes, direitos e revisão humana.

| Já existe | O que falta |
|---|---|
| Mapa de dados: `docs/modelo-de-dados.md` | João escolhe o **fornecedor de verificação** (P10), proporcional ao risco da categoria |
| Política v1.2 em `publicacao-v1.2/politica-de-privacidade-v1.2.md` (**7 marcas `[PREENCHER]`**); guarda fixada em 5 anos no texto | Adv. dados: bases legais, **RIPD** de biometria e antecedentes, prazos de retenção (N10, itens 7 e 12) |
| RLS e endereço só após contratação; auditoria imutável | Nomear o **encarregado (DPO)** e o plano de incidente |
| Verificação com envio de documentos existe no código (coleta em produção não conferida) | Fluxo de revisão humana (item 13): conferir o T14.9/14.10 com o advogado |
| Sem SMS no piloto (D16) | Transferência internacional de dados, se houver |
| | Aplicar o plano de segurança do banco (`docs/seguranca-banco.md`) antes de dados reais |

## 6. Atendimento

**Definição exigida:** canais, cobertura, urgência, capacidade, registro de protocolo, cancelamento no canal adequado e indicadores exigidos conforme enquadramento.

| Já existe | O que falta |
|---|---|
| Tela de central de ajuda; painel admin com fila de casos (em andamento em outra sessão) | Definir canais, dias e horários e **capacidade** da equipe no piloto |
| Textos sem promessa de atendimento contínuo (D13) | Registro de protocolo e prazo de resposta |
| | **Sinalizar ao advogado:** o Decreto 13.135/2026 (SAC), citado na V2 com entrada em vigor indicada para 2/11/2026, fala em atendimento humano e em dados dos modelos de atendimento à Senacon. O texto **não foi reconferido** aqui. Perguntar: o Trato se enquadra? Que obrigações e prazos? (P18, item 14) |
| | Canal para cancelamento e para o titular de dados |
| | Indicadores a medir (tempo de resposta e de resolução) |

## 7. Escopo geográfico

**Definição exigida:** cidade, bairros, categorias e quantidade de profissionais verificados antes do marketing ao cliente.

| Já existe | O que falta |
|---|---|
| D16: **Belo Horizonte/MG** com Limpeza residencial, Montagem de móveis e Pintura de interiores; cidade fechada até o João abrir | Confirmar os **bairros** |
| Seeds aplicados no Supabase real em 31/10 com OK do João (PROGRESSO; a linha de lá cita só 2 das 3 categorias) | Confirmar o recorte do piloto: PROGRESSO registra depois 22 categorias e 2 cidades no banco, e os Termos v1.2 citam BH **e Divinópolis** |
| | Definir **quantos profissionais verificados** são necessários antes de abrir a demanda |
| | Recrutamento inicial e entrevistas dos dois lados |
| | Ativar a cidade só na abertura do piloto (precisa de OK para escrever no banco) |

---

## Ordem sugerida

1. Preencher as marcas `[PREENCHER]` dos Termos e da Privacidade v1.2.
2. Confirmar o recorte do piloto (cidades, categorias, bairros, número de profissionais).
3. Fechar P17 com o jurídico e decidir como sustentar o custo do Stripe.
4. Contratar o Adv. pagamentos primeiro, depois consumidor, dados e trabalhista (`docs/advogado-e-contador.md`).
5. Revisar os documentos de `docs/juridico/` com os advogados.
6. P19: preencher donos e datas aqui e marcar 🟢 só com evidência (contrato, parecer, política aprovada).

## Critério de "pronto para o primeiro pagamento real"

- [ ] Contrato com o parceiro assinado e fluxo confirmado por escrito
- [ ] Custo do Stripe assumido pelo Trato orçado (app gratuito)
- [ ] Política de cancelamento e disputa aprovada por jurídico e parceiro
- [ ] Termos, privacidade e política de pagamentos revisados e versionados
- [ ] RIPD, DPO e retenção definidos
- [ ] Atendimento operando e enquadramento no decreto do SAC respondido
- [ ] Cidade, categorias e profissionais verificados suficientes
- [ ] Donos e datas assinados (P19)
