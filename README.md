# dodo_helm_charts — Helm Charts for DoDo AegisOps AI

Helm charts for deploying all AegisOps components on Kubernetes.

> **Status:** the platform environments (staging) are no longer deployed from
> this repo. Their manifests, env and SOPS secrets live in
> [`dodo_gitops`](https://github.com/OppervisionTech/dodo_gitops), applied by Flux.
>
> The one chart still in use is **`charts/aegis-agent`**: the customer installer
> (`get.sh --mode k8s` in `dodo_agent`) installs it from
> `oci://ghcr.io/oppervisiontech/charts/aegis-agent`, and each `dodo_agent`
> release opens the chart bump PR here. Keep that chart maintained; treat the
> other charts as legacy.

## Prerequisites

- Helm 3.14+
- kubectl configured for your cluster
- helm-unittest plugin: `helm plugin install https://github.com/helm-unittest/helm-unittest`

## Structure

```text
charts/                  # One directory per chart
  _library/              # Shared helpers (library chart)
  aegis-agent/           # Agent DaemonSet
  aegis-ingestor/        # Ingestor Deployment + HPA
  aegis-ai-core/         # AI Core Deployment
  aegis-query-api/       # Query API Deployment + HPA
  aegis-metric-worker/   # Metric Worker Deployment
  aegis-log-worker/      # Log Worker Deployment
  aegis-health-monitor/  # Health Monitor Deployment
  aegis-otel-worker/     # OTEL Worker Deployment
  aegis-alerts/          # Alerts Worker Deployment
  aegis-dashboard/       # Dashboard Deployment + Ingress
  aegis-portal/          # Portal Deployment + Ingress
  aegis-kong/            # Kong API Gateway
  aegis-kafka/           # Kafka StatefulSet
  aegis-timescaledb/     # TimescaleDB StatefulSet
  aegis-clickhouse/      # ClickHouse StatefulSet
  aegis-postgresql/      # PostgreSQL StatefulSet
  aegis-redis/           # Redis StatefulSet
values/                  # Environment-specific values
  values-dev.yaml
  values-qa.yaml
  values-prod.yaml
scripts/                 # Deploy helpers
tests/                   # Chart test structure
docs/                    # Chart documentation
```

## Usage

```bash
# Lint all charts
make lint-all

# Render templates for a chart
make template CHART=aegis-agent ENV=dev

# Run unit tests
make test

# Deploy a chart. values/values-<env>.yaml have one key per chart (umbrella
# format), which a chart installed on its own ignores: aegis-agent then
# installs with its defaults, which point to the staging endpoint and need
# the aegis-agent-credentials Secret (see "Instalação pública (OCI)").
helm install aegis-agent charts/aegis-agent -f values/values-dev.yaml -n aegisops

# Deploy with environment values
./scripts/deploy.sh dev aegis-agent
```

## Adding a New Chart

1. Create directory `charts/<chart-name>/`
2. Add `Chart.yaml` (apiVersion: v2, type: application)
3. Add `_library` as dependency in `Chart.yaml`
4. Create `templates/` with your resources using `_library` helpers
5. Create `values.yaml` with defaults
6. Add tests in `charts/<chart-name>/tests/`
7. Run `make lint CHART=<chart-name>` to validate

## Staging deployment

Staging usa o cluster DOKS para apps e um droplet Docker (mesma VPC DigitalOcean) para a infra (Postgres, TimescaleDB, ClickHouse, Kafka, Redis). Charts de infra (`aegis-postgresql`, `aegis-clickhouse`, `aegis-kafka`, `aegis-redis`, `aegis-timescaledb`) **não devem ser instalados em staging** — substituídos pelo droplet.

### Cluster pré-requisitos

Cada namespace alvo precisa do Secret compartilhado **`dodo-db-credentials`** com 14 chaves:

```
tsdb-host, tsdb-port, tsdb-password
pg-host, pg-port, pg-password
clickhouse-host, clickhouse-http-port, clickhouse-native-port, clickhouse-password
redis-host, redis-port, redis-password
kafka-bootstrap
```

Esse Secret é provisionado fora destes charts (manualmente ou via outro pipeline) e referenciado por todos os charts via `valueFrom.secretKeyRef`. Ver helper `aegis.dbCredsEnv` em `charts/_library/templates/_helpers.tpl`.

### Padrão de deploy

Pipeline de cada repo de aplicação roda algo como:

```bash
helm upgrade --install aegis-<svc> charts/aegis-<svc> \
  -f charts/aegis-<svc>/values-staging.yaml \
  --set image.tag=<sha> \
  -n dodo
```

Os charts compõem as DSNs (postgres://...) em runtime usando `$(VAR)` substitution do Kubernetes a partir das variáveis de ambiente que vêm do `dodo-db-credentials`. O chart **não** cria Secrets de DB — apenas os referencia.

### Secrets adicionais por aplicação

Apps que precisam de credenciais não-DB (Anthropic, Stripe, Supabase, JWT pubkey) consomem um Secret próprio criado pelo pipeline do repo da aplicação:

| App | Secret name (default em values-staging.yaml) | Conteúdo esperado |
|---|---|---|
| `aegis-ai-core` | `aegis-ai-core-app-secrets` | `DODO_LLM_API_KEY`, `DODO_CLAUDE_API_KEY` |
| `aegis-portal` | `aegis-portal-app-secrets` | `SUPABASE_SERVICE_ROLE_KEY`, `STRIPE_*`, `DATABASE_URL` |
| `aegis-query-api` | `aegis-query-api-jwt` | key `jwt-public.pem` (PEM bytes — montado como arquivo) |
| `aegis-alerts`, `aegis-metric-worker`, `aegis-otel-worker` | — | (sem segredos não-DB) |

Pipeline cria via, ex.:

```bash
kubectl -n dodo create secret generic aegis-ai-core-app-secrets \
  --from-literal=DODO_LLM_API_KEY="$ANTHROPIC_KEY" \
  --from-literal=DODO_CLAUDE_API_KEY="$ANTHROPIC_KEY"
```

```bash
kubectl -n dodo create secret generic aegis-query-api-jwt \
  --from-file=jwt-public.pem=/path/to/jwt-public.pem
```

### Charts cobertos por staging

`aegis-ai-core`, `aegis-alerts`, `aegis-metric-worker`, `aegis-otel-worker`, `aegis-portal`, `aegis-query-api`.

### Limitação Next.js (aegis-portal)

`NEXT_PUBLIC_*` configuradas no `values-staging.yaml` valem **apenas para SSR/API routes do Node**. O bundle JS do client foi inlinado em build time pelo Dockerfile de `dodo_portal` — a imagem em `registry.digitalocean.com/dodo-aegisops-staging/dodo_portal` precisa ser publicada com `ARG NEXT_PUBLIC_API_URL=https://api.staging.oppervision.com.br` etc. Override no Helm sozinho não atualiza o JS do browser.

## Instalação pública (OCI)

O chart `aegis-agent` é publicado como artefato OCI no GHCR
(`oci://ghcr.io/oppervisiontech/charts/aegis-agent`) pelo workflow
`helm-publish.yml`, a cada merge no `main` que muda `charts/aegis-agent/**`.
Uma versão já publicada não é sobrescrita: todo merge que muda o chart sobe o
`version` do `Chart.yaml`.

O jeito recomendado de instalar é o `get.sh --mode k8s` do `dodo_agent`, que
cria o Secret e chama o chart. Para instalar sem ele, crie antes o Secret com a
API key e passe o endpoint junto com o do enrollment. A key é lida sem eco e
vai pelo stdin, para não ficar no histórico do shell nem na lista de processos:

```bash
kubectl create namespace aegis-agent
printf 'API key: '; read -rs DODO_API_KEY; echo
printf '%s' "$DODO_API_KEY" | kubectl -n aegis-agent create secret generic \
  aegis-agent-credentials --from-file=api-key=/dev/stdin
unset DODO_API_KEY

helm install aegis-agent oci://ghcr.io/oppervisiontech/charts/aegis-agent \
  --version <versão> --namespace aegis-agent \
  --set agent.ingestorEndpoint=grpc.stg.dodo.oppervision.com.br:443 \
  --set apiKey.secretName=aegis-agent-credentials \
  --set enrollment.endpoint=https://api.stg.dodo.oppervision.com.br/v1/enroll
```

Os três values acima são também os padrões do chart (o endpoint do staging,
enquanto a produção não existe). Com um certificado próprio em vez do
self-enrollment, acrescente `--set tls.secretName=<seu-secret-mtls>` (chaves
`ca.crt`, `tls.crt` e `tls.key`). Com outro `agent.ingestorEndpoint`, passe
sempre o `enrollment.endpoint` do mesmo ambiente: o chart recusa um endpoint
próprio com o enrollment padrão do staging, como o `get.sh`. Sem nenhum dos
dois Secrets, o chart recusa a instalação: ver "Upgrade do `aegis-agent` para
0.7.0".

A imagem default (`image.repository`) já aponta para `enzotrevisan9/dodo-agent` no
Docker Hub, público.

### Upgrade do `aegis-agent` para 0.9.0: label sem valor é recusado

Até o 0.8.0, um label em branco em `matchLabels` passava pelo chart:

```yaml
networkPolicy:
  ingress:
    - from:
        - podSelector:
            matchLabels:
              app:        # sem valor
```

- **Num upgrade que acrescenta essa regra, o label some.** O seletor fica vazio,
  e a regra passa a valer para qualquer pod do namespace. Só com
  `namespaceSelector`, para qualquer pod do cluster.
- **Numa instalação nova, o label fica com texto vazio,** e a regra não libera
  os pods que deveria.

A partir do 0.9.0, o render falha quando um label de `matchLabels` não é texto.
Nada é aplicado: os pods atuais continuam. Para um label vazio de propósito,
escreva `""`.

**Se o release tem regras com `matchLabels`, confira o que está aplicado:**

```bash
kubectl get networkpolicy -n <namespace> \
  -l app.kubernetes.io/instance=<release> -o yaml
```

Se a lista vier vazia, confira o nome do release e o namespace. Um
`podSelector: {}` ou `namespaceSelector: {}` que você não escreveu, ou um label
que falta, indica o problema. Corrija o value e faça o upgrade.

### Upgrade do `aegis-agent` para 0.8.0: regra de rede vazia é recusada

O Kubernetes lê uma regra nula ou vazia da NetworkPolicy como "libera tudo", e
descarta uma chave que não conhece: a regra aplicada não é a que foi escrita, e
quase sempre fica mais larga. Até o 0.7.0, o chart passava essas regras
adiante, e o Helm terminava com sucesso.

A partir do 0.8.0, o render falha quando uma regra de `networkPolicy.egress` ou
`networkPolicy.ingress`:

- é nula ou `{}`, como as que `--set networkPolicy.egress[1]=null` deixa;
- tem uma chave desconhecida, como `expect` no lugar de `except`;
- tem uma chave sem valor, como `ports: []` ou `except: null`;
- tem uma porta sem `port` ou um `ipBlock` sem `cidr`.

O erro diz qual regra, por exemplo `networkPolicy.egress[1]`. Nada é aplicado:
os pods atuais continuam. Para conferir antes, rode
`helm get values <release> -n <namespace>`.

**Para mudar as regras, escreva a lista inteira num arquivo de values.** Com
`--set` num item, as regras padrão do chart saem, e os itens anteriores ficam
nulos. Exemplo que mantém a porta 443 e acrescenta a 8443 de uma rede. A lista
padrão tem também a 50051: repita essa regra se o ingestor for interno ao
cluster.

```yaml
networkPolicy:
  egress:
    - ports:
        - protocol: TCP
          port: 443
    - to:
        - ipBlock:
            cidr: 10.20.0.0/16
      ports:
        - protocol: TCP
          port: 8443
```

Para liberar toda a saída de propósito, escreva isso na regra:
`- to: [{ipBlock: {cidr: 0.0.0.0/0}}]`. Em IPv6, com aspas:
`- to: [{ipBlock: {cidr: "::/0"}}]`.

`podSelector: {}` e `namespaceSelector: {}` continuam aceitos e significam
todos os pods do namespace e todos os namespaces. `egress: []` deixa só o DNS. Para todas as
portas de um protocolo, escreva a faixa: `port: 1` com `endPort: 65535`.

O chart não vê uma chave repetida no mesmo mapa do YAML: vale a última, e a
outra some antes do render. O `yamllint` acusa esse caso.

### Upgrade do `aegis-agent` para 0.7.0: TLS sempre ligado no upstream

Até o 0.6.0, o padrão do chart apontava para `aegis-ingestor:50051` sem
nenhum Secret, e o `agent.yaml` saía com `tls.enabled: false`. O agent 0.3.0 ou
mais novo recusa texto puro fora de loopback, e o pod ficava em CrashLoop com
"plaintext upstream is only permitted on loopback".

A partir do 0.7.0:

- **O padrão é o mesmo do `get.sh --mode k8s`:** `agent.ingestorEndpoint`
  `grpc.stg.dodo.oppervision.com.br:443`, self-enrollment com o Secret
  `aegis-agent-credentials` (chave `api-key`) e `enrollment.endpoint`
  `https://api.stg.dodo.oppervision.com.br/v1/enroll`. Enquanto a produção não
  existe, os dois endpoints são os do staging; a US de produção troca os
  padrões do chart, do `get.sh` e do agent juntos.
- **Crie o Secret antes do `helm install` ou `upgrade`.** Sem ele, o pod fica
  em `CreateContainerConfigError` ("secret \"aegis-agent-credentials\" not
  found") e nada é enviado.
- **A verificação do servidor fica sempre ligada.** Não há value para
  desligar o TLS nem o `verify_server`.
- **Sem `tls.secretName` e sem `apiKey.secretName`, o render falha**, a não ser
  que o endpoint seja loopback (`localhost`, `127.x.x.x` ou `[::1]`): texto
  puro só dentro do pod (o agent não usa `hostNetwork`), para testes locais
  sem backend. Nomes como `aegis-ingestor`, `*.svc` e `*.cluster.local`, que
  antes passavam sem TLS, agora precisam de um dos dois Secrets.
- **Endpoint próprio pede o enrollment do mesmo ambiente.** No
  self-enrollment, um `agent.ingestorEndpoint` diferente do padrão com o
  `enrollment.endpoint` padrão é recusado: a API key iria para o enrollment
  do staging, como o `get.sh` também recusa.
- **O chart também recusa no render:**
  - endpoint com esquema (`https://`), `@`, `/` ou espaço, ou sem porta de 1 a
    65535; o userinfo (até o último `@`) sai como `***` na mensagem;
  - `enrollment.endpoint` sem `https://`, sem host ou com `@` ou espaço, no
    self-enrollment;
  - `tls` ou `apiKey` que não é mapa (`--set tls=null`, por exemplo);
  - nome de Secret ou endpoint que não é texto (`--set tls.secretName=true`);
  - nome de Secret que não é DNS-1123 ou que o YAML lê como nulo, booleano ou
    número (`null`, `true`, `yes`, `123`): o DaemonSet escreve o nome sem
    aspas. Um Secret com um nome assim precisa ser renomeado;
  - `agent.port` que não é inteiro de 1 a 65535 (texto, com aspas, é recusado).

  Nome de Secret nulo (`--set tls.secretName=null`) vale como vazio.

#### Como fazer o upgrade

- **Instalado pelo `get.sh`, em qualquer modo:** nada muda. O `get.sh` passa
  endpoint, Secret e enrollment explícitos, e o render é o mesmo do 0.6.0.
- **`helm upgrade` sem flags, de um release instalado com os padrões:** o
  release passa a usar os padrões novos e pede o Secret
  `aegis-agent-credentials`. Antes, o pod ficava em CrashLoop.
- **Não use `--reuse-values` a partir do 0.6.0 ou anterior instalado com os
  padrões.** O Helm traz de volta os values antigos (endpoint interno e os dois
  Secrets vazios), e o upgrade falha com `agent.ingestorEndpoint
  "aegis-ingestor:50051" needs TLS`. Nada muda no cluster, e os pods atuais
  continuam rodando. Use `--reset-then-reuse-values` (Helm 3.14 ou mais novo)
  ou passe os seus values de novo (`-f` ou `--set`).
- **Ingestor interno: passe o endpoint antes do upgrade.** Quem usava o
  endpoint padrão do 0.6.0 ou anterior (`aegis-ingestor:50051`), com
  `tls.secretName` ou com `apiKey.secretName`, passa a apontar para o endpoint
  público do staging. O agent confia nas raízes públicas além do
  `ca_cert_path`, então aceita o certificado do staging e **passa a mandar a
  telemetria para lá**. No `helm upgrade`, passe
  `--set agent.ingestorEndpoint=aegis-ingestor.<namespace>.svc:50051` e, com
  `apiKey.secretName`, também
  `--set enrollment.endpoint=https://<host>/v1/enroll` do seu ambiente (o
  chart recusa o endpoint interno com o enrollment padrão do staging). Com
  `--reuse-values`, o endpoint interno antigo volta: com `tls.secretName`, o
  agent continua no ingestor interno; com `apiKey.secretName`, o chart recusa
  o par com o enrollment padrão do staging. Prefira
  `--reset-then-reuse-values` com os dois values explícitos.
- Agent anterior ao 0.3.0 com ingestor interno em texto puro não é suportado:
  atualize o agent e use TLS.

### Upgrade do `aegis-agent` para 0.6.0: booleanos só como true ou false

Até o chart 0.5.0, um booleano do agent dado como texto valia como verdadeiro
nos templates, mesmo `"false"`. Com `--set-string agent.privileged=false`, ou
`privileged: "false"` entre aspas num arquivo de values, o agent subia no modo
privilegiado, que é root no nó. O mesmo acontecia com o coletor de logs (grupo
0 e os mounts de logs), `workflows.allowScripts` (scripts e RBAC de Jobs),
`agent.collectors.kubernetes` e `serviceAccount.create` (ClusterRole e token),
`tolerateMasters` e os outros booleanos. Um nulo desligava em silêncio a
NetworkPolicy (`networkPolicy.enabled`) ou a raiz somente leitura
(`containerSecurityContext.readOnlyRootFilesystem`).

A partir do 0.6.0, os booleanos do `values.yaml` do agent só aceitam `true` ou
`false`. Texto (inclusive `"true"`, que funcionava por acaso), número, lista,
mapa e nulo fazem o render falhar com uma mensagem que diz o value, o valor
recebido e o que fazer, por exemplo:

```
agent.privileged must be a boolean (true or false), got "false" (string). ...
agent.privileged is missing or null: set it to true or false; deleting a null line is not enough. ...
```

Exceções:

- `agent.collectors.logs.mountDockerContainers` pode faltar, ou vir nulo
  (`--set ...=null` tira a chave), e então vale `false`.
- `podSecurityContext.runAsNonRoot` pode faltar ou vir nulo, e então vale
  `true` (desde o 0.4.0). Qualquer outro valor que não seja booleano falha.
- Num arquivo de values, `yes`, `no`, `on`, `off`, `y` e `n` sem aspas já são
  booleanos para o YAML que o Helm lê, e passam. Prefira `true` e `false`.

#### Como achar e corrigir

- Veja os values da release com `helm get values <release> -n <namespace>` e
  procure booleanos entre aspas (`"true"`, `"false"`) ou `null`.
- Passe o booleano sem aspas: `--set` em vez de `--set-string`, e `true` ou
  `false` sem aspas no arquivo de values.
- Argo CD: parâmetro do Helm sem `forceString: true`. Terraform
  (`helm_release`): bloco `set` sem `type = "string"`.
- Se a release já tem o texto ou o nulo nos values, mantenha os values dela e
  passe o booleano no mesmo comando (Helm 3.14 ou mais novo):

  ```bash
  helm upgrade <release> <chart> -n <namespace> --reset-then-reuse-values \
    --set agent.privileged=<true ou false>
  ```

  Um `--set` para cada value com erro. **Sem `--reuse-values` ou
  `--reset-then-reuse-values`, o `helm upgrade` descarta os values da release**
  e instala com os padrões do chart: o agent perde, por exemplo, o
  `apiKey.secretName` e o endpoint, e para de enviar dados, mesmo com o
  `--wait` verde. Quem guarda os values num arquivo (GitOps) corrige o arquivo
  e usa `-f` como sempre.
- Para um value nulo, apagar a linha do `null` não basta: a release antiga
  continua sem a chave. Ponha `true` ou `false`.
- Quando o render falha, nada é aplicado no cluster, e os pods atuais
  continuam rodando.
- O `helm lint` não acusa o erro: em modo lint, o Helm só mostra
  `[INFO] Fail: ...` e passa. `helm template`, `helm install` e `helm upgrade`
  falham.

### Coleta de logs no aegis-agent 0.5.0

Em nós com containerd, use `--set agent.collectors.logs.enabled=true`.
O coletor lê os links em `/host/var/log/containers` e acessa os arquivos
em `/var/log/pods`. O chart não cria diretórios de logs no nó.

**Ao atualizar instalações com Docker**, se os links de logs apontarem para
`/var/lib/docker/containers`, acrescente estas opções aos valores da release
para manter a montagem anterior em modo somente leitura.

```yaml
agent:
  collectors:
    logs:
      enabled: true
      mountDockerContainers: true
```

Essa opção exige que o diretório Docker já exista em todos os nós selecionados.
Em clusters mistos, use releases com nomes distintos e `nodeSelector` mutuamente
exclusivos para os dois grupos de nós. O Helm não detecta o runtime por nó.

### Upgrade do `aegis-agent` para 0.4.0: uid dedicado e init `prepare-state`

Até o chart 0.3.8, o modo não privilegiado (`agent.privileged: false`, o
padrão e o que o `get.sh --mode k8s` instala) rodava o agent com uid 65534,
embora o `values.yaml` pedisse 0: o helper do security context trocava o 0
pelo padrão. Com esse uid, o agent não grava nos hostPath que o kubelet cria
como root 0755, e o pod ficava em CrashLoop com "Permission denied".

A partir do 0.4.0, o modo não privilegiado roda com um **uid dedicado (61000),
sem root e sem nenhuma capability**, com a raiz do container somente leitura,
sem escalada de privilégio e com o seccomp padrão do runtime:

- **Por que não root:** root com o `/sys` e o `/proc` do host montados grava
  nos arquivos de cgroup do nó (o mount somente leitura do Kubernetes não é
  recursivo) e lê o `environ` e a raiz de outros processos root sem
  capabilities. Um uid que só o agent usa não é dono de nada disso.
- **Por que sem capability:** os values antigos pediam `SYS_PTRACE`, que lê e
  grava a raiz do host por `/host/proc/<pid>/root`. Em container não root,
  capability não tem efeito. O chart recusa `addCapabilities` e
  `runAsUser: 0` nesse modo.
- **O uid precisa ser exclusivo do agent em cada nó.** Outro processo com o
  mesmo uid leria a memória e os arquivos do agent, e vice-versa. O 61000 fica
  numa faixa que o systemd, as distribuições e as imagens comuns não usam. O
  chart não enxerga os processos do nó: se o 61000 estiver em uso, escolha
  outro em `podSecurityContext` (`runAsUser`, `runAsGroup` e `fsGroup`).
- **O que o agent lê no nó:** os arquivos legíveis por todos em `/proc`
  (inclusive a linha de comando de todos os processos), `/sys` e `/var/log`.
  Com o coletor de logs (`agent.collectors.logs.enabled`), o pod ganha o grupo
  suplementar 0 e lê também os arquivos root:root 0640, que incluem os logs de
  todos os pods do nó e outros logs com esse modo. Sem o coletor de logs, não
  há grupo 0.
- **O que a coleta perde:** a contagem de descritores abertos dos outros
  processos (sai `-1`) e o processo de cada porta em escuta. Quem precisar
  disso usa `agent.privileged: true`, que é **root no nó**, com todas as
  capabilities.

#### O init `prepare-state`

O kubelet cria `/var/lib/aegis-agent` e `/var/lib/aegis-agent-identity` como
root 0755, e o `fsGroup` não vale para hostPath. Antes do agent, o init
`prepare-state` passa os dois diretórios, e tudo o que há dentro, para o uid e
o gid do agent, e fecha o topo de cada um em 0700. Na primeira subida, isso
inclui o que o modo privilegiado tenha gravado como root, e o mesmo acontece
quando o uid muda.

- Roda como root só com `CHOWN` e `DAC_OVERRIDE`, raiz somente leitura, sem
  escalada de privilégio e sem token da ServiceAccount. Monta só os dois
  diretórios de estado. Comando e security context são fixos no template.
- Imagem: `docker.io/library/busybox:1.38.0`, fixada pelo digest do índice
  multi-arch (`stateInit.image`). Para espelhar, copie o índice inteiro e
  mantenha o digest, por exemplo com
  `crane copy docker.io/library/busybox@<digest> <registry>/busybox:1.38.0` ou
  `skopeo copy --all`, e aponte `stateInit.image.repository` para o espelho.
- Se achar nos diretórios de estado um arquivo de outro dono com mais de um
  hardlink, o init não muda o dono dele, falha (`Init:Error`) e lista o
  arquivo no log. Um hardlink assim pode apontar para um arquivo do nó:
  confira e apague o link antes de reiniciar o pod.
- Políticas de admissão que barram container root ou capability adicionada
  precisam de uma exceção para esse init, senão nem ele nem o agent sobem.
- **Limitações:** em nós com SELinux enforcing, ou com o buffer num PVC NFS
  com root squash, o init não consegue mudar o dono, e o pod fica em
  `Init:Error`.
- **Pod Security Admission:** o namespace do agent já precisava do nível
  `privileged` por causa dos hostPath. Isso não muda.

#### Como fazer o upgrade

- Use `helm upgrade` sem `--reuse-values`, passando de novo os seus values
  (`-f` ou `--set`), ou `--reset-then-reuse-values` (Helm 3.14 ou mais novo).
- **Não use `--reuse-values` a partir do 0.3.8 ou anterior.** Ele renderiza só
  com os values do release antigo (uid 0 e `SYS_PTRACE`, sem `stateInit`). Do
  0.3.6 ao 0.3.8, o upgrade falha com "podSecurityContext.runAsUser cannot be
  0 in the non-privileged mode", que aponta o `--reset-then-reuse-values`; nas
  versões anteriores, falha com um erro de template no `rbac.yaml`. Nos dois
  casos nada muda no cluster, e os pods atuais continuam rodando.
- No modo não privilegiado, values próprios também são recusados quando têm
  `runAsUser`, `runAsGroup` ou `fsGroup` 0, `runAsUser` 65534 (o nobody, que é
  também o que um `runAsUser` ausente ou nulo vira) ou `addCapabilities`. Ids
  precisam ser inteiros de 0 a 2147483647, e `runAsNonRoot` precisa ser
  booleano; texto (`--set-string`) é recusado. Values copiados do 0.3.8 (por
  exemplo, fixados num repo de GitOps) precisam trocar os três ids.
- Os nós em que o agent estava em CrashLoop sobem depois do upgrade, fazem o
  enrollment e **passam a contar no limite de hosts do plano**.

O modo privilegiado (`agent.privileged: true`) não muda: sem init, sem grupo
suplementar, root com todas as capabilities.

### Upgrade do `aegis-agent` para 0.3.8: identidade do host persistida

A partir do chart 0.3.8, o diretório onde o agent guarda a identidade do host
que ele gera, `/var/lib/aegis` no container, fica num hostPath do nó:
`/var/lib/aegis-agent-identity`. Antes, em nós sem `/etc/machine-id` visível
no container (`identity.mountHostMachineId: false`, ou um `/etc/machine-id`
vazio no nó), cada restart do container gerava uma identidade nova, e o host
aparecia de novo no servidor.

O caminho fica ao lado de `/var/lib/aegis-agent`, não dentro dele. Se o
cluster restringe hostPath por allowlist (Gatekeeper, Kyverno ou outra
política de admissão):

- Libere as duas entradas exatas, `/var/lib/aegis-agent` e
  `/var/lib/aegis-agent-identity`. Nunca libere um pai comum como
  `/var/lib`: qualquer pod poderia montar o estado do kubelet e do runtime.
- No Gatekeeper (`allowedHostPaths`), as duas entradas precisam de
  `readOnly: false`, porque o agent grava nelas. Uma entrada só com o
  prefixo `/var/lib/aegis-agent` não cobre o caminho novo, porque o
  Gatekeeper compara o prefixo por componente do caminho.
- Sem a liberação, o pod do agent é recusado na admissão: o nó fica sem
  agent e o rollout do DaemonSet para. Confira com
  `kubectl rollout status ds/<daemonset>` e com os eventos do DaemonSet
  (`kubectl describe ds/<daemonset>`). O nome é `<release>-aegis-agent`, ou
  só o nome do release quando ele já contém `aegis-agent`.
- Faça o upgrade com `helm upgrade --wait`, para o Helm esperar o rollout e
  falhar se ele parar.

O que acontece no upgrade:

- **Nós com `/etc/machine-id` montado** (o padrão): nada muda. O diretório
  novo fica vazio.
- **Nós sem machine-id em que um agent anterior à v0.3.0 já rodou:** no
  primeiro início, o agent copia a identidade antiga
  (`/var/lib/aegis-agent/host-id`) para o caminho novo e continua o mesmo
  host.
- **Demais nós sem machine-id:** o primeiro início com o 0.3.8 gera a
  identidade que o nó mantém daí em diante. É a última troca de host. A vaga
  do plano acompanha o agent e não duplica.
- **Com agent 0.3.0 a 0.3.6** (o `appVersion` do chart é 0.3.4): o
  servidor continua com o `host_id` do primeiro enrollment até a renovação do
  certificado, enquanto a telemetria já leva o id novo. Com 0.2.x a
  identidade já ficava no volume do buffer, e nada muda.
- **Com agent 0.3.0 a 0.3.6** (o padrão do chart), um `host-id` trocado por
  symlink, FIFO ou arquivo grande não é recusado. Isso só fecha com a release
  do agent que trouxer a leitura endurecida da identidade (HU287 no
  `dodo_agent`).

Não há passo manual de migração. Copiar arquivos como root para dentro dos
diretórios que o container do agent controla não é seguro: `cp` e `chmod`
seguem um symlink plantado ali e gravariam em outro arquivo do nó.

Os diretórios `/var/lib/aegis-agent-identity` e `/var/lib/aegis-agent` não
devem ir para imagens ou snapshots de nó, nem ser copiados entre nós: nós com
a mesma identidade aparecem como um host só. Apagar
`/var/lib/aegis-agent-identity` faz o nó aparecer como host novo.

#### Troubleshooting da identidade

- **O pod não sobe com "persisted host identity is empty"**, e
  `/var/lib/aegis-agent-identity/host-id` tem 0 bytes no nó: com agent
  0.3.0 a 0.3.6, o arquivo fica vazio quando o disco enche ou o processo morre entre
  a criação do arquivo e a gravação do id. Um arquivo vazio nunca guardou
  identidade. Apague-o (`rm /var/lib/aegis-agent-identity/host-id`) só se
  ele continuar com 0 bytes depois de alguns segundos, ou com o pod do agent
  parado naquele nó: outro release no mesmo nó pode estar no meio da
  gravação. O próximo início gera a identidade, ou migra a antiga, se houver.

## Conventions

- One chart per service (no umbrella chart)
- All charts depend on `_library` for shared helpers
- Values separated by environment (`values-dev.yaml`, `values-qa.yaml`, `values-prod.yaml`)
- No secrets in plain text (use `secretRef`, sealed-secrets, or external-secrets)
- Resource limits defined for every container
- Health checks (liveness + readiness) in every chart
- Network policies are restrictive (deny-all default)
- RBAC with minimum-privilege ServiceAccounts
- Labels follow Kubernetes recommended labels (`app.kubernetes.io/*`)
