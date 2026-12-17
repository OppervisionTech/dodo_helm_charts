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

Render na `main` (`ed47fcc`), Helm 3.19.0. Os 23 charts que usam a `_library`, sem o `aegis-agent`, têm 200 booleanos fora de listas no `values.yaml`, mais 1 dentro de uma lista (`cronJobs.jobs[].enabled`, `aegis-portal-bff`, achado na implementação):
- 109 são os cinco da `_library` (HU323), que a guarda da `_library` já confere;
- 74 são próprios e os templates leem: 73 sem guarda, em 17 charts, e 1 com a guarda do próprio chart (`runner.allowPrivateTargets`, `aegis-synthetics-browser`);
- 17 são próprios e nenhum template lê: 14 no bloco `kic` do `aegis-kong` (o subchart saiu na v0.2.0 e o bloco ficou), `kafka.kraftMode` e `ingress.enabled` nos dois BFFs.

Dos 73 sem guarda: `aegis-kong` 22, `aegis-ai-core` 10, `aegis-ingestor` 5, `aegis-query-api` 5, `aegis-log-worker` 4, `aegis-dashboard`, `aegis-kafka`, `aegis-portal`, `aegis-postgresql` e `aegis-timescaledb` 3 cada, `aegis-alerts`, `aegis-clickhouse`, `aegis-health-monitor`, `aegis-holmes` e `aegis-redis` 2 cada, `aegis-otel-worker` e `aegis-portal-bff` 1 cada.

Quase todos entram num `if`. Dois vão crus para o YAML e quatro vão entre aspas (`| quote`, as `featureFlags` do ai-core).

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
| D1 | **Guarda nova `aegis.booleanGuardsV2` na `_library`**, que recebe `(dict "values" .Values "paths" (list ...))` e confere cada caminho: todo nível intermediário precisa ser mapa (ou lista de mapas, quando o caminho diz `key[]`, conferida item a item), e a folha precisa existir e ser `true` ou `false` | Caminhos de qualquer profundidade (`routes.ingestor.tls.enabled`, `cronJobs.jobs[].enabled`). Ao contrário da V1, não há caminho opcional: a lista de cada chart sai do próprio `values.yaml`, então todo caminho existe no padrão |
| D2 | **A lista de cada chart é todo booleano do seu `values.yaml`**, os da `_library` inclusive | Regra simples para a CI (D6) e para quem cria um booleano. Cobre também leituras por variável, `with` e `range`, que um grep de `.Values.x.y` não pega |
| D3 | **Cada chart chama a guarda no próprio template, na linha 1 do template do workload, fora de qualquer `if`** (`deployment.yaml` ou `statefulset.yaml`; no `aegis-kong`, que não tem workload, `kongplugins.yaml`: o `deployment.yaml` dele só tem um comentário) | O Helm executa todo arquivo de `templates/`, e o primeiro `fail` aborta o render inteiro. A chamada está no chart, não num helper que uma `_library` antiga possa trocar: a antiga não define `aegis.booleanGuardsV2`, então vale a definição da cópia nova |
| D4 | **Mensagem com caminho e tipo, nunca o valor**, com a mesma correção da V1 (`--reset-then-reuse-values` para releases existentes, ou `-f <arquivo>` quando o caminho tem lista), e o aviso de que, num chart pai, o nome ou alias do subchart vai na frente do caminho | O valor pode ser o texto injetado (HU320, HU323) |
| D5 | **Nome com versão (`V2`)**; `aegis.booleanGuardsV1` fica como está no `aegis.labels` | A regra mudou (caminho de qualquer profundidade, sem caminho opcional), então o nome muda. A V1 continua protegendo quem não chama a V2 |
| D6 | **Checagem no `scripts/render-checks.sh`**, para cada chart que usa a `_library` (menos o `aegis-agent`): (a) todo diretório de `charts/` é classificado, para nenhum chart ficar de fora; (b) a lista da chamada é igual ao conjunto de booleanos do `values.yaml`, nos dois sentidos; (c) a chamada é a primeira coisa do arquivo, e a linha dela começa com o `include`; (d) cada caminho com `--set-string` e com `--set x=null` faz o render falhar com a mensagem da guarda, com o chart dentro de um chart pai cuja `_library` antiga vence, porque ali a guarda V1 (mesmas palavras) não responde antes e só a chamada do chart pode recusar | Booleano novo sem guarda, caminho velho na lista e chamada dentro de `if`, sobre booleano ou sobre texto, quebram a CI. Casos de teste para cada forma |
| D7 | **Os booleanos do `values.yaml` são lidos pelo próprio Helm**, num chart auxiliar dentro do script, e não por `yq` ou Python | Mesmo parser do Helm (YAML 1.1: `yes` é booleano para o Helm e texto para o `yq` 4). Sem dependência nova na CI |
| D8 | **`aegis.runAsNonRoot` e `aegis.securityId` (`runAsUser`, `runAsGroup`, `fsGroup`) mostram só o tipo** | Mesmo critério de D4. O `aegis-agent` não muda, porque recusa antes na guarda própria. O `securityId` entrou pelo review (achado 3 do revisor A) |
| D9 | **`aegis-synthetics-browser` chama a V2 depois da guarda própria** | A guarda própria (HU318) fica, com as mensagens dela; a V2 cobre os outros booleanos. `runner.allowPrivateTargets` fica nas duas, pela regra de D2 |
| D10 | **Sem mudança de versão de chart** (Q2) | O deploy instala a partir do git, então o merge já vale no próximo deploy de cada serviço; os values do repo passam (Situação atual) |

