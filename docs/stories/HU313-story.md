# HU313 — Chart do aegis-agent: booleanos só como `true` ou `false`

## Contexto

| Campo | Valor |
|-------|-------|
| Card | Trello, board Dodo Monitoring: "Chart do aegis-agent: agent.privileged e collectors.logs.enabled aceitam texto e "false" liga o modo" (https://trello.com/c/PV9td1eJ) |
| Track | **Security-Critical** (Gate 1 aprovado em 2026-12-15). Decide se o agent roda como root no nó, com quais mounts do host, com quais permissões no cluster e se aceita executar scripts |
| Repo | `dodo_helm_charts`: chart `charts/aegis-agent` (publicado em `oci://ghcr.io/oppervisiontech/charts/aegis-agent`). O `charts/_library` é lido, não muda |
| Branch | `fix/HU313-chart-booleans`, a partir de `origin/main` (`86c888e`, chart 0.5.0, appVersion 0.3.4) |
| Outros repos | Nenhuma mudança. Lidos como referência: `dodo_agent` `main` (`c5a906b`) e `develop` (`e7106b2`), só o `get.sh`; `dodo_gitops` `main` (`9e47b90`) |
| Origem | Achados B-5 (rodada 1) e A-8 (rodada 2) do review da HU293 (card RayJSpEr), deixados para cá pelo Q4 daquela story |
| HU em paralelo | HU314 (card OYIcoyKp, TLS padrão) mexe no mesmo chart. Os PRs saem em sequência (seção "Sequência com a HU314") |

---

## User Story

**Como** time de plataforma da Oppervision, que distribui o chart do agent para clientes
**Quero** que todo booleano do chart do aegis-agent só aceite `true` ou `false` de verdade, e que qualquer outro valor falhe no render com uma mensagem que diga o que fazer
**Para** que `--set-string agent.privileged=false`, ou `"false"` entre aspas num arquivo de values, não ligue o modo privilegiado (root no nó), o grupo 0 com os mounts de logs, os scripts de workflow ou o RBAC do cluster

### Deve
- Falhar no render quando um booleano do chart do agent vier como texto, número, nulo ou ausente (D1 a D4).
- Cobrir os 20 booleanos que os templates do agent e os helpers da `_library` leem, e não só os dois do card (D5).
- Unificar a guarda do `mountDockerContainers` (#76) no mesmo helper, sem mudar o comportamento dela (D6).
- Testes no helm-unittest e no `scripts/render-checks.sh`, que roda o `--set-string`, o `--set ...=null` e o int64 com o Helm de verdade (D8).
- Nota de upgrade no README para releases que já têm booleano em texto (D9).

### Não faz parte desta HU
- **Mudar a `_library`.** Os helpers dela leem `networkPolicy.enabled`, `networkPolicy.allowDNS`, `serviceAccount.create`, `metrics.enabled` e `readOnlyRootFilesystem` sem validar, e 23 charts usam esses helpers. Aqui o agent valida esses values antes de chamar a library. Os outros charts ficam para outro card, se o dev quiser (Q5).
- **`values.schema.json`.** Medido e rejeitado nesta HU (D7, Q2).
- **Valores que não são booleanos** usados em `if` ou `with` (`tls.secretName`, `apiKey.secretName`, `enrollmentCA.secretName`, `workflows.httpAllow`, `networkPolicy.ingress`, listas e mapas). Texto vazio como "desligado" é o comportamento pretendido nesses casos.
- **Montar `/var/log` só quando um coletor precisa** (card OYJl7sUU). Vem depois e usa o helper desta HU.
- **TLS padrão** (HU314).
- Qualquer mudança no `dodo_agent`, no `get.sh` ou no `dodo_gitops`.

---

## Situação atual (medida em 2026-12-15, `86c888e`, Helm 3.19.0 local)

### Por que texto vira verdadeiro
1. Em Go template, `if` testa se o valor é "vazio". Texto não vazio é verdadeiro, então `"false"` liga o ramo. `--set-string`, aspas num arquivo de values e ferramentas que passam parâmetros como texto (Argo CD com `forceString`, Terraform `helm_release` com `type = "string"`) entregam texto.
2. O mesmo valor sai **cru** no `configmap.yaml` (`enabled: {{ ... }}`), e o YAML lê `false`. Por isso o coletor fica desligado no agent enquanto o template monta os acessos dele. Os dois lados discordam.
3. O `helm lint` passa hoje com `--set-string agent.privileged=false` ("1 chart(s) linted, 0 chart(s) failed").

### Inventário dos booleanos do agent

Todos os `if`, `with`, `and`, `or` e `not` dos templates do agent e dos helpers da `_library` que ele chama. A coluna "medido" é o `helm template` com `--set-string <value>=false`, comparado com o padrão e com `--set <value>=false` (booleano). Script de medição fora do repo.

| # | Value | Onde é lido | Efeito medido de `"false"` em texto | Segurança |
|---|-------|-------------|-------------------------------------|-----------|
| B1 | `agent.privileged` | `daemonset.yaml:40`, `:83`, `:229` | pod com `runAsUser: 0`, container com `privileged: true` e `readOnlyRootFilesystem: false`, sem o init | **Sim: root no nó** |
| B2 | `agent.collectors.logs.enabled` | `daemonset.yaml:48`, `:103`, `:193`; `configmap.yaml:85` (cru), `:87` | `supplementalGroups: [0]` e mount de `/var/log/pods`; o configmap diz `enabled: false`, com `parameters` | **Sim: grupo 0 e mounts** |
| B3 | `agent.collectors.logs.mountDockerContainers` | `daemonset.yaml:2-4` (guarda do #76), `:104`, `:194` | já falha: "agent.collectors.logs.mountDockerContainers must be a boolean" | **Sim: mount** |
| B4 | `workflows.allowScripts` | `daemonset.yaml:164`; `rbac.yaml:44` | env `DODO_ALLOW_SCRIPTS`, `Role` e `RoleBinding` de Jobs e o `Namespace` | **Sim: scripts e RBAC** |
| B5 | `workflows.createNamespaces` | `rbac.yaml:52` | com `allowScripts: true`, cria o `Namespace` que o operador queria gerir | Sim (baixo) |
| B6 | `workflows.allowHttp` | `daemonset.yaml:170` (`and` com `httpAllow`) | com `httpAllow` preenchido, env `DODO_ALLOW_HTTP` e a lista | **Sim: rede** |
| B7 | `agent.collectors.kubernetes` | `daemonset.yaml:36`; `rbac.yaml:1`; `configmap.yaml:82` (cru) | `ClusterRole` e `ClusterRoleBinding` e `automountServiceAccountToken: true`; o configmap diz `enabled: false` | **Sim: RBAC e token** |
| B8 | `serviceAccount.create` | `serviceaccount.yaml:1`; `rbac.yaml:1`, `:45`; `daemonset.yaml:36`; `_library/_helpers.tpl:225` | cria a ServiceAccount e o RBAC (com booleano: nenhum) | **Sim: RBAC** |
| B9 | `networkPolicy.enabled` | `networkpolicy.yaml:1`; `_library/_helpers.tpl:354` | a NetworkPolicy continua (falha para o lado seguro). Com `--set networkPolicy.enabled=null`, **some** | **Sim: rede** |
| B10 | `networkPolicy.allowDNS` | `_library/_helpers.tpl:373` | a saída para a porta 53 continua liberada | **Sim: rede** |
| B11 | `identity.mountHostMachineId` | `daemonset.yaml:123`, `:205` | monta `/etc/machine-id` (hostPath `File`); em nó sem o arquivo, o pod não sobe | **Sim: identity** |
| B12 | `tolerateMasters` | `daemonset.yaml:61` | tolerations de `master` e `control-plane`: o agent roda nos nós do control plane, com `/proc`, `/sys` e `/var/log` deles | **Sim: alcance no nó** |
| B13 | `containerSecurityContext.readOnlyRootFilesystem` | `_library/_helpers.tpl:330` (cru) | sai como texto; `no` e `banana` passam no `helm template`. Com `null`, sai vazio e o Kubernetes usa o padrão, raiz **gravável** | **Sim: hardening** |
| B14 | `agent.disableHealthChecks` | `daemonset.yaml:79` (`not`) | as probes somem | Não (disponibilidade) |
| B15 | `metrics.enabled` | `_library/_helpers.tpl:412` | anotações do Prometheus continuam | Não |
| B16-B20 | `agent.collectors.cpu`, `memory`, `disk`, `network`, `processes` | `configmap.yaml:67-79` (cru) | `"false"` sai `enabled: false` por acaso; `no` ou `off` chegam crus ao agent | Não |
| — | `podSecurityContext.runAsNonRoot` | `_library/_helpers.tpl:269-287` | já validado pela library (booleano, nulo ou ausente = `true`), desde o #47 e a HU293 | fora da lista (D3) |

4. **Outros formatos medidos em `agent.privileged`:** `--set agent.privileged=` (texto vazio), `=0` (int64) e `=null` renderizam o modo não privilegiado; `--set-string agent.privileged=true` renderiza o privilegiado. Só o texto não vazio engana, mas nenhum desses é booleano.
5. **Mapa pai que não é mapa:** `--set networkPolicy=false` e `--set workflows=null` falham hoje com erro de template do Go ("can't evaluate field enabled", "nil pointer evaluating interface {}.allowScripts"). Falha fechado, mas sem dizer o que fazer.
6. **Os 20 booleanos existem no `values.yaml` do 0.4.0 (`d7aaab0`)**, menos o `mountDockerContainers`, que entrou no 0.5.0 (#76). No 0.3.8 (`52b914c`) também existem, menos o `runAsNonRoot` e o `mountDockerContainers`. O `--reuse-values` renderiza com os values do release anterior (HU293 D8), então só esses dois podem faltar num upgrade.

### O precedente do #76 (`86c888e`)
7. `daemonset.yaml:1-4`: guarda no topo, fora de qualquer `if`, com `hasKey` (ausente = desligado) e `kindIs "bool"`. O teste `log_runtime_test.yaml:64-71` usa `failedTemplate.errorMessage` (texto exato).
8. A guarda no topo do `daemonset.yaml` vale para o chart inteiro: com `-s templates/rbac.yaml`, o render falha do mesmo jeito (medido), porque o Helm renderiza todos os templates antes de filtrar.

### `fail` no template x `values.schema.json` (medido numa cópia do chart fora do repo)
9. Schema com `type: boolean` em `agent.privileged`, `agent.collectors.logs.enabled` e `networkPolicy.enabled`, com `required`:
   - `--set-string agent.privileged=false`: **falha** antes do render, com "values don't meet the specifications of the schema(s)" e "at '/agent/privileged': got string, want boolean";
   - `"false"` entre aspas num `-f`: falha igual;
   - dois valores errados: lista os dois de uma vez;
   - `--set agent.privileged=null`: falha com "missing property 'privileged'" (só com `required`);
   - `helm lint` com o texto: falha;
   - **`--skip-schema-validation`** (existe no Helm 3.19): o render passa e sai `privileged: true`.
10. A guarda com `fail` do #76 pega o `--set-string` também (item 7) e não tem flag que a desligue.
11. Nenhum chart do repo tem `values.schema.json`. O CI renderiza todos os charts com `values/values-{dev,qa,prod}.yaml`, que têm chaves de topo de outros charts (`global`, `aegis-ingestor`, ...): um schema fechado (`additionalProperties: false`) quebraria o job `template`.

### Quem instala com booleanos
12. `get.sh --mode k8s` (`dodo_agent`, `main` `get.sh:863-896`, `develop` `:983-1013`): só `--set` de texto e endereço; nenhum booleano. Não muda.
13. Staging (`dodo_gitops` `clusters/staging/apps/aegis-agent/`): manifests próprios, não o chart. Não muda.
14. Clientes com values próprios (GitOps, `--set-string`) são os únicos afetados.

### Testes e CI
15. Suítes do agent: 103 casos em `tests/` (`security_context_test.yaml` é um "render guard" escrito à mão, sem `__snapshot__`). Nenhum caso atual passa booleano em texto, nulo ou número nos 20 values, fora o do #76. Nenhum quebra com esta HU, menos o `errorMessage` exato do #76 (D6).
16. CI (`helm-ci.yml`): Helm 3.17.0, helm-unittest 0.6.2 e `scripts/render-checks.sh` no job `unittest`. Na medição o plugin helm-unittest não estava instalado nesta máquina; depois do Gate 2 (Q4) o dev instalou a mesma versão do CI, 0.6.2.

---

## Decisões Técnicas

| # | Decisão | Justificativa | Referência |
|---|---------|---------------|------------|
| D1 | **Um helper central, `aegis-agent.booleanGuards`, em `templates/_helpers.tpl`, chamado na primeira linha do `daemonset.yaml`.** Recebe a lista fechada dos 20 caminhos do inventário e falha no primeiro que não for booleano. Os `if` dos templates ficam como estão | Depois da guarda, todo valor lido é booleano, e o `if` volta a significar o que parece. Um ponto só cobre também os values que a `_library` lê, sem mudar a library. Mesmo lugar e mesmo padrão do #76 (item 7), que já vale para o chart inteiro (item 8).<br>**Rejeitadas:**<br>(a) um helper `bool` em cada `if`: muda uns 20 trechos em 5 templates e não alcança as leituras dentro da `_library`;<br>(b) mudar a `_library`: mexe no render de 23 charts (fora do escopo, Q5);<br>(c) percorrer o `values.yaml` padrão com `.Files.Get` e recursão: complexo, e com `--reuse-values` os padrões são os do chart antigo | `templates/_helpers.tpl`, `daemonset.yaml:1-4` |
| D2 | **Só `kindIs "bool"` passa.** Texto (inclusive `"true"`, `"false"` e `""`), número (int64 do `--set`, float64 de arquivo), lista e mapa falham | O card pede "só aceitem booleano". Aceitar `"true"`/`"false"` em texto e converter exigiria repetir a conversão em cada leitura, inclusive nas saídas cruas do configmap e da library, e manteria a ambiguidade. Quem usava `--set-string x=true` (funcionava por acaso) passa a falhar: é o custo, coberto pela nota de upgrade (D9, T10, Q3) | — |
| D3 | **Nulo ou ausente falha, com duas exceções:**<br>- `mountDockerContainers` ausente vale `false`, como no #76 (o `--reuse-values` a partir do 0.4.x não traz a chave, item 6);<br>- `podSecurityContext.runAsNonRoot` fica fora da lista: a library já valida e trata nulo como `true` (HU293 D2), e a fixture do 0.3.8 depende disso.<br>Mapa pai que não é mapa (`networkPolicy: false`, `workflows: null`) também falha com mensagem do chart | Nulo hoje desliga em silêncio: `networkPolicy.enabled=null` tira a NetworkPolicy, e `readOnlyRootFilesystem=null` deixa a raiz gravável (inventário B9, B13). Os outros 18 booleanos existem desde o 0.3.8 (item 6), então nenhum upgrade suportado fica sem eles.<br>Com o `--reuse-values` a partir do 0.3.8, os booleanos são booleanos, a guarda passa, e a mensagem da HU293 (`--reset-then-reuse-values`) continua sendo a que aparece (AC7) | `tests/values/chart-0.3.8-defaults.yaml` |
| D4 | **Mensagem** (inglês, chart público), no formato do `aegis.runAsNonRoot`: o caminho, o valor recebido e o tipo, e o que fazer. Por exemplo: `agent.privileged must be a boolean (true or false), got "false" (string). Text counts as true in the chart templates, so "false" would turn it on. Use --set (not --set-string) or an unquoted true/false in the values file; for an existing release, pass the boolean again on helm upgrade.` Para nulo ou ausente: `... is missing or null: set it to true or false.` com a dica do `--reset-then-reuse-values` | O card pede "mensagem que diga o que fazer". O valor recebido é um booleano mal tipado, sem dado sensível. A mensagem do `mountDockerContainers` passa a ter o mesmo formato e começa igual ("... must be a boolean") | — |
| D5 | **Escopo: os 20 booleanos do inventário, de segurança ou não** | O custo por value é uma linha na lista. Uma regra só ("booleano do agent é booleano") é mais fácil de revisar e de testar, e o teste de sincronia do D8 fica simples. Os de segurança (B1 a B13) têm teste próprio no helm-unittest (AC3) | inventário |
| D6 | **A guarda do #76 entra no helper.** As linhas 1-4 do `daemonset.yaml` viram o `include`; a variável `$logs` continua (usada em `:104` e `:194`). O último caso de `log_runtime_test.yaml` troca `errorMessage` (exato) por `errorPattern` com o mesmo começo, `^agent\.collectors\.logs\.mountDockerContainers must be a boolean` | Um lugar só para todos os booleanos, sem mudar o que o #76 garante: ausente = desligado, texto falha, os três outros casos da suíte do #76 continuam iguais. Rejeitado: deixar as duas guardas, com mensagens de formatos diferentes | `daemonset.yaml:1-4`, `log_runtime_test.yaml:64-71` |
| D7 | **Sem `values.schema.json` nesta HU** | Os dois pegam o `--set-string` (itens 9 e 10). O schema:<br>- **é desligado por `--skip-schema-validation`**, e aí `privileged: true` volta (medido);<br>- roda antes do template, então a mensagem que o usuário vê é a genérica do schema, nunca a do D4;<br>- seria o primeiro schema do repo; precisa ficar aberto por causa dos values do CI (item 11), e a mensagem muda entre versões do Helm.<br>A vantagem dele (listar todos os erros de uma vez, falhar no `helm lint`) não compensa ter duas fontes da verdade. Gate 2 (Q2): só o helper, sem schema | itens 9-11 |
| D8 | **Testes:**<br>- `tests/boolean_values_test.yaml` (nova, helm-unittest): para B1 a B13, `"false"` e `"true"` em texto falham (`errorPattern` com o caminho); para B1, B2, B4, B7 e B12, um número também falha; `true` e `false` booleanos renderizam como hoje (asserts dos efeitos do inventário); mapa pai que não é mapa falha;<br>- `scripts/render-checks.sh`: `--set-string <value>=false` para **todo booleano do `values.yaml`**, com a lista tirada do próprio arquivo (awk pelo recuo, 2 espaços), e `--set <value>=null` para os 19 obrigatórios, `--set agent.privileged=0` (int64) e `-f` com aspas. Um booleano novo no `values.yaml` sem guarda derruba o script | O helm-unittest entrega texto quando o YAML do `set` tem aspas (o #76 usa isso), mas apaga chaves nulas e não tem int64 (HU293 A-2, A-3). O script cobre os dois com o Helm de verdade, como o CI usa. A lista derivada do `values.yaml` impede que um booleano novo fique fora da guarda (T11) | `tests/`, `scripts/render-checks.sh` |
| D9 | **Nota de upgrade no README**, seção nova "Upgrade do `aegis-agent` para 0.6.0: booleanos só como true ou false": o erro, como achar valores em texto (`helm get values <release> -n <ns>`, procurando `"true"`/`"false"` entre aspas), como corrigir (`--set` em vez de `--set-string`, sem aspas no arquivo, Argo CD sem `forceString`, Terraform sem `type = "string"`) e que nada é aplicado quando o render falha | O upgrade de quem tem texto passa a falhar (T10). A falha vem antes de qualquer mudança no cluster, como no V7 da HU293 | `README.md` |
| D10 | **Chart de 0.5.0 para 0.6.0, `appVersion` igual. O `_library` não muda** | Um upgrade que antes passava pode falhar e exige ação. Antes da 1.0, mudança que exige ação sobe o minor (precedente: HU293 D12). Se a HU314 sair antes com 0.6.0, esta vira 0.7.0 (seção de sequência) | `Chart.yaml` |
| D11 | **O render com booleanos válidos não muda.** Diff do render de `main` e da branch com os values padrão, com `values-staging.yaml` e `values-prod.yaml` do chart e com cada um dos 20 em `true` e em `false`: só o label `helm.sh/chart` muda | Prova que a guarda só recusa e nunca muda o que sai (AC1, AC2) | — |

---

## Threat Assessment (STRIDE)

| # | Ameaça | Cenário | Risco | Mitigação |
|---|--------|---------|-------|-----------|
| T1 | Elevation of Privilege (nó) | Operador desliga o modo privilegiado com `--set-string agent.privileged=false` ou `"false"` num values de GitOps. O pod sobe como root com `privileged: true` em todos os nós (B1, medido) | **Alto** | D1, D2: o render falha. SAC1 |
| T2 | Information Disclosure (nó) | `logs.enabled: "false"`: o agent recebe o grupo 0 e o mount de `/var/log/pods`, com leitura dos logs 0640 root:root de todos os pods, enquanto o configmap diz que o coletor está desligado (B2, medido) | **Alto** | D1, D2. SAC2 |
| T3 | Elevation of Privilege (cluster) | `allowScripts: "false"`: o agent passa a aceitar scripts de workflow e ganha `create` de Jobs e ConfigMaps, mais o Namespace (B4, medido). Quem controla os workflows executa código no cluster | **Alto** | D1, D2. SAC3 |
| T4 | Elevation of Privilege (API) | `collectors.kubernetes: "false"` ou `serviceAccount.create: "false"`: ClusterRole de leitura do cluster (pods, configmaps, logs) e token montado, com o coletor desligado no configmap (B7, B8, medido) | Médio | D1, D2. SAC4 |
| T5 | Information Disclosure (rede) | `allowHttp: "false"` com `httpAllow`: passos HTTP saem pelo agent (B6). `allowDNS: "false"`: a saída DNS continua aberta (B10). `networkPolicy.enabled: null`: a NetworkPolicy some (B9) | Médio | D1 a D3. SAC5 |
| T6 | Elevation of Privilege (alcance) | `tolerateMasters: "false"`: o agent roda nos nós do control plane, com `/proc`, `/sys` e `/var/log` deles (B12, medido) | Médio | D1, D2. SAC1 cobre o caso no unittest |
| T7 | Tampering (container) | `readOnlyRootFilesystem: null` sai vazio e o Kubernetes deixa a raiz gravável; texto sai cru (B13, medido) | Médio | D3: nulo e texto falham. SAC5 |
| T8 | Denial of Service / identidade | `mountHostMachineId: "false"` monta um `File` que pode não existir (B11); `disableHealthChecks: "false"` tira as probes (B14); `createNamespaces: "false"` cria um Namespace a mais (B5) | Baixo | D1, D2 |
| T9 | Spoofing / Repudiation | Não se aplicam: a HU não muda identidade, autenticação nem trilha de auditoria. O efeito de B11 na identidade do host está no T8 | — | — |
| T10 | Denial of Service (upgrade) | Releases com booleano em texto, inclusive `"true"`, que funcionava por acaso, ou com nulo passam a falhar no `helm upgrade` | Médio, no primeiro upgrade | A falha vem no render, antes de aplicar; os pods atuais continuam (precedente HU293 V7). Mensagem com o value e a correção (D4). Nota no README (D9). O `get.sh` e o staging não são afetados (itens 12 e 13) |
| T11 | Elevation of Privilege (regressão) | Alguém acrescenta um booleano novo ao chart sem pôr na lista da guarda, e o problema volta | Médio | O `render-checks.sh` tira a lista do `values.yaml` e roda `--set-string` em cada um (D8, SAC6). Dev Notes |
| T12 | Elevation of Privilege (bypass) | O usuário pula a validação: `--skip-schema-validation`, post-renderer ou patch do Kustomize sobre o manifesto | Baixo | `fail` no template não depende do schema (D7). Post-renderer e patch mudam o manifesto depois do chart: fora do alcance de qualquer chart, resíduo do operador |

---

## Acceptance Criteria

### AC1 — Padrões não mudam
**DADO** o chart sem `set`, e também com `values-staging.yaml` e `values-prod.yaml` do chart e com `values/values-{dev,qa,prod}.yaml`
**QUANDO** o chart é renderizado em `main` e na branch
**ENTÃO** a saída é igual, menos o label `helm.sh/chart`.

### AC2 — Booleanos válidos renderizam como hoje
**DADO** cada um dos 20 values do inventário em `true` e em `false` (booleanos), por `--set` e por arquivo
**QUANDO** o chart é renderizado em `main` e na branch
**ENTÃO** a saída é igual, menos o label `helm.sh/chart`.

### AC3 — Texto falha
**DADO** cada um dos 20 values com texto `"false"` por `--set-string` (no `render-checks.sh`), B1 a B13 também com `"true"`, `""` e `"no"` por `set` com aspas (no helm-unittest), e `agent.privileged: "false"` por `-f` com aspas
**QUANDO** o chart é renderizado
**ENTÃO** o render falha, e a mensagem tem o caminho do value, o valor recebido, o tipo `string` e a orientação de usar `--set` ou valor sem aspas.

### AC4 — Número falha
**DADO** `agent.privileged`, `agent.collectors.logs.enabled`, `workflows.allowScripts`, `agent.collectors.kubernetes` e `tolerateMasters` com `0` e `1` por `--set` (int64) e `0` por arquivo (float64)
**QUANDO** o chart é renderizado
**ENTÃO** o render falha com a mensagem do D4.

### AC5 — Nulo e ausente
**DADO** cada um dos 19 values obrigatórios com `--set <value>=null`
**QUANDO** o chart é renderizado
**ENTÃO** o render falha com "missing or null" e o caminho.
**E DADO** `agent.collectors.logs.mountDockerContainers` ausente, com o coletor de logs ligado
**ENTÃO** renderiza sem o mount `dockercontainers`, como no #76.

### AC6 — Mapa pai que não é mapa
**DADO** `--set networkPolicy=false`, `--set workflows=null` e `--set-string agent.collectors=x`
**QUANDO** o chart é renderizado
**ENTÃO** o render falha com mensagem do chart que cita o caminho, e não com erro de template do Go.

### AC7 — Ordem das guardas
**DADO** `agent.privileged: "false"` junto com `podSecurityContext.runAsUser: 0`
**QUANDO** o chart é renderizado
**ENTÃO** o erro é o do booleano.
**E DADO** a fixture `chart-0.3.8-defaults.yaml`
**ENTÃO** o erro continua sendo o da HU293 ("runAsUser cannot be 0 in the non-privileged mode", com `--reset-then-reuse-values`), e as suítes atuais passam sem mudança, fora o D6.

### AC8 — O #76 continua igual
**DADO** a suíte `log_runtime_test.yaml`
**QUANDO** roda na branch
**ENTÃO** os quatro casos passam, o último com `errorPattern` (D6).

### AC9 — Os outros charts não mudam
**DADO** a branch
**QUANDO** se compara com `main`
**ENTÃO** nada em `charts/_library` nem em outro chart muda.

### AC10 — CI e pacote
**DADO** a branch
**QUANDO** rodam `make yamllint`, `helm lint` em todos os charts, `helm template` com dev, qa e prod, `helm unittest charts/aegis-agent` e `scripts/render-checks.sh`
**ENTÃO** tudo passa, o `Chart.yaml` está em 0.6.0 (ou na versão do D10) e o `helm package` não leva `tests/`.

---

## Security Acceptance Criteria

### SAC1 — Texto nunca liga o modo privilegiado nem o control plane
**DADO** `agent.privileged` ou `tolerateMasters` com qualquer texto (`"false"`, `"False"`, `"0"`, `"no"`, `""`) ou número
**QUANDO** o chart é renderizado
**ENTÃO** o render falha, e nenhum manifesto sai: nem `privileged: true`, nem `runAsUser: 0`, nem toleration de `control-plane`.

### SAC2 — Texto nunca dá o grupo 0 nem os mounts de logs
**DADO** `agent.collectors.logs.enabled` ou `mountDockerContainers` com texto ou número
**QUANDO** o chart é renderizado
**ENTÃO** o render falha, sem `supplementalGroups`, `varlogpods` nem `dockercontainers`.

### SAC3 — Texto nunca liga scripts
**DADO** `workflows.allowScripts`, `workflows.createNamespaces` ou `workflows.allowHttp` com texto ou número
**QUANDO** o chart é renderizado
**ENTÃO** o render falha, sem `DODO_ALLOW_SCRIPTS`, `DODO_ALLOW_HTTP`, `Role`, `RoleBinding` nem `Namespace`.

### SAC4 — Texto nunca dá RBAC nem token
**DADO** `agent.collectors.kubernetes` ou `serviceAccount.create` com texto ou número
**QUANDO** o chart é renderizado
**ENTÃO** o render falha, sem `ClusterRole`, `ClusterRoleBinding` nem `automountServiceAccountToken: true`.

### SAC5 — Rede e raiz não somem por nulo
**DADO** `networkPolicy.enabled`, `networkPolicy.allowDNS` ou `containerSecurityContext.readOnlyRootFilesystem` com texto, número ou nulo
**QUANDO** o chart é renderizado
**ENTÃO** o render falha. A NetworkPolicy só some com `networkPolicy.enabled: false` booleano, e a raiz só fica gravável com `readOnlyRootFilesystem: false` booleano.

### SAC6 — Booleano novo não escapa
**DADO** um booleano acrescentado ao `values.yaml` sem entrar na lista da guarda (mutação de controle da Task 4)
**QUANDO** o `render-checks.sh` roda
**ENTÃO** o script falha e cita o caminho.

### SAC7 — Falha antes de aplicar
**DADO** um release com booleano em texto
**QUANDO** o operador roda `helm upgrade` com o chart da branch (`helm upgrade --dry-run` local, ou `helm template` com os values do release)
**ENTÃO** o erro vem do render, e nada é enviado ao cluster. A mensagem não expõe nada além do caminho e do valor booleano mal tipado.

---

## Tasks

0. **Branch e story.** Feito com este arquivo.
1. **RED.** Criar `tests/boolean_values_test.yaml` (AC3 a AC7, SAC1 a SAC5) e os casos novos do `render-checks.sh` (AC3 a AC6, SAC6), mais a troca para `errorPattern` em `log_runtime_test.yaml` (D6). Rodar `helm dependency build --skip-refresh charts/aegis-agent`, `helm unittest charts/aegis-agent` e o script, e confirmar que falham pelos motivos certos (render passa com texto). Commit `test(HU313): ...`.
2. **GREEN, guarda.** `aegis-agent.booleanGuards` no `templates/_helpers.tpl` e o `include` nas linhas 1-4 do `daemonset.yaml` (D1 a D4, D6). Commit `fix(HU313): ...`. → AC3 a AC8, SAC1 a SAC5
3. **Values.** Comentário curto no topo do `values.yaml` (booleanos só `true`/`false`, sem aspas nem `--set-string`) e no `agent.privileged`. Commit `fix(HU313): ...`.
4. **Mutações de controle**, sem commit. Cada uma derruba pelo menos um teste:
   - tirar `agent.privileged` da lista;
   - tirar `agent.collectors.logs.enabled` da lista;
   - trocar `kindIs "bool"` por `not (kindIs "string")` (o int64 passa: só o script pega);
   - aceitar nulo em `networkPolicy.enabled`;
   - tratar `mountDockerContainers` ausente como erro (quebra o caso do #76);
   - acrescentar um booleano falso ao `values.yaml` sem guarda (SAC6);
   - mover o `include` para dentro do `else` do modo privilegiado.
5. **Documentação e versão.** README (D9) e `Chart.yaml` (D10). Commit `chore(HU313): ...`. → AC10
6. **Checagens locais** → AC1, AC2, AC9, AC10:
   - `make yamllint`, `make lint-all`, `make template` com dev, qa e prod;
   - `helm unittest charts/aegis-agent` e `scripts/render-checks.sh`;
   - o diff do AC1 e do AC2 com `git archive` de `main` e do HEAD em diretórios temporários, fora do repo;
   - `helm package charts/aegis-agent` e `tar tzf` no pacote.
7. **Self-review e review adversarial** com 2 revisores independentes (checklist de segurança, 3 ou mais achados). Gate 3.
8. **Sequência com a HU314**, se ela tiver entrado antes (seção abaixo).
9. **PR para `main`** com o template, CI verde, aprovação e merge. O publish leva a versão nova ao GHCR. → AC10
10. **Fechar:** card no Trello (subtasks, anexos e Done) e aviso no card OYJl7sUU de que o helper existe.

---

## Arquivos Envolvidos

**dodo_helm_charts** (lista fechada)
- `docs/stories/HU313-story.md` (este arquivo)
- `charts/aegis-agent/templates/_helpers.tpl` (helper `aegis-agent.booleanGuards`)
- `charts/aegis-agent/templates/daemonset.yaml` (só as linhas 1-4)
- `charts/aegis-agent/templates/configmap.yaml`, `rbac.yaml`, `networkpolicy.yaml` e `serviceaccount.yaml` (só o `include` na linha 1; desvio da implementação, ver "Resultado da implementação")
- `charts/aegis-agent/values.yaml` (só comentários)
- `charts/aegis-agent/Chart.yaml` (versão)
- `charts/aegis-agent/tests/boolean_values_test.yaml` (nova)
- `charts/aegis-agent/tests/log_runtime_test.yaml` (só o último caso, D6)
- `scripts/render-checks.sh`
- `README.md` (seção nova de upgrade)

Ficam como estão: os `if` de `configmap.yaml`, `rbac.yaml`, `networkpolicy.yaml` e `serviceaccount.yaml` (a guarda central dispensa mudar cada `if`; o Gate 1 os listava como prováveis), `values-staging.yaml` e `values-prod.yaml` do agent (os booleanos lá já são booleanos), as outras suítes, `charts/_library`, os outros charts, `values/`, `helm-ci.yml` (o script já roda no job `unittest`) e o `Makefile`.

---

## Dev Notes

### Padrões a seguir
- **Leitura do caminho.** Para cada caminho da lista, desça mapa a mapa com `hasKey` e `kindIs "map"`. Pai que não é mapa: `fail` com o caminho do pai. Chave ausente ou `kindIs "invalid"`: `fail` "missing or null", menos no `mountDockerContainers` (ausente = ok). Depois, `kindIs "bool"` ou `fail`.
- **Mensagem com o valor:** `printf "%s must be a boolean (true or false), got %#v (%s). ..." $path $raw (kindOf $raw)` ou equivalente; o `%#v` põe aspas no texto, e o usuário vê que era texto.
- **A lista é um `list` literal no helper**, na ordem do `values.yaml`, com um comentário: "todo booleano novo do values.yaml entra aqui; o render-checks.sh confere".
- **Guarda primeiro.** O `include` fica na linha 1 do `daemonset.yaml`, antes do `apiVersion`, fora de qualquer `if`, como o #76, e na linha 1 dos outros 4 templates (desvio da implementação). Os guards da HU293 vêm depois, dentro do `else`.
- **Script.** A lista do `render-checks.sh` sai do `values.yaml` com awk pelo recuo (2 espaços), pegando linhas `chave: true|false`. Se aparecer booleano dentro de lista, o awk não monta o caminho: o script falha alto, em vez de pular. O `runAsNonRoot` também falha com `--set-string` (pela library), então entra na mesma checagem.
- **helm-unittest:** texto com aspas no `set`; nulo e int64 só no script. `failedTemplate` com `errorPattern`.
- `helm dependency build --skip-refresh charts/aegis-agent` antes do `helm unittest`.
- Commits separados (`test(HU313)`, `fix(HU313)`, `chore(HU313)`), com `Refs: HU313`.

### NÃO fazer (anti-patterns)
- `| default` em booleano (o `default` troca `false` pelo padrão; #47).
- Converter texto em booleano (`eq (toString $v) "true"`, `toBool`) em vez de recusar (D2).
- Mudar a `_library` ou validar lá dentro.
- Guarda dentro de um `if` (por exemplo, só no modo não privilegiado): o texto em `agent.privileged` decide o próprio `if`.
- Trocar os `if` dos templates "para garantir": a guarda central já garante, e o diff do AC1 e do AC2 fica limpo.
- Afrouxar asserts do `security_context_test.yaml` ou de outra suíte.
- `values.schema.json` nesta HU (Q2 decidiu: só o helper).
- Validar no staging: o staging não usa o chart (item 13).

---

## Sequência com a HU314 (card OYIcoyKp)

A HU314 mexe no `configmap.yaml`, no `values.yaml` (bloco de TLS e `apiKey`), no README e talvez nas suítes que renderizam os padrões. Os PRs saem um depois do outro. Quem entra **segundo** faz:

1. `git fetch origin && git rebase origin/main`.
2. **`Chart.yaml`: conflito certo.** Fica a versão do `main` e sobe o minor de novo (se a HU314 publicou 0.6.0, esta vira 0.7.0; o título da seção do README acompanha). Nunca republicar uma versão já publicada: o `helm-publish.yml` pula versão existente.
3. **`README.md`: conflito provável** (as duas acrescentam seção de upgrade no mesmo ponto). Ficam as duas, a mais nova em cima.
4. **`scripts/render-checks.sh`: conflito provável** se as duas acrescentarem casos no fim. Ficam os dois blocos.
5. **`configmap.yaml`: conflito possível.** Esta HU só acrescenta o `include` da guarda na linha 1; se a HU314 mexer no começo do arquivo, ficam as duas mudanças, com o `include` na primeira linha.
6. **`values.yaml`: conflito possível.** Esta HU só mexe em comentários perto do topo e do `agent.privileged` (`:137-140`); a HU314, no bloco `ingestorEndpoint`, `tls` e `apiKey` (`:127-190`). Os hunks podem ficar a menos de 3 linhas um do outro.
7. **Semântica, sem conflito textual:** se a HU314 fizer o padrão falhar sem `apiKey.secretName` (Q1 dela), os casos desta HU que esperam render com sucesso (`boolean_values_test.yaml` e `render-checks.sh`) passam a precisar do mesmo `set` de base que ela usar nas outras suítes. Se esta HU entrar antes, a HU314 acrescenta esse `set` à suíte nova.
8. Não há `__snapshot__` no repo; as suítes são escritas à mão. Depois do rebase, rodar a Task 6 inteira de novo.

---

## Validação (local)

Só local, sem cluster: os itens da Task 6, mais:
- **V1.** Os comandos medidos na "Situação atual" (inventário, itens 4 e 5), rodados de novo na branch: todos falham com a mensagem do D4, e os casos com booleano renderizam como em `main`.
- **V2.** `helm lint charts/aegis-agent --set-string agent.privileged=false` falha.
- **V3.** `helm template` com os values de um release antigo simulado (texto em `agent.privileged`) e `--skip-schema-validation`: falha igual (D7).

Sem k3s: a falha é no render, e a HU293 (V7) já mostrou que um render que falha no `helm upgrade` não aplica nada. Sem staging: ele não usa o chart. Na Validação e no PR, só comandos, contagens e mensagens.

---

## Resultado da implementação (2026-12-15, até o Gate 3)

### Commits (branch `fix/HU313-chart-booleans`, base `gh/main` `86c888e`, sem rebase)
- `49ca732` docs: Gate 2 aprovado com as recomendações.
- `032a24e` test (RED): `boolean_values_test.yaml`, casos novos do `render-checks.sh` e `errorPattern` no caso do #76 (D6).
- `4e41d0c` test (RED): casos de falha em suítes de um template só (desvio 2).
- `585b095` fix: helper `aegis-agent.booleanGuards` (mais `aegis-agent.shownValue`) e o `include` na linha 1 dos 5 templates.
- `213c8f9` fix: comentários no `values.yaml` (topo e `agent.privileged`).
- `029414a` chore: `Chart.yaml` 0.6.0 e a seção de upgrade no README (D9, D10).
- `f98753a` test: casos literais dos SACs (`"False"`, `"0"` e número nos outros booleanos de segurança).
- O commit desta seção.

### Testes
- `helm unittest charts/aegis-agent` (helm-unittest 0.6.2, Helm 3.19.0): **11 suítes, 207 casos, todos passam**. Antes: 5 suítes e 98 casos (a story citava 103; a contagem medida em `86c888e` é 98). O arquivo novo tem 6 suítes e 109 casos.
- RED: com os templates de `main`, os 79 casos de falha da suíte nova falhavam (73 porque o render passava com texto, número ou mapa; 4 do B3 porque a mensagem do #76 não tem valor nem tipo; 2 com erro de template do Go), e os 18 de booleano válido e da fixture 0.3.8 passavam. Os 12 casos do `f98753a` também falham em `main` (91 falhas com o arquivo final).
- `scripts/render-checks.sh`: **72 checagens, todas passam** (15 antigas e 57 novas). A lista sai do `values.yaml`: 21 caminhos (os 20 do inventário e o `podSecurityContext.runAsNonRoot`). No RED, 55 das novas falhavam.
- `yamllint -c .yamllint.yml charts/ values/`: sai com 0 (3 warnings antigos, nenhum no aegis-agent).
- `make lint-all`: 26 charts, 0 falhas.
- `helm template` de todos os charts com `values/values-{dev,qa,prod}.yaml`, como o CI: todos renderizam, menos o `aegis-falco`, que precisa baixar a dependência `falco` (sem rede aqui; o CI faz `helm repo add`). Igual em `main`, sem relação com esta HU.
- AC1 e AC2: diff do render de `main` e do HEAD (`git archive` em diretórios temporários), com a cópia de `main` também em 0.6.0 para o label e o `checksum/config` baterem, ignorando só o `aegisops.io/deploy-timestamp` (hora do render). **89 casos, 89 iguais**: os padrões, `values-staging.yaml` e `values-prod.yaml` do chart, `values/values-{dev,qa,prod}.yaml`, os 20 booleanos em `true` e `false` por `--set` e por arquivo, e 3 combinações (`allowScripts` com `createNamespaces: false`, `allowHttp` com `httpAllow`, logs com `mountDockerContainers`).
- AC9: `git diff 86c888e` não toca `charts/_library`, outros charts, `values/`, `.github/` nem o `Makefile`.
- AC10: `helm package charts/aegis-agent` gera `aegis-agent-0.6.0.tgz` sem `tests/`.
- V1: as mensagens saem como o D4 pede (caminho, valor entre aspas quando é texto, tipo e o que fazer). Texto é mostrado com no máximo 32 caracteres.
- V2: **não se cumpre** (desvio 4).
- V3: `helm template --skip-schema-validation -f` com `privileged: "false"` falha igual.

### Mutações de controle (sem commit, cada uma restaurada)
| # | Mutação | unittest | script |
|---|---------|----------|--------|
| M1 | tirar `agent.privileged` da lista | 8 falham | 7 falham |
| M2 | tirar `agent.collectors.logs.enabled` da lista | 7 falham | 4 falham |
| M3 | só recusar texto (`kindIs "string"`) | 11 falham (float64) | 11 falham (int64) |
| M4 | aceitar nulo em `networkPolicy.enabled` | passa | 1 falha (`=null`) |
| M5 | `mountDockerContainers` ausente vira erro | passa | 1 falha (caso do #76) |
| M6 | booleano novo no `values.yaml` sem guarda (SAC6) | passa | 2 falham, com o caminho |
| M7 | `include` do daemonset dentro do `else` do modo privilegiado | 1 falha (AC6) | passa |
| M8 | tirar o `include` do `networkpolicy.yaml` | 1 falha (suíte dele) | passa |
| M9 | tirar o `fail` do mapa pai que não é mapa | 3 falham | 2 falham |

A M7 só derruba o caso do AC6: os casos de texto continuam falhando porque o `daemonset.yaml` inclui o `configmap.yaml` (`checksum/config`) antes do `if` do modo privilegiado, e a guarda do configmap roda ali. A M3 cai também no helm-unittest (float64), e não só no script, como a Task 4 previa.

### Desvios da story
1. **O `include` da guarda está na linha 1 dos 5 templates**, não só do `daemonset.yaml` (`configmap.yaml`, `rbac.yaml`, `networkpolicy.yaml` e `serviceaccount.yaml` ganharam uma linha). O item 8 vale para texto: a guarda do daemonset para o chart inteiro. Mas o Helm renderiza `serviceaccount.yaml`, `rbac.yaml` e `networkpolicy.yaml` antes do `daemonset.yaml` (ordem reversa por nome), e com um mapa pai que não é mapa (`--set networkPolicy=false`, `--set workflows=null`, `--set-string agent.collectors=x`) eles paravam num erro de template do Go antes da guarda, o que quebra o AC6. Com o `include` em todos, o primeiro template já falha com a mensagem do chart, seja qual for a ordem. Os `if` desses templates não mudam, e o diff do AC1 e do AC2 continua limpo.
2. **`boolean_values_test.yaml` tem 6 suítes** separadas por `---`, não uma. O helm-unittest renderiza todos os templates da suíte e só mostra a falha no template onde o Helm parou. Os casos de falha ficam numa suíte com o `daemonset.yaml` (mais o `configmap.yaml` que ele inclui) e numa suíte para cada outro template; os booleanos válidos, numa suíte com os 5.
3. **Helper `aegis-agent.shownValue`** no mesmo `_helpers.tpl`: mostra texto entre aspas (no máximo 32 caracteres), número com o tipo, e só o tipo de lista ou mapa. Assim a mensagem não repete um valor grande colado no lugar errado (SAC7).
4. **V2 não se cumpre: o `helm lint` não falha.** Em modo lint, o Helm troca o `fail` por um `[INFO] Fail: ...` e passa ("1 chart(s) linted, 0 chart(s) failed"). Só o schema faria o lint falhar, e o Gate 2 (Q2) ficou sem schema. O README avisa que o lint não acusa o erro e que `template`, `install` e `upgrade` falham.
5. **Mensagem do D4** com "any non-empty text or non-zero number as true", porque a mesma mensagem serve para número.
6. **SAC7 sem `helm upgrade --dry-run`**: precisa de cluster, e o brief proíbe acesso a kubeconfig. Coberto com `helm template` e os values de um release simulado (V3); a HU293 (V7) já mostrou que um render que falha no upgrade não aplica nada.
7. **Dois commits de RED**: o RED tem dois commits porque a primeira versão da suíte dependia da ordem de render do Helm (desvio 2). Os dois foram conferidos contra os templates de `main` antes do GREEN.

### Para a validação no CI e no staging
- O CI roda Helm 3.17.0; aqui foi o 3.19.0. A guarda usa só funções que existem nas duas versões (`hasKey`, `kindIs`, `splitList`, `slice`, `has`), e o awk do script é POSIX (rodou no awk do macOS; o CI usa o do Ubuntu).
- O staging não usa o chart (item 13): nada a validar lá.

---

## Correções do review adversarial (2026-12-15)

Dois revisores independentes. Não acharam bypass nos 20 booleanos, os renders válidos ficaram iguais aos de `main`, e o merge de teste com a HU314 só conflitou em `Chart.yaml` e `scripts/render-checks.sh`. Continua sem `values.schema.json` (Q2). Cada correção teve RED antes do GREEN.

### O que mudou
1. **Rede do SAC6 mais larga** (`scripts/render-checks.sh`):
   - **Parser estrito** (`list_bools`, awk em heredoc): pilha de recuos no lugar de `ind/2` (`d:` + `    deep: true` vira `d.deep`), recuo que não bate com nenhum nível aberto falha, e falha alto, com arquivo, linha e caminho, em mapa ou lista em fluxo com valor sem aspas, chave entre aspas, âncora, alias, tag, booleano dentro de lista e chave booleana com ponto ou barra. `y`, `n`, `yes`, `no`, `on` e `off` contam como booleano (medido: o Helm lê `privileged: y` num arquivo como `true`). 16 auto-testes em fixtures.
   - **Checagem a partir dos templates** (`cond_paths`): os caminhos `.Values` lidos em `if`, `with`, `and`, `or`, `not`, `ternary` e `default` dos templates do agent e dos helpers da `_library` que eles incluem (direto ou por outro define), seguindo `$var := .Values.x`. Cada um precisa estar na lista da guarda ou em `NON_BOOLEANS` (50 valores de texto, número, lista ou mapa, no próprio script). Entrada de `NON_BOOLEANS` que nenhum template lê, ou que é booleana no `values.yaml`, também falha.
   - Comentários do script e do helper dizem o que cada lado cobre.
2. **Upgrade que mantém os values.** As mensagens da guarda e o README dão o comando completo, `helm upgrade <release> <chart> -n <namespace> --reset-then-reuse-values --set <caminho>=<true or false>` (Helm 3.14+), avisam que sem reuse o Helm descarta os values da release (o agent para de enviar dados com o `--wait` verde) e, no nulo, que apagar a linha não basta.
3. **`runAsNonRoot` sem vazar o valor.** Lista `$nullable` na guarda, com `podSecurityContext.runAsNonRoot`: ausente ou nulo passa (a library faz `true`; a fixture 0.3.8 segue com a mensagem da HU293), e qualquer outro valor falha na guarda, antes da library, sem mostrar mapa nem mais de 32 caracteres de texto. Pai ausente ou que não é mapa fica com a library, que só mostra o tipo. A `_library` não muda (AC9). A mensagem começa com "must be true or false, or left out", para o caso da HU293 (`podSecurityContext\.runAsNonRoot must be true or false`) continuar passando sem mexer na suíte dela.
4. **Documentação das exceções** (README e topo do `values.yaml`): `mountDockerContainers` ausente ou nulo é `false`, `runAsNonRoot` ausente ou nulo é `true`, e `yes`/`no`/`on`/`off`/`y`/`n` sem aspas são booleanos para o YAML. A mensagem de chave ausente diz "Helm 3.14+".
5. **Corte por caractere.** `shownValue` usa `regexFind "(?s)^.{0,32}"` no lugar de `trunc 32`, que cortava por byte e deixava `\xc3` na mensagem.

### Commits
- `a2461ab` test(HU313): mensagem com o upgrade que mantém os values (RED)
- `76e1627` fix(HU313): mensagem da guarda com o upgrade que mantém os values
- `978e5bd` test(HU313): runAsNonRoot só nulo ou booleano, sem vazar o valor (RED)
- `71aac03` fix(HU313): runAsNonRoot na guarda, nulo ou booleano
- `4b06be7` test(HU313): corte do texto por caractere (RED)
- `fcb37fb` fix(HU313): mensagem corta o texto por caractere
- `d7eb90f` test(HU313): auto-testes do parser de booleanos do values.yaml (RED)
- `d4063b9` fix(HU313): parser estrito dos booleanos do values.yaml
- `bd04387` test(HU313): booleanos lidos nos templates entram na guarda (RED)
- `e6e5d1a` fix(HU313): booleanos lidos nos templates entram na guarda
- `659116e` docs(HU313): nota de upgrade que mantém os values e as exceções
- `5981f32` test(HU313): padrão da mensagem completa em bloco dobrado
- `adefcb8` fix(HU313): NON_BOOLEANS não aceita booleano, e o FAIL do parser mostra a linha
- O commit desta seção.

### Testes
- `helm unittest charts/aegis-agent`: **11 suítes, 210 casos, todos passam** (eram 207: mais 2 casos do `runAsNonRoot` e 1 do corte por caractere; o caso da mensagem completa ficou mais estrito).
- `scripts/render-checks.sh` com o `/bin/bash` 3.2: **96 checagens, todas passam** (eram 72). As novas: 16 auto-testes do parser e do extrator, a checagem dos caminhos dos templates, a mensagem de upgrade no nulo e no pai ausente, o `runAsNonRoot` (nulo vale `true`, mapa sem vazar, texto cortado em 32) e o corte por caractere.
- Cada RED falhou pelo motivo certo antes do GREEN: mensagem antiga (1 caso e 2 checagens), vazamento pela library (2 casos e 4 checagens), `\xc3` do corte por byte (1 caso e 1 checagem), parser antigo (13 auto-testes) e o esqueleto do `cond_paths` (1 auto-teste).
- Imagem local `ubuntu:24.04` (bash 5.2.21, mawk 1.3.4), sem rede e com `helm` stub: os 16 auto-testes passam, nenhum FAIL na checagem dos templates, e a lista do `values.yaml` é igual à do macOS (21 caminhos).
- `shellcheck scripts/render-checks.sh`: limpo. `yamllint`: sai com 0, os mesmos 3 warnings antigos. `make lint-all`: 26 charts, 0 falhas. `helm template` com dev, qa e prod: todos menos o `aegis-falco` (dependência externa, igual em `main`).
- Comparação do render com `main` (mesmo método do AC1 e do AC2): **89 casos, 89 iguais**.
- `helm package`: sem `tests/`.

### Mutações
Sem commit, cada uma restaurada; todas derrubam pelo menos um teste.

| # | Mutação | unittest | script |
|---|---------|----------|--------|
| R1 | `hostNetwork: {enabled: false}` no `values.yaml` | passa | falha (linha e caminho) |
| R2 | `"hostPID": false` | passa | falha (chave entre aspas) |
| R3 | `hostIPC: &off false` | passa | falha (âncora) |
| R4 | `debug: !!bool false` | passa | falha (tag) |
| R5 | padrão `n` | passa | 2 falham (`--set-string` e nulo) |
| R6 | padrão `y` | passa | 2 falham |
| R7 | lista `- true` | passa | falha (booleano dentro de lista) |
| R8 | `debugOpts:` + recuo de 4 | passa | 2 falham (`agent.debugOpts.verbose`) |
| R9 | `if .Values.agent.hostNetwork` novo, padrão só comentado | passa | 1 falha (checagem dos templates) |
| N1 | tirar o `runAsNonRoot` de `$nullable` | 12 falham, 4 com erro | 2 falham |
| N2 | tirar o `runAsNonRoot` da lista da guarda | 2 falham | 3 falham |
| N3 | voltar ao `trunc 32` | 1 falha | 1 falha |
| N4 | mensagem sem `--reset-then-reuse-values` | 1 falha | 2 falham |
| N5 | `shownValue` mostra o mapa | 3 falham | 1 falha |
| N6 | tirar `tls.secretName` de `NON_BOOLEANS` | passa | 1 falha |
| N7 | entrada velha em `NON_BOOLEANS` | passa | 1 falha |
| N8 | `tolerateMasters` em `NON_BOOLEANS` | passa | 1 falha (depois do `adefcb8`; antes passava) |
| M1 a M9 | as da implementação, refeitas no código novo | M1 10, M2 7, M3 20, M4 7, M7 1, M8 1, M9 3 falham | M1 9, M2 5, M3 12, M4 1, M5 1, M6 2, M9 2 falham |

A N8 passou na primeira rodada: o laço olhava a lista da guarda antes de `NON_BOOLEANS`, então uma entrada booleana nas duas não falhava, ao contrário do que dizia o commit `e6e5d1a`. O `adefcb8` corrige isso, e a N8 passou a falhar. M7 e M8 continuam só no helm-unittest, como antes.

### Desvios e observações
- A fixture "list items at the parent indent" do commit RED do parser usava `- y`, que é booleano em YAML; trocada por `- p` no GREEN. O auto-teste "item de lista entre aspas é texto" entrou no GREEN do parser, depois de falhar com o primeiro parser estrito.
- O parser estrito recusa YAML que três outros charts usam (`drop: [ALL]` no aegis-kong, `publicPorts` em fluxo no aegis-synthetics-browser, booleano em item de lista no aegis-portal-bff). O script só lê o `values.yaml` do aegis-agent, então isso não muda nada aqui; vale saber se o card da `_library` (YGXRnxVS) for usar o mesmo parser.
- `cond_paths` lê ações de uma linha só e tira o texto entre aspas antes de procurar as palavras-chave. Condições em ações de várias linhas não entram: hoje não há nenhuma com `.Values` nos templates do agent.
- Bash: a máquina só tem o bash 3.2 do macOS (sem bash do Homebrew, e o brief não deixa instalar). O script rodou inteiro com ele. A parte que não depende do Helm (16 auto-testes, a lista do `values.yaml` e a checagem dos templates) rodou também na imagem local `ubuntu:24.04` (bash 5.2.21 e mawk 1.3.4, como o runner do CI), com um `helm` stub e sem rede: mesmos resultados e a mesma lista de 21 caminhos.

### Fora desta HU
- O filtro `changes` do `helm-ci.yml` não olha `scripts/**`: um PR que só muda o `render-checks.sh` não roda o job `unittest`. Vai para o card de CI zhoP6cXS.
- O `release.yml` do `dodo_agent` reescreve o `version` do `Chart.yaml` com a versão do agent. Card próprio, que a sessão principal abre.

---

## Perguntas para o Gate 2 (decididas em 2026-12-15, com as recomendações)

- **Q1. Escopo: os 20 booleanos, e não só os de segurança** (D5). **Decidido: os 20.** O custo por value é uma linha, e o teste de sincronia (SAC6) só funciona com a regra valendo para todos. Alternativa rejeitada: só B1 a B13.
- **Q2. `fail` no template, sem `values.schema.json`** (D7). Medido: os dois pegam o `--set-string`; o schema é desligado por `--skip-schema-validation` e esconde a mensagem do D4. **Decidido: só o helper, sem `values.schema.json`.** Alternativa rejeitada: helper mais um schema aberto, só com `type: boolean` nos 20, como primeira linha (lista todos os erros e falha no `helm lint`).
- **Q3. `"true"` em texto também falha** (D2), e quem usava `--set-string x=true` precisa trocar no próximo upgrade. **Decidido: falhar, com a nota do README (D9) e versão 0.6.0 (D10).** Alternativa rejeitada: aceitar só `"true"` e `"false"` em texto e converter, sem quebrar ninguém, ao custo de manter a ambiguidade.
- **Q4. helm-unittest local.** O plugin não estava instalado nesta máquina. **Decidido: usar o helm-unittest 0.6.2 local**, a mesma versão do CI, para o RED e o GREEN; o dev já instalou o plugin.
- **Q5. Os outros charts.** Os helpers da `_library` leem `networkPolicy.enabled`, `allowDNS`, `serviceAccount.create`, `metrics.enabled` e `readOnlyRootFilesystem` sem validar em 23 charts. **Decidido: card próprio no Backlog para um helper de booleano na library, depois desta HU** (já criado pelo dev, YGXRnxVS; fora desta HU).

---

## Story History

- **#47 (`907b38c`, 2026-10-13):** corrigiu o `| default true` em booleanos dos helpers da library. Mesmo tipo de erro: o template trata como verdadeiro ou como ausente o que não é.
- **HU293 (`d7aaab0`, 0.4.0, 2026-12-14):**
  - B-5 (rodada 1) achou o `agent.privileged` em texto; A-8 (rodada 2), o `logs.enabled`. O Q4 dela mandou os dois para este card;
  - D2 dela já recusa `runAsNonRoot` em texto na library, e o `render-checks.sh` nasceu lá, para o que o helm-unittest não testa;
  - D8 e V7 dela: um render que falha no upgrade não aplica nada; a mensagem do `--reuse-values` precisa continuar aparecendo (AC7).
- **#76 (`86c888e`, 0.5.0, 2026-12-15, card DWBcZdQK):** guarda de `mountDockerContainers` no topo do `daemonset.yaml`, com ausente = desligado. Esta HU segue o padrão e põe a guarda no helper (D6).
- **Gate 1 (2026-12-15):** track Security-Critical aprovado. A análise achou o `workflows.allowScripts` e apontou `networkPolicy.enabled` e `identity.mountHostMachineId`. A medição desta story acrescentou `collectors.kubernetes`, `serviceAccount.create`, `allowHttp`, `allowDNS`, `tolerateMasters` e o nulo em `readOnlyRootFilesystem` e `networkPolicy.enabled`.
- **Gate 2 (2026-12-15):** story aprovada com as recomendações: Q1 os 20 booleanos; Q2 só o helper, sem `values.schema.json`; Q3 o texto `"true"` também falha, com nota de upgrade e chart 0.6.0; Q4 helm-unittest 0.6.2 local (instalado pelo dev); Q5 card próprio para a `_library` (YGXRnxVS), fora desta HU. Antes da implementação, `gh/main` conferido: continua em `86c888e`, sem rebase.
- **Review adversarial (2026-12-15):** correções na seção "Correções do review adversarial" (rede do SAC6, upgrade que mantém os values, `runAsNonRoot` sem vazar o valor, exceções documentadas, corte por caractere).
- **Próximas:** OYJl7sUU (montar `/var/log` só com coletor que precise) usa o helper desta HU. HU314 sai em sequência.
