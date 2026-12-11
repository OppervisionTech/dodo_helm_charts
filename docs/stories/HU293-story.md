# HU293 — Chart do aegis-agent: modo não privilegiado roda como root sem capabilities

## Contexto

| Campo | Valor |
|-------|-------|
| Card | Trello, board Dodo Monitoring: "Chart do aegis-agent roda com uid 65534 no modo não privilegiado: runAsUser 0 vira o default" (https://trello.com/c/RayJSpEr) |
| Track | **Security-Critical** (Gate 1 aprovado em 2026-12-11). Define com que uid e com quais capabilities o agent roda no nó do cliente, com `/proc`, `/sys` e `/var/log` do host montados |
| Repo | `dodo_helm_charts`: helpers em `charts/_library` e chart `charts/aegis-agent` (publicado em `oci://ghcr.io/oppervisiontech/charts/aegis-agent`) |
| Branch | `fix/HU293-agent-uid`, a partir de `origin/main` (`52b914c`) |
| Outros repos | Nenhuma mudança. Lidos só como referência: `dodo_agent` `main` (`c5a906b`: `get.sh`, `Dockerfile`) e `develop` (`04f0e13`: coletor de processos), `dodo_gitops` `main` (`1294066`: DaemonSet do staging) |
| Origem | Achado B1 da HU290 (Q1), confirmado no V6 daquela validação |
| Figma/Eraser | — |

---

## User Story

**Como** time de plataforma da Oppervision, que distribui o agent para clientes pelo chart publicado (`get.sh --mode k8s` ou `helm install`)
**Quero** que o modo não privilegiado, o padrão do chart, rode o agent como root sem nenhuma capability
**Para** que a instalação padrão suba e grave o estado do agent no nó, sem dar ao container um caminho para o root do host

### Deve
- Corrigir o `| default 65534` do `aegis.podSecurityContext`, que troca o 0 pelo padrão (mesma classe do #47).
- Tirar o `runAsNonRoot: true` fixo dos dois helpers, que recusaria um pod com uid 0.
- Tirar o `SYS_PTRACE` do padrão do agent e recusar qualquer capability adicionada a um container root (D1, T1).
- Recusar no render as combinações inconsistentes, inclusive os values antigos reaproveitados no upgrade (SAC3).
- Testes do chart (helm-unittest) para uid 0, uid diferente de 0, chave ausente e valor inválido, nos modos privilegiado e não privilegiado.
- Provar que os outros 22 charts que usam o helper renderizam igual (AC5).
- Validar a instalação padrão num cluster limpo.

### Não faz parte desta HU
- Nós com SELinux enforcing. O container (`container_t`) continua sem gravar em hostPath sob `/var/lib` (`var_lib_t`) no modo não privilegiado, como já acontecia (HU290 D5). Card próprio (Q2a).
- Montar `/var/log` só quando um coletor precisa dele (T4). Card próprio (Q2b).
- Permissões dos diretórios de estado no nó, que o agent poderia fechar em 0700 (T3). Mudança no `dodo_agent`; card próprio (Q2c).
- A dica de upgrade com `--reuse-values` impressa pelo `get.sh` (D11). Card próprio (Q2d).
- O caso B4 da HU290: upstream em texto puro fora de loopback.
- Qualquer mudança no modo privilegiado, no `dodo_agent` ou no `dodo_gitops`.

---

## Situação atual (medida em 2026-12-11)

### Chart (`52b914c`: chart 0.3.8, appVersion 0.3.4)
1. **Helper do pod** (`charts/_library/templates/_helpers.tpl:239-247`): `runAsNonRoot: true` fixo e `runAsUser`, `runAsGroup` e `fsGroup` com `| default 65534`. O `default` do Sprig troca qualquer valor zero pelo padrão, então o 0 do `values.yaml` vira 65534.
2. **Helper do container** (`_helpers.tpl:256-268`): `runAsNonRoot: true` fixo, `drop: ALL` e o `add` vindo de `containerSecurityContext.addCapabilities`.
3. **Values do agent** (`charts/aegis-agent/values.yaml:41-49`): `runAsUser: 0`, `runAsGroup: 0`, `fsGroup: 0` e `addCapabilities: [SYS_PTRACE]`. É o que o chart pretende hoje: root com `SYS_PTRACE`.
4. **Render atual do modo não privilegiado** (`helm template`, Helm 3.19): pod com uid, gid e fsGroup 65534 e `runAsNonRoot: true`; container com `readOnlyRootFilesystem: true`, `allowPrivilegeEscalation: false`, `runAsNonRoot: true`, `drop: ALL` e `add: SYS_PTRACE`. O modo privilegiado (`daemonset.yaml:36-41` e `:71-74`) não passa pelos helpers e fica fora desta HU.
5. **O padrão não sobe.** O V6 da HU290 (k3s local, 2026-12-10) mostrou CrashLoop com "Permission denied (os error 13)" nas três variantes, inclusive a combinação padrão (`privileged: false`, `mountHostMachineId: true`). O kubelet cria os hostPath `DirectoryOrCreate` com dono root e modo 0755, e o `fsGroup` não vale para hostPath.
6. **Quem instala o padrão.** O `get.sh --mode k8s` (`dodo_agent`, `get.sh:23` e `:863-900`) instala o chart OCI sem `--version` e sem `agent.privileged`. A imagem é distroless sem `USER` (`Dockerfile:85`), então quem decide o uid é o chart.
7. **Os outros charts.** 23 charts usam o `aegis.podSecurityContext` e 19 usam o `aegis.containerSecurityContext`. Fora o agent, todos passam uid diferente de 0 (65534, 101, 70, 999, 1000 ou 1001), e nenhum adiciona capability. O bug só aparece no agent.
8. **Staging não é afetado.** O DaemonSet vem do `dodo_gitops` (`clusters/staging/apps/aegis-agent/daemonset.yaml:74-79`): root, `runAsNonRoot: false`, `readOnlyRootFilesystem: true`, `drop: ALL` e nenhuma capability adicionada. É o modelo que esta HU leva para o chart.

### Medição: o que o uid e o `SYS_PTRACE` alcançam no host (Docker local, 2026-12-11)
9. Três containers descartáveis com o `/proc` do host montado read-only em `/host/proc`, rootfs read-only, `no-new-privileges` e `drop ALL`:

   | Contexto | `/host/proc/1/root` (raiz do host) | `/host/proc/1/fd` | `readlink` de fd e `environ` |
   |----------|------------------------------------|-------------------|------------------------------|
   | uid 0 + `SYS_PTRACE` (o que o `values.yaml` pede) | **lê e grava** (criou e apagou um arquivo em `/tmp` do host) | lista | — |
   | uid 0 sem capability (o staging) | negado | lista (os fds de processos root) | negados |
   | uid 65534 + `SYS_PTRACE` (o render atual) | negado | negado | — |

   - O `readOnly` do mount não protege. O `/proc/<pid>/root` é um link mágico para a raiz do processo, fora do mount read-only. Basta passar no `ptrace_may_access`, e um root com `SYS_PTRACE` passa para qualquer processo do host.
   - Sem `SYS_PTRACE`, o root do container falha na checagem de capabilities: as dele não cobrem as dos processos do host.
   - Container não-root não recebe as capabilities adicionadas, porque o Kubernetes não define ambient capabilities. Por isso o uid 65534 com `SYS_PTRACE` também é negado.
   - **Conclusão:** o bug do uid é o que tem impedido essa fuga. Corrigir só o uid entregaria root no nó a quem comprometer o container do agent.

### Agent (`dodo_agent` `develop`, `04f0e13`)
10. **O que o coletor de processos lê** (`crates/agent-platform/src/linux/mod.rs`):
    - `stat`, `status` e `cmdline`, legíveis por todos;
    - a contagem de `/proc/<pid>/fd` (`:767-771`), que vira `-1` em erro;
    - o `readlink` dos fds para achar o processo de uma porta (`find_pid_for_inode`, `:123-158`), que devolve `None` em erro.

    Nada lê `environ`. Sem `SYS_PTRACE`, a coleta degrada sem quebrar:
    - `open_fds` fica `-1` nos processos que não são root sem capabilities;
    - as portas em escuta ficam sem processo associado.
11. **Gravação do estado.** `agent-id`, certificados e buffer ficam em `/var/lib/aegis-agent`; o `host-id`, em `/var/lib/aegis` (HU290). Os dois hostPath nascem root 0755. Root no container grava como dono, sem `DAC_OVERRIDE`.

### CI e publicação
12. O job `template` (`helm-ci.yml:67-100`) falha se o `helm template` falhar, com os values padrão e com `values/values-{dev,qa,prod}.yaml`. Um `fail` do template que dispare nos padrões quebra o CI. O `security-scan` (kubesec) só avisa.
13. O `helm-publish.yml` publica a cada push em `main` que toca `charts/aegis-agent/**` e pula versão já publicada. Uma mudança só no `_library` não dispara a publicação, mas esta HU também mexe no chart do agent.
14. O `_library` está em 0.1.0 e é dependência `file://` de todos os charts. O #47 mudou os helpers sem subir essa versão.

---

## Decisões Técnicas

| # | Decisão | Justificativa | Referência |
|---|---------|---------------|------------|
| D1 | **Modo não privilegiado = root sem capabilities:**<br>- uid e gid 0, `runAsNonRoot: false`, `seccompProfile: RuntimeDefault`;<br>- `drop: ALL` sem `add`;<br>- `readOnlyRootFilesystem: true` e `allowPrivilegeEscalation: false`.<br>É o mesmo modelo do staging (item 8) | Root grava nos hostPath que o kubelet cria como root 0755 e lê os logs root 0640, o que o coletor de logs precisa. Sem capability, não passa no `ptrace_may_access` dos processos do host, o que fecha a fuga do item 9. O custo está no item 10 (`open_fds` e porta→processo), e quem precisar disso usa o modo privilegiado, que já é root no nó por definição. **Rejeitadas:**<br>(a) **root com `SYS_PTRACE`**, o que os values pedem hoje: lê e grava a raiz do host (item 9);<br>(b) **uid 65534 com initContainer root para o `chown`:** o container não-root não recebe capability (item 9), então coleta o mesmo que D1 no `/proc`. Além disso, perde os logs root 0640 de `/var/log/pods`, põe um container root no pod de qualquer forma e contraria o "NÃO fazer" da HU290 (initContainer, `chown`);<br>(c) **privilegiado por padrão:** root no nó em toda instalação | `_helpers.tpl`, `values.yaml` |
| D2 | **`aegis.podSecurityContext` respeita os values:**<br>- **`runAsUser`, `runAsGroup` e `fsGroup`:** chave ausente ou nula vira 65534. Presente, precisa ser inteiro ≥ 0, e o helper o renderiza como inteiro; senão, `fail`.<br>- **`runAsNonRoot`:** vem de `podSecurityContext.runAsNonRoot`. Ausente ou nulo vira `true`; presente, precisa ser booleano, senão `fail`.<br>- **Consistência:** `runAsNonRoot` verdadeiro com `runAsUser: 0` dá `fail`, com mensagem que cita os dois values | `hasKey`/`kindIs` no lugar de `default`, que trata 0 e `false` como ausentes (#47). Os padrões continuam os de hoje para quem não define nada, e os outros charts renderizam igual (AC5).<br>Por que validar o tipo: um `--set-string podSecurityContext.runAsUser=0` compararia como texto e passaria pelos guards de uid 0; e `int "abc"` vira 0.<br>O `fail` no render troca o `CreateContainerConfigError` do kubelet, que só aparece no pod, por um erro no `helm install` ou `upgrade`, antes de aplicar qualquer coisa.<br>Rejeitado: derivar `runAsNonRoot` do uid sem chave explícita. Rodar como root deve ser uma escolha visível nos values, e o upgrade com values antigos precisa falhar fechado (D5) | `_helpers.tpl` |
| D3 | **`aegis.containerSecurityContext`:**<br>- `runAsNonRoot` vem da mesma fonte do D2. Não há value próprio no container, para os dois níveis não divergirem; um `true` no container recusaria o pod root.<br>- **Com uid 0 no pod, `addCapabilities` precisa estar vazio, senão `fail`.** A mensagem cita o risco e o modo privilegiado | Capability em container root é o caminho do item 9. A regra fica no helper compartilhado porque vale para qualquer pod root, não só para o agent. Hoje nenhum outro chart roda como root nem adiciona capability (item 7).<br>Rejeitada: uma lista de capabilities proibidas. `SYS_PTRACE`, `DAC_READ_SEARCH` (`open_by_handle_at`), `SYS_ADMIN`, `SYS_MODULE` e `SYS_RAWIO` levam ao host, e uma lista de proibidas sempre esquece uma. Quem precisa de capability no agent precisa, na prática, de root no nó: é o `agent.privileged` | `_helpers.tpl` |
| D4 | **Values do agent:**<br>- `podSecurityContext.runAsNonRoot: false`, chave nova;<br>- `addCapabilities: []`, sem o `SYS_PTRACE`;<br>- comentário em inglês: root sem capabilities, por que não há `SYS_PTRACE`, o que se perde na coleta e quando usar `agent.privileged` | Torna a escolha de root explícita e documentada no `helm show values` (SAC5). Os outros charts não ganham a chave e ficam com o padrão `true` | `values.yaml` |
| D5 | **Upgrade com `--reuse-values` a partir do 0.3.8 ou anterior falha fechado** | Com `--reuse-values`, o Helm 3 renderiza com os values padrão do release anterior, não os do chart novo: `runAsUser: 0` sem `runAsNonRoot` e `addCapabilities: [SYS_PTRACE]`. Se o helper derivasse `runAsNonRoot` do uid, esse upgrade renderizaria exatamente a fuga do item 9. Com o D2 e o D3, ele para no `helm upgrade`, com mensagem, sem mudar nada no cluster. O README indica `helm upgrade` sem `--reuse-values` ou com `--reset-then-reuse-values` (Helm ≥ 3.14). O V4 confirma o comportamento | SAC3, README |
| D6 | **O modo privilegiado não muda** | O branch `agent.privileged` do `daemonset.yaml` monta o próprio security context e não chama os helpers | `daemonset.yaml:36-41`, `:71-74` |
| D7 | **Os outros charts renderizam byte a byte igual** | Provado por diff do render de `main` e da branch para todos os charts que não são library, com os values padrão e com `values/values-{dev,qa,prod}.yaml`. Script descartável fora do repo; resultado no Story History | AC5 |
| D8 | **Testes pelo chart do agent:**<br>- a suíte `security_context_test.yaml` muda as expectativas do modo não privilegiado de propósito, como o cabeçalho dela já previa;<br>- suíte nova, `pod_security_context_test.yaml`, para o helper: ausente, nulo, 0, diferente de 0, texto, `runAsNonRoot` inválido, capability com root, capability com não-root e os padrões do 0.3.8 | O `_library` não renderiza sozinho. O helper só depende dos values, e o agent consegue exercitar todos os casos com `set`. O D7 cobre os outros charts sem pôr `tests/` em 22 pacotes. O `.helmignore` do agent já exclui `/tests/` (HU290 D9) | `tests/` |
| D9 | **Chart do agent de 0.3.8 para 0.3.9, com `appVersion` igual. O `_library` fica em 0.1.0** | A versão do agent precisa subir para o publish levar a correção (item 13). O `_library` segue o precedente do #47 (item 14), e os outros charts não mudam de render | `Chart.yaml` |
| D10 | **SELinux fora do escopo** | Em nó com SELinux enforcing, root em `container_t` continua sem gravar em `var_lib_t`. É a mesma limitação do volume atual (HU290 D5). O staging contorna com um caminho sob o storage do k3s. O README avisa e o card do Q2a trata | README |
| D11 | **O `get.sh` não muda nesta HU** | Ele instala a última versão do chart, sem `--reuse-values`. A dica impressa em `get.sh:975` usa `--reuse-values`. Para releases já instalados com 0.3.9 ou mais novo, ela funciona; para releases de 0.3.8 ou anteriores, o D5 falha fechado com mensagem. O ajuste vai para o card do Q2d | — |

---

## Threat Assessment (STRIDE)

| # | Ameaça | Cenário | Risco | Mitigação |
|---|--------|---------|-------|-----------|
| T1 | Elevation of Privilege | O agent roda como root com uma capability e o `/proc` do host montado. Quem comprometer o container (RCE no agent, imagem adulterada) lê e grava a raiz do host por `/host/proc/<pid>/root` (`SYS_PTRACE`, medido no item 9). Outros caminhos: `open_by_handle_at` (`DAC_READ_SEARCH`) e `mount` (`SYS_ADMIN`) | **Alto** se a correção só arrumasse o uid | D1: sem capability. D3: o chart recusa capability em pod root. SAC1 e SAC2 |
| T2 | Elevation of Privilege | Values antigos voltam no upgrade: `--reuse-values`, values fixados em GitOps (Flux, Argo) com `SYS_PTRACE`, ou um `-f` copiado do `values.yaml` antigo | **Alto** | D2 e D3 falham fechado no render (D5). SAC3 e V4 |
| T3 | Elevation of Privilege (nó) | O container root grava nos dois hostPath do agent, que são root 0755 no nó. Comprometido, ele pode deixar ali um binário setuid root que um usuário local do nó execute | Baixo (exige RCE no agent e um usuário local sem privilégio no nó) | `allowPrivilegeEscalation: false` só vale dentro do container. O kubelet cria os diretórios; o chart não troca a origem (HU290 SAC7). Resíduo aceito. O card do Q2c propõe o agent fechar os diretórios em 0700 |
| T4 | Information Disclosure | Root lê arquivos root dos mounts read-only, mesmo com o coletor de logs desligado:<br>- `/host/var/log`, que inclui `/var/log/pods` com os logs de todos os pods do nó;<br>- arquivos 0400 de `/sys`, como o serial do hardware;<br>- `cmdline` de todos os processos.<br>Com uid 65534, os 0640 e 0400 ficavam negados, mas o pod não subia | Médio | Sem capability, nada de `environ`, `readlink` de fd nem raiz de outros processos (item 9, SAC2). O acesso é o mesmo do staging e menor que o do modo privilegiado. Os logs são lidos por design quando o coletor está ligado. Resíduo aceito; o card do Q2b propõe montar `/var/log` só quando um coletor precisa. O README descreve o acesso (SAC5) |
| T5 | Tampering | O container altera o host pelos mounts de `/proc`, `/sys` ou `/var/log` | Baixo | Os três são `readOnly: true`. Sem capability, nada de `/proc/sys` nem mount. Render guard (SAC4) |
| T6 | Denial of Service | Os guards recusam a instalação ou o upgrade de quem tem values próprios (capability, `--reuse-values`, uid como texto) | Médio, no primeiro upgrade | Falha antes de aplicar, então os pods atuais continuam rodando. A mensagem diz qual value mudar. Nota de upgrade no README (AC7, SAC5) |
| T7 | Denial of Service (funcional) | Nós com SELinux enforcing continuam sem gravar o estado no modo não privilegiado | Médio, em clusters RHEL e afins | Fora do escopo (D10), documentado no README, card do Q2a |
| T8 | Spoofing / Repudiation | Nada muda na identidade do host nem no enrollment | — | A HU290 trata a identidade. O `agent-id` passa a ser gravado no modo padrão, que antes nem subia |
| T9 | Denial of Service (vagas) | Agents em CrashLoop no modo padrão nunca chegaram ao enrollment. Depois do upgrade, sobem e ocupam vagas do plano | Baixo (é o funcionamento esperado) | O README avisa que, depois do upgrade, os nós aparecem em Hosts e contam para o limite do plano |

---

## Acceptance Criteria

### AC1 — Padrão do modo não privilegiado
**DADO** o chart do agent sem nenhum `set`, e também com `agent.privileged: false` combinado com `identity.mountHostMachineId` `true` e `false`
**QUANDO** o `daemonset.yaml` é renderizado
**ENTÃO**:
- o security context do pod é exatamente `{runAsNonRoot: false, runAsUser: 0, runAsGroup: 0, fsGroup: 0, seccompProfile: {type: RuntimeDefault}}`;
- o do container é exatamente `{readOnlyRootFilesystem: true, allowPrivilegeEscalation: false, runAsNonRoot: false, capabilities: {drop: [ALL]}}`, sem `add`.

### AC2 — O helper respeita o que foi definido
**DADO** os values do pod com `runAsUser`, `runAsGroup` e `fsGroup` em 1000, e depois com cada um deles ausente ou nulo
**QUANDO** o chart é renderizado com `runAsNonRoot` ausente
**ENTÃO**:
- o valor definido aparece como inteiro (1000), e o ausente ou nulo vira 65534;
- `runAsNonRoot` sai `true` no pod e no container;
- isso vale para valores vindos de arquivo (float64) e de `--set` (int64).

### AC3 — Combinação inconsistente falha no render
**DADO** cada um destes casos:
- `runAsUser: 0` com `runAsNonRoot` ausente, nulo ou `true`;
- `runAsUser` como texto (`--set-string`), negativo ou fracionário;
- `runAsNonRoot` como texto.

**QUANDO** o chart é renderizado
**ENTÃO** o `helm template` falha, e a mensagem cita o value e o que fazer

### AC4 — Modo privilegiado igual
**DADO** `agent.privileged: true`, com e sem machine-id
**QUANDO** o render da branch é comparado com o de `main`
**ENTÃO** o security context do pod e do container é idêntico (`runAsUser/runAsGroup/fsGroup: 0`, `privileged: true`, `readOnlyRootFilesystem: false`)

### AC5 — Os outros charts não mudam
**DADO** todos os charts que não são library, menos o `aegis-agent`
**QUANDO** cada um é renderizado em `main` e na branch, com os values padrão e com `values/values-dev.yaml`, `values-qa.yaml` e `values-prod.yaml`
**ENTÃO** o `diff` é vazio em todos

### AC6 — A instalação padrão sobe num cluster limpo (V2)
**DADO** um cluster descartável sem estado do agent no nó
**QUANDO** o chart da branch é instalado com os padrões do `get.sh`, sem `agent.privileged`
**ENTÃO**:
- o pod fica `Running` e sem restart por 5 minutos;
- no nó, `/var/lib/aegis-agent/agent-id` e o buffer existem, com dono root;
- o processo do agent roda com uid 0 e `CapEff` zerado.

### AC7 — Upgrade a partir do 0.3.8 (V1 e V4)
**DADO** o chart 0.3.8 instalado no modo padrão, em CrashLoop (o bug reproduzido)
**QUANDO** o release é atualizado para a branch
**ENTÃO**:
- com `helm upgrade` sem `--reuse-values`, o pod sobe como no AC6;
- com `--reuse-values`, o `helm upgrade` falha com a mensagem do D2, e nada muda no cluster;
- com `--reset-then-reuse-values`, o upgrade passa.

### AC8 — CI e pacote
**DADO** o PR
**QUANDO** o CI roda
**ENTÃO**:
- os jobs `yaml-lint`, `lint`, `template` (dev, qa e prod), `unittest` e `security-scan` passam;
- o `Chart.yaml` do agent tem `version: 0.3.9`;
- `helm package charts/aegis-agent` gera um pacote sem `tests/`.

---

## Security Acceptance Criteria

### SAC1 — Nenhuma capability em container root
**DADO** `podSecurityContext.runAsUser: 0` e `addCapabilities` com qualquer item (`SYS_PTRACE`, `DAC_READ_SEARCH`, `SYS_ADMIN`, `NET_RAW`), passado como lista ou texto
**QUANDO** o chart é renderizado no modo não privilegiado
**ENTÃO** o render falha, e a mensagem cita o acesso ao host e o `agent.privileged`. Com uid diferente de 0, a mesma lista continua renderizada no `add`, como hoje.

### SAC2 — O pod padrão não alcança o root do host (V3)
**DADO** o agent instalado com o chart da branch, no modo padrão
**QUANDO** um pod de prova com o mesmo security context e os mesmos mounts do render roda no mesmo nó
**ENTÃO**:
- `/host/proc/1/root` e `/host/proc/1/environ` são negados;
- o `CapEff` do processo é zero;
- **controle:** o mesmo pod com `SYS_PTRACE`, montado à mão fora do chart, lê `/host/proc/1/root`. Isso prova que o teste detecta a fuga.

### SAC3 — Values antigos falham fechado
**DADO** os padrões do 0.3.8 (`runAsUser: 0` sem `runAsNonRoot`, e `addCapabilities: [SYS_PTRACE]`), simulados no teste e reaproveitados de verdade por `--reuse-values` no V4
**QUANDO** o chart da branch é renderizado ou aplicado
**ENTÃO** falha. Com só o `runAsNonRoot: false` acrescentado, ainda falha pelo SAC1. Em nenhum caso sai um pod root com `SYS_PTRACE`.

### SAC4 — Nada mais muda no pod
**DADO** o render guard `security_context_test.yaml`
**QUANDO** a suíte roda
**ENTÃO** continuam idênticos ao `main`:
- volumes, mounts e env;
- RBAC, NetworkPolicy e token da ServiceAccount;
- `hostPID`, `hostIPC`, `hostNetwork`, `hostUsers` e `shareProcessNamespace` ausentes.

Só mudam as expectativas de security context do modo não privilegiado, e o cabeçalho da suíte registra a mudança.

### SAC5 — Operador avisado
**DADO** o `values.yaml` publicado (`helm show values`) e o README
**QUANDO** o operador lê o bloco de security context e a nota de upgrade do 0.3.9
**ENTÃO** fica sabendo:
- que o modo padrão roda como root sem capabilities, e por quê;
- o que o agent lê no nó (T4);
- que capability só existe com `agent.privileged`, que equivale a root no nó;
- o que se perde na coleta (`open_fds` e porta→processo);
- a limitação com SELinux;
- o upgrade com `--reuse-values`;
- que os nós passam a contar no limite do plano (T9).

---

## Tasks

1. **RED.** Mudar as expectativas do modo não privilegiado na `security_context_test.yaml`, incluindo o cabeçalho, e criar a `pod_security_context_test.yaml` cobrindo AC1 a AC3, SAC1 e SAC3. Rodar `helm dependency build charts/aegis-agent && helm unittest charts/aegis-agent` e confirmar que falha pelos motivos certos. Commit `test(HU293): ...`. → AC1 a AC3, SAC1, SAC3
2. **GREEN, helpers.** D2 e D3 no `_helpers.tpl`. Commit `fix(HU293): ...`. → AC2, AC3, SAC1, SAC3
3. **GREEN, values.** D4 no `values.yaml` do agent. Commit `fix(HU293): ...`. → AC1
4. **Mutações de controle**, sem commit. Cada uma tem que derrubar pelo menos um teste:
   - voltar o `| default 65534`;
   - `runAsNonRoot: true` fixo no container;
   - tirar o guard de capability;
   - tirar a validação de tipo, para ver o `--set-string` passar;
   - comparar o uid sem converter.
5. **Documentação e versão.** README com a nota de upgrade do 0.3.9 e o modelo de segurança (SAC5), e `Chart.yaml` em 0.3.9 (D9). Commit `chore(HU293): ...`. → SAC5, AC8
6. **Checagens locais**:
   - `make yamllint`;
   - `make lint` em todos os charts;
   - `make template` com dev, qa e prod;
   - `make test`;
   - o diff do AC5 e do AC4, com um script descartável fora do repo;
   - `helm package charts/aegis-agent` e `tar tzf` no pacote.
   → AC4, AC5, AC8
7. **Self-review e review adversarial** com 2 revisores independentes (checklist de segurança, buscar 3 ou mais achados). Gate 3.
8. **Validação** em k3s local (seção Validação). Resultado no Story History. → AC6, AC7, SAC2, SAC3
9. **PR para `main`** com o template, CI verde, aprovação e merge. O publish leva o 0.3.9 para o GHCR. → AC8
10. **Fechar**: card no Trello (subtasks, anexos e Done) e os cards do Q2 que o dev aprovar.

---

## Arquivos Envolvidos

**dodo_helm_charts** (lista fechada)
- `docs/stories/HU293-story.md` (este arquivo)
- `charts/_library/templates/_helpers.tpl` (só `aegis.podSecurityContext` e `aegis.containerSecurityContext`, e um helper interno de validação, se precisar)
- `charts/aegis-agent/values.yaml` (bloco `podSecurityContext` e `containerSecurityContext`, com comentários)
- `charts/aegis-agent/Chart.yaml` (0.3.9)
- `charts/aegis-agent/tests/security_context_test.yaml` (expectativas do modo não privilegiado e cabeçalho)
- `charts/aegis-agent/tests/pod_security_context_test.yaml` (novo)
- `README.md` (nota de upgrade do 0.3.9 na seção do chart público)

Ficam como estão: `daemonset.yaml`, `configmap.yaml`, `values-staging.yaml`, `values-prod.yaml`, os values e templates dos outros charts, `values/`, CI e Makefile. Nenhum outro repo muda.

---

## Dev Notes

### Padrões a seguir
- **Leitura dos values.** `hasKey` mais `kindIs "invalid"` para chave ausente ou nula. Valores de arquivo chegam como `float64` e de `--set` como `int64`; aceite os dois, confira que é inteiro e ≥ 0 e renderize com `int64`. Sem isso, um uid grande sai em notação científica.
- **Comparações.** Compare o uid já convertido. O `eq` entre `float64` e `int` falha ou dá falso no Go template.
- **Mensagens de `fail`** em inglês neutro, sem nomes internos, porque o chart é público. Citam o value (`podSecurityContext.runAsUser`) e a saída: `runAsNonRoot: false`, uid diferente de 0, ou `agent.privileged`.
- **Os guards ficam nos helpers.** O `daemonset.yaml` continua chamando os dois helpers como hoje.
- **Esboço da suíte nova** (sintaxe do helm-unittest v0.6.2, a mesma do CI):

  ```yaml
  suite: aegis-agent pod and container security context (HU293)
  templates:
    - templates/daemonset.yaml
  tests:
    - it: runs as root without capabilities by default
      asserts:
        - equal:
            path: spec.template.spec.securityContext.runAsUser
            value: 0
        - notExists:
            path: spec.template.spec.containers[0].securityContext.capabilities.add
    - it: refuses a capability on a root container
      set:
        containerSecurityContext.addCapabilities: [SYS_PTRACE]
      asserts:
        - failedTemplate:
            errorPattern: 'addCapabilities'
    - it: refuses root while runAsNonRoot is unset (0.3.8 defaults)
      set:
        podSecurityContext.runAsNonRoot: null
      asserts:
        - failedTemplate:
            errorPattern: 'runAsNonRoot'
  ```

- `helm dependency build charts/aegis-agent` antes do `helm unittest` (o `charts/aegis-agent/charts/` é ignorado pelo git).
- **O diff do AC5** roda com `git archive` de `main` e do HEAD em diretórios temporários, `helm dependency build` em cada chart e `helm template` com os mesmos argumentos. O label `helm.sh/chart` do agent muda com a versão, e isso é esperado só no agent.
- Na Validação e no PR, registre só contagens, modos e mensagens. Nunca nomes de nó, IPs ou conteúdo de arquivos do host.
- Commits separados (`test(HU293)`, `fix(HU293)`, `chore(HU293)`), com `Refs: HU293`.

### NÃO fazer (anti-patterns)
- `| default` em uid, gid ou booleano.
- Lista de capabilities proibidas no lugar da recusa total com root (D3).
- initContainer, `chown`, `chmod`, `seLinuxOptions` ou imagem extra.
- Value próprio de `runAsNonRoot` no container (D3).
- Mexer no branch privilegiado, nos volumes, nos mounts, no RBAC ou na NetworkPolicy.
- Tocar values de outros charts para "padronizar".
- Subir a versão do `_library` ou dos outros charts (D9).
- Validar no staging: um segundo DaemonSet cadastraria agents novos na org e mudaria a contagem de hosts.

---

## Validação (k3s local)

Mesmo ambiente da HU290: k3s `rancher/k3s:v1.37.3-k3s1` (a imagem já está no Docker local) num container privilegiado. Um nó, kubeconfig isolado e um wrapper que aborta se o contexto não for o do k3s local. Nunca o contexto padrão do kubectl.

- **V0. Imagem do agent.** Usar a imagem que o `get.sh` instala (`image.repository` e o `appVersion` do chart). Baixar a imagem é download: pedir ao dev antes, com origem e tamanho. O nó é arm64; se a imagem for só amd64, reembalar como na HU290 (mesmo filesystem e config) e importar no containerd do k3s. Sem backend: `agent.ingestorEndpoint=localhost:50051` (contorno do B4 da HU290) e `agent.disableHealthChecks=true`.
- **V1. Reproduzir no 0.3.8** (AC7): `git archive 52b914c`, instalar no modo padrão e confirmar o CrashLoop com "Permission denied".
- **V2. Instalação limpa da branch** (AC6): nó sem estado e o chart da branch no modo padrão. Depois conferir:
  - `Running`, 0 restarts em 5 minutos;
  - no nó, `agent-id` e buffer com dono root;
  - `/proc/<pid do agent>/status` com `Uid: 0` e `CapEff: 0000000000000000`.
- **V3. Fuga bloqueada** (SAC2). Um pod de prova com uma imagem com shell importada no containerd (a `node:22.23.5-alpine` local), com o security context e os mounts do render da branch:
  - `ls /host/proc/1/root` e `cat /host/proc/1/environ` são negados;
  - o controle, o mesmo pod com `SYS_PTRACE` montado à mão, lê `/host/proc/1/root`;
  - os dois pods são apagados em seguida.
- **V4. Upgrade** (AC7, SAC3). Partindo do 0.3.8 instalado:
  1. `helm upgrade --reuse-values` com o chart da branch: falha com a mensagem do D2, e o DaemonSet continua com a revisão antiga;
  2. o mesmo com `--set podSecurityContext.runAsNonRoot=false`: falha pela capability (SAC1);
  3. `helm upgrade --reset-then-reuse-values`: passa e o pod sobe como no V2.
- **V5. Modo privilegiado** (AC4): instalar com `agent.privileged=true` e confirmar que sobe como antes.
- **V6. Limpeza**:
  - `helm uninstall` e o namespace;
  - o container do k3s com seus volumes anônimos, a imagem reembalada, o kubeconfig e os temporários;
  - a imagem `rancher/k3s` fica.

---

## Resultado da implementação (2026-12-11)

Ambiente: Helm 3.19 local e helm-unittest v0.6.2, a versão do CI. O plugin veio do release oficial, com o sha256 conferido com o `helm-unittest-checksum.sha` do release, e ficou numa pasta de plugins isolada, sem mexer na configuração global. O `helm dependency build` rodou com `--skip-refresh`.

- **RED** (`3408822`), em `main`: 24 falhas e 1 erro, 37 passando.
  - As falhas têm o motivo certo: uid 65534 no lugar de 0, `runAsNonRoot: true`, `SYS_PTRACE`, e render onde a suíte espera recusa.
  - O erro é um nil pointer do `main` quando o `podSecurityContext` inteiro falta.
  - Os 5 casos novos que passam em `main` são de não-regressão: uid definido inline, ids nulos, capability em não-root e os dois do modo privilegiado.
  - **Achado no RED:** com um id grande vindo de arquivo (float64), o `main` renderiza `fsGroup: 2e+09`, que o Kubernetes recusaria. O D2 resolve com a saída em `int64`.
- **GREEN:**
  - helpers em `eb75d88`. Sozinho, esse commit recusa o `values.yaml` antigo do agent, os padrões do 0.3.8, como o D5 prevê;
  - values em `6133cfa`: 61 de 61 testes;
  - caso do limite superior em `a1fcdcc`: 62 de 62 nas 3 suítes do agent.
- **Caminhos fora do helm-unittest** (`helm template`):
  - `--set` com int64 renderiza inteiro, inclusive `fsGroup=2000000000`;
  - `--set-string` no uid e no `runAsNonRoot` é recusado;
  - uid 2147483648 é recusado;
  - `addCapabilities={SYS_PTRACE}` com root é recusado;
  - `agent.privileged=true` com a mesma lista renderiza o contexto privilegiado de sempre;
  - os values de staging e de prod renderizam.
- **Mutações de controle**, sem commit: 10 de 10 derrubadas.
  - default 65534 de volta: 10 falhas e 1 erro;
  - `runAsNonRoot` fixo no container: 6;
  - sem guard de capability: 6;
  - sem validação de tipo: 3;
  - sem guard de consistência: 3;
  - `runAsNonRoot` nulo virando `false`: 6;
  - sem limite superior: 1, só depois do teste do `a1fcdcc`; sem ele, a mutação sobrevivia;
  - sem checagem de fração: 1;
  - sem checagem de negativo: 2;
  - uid comparado sem converter: 7 falhas e 1 erro.
- **AC5**, `main` × branch, nos 22 charts que usam os helpers além do agent, com os values padrão e com `values/values-{dev,qa,prod}.yaml` (88 renders):
  - 85 são idênticos byte a byte;
  - os 3 restantes (`aegis-dashboard-bff` com prod, `aegis-otel-worker` e `aegis-portal` com o padrão) só diferem na anotação `aegisops.io/deploy-timestamp`, que vem da hora do render e mudou 1 s entre os dois lados.
- **AC4** (agent, com o label `helm.sh/chart` e o `checksum/config` normalizados):
  - privilegiado, com e sem machine-id, com `values-prod.yaml` mais privilegiado e com `values-staging.yaml`: idênticos;
  - não privilegiado, padrão e `values-prod.yaml`: a diferença é só o security context (pod `runAsNonRoot: false`, uid, gid e fsGroup 0; container `runAsNonRoot: false`, sem o `add: SYS_PTRACE`).
- **Checagens do CI, locais:**
  - `yamllint` sem erro;
  - `helm lint` nos 23 charts que usam os helpers;
  - `helm package` do agent 0.3.9 com 13 arquivos e nenhum de `tests/`.

## Review adversarial, rodada 1 (2026-12-11, sobre `e751929`)

Dois revisores independentes, cada um numa worktree própria e sem escrita na branch: A (Helm e Go template) e B (segurança). Achados de B 1 a 3 refeitos pelo implementador em containers descartáveis; os três se confirmam.

### Revisor B (segurança)
- **B-1, Bloqueante: o `readOnly` não vale para os submounts.** O `/host/sys` é read-only, mas o `/host/sys/fs/cgroup` (cgroup2) fica `rw`. O mount do Kubernetes não é recursivamente read-only por padrão.
  - Root sem capability grava em `cgroup.freeze`, `cgroup.kill` e `memory.max` de qualquer cgroup do nó. Um agent comprometido mata ou congela os pods e o kubelet. Com uid 65534, dá EACCES.
  - Pelo mesmo caminho entram tracefs, debugfs, configfs, pstore, `binfmt_misc` (quando montado) e audit logs em partição separada. O `binfmt_misc` não foi testado, porque não está montado na VM.
  - O T5 está errado.
- **B-2, Importante: root sem capability lê o `environ` e lê e grava a raiz de processos uid 0 sem capabilities.** São outros pods root com `drop: ALL`. O `cap_ptrace_access_check` passa porque o conjunto de capabilities do alvo também é vazio. Na prova, a variável da vítima apareceu. Vítimas com as capabilities padrão e o uid 65534 são negadas. O item 9, o T4, o SAC2 e o README estão incompletos (A-1 confirma).
- **B-3, Importante: "mesmo modelo do staging" é falso.** O security context é o mesmo, mas o DaemonSet do staging não monta `/proc`, `/sys` nem `/var/log` do host, só `/var/log/pods`. O item 8, o D1 e o T4 usam uma equivalência que não existe.
- **B-4, Menor:** o comentário de `agent.privileged` no `values.yaml` ainda manda usar capabilities em produção.
- **B-5, Menor, já existia:** `agent.privileged` aceita texto, e `"false"` renderiza o modo privilegiado.
- **B-6, Menor:** com o modo root e `tolerateMasters`, o agent lê os audit logs do control-plane.
- **Conferido:** o guard de capability não é contornável por values (texto, `--set-json`, `-0`, `--reuse-values` e `--reset-then-reuse-values`). `/proc/sys`, `sysrq-trigger` e `uevent_helper` dão EROFS. O T3 está certo.

### Revisor A (Helm)
- **A-1, Importante:** o mesmo vazamento do B-2. O AppArmor padrão do containerd libera ptrace de leitura entre containers do mesmo perfil.
- **A-2, Menor: o `set` do helm-unittest entrega float64, então o caminho int64 do `--set` não tem teste.** Sobrevivem:
  - o mutante sem `kindIs "int64"`;
  - o guard de capability comparando `toString` sem converter, que com `runAsUser: -0.0` de arquivo renderiza root com `SYS_PTRACE`. O HEAD recusa.

  Correção: um passo com `helm template` no CI.
- **A-3, Menor: os testes de "null" exercitam chave ausente,** porque o Helm apaga a chave nula. O nil real chega nos outros charts (`--set podSecurityContext.runAsNonRoot=null` no ingestor).
- **A-4, Nit:** falta teste para o `podSecurityContext` que não é map.
- **A-5, Nit:** as mensagens do helper compartilhado falam de `--reuse-values` e do modo privilegiado, o que só se aplica ao agent. O SAC1 diverge do texto.
- **A-6, Nit:**
  - "com uma capability, o container root chega ao nó" generaliza demais;
  - o argumento do D5 contra derivar `runAsNonRoot` do uid não se sustenta com o D3 presente. A exigência explícita continua defensável por outro motivo.
- **Conferido:**
  - o D5 está certo no código do Helm (`upgrade.go`, `chart.Values = oldVals`, iguais na 3.17 e na 3.19), e o `--reset-then-reuse-values` existe desde a 3.14;
  - AC5 confirmado;
  - conversões, limites e ordem de avaliação confirmados.

### Situação
B-1, B-2 e B-3 derrubam o D1 do Gate 2 (root sem capabilities com os mounts atuais). Levado ao dev em 2026-12-11 com três opções:
1. não-root com uid dedicado e initContainer só com `CAP_CHOWN` para os diretórios de estado (recomendada);
2. root sem capabilities com `recursiveReadOnly` nos mounts do host;
3. mudança no `dodo_agent`.

Aguardando a decisão para refazer o Gate 2.

## Perguntas para o Gate 2

- **Q1. D1 corrige a recomendação do Gate 1.** No Gate 1 eu propus root sem privileged com `SYS_PTRACE`. A medição do item 9 mostrou que essa combinação dá leitura e escrita na raiz do host. Esta story tira o `SYS_PTRACE` e recusa qualquer capability em container root. Perde-se `open_fds` dos processos não-root e a associação porta→processo no modo padrão.
- **Q2. Cards de acompanhamento**, para criar no Backlog depois do Gate 2, só os que o dev aprovar:
  - **a.** Modo não privilegiado em nós com SELinux enforcing (D10, T7).
  - **b.** Montar `/var/log` só quando um coletor precisa dele (T4).
  - **c.** `dodo_agent`: diretórios de estado em 0700 (T3).
  - **d.** `get.sh`: trocar `--reuse-values` por `--reset-then-reuse-values` na dica de upgrade (D11).

---

## Story History

- **#47 (`907b38c`, 2026-10-13):** corrigiu o `| default true` em booleanos dos helpers. Esta HU fecha o mesmo erro nos inteiros do `aegis.podSecurityContext`. O #47 não subiu a versão do `_library`, e esta HU segue o precedente (D9).
- **HU290 (`52b914c`, 2026-12-10):**
  - registrou o bug como B1 e o deixou para este card (Q1 dela);
  - o V6 confirmou o CrashLoop do modo padrão;
  - o T5 avisou que a correção do B1 (root sem capabilities) armaria uma fuga por symlink na origem do hostPath da identidade, e a rodada 1 do review fechou isso com a origem irmã e o SAC7;
  - a suíte `security_context_test.yaml` nasceu lá, já prevendo esta mudança de expectativas.
- **Gate 1 (2026-12-11):** track Security-Critical aprovado, HU293.
- **Medição (2026-12-11):** a fuga por `/proc/1/root` com `SYS_PTRACE` (item 9) mudou a recomendação do Gate 1 (Q1).
- **Gate 2 (2026-12-11):** aprovado como está, com o D1 (root sem capabilities). Os quatro cards do Q2 foram criados no Backlog: a. SELinux (R1ZKgh81), b. `/var/log` (OYJl7sUU), c. diretórios de estado 0700 (mFDVq41C), d. dica do `get.sh` (yQbqrJcW).