**Alternativa considerada:** `values.schema.json` com `type: boolean` em cada chart. O Helm valida o schema por chart, então uma `_library` antiga não o desliga. Ficou de fora porque é um segundo mecanismo ao lado da guarda da `_library`, a mensagem não traz a correção, e `--skip-schema-validation` (Helm 3.16+) o desliga.

---

## Threat Assessment (STRIDE)

| # | Ameaça | Cenário | Risco | Mitigação |
|---|--------|---------|-------|-----------|
| T1 | Spoofing | `plugins.jwtAuth.enabled` nulo apaga o KongPlugin `jwt-auth` (C1); se o KIC ignora o plugin ausente, qualquer um envia telemetria ao ingestor | **Alto**, exige escrita nos values | D1, D3, SAC2 |
| T2 | Tampering (CORS) | Texto com quebra de linha em `plugins.corsApi.credentials` acrescenta `origins: ["*"]` ao plugin (C5): qualquer site lê a API com as credenciais do usuário | **Alto** | D1, SAC1, só pelo booleano: ver riscos residuais |
| T3 | Tampering (broker) | Texto com quebra de linha em `kafka.config.autoCreateTopicsEnable` acrescenta linhas ao `server.properties` (C6), por exemplo `delete.topic.enable: true` | Médio | D1, SAC1, só pelo booleano: ver riscos residuais |
| T4 | Information Disclosure (exposição) | `ingress.enabled: "false"` cria o Ingress do query-api, do dashboard ou do portal (C7) | Médio | D1, SAC2 |
| T5 | Information Disclosure (TLS) | `routes.*.tls.enabled` nulo tira o certificado próprio da rota (C3) | Médio | D1, SAC2 |
| T6 | Denial of Service | `plugins.rateLimiting*.enabled` nulo tira o rate limit (C4); `pdb.enabled` nulo tira o PDB (C9) | Médio | D1, SAC2 |
| T7 | Tampering (dados) | `persistence.enabled` nulo tira o disco do StatefulSet (C8): no redis, instalação nova sem persistência | Médio | D1, SAC2, AC8 |
| T8 | Elevation of Privilege (chart pai) | Uma `_library` antiga num chart pai desliga a guarda da `_library` nos irmãos (A1) | Médio: hoje nenhum chart interno é instalado dentro de outro | D3, AC6 |
| T9 | Repudiation | O Helm termina com sucesso, sem registro de que o campo foi ignorado ou injetado | Médio | Falha no render, com o caminho (D4) |
| T10 | Information Disclosure (mensagem) | O erro repete um valor sensível no log da CI, inclusive o do `runAsNonRoot` | Baixo | D4, D8, SAC3 |

