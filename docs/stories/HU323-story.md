# HU323 — _library: recusar booleano em texto ou nulo

## Contexto

| Campo | Valor |
|-------|-------|
| Card | Trello, board Dodo Monitoring, lista Backlog (https://trello.com/c/YGXRnxVS) |
| Track | **Security-Critical** (Gate 1 aprovado em 2026-12-17). Mexe em NetworkPolicy e securityContext de 22 charts |
| Repo | `dodo_helm_charts`: helpers de `charts/_library` e `scripts/render-checks.sh` |
| Branch | `fix/HU323-library-booleanos`, a partir de `main` (`fdd7141`) |
| Outros repos | Nenhuma mudança |
| Origem | Pergunta Q5 do Gate 2 da HU313 (card PV9td1eJ). A HU313 cobriu só o `aegis-agent` |

---

## User Story

**Como** time de engenharia da Oppervision
**Quero** que os helpers da `_library` recusem booleano em texto ou nulo
**Para** que `--set-string x=false` ou um valor em branco não ligue, desligue ou injete nada por engano nos charts

### Deve
- Falhar no render quando um booleano lido pela `_library` não for `true` ou `false` (D1 a D3).
- Ter teste no CI que falhe quando um booleano novo da `_library` entrar sem guarda (D6).
- Manter sem mudança o render dos values do repo (AC1).

### Não faz parte desta HU
- Os cerca de 140 booleanos que os templates de cada chart leem por conta própria (o `aegis-kong` tem 21). Vão para um card novo no Backlog, aprovado no Gate 1.
- Os campos de texto da `_library` que também vão crus para o YAML (`image.pullPolicy`, caminhos e portas do `health`). Ficam como risco residual e entram no card novo.
- `aegis-agent`: já recusa todos esses no próprio chart (HU313).

---

## Situação atual (medida em 2026-12-17)

Render do `aegis-ingestor` na `main` (`fdd7141`), Helm 3.19.0. Contagens de charts sem o `aegis-agent`. O efeito na API foi medido depois, num k3s local (AC6).

| # | Campo (charts) | Valor | Render hoje | Efeito |
|---|---|---|---|---|
| B1 | `containerSecurityContext.readOnlyRootFilesystem` (18) | texto com quebra de linha | **O texto vira campos novos no securityContext do container** | Injeção. Medido no AC6: a API grava `seccompProfile: Unconfined` e `appArmorProfile: Unconfined`, que tiram o isolamento de kernel. Recusa `privileged: true`, porque a `_library` grava `allowPrivilegeEscalation: false`, e `procMount: Unmasked`. Grava `runAsUser: 0`, mas o kubelet não inicia o container, porque `runAsNonRoot` segue `true` |
| B2 | idem | em branco ou nulo | `readOnlyRootFilesystem:` vazio | O padrão da API é `false`: raiz gravável |
| B3 | idem | texto `"yes"` | `readOnlyRootFilesystem: yes` | O parser YAML 1.1 lê `yes` como `true`. Sem efeito, mas passa sem conferência |
| B4 | `networkPolicy.allowDNS` (21) | texto `"false"` | **A regra de DNS fica** | Porta 53 TCP e UDP liberada para qualquer destino |
| B5 | `networkPolicy.enabled` (21) | em branco ou nulo | **Sem NetworkPolicy** | O pod fica sem restrição de rede |
| B6 | idem | texto `"false"` | A política fica | Falha fechada: mais restrito do que o escrito |
| B7 | `serviceAccount.create` (22) | em branco ou nulo | Sem ServiceAccount própria | O pod usa a `default` do namespace |
| B8 | idem | texto `"false"` | Cria a própria | Mais isolado do que o escrito |
| B9 | `metrics.enabled` (15) | texto `"false"` | As anotações do Prometheus ficam | Sem efeito de segurança |

**Por que o nulo some:** o Helm apaga do merge uma chave com valor nulo, e o `if` do template lê o campo ausente como falso.

**Values do repo e do staging:** o deploy (`dodo_devops_templates`, `reusable-helm-deploy.yml`) usa só `values.yaml` e `values-<ambiente>.yaml` do repo, sem `--set` extra. Nesses arquivos, os cinco campos são booleanos em todos os charts. Nenhum deploy atual passa a falhar. A leitura direta no cluster de staging não foi feita (sem acesso no momento); um `helm upgrade` manual com `--set-string` não apareceria no repo.

**Leituras fora da `_library`:** 22 templates `networkpolicy.yaml` e 22 `serviceaccount.yaml` fazem `if .Values.networkPolicy.enabled` e `if .Values.serviceAccount.create` antes de chamar a `_library`. Com o nulo, o helper nem é chamado. Por isso a guarda não pode ficar só dentro dos helpers que leem o campo (D2).

---

## Decisões Técnicas

| # | Decisão | Justificativa |
|---|---------|---------------|
| D1 | **Guarda nova `aegis.booleanGuardsV1` na `_library`**, no padrão do `aegis-agent.booleanGuards` (HU313): o campo precisa existir e ser `true` ou `false` | Texto, número, lista e mapa são recusados. O `if` lê qualquer texto não vazio como verdadeiro |
| D2 | **A guarda roda no `aegis.labels`**, que todo recurso de todo chart chama (175 chamadas), e também no `aegis.networkPolicy` e no `aegis.containerSecurityContext` | Roda mesmo quando o `if` do template pula o recurso (B5, B7). O `aegis.labels` não depende de nenhum dos cinco campos |
| D3 | **Um campo só é exigido quando o mapa pai existe nos values.** `networkPolicy.allowDNS` só é exigido dentro do `aegis.networkPolicy` | Charts que não usam o helper não têm o mapa (`aegis-kong`). O `aegis-synthetics-browser` tem `networkPolicy` próprio, sem `allowDNS` |
| D4 | **Mensagem com caminho e tipo, nunca o valor.** Explica a correção, incluindo `--reset-then-reuse-values` para releases existentes | O valor pode ser o texto injetado. Mesmo critério da HU320 |
| D5 | **Nome com versão (`V1`)**, com o comentário "WHEN THE RULES CHANGE, CHANGE THE NAMES" | Regra da HU320 para nomes globais de template |
| D6 | **Checagem no `scripts/render-checks.sh`** (já roda na CI): todo caminho `.Values` lido em qualquer template da `_library`, fora de comentários, precisa estar na guarda ou numa lista de valores que não são booleanos, e `.Values` lido inteiro (index, dig, variável) é recusado, salvo na chamada da guarda. A lista de valores que não são booleanos não pode ter entrada que a `_library` não lê | O review mostrou que ler só condições deixava passar variável, ação em duas linhas, valor impresso cru e outro arquivo `.tpl`. Casos de teste para cada forma |
| D7 | **Sem mudança de versão de chart** (Q1) | Os charts internos são aplicados a partir do git. O `aegis-agent` já recusa os mesmos casos antes da `_library`, então o comportamento dele não muda; sem nova versão, o merge não publica chart |

---

## Threat Assessment (STRIDE)

| # | Ameaça | Cenário | Risco | Mitigação |
|---|--------|---------|-------|-----------|
| T1 | Elevation of Privilege | Um texto com quebra de linha em `readOnlyRootFilesystem` acrescenta campos ao securityContext do container; a API aceita tirar o seccomp e o AppArmor (B1). `privileged: true` a API recusa | **Alto**, mas exige escrita nos values, que hoje vêm do repo | D1, D4, SAC1 |
| T2 | Tampering (container gravável) | O valor em branco deixa a raiz do container gravável sem aviso (B2) | Médio | D1, SAC2 |
| T3 | Information Disclosure (saída por DNS) | `allowDNS: "false"` mantém a porta 53 aberta para qualquer destino, um caminho de exfiltração (B4) | Médio | D1, SAC2 |
| T4 | Information Disclosure e DoS (rede aberta) | `networkPolicy.enabled` em branco remove a NetworkPolicy (B5) | Médio | D1, D2, SAC2 |
| T5 | Elevation of Privilege (identidade compartilhada) | `serviceAccount.create` em branco faz o pod usar a ServiceAccount `default` do namespace, com o que ela tiver de permissão (B7) | Baixo: os charts não dão RBAC à `default` | D1, D2 |
| T6 | Repudiation | O Helm termina com sucesso, sem registro de que o campo foi ignorado ou injetado | Médio | Falha no render, com o caminho (D4) |
| T7 | Information Disclosure (mensagem) | A mensagem de erro repete um valor sensível no log da CI | Baixo | D4, SAC3 |

**Riscos residuais:**
- Os booleanos próprios dos charts e os campos de texto da `_library` (card novo UTRz0Szf).
- **Chart pai com uma `_library` antiga** (achado A1 do review, decisão no Gate 3). Nomes de template são globais, e a cópia que o Helm lê por último vale para todos os subcharts. Medido:
  - num chart pai com o `aegis-agent` 0.9.0 publicado ao lado do `aegis-ingestor` da branch, a `_library` do agent vale para os dois; o texto com quebra de linha volta a gerar `privileged: true` no ingestor, e `allowDNS: "false"` volta a manter o DNS;
  - com só o `aegis.labels` antigo, o texto em `readOnlyRootFilesystem`, `allowDNS` e `networkPolicy.enabled` continua recusado, mas o texto em `metrics.enabled` e o nulo em `networkPolicy.enabled` e `serviceAccount.create` passam (testado no `render-checks.sh`).
  - Hoje nenhum chart interno é instalado dentro de outro, então não há caminho de exploração.
- **Mapa pai nulo:** `--set networkPolicy=null` e `--set serviceAccount=null` fazem o render falhar com erro do Go (`nil pointer`) no `if` dos templates dos charts: falha fechada, sem a mensagem da guarda. `metrics=null` renderiza, sem efeito de segurança. `containerSecurityContext=null` renderiza só nos charts que não usam o helper (clickhouse, kafka, postgresql, timescaledb).
- **Limite da checagem da CI (D6):** ela lê todo `.Values.x.y` dos templates da `_library` e recusa `.Values` lido inteiro. Não segue um valor que chega por parâmetro de `include` (`dict "on" .Values.x`) e é lido como `.on` no helper chamado; o caminho aparece na chamada, então só passa se estiver numa das listas.
- A mensagem do `aegis.runAsNonRoot` (HU293) mostra o valor recebido. Já existia; vai para o card novo.
---

## Acceptance Criteria

### AC1 — O render dos values do repo não muda
- **DADO** os charts que usam a `_library`, com `values.yaml` e cada `values-*.yaml`
- **QUANDO** comparo o render da `main` (`fdd7141`) com o da branch
- **ENTÃO** só muda o horário do deploy.

### AC2 — Texto e outros tipos são recusados
- **DADO** cada um dos cinco campos como texto (`"false"`, `"true"`, texto com quebra de linha), número, lista ou mapa, por arquivo e por `--set-string`
- **ENTÃO** o render falha, citando o caminho e o tipo recebido, num chart de cada grupo (com NetworkPolicy da `_library`, sem métricas, com NetworkPolicy própria).

### AC3 — Nulo e ausente são recusados quando o mapa pai existe
- **DADO** o campo em branco, `--set x=null` ou ausente, com o mapa pai presente
- **ENTÃO** o render falha, mesmo quando o template pula o recurso (`networkpolicy.yaml`, `serviceaccount.yaml`);
- **E** um chart sem o mapa pai (`aegis-kong`) renderiza como antes.

### AC4 — `true` e `false` continuam aceitos
- **DADO** cada campo com `true` e com `false`
- **ENTÃO** o render é o mesmo da `main`.

### AC5 — Booleano novo sem guarda quebra a CI
- **DADO** um `define` da `_library` que passa a ler `.Values.x.enabled` numa condição
- **ENTÃO** o `render-checks.sh` falha, até o caminho entrar na guarda ou na lista de valores que não são booleanos.

### AC6 — k3s local
- **DADO** a `main` e a branch, num k3s local
- **QUANDO** aplico B1 e B2 com a `main`
- **ENTÃO** registro o que a API grava (`privileged`, `readOnlyRootFilesystem`);
- **E** com a branch, a instalação e o upgrade são recusados, e a revisão do release e os objetos ficam iguais.

**Resultado (2026-12-17, k3s v1.37.3 local, chart `aegis-ingestor`, sem hooks porque o job de migração esperaria uma imagem que o k3s não tem):**
- **`main` (`fdd7141`):**
  - B1: o texto injetado chega à API. Ela grava `seccompProfile: Unconfined`, `appArmorProfile: Unconfined` e `runAsUser: 0`, e recusa `privileged: true` e `procMount: Unmasked`.
  - B2: a API grava o securityContext sem `readOnlyRootFilesystem`, ou seja, raiz gravável.
  - B4: a política mantém a regra de DNS.
  - B5: a NetworkPolicy é apagada.
  - B7: o Deployment passa a usar a ServiceAccount `default`.
- **Branch, instalação nova:** B1, B2, B4, B5 e B7 recusados, com a mensagem da guarda e nenhum objeto criado.
- **Branch, upgrade a partir do padrão:** os cinco recusados; a revisão do release e o `resourceVersion` do Deployment, da NetworkPolicy e da ServiceAccount ficam iguais, e o estado depois das recusas é o do padrão.
- **Release da `main` corrigido com a branch:** o mesmo arquivo B1 é recusado; com os values do chart, o securityContext, a NetworkPolicy com DNS e a ServiceAccount própria voltam.

---

## Security Acceptance Criteria

- **SAC1 — Nenhum texto vai cru para o securityContext.** B1 não gera manifesto.
- **SAC2 — Falha fechada.** B2, B4, B5 e B7 falham no render, também no upgrade (AC6).
- **SAC3 — Mensagem sem valores.** Um texto marcador nos cinco campos não aparece no erro.

---

## Tasks

1. **RED:** casos em `scripts/render-checks.sh` (texto, nulo, ausente, `--set-string`, quebra de linha, checagem da lista) e numa suíte nova de unittest no `aegis-ingestor`, porque a `_library` não tem suíte própria e a CI roda todo chart com pasta `tests`. Commit `test(HU323)`. → AC2 a AC5, SAC1 a SAC3
2. **GREEN:** `aegis.booleanGuardsV1` e as chamadas no `aegis.labels`, `aegis.networkPolicy` e `aegis.containerSecurityContext`. Commit `fix(HU323)`. → AC2 a AC4
3. **Render sem mudança.** → AC1
4. Lint, suítes e mutações de controle.
5. Review adversarial (2 revisores).
6. k3s local. → AC6, SAC2
7. Gate 3, PR, CI e merge na `main`.

## Arquivos Envolvidos

| Arquivo | Mudança |
|---------|---------|
| `charts/_library/templates/_helpers.tpl` | guarda nova e as três chamadas |
| `charts/aegis-ingestor/tests/boolean_values_test.yaml` | novo, casos de unittest |
| `scripts/render-checks.sh` | casos com nulo e `--set-string`, chart pai com `aegis.labels` antigo, a checagem de booleano novo da `_library`, e as mensagens esperadas do `networkPolicy.enabled` do `aegis-synthetics-browser` (seção HU318), que agora vêm da guarda da `_library` |
| `docs/stories/HU323-story.md` | esta story |

Nenhum outro arquivo muda.

---

## Dev Notes

- Padrão a seguir: `aegis-agent.booleanGuards` (`charts/aegis-agent/templates/_helpers.tpl:35`), mas sem mostrar o valor.
- helm-unittest descarta nulos: casos de nulo e de `<<` ficam no `render-checks.sh`, com o Helm real (HU320).
- `--set` gera int64 e arquivos geram float64.
- Depois de editar a `_library`, rodar `helm dependency build --skip-refresh` em cada chart.
- Anti-pattern: chamar a guarda só dentro do `if` do recurso; o nulo pula o `if`.

## Perguntas para o Gate 2

> **Gate 2 aprovado em 2026-12-17 com as duas recomendações.**

- **Q1 — Versão:** recomendo não mudar versão de nenhum chart (D7), e o merge não publica nada. A alternativa é `aegis-agent` 0.9.1, só para o pacote publicado ter a `_library` nova, sem mudança de comportamento.
- **Q2 — `metrics.enabled`:** o texto não tem efeito de segurança (B9). Recomendo incluir mesmo assim, pela regra única e porque a checagem da CI pede.

---

## Story History

- **HU313:** criou o `aegis-agent.booleanGuards` e deixou os outros charts para esta HU (Q5).
- **HU320:** regra de mudar o nome do helper quando a regra mudar.
- **2026-12-17, Gate 1:** aprovado pelo dev como Security-Critical, com o escopo nos booleanos da `_library` e um card novo para os booleanos próprios dos charts.
- **2026-12-17, Gate 2:** aprovado pelo dev com as recomendações. Q1: sem versão nova de chart. Q2: `metrics.enabled` na guarda.
- **2026-12-17, review adversarial:** dois revisores, nenhum bloqueante.
  - **A1 (importante):** chart pai com o `aegis-agent` 0.9.0 ao lado de outro chart aegis desliga a guarda nos irmãos. Reproduzido. Decisão no Gate 3; descrito nos riscos residuais.
  - **B1 (importante):** a checagem da CI só lia condições, num arquivo. Corrigido (D6), com casos de teste para variável, duas linhas, valor impresso, outro arquivo e `.Values` inteiro.
  - **B2, B3:** os riscos do mapa pai nulo e do chart pai com nulo estavam descritos errado ou faltavam. Corrigidos, com teste.
  - **B4:** a seção HU318 passou a receber a mensagem da `_library`; agora explicado no script e na lista de arquivos.
  - **B6:** a mensagem de nulo não descrevia o `readOnlyRootFilesystem`, e a de mapa não trazia o comando de correção. Corrigidas.
  - Os demais, menores, foram corrigidos ou registrados.
- **2026-12-17, AC6:** passou. Corrigiu a story: a API recusa o `privileged: true` injetado, mas aceita tirar o seccomp e o AppArmor.
- **2026-12-17, mutações na versão final:** 17 de 17 pegas pelos testes, com o controle sem mutação verde. As chamadas da guarda no `aegis.containerSecurityContext` e no `aegis.networkPolicy` só são pegas pelo teste do chart pai com `aegis.labels` antigo, como esperado.
- **2026-12-17, Gate 3:** aprovado pelo dev. O achado A1 (chart pai com o `aegis-agent` 0.9.0) fica para o card UTRz0Szf: cada chart vai chamar a guarda no próprio template.
