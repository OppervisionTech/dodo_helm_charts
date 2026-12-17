# HU324 — Booleanos próprios dos charts recusam texto ou nulo, e cada chart chama a guarda

## Contexto

| Campo | Valor |
|-------|-------|
| Card | Trello, board Dodo Monitoring, lista Backlog (https://trello.com/c/UTRz0Szf) |
| Track | **Security-Critical** (Gate 1 aprovado em 2026-12-17). Mexe em JWT, TLS, rate limit e CORS do Kong, Ingress e persistência dos bancos |
| Repo | `dodo_helm_charts`: `charts/_library`, o template do workload de 23 charts e `scripts/render-checks.sh` |
| Branch | `fix/HU324-booleanos-dos-charts`, a partir de `main` (`ed47fcc`) |
| Outros repos | Nenhuma mudança |
| Origem | Fora do escopo da HU323 (card YGXRnxVS), mais o achado A1 do review da HU323 |

---

## User Story

**Como** time de engenharia da Oppervision
**Quero** que todo booleano do `values.yaml` de cada chart recuse texto, número, lista, mapa e nulo, numa guarda que o próprio chart chama
**Para** que `--set-string x=false`, um valor em branco ou uma `_library` antiga num chart pai não liguem, desliguem ou injetem nada por engano

### Deve
- Falhar no render quando um booleano do `values.yaml` de um chart não for `true` ou `false` (D1 a D4).
- Continuar falhando num chart pai em que uma `_library` antiga vale para todos (D3, achado A1 da HU323).
- Mostrar o tipo, e não o valor, no erro do `podSecurityContext.runAsNonRoot` (D7).
- Ter teste no CI que falhe quando um booleano novo entrar no `values.yaml` de qualquer chart sem guarda (D6).
- Manter sem mudança o render dos values do repo (AC1).

### Não faz parte desta HU
- Os campos de texto da `_library` que vão crus para o YAML (`image.pullPolicy`, caminhos e portas do `health`): card 9Ri0ohmy, criado no Gate 1.
- `aegis-agent`: já tem guarda própria para os booleanos que lê (HU313 e HU316).
- `aegis-falco`: não usa a `_library` nem tem booleano próprio; só repassa values ao chart oficial.

---

## Situação atual (medida em 2026-12-17)

Render na `main` (`ed47fcc`), Helm 3.19.0. Os 23 charts que usam a `_library`, sem o `aegis-agent`, têm 200 booleanos no `values.yaml`:
- 109 são os cinco da `_library` (HU323), que a guarda da `_library` já confere;
- 74 são próprios e os templates leem: 73 sem guarda, em 17 charts, e 1 com a guarda do próprio chart (`runner.allowPrivateTargets`, `aegis-synthetics-browser`);
- 17 são próprios e nenhum template lê: 14 no bloco `kic` do `aegis-kong` (o subchart saiu na v0.2.0 e o bloco ficou), `kafka.kraftMode` e `ingress.enabled` nos dois BFFs.

Dos 73 sem guarda: `aegis-kong` 22, `aegis-ai-core` 10, `aegis-ingestor` 5, `aegis-query-api` 5, `aegis-log-worker` 4, `aegis-dashboard`, `aegis-kafka`, `aegis-portal`, `aegis-postgresql` e `aegis-timescaledb` 3 cada, `aegis-alerts`, `aegis-clickhouse`, `aegis-health-monitor`, `aegis-holmes` e `aegis-redis` 2 cada, `aegis-otel-worker` e `aegis-portal-bff` 1 cada.

Quase todos entram num `if`. Dois vão crus para o YAML e três vão entre aspas (`| quote`).

| # | Campo (chart) | Valor | Render hoje | Efeito |
|---|---|---|---|---|
| C1 | `plugins.jwtAuth.enabled` (kong) | nulo ou em branco | **O KongPlugin `jwt-auth` some**, e o Ingress do ingestor continua citando o plugin | Não medido no KIC. Se o KIC ignora o plugin ausente, a rota do ingestor fica sem JWT |
| C2 | idem | texto `"false"` | O plugin fica | Falha fechada |
| C3 | `routes.*.tls.enabled` (kong, 6 rotas) | nulo | **O bloco `tls` da rota some** (6 para 5 no ingestor) | O host deixa de ter o certificado próprio na rota |
| C4 | `plugins.rateLimiting*.enabled` (kong, 5) | nulo | **O rate limit da rota some** (5 para 4) | A rota fica sem limite: DoS no ingestor ou na API |
| C5 | `plugins.corsApi.credentials` (kong) | texto com quebra de linha | **O texto vira campos novos na config do plugin CORS**, porque o valor é impresso cru | Medido no inventário: a injeção acrescenta `origins: ["*"]`. Com `credentials: true`, qualquer site lê a API com o cookie do usuário |
| C6 | `kafka.config.autoCreateTopicsEnable` (kafka) | texto com quebra de linha | **O texto vira linhas novas no `server.properties`**, impresso cru | Medido: a injeção acrescenta `delete.topic.enable: true` |
| C7 | `ingress.enabled` (query-api, dashboard, portal) | texto `"false"` | **O Ingress é criado** (0 para 1 no query-api) | Expõe para fora um serviço que deveria ficar interno |
| C8 | `persistence.enabled` (postgresql, timescaledb, clickhouse, kafka, redis) | nulo | **O `volumeClaimTemplates` some** | Nos quatro primeiros, o container continua montando `data`, e a API deve recusar o StatefulSet. No redis, a montagem também some, e uma instalação nova roda sem disco. A medir no AC8 |
| C9 | `pdb.enabled`, `hpa.enabled`, `metrics.podMonitor.enabled` e outros | nulo ou texto | O recurso some ou aparece ao contrário | Disponibilidade e observabilidade; sem efeito direto de segurança |
| C10 | `featureFlags.*` (ai-core) | texto | Vai entre aspas para o ConfigMap | Sem efeito hoje: o `dodo_ai_core` não lê essas variáveis (conferido no `origin/main`, `27174fc`) |

**Por que o nulo some:** o Helm apaga do merge uma chave com valor nulo, e o `if` do template lê o campo ausente como falso.

**Chart pai com `_library` antiga (achado A1 da HU323):** nomes de template são globais, e a cópia da `_library` que o Helm lê por último vale para todos os subcharts. O `aegis-agent` 0.9.0 publicado tem a `_library` sem guarda. Ao lado dele, o `aegis.labels` antigo vence, e a guarda da HU323 deixa de rodar nos irmãos.

**Values do repo e do staging:** o deploy (`dodo_devops_templates`, `reusable-helm-deploy.yml`) instala o chart a partir do git deste repo, com `values.yaml` e `values-<ambiente>.yaml`, sem `--set` extra. Conferido: nos `values-*.yaml` dos 23 charts, os 200 booleanos são `true` ou `false` ou não aparecem. Nenhum deploy atual passa a falhar.

**`podSecurityContext.runAsNonRoot`:** o `aegis.runAsNonRoot` da `_library` mostra o valor recebido no erro (`got %v`). O `aegis-agent` recusa antes, sem mostrar mais que 32 caracteres; os outros 23 charts mostram tudo.

---

## Decisões Técnicas

| # | Decisão | Justificativa |
|---|---------|---------------|
| D1 | **Guarda nova `aegis.booleanGuardsV2` na `_library`**, que recebe `(dict "values" .Values "paths" (list ...))` e confere cada caminho: todo nível intermediário precisa ser mapa, e a folha precisa existir e ser `true` ou `false` | Caminhos de qualquer profundidade (`routes.ingestor.tls.enabled`). Ao contrário da V1, não há caminho opcional: a lista de cada chart sai do próprio `values.yaml`, então todo caminho existe no padrão |
| D2 | **A lista de cada chart é todo booleano do seu `values.yaml`**, os da `_library` inclusive | Regra simples para a CI (D6) e para quem cria um booleano. Cobre também leituras por variável, `with` e `range`, que um grep de `.Values.x.y` não pega |
| D3 | **Cada chart chama a guarda no próprio template, na linha 1 do template do workload, fora de qualquer `if`** (`deployment.yaml` ou `statefulset.yaml`; no `aegis-kong`, que não tem workload, `kongplugins.yaml`) | O Helm executa todo arquivo de `templates/`, e o primeiro `fail` aborta o render inteiro. A chamada está no chart, não num helper que uma `_library` antiga possa trocar: a antiga não define `aegis.booleanGuardsV2`, então vale a definição da cópia nova |
| D4 | **Mensagem com caminho e tipo, nunca o valor**, com a mesma correção da V1 (`--reset-then-reuse-values` para releases existentes) | O valor pode ser o texto injetado (HU320, HU323) |
| D5 | **Nome com versão (`V2`)**; `aegis.booleanGuardsV1` fica como está no `aegis.labels` | A regra mudou (caminho de qualquer profundidade, sem caminho opcional), então o nome muda. A V1 continua protegendo quem não chama a V2 |
| D6 | **Checagem no `scripts/render-checks.sh`**, para cada chart que usa a `_library` (menos o `aegis-agent`): (a) a lista da chamada é igual ao conjunto de booleanos do `values.yaml`, nos dois sentidos; (b) cada caminho com `--set-string` e com `--set x=null` faz o render falhar com a mensagem da guarda, o que prova que a chamada roda e está fora de `if`; (c) chart pai com uma `_library` antiga que vence continua recusando | Booleano novo sem guarda, caminho velho na lista e chamada dentro de `if` quebram a CI. Casos de teste para cada forma |
| D7 | **Os booleanos do `values.yaml` são lidos pelo próprio Helm**, num chart auxiliar dentro do script, e não por `yq` ou Python | Mesmo parser do Helm (YAML 1.1: `yes` é booleano para o Helm e texto para o `yq` 4). Sem dependência nova na CI |
| D8 | **`aegis.runAsNonRoot` mostra só o tipo** | Mesmo critério de D4. O `aegis-agent` não muda, porque recusa antes na guarda própria |
| D9 | **`aegis-synthetics-browser` chama a V2 depois da guarda própria** | A guarda própria (HU318) fica, com as mensagens dela; a V2 cobre os outros booleanos. `runner.allowPrivateTargets` fica nas duas, pela regra de D2 |
| D10 | **Sem mudança de versão de chart** (Q2) | O deploy instala a partir do git, então o merge já vale no próximo deploy de cada serviço; os values do repo passam (Situação atual) |

**Alternativa considerada:** `values.schema.json` com `type: boolean` em cada chart. O Helm valida o schema por chart, então uma `_library` antiga não o desliga. Ficou de fora porque é um segundo mecanismo ao lado da guarda da `_library`, a mensagem não traz a correção, e `--skip-schema-validation` (Helm 3.16+) o desliga.

---

## Threat Assessment (STRIDE)

| # | Ameaça | Cenário | Risco | Mitigação |
|---|--------|---------|-------|-----------|
| T1 | Spoofing | `plugins.jwtAuth.enabled` nulo apaga o KongPlugin `jwt-auth` (C1); se o KIC ignora o plugin ausente, qualquer um envia telemetria ao ingestor | **Alto**, exige escrita nos values | D1, D3, SAC2 |
| T2 | Tampering (CORS) | Texto com quebra de linha em `plugins.corsApi.credentials` acrescenta `origins: ["*"]` ao plugin (C5): qualquer site lê a API com as credenciais do usuário | **Alto** | D1, SAC1 |
| T3 | Tampering (broker) | Texto com quebra de linha em `kafka.config.autoCreateTopicsEnable` acrescenta linhas ao `server.properties` (C6), por exemplo `delete.topic.enable: true` | Médio | D1, SAC1 |
| T4 | Information Disclosure (exposição) | `ingress.enabled: "false"` cria o Ingress do query-api, do dashboard ou do portal (C7) | Médio | D1, SAC2 |
| T5 | Information Disclosure (TLS) | `routes.*.tls.enabled` nulo tira o certificado próprio da rota (C3) | Médio | D1, SAC2 |
| T6 | Denial of Service | `plugins.rateLimiting*.enabled` nulo tira o rate limit (C4); `pdb.enabled` nulo tira o PDB (C9) | Médio | D1, SAC2 |
| T7 | Tampering (dados) | `persistence.enabled` nulo tira o disco do StatefulSet (C8): no redis, instalação nova sem persistência | Médio | D1, SAC2, AC8 |
| T8 | Elevation of Privilege (chart pai) | Uma `_library` antiga num chart pai desliga a guarda da `_library` nos irmãos (A1) | Médio: hoje nenhum chart interno é instalado dentro de outro | D3, AC6 |
| T9 | Repudiation | O Helm termina com sucesso, sem registro de que o campo foi ignorado ou injetado | Médio | Falha no render, com o caminho (D4) |
| T10 | Information Disclosure (mensagem) | O erro repete um valor sensível no log da CI, inclusive o do `runAsNonRoot` | Baixo | D4, D8, SAC3 |

**Riscos residuais:**
- **Booleano sem padrão no `values.yaml`:** um template que lê `.Values.x.enabled` sem a chave no `values.yaml` não entra na regra de D2. Hoje não há nenhum (os caminhos lidos sem padrão são texto: `imagePullSecrets`, `clusterIssuer`, `annotations`, `portalInternalUrl`). Fica descrito no script.
- **Chart pai com `_library` antiga:** a V2 continua valendo (D3), mas os helpers da `_library` antiga trocam os da nova, inclusive o `aegis.runAsNonRoot`, que volta a mostrar o valor. Hoje nenhum chart interno é instalado dentro de outro.
- **Mapa pai nulo:** `--set routes=null` e semelhantes falham, mas alguns falham antes, com erro do Go (`nil pointer`) num `if` do template, sem a mensagem da guarda: falha fechada, como na HU323.
- **Efeito do C1 no KIC e do C8 na API:** C1 não é medido (pediria baixar o KIC; Q3). C8 é medido no postgresql no AC8.
- Os campos de texto (card 9Ri0ohmy).

---

## Acceptance Criteria

### AC1 — O render dos values do repo não muda
- **DADO** os 23 charts, com `values.yaml` e cada `values-*.yaml`
- **QUANDO** comparo o render da `main` (`ed47fcc`) com o da branch
- **ENTÃO** só muda o horário do deploy.

### AC2 — Texto e outros tipos são recusados
- **DADO** cada um dos booleanos de cada chart como texto (`--set-string x=false`)
- **ENTÃO** o render falha, citando o caminho e o tipo;
- **E**, num chart de cada grupo (kong, kafka, query-api), número, lista, mapa e texto com quebra de linha também falham, por arquivo e por `--set`.

### AC3 — Nulo, ausente e mapa intermediário errado são recusados
- **DADO** cada booleano de cada chart com `--set x=null`
- **ENTÃO** o render falha, mesmo quando o template pula o recurso;
- **E** um nível intermediário que não é mapa (`--set routes.ingestor=texto`) falha citando o nível.

### AC4 — `true` e `false` continuam aceitos
- **DADO** cada booleano de cada chart trocado para o valor oposto ao padrão
- **ENTÃO** o render da branch é igual ao da `main` com a mesma troca.

### AC5 — Booleano novo sem guarda quebra a CI
- **DADO** um booleano novo no `values.yaml` sem entrada na lista, uma entrada na lista que não está no `values.yaml`, ou a chamada movida para dentro de um `if`
- **ENTÃO** o `render-checks.sh` falha.

### AC6 — Chart pai com `_library` antiga
- **DADO** um chart pai com um chart da branch e uma `_library` antiga que vence (sem guarda no `aegis.labels`)
- **ENTÃO** texto e nulo nos booleanos do chart continuam recusados.

### AC7 — `runAsNonRoot` sem o valor
- **DADO** `podSecurityContext.runAsNonRoot` como texto marcador ou mapa num chart que não é o `aegis-agent`
- **ENTÃO** o render falha com o tipo, sem o marcador;
- **E** `true`, `false`, nulo e ausente se comportam como antes.

### AC8 — k3s local
- **DADO** a `main` e a branch, num k3s local, com `aegis-query-api` e `aegis-postgresql`, sem hooks
- **QUANDO** aplico C7 (`--set-string ingress.enabled=false`) e C8 (`persistence.enabled` nulo) com a `main`
- **ENTÃO** registro o que a API grava ou recusa;
- **E** com a branch, a instalação e o upgrade são recusados, e a revisão do release e os objetos ficam iguais.

---

## Security Acceptance Criteria

- **SAC1 — Nenhum texto vai cru para o manifesto.** C5 e C6 não geram manifesto.
- **SAC2 — Falha fechada.** C1, C3, C4, C7 e C8 falham no render, também no upgrade (AC8).
- **SAC3 — Mensagem sem valores.** Um texto marcador em cada booleano de cada chart, e no `runAsNonRoot`, não aparece no erro.

---

## Tasks

1. **RED:** no `scripts/render-checks.sh`, o chart auxiliar que lista os booleanos do `values.yaml`, a checagem de D6 com casos para cada forma de AC5, o chart pai de AC6 e os casos de AC7; uma suíte nova de unittest no `aegis-kong` (C1, C3 a C5) e casos novos na do `aegis-ingestor`. Commit `test(HU324)`. → AC2, AC3, AC5 a AC7, SAC1, SAC3
2. **GREEN:** `aegis.booleanGuardsV2`, a mensagem do `aegis.runAsNonRoot` e a chamada nos 23 charts. Commit `fix(HU324)`. → AC2, AC3, AC6, AC7
3. **Render sem mudança e troca de valores.** → AC1, AC4
4. Lint, suítes e mutações de controle.
5. Review adversarial (2 revisores).
6. k3s local. → AC8, SAC2
7. Gate 3, PR, CI e merge na `main`.

## Arquivos Envolvidos

| Arquivo | Mudança |
|---------|---------|
| `charts/_library/templates/_helpers.tpl` | `aegis.booleanGuardsV2` e a mensagem do `aegis.runAsNonRoot` |
| `charts/aegis-*/templates/deployment.yaml` (17 charts), `statefulset.yaml` (5), `aegis-kong/templates/kongplugins.yaml` | a chamada na linha 1 (no `aegis-synthetics-browser`, depois da guarda própria) |
| `charts/aegis-kong/tests/boolean_values_test.yaml` | novo |
| `charts/aegis-ingestor/tests/boolean_values_test.yaml` | casos da V2 e do `runAsNonRoot` |
| `scripts/render-checks.sh` | chart auxiliar, checagem de D6, chart pai e casos de AC7 |
| `docs/stories/HU324-story.md` | esta story |

Nenhum outro arquivo muda. Os 17 com `deployment.yaml`: ai-core, alerts, cert-worker, cmdb-worker, dashboard, dashboard-bff, health-monitor, holmes, ingestor, log-worker, metric-worker, otel-worker, portal, portal-bff, query-api, security-orchestrator e synthetics-browser. Os 5 com `statefulset.yaml`: clickhouse, kafka, postgresql, redis e timescaledb.

---

## Dev Notes

- Padrões: `aegis.booleanV1` (`charts/_library/templates/_helpers.tpl`) para as mensagens, e `aegis-agent.booleanGuards` para a chamada na linha 1 do template do workload.
- helm-unittest descarta nulos e só gera números float64: casos de nulo ficam no `render-checks.sh`, com o Helm real (HU320).
- O Helm executa os templates em ordem reversa de nome e para no primeiro `fail`; o helm-unittest atribui o erro ao primeiro template que falha. Asserções de erro olham o template que falha primeiro (HU323).
- Depois de editar a `_library`, rodar `helm dependency build --skip-refresh` em cada chart. Não deixar `Chart.lock` novo sem versionar (kafka e postgresql não versionam o deles).
- No zsh, `${x:+--set $y}` não separa os argumentos: os scripts de medição rodam em bash.
- Anti-pattern: chamar a guarda dentro do `if` do recurso; o nulo pula o `if`.

## Perguntas para o Gate 2

- **Q1 — Os 17 booleanos que nenhum template lê** (14 do bloco `kic` no kong, `kafka.kraftMode` e `ingress.enabled` nos dois BFFs): recomendo guardar também, para a regra da CI ser "todo booleano do `values.yaml`", sem lista de exceções. A alternativa é uma lista de exceções no script; apagar o bloco `kic` morto ficaria para outro card.
- **Q2 — Versão:** recomendo não mudar versão de nenhum chart (D10), como na HU323.
- **Q3 — AC8:** recomendo medir só no query-api e no postgresql, sem baixar o KIC. O efeito do C1 no KIC fica como não medido; a guarda recusa o caso de qualquer forma.

---

## Story History

- **HU313:** criou o `aegis-agent.booleanGuards`.
- **HU318:** guarda própria do `aegis-synthetics-browser`.
- **HU320:** regra de mudar o nome do helper quando a regra mudar.
- **HU323:** `aegis.booleanGuardsV1` para os cinco booleanos da `_library`. O achado A1 do review (chart pai com o `aegis-agent` 0.9.0) veio para esta HU.
- **2026-12-17, Gate 1:** aprovado pelo dev como Security-Critical, com o escopo: os 73 booleanos próprios, cada chart chamando a guarda no próprio template, a mensagem do `runAsNonRoot` sem valor, a checagem da CI para booleano novo em qualquer chart, e o card novo para os campos de texto da `_library` (9Ri0ohmy).