**Riscos residuais:**
- **Campos de texto e número dos próprios charts que vão crus para o YAML** (achado 1 do revisor A). A mesma injeção de C5 e C6 continua possível por campos vizinhos: no kong, `maxAge`, `minuteLimit`, `secondLimit`, `policy`, `keyClaimName` e `maximumExpiration`; no kafka, todo `kafka.config.*`. Reproduzido: `plugins.corsApi.maxAge: "3600\n  origins: [\"*\"]"` acrescenta `origins` ao CORS. Esta HU fecha só o caminho pelos booleanos. Proposta de card novo no Gate 3; o card 9Ri0ohmy cobre só os campos da `_library`.
- **Booleano que só existe num `values-<ambiente>.yaml`:** a regra de D2 olha o `values.yaml`. Hoje só o `values-prod.yaml` do ai-core tem quatro, em `aiCore.featureFlags.*`, um caminho que nenhum template lê (o template lê `featureFlags.*`): o `remediationEnabled: true` de produção é ignorado sem aviso, e já era antes desta HU (achados B4 e A6). Proposta de card no Gate 3.
- **`helm rollback`** reaplica o manifesto guardado de uma revisão antiga, sem renderizar de novo: não passa pela guarda.
- **Booleano sem padrão no `values.yaml`:** um template que lê `.Values.x.enabled` sem a chave no `values.yaml` não entra na regra de D2. Hoje não há nenhum (os caminhos lidos sem padrão são texto: `imagePullSecrets`, `clusterIssuer`, `annotations`, `portalInternalUrl`). Fica descrito no script.
- **Chart pai com `_library` antiga:** a V2 continua valendo (D3), mas os helpers da `_library` antiga trocam os da nova, inclusive o `aegis.runAsNonRoot`, que volta a mostrar o valor. Hoje nenhum chart interno é instalado dentro de outro.
- **Nível intermediário nulo ou que não é mapa:** a mensagem da guarda só aparece quando o template com a chamada roda antes dos que leem o caminho (caso do kong). Nos outros charts, um template que roda antes pode parar com erro do Go: `--set-string ingress=x` no query-api para no `ingress.yaml` com `can't evaluate field enabled in type interface {}`. É falha fechada e não mostra o valor, como na HU323.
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
- **E** um nível intermediário que não é mapa ou é nulo (`--set routes.ingestor=texto`, no kong, onde a chamada roda antes dos templates que leem o caminho) falha citando o nível.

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

- **SAC1 — Nenhum booleano vai cru para o manifesto como texto.** C5 e C6 não geram manifesto. Campos de texto vizinhos seguem abertos (riscos residuais).
- **SAC2 — Falha fechada.** C1, C3, C4, C7 e C8 falham no render, também no upgrade (AC8).
- **SAC3 — Mensagem sem valores.** Um texto marcador em cada booleano de cada chart, no `runAsNonRoot` e no `runAsUser`, não aparece no erro.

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
| `charts/_library/templates/_helpers.tpl` | `aegis.booleanGuardsV2`, `aegis.booleanAtV2` e as mensagens do `aegis.runAsNonRoot` e do `aegis.securityId` |
| `charts/aegis-*/templates/deployment.yaml` (17 charts), `statefulset.yaml` (5), `aegis-kong/templates/kongplugins.yaml` | a chamada na linha 1 (no `aegis-synthetics-browser`, depois da guarda própria) |
| `charts/aegis-kong/tests/boolean_values_test.yaml` | novo. Sem o `ingress-api.yaml`: o Ingress dele repete a anotação `konghq.com/protocol` (do template e dos values), e o parser do helm-unittest recusa. Achado anterior a esta HU |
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

## Resultados (2026-12-17)

