# HU314 — Chart do aegis-agent: TLS sempre ligado no upstream, sem caminho de texto puro fora de loopback

## Contexto

| Campo | Valor |
|-------|-------|
| Card | Trello, board Dodo Monitoring: "Chart do aegis-agent sem TLS aponta para upstream em texto puro que o agent recusa" (https://trello.com/c/OYIcoyKp) |
| Track | **Security-Critical** (Gate 1 aprovado em 2026-12-15). Decide se a telemetria do nó do cliente (linhas de comando de processos, logs, inventário) sai cifrada e com o servidor verificado, e por onde a API key chega ao agent |
| Repo | `dodo_helm_charts`, chart `charts/aegis-agent` (publicado em `oci://ghcr.io/oppervisiontech/charts/aegis-agent` a cada merge no `main`) |
| Branch | `fix/HU314-chart-tls-default`, a partir de `origin/main` (`86c888e`, chart 0.5.0, appVersion 0.3.4). O repo não tem `develop` |
| Outros repos | Nenhuma mudança. Lidos como referência: `dodo_agent` `develop` (`e7106b2`: `crates/agent-config/src/loader.rs`, `crates/agent-config/src/lib.rs`, `get.sh`) |
| Origem | Achado B4 da HU290 (card KTlRfPBm), na validação em k3s descartável de 2026-12-10 |
| HU em paralelo | HU313 (card PV9td1eJ) mexe no mesmo chart. Os PRs saem em sequência (Dev Notes, "Rebase com a HU313") |

---

## User Story

**Como** time de plataforma da Oppervision, que distribui o agent para clientes pelo chart publicado (`get.sh --mode k8s` ou `helm install`)
**Quero** que o chart do aegis-agent gere, por padrão, um upstream com TLS e verificação do servidor, e recuse no render qualquer combinação que levaria a texto puro fora de loopback
**Para** que uma instalação sem os dois Secrets não termine com o pod em CrashLoop sem explicação, e que nenhum caminho do chart mande telemetria sem TLS

### Deve
- Padrão do chart igual ao que o `get.sh --mode k8s` instala: endpoint público com TLS, self-enrollment com o Secret `aegis-agent-credentials` e `verify_server: true` (D1, D2).
- Recusar no render, com `fail` e mensagem clara, a combinação sem `tls.secretName` e sem `apiKey.secretName` fora de loopback (D3).
- Nunca ser mais permissivo que o agent: o chart só aceita texto puro onde o agent também aceita (D4; Q3 aprovada no Gate 2).
- Tratar do mesmo jeito, no ConfigMap e no DaemonSet, nomes de Secret nulos ou que não são texto (D5).
- Recusar endpoint com esquema (`https://`) ou sem porta, e `enrollment.endpoint` que não é HTTPS no self-enrollment (D6).
- Upgrade com `--reuse-values` de release instalado com os padrões antigos falha fechado, apontando o `--reset-then-reuse-values` (D7).
- Ajustar `values-staging.yaml` e `values-prod.yaml` do chart (D8).
- Testes helm-unittest e casos novos no `scripts/render-checks.sh` (D10).
- README com a nota de upgrade e a seção de instalação OCI corrigida; chart 0.7.0 (D9, D11; Q5 aprovada no Gate 2, porque a HU313 entra antes com 0.6.0).

### Não faz parte desta HU
- **Mudança no agent.** A recusa do agent (v0.3.0+) fica como está.
- **Mudança no `get.sh`.** Ele já passa endpoint, Secret e enrollment explícitos; o render dele não muda (AC2).
- **Imagem padrão vinda de conta pessoal** (card rBJ7TMo3). A seção de instalação OCI do README só troca registry do chart, Secret e endpoint; `image.repository` fica.
- **Dica `--reuse-values` do `get.sh`** (card yQbqrJcW).
- **Booleanos em texto** (HU313, card PV9td1eJ). O chart não tem value `tls.enabled`; esta HU não cria um (D12).
- **Conferir se `enrollment.endpoint` combina com `agent.ingestorEndpoint`** (o `get.sh` recusa endpoint customizado sem enrollment explícito, `get.sh:212-229`). Uma combinação errada falha fechado na verificação TLS. Pode virar card se o dev quiser.
- **Endpoint de produção.** A produção ainda não existe (ADR pendente). Q4 decidida no Gate 2: `values-prod.yaml` herda o padrão.
- **Regra de egress da NetworkPolicy** (50051 e 443 continuam).

---

## Situação atual (medida em 2026-12-15)

### Chart (`86c888e`: chart 0.5.0, appVersion 0.3.4)
1. **Três modos no ConfigMap** (`templates/configmap.yaml:9-10`): `tls.secretName` preenchido é TLS estático; vazio com `apiKey.secretName` é self-enrollment; os dois vazios desligam o TLS.
2. **Guard atual** (`configmap.yaml:11-18`): sem TLS, só recusa host com ponto que não termina em `.svc` ou `.cluster.local`. Nome curto (`aegis-ingestor`), `*.svc`, `*.cluster.local` e `localhost` passam em texto puro. O host sai de `splitList ":"`, que quebra com IPv6 (`[::1]:50051` vira host `[`).
3. **Bloco TLS** (`configmap.yaml:25-35`): com os dois Secrets vazios sai `enabled: false`, caminhos vazios e `verify_server: false`. `enrollment_endpoint` sai vazio (`:39`).
4. **Padrões** (`values.yaml`):
   - `agent.ingestorEndpoint: "aegis-ingestor:50051"` (`:130`), com comentário dizendo que o `get.sh` usa o endpoint público (`:127-129`);
   - `tls.secretName: ""` (`:148`), `apiKey.secretName: ""` e `secretKey: "api-key"` (`:154-155`);
   - `enrollment.endpoint: "https://api.stg.dodo.oppervision.com.br/v1/enroll"` (`:185`);
   - o comentário de coexistência diz "both empty -> TLS disabled" (`:187-190`).
5. **Render com os padrões** (Helm 3.19): `address: "aegis-ingestor:50051"`, `tls.enabled: false`, `verify_server: false`. Com o agent 0.3.4 (appVersion), o pod entra em CrashLoop com "plaintext upstream is only permitted on loopback".
6. **Render com as flags do `get.sh`** (`agent.ingestorEndpoint=grpc.stg.dodo.oppervision.com.br:443`, `apiKey.secretName=aegis-agent-credentials`, `apiKey.secretKey=api-key`, `enrollment.endpoint=https://api.stg.dodo.oppervision.com.br/v1/enroll`): TLS ligado, certificados em `/var/lib/aegis-agent/certs`, `verify_server: true`. Diff contra o padrão: endpoint, bloco TLS, `enrollment_endpoint`, `checksum/config` e o env `DODO_API_KEY` (`secretKeyRef` em `aegis-agent-credentials`/`api-key`). Nenhum volume muda.
7. **Casos medidos sem Secret:**

   | `agent.ingestorEndpoint` | Hoje |
   |---|---|
   | `aegis-ingestor:50051`, `x.dodo.svc.cluster.local:50051`, `localhost:50051`, `[::1]:50051` | renderiza com `tls.enabled: false` |
   | `10.0.0.5:50051`, `grpc.example.com:443` | `fail` com "is not in-cluster, so TLS is required" |

   Os quatro primeiros, menos `localhost` e `[::1]`, o agent recusa.
8. **Nulos e tipos** (`--set`):
   - `tls.secretName=null`: o ConfigMap usa `ne ... ""` e liga o TLS estático (`/etc/aegis/tls/ca.crt`), mas o DaemonSet usa `if` (`daemonset.yaml:130`, `:236`) e não monta o volume `tls`. O agent não acha os certificados.
   - `apiKey.secretName=null`: o ConfigMap liga o self-enrollment, mas o DaemonSet não injeta `DODO_API_KEY` (`:153`). O enrollment falha.
   - `tls.secretName=true`: erro do Go template ("incompatible types for comparison"). `agent.ingestorEndpoint=null`: erro "wrong type for value".
   - Os dois primeiros falham fechado no agent, mas com erro confuso. Os dois últimos falham no render, sem mensagem útil.
9. **O `fail` aparece no DaemonSet**: `daemonset.yaml:29` inclui o ConfigMap para o `checksum/config`, então todo erro do ConfigMap sai como `daemonset.yaml:29:28`.
10. **`values-staging.yaml` e `values-prod.yaml` do chart**: os dois apontam `aegis-ingestor:50051` sem Secret (`values-staging.yaml:18`, `values-prod.yaml:18`). O staging usa `https://api.staging.oppervision.com.br/v1/enroll` (`:30-31`), host do ambiente antigo; o prod usa `https://api.oppervision.com.br/v1/enroll` (`:25-26`), que não existe. Nenhum deploy usa esses arquivos: o staging vem do `dodo_gitops` (README `:5-13`). Dois casos de teste os renderizam (`host_identity_test.yaml:144-155`, `pod_security_context_test.yaml:47-50`, `:430-433`).

### Agent (`dodo_agent` `develop`, `e7106b2`)
11. **Regra de texto puro** (`crates/agent-config/src/loader.rs:171-181`): loopback é `localhost` (igualdade exata) ou IP literal de loopback (`127.0.0.0/8`, `::1`, com ou sem colchetes). Fora disso, `tls.enabled: false` ou `http://` dá "plaintext upstream is only permitted on loopback". Entrou no `4e03613`, primeira tag `v0.3.0`.
12. **Outras regras do `validate`** (`loader.rs:143-196`):
    - `endpoint.address` com `://` é recusado; precisa ser `host:porta` com porta 1-65535;
    - TLS ligado com `verify_server: false` é recusado (`:182-186`);
    - `enrollment_endpoint` não vazio precisa começar com `https://` (`:187-196`).
13. **Padrão compilado** do enrollment: `https://api.stg.dodo.oppervision.com.br/v1/enroll` (`crates/agent-config/src/lib.rs:97-98`).
14. **`get.sh --mode k8s`**:
    - padrão do endpoint `grpc.stg.dodo.oppervision.com.br:443` e do enrollment `https://api.stg.dodo.oppervision.com.br/v1/enroll` (`get.sh:201-202`, `:1025`);
    - cria o Secret `aegis-agent-credentials` com a chave `api-key` (`:1046-1054`);
    - chama o chart sempre com `agent.ingestorEndpoint`, `apiKey.secretName=aegis-agent-credentials`, `apiKey.secretKey=api-key` e `enrollment.endpoint`; com `DODO_TLS_SECRET`, também `tls.secretName` (`:979-1011`).
    Então o `get.sh` nunca cai no ramo sem TLS.
15. **Rede do pod**: o DaemonSet não usa `hostNetwork` (testado em `security_context_test.yaml:164`, `:245`, `:304`, `:362`, `:411`). Loopback dentro do pod é a rede do próprio pod: nada sai dele.

### CI, publicação e testes
16. **`helm lint` não falha com `fail`.** Medido no Helm 3.19: com o guard disparando nos padrões, o lint registra `[INFO] Fail: ...` e sai 0, também com `--strict`. O lint do CI (`helm-ci.yml:57-65`) e o da publicação (`helm-publish.yml:34-37`) não pegam o erro.
17. **`helm template` falha.** O job `template` (`helm-ci.yml:67-101`) renderiza cada chart nos ambientes dev, qa e prod. Os arquivos `values/values-*.yaml` são de umbrella (chave `aegis-agent:` no topo) e o chart os ignora: o render é o dos padrões (medido: `address: "aegis-ingestor:50051"` com `values/values-dev.yaml`).
18. **O kubesec pula em silêncio.** O scan (`helm-ci.yml:141-156`) roda `helm template` com os padrões, com `2>/dev/null || true`, e só escaneia se o arquivo não estiver vazio. Se os padrões falharem, o agent deixa de ser escaneado sem nenhum aviso.
19. **Publicação**: todo merge no `main` que toca `charts/aegis-agent/**` publica no GHCR (`helm-publish.yml:6-8`). Versão já publicada é pulada em silêncio (`:47-54`).
20. **Testes**: 98 casos em 5 suítes; só 4 definem `apiKey.secretName` ou `tls.secretName` (`host_identity_test.yaml:157-170`, `:281-310`). O caso "renders the default DaemonSet without any value set" fixa o `env` em `NODE_NAME`, `POD_NAME` e `POD_NAMESPACE` (`security_context_test.yaml:370-401`). Não há snapshots (`__snapshot__`) no repo.
21. **Precedente de values antigos**: `tests/values/chart-0.3.8-defaults.yaml` simula o `--reuse-values` da HU293.
22. **README**: a seção "Instalação pública (OCI)" (`README.md:146-159`) ainda mostra Docker Hub, `--version 0.1.0` e só `tls.secretName`, sem endpoint.

---

## Decisões Técnicas

| # | Decisão | Justificativa | Referência |
|---|---------|---------------|------------|
| D1 | **Padrão do endpoint: `grpc.stg.dodo.oppervision.com.br:443`**, o mesmo do `get.sh` e do enrollment padrão do chart e do agent (Q2) | Um `helm install` sem flags passa a gerar a mesma config do `get.sh`. O comentário de `values.yaml:127-129` já dizia que esse é o endpoint de cliente. O padrão interno `aegis-ingestor:50051` não existe no cluster do cliente.<br>Quando a produção existir, a US de produção troca o padrão do `get.sh`, do agent e do chart juntos.<br>**Rejeitada:** manter `aegis-ingestor:50051` com TLS. O cliente não tem esse serviço; o agent faria o enrollment no staging e depois não conectaria | `values.yaml` |
| D2 | **Padrão `apiKey.secretName: aegis-agent-credentials`** (`secretKey: api-key`), o nome que o `get.sh` cria. Mais o `fail` do D3 para quem esvaziar os dois Secrets (Q1) | Com o padrão, `helm lint`, o job `template`, o kubesec e as suítes continuam renderizando os padrões, agora com TLS. Sem o Secret, o pod fica em `CreateContainerConfigError` com "secret aegis-agent-credentials not found": erro claro, nada enviado.<br>O `secretKeyRef` continua obrigatório (sem `optional: true`): sem a chave, o pod não sobe.<br>**Rejeitada:** só `fail` com o padrão vazio. Medido (itens 16-20): o lint passa mesmo assim, mas o job `template` fica vermelho nos três ambientes, o kubesec deixa de escanear o agent em silêncio e 94 dos 98 casos de teste precisariam de `set` só para renderizar. Também quebra o `helm install` sem flags, que deveria funcionar com o Secret criado | `values.yaml`, `security_context_test.yaml` |
| D3 | **Sem material de TLS fora de loopback, `fail`.** Os dois Secrets vazios (ou nulos, D5) com endpoint que não é loopback (D4) param o render. A mensagem cita o endpoint, os dois values, a recusa do agent 0.3.0+ e o `--reset-then-reuse-values`. Não cita nomes de Secret além do padrão, nem valores | Troca o CrashLoop por um erro no `helm install`/`upgrade`, antes de aplicar qualquer coisa. Substitui o guard de "in-cluster" (item 2), que aceitava o que o agent recusa | `templates/_helpers.tpl`, `configmap.yaml` |
| D4 | **Texto puro só em loopback, e nunca mais largo que o agent** (Q3, aprovado no Gate 2). Loopback no chart: `localhost` exato, IPv4 `127.a.b.c` com octetos 0-255, `[::1]` ou `::1`. Qualquer outra forma (por exemplo `[0:0:0:0:0:0:0:1]`, `LOCALHOST`) é recusada, mesmo que o agent aceite | O conjunto do chart fica contido no do agent: o chart nunca gera algo que o agent recusa, e nunca libera algo que ele recusaria.<br>No pod (sem `hostNetwork`, item 15), loopback não sai do pod: nada vaza.<br>Mantém a receita de validação em k3s sem backend usada nas HU290 e HU293 (`localhost:50051`), que as próximas HUs do chart (HU313, R1ZKgh81) vão repetir.<br>**Rejeitada no Gate 2 (Q3):** remover o ramo de texto puro de vez (o template sairia sempre com `tls.enabled: true`, e as validações locais passariam a usar `tls.secretName` com um certificado autoassinado gerado na hora) | `templates/_helpers.tpl` |
| D5 | **Um helper decide o modo** (`aegis-agent.upstream`, retorna `static`, `enroll` ou `loopback`), chamado pelo ConfigMap. Nome de Secret nulo vale como vazio; valor que não é texto (bool, número, lista) dá `fail` com o nome do value. `agent.ingestorEndpoint` nulo ou que não é texto também dá `fail` | Para texto, `ne x ""` (ConfigMap) e `if x` (DaemonSet) concordam; para nulo, não (item 8). Tratando nulo como vazio e recusando os outros tipos, os dois arquivos ficam coerentes **sem mexer no `daemonset.yaml`**, que a HU313 também altera. O ConfigMap é sempre renderizado (e incluído pelo `checksum/config`), então o `fail` vale para o pod inteiro | `templates/_helpers.tpl`, `configmap.yaml` |
| D6 | **Formato do endpoint e do enrollment, conferidos no render:**<br>- `agent.ingestorEndpoint` vazio, com `://` ou sem `:porta` numérica (1-65535) no fim: `fail`;<br>- host tirado com o último `:` (IPv6 entre colchetes funciona);<br>- no modo `enroll`, `enrollment.endpoint` precisa começar com `https://`, senão `fail` | São regras que o agent já aplica (item 12). No chart, viram erro no install em vez de CrashLoop. O parse atual por `splitList ":"` (item 2) estava errado para IPv6.<br>**Rejeitada:** copiar toda a validação do agent (por exemplo `@` e espaços). O agent continua sendo a barreira final; o chart só pega o que afeta o modo TLS | `templates/_helpers.tpl` |
| D7 | **Upgrade, por caminho:**<br>- `get.sh`, qualquer modo: values explícitos, render igual (AC2);<br>- `helm upgrade` sem flags de release instalado com os padrões: pega os padrões novos e pede o Secret (antes: CrashLoop);<br>- `--reuse-values` de release com os padrões antigos: os padrões do 0.5.0 voltam (o Helm 3 junta os values do chart antigo e apaga os do novo, HU293 D8), o D3 dispara e nada é aplicado;<br>- quem usava ingestor interno com `tls.secretName` e o endpoint padrão: o endpoint passa a ser o público. A verificação TLS falha contra a CA privada e nada é enviado, mas o agent para de falar com o ingestor interno. O README pede `agent.ingestorEndpoint` explícito nesse caso | Nenhum caminho de upgrade gera texto puro. O único que muda o destino (o último) falha fechado e fica documentado. Nenhum value novo é criado, então o `--reuse-values` não cai em nil pointer | README, `tests/values/chart-0.5.0-defaults.yaml` (novo) |
| D8 | **`values-staging.yaml`:** tirar `agent.ingestorEndpoint` e `enrollment.endpoint`, que passam a vir do padrão (staging atual). **`values-prod.yaml`:** tirar os dois também e dizer no cabeçalho que a produção ainda não existe e que o agent aponta para o staging até a US de produção (Q4, aprovado no Gate 2) | Nenhum deploy usa esses arquivos (item 10), mas os testes os renderizam e eles servem de exemplo. Os dois apontavam para texto puro e para hosts que não existem.<br>No prod, um par endpoint/enrollment trocado (um de produção, outro de staging) faria o enrollment numa CA e a conexão em outra.<br>**Rejeitada no Gate 2 (Q4):** pôr os hosts da proposta de produção, comentados como "proposta, ADR pendente" | `values-staging.yaml`, `values-prod.yaml` |
| D9 | **Documentação:** comentários de `values.yaml` (endpoint, `tls`, `apiKey`, coexistência sem "TLS disabled"); README com "Upgrade do `aegis-agent` para 0.7.0" (os caminhos do D7, criar o Secret antes do `helm install`, `--reset-then-reuse-values`, ingestor interno) e a seção OCI com GHCR, Secret e endpoint | O operador precisa saber, antes do upgrade, que o padrão passou a exigir o Secret. A seção OCI atual leva a uma instalação que não conecta (item 22) | `values.yaml`, `README.md` |
| D10 | **Testes:**<br>- suíte nova `tests/upstream_tls_test.yaml` (AC1, AC3-AC7, SAC1-SAC4);<br>- `tests/values/chart-0.5.0-defaults.yaml` com os padrões antigos de upstream (AC5);<br>- `security_context_test.yaml:370-401`: o `env` do DaemonSet padrão ganha `DODO_API_KEY`;<br>- `scripts/render-checks.sh`: os nulos e tipos vindos de `--set` (helm-unittest apaga chaves nulas e só entrega float64), e a matriz do SAC1 com o Helm de verdade | Mesmo padrão da HU293 (D11 dela). O render-checks já roda no job `unittest` e no `make test` | `tests/`, `scripts/render-checks.sh` |
| D11 | **Chart → 0.7.0, `appVersion` igual** (Q5, aprovado no Gate 2) | O padrão muda de destino e passa a exigir um Secret; texto puro interno deixa de renderizar. Antes da 1.0, mudança que exige ação sobe o minor (HU293 D12). A HU313 entra antes com 0.6.0 (que ainda tem os padrões sem TLS), então esta vai para 0.7.0 e as mensagens e o README citam "0.6.0 or older" (Dev Notes). Agent anterior ao 0.3.0 com ingestor interno em texto puro não é suportado (Gate 2) | `Chart.yaml` |
| D12 | **Sem value `tls.enabled` e sem dependência da HU313** | O TLS no chart deriva só dos Secrets e do endpoint. Um booleano novo seria mais um jeito de desligar o TLS e mais um booleano em texto para a HU313 validar | — |
| D13 | **`helm-ci.yml` e `helm-publish.yml` não mudam** | Com o D2, os padrões renderizam. O lint que ignora `fail` (item 16) e o kubesec que pula em silêncio (item 18) são fraquezas do CI, mas não desta HU: ficam como observação para o Gate 2 | — |

---

## Threat Assessment (STRIDE)

| Ameaça | Cenário | Risco | Mitigação |
|---|---|---|---|
| **S**poofing | Sem TLS, qualquer um no caminho se passa pelo ingestor e recebe a telemetria | Alto (hoje o agent recusa, mas o chart ainda gera) | TLS em todo endpoint que não é loopback (D3); `verify_server: true` fixo no template (SAC2) |
| **S**poofing | Loopback mais largo no chart que no agent, ou um host como `127.0.0.1.example.com` aceito como loopback | Médio | Lista fechada e ancorada, contida na do agent (D4, SAC3) |
| **T**ampering | Telemetria alterada no caminho | Alto sem TLS | Mesmo do primeiro S |
| **T**ampering | `--set x=null` deixando ConfigMap e DaemonSet em modos diferentes | Baixo (falha fechada, erro confuso) | Um helper decide o modo; nulo vale vazio; outros tipos `fail` (D5, AC6) |
| **R**epudiation | Instalação falha sem dizer por quê; ninguém sabe quem desligou o TLS | Baixo | `fail` com mensagem no `helm install`/`upgrade`; o histórico do release guarda os values |
| **I**nformation disclosure | Linhas de comando, logs e inventário do nó em texto puro na rede do cliente ou na internet | Alto | D3, D4; SAC1 testa a matriz endpoint × Secrets |
| **I**nformation disclosure | API key enviada por `http://` no enrollment | Médio (o agent já recusa) | D6: `fail` no render; a key só entra por `secretKeyRef` (SAC5) |
| **I**nformation disclosure | Release com ingestor interno passa a mirar o endpoint público no upgrade (D7) | Baixo | A verificação TLS contra a CA privada falha antes de o cliente mandar o certificado e os dados; README avisa |
| **I**nformation disclosure | Mensagem de erro imprimindo valores sensíveis | Baixo | Mensagens citam só nomes de values e o endpoint, que não é segredo (SAC5) |
| **D**enial of service | Padrão que não sobe (CrashLoop atual) ou guard que bloqueia a instalação do `get.sh` | Médio | D1, D2; AC2 prova que o render do `get.sh` não muda |
| **D**enial of service | Upgrade com `--reuse-values` falhando | Baixo (falha fechada, nada aplicado) | Mensagem com `--reset-then-reuse-values` (D7, AC5) |
| **E**levation of privilege | Loopback alcançar serviços do nó | Baixo | O pod não usa `hostNetwork` (SAC4). Nenhum privilégio, volume ou capability muda |

---

## Acceptance Criteria

### AC1 — Padrão com TLS
- **DADO** o chart sem nenhum value
- **QUANDO** renderizo
- **ENTÃO** o `agent.yaml` tem `address: "grpc.stg.dodo.oppervision.com.br:443"`, `tls.enabled: true`, os três caminhos em `/var/lib/aegis-agent/certs` (`ca.pem`, `agent.pem`, `agent-key.pem`), `verify_server: true` e `enrollment_endpoint: "https://api.stg.dodo.oppervision.com.br/v1/enroll"`
- **E** o container tem `DODO_API_KEY` por `secretKeyRef` em `aegis-agent-credentials`/`api-key`, sem `optional`.

### AC2 — O render do `get.sh` não muda
- **DADO** as flags que o `get.sh --mode k8s` passa (item 14), com e sem `tls.secretName`
- **QUANDO** renderizo no `main` (`86c888e`) e na branch
- **ENTÃO** o diff do ConfigMap e do DaemonSet é vazio, fora o rótulo de versão do chart.

### AC3 — Sem TLS fora de loopback falha
- **DADO** `apiKey.secretName: ""` e `tls.secretName: ""`
- **QUANDO** o endpoint é `aegis-ingestor:50051`, `aegis-ingestor.dodo.svc:50051`, `aegis-ingestor.dodo.svc.cluster.local:50051`, `10.0.0.5:50051`, `grpc.example.com:443`, `0.0.0.0:50051` ou `[::]:50051`
- **ENTÃO** o render falha com a mensagem do D3, que cita o endpoint, `apiKey.secretName`, `tls.secretName` e `--reset-then-reuse-values`.

### AC4 — Loopback (D4, Q3 aprovada)
- **DADO** os dois Secrets vazios
- **QUANDO** o endpoint é `localhost:50051`, `127.0.0.1:50051`, `127.5.6.7:50051` ou `[::1]:50051`
- **ENTÃO** renderiza com `tls.enabled: false`, caminhos vazios, `verify_server: true` e `enrollment_endpoint: ""`
- **E** sem `DODO_API_KEY` no container.

### AC5 — `--reuse-values` de um release com os padrões antigos
- **DADO** `tests/values/chart-0.5.0-defaults.yaml` (`agent.ingestorEndpoint: aegis-ingestor:50051`, `apiKey.secretName: ""`, `tls.secretName: ""`)
- **QUANDO** renderizo
- **ENTÃO** falha com a mensagem do D3, citando `--reset-then-reuse-values`.

### AC6 — Nulos e tipos
- **DADO** `--set tls.secretName=null` ou `--set apiKey.secretName=null`
- **QUANDO** renderizo
- **ENTÃO** o nulo vale como vazio: com o outro Secret preenchido, o modo é o dele, e ConfigMap e DaemonSet concordam (volume `tls` só com TLS estático, `DODO_API_KEY` só com self-enrollment); com os dois vazios e endpoint padrão, falha como no AC3.
- **DADO** `tls.secretName`, `apiKey.secretName` ou `agent.ingestorEndpoint` como bool, número ou lista, ou o endpoint nulo
- **QUANDO** renderizo
- **ENTÃO** falha com mensagem que cita o nome do value.

### AC7 — Formato
- **QUANDO** o endpoint é vazio, `https://grpc.example.com:443`, `grpc.example.com`, `grpc.example.com:0` ou `grpc.example.com:70000`
- **ENTÃO** o render falha com mensagem de `host:port`.
- **QUANDO** o modo é self-enrollment e `enrollment.endpoint` é `http://...` ou vazio
- **ENTÃO** o render falha pedindo HTTPS.
- **QUANDO** o modo é TLS estático
- **ENTÃO** `enrollment.endpoint` não é conferido e `enrollment_endpoint` sai vazio, como hoje.

### AC8 — CI e publicação
- **DADO** a branch
- **QUANDO** rodo `helm lint charts/aegis-agent`, o loop do job `template` (dev, qa e prod), `helm template` com os padrões (o que o kubesec escaneia) e `scripts/render-checks.sh`
- **ENTÃO** todos passam, e o render padrão não é vazio.

### AC9 — Values por ambiente
- **DADO** `values-staging.yaml` e `values-prod.yaml`
- **QUANDO** renderizo com cada um
- **ENTÃO** sai TLS com `verify_server: true`, e os testes de identidade e de security context que os usam continuam passando.

### AC10 — Documentação
- **ENTÃO** `values.yaml` não diz mais que os dois Secrets vazios desligam o TLS, explica o padrão do Secret e o loopback (ou a ausência dele);
- **E** o README tem a seção de upgrade para 0.7.0 com os quatro caminhos do D7 e a seção OCI com GHCR, criação do Secret e endpoint.

### AC11 — Escopo
- **ENTÃO** o chart vai para 0.7.0 com `appVersion` igual, e nenhum outro chart nem o `_library` muda.

### AC12 — k3s local (validado em 2026-12-16)
- **DADO** um k3s descartável sem backend
- **QUANDO** instalo o chart sem values
- **ENTÃO** o pod fica em `CreateContainerConfigError` citando o Secret `aegis-agent-credentials`, sem CrashLoop do agent
- **QUANDO** instalo com os dois Secrets vazios e `localhost:50051` (D4)
- **ENTÃO** o agent sobe sem "plaintext upstream"
- **QUANDO** faço upgrade de um release 0.5.0 padrão com `--reuse-values`
- **ENTÃO** o Helm falha com a mensagem do D3 e a revisão do release não muda.

---

## Security Acceptance Criteria

### SAC1 — Nenhum render gera texto puro fora de loopback
- **DADO** a matriz de endpoints (AC3, AC4 e os quase-loopback do SAC3) × combinações de Secrets (nenhum, vazio, nulo, só `tls`, só `apiKey`, os dois)
- **QUANDO** renderizo cada combinação (helm-unittest e render-checks)
- **ENTÃO** cada uma ou falha, ou sai com `tls.enabled: true` e `verify_server: true`, ou o endpoint é loopback (D4).

### SAC2 — Verificação do servidor sempre ligada
- **ENTÃO** `verify_server` é literal `true` no template, em todo modo, e nenhum value o altera.

### SAC3 — Loopback do chart contido no do agent
- **QUANDO** o endpoint é `127.0.0.1.example.com:50051`, `localhost.example.com:50051`, `localhost.:50051`, `LOCALHOST:50051`, `127.256.0.1:50051`, `0.0.0.0:50051`, `[::]:50051` ou `[0:0:0:0:0:0:0:1]:50051`, sem Secrets
- **ENTÃO** o render falha.

### SAC4 — Loopback não alcança o nó
- **ENTÃO** `hostNetwork` continua ausente em todos os modos (testes existentes de `security_context_test.yaml` continuam passando).

### SAC5 — API key só por Secret, nada sensível nas mensagens
- **ENTÃO** `DODO_API_KEY` só aparece como `secretKeyRef`, e nenhuma mensagem de `fail` interpola valores além do endpoint e do tipo do value.

### SAC6 — Upgrade falha fechado
- **ENTÃO** o AC5 e o AC12 (`--reuse-values`) mostram que nenhum manifesto é aplicado quando o guard dispara.

---

## Tasks

1. **RED** (AC1, AC3-AC7, SAC1-SAC3). Commit `test(HU314): ...`:
   - `tests/upstream_tls_test.yaml` (nova) e `tests/values/chart-0.5.0-defaults.yaml` (novo);
   - caso padrão de `security_context_test.yaml:370-401` com `DODO_API_KEY`;
   - casos novos em `scripts/render-checks.sh` (nulos, tipos de `--set`, matriz do SAC1);
   - confirmar que falham no código atual.
2. **GREEN, helper** (D3-D6): `aegis-agent.upstream` em `templates/_helpers.tpl`; `configmap.yaml` usa o modo dele e sai sempre com `verify_server: true`; o guard antigo (`configmap.yaml:11-18`) sai. Commit `fix(HU314): ...`.
3. **GREEN, padrões** (D1, D2, D8): `values.yaml`, `values-staging.yaml`, `values-prod.yaml` e comentários. Commit `fix(HU314): ...`.
4. **Docs e versão** (D9, D11): README e `Chart.yaml`. Commit `docs(HU314): ...` e `chore(HU314): ...`.
5. **Validação local** (AC2, AC8, AC9, AC11): ver "Validação".
6. **k3s local** (AC12): feito em 2026-12-16, por agente AI a pedido do dev. Resultado em "Resultado do AC12 no k3s local".

---

## Arquivos Envolvidos

- `charts/aegis-agent/templates/_helpers.tpl` (helper novo, no fim do arquivo)
- `charts/aegis-agent/templates/configmap.yaml`
- `charts/aegis-agent/values.yaml`
- `charts/aegis-agent/values-staging.yaml`
- `charts/aegis-agent/values-prod.yaml`
- `charts/aegis-agent/Chart.yaml`
- `charts/aegis-agent/tests/upstream_tls_test.yaml` (novo)
- `charts/aegis-agent/tests/values/chart-0.5.0-defaults.yaml` (novo)
- `charts/aegis-agent/tests/security_context_test.yaml` (só o caso padrão)
- `scripts/render-checks.sh`
- `README.md`
- `docs/stories/HU314-story.md`

Não mudam: `templates/daemonset.yaml` (D5), `networkpolicy.yaml`, `.github/workflows/*` (D13), `charts/_library`, os outros charts, `dodo_agent`.

---

## Dev Notes

### Padrões a seguir
- **Guards com `fail` e mensagem em inglês**, como `aegis-agent.nonPrivilegedGuards` (`templates/_helpers.tpl:17-35`): diga o que está errado e o que fazer.
- **Tipo antes de comparar**: `kindIs "string"` e `kindIs "invalid"` (nulo), como o guard de `mountDockerContainers` (`daemonset.yaml:1-4`). Nunca `default`, que troca vazio e nulo sem avisar (#47).
- **Host e porta**: `regexFind ":[0-9]+$"` para a porta e o resto para o host; tire `[` e `]` só para comparar. Loopback com `regexMatch` ancorado (`^127\.(25[0-5]|2[0-4][0-9]|1[0-9][0-9]|[1-9]?[0-9])(\.(...)){3}$`), `eq $host "localhost"` e `has $host (list "::1")`.
- **Chamada do helper**: `{{- $mode := include "aegis-agent.upstream" . }}` no topo do `agent.yaml`, no lugar das linhas 9-18.
- **Testes de falha**: `failedTemplate` com `errorPattern` (`pod_security_context_test.yaml:124-147`). Values antigos em arquivo, como `tests/values/chart-0.3.8-defaults.yaml`.
- **render-checks**: `expect_fail` e `expect_render` (`scripts/render-checks.sh:39-71`). Os nulos vão aqui, porque o helm-unittest apaga chaves nulas.
- **Mensagem do D3, base:** `agent.ingestorEndpoint "<x>" needs TLS: set apiKey.secretName (self-enrollment; the default is aegis-agent-credentials) or tls.secretName. The agent (0.3.0 or newer) refuses plaintext outside loopback. Upgrading with --reuse-values from chart 0.6.0 or older brings back the old empty defaults: use --reset-then-reuse-values (Helm 3.14+).`

### NÃO fazer (anti-patterns)
- NÃO criar value `tls.enabled`, `tls.insecure`, `verifyServer` ou parecido (D12, SAC2).
- NÃO aceitar como loopback nada fora da lista do D4: nada de `contains "localhost"`, prefixo `127.` sem âncora ou nomes `.svc`.
- NÃO pôr `optional: true` no `secretKeyRef` da API key.
- NÃO mexer no `daemonset.yaml`: a coerência vem do D5. Se for inevitável, avise antes (conflito com a HU313).
- NÃO mudar o CI para esconder falha de render (D13).
- NÃO pôr hosts de produção que ainda não existem (Q4: o prod herda o padrão).
- NÃO imprimir na mensagem de erro o conteúdo de values além do endpoint.

### Rebase com a HU313 (card PV9td1eJ)
- **Arquivos que devem conflitar:** `Chart.yaml` (`version`), `README.md` (seções de upgrade), `templates/_helpers.tpl` (os dois acrescentam no fim), `scripts/render-checks.sh` (os dois acrescentam casos), `tests/security_context_test.yaml` (caso do DaemonSet padrão) e, se a HU313 mexer nos booleanos dos coletores, `configmap.yaml`. Não há snapshots no repo (item 20).
- **Como rebasear:** `git fetch origin && git rebase origin/main`. Em `_helpers.tpl` e `render-checks.sh`, manter os dois blocos. No README, uma seção por versão. No caso padrão do `security_context_test.yaml`, juntar as duas mudanças. Rodar de novo todas as suítes e o render-checks.
- **Versão:** a publicação roda a cada merge no `main` e pula versão já publicada (item 19). A HU313 entra antes com 0.6.0, então esta vai para 0.7.0 (Gate 2, Q5), e o README e as mensagens citam "0.6.0 or older" no D3, porque o 0.6.0 da HU313 ainda terá os padrões sem TLS. Se a ordem dos merges mudar, a versão e o texto voltam a ser conferidos no rebase. Nunca reaproveitar uma versão já publicada: o merge passaria sem publicar nada.
- **Schema:** se a HU313 trouxer `values.schema.json`, `apiKey.secretName`, `tls.secretName` e `agent.ingestorEndpoint` entram como `string` aceitando `null`, ou o D5 deixa de valer para nulos. Ajustar os testes do AC6.
- **Booleanos:** esta HU não cria nem lê booleano novo (D12). Não depende do helper da HU313.

---

## Validação

### Local (implementador)
1. `helm dependency build --skip-refresh charts/aegis-agent`.
2. `helm lint charts/aegis-agent`, também com `-f values-staging.yaml` e `-f values-prod.yaml`.
3. O loop do job `template` do `helm-ci.yml` para dev, qa e prod; conferir saída não vazia.
4. `helm template t charts/aegis-agent > /tmp/x.yaml` com os padrões: não vazio (kubesec).
5. `scripts/render-checks.sh`.
6. `helm unittest charts/aegis-agent`, se o plugin já estiver instalado; senão, fica para o CI (não instalar plugin nesta máquina).
7. AC2: render do `main` (`86c888e`) e da branch com as flags do `get.sh`, nos dois modos, e `diff`.
8. AC11: `git diff --stat origin/main` só com os arquivos da lista.

### k3s local
- AC12, com cluster descartável e sem backend. Sem API key real: o padrão não deve fazer enrollment de verdade no staging.
- **Roteiro** (a partir da raiz do repo, na branch; namespace `aegis-agent`):
  1. **Padrão sem Secret:** `helm install a charts/aegis-agent -n aegis-agent --create-namespace`. Esperado: `kubectl -n aegis-agent get pods` em `CreateContainerConfigError`, e `kubectl -n aegis-agent describe pod` com `secret "aegis-agent-credentials" not found`. Sem CrashLoop e sem log do agent (o container nem sobe).
  2. **Loopback sem Secret:** `helm upgrade a charts/aegis-agent -n aegis-agent --set apiKey.secretName= --set agent.ingestorEndpoint=localhost:50051`. Esperado: `kubectl -n aegis-agent get cm a-aegis-agent -o yaml` com `enabled: false` e `verify_server: true`; os logs do agent sem "plaintext upstream" (erros de conexão em `localhost:50051` são esperados, não há backend). `helm uninstall a -n aegis-agent` no fim.
  3. **`--reuse-values` de um release 0.5.0 padrão:** extraia o chart do `main` antigo (`git archive 86c888e charts | tar -x -C <dir>` e `helm dependency build --skip-refresh <dir>/charts/aegis-agent`) e instale com os padrões: `helm install a <dir>/charts/aegis-agent -n aegis-agent` (o pod entra em CrashLoop com "plaintext upstream", que é o bug). Depois `helm upgrade a charts/aegis-agent -n aegis-agent --reuse-values`. Esperado: o Helm falha com `agent.ingestorEndpoint "aegis-ingestor:50051" needs TLS ... --reset-then-reuse-values`, e `helm history a -n aegis-agent` continua com uma revisão só (SAC6).
  4. **Opcional:** `helm upgrade a charts/aegis-agent -n aegis-agent --reset-then-reuse-values`. Esperado: revisão 2, pod em `CreateContainerConfigError` pelo Secret, como no passo 1.
  5. Apagar o cluster.
- **Num Mac arm64** (Docker Desktop), o roteiro acima não funciona sem estes ajustes. Eles são só do ambiente, o chart não muda:
  - **Imagem:** o agent só é publicado para amd64. Reembalar o mesmo conteúdo como arm64 (`FROM scratch` com `COPY --from`), importar no containerd do k3s e marcar com o nome que o chart usa (`ctr images tag`). Assim o passo 1 roda sem nenhum value.
  - **`/etc/machine-id`:** o container do k3s não tem esse arquivo, e o chart o monta com `hostPath` `type: File`. Criar um no nó antes do passo 1; sem ele, o pod para na montagem e não chega ao erro do Secret.
  - **`/tmp` gravável:** o Rosetta precisa dele, e o root filesystem do agent é read-only. Nos passos em que o agent roda (2 e a instalação do 0.5.0 no 3), usar um `--post-renderer` que acrescenta um `emptyDir` em `/tmp` só no container `agent` (o mesmo desvio da HU293).
- **Contexto:** usar kubeconfig próprio e `--kube-context` explícito em todo `helm` e `kubectl`, nunca o contexto padrão da máquina.

### Staging
- Nada. O staging não usa este chart (o DaemonSet do agent vem do `dodo_gitops`).

---

## Perguntas para o Gate 2

> **Gate 2 aprovado em 2026-12-15 com as recomendações.** Decisão de cada pergunta no fim dela.

1. **`fail` só, ou padrão `apiKey.secretName: aegis-agent-credentials` mais `fail` para quem esvaziar?** Recomendo o padrão mais `fail` (D2, D3). Só `fail` deixa o job `template` vermelho, faz o kubesec pular o agent sem aviso e obriga 94 dos 98 testes a definirem Secret; o `helm lint` nem pega (item 16). **Decisão:** padrão `aegis-agent-credentials` mais `fail` só quando os dois Secrets estão vazios fora de loopback.
2. **Padrão do endpoint `grpc.stg.dodo.oppervision.com.br:443`?** Recomendo sim (D1): é o do `get.sh` e casa com o enrollment padrão do chart e do agent. Na produção, a US de produção troca os três juntos. **Decisão:** sim, igual ao do `get.sh`; os padrões mudam juntos na US de produção.
3. **Texto puro em loopback: manter só loopback (igual ao agent, D4) ou remover o ramo?** Recomendo manter só loopback, com a lista contida na do agent: não sai do pod e preserva a receita de validação local das HU290/HU293. Se preferir zero texto puro no template, as validações passam a usar `tls.secretName` com certificado autoassinado. **Decisão:** texto puro só em loopback, com a lista nunca mais larga que a do agent.
4. **`values-prod.yaml`:** herdar o padrão (staging) com comentário, ou pôr os hosts da proposta de produção? Recomendo herdar (D8) até o ADR de produção ser aprovado. **Decisão:** herda o padrão até o ADR de produção ser aprovado.
5. **Versão 0.6.0, minor?** Recomendo sim (D11). Quem roda agent antigo (< 0.3.0) com ingestor interno em texto puro perde esse caminho: confirmar que isso não é suportado. **Decisão:** sobe o minor. Como a HU313 entra antes com 0.6.0, esta usa **0.7.0** e as mensagens citam "0.6.0 or older". Agent anterior ao 0.3.0 com ingestor interno em texto puro não é suportado.
6. **Checagens de formato e tipo (D5, D6) nesta HU?** Recomendo sim: usam o mesmo helper e fecham os casos do item 8. **Decisão:** entram nesta HU.
7. **Observação, sem decisão nesta HU:** `helm lint` ignora `fail` e o kubesec do CI pula charts que não renderizam (itens 16 e 18). Vale um card de CI? **Decisão:** card de CI criado (zhoP6cXS), fora desta HU.

---

## Resultado da implementação (2026-12-15, até o Gate 3)

Branch `fix/HU314-chart-tls-default`, sobre `gh/main` `86c888e` (conferido antes de começar: não andou, sem rebase). Nada foi publicado: sem push, sem PR.

### Commits
- `f47c154` docs(HU314): Gate 2 aprovado com as recomendações
- `4718b9f` test(HU314): upstream com TLS por padrão e sem texto puro fora de loopback (RED)
- `ecf0f55` fix(HU314): helper aegis-agent.upstream decide o modo TLS e recusa texto puro fora de loopback
- `e48c140` fix(HU314): padrão do aegis-agent com TLS e self-enrollment, igual ao get.sh
- `dd886bb` docs(HU314): upgrade do aegis-agent para 0.7.0 e instalação OCI pelo GHCR
- `9ee868d` chore(HU314): aegis-agent 0.7.0
- este commit: docs(HU314) com este resultado

### Testes
- **RED** (`4718b9f` sobre os templates do `main`): `helm unittest charts/aegis-agent` com 58 falhas na suíte nova e o caso padrão do `security_context_test.yaml`; passavam só os 5 casos que fixam o que não pode mudar (flags do `get.sh` e TLS estático). `scripts/render-checks.sh` com 140 falhas, entre elas a matriz pegando o bug do item 8 (com `tls.secretName=null`, ConfigMap em TLS estático sem o volume `tls` no DaemonSet).
- **GREEN:** `helm unittest charts/aegis-agent`: **160/160** em 6 suítes (98 antigos + 62 da `upstream_tls_test.yaml`). `scripts/render-checks.sh`: **199 ok** (15 antigos + 8 de nulos, tipos e SAC5 + 176 da matriz do SAC1: 22 endpoints x 8 combinações de Secrets). `make test`: verde.
- **Lint:** `helm lint charts/aegis-agent` e `--strict`, também com `-f values-staging.yaml` e `-f values-prod.yaml`: 0 falhas (só o INFO de ícone). `yamllint -c .yamllint.yml charts/ values/`: 0 erros. `shellcheck scripts/render-checks.sh`: limpo.
- **Validação local (AC8):** loop do job `template` em dev, qa e prod: renderiza, 13563 bytes, `address: "grpc.stg.dodo.oppervision.com.br:443"`. `helm template` com os padrões (entrada do kubesec): não vazio, TLS ligado. O kubesec não está instalado aqui: fica para o CI.
- **AC2:** render do `main` (`86c888e`) e da branch com as flags do `get.sh`, com e sem `tls.secretName`, só de `configmap.yaml` e `daemonset.yaml`: o diff é o rótulo `helm.sh/chart` e o `checksum/config`. Com o `Chart.yaml` do `main` trocado para 0.7.0 numa cópia, o `checksum/config` fica igual e sobra só `aegisops.io/deploy-timestamp`, que muda a cada render (não é desta HU).
- **AC11:** `git diff --stat gh/main..HEAD` só com os arquivos de "Arquivos Envolvidos"; `daemonset.yaml`, workflows, `_library` e outros charts intactos.

### Mutações de controle (todas mortas; nenhuma commitada)
- M1 regex de 127.x sem a âncora final: 2 casos do unittest e 8 render checks falham.
- M2 loopback por `contains "localhost"`: 4 e 12.
- M3 sem o `fail` do D3: 21 e 69.
- M4 nulo não vira vazio: 67 render checks (o helm-unittest não entrega nulo, como previsto no D10).
- M5 sem a checagem de tipo dos Secrets: 5 e 3.
- M6 `verify_server` dependendo do modo: 6 e 20.
- M7 sem exigir `https://` no enrollment: 5 e 2.
- M8 sem a faixa de porta 1-65535: 2 casos do unittest.
- M9 aceitando esquema no endpoint: 1 caso do unittest.
- M10 padrão de `apiKey.secretName` vazio: 102 falhas e 61 erros no unittest, 31 render checks.
- M11 octeto frouxo (`[0-9]{1,3}`): 2 e 8.
- M12 colchetes tirados antes de comparar (`[localhost]` viraria loopback): 1 e 4.
- M13 tipo do endpoint não conferido: 3 e 1.

### ACs e SACs
- AC1: "renders TLS with self-enrollment and the public endpoint by default" (com o elemento exato do `env`, sem `optional`) e o caso padrão do `security_context_test.yaml`.
- AC2: validação acima, mais os 2 casos "with the get.sh flags".
- AC3: 7 casos "refuses ... without a TLS Secret" e a matriz.
- AC4: 5 casos "renders plaintext for ..." (`localhost`, `127.0.0.1`, `127.5.6.7`, `[::1]`, `::1`), com `verify_server: true`, `enrollment_endpoint: ""`, sem `DODO_API_KEY` e sem volume `tls`.
- AC5: "refuses the upstream values of chart 0.5.0 ...".
- AC6: 8 casos de tipo no unittest; nulos, int64 e bool de `--set` no render-checks; a matriz confere que ConfigMap e DaemonSet concordam no modo.
- AC7: 10 casos de formato e 5 de enrollment; TLS estático e loopback ignoram o enrollment.
- AC8, AC11: validação acima. AC9: "renders TLS with the staging/prod values" e as suítes de identidade e security context que usam esses arquivos.
- AC10: `values.yaml` e README (`dd886bb`). AC12: roteiro em "k3s local", resultado em "Resultado do AC12 no k3s local".
- SAC1: matriz do render-checks. SAC2: `verify_server: true` literal; casos "keeps verify_server ... look-alike" (`tls.enabled`, `tls.verifyServer`, `tls.verify_server`, `tls.insecure`, `verifyServer` não mudam nada). SAC3: 14 casos no unittest e os quase-loopback da matriz. SAC4: `notExists hostNetwork` nos casos de loopback, mais os testes antigos. SAC5: `DODO_API_KEY` só como `secretKeyRef` (AC1) e 2 render checks que conferem que o erro não imprime um nome de Secret nem o userinfo de uma URL. SAC6: AC5 no render; o `helm upgrade` de verdade fica no AC12.

### Desvios e detalhes
- **Casos de `failedTemplate` usam `templates/daemonset.yaml`.** O Helm atribui o `fail` do ConfigMap ao `daemonset.yaml:29` (item 9), e o helm-unittest não vê falha no `configmap.yaml`. O commit RED foi corrigido localmente uma vez (antes do GREEN) por isso.
- **`[0:0:0:0:0:0:0:1]:50051` só no render-checks.** O render falha certo, mas o helm-unittest não liga ao template uma mensagem de erro com `:0:0`. O caso está na matriz do SAC1.
- **O comentário renderizado do `agent.yaml` não mudou** ("neither set -> TLS disabled"), para o AC2 sair sem diff. Continua verdadeiro (sem Secret, só renderiza em loopback), e a explicação nova está num comentário de template, que não renderiza.
- **Loopback mais estrito que o agent, como pede o D4:** `[127.0.0.1]:50051` e `127.0.0.01` são recusados (o agent aceita o primeiro); `::1:50051` é aceito, como no agent. Host vazio (`:50051`) e porta com mais de 5 dígitos caem na mensagem de `host:port`.
- **Arquivo `chart-0.5.0-defaults.yaml`** mantém o nome da story, embora as mensagens citem "0.6.0 or older": os padrões de upstream do 0.6.0 da HU313 são os mesmos.
- **README:** a seção OCI também deixou de dizer que a publicação é manual (é a cada merge no `main`, item 19). No `values-staging.yaml`, o comentário sobre o host de enrollment saiu junto com o value.
- Nenhum arquivo fora da lista foi alterado.

### Riscos residuais e pendências
- **Rebase com a HU313:** conflitos esperados em `Chart.yaml`, README, `_helpers.tpl`, `render-checks.sh` e no caso padrão do `security_context_test.yaml` (Dev Notes). Se a HU313 trouxer `values.schema.json`, os três values entram como `string` aceitando `null`. Se a ordem dos merges mudar, a versão e o "0.6.0 or older" voltam a ser conferidos.
- **CI:** o kubesec e o job `template` com Helm 3.17 rodam só no CI; aqui foi Helm 3.19.
- **AC12** (k3s): feito em 2026-12-16, depois do merge. O staging não usa este chart (nada a validar lá).
- Endpoint com espaço ou `@` no meio continua passando no render com TLS e é recusado pelo agent (D6, rejeitado copiar todas as regras).

## Correções do review adversarial (2026-12-15, de novo até o Gate 3)

Revisão adversarial sem bloqueante de segurança: o TLS ficou ligado em todos os caminhos testados. As correções seguiram TDD (um RED com todos os casos novos, depois um commit por item) e o chart **continua em 0.7.0**: a HU313 entra primeiro, e a sessão principal abre o PR desta depois do merge dela (o merge de teste dos revisores deu conflito só em `Chart.yaml` e `render-checks.sh`, com 269/269 testes juntos).

### Commits
- `c5f1d89` test(HU314): correções do review adversarial (RED). 46 casos do unittest e 83 render checks falhando; o nome de Secret e o `agent.port` com quebra de linha quebravam o YAML do manifesto.
- `cc57e8e` fix: recusa endpoint próprio com o enrollment padrão do staging (item 1, e a dica do item 2).
- `63a49f0` fix: mascara o userinfo nas mensagens e aperta os formatos (itens 3 e 4).
- `6b34ece` fix: `tls` e `apiKey` como mapa e nomes de Secret que o YAML mantém (item 5).
- `376893d` fix: `agent.port` inteiro de 1 a 65535 (item 7).
- `e76d0e6` fix: comentários que não batiam com o comportamento (item 6).
- `9907120` docs: ingestor interno, par endpoint/enrollment e Secret sem `--from-literal` (itens 2 e 6).
- este commit: docs com esta seção.

### Itens
1. **Par endpoint/enrollment trocado.**
   - No modo enroll, `agent.ingestorEndpoint` diferente de `grpc.stg.dodo.oppervision.com.br:443` com `enrollment.endpoint` igual a `https://api.stg.dodo.oppervision.com.br/v1/enroll` dá `fail`. A mensagem pede o enrollment do ambiente (`--set enrollment.endpoint=https://<host>/v1/enroll`) e cita o `get.sh`, que recusa o mesmo caso em `derive_enrollment_endpoint`.
   - Os dois padrões ficam no helper, com comentário dizendo que acompanham o `values.yaml` e o `get.sh`.
   - Modo estático e loopback não conferem o par, porque não usam o enrollment.
   - **Values antigos de staging e prod do 0.5.0** (cópias novas em `tests/values/chart-0.5.0-values-{staging,prod}.yaml`):
     - **Com `--reuse-values`** (sobre `chart-0.5.0-defaults.yaml`): os Secrets voltam vazios e cai no D3. Se só o `apiKey.secretName` estiver nos values do release, cai na regra do par.
     - **Com `-f` sobre os padrões novos:** **renderizam**, porque os dois arquivos trazem endpoint e enrollment próprios, ambos diferentes do padrão. Isso segue o par que está no arquivo: TLS por self-enrollment, `aegis-ingestor:50051` e o enrollment do arquivo (`api.staging.oppervision.com.br` ou `api.oppervision.com.br`). A regra pedida (endpoint fora do padrão e enrollment padrão) não dispara aqui; os testes fixam esse comportamento. Se o dev quiser recusar também esses hosts antigos, é uma lista de hosts proibidos, fora desta correção.
2. **README do ingestor interno.**
   - O agent confia nas raízes públicas além do `ca_cert_path` (`crates/agent-transport/src/tls.rs`, `with_native_roots()`). Então o caso antigo ("a verificação TLS falha") estava errado: sem endpoint explícito, o agent passa a mandar a telemetria para o staging.
   - O README agora pede `agent.ingestorEndpoint` (e o enrollment, com `apiKey.secretName`) antes do upgrade, para `tls.secretName` e para `apiKey.secretName` com o endpoint interno padrão. Também cobre o `--reuse-values`: com TLS estático o endpoint interno volta; com API key, o par é recusado.
   - A dica do D3 passou a dizer o mesmo.
3. **Userinfo nas mensagens.**
   - As quatro mensagens que citam o endpoint usam `$shown`: tudo até o último `@` vira `***`, preservando só um esquema válido (`x://`).
   - Testes no unittest (padrão com `***`) e no render-checks com `s3cr3t` proibido na saída, com esquema, sem esquema e com TLS estático.
4. **Formatos.**
   - `enrollment.endpoint` agora casa `^https://[^@/[:space:]]+(/[^@[:space:]]*)?$`: precisa de host e não aceita `@` nem espaço, inclusive no path. Fica contido no do agent, que recusa qualquer `@`.
   - `agent.ingestorEndpoint` com `@`, `/` ou espaço dá a mensagem de `host:port` em qualquer modo, porque em loopback esses valores já não passavam.
   - `" localhost:50051"` saiu do SAC3 e foi para os casos de formato.
5. **`tls`/`apiKey` que não são mapa e nomes de Secret.**
   - `--set tls=null`, `apiKey=null`, `tls=false` e `apiKey=x` falham por nome ("must be a map (with secretName), got ...") em vez de "nil pointer".
   - A mensagem de tipo do nome sugere `--set-string`.
   - **Decisão sobre o Secret chamado `null`:** recusado. O DaemonSet escreve `secretName` e `name` sem aspas (e o `daemonset.yaml` fica fora desta HU), então `--set-string tls.secretName=null` renderizava `secretName: null`. O mesmo vale para `true`, `yes`, `on`, `0x1f` e `123`, e uma quebra de linha injetava YAML.
   - O helper exige nome DNS-1123 (até 253 caracteres) que o `fromYaml` do Helm, o mesmo parser do manifesto, devolve como texto. A mensagem não imprime o nome e diz que um Secret com esse nome precisa ser renomeado.
   - Um nulo (`--set tls.secretName=null`) continua valendo como vazio. Documentado no `values.yaml` e no README.
6. **Comentários.**
   - No `agent.yaml` renderizado: "neither set -> TLS disabled" e "or TLS disabled" agora descrevem o loopback.
   - NetworkPolicy no `values.yaml`: 443 é também o gRPC do endpoint padrão; saiu a dica de `egress[1]=null` e ficou a de trocar a lista inteira.
   - Cabeçalho do `values-prod.yaml`.
   - README Usage: `values/values-<env>.yaml` é formato de umbrella, e o agent instala com os padrões do staging.
   - Criação do Secret com `read -rs` e `--from-file=api-key=/dev/stdin` no README, e `--from-file` no `values.yaml`.
7. **`agent.port`.**
   - Helper `aegis-agent.healthPort`: aceita só número inteiro de 1 a 65535 (int64 do `--set`, float64 de arquivo). Texto, com ou sem aspas, é recusado, porque o valor vai entre aspas no `agent.yaml`.
   - Coletores que vão sem aspas no `agent.yaml` (`agent.collectors.cpu`, `memory`, `disk`, `network`, `processes`, `kubernetes`, `logs.enabled`): os sete estão na lista do `aegis-agent.booleanGuards` da HU313 (branch `fix/HU313-chart-booleans`, incluído no topo do `configmap.yaml` e do `daemonset.yaml`). Ficam cobertos depois do merge dela, e nenhum fica de fora. Os demais valores do `agent.yaml` já passam por `quote`.
8. **Linhas longas.** O yamllint apontava 22 linhas (não só 3) em `upstream_tls_test.yaml`. Os padrões do bloco `tls` usam aspas duplas com quebra de linha escapada, e os `errorPattern` do D3 ficaram curtos; a mensagem completa do D3 é conferida no render-checks. Agora o yamllint não dá aviso no chart.

### Fora desta correção
- `--set networkPolicy.egress[1]=null` vira `- null` na NetworkPolicy. O problema já existia; vira card próprio, que a sessão principal abre. A dica foi tirada do `values.yaml`.
- `apiKey.secretKey` e `enrollmentCA.secretName` também vão sem aspas no DaemonSet e não são conferidos (fora do escopo da HU; mesma classe do item 5).
- `values/values-dev.yaml` (umbrella) ainda diz "TLS optional" no cabeçalho; o arquivo não está na lista da HU.

### Desvios da lista de arquivos
- `tests/host_identity_test.yaml`: o caso "every other setting flipped" usava endpoint próprio sem enrollment e passaria a cair na regra do par. Ganhou `enrollment.endpoint`.
- `tests/values/chart-0.5.0-values-staging.yaml` e `chart-0.5.0-values-prod.yaml` (novos): cópias dos arquivos do `gh/main`, pedidas pelo item 1.

### Testes
- `helm unittest charts/aegis-agent`: **208/208** (110 na `upstream_tls_test.yaml`).
- `scripts/render-checks.sh`: **215 ok** (15 antigos, 24 casos avulsos do chart e 176 da matriz do SAC1, que agora passa `enrollment.endpoint` próprio para testar só o modo TLS).
- `make test` verde. `helm lint --strict` (padrão, staging e prod), `yamllint` e `shellcheck` limpos. O loop do job `template` (dev, qa e prod) e o render padrão (entrada do kubesec) saem não vazios, com TLS.
- **AC2, novo resultado:** com o `main` renderizado como 0.7.0 e o `deploy-timestamp` ignorado, o diff do render do `get.sh` (endpoint padrão, TLS estático e endpoint próprio com `--enrollment-endpoint`) é só o texto dos dois comentários do item 6 e o `checksum/config` que muda por eles. Os pods de quem atualiza pelo `get.sh` reiniciam uma vez.

### Mutações novas
Todas mortas; nenhuma commitada. Números: casos do unittest que falham / render checks que falham.
- N1, sem a regra do par: 4 / 1.
- N2, sem a máscara do userinfo: 3 / 3.
- N3, endpoint aceitando `@`, `/` e espaço: 6 / 2.
- N4, enrollment conferido só pelo prefixo `https://`: 6 / 1.
- N5, `tls`/`apiKey` sem checagem de mapa: 5 / 2.
- N5b, `tls`/`apiKey` nulo aceito: 0 / 2 (o nulo só chega pelo `--set`).
- N6, sem a regex DNS-1123: 3 / 0.
- N7, sem a checagem de YAML do nome: 7 / 2.
- N8, `agent.port` sem validação: 7 e 1 erro / 2.
- N9, `agent.port` sem a faixa: 2 / 1.
- N10, comentário "TLS disabled" de volta: 1 / 0.
- N11, dica de `--reuse-values` sem o ingestor interno: 0 / 69 (a mensagem completa do D3 é conferida no render-checks).

As 13 mutações da primeira rodada continuam valendo: as guardas delas não mudaram, fora o formato do endpoint, que a N3 cobre.

## Story History

- **HU290** (card KTlRfPBm, #73): achado B4, origem deste card. As validações locais usaram `agent.ingestorEndpoint=localhost:50051` como contorno.
- **HU293** (card RayJSpEr, #75): D8 (comportamento do `--reuse-values`), D11 (`scripts/render-checks.sh`), D12 (minor para mudança que exige ação) e o arquivo `tests/values/chart-0.3.8-defaults.yaml`. Deixou o B4 fora de escopo.
- **#76**: chart 0.5.0 (montagem Docker opcional), base desta HU.
- **HU313** (card PV9td1eJ): booleanos do mesmo chart, em paralelo. Ver "Rebase com a HU313".
- **rBJ7TMo3**: imagem padrão em conta pessoal; não muda aqui.
- **yQbqrJcW**: dica de `--reuse-values` do `get.sh`. Releases do `get.sh` passam pelo D3 com `--reuse-values`, porque têm os values explícitos.
- **Gate 2** (2026-12-15): aprovado com as recomendações (Q1-Q7). Versão 0.7.0 porque a HU313 entra antes com 0.6.0; mensagens citam "0.6.0 or older". Card de CI zhoP6cXS criado para a Q7. Antes da implementação, `gh/main` conferido: continua em `86c888e`, sem rebase.

## Rebase sobre a HU313 (2026-12-15)

- Base: `main` em `4146299` (HU313, #77, chart 0.6.0 publicado). A branch foi rebaseada commit a commit.
- Conflitos só de acréscimo:
  - `scripts/render-checks.sh`: ficaram os blocos das duas HUs;
  - `charts/aegis-agent/Chart.yaml`: ficou a 0.7.0.
- A árvore final é igual à da cópia combinada testada antes do Gate 3. A única diferença é a linha nova abaixo.
- A checagem nova da HU313 (caminhos `.Values` lidos em condição) acusou o `.Values.enrollment` do helper `aegis-agent.upstream`. O `enrollment` entrou em `NON_BOOLEANS`: o script falhou sem a linha (RED) e passou com ela.
- Depois do rebase:
  - `helm unittest charts/aegis-agent`: 320/320;
  - `./scripts/render-checks.sh`: todos passam;
  - `helm lint --strict`, `shellcheck` e `yamllint`: limpos.

## Resultado do AC12 no k3s local (2026-12-16)

Os três cenários do AC12 e o passo opcional passaram. Rodado por agente AI a pedido do dev, depois do merge do #78.

### Ambiente
- **Cluster:** `rancher/k3s:v1.37.3-k3s1` num container Docker privilegiado, um nó arm64, Traefik e metrics-server desligados. Sem backend e sem API key.
- **Acesso:** kubeconfig próprio, com a API em 127.0.0.1 e o contexto explícito em todo comando.
- **Charts:** 0.7.0 de `git archive d2b1779` (o merge do #78) e 0.5.0 de `git archive 86c888e`. Helm 3.19.0.
- **Agent:** 0.3.4, com os ajustes para Mac arm64 descritos em "k3s local".

### Resultados
1. **Chart 0.7.0 sem values:** pod em `CreateContainerConfigError`, com `secret "aegis-agent-credentials" not found`, depois de 70 s. O init terminou com código 0. O container `agent` ficou com 0 restarts e sem log, porque nem iniciou.
2. **Os dois Secrets vazios e `localhost:50051`:** pod `Running` por 90 s, com 0 restarts. Nenhuma linha "plaintext upstream" no log. ConfigMap com `enabled: false` e `verify_server: true` no TLS. Os avisos de conexão em `localhost:50051` são os esperados sem backend.
   - Desvio do roteiro: `agent.disableHealthChecks=true`, por precaução. As probes não foram exercitadas neste cenário.
3. **Upgrade do 0.5.0 padrão com `--reuse-values`:**
   - o 0.5.0 reproduziu o bug: `CrashLoopBackOff`, com `validation error: plaintext upstream is only permitted on loopback`;
   - o Helm recusou o upgrade com a mensagem do D3 (`agent.ingestorEndpoint "aegis-ingestor:50051" needs TLS`, com a dica do `--reset-then-reuse-values`);
   - `helm history` continuou só com a revisão 1. A geração do DaemonSet e o `resourceVersion` do ConfigMap não mudaram (SAC6).
4. **Opcional, `--reset-then-reuse-values`:** revisão 2 com o 0.7.0, e o pod em `CreateContainerConfigError` pelo Secret, como no item 1.

**Limpeza:** release, container do k3s com seus volumes anônimos, imagens do agent e kubeconfig apagados. A imagem `rancher/k3s` já existia na máquina e ficou.