- **RED** (`b6bda91`): `render-checks.sh` com 47 falhas, todas pela guarda que falta; unittest do kong com 7 de 9 falhando e do ingestor com 5 falhando.
- **GREEN:** `render-checks.sh` com rc 0, "201 booleans checked", 985 checagens ok. Suítes: aegis-agent 342, aegis-ingestor 24, aegis-kong 9, aegis-synthetics-browser 19, todas passando. `shellcheck` e `yamllint` limpos; `helm lint --strict` passa em todos menos o `aegis-falco` (falha anterior a esta HU).
- **AC1:** 70 renders (os 23 charts com o `values.yaml` e com cada `values-*.yaml`) iguais aos da `main`, fora o horário do deploy; 0 diferentes.
- **AC4:** os 200 booleanos fora de lista, cada um trocado para o oposto do padrão, renderizam igual à `main` com a mesma troca; 0 erros. O booleano dentro da lista (`cronJobs.jobs[].enabled`) é coberto pelos casos do portal-bff.
- **AC2, AC3, AC5 a AC7, SAC1, SAC3:** casos do `render-checks.sh` e das duas suítes. Cada um dos 201 caminhos é recusado como texto marcador e como nulo, através de um chart pai com a `_library` antiga (o V1 do `aegis.labels` não mascara o V2). O marcador nunca aparece no erro.
- **AC8 (k3s local, `rancher/k3s:v1.37.3-k3s1`, `--no-hooks`):**
  - `main`, C7: o release fica `deployed` e o Ingress é criado, ao contrário do que o `false` pedia.
  - `main`, C8 na instalação: o release fica `failed`, com objetos criados e sem o StatefulSet (a API recusa o `volumeMount` `data` sem volume).
  - `main`, C8 no upgrade: a API recusa (`volumeMounts[0].name: Not found: "data"` e `volumeClaimTemplates` imutável), e a revisão 2 fica `failed`.
  - Branch: a instalação é recusada no render, com 0 objetos no namespace; o upgrade é recusado no render, as revisões ficam em 1, o `resourceVersion` do Deployment e do StatefulSet não muda, e nenhum Ingress é criado.
- **Mutações:** 19 mutações e um controle, cada uma numa cópia do repo, com o `render-checks.sh` e as suítes.
  - 18 de 19 mortas na primeira rodada com o código final; o controle ficou vivo.
  - A m17 (o `if` de texto aberto na mesma linha da chamada, no redis) sobreviveu: a checagem de D6 só olhava as linhas antes da chamada. Fixture nova (`fad4f80`, RED) e correção (`94d2d96`): a linha da chamada tem que começar com o `include`. Na nova rodada, a m17 morre e o controle continua vivo: 19 de 19.

### Review adversarial

- **Revisor B (5 achados, todos tratados):**
  - O V1 do `aegis.labels` vence o V2 nos caminhos da `_library` quando a cópia antiga da `_library` vence: os casos de recusa passaram a rodar num chart pai com a `_library` antiga.
  - Booleanos que só existem no `values-<env>.yaml` (o `aiCore.featureFlags` do `values-prod.yaml` do ai-core, que nenhum template lê) ficam fora da regra; registrado nos riscos residuais e proposto como card.
  - Os demais: fixtures do chart auxiliar, recursão por tipo em vez de regex, nível nulo no kong.
- **Revisor A (8 achados, nenhum bloqueante):**
  - Corrigidos: chamada colocada depois de um `if` de texto (a checagem agora exige que nada venha antes da chamada no arquivo); o `aegis.securityId` mostrava o valor (agora mostra o tipo); classificação dos charts (todo chart com a `_library` tem que estar na checagem); dica do prefixo do subchart na mensagem de correção.
  - Texto da story: SAC1 restrito aos booleanos.
  - Riscos residuais e cards propostos: campos de texto e número próprios do kong e do kafka que vão crus para o manifesto; o `aiCore.featureFlags` morto; `helm rollback` para uma revisão anterior à guarda.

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
- **2026-12-17, Gate 2:** aprovado pelo dev com Q1 (guardar também os 17 booleanos sem leitura), Q2 (sem mudar versão) e Q3 (AC8 só no query-api e no postgresql).
- **Desvios na implementação:**
  - O portal-bff tem um booleano dentro de lista (`cronJobs.jobs[].enabled`): o V2 e o chart auxiliar passaram a aceitar o segmento `chave[]`, e a correção sugerida para esse caso é por arquivo de values.
  - O YAML 1.1 do Helm transforma a chave `on:` em `true`; as fixtures do chart auxiliar usam outra chave e um caso documenta a conversão.
  - O nulo no `aegis-synthetics-browser` é recusado pela guarda própria dele (HU318), que roda antes; o teste aceita as duas mensagens.
  - A suíte do kong não inclui o `ingress-api.yaml` (anotação repetida, achado anterior).
  - A lista de cada chart cobre todos os booleanos do `values.yaml` (regra da Q1): 201 caminhos, que incluem os 73 próprios sem guarda, os da `_library` (já guardados pelo V1) e os sem leitura. O 201º é o da lista do portal-bff.
