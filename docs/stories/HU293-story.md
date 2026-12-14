# HU293 — Chart do aegis-agent: modo não privilegiado com uid dedicado e initContainer para o estado

## Contexto

| Campo | Valor |
|-------|-------|
| Card | Trello, board Dodo Monitoring: "Chart do aegis-agent roda com uid 65534 no modo não privilegiado: runAsUser 0 vira o default" (https://trello.com/c/RayJSpEr) |
| Track | **Security-Critical** (Gate 1 aprovado em 2026-12-11). Define com que uid e com quais capabilities o agent roda no nó do cliente, com `/proc`, `/sys` e `/var/log` do host montados, e põe no pod um container root que mexe em diretórios do nó |
| Repo | `dodo_helm_charts`: helpers em `charts/_library` e chart `charts/aegis-agent` (publicado em `oci://ghcr.io/oppervisiontech/charts/aegis-agent`) |
| Branch | `fix/HU293-agent-uid`, a partir de `origin/main` (`52b914c`), com o `main` de 2026-12-13 (`b0e57ee`) mergeado |
| Outros repos | Nenhuma mudança. Lidos como referência: `dodo_agent` `main` (`c5a906b`: `get.sh`, `Dockerfile`) e `develop` (`04f0e13`: coletores), `dodo_gitops` `main` (`1294066`: DaemonSet do staging) |
| Origem | Achado B1 da HU290 (Q1), confirmado no V6 daquela validação |
| Versão da story | **2.** A rodada 1 do review derrubou o D1 da versão 1 (root sem capabilities). Em 2026-12-13 o dev escolheu a opção 1: uid dedicado mais initContainer. O Gate 2 precisa ser refeito |

---

## User Story

**Como** time de plataforma da Oppervision, que distribui o agent para clientes pelo chart publicado (`get.sh --mode k8s` ou `helm install`)
**Quero** que o modo não privilegiado, o padrão do chart, rode o agent com um uid dedicado, sem root e sem capability, e que um initContainer passe a posse dos diretórios de estado para esse uid
**Para** que a instalação padrão suba e grave o estado no nó sem dar ao container do agent um caminho para o root do host, para os cgroups do nó ou para os processos de outros pods

### Deve
- Rodar o agent, no modo não privilegiado, com uid e gid dedicados (padrão 61000, configurável), `runAsNonRoot: true`, `drop: ALL` e nenhuma capability (D1).
- Pôr no pod um initContainer que passa a posse de `/var/lib/aegis-agent` e `/var/lib/aegis-agent-identity` para esse uid e fecha os dois em 0700 (D5, D6):
  - roda como root só com `CHOWN` e `DAC_OVERRIDE`;
  - usa uma imagem mínima fixada por digest;
  - não monta `/proc`, `/sys`, `/var/log` nem o token da ServiceAccount.
- Dar o grupo suplementar 0 ao agent só com o coletor de logs ligado, para ler os logs dos pods (D7).
- Corrigir o `| default 65534` do `aegis.podSecurityContext` e tirar o `runAsNonRoot: true` fixo dos dois helpers (D2, D3). Feito na versão 1; continua valendo.
- Recusar no render (D4, D8, SAC3):
  - uid 0 ou capability no container do agent, fora do modo privilegiado;
  - combinações inconsistentes;
  - os values antigos reaproveitados no upgrade.
- Testes do chart com helm-unittest, mais um passo de `helm template` no CI para os valores que chegam como int64 pelo `--set` (D11).
- Provar que os outros 22 charts que usam os helpers renderizam igual (AC8).
- Validar em k3s local:
  - instalação limpa;
  - migração do modo privilegiado e ida e volta;
  - upgrade a partir do 0.3.8;
  - provas de acesso do SAC2 e do SAC4.

### Não faz parte desta HU
- **Nós com SELinux enforcing** (D13). Card R1ZKgh81.
- **Montar `/var/log` só quando um coletor precisa dele** (T4). Card OYJl7sUU.
- **Subdiretórios de estado em 0700 pelo próprio agent.** O initContainer fecha o topo dos dois diretórios, o que cobre o T3 da versão 1 no chart. O card mFDVq41C pode ser revisto depois do merge.
- **A dica de upgrade com `--reuse-values` do `get.sh`** (D15). Card yQbqrJcW.
- **O caso B4 da HU290:** upstream em texto puro fora de loopback.
- **`agent.privileged` aceitando texto** (B-5 do review, já existia). Q4.
- **Espelhar a imagem do initContainer num registry da Oppervision.** Q3.
- **Um value para desligar o initContainer**, para quem pré-provisiona os diretórios. Fica para quando alguém pedir.
- Qualquer mudança no modo privilegiado, no `dodo_agent` ou no `dodo_gitops`.

---

## Situação atual (medida em 2026-12-11 e 2026-12-13)

### Chart (`52b914c`: chart 0.3.8, appVersion 0.3.4)
1. **Helper do pod** (`charts/_library/templates/_helpers.tpl:239-247`): `runAsNonRoot: true` fixo e `runAsUser`, `runAsGroup` e `fsGroup` com `| default 65534`. O `default` do Sprig troca qualquer valor zero pelo padrão, então o 0 do `values.yaml` vira 65534.
2. **Helper do container** (`_helpers.tpl:256-268`): `runAsNonRoot: true` fixo, `drop: ALL` e o `add` vindo de `containerSecurityContext.addCapabilities`.
3. **Values do agent** (`charts/aegis-agent/values.yaml:41-49`): `runAsUser: 0`, `runAsGroup: 0`, `fsGroup: 0` e `addCapabilities: [SYS_PTRACE]`, ou seja, root com `SYS_PTRACE`.
4. **Render atual do modo não privilegiado** (`helm template`, Helm 3.19):
   - pod com uid, gid e fsGroup 65534 e `runAsNonRoot: true`;
   - container com `readOnlyRootFilesystem: true`, `allowPrivilegeEscalation: false`, `runAsNonRoot: true`, `drop: ALL` e `add: SYS_PTRACE`.

   O modo privilegiado (`daemonset.yaml:36-41` e `:71-74`) não passa pelos helpers.
5. **O padrão não sobe.** O V6 da HU290 (k3s local, 2026-12-10) mostrou CrashLoop com "Permission denied (os error 13)" nas três variantes, inclusive a combinação padrão (`privileged: false`, `mountHostMachineId: true`). O kubelet cria os hostPath `DirectoryOrCreate` com dono root e modo 0755, e o `fsGroup` não vale para hostPath.
6. **Quem instala o padrão e a imagem.**
   - O `get.sh --mode k8s` (`dodo_agent`, `get.sh:23` e `:863-900`) instala o chart OCI sem `--version` e sem `agent.privileged`.
   - A imagem do agent é distroless static, sem `USER` e sem shell (`Dockerfile:85`). Quem decide o uid é o chart, e um initContainer precisa de outra imagem.
   - A imagem 0.3.4 só tem amd64, com 9,3 MB comprimidos.
7. **Os outros charts.** 23 charts usam o `aegis.podSecurityContext` e 19 usam o `aegis.containerSecurityContext`.
   - Fora o agent, todos passam uid diferente de 0, e nenhum adiciona capability.
   - Os uids em uso: 65534 (17 charts), 1000 (2), 70 (2), 1001, 101 e 999.
8. **Staging não serve de modelo.** O DaemonSet do `dodo_gitops` (`clusters/staging/apps/aegis-agent/daemonset.yaml:74-79`) roda como root sem capabilities, mas monta só `/var/log/pods` do host, sem `/proc`, `/sys` nem `/var/log`. A exposição é outra; a versão 1 desta story errou ao chamar de "mesmo modelo" (B-3).

### Medição: o que cada contexto alcança no host
9. Docker local, 2026-12-11. Containers descartáveis com `/proc` e `/sys` do host montados read-only, rootfs read-only, `no-new-privileges` e `drop ALL`. As linhas 2 e 3 vêm do review (B-1, B-2), refeitas pelo implementador.

   | Contexto | `/host/proc/1/root` (raiz do host) | `environ` e raiz de um processo root sem capability (outro pod) | `cgroup.freeze`, `cgroup.kill` e `memory.max` em `/host/sys/fs/cgroup` |
   |----------|-----------------------------------|----------------------------------------------------------------|-------------------------------------------------------------------------|
   | uid 0 + `SYS_PTRACE` (values do 0.3.8) | **lê e grava** | não medido; a capability cobre a linha de baixo | não medido; idem |
   | uid 0 sem capability (D1 da versão 1) | negado | **lê** (B-2) | **grava** (B-1) |
   | uid 65534 | negado | negado pelo uid; a confirmar no V3 | negado (EACCES) |

   - **Links mágicos.** O `readOnly` do mount não protege `/proc/<pid>/root`, que aponta para a raiz do processo, fora do mount.
   - **Submounts.** O mount do Kubernetes não é recursivamente read-only. O cgroup2 em `/host/sys/fs/cgroup` fica gravável, e pelo mesmo caminho entram tracefs, debugfs, configfs, pstore e, quando montado, `binfmt_misc` em `/host/proc/sys/fs`.
   - **A checagem de acesso a outro processo.** O kernel libera `environ`, `fd` e `root` (`ptrace_may_access`, modo leitura) quando uid e gid primários batem (real, efetivo e salvo), ou com `CAP_SYS_PTRACE`. Grupos suplementares não entram. Por isso root sem capability lê os processos root sem capability (B-2), e um uid que só o agent usa não lê nenhum outro.
   - **Cgroups.** Os arquivos de controle são root:root 0644 ou 0200, e só o dono grava. Um uid diferente de 0 não grava, nem com o grupo 0.
   - **Capabilities em não-root.** Container não-root não recebe capability adicionada: o Kubernetes não define ambient capabilities, e o `no-new-privileges` bloqueia as de arquivo.
   - **Conclusão:** com os mounts atuais, só um uid diferente de 0, que nenhum outro processo do nó use, fecha os três caminhos.

### Agent (`dodo_agent` `develop`, `04f0e13`)
10. **O que os coletores leem do nó.** Quase tudo é legível por todos:
    - `/proc/<pid>/{stat,status,cmdline,comm}`, `/proc/1/cgroup`, `/proc/{cpuinfo,meminfo,stat,loadavg}` e `/proc/sys/kernel/*`;
    - `/sys/class/dmi/id/sys_vendor` (0444);
    - o disco usa `/proc/mounts` e `statvfs` no próprio namespace.

    Nada lê `environ`, `exe` nem `/proc/<pid>/root`. Dependem do uid:
    - a contagem de `/proc/<pid>/fd` (`crates/agent-platform/src/linux/mod.rs:767-771`), que vira `-1` em erro;
    - o `readlink` dos fds para achar o processo de uma porta (`find_pid_for_inode`, `:123-158`), que devolve `None` em erro;
    - os logs dos pods (`agent.collectors.logs`, desligado por padrão). `/host/var/log/containers/*.log` são symlinks para `/var/log/pods/...`, arquivos que o containerd cria como 0640 root:root (a confirmar no V8).
11. **Gravação do estado.**
    - `agent-id`, certificados e buffer ficam em `/var/lib/aegis-agent`.
    - O `host-id` fica em `/var/lib/aegis`, com origem `/var/lib/aegis-agent-identity` no nó (HU290).
    - Os dois hostPath são `DirectoryOrCreate` e nascem root 0755; o `fsGroup` não vale para eles.
    - Com `buffer.type: pvc`, o buffer vai para uma PVC.
12. **Quem mais usa esses caminhos no nó.** Os modos serviço e Docker do `get.sh` usam `/var/lib/aegis` do nó (`get.sh:32-34`), com um usuário de sistema (`useradd --system`, uid abaixo de 1000). Nenhum usa `/var/lib/aegis-agent` nem `/var/lib/aegis-agent-identity`.

### Faixas de uid (systemd.io, "Users, Groups, UIDs and GIDs on systemd Systems")
13. Segundo o documento:
    - 0: root;
    - 1 a 999: usuários de sistema;
    - 1000 a 60000: usuários comuns, inclusive os de LDAP;
    - 60001 a 60513: systemd-homed;
    - 60514 a 60577: usuários do host no nspawn;
    - 60578 a 60705: usuários dinâmicos do greeter;
    - **60706 a 61183: sem uso;**
    - 61184 a 65519: `DynamicUser`;
    - 65520 a 65533: sem uso;
    - 65534: nobody;
    - de 524288 em diante: containers do nspawn.

    O documento não reserva faixa para uids fixos de containers. Imagens comuns usam 65532 (distroless `nonroot`), 65534, 10001, 1337 (proxy do Istio), 1000 e 999.

### CI e publicação
14. O job `template` (`helm-ci.yml:67-100`) falha se o `helm template` falhar, com os values padrão e com `values/values-{dev,qa,prod}.yaml`. Um `fail` do template que dispare nos padrões quebra o CI. O `security-scan` (kubesec) só avisa.
15. O job `unittest` (`helm-ci.yml:103-122`) roda o helm-unittest v0.6.2 nos charts com `tests/`. O `set` do helm-unittest entrega números como float64, então o caminho int64 do `--set` não tem teste (A-2).
16. O `helm-publish.yml` publica a cada push em `main` que toca `charts/aegis-agent/**` e pula versão já publicada.
17. O `_library` está em 0.1.0 e é dependência `file://` de todos os charts. O #47 mudou os helpers sem subir essa versão.

---

## Decisões Técnicas

| # | Decisão | Justificativa | Referência |
|---|---------|---------------|------------|
| D1 | **Modo não privilegiado = uid dedicado, sem root e sem capability:**<br>- pod: `runAsUser`, `runAsGroup` e `fsGroup` 61000, `runAsNonRoot: true`, `seccompProfile: RuntimeDefault`;<br>- container: `drop: ALL` sem `add`, `readOnlyRootFilesystem: true`, `allowPrivilegeEscalation: false`;<br>- o uid é configurável e precisa ser exclusivo do agent no nó | Fecha os três caminhos do item 9:<br>- sem capability, `/proc/1/root` fica negado;<br>- com um uid que nenhum outro processo usa, `environ`, `fd` e raiz de outros processos ficam negados;<br>- sem ser dono, não grava nos cgroups.<br>O 61000 está na faixa que o systemd deixa sem uso (item 13), longe dos usuários comuns, dos uids dinâmicos, do 65532 e do 65534, e nenhum chart do repo o usa (item 7). O chart não tem como saber se outro processo do nó usa o mesmo uid; o values e o README pedem isso ao operador (T8).<br>**Custo:** `open_fds` e porta→processo de todos os processos (item 10). Quem precisar usa o modo privilegiado.<br>**Rejeitadas:**<br>(a) root com `SYS_PTRACE` (values do 0.3.8): lê e grava a raiz do host;<br>(b) root sem capability (D1 da versão 1): grava nos cgroups do nó e lê processos root sem capability (B-1, B-2);<br>(c) root sem capability com `recursiveReadOnly`: fecha o B-1, não o B-2, e exige Kubernetes 1.30 ou mais novo com containerd 2.0 nos nós do cliente;<br>(d) uid 65534: é o nobody do nó e o uid de 17 charts do repo; o agent leria `environ` e raiz de todos esses processos;<br>(e) privilegiado por padrão: root no nó em toda instalação;<br>(f) mudança no `dodo_agent` (opção 3 de 2026-12-11): fora deste repo e dependente de release do agent | `values.yaml`, `daemonset.yaml` |
| D2 | **`aegis.podSecurityContext` respeita os values** (feito na versão 1):<br>- **`runAsUser`, `runAsGroup` e `fsGroup`:** chave ausente ou nula vira 65534. Presente, precisa ser inteiro entre 0 e 2147483647, e sai como inteiro; senão, `fail`.<br>- **`runAsNonRoot`:** ausente ou nulo vira `true`; presente, precisa ser booleano, senão `fail`.<br>- **Consistência:** `runAsNonRoot` verdadeiro com `runAsUser: 0` dá `fail` | `hasKey`/`kindIs` no lugar de `default`, que trata 0 e `false` como ausentes (#47). Os outros charts renderizam igual (AC8).<br>Validar o tipo impede que um `--set-string` compare como texto e passe pelos guards, e que `int "abc"` vire 0.<br>O `fail` no render troca o `CreateContainerConfigError` do kubelet por um erro no `helm install` ou `upgrade`, antes de aplicar qualquer coisa.<br>Rejeitado: derivar `runAsNonRoot` do uid. Rodar como root deve ser escolha explícita nos values; sem a chave, um `runAsUser: 0` herdado, por exemplo pelo `--reuse-values`, viraria root sem ninguém pedir (A-6) | `_library/templates/_helpers.tpl` |
| D3 | **`aegis.containerSecurityContext`** (feito na versão 1):<br>- `runAsNonRoot` vem da mesma fonte do D2, sem value próprio no container;<br>- com uid 0 no pod, `addCapabilities` precisa estar vazio, senão `fail`;<br>- **as mensagens do helper compartilhado ficam genéricas** (A-5): não citam `--reuse-values` nem `agent.privileged`, que só existem no agent | Capability em container root é o caminho do item 9, e a regra vale para qualquer chart. As mensagens específicas do agent ficam no D4.<br>Rejeitada: lista de capabilities proibidas, que sempre esquece uma | `_library/templates/_helpers.tpl` |
| D4 | **Guards do agent fora do modo privilegiado**, num helper do próprio chart, chamado pelo `daemonset.yaml`:<br>- `podSecurityContext.runAsUser`, `runAsGroup` ou `fsGroup` 0: `fail` (rodada 2: o grupo 0 só entra pelo D7);<br>- `runAsUser` 65534, que é também o valor de um `runAsUser` ausente ou nulo: `fail` (rodada 2: o D1 d rejeita o nobody);<br>- `podSecurityContext` que não é map, inclusive `false` e `""`: `fail`;<br>- `containerSecurityContext.addCapabilities` com qualquer item: `fail`;<br>- as mensagens citam o uid exclusivo e o `agent.privileged`, e as de id 0 e de capability, o `--reset-then-reuse-values` | Root sem privileged é o caso (b) do D1, que parece mais seguro do que é. Capability em container não-root não tem efeito (item 9) e daria a impressão de coleta completa. Ficam dois modos claros: uid dedicado ou privilegiado.<br>Os guards são do agent, não do helper, porque os outros charts não têm modo privilegiado. Usam a leitura validada do D2, então texto, `-0.0` e int64 têm o mesmo tratamento | `templates/_helpers.tpl` (novo), `daemonset.yaml` |
| D5 | **initContainer `prepare-state`:**<br>- security context fixo no template, fora dos values: `runAsUser: 0`, `runAsGroup: 0`, `runAsNonRoot: false`, `readOnlyRootFilesystem: true`, `allowPrivilegeEscalation: false`, `drop: ALL` e `add: [CHOWN, DAC_OVERRIDE]`;<br>- monta só `buffer` em `/state/agent` e `host-identity` em `/state/identity`, mais um `emptyDir` vazio no caminho do token da ServiceAccount;<br>- comando fixo (Dev Notes): para cada diretório, se o topo não é do uid com modo 0700, `chown -h 0:0` e `chmod 0700`; depois, `find -xdev` com `chown -h` só no que não é do uid e do gid do agent e é diretório ou arquivo com um link só; se sobrar algo de outro dono, o init falha;<br>- uid e gid chegam por env, já validados pelo D2;<br>- `resources` pequenos, em `stateInit.resources`;<br>- qualquer erro termina o init com código diferente de 0, e o agent não sobe | O kubelet cria os hostPath como root 0755, e o `fsGroup` não vale para eles (item 11). Alguém root precisa passar a posse.<br>- Root com `CHOWN` muda o dono de qualquer arquivo.<br>- O `chmod` vem antes do `chown`, enquanto root ainda é dono, porque sem `FOWNER` só o dono troca o modo.<br>- O `DAC_OVERRIDE` deixa o init entrar em subdiretórios que já são do agent (0700). Isso acontece em todo início depois do primeiro, quando o uid muda e na volta do modo privilegiado, que grava arquivos root dentro da árvore do agent. Sem ele, o init não confere nem conserta o que está lá dentro.<br>- `chown -h` e o `find`, que não segue links, impedem que um symlink plantado redirecione o `chown`; `-xdev` não sai do volume.<br>- Hardlink para um arquivo do nó não é possível a partir do container do agent: o `link()` entre mounts dá `EXDEV`. Um processo do nó com o mesmo uid consegue, com `fs.protected_hardlinks` desligado (rodada 2, A-4). Por isso o `chown` só pega diretório ou arquivo com um link só, e o init falha, listando os arquivos, se sobrar algo de outro dono.<br>- O `chown` limpa setuid e setgid dos arquivos que o `find` seleciona, também quando quem chama é root (chown(2)). Root sem `FOWNER` não consegue dar `chown` num arquivo setuid de outro dono, porque o kernel trata a limpeza como chmod (medido no busybox 1.38): o setuid de arquivo do próprio uid do agent fica, e só dá esse uid.<br>- Sem o token, uma imagem adulterada no init não fala com a API do cluster. O admission controller de ServiceAccount não monta o token num container que já tem um mount nesse caminho.<br>**Rejeitadas:**<br>(a) só `CHOWN`, em duas passadas (passar os diretórios para root de cima para baixo e devolver de baixo para cima): muda dono e modo de todos os diretórios a cada início e depende da ordem de execução do `find`;<br>(b) `DAC_READ_SEARCH`: libera `open_by_handle_at`, que abre qualquer arquivo do sistema de arquivos do nó a partir do hostPath (Shocker);<br>(c) a imagem do agent: distroless, sem shell nem `chown` (item 6);<br>(d) init privilegiado ou com `/proc` do host;<br>(e) `chown` só do topo: depois do modo privilegiado, `agent-id`, certificados e buffer continuariam root 0600, ilegíveis para o agent | `daemonset.yaml`, `templates/_helpers.tpl` |
| D6 | **Imagem do init:** `docker.io/library/busybox:1.38.0`, fixada pelo digest do índice multi-arch (`sha256:a46257e06c82ad85242d0d38077d0a52d9896389ca60a1a59d3463db586e5fa4`), em `stateInit.image` (`repository`, `tag`, `digest`, `pullPolicy`). Com `digest` vazio, sai `repository:tag`. Imagem e `imagePullPolicy` saem entre aspas; o digest precisa ser `sha256:` com 64 hex, e o `pullPolicy`, `Always`, `IfNotPresent` ou `Never` (rodada 2) | Imagem oficial, 1,9 MB comprimidos em arm64 e 2,2 MB em amd64, nove arquiteturas, só binário estático. Tem o que o script usa: `sh`, `find` com `-user`, `-group`, `-xdev` e `-exec {} +`, `chown -h`, `chmod` e `stat`. A 1.38.0 é a tag mais nova em 2026-12-13.<br>O agent já vem do Docker Hub (`image.repository`). O digest impede troca silenciosa da tag. Quem espelha copia o índice e mantém o digest, ou troca os values.<br>Rejeitadas: alpine (maior, com gerenciador de pacotes) e imagem própria no GHCR (exige pipeline de build e de atualização; Q3) | `values.yaml` |
| D7 | **Grupo suplementar 0 só com `agent.collectors.logs.enabled`:** `supplementalGroups: [0]` no pod, posto pelo `daemonset.yaml`, fora do helper compartilhado | Os logs dos pods são 0640 root:root (item 10). Os mounts `varlogpods` e `dockercontainers` já usam a mesma condição.<br>O grupo 0 não entra na checagem de acesso a outros processos (item 9) e não grava em arquivo 0644. Com o coletor desligado, o agent não lê os arquivos 0640 root:root de `/var/log` e `/sys`.<br>Rejeitados: grupo 0 sempre; `runAsGroup: 0`, que também poria o grupo 0 nos arquivos que o agent cria | `daemonset.yaml` |
| D8 | **Upgrade com `--reuse-values` a partir do 0.3.8 ou anterior falha fechado** | Com `--reuse-values`, o Helm 3 renderiza com os values do release anterior (A-6 conferiu `upgrade.go`): `runAsUser: 0` sem `runAsNonRoot`, `addCapabilities: [SYS_PTRACE]` e nenhum `stateInit`. O D4 para no primeiro, antes do D2 e do init. Se faltar só o `stateInit`, o template falha com mensagem (`required`), nunca com nil pointer. Isso vale do 0.3.6 ao 0.3.8; de versões anteriores, que não tinham `workflows`, o `rbac.yaml` falha antes com nil pointer (rodada 2, B-5). Nos dois casos, nada é aplicado.<br>O README indica `helm upgrade` sem `--reuse-values` ou com `--reset-then-reuse-values` (Helm 3.14 ou mais novo). O V7 confirma | SAC3, README |
| D9 | **O modo privilegiado não muda:** sem initContainer, sem grupo suplementar, sem os guards do D4 | O branch `agent.privileged` do `daemonset.yaml` monta o próprio security context e já roda como root com todas as capabilities | `daemonset.yaml:36-41`, `:71-74` |
| D10 | **Os outros charts renderizam byte a byte igual** | Só o `_library` muda fora do agent. Contra o `main`, o diff dele traz o D2 e o D3 inteiros, porque a versão 1 nunca foi mergeada; o render dos outros charts não muda. Provado por diff do render de `main` e da branch para todos os charts que não são library, com os values padrão e com `values/values-{dev,qa,prod}.yaml` | AC8 |
| D11 | **Testes:**<br>- `security_context_test.yaml`: expectativas do modo não privilegiado (uid 61000) e o pod com o init; o cabeçalho registra a mudança;<br>- `pod_security_context_test.yaml`: os casos do helper, mais `-0.0` com capability (A-2) e `podSecurityContext` que não é map (A-4);<br>- `state_init_test.yaml` (nova): init, guards do D4, grupo 0 e imagem;<br>- `scripts/render-checks.sh` (novo): `helm template` com `--set` (int64) e com `--set ...=null` num chart que não é o agent (nil real, A-3). Roda no job `unittest` do CI e no `make test` | O helm-unittest só entrega float64 e apaga chaves nulas (A-2, A-3). O script cobre os dois buracos com o Helm de verdade, como o CI usa. O `.helmignore` do agent já exclui `/tests/`, e o script fica fora dos charts | `tests/`, `scripts/`, `helm-ci.yml`, `Makefile` |
| D12 | **Chart do agent de 0.3.8 para 0.4.0, com `appVersion` igual. O `_library` fica em 0.1.0** | O pod ganha uma imagem e um container root novos, e o uid muda: quem espelha imagens ou tem política de admissão precisa agir. Antes da 1.0, mudança que exige ação sobe o minor. O 0.3.9 da versão 1 nunca foi publicado. O `_library` segue o precedente do #47 (item 17) | `Chart.yaml` |
| D13 | **SELinux fora do escopo** | Em nó com SELinux enforcing, `container_t` não grava nem muda o dono em `var_lib_t`. O init falha com o pod em `Init:Error`, em vez do CrashLoop do agent. É a mesma limitação do volume atual (HU290 D5). O README avisa, e o card R1ZKgh81 trata | README |
| D14 | **O uid exclusivo é responsabilidade do operador** | O chart não enxerga os processos do nó. O padrão fica numa faixa que distribuições, systemd e imagens comuns não usam (D1), e o values e o README explicam o motivo (SAC6) | `values.yaml`, README |
| D15 | **O `get.sh` não muda nesta HU** | Ele instala a última versão do chart, sem `--reuse-values`. A dica impressa em `get.sh:975` usa `--reuse-values`: funciona entre versões 0.4.0 ou mais novas, e de 0.3.8 ou anterior falha fechado (D8). O ajuste vai para o card yQbqrJcW | — |

---

## Threat Assessment (STRIDE)

| # | Ameaça | Cenário | Risco | Mitigação |
|---|--------|---------|-------|-----------|
| T1 | Elevation of Privilege | Quem compromete o container do agent (RCE, imagem adulterada) chega ao root do nó:<br>- por `/host/proc/<pid>/root` com `SYS_PTRACE` (item 9);<br>- por `open_by_handle_at` (`DAC_READ_SEARCH`);<br>- por `mount` (`SYS_ADMIN`) | **Alto** com root e uma capability | D1: sem root e sem capability. D3 e D4 recusam capability e uid 0. SAC1 e SAC2 |
| T2 | Tampering / DoS | O agent comprometido grava nos submounts graváveis:<br>- `cgroup.kill`, `cgroup.freeze` e `memory.max` em `/host/sys/fs/cgroup`, e mata ou congela pods e o kubelet;<br>- `binfmt_misc`, tracefs ou debugfs, quando montados | **Alto** com root (B-1) | D1: os arquivos são do root, com escrita só para o dono. D7: o grupo 0 não dá escrita. SAC2 prova com `find -writable` e com o controle root |
| T3 | Information Disclosure | O agent comprometido lê `environ` (segredos em variáveis), fds e a raiz de outros processos | **Alto** com root sem capability (B-2) | D1: uid exclusivo, e grupo suplementar não conta. SAC2, com vítimas root sem capability e uid 65534. O resíduo é o T8 |
| T4 | Information Disclosure | O que continua legível:<br>- os arquivos 0444 e 0644 dos mounts: `cmdline` de todos os processos, o que `/var/log` deixa aberto para todos, a maior parte de `/sys`;<br>- com o coletor de logs, também os 0640 root:root de `/var/log`, que incluem os logs dos pods (por design) e outros logs com esse modo | Médio | Sem o coletor de logs, sem grupo 0 (D7). Os audit logs do control plane, em geral 0600, ficam fora (B-6). Card OYJl7sUU. README (SAC6) |
| T5 | Elevation of Privilege (nó) | O agent comprometido deixa um binário setuid nos hostPath para um usuário local do nó executar | Baixo | Os arquivos do agent são do uid 61000: setuid daria 61000, não root. O topo fica 0700, e usuários locais não entram. O `chown` do init limpa o setuid dos arquivos de root (modo privilegiado); o de arquivo do próprio uid do agent fica, porque limpá-lo exigiria `FOWNER` |
| T6 | Elevation of Privilege (init) | O init roda como root com `CHOWN` e `DAC_OVERRIDE` sobre diretórios que o agent, talvez comprometido, controla: symlink, nome estranho, diretório 0000, troca de componente durante o `find` | Baixo | `chown -h`, `find` sem seguir links, `-exec` sem shell e `-xdev`. O init só vê os dois diretórios, com rootfs read-only. Do container do agent, hardlink para arquivo do nó dá `EXDEV`; de um processo do nó com o mesmo uid, o init recusa (D5, T8).<br>A troca de um componente intermediário por symlink durante o `find` é possível (rodada 2, A-5: reproduzida em 108 execuções no busybox). Precisa de alguém escrevendo no estado enquanto o init roda: no modo PVC, o mesmo claim é usado pelos agents de todos os nós; dois releases no mesmo nó usam os mesmos hostPath; ou um processo do nó com o mesmo uid. O `chown` fica no mount namespace do init, então o pior caso é um arquivo do próprio pod, como o `/etc/hosts`, o único mount gravável do init além do estado. SAC4 |
| T7 | Tampering (supply chain) | Uma imagem do init adulterada roda como root com a chave privada do agent ao alcance | Médio | Digest fixo da imagem oficial (D6). Sem token da ServiceAccount (D5). A NetworkPolicy padrão do pod vale para o init, mas libera saída em 443 para qualquer destino, então não impede vazamento. Uma imagem adulterada também poderia deixar um setuid root no hostPath e abrir o topo para usuários do nó; o digest fixo é a defesa. Q3 propõe espelho próprio |
| T8 | Information Disclosure e Elevation of Privilege | Outro processo do nó usa o mesmo uid do agent: um lê o outro, e esse processo poderia pôr um hardlink de arquivo do nó no estado para o init entregar | Baixo | Padrão fora das faixas usadas (item 13), e o 65534 é recusado (D4). O values e o README pedem uid exclusivo (D14). O init não entrega arquivo com outros links (D5); entre o `find` e o `chown` sobra uma janela de corrida, que exige esse processo e `fs.protected_hardlinks` desligado (o systemd liga). Resíduo do operador |
| T9 | Elevation of Privilege | Values antigos voltam no upgrade: `--reuse-values`, values fixados em GitOps (Flux, Argo) com `SYS_PTRACE` ou uid 0, ou um `-f` copiado do `values.yaml` antigo | **Alto** | D2, D3 e D4 falham fechado no render (D8). SAC3 e V7 |
| T10 | Denial of Service | Os guards recusam a instalação ou o upgrade de quem tem values próprios (capability, uid 0, `--reuse-values`, uid como texto) | Médio, no primeiro upgrade | Falha antes de aplicar, e os pods atuais continuam rodando. A mensagem diz qual value mudar. Nota de upgrade no README (SAC6) |
| T11 | Denial of Service | Cluster sem acesso ao Docker Hub, ou com política de admissão que barra container root ou capability: o init não sobe, e o agent também não | Médio nesses clusters | A imagem é configurável. O README lista a imagem a espelhar e o que o init pede. Nota de upgrade do 0.4.0 |
| T12 | Denial of Service (funcional) | O init falha em nó com SELinux enforcing, em PVC NFS com root squash ou em hostPath read-only, e o pod fica em `Init:Error` | Médio em RHEL e afins | Visível no status do pod. SELinux fora do escopo (D13, card R1ZKgh81). README |
| T13 | Spoofing / Repudiation | A migração muda a identidade do host | — | O init só muda dono e modo, nunca o conteúdo. `agent-id` e `host-id` iguais antes e depois (AC10) |
| T14 | Denial of Service (vagas) | Agents em CrashLoop no modo padrão nunca chegaram ao enrollment. Depois do upgrade, sobem e ocupam vagas do plano | Baixo (é o funcionamento esperado) | O README avisa que os nós passam a aparecer em Hosts e a contar no limite do plano |

---

## Acceptance Criteria

### AC1 — Padrão do modo não privilegiado
**DADO** o chart do agent sem nenhum `set`, e também com `identity.mountHostMachineId` `true` e `false` e `buffer.type` `hostPath` e `pvc`
**QUANDO** o `daemonset.yaml` é renderizado
**ENTÃO**:
- o security context do pod é exatamente `{runAsNonRoot: true, runAsUser: 61000, runAsGroup: 61000, fsGroup: 61000, seccompProfile: {type: RuntimeDefault}}`, sem `supplementalGroups`;
- o do container `agent` é exatamente `{readOnlyRootFilesystem: true, allowPrivilegeEscalation: false, runAsNonRoot: true, capabilities: {drop: [ALL]}}`.

### AC2 — Grupo 0 só com o coletor de logs
**DADO** `agent.collectors.logs.enabled` `true`, e depois `false`
**QUANDO** o chart é renderizado
**ENTÃO** com `true`, o pod tem `supplementalGroups: [0]`, e o resto fica igual ao AC1; com `false`, não há `supplementalGroups`.

### AC3 — O initContainer
**DADO** o chart sem `set`, e também com o coletor de logs, com `buffer.type: pvc` e com e sem machine-id
**QUANDO** o chart é renderizado
**ENTÃO** há exatamente um initContainer, `prepare-state`, com:
- imagem `docker.io/library/busybox:1.38.0@sha256:a46257e06c82ad85242d0d38077d0a52d9896389ca60a1a59d3463db586e5fa4`;
- security context exatamente `{runAsUser: 0, runAsGroup: 0, runAsNonRoot: false, readOnlyRootFilesystem: true, allowPrivilegeEscalation: false, capabilities: {drop: [ALL], add: [CHOWN, DAC_OVERRIDE]}}`;
- exatamente três mounts: `buffer` em `/state/agent`, `host-identity` em `/state/identity` e o `emptyDir` no caminho do token, read-only;
- env com o uid e o gid do pod, sem `envFrom` nem referência a Secret.

Com `podSecurityContext.runAsUser: 1234` e `runAsGroup: 1234`, o env do init leva 1234.

### AC4 — O helper respeita o que foi definido
**DADO** os values do pod com `runAsUser`, `runAsGroup` e `fsGroup` em 1000, e depois com cada um ausente ou nulo
**QUANDO** o chart é renderizado com `runAsNonRoot` ausente
**ENTÃO**:
- o valor definido sai como inteiro (1000), e o ausente ou nulo vira 65534;
- `runAsNonRoot` sai `true` no pod e no container;
- isso vale para valores vindos de arquivo (float64) e de `--set` (int64, no `render-checks.sh`).

### AC5 — Combinação inválida falha no render
**DADO** cada um destes casos, fora do modo privilegiado:
- `runAsUser: 0` como inteiro, `-0.0` ou int64 por `--set`, com `runAsNonRoot` ausente, `true` ou `false`;
- `addCapabilities` com qualquer item, em lista ou texto, com qualquer uid;
- `runAsUser` como texto, negativo, fracionário ou acima de 2147483647;
- `runAsNonRoot` como texto;
- `podSecurityContext` que não é map;
- `stateInit.image.repository` vazio ou ausente.

**QUANDO** o chart é renderizado
**ENTÃO** o `helm template` falha, e a mensagem cita o value e o que fazer.

### AC6 — Imagem do init configurável
**DADO** `stateInit.image` com `repository`, `tag` e `digest` trocados, e depois com `digest` vazio
**QUANDO** o chart é renderizado
**ENTÃO** a imagem do init usa os três valores, e com `digest` vazio sai `repository:tag`.

### AC7 — Modo privilegiado igual
**DADO** `agent.privileged: true`, com e sem machine-id e com o coletor de logs
**QUANDO** o render da branch é comparado com o de `main`
**ENTÃO** são idênticos: sem initContainer, sem `supplementalGroups`, e o security context de sempre (`runAsUser/runAsGroup/fsGroup: 0`, `privileged: true`, `readOnlyRootFilesystem: false`). Só mudam o label `helm.sh/chart` e o `checksum/config`, que é calculado sobre o configmap com esse label.

### AC8 — Os outros charts não mudam
**DADO** todos os charts que não são library, menos o `aegis-agent`
**QUANDO** cada um é renderizado em `main` e na branch, com os values padrão e com `values/values-dev.yaml`, `values-qa.yaml` e `values-prod.yaml`
**ENTÃO** o `diff` é vazio em todos, fora a anotação `aegisops.io/deploy-timestamp`, que vem da hora do render.

### AC9 — A instalação padrão sobe num cluster limpo (V2)
**DADO** um cluster descartável sem estado do agent no nó
**QUANDO** o chart da branch é instalado com os padrões do `get.sh`, sem `agent.privileged`
**ENTÃO**:
- o init termina com código 0, e o pod fica `Running`, sem restart, por 5 minutos;
- no nó, `/var/lib/aegis-agent` e `/var/lib/aegis-agent-identity` são 61000:61000 com modo 0700, e `agent-id`, `host-id` e o buffer existem com dono 61000;
- o processo do agent tem `Uid` e `Gid` 61000, `Groups` sem o 0 e `CapEff` zerado;
- o log do agent não tem "Permission denied".

### AC10 — Migração do modo privilegiado e ida e volta (V5, V6)
**DADO** o chart 0.3.8 instalado com `agent.privileged=true`, com o estado gravado por root
**QUANDO** o release passa para a branch no modo padrão, depois para `agent.privileged=true` e de novo para o padrão
**ENTÃO**:
- a cada volta ao padrão, toda a árvore dos dois diretórios fica 61000:61000 (`find ! -user 61000 -o ! -group 61000` vazio, rodado no nó);
- o sha256 de `agent-id` e `host-id` é o mesmo em todas as etapas;
- o pod fica `Running` em todas.

### AC11 — Upgrade a partir do 0.3.8 padrão (V1, V7)
**DADO** o chart 0.3.8 instalado no modo padrão, em CrashLoop (o bug reproduzido)
**QUANDO** o release é atualizado para a branch
**ENTÃO**:
- com `helm upgrade` sem `--reuse-values`, o pod sobe como no AC9;
- com `--reuse-values`, o `helm upgrade` falha com a mensagem do D4 (uid 0 no modo não privilegiado, com a dica do `--reset-then-reuse-values`), e nada muda no cluster;
- com `--reset-then-reuse-values`, o upgrade passa.

### AC12 — O coletor de logs lê os logs dos pods (V8)
**DADO** a branch com `agent.collectors.logs.enabled=true` e um pod que escreve no stdout, no mesmo nó
**QUANDO** o agent roda por 2 minutos
**ENTÃO** o processo do agent tem o 0 em `Groups`, mantém aberto o arquivo de log desse pod (fd para `/var/log/pods/...`, visto do nó) e não registra "Permission denied".

### AC13 — CI e pacote
**DADO** o PR
**QUANDO** o CI roda
**ENTÃO**:
- os jobs `yaml-lint`, `lint`, `template` (dev, qa e prod), `unittest` (com o `render-checks.sh`) e `security-scan` passam;
- o `Chart.yaml` do agent tem `version: 0.4.0`;
- `helm package charts/aegis-agent` gera um pacote sem `tests/`.

---

## Security Acceptance Criteria

### SAC1 — Nem root nem capability no container do agent
**DADO** `agent.privileged` ausente ou `false`
**QUANDO** os values pedem uid 0 (inteiro, `-0.0`, `--set` ou `--set-string`) ou qualquer capability (`SYS_PTRACE`, `DAC_READ_SEARCH`, `SYS_ADMIN`, `NET_RAW`, em lista ou texto)
**ENTÃO** o render falha, e a mensagem cita o uid exclusivo e o `agent.privileged`. Nos outros charts, capability com uid 0 falha (D3), e com uid diferente de 0 continua no `add`, como hoje.

### SAC2 — O agent não alcança o root, os cgroups nem os outros processos do nó (V3)
**DADO**:
- o chart da branch no k3s local;
- um pod de prova com o security context e os mounts do render, com e sem o grupo 0;
- no mesmo nó, duas vítimas: um pod root com `drop: ALL` e um pod com uid 65534, cada um com uma variável de ambiente marcadora

**QUANDO** o pod de prova tenta os acessos
**ENTÃO**:
- `/host/proc/1/root` e `/host/proc/1/environ` são negados, e também `environ` e `root` das duas vítimas;
- gravar em `cgroup.freeze` e `memory.max` do cgroup da vítima root é negado;
- `find /host/sys /host/proc/sys /host/var/log -writable` não lista nada;
- o `CapEff` do processo é zero;
- **controle:** o mesmo pod como root sem capability (o D1 da versão 1) lê o `environ` da vítima root e grava o `cgroup.freeze` dela, o que reproduz o B-1 e o B-2 e prova que o teste detecta o acesso. A vítima é descongelada, e todos os pods são apagados em seguida.

### SAC3 — Values antigos falham fechado
**DADO** os padrões do 0.3.8 (`runAsUser: 0` sem `runAsNonRoot`, e `addCapabilities: [SYS_PTRACE]`), simulados no teste e reaproveitados de verdade por `--reuse-values` no V7
**QUANDO** o chart da branch é renderizado ou aplicado
**ENTÃO** falha. Com `runAsNonRoot: false` acrescentado, ainda falha pelo D4 (uid 0). Com `runAsUser` trocado e a capability mantida, falha pelo D4 (capability). Em nenhum caso sai um pod root fora do modo privilegiado nem um container com capability.

### SAC4 — O initContainer fica confinado (render e V4)
**DADO** o render da branch e o pod admitido no k3s local
**QUANDO** o init é inspecionado e exercitado
**ENTÃO**:
- **no render:**
  - as capabilities são exatamente `CHOWN` e `DAC_OVERRIDE`, sem `DAC_READ_SEARCH`, `SYS_ADMIN`, `SYS_PTRACE` nem `FOWNER`;
  - não há mount além dos três do AC3;
  - nenhum value muda o comando nem o security context do init, nem acrescenta campos a ele (imagem e `pullPolicy` entre aspas e validados);
- **no pod admitido**, os mounts do init são os três do render, sem o volume do token;
- **symlink:** um link plantado pelo nó em `/var/lib/aegis-agent`, apontando para `/etc/hosts`, termina com dono 61000 no próprio link, e o `etc-hosts` do pod no nó (`/var/lib/kubelet/pods/<uid>/etc-hosts`) continua root. O `/etc/hostname` não serve: é montado read-only no init, e um `chown` que seguisse o link daria `EROFS` (rodada 2, A-6);
- **hardlink:** um hardlink plantado pelo nó para um arquivo root fora do estado faz o init falhar listando o arquivo, e o arquivo continua root;
- **diretório fechado:** um subdiretório 0000 de outro uid, plantado pelo nó, termina com dono 61000, e o init completa.

### SAC5 — Nada mais muda no pod
**DADO** o render guard `security_context_test.yaml`
**QUANDO** a suíte roda
**ENTÃO** continuam idênticos ao `main`:
- no container `agent`: volumes, mounts e env;
- RBAC, NetworkPolicy e token da ServiceAccount do agent;
- `hostPID`, `hostIPC`, `hostNetwork`, `hostUsers` e `shareProcessNamespace` ausentes.

O pod ganha só o init, o `emptyDir` do init e o `supplementalGroups` condicional. O cabeçalho da suíte registra a mudança.

### SAC6 — Operador avisado
**DADO** o `values.yaml` publicado (`helm show values`) e o README
**QUANDO** o operador lê o bloco de security context, o bloco `stateInit` e a nota de upgrade do 0.4.0
**ENTÃO** fica sabendo:
- que o modo padrão roda com um uid dedicado, sem root e sem capability, e por quê;
- que o uid precisa ser exclusivo do agent no nó;
- o que o init faz, com que capabilities, de qual imagem, e como espelhá-la;
- que o grupo 0 entra só com o coletor de logs;
- o que o agent lê no nó (T4);
- o que se perde na coleta (`open_fds` e porta→processo), e que o `agent.privileged` equivale a root no nó (corrige o comentário atual, B-4);
- as limitações com SELinux e PVC NFS com root squash;
- o upgrade com `--reuse-values`;
- que os nós passam a contar no limite do plano (T14).

O texto da versão 1 no README e no `values.yaml` (root sem capabilities) sai inteiro.

---

## Tasks

0. **Branch.** Merge de `origin/main` (`b0e57ee`) e limpeza dos `Chart.lock` gerados no AC5 da versão 1. Feito junto com esta versão da story.
1. **RED.** Testes para AC1 a AC7, SAC1, SAC3, SAC4 (render) e SAC5:
   - mudar `security_context_test.yaml` e `pod_security_context_test.yaml`;
   - criar `state_init_test.yaml` e `scripts/render-checks.sh`.

   Rodar `helm dependency build --skip-refresh charts/aegis-agent`, `helm unittest charts/aegis-agent` e o script, e confirmar que falham pelos motivos certos. Commit `test(HU293): ...`.
2. **GREEN, template do agent.** D4, D5 e D7 no `daemonset.yaml` e no `templates/_helpers.tpl` novo. Commit `fix(HU293): ...`. → AC2, AC3, AC5, AC6, SAC1, SAC4
3. **GREEN, values.** D1 e D6 no `values.yaml`, com os comentários do SAC6. Commit `fix(HU293): ...`. → AC1
4. **GREEN, mensagens do helper compartilhado** (D3, A-5). Commit `fix(HU293): ...`.
5. **CI.** `render-checks.sh` no job `unittest` e no `make test`. Commit `ci(HU293): ...`. → AC13
6. **Mutações de controle**, sem commit. Cada uma tem que derrubar pelo menos um teste:
   - tirar o guard de uid 0 do agent;
   - tirar o guard de capability do agent;
   - pôr `FOWNER` ou `DAC_READ_SEARCH` no init;
   - tirar o `emptyDir` do token;
   - grupo 0 sempre, ou nunca;
   - imagem sem digest no padrão;
   - `chown` sem `-h` e `find` sem `-xdev` no script;
   - tirar o `kindIs "int64"` (só o `render-checks.sh` pega);
   - comparar o uid com `toString` sem converter (o caso `-0.0`).
7. **Documentação e versão.** README com o modelo de segurança e a nota de upgrade do 0.4.0 (SAC6), e `Chart.yaml` em 0.4.0 (D12). Commit `chore(HU293): ...`. → SAC6, AC13
8. **Checagens locais** → AC7, AC8, AC13:
   - `make yamllint`;
   - `make lint` em todos os charts;
   - `make template` com dev, qa e prod;
   - `make test`;
   - o diff do AC7 e do AC8, com um script descartável fora do repo;
   - `helm package charts/aegis-agent` e `tar tzf` no pacote.
9. **Self-review e review adversarial, rodada 2**, com 2 revisores independentes (checklist de segurança, buscar 3 ou mais achados). Gate 3.
10. **Validação** em k3s local (seção Validação). Resultado no Story History. → AC9 a AC12, SAC2 a SAC4
11. **PR para `main`** com o template, CI verde, aprovação e merge. O publish leva o 0.4.0 para o GHCR. → AC13
12. **Fechar:** card no Trello (subtasks, anexos e Done), e revisão do card mFDVq41C.

---

## Arquivos Envolvidos

**dodo_helm_charts** (lista fechada)
- `docs/stories/HU293-story.md` (este arquivo)
- `charts/_library/templates/_helpers.tpl` (já alterado na versão 1; agora só as mensagens do D3)
- `charts/aegis-agent/templates/daemonset.yaml` (init, `supplementalGroups` e chamada dos guards, só no branch não privilegiado e na lista de volumes)
- `charts/aegis-agent/templates/_helpers.tpl` (novo: guards do D4, imagem e script do init)
- `charts/aegis-agent/values.yaml` (security context, `stateInit` e comentários, inclusive o de `agent.privileged`)
- `charts/aegis-agent/Chart.yaml` (0.4.0)
- `charts/aegis-agent/tests/security_context_test.yaml`
- `charts/aegis-agent/tests/pod_security_context_test.yaml`
- `charts/aegis-agent/tests/state_init_test.yaml` (nova)
- `charts/aegis-agent/tests/host_identity_test.yaml` (desvio registrado na implementação: o SAC2 da HU290 proibia qualquer init container; passa a exigir só o `prepare-state` no modo padrão, com a identidade em `/state/identity`, e nenhum init no modo privilegiado)
- `charts/aegis-agent/tests/values/*` (fixtures da versão 1, ajustadas)
- `scripts/render-checks.sh` (novo)
- `.github/workflows/helm-ci.yml` (um passo no job `unittest`)
- `Makefile` (alvo `test` chama o script)
- `README.md` (seção do chart público)

Ficam como estão: `configmap.yaml`, `rbac.yaml`, `networkpolicy.yaml`, `serviceaccount.yaml`, `values-staging.yaml` e `values-prod.yaml` do agent, os values e templates dos outros charts e `values/`. Nenhum outro repo muda.

---

## Dev Notes

### Padrões a seguir
- **Leitura dos values.** `hasKey` mais `kindIs "invalid"` para chave ausente ou nula. Valores de arquivo chegam como `float64` e de `--set` como `int64`; aceite os dois, confira que é inteiro, entre 0 e 2147483647, e renderize com `int64`. Sem isso, um uid grande sai em notação científica.
- **Comparações.** Compare o uid já convertido. O `eq` entre `float64` e `int` falha ou dá falso no Go template.
- **Guards do agent.** Chame a leitura validada do helper compartilhado (`aegis.securityId`), não releia os values crus.
- **Mensagens de `fail`** em inglês neutro, sem nomes internos, porque o chart é público. As do helper compartilhado citam só o value e a correção genérica (D3). As do agent citam o uid exclusivo, o `agent.privileged` e, no D8, o `--reset-then-reuse-values`.
- **Script do init** (busybox `sh`), no helper do agent, sem nada vindo dos values além de uid e gid numéricos por env:

  ```sh
  set -eu
  for d in /state/agent /state/identity; do
    if [ "$(stat -c '%u:%g %a' "$d")" != "${AGENT_UID}:${AGENT_GID} 700" ]; then
      chown -h 0:0 "$d"
      chmod 0700 "$d"
    fi
    find "$d" -xdev \( ! -user "$AGENT_UID" -o ! -group "$AGENT_GID" \) \( -type d -o -links 1 \) \
      -exec chown -h "${AGENT_UID}:${AGENT_GID}" {} +
    left=$(find "$d" -xdev \( ! -user "$AGENT_UID" -o ! -group "$AGENT_GID" \) -print)
    if [ -n "$left" ]; then
      echo "prepare-state: these files have other hard links and keep their owner: $left" >&2
      exit 1
    fi
  done
  ```

  - O `chmod` só roda com root dono do topo; por isso o `chown -h 0:0` antes.
  - O `find` não segue symlinks (é o padrão, `-P`) e entrega os nomes direto ao `chown`, sem shell.
  - O `find` passa de novo pelo topo, que agora é root, e o devolve ao uid do agent.
  - Arquivo com mais de um link e de outro dono não é entregue: o segundo `find` acha o que sobrou e o init falha (rodada 2, A-4). No template, o comando é uma linha só.
- **Token fora do init.** Um volume `emptyDir` (por exemplo `no-sa-token`) montado read-only em `/var/run/secrets/kubernetes.io/serviceaccount`, só no init. O container `agent` continua com o token, como hoje (SAC5).
- **Ordem no template.** Os guards do D4 rodam antes do security context do pod, que vem antes do `initContainers`. Assim, com `--reuse-values`, o erro que aparece é o do D4, com a dica do `--reset-then-reuse-values`, e não o do D2 nem o do `stateInit` ausente.
- **Grupo 0.** Acrescentado ao security context do pod no `daemonset.yaml`, depois do `include` do helper e na mesma indentação, só com `agent.collectors.logs.enabled`.
- `helm dependency build --skip-refresh charts/aegis-agent` antes do `helm unittest` (o `charts/aegis-agent/charts/` é ignorado pelo git).
- **O diff do AC7 e do AC8** roda com `git archive` de `main` e do HEAD em diretórios temporários, `helm dependency build` em cada chart e `helm template` com os mesmos argumentos. O label `helm.sh/chart` do agent muda com a versão, e isso é esperado só no agent.
- Na Validação e no PR, registre só contagens, modos e mensagens. Nunca nomes de nó, IPs ou conteúdo de arquivos do host.
- Commits separados (`test(HU293)`, `fix(HU293)`, `ci(HU293)`, `chore(HU293)`), com `Refs: HU293`.

### NÃO fazer (anti-patterns)
- `| default` em uid, gid ou booleano.
- Lista de capabilities proibidas no lugar da recusa total (D3, D4).
- `DAC_READ_SEARCH`, `SYS_PTRACE`, `SYS_ADMIN` ou `FOWNER` no init, ou qualquer capability vinda dos values.
- Montar `/proc`, `/sys`, `/var/log` ou o token da ServiceAccount no init.
- `chown -R`, `chown` sem `-h`, `find -L` ou `-exec sh -c` com o nome do arquivo.
- Imagem do init por tag sem digest no padrão.
- Value próprio de `runAsNonRoot` no container (D3).
- `seLinuxOptions` (D13).
- Mexer no branch privilegiado, nos volumes e mounts do container `agent`, no RBAC ou na NetworkPolicy.
- Tocar values de outros charts para "padronizar".
- Subir a versão do `_library` ou dos outros charts (D12).
- Validar no staging: um segundo DaemonSet cadastraria agents novos na org e mudaria a contagem de hosts.

---

## Validação (k3s local)

Mesmo ambiente da HU290: k3s `rancher/k3s:v1.37.3-k3s1` (a imagem já está no Docker local) num container privilegiado. Um nó, kubeconfig isolado e um wrapper que aborta se o contexto não for o do k3s local. Nunca o contexto padrão do kubectl.

- **V0. Imagens.** Baixar imagem é download: pedir ao dev antes, com origem e tamanho (Q2).
  - **Agent:** a imagem que o `get.sh` instala (`image.repository` e o `appVersion` do chart). Ela só tem amd64, e o nó é arm64: reembalar como na HU290 (mesmo filesystem e config) e importar no containerd do k3s.
  - **Init e pods de prova:** o busybox do D6, pelo digest.
  - Sem backend: `agent.ingestorEndpoint=localhost:50051` (contorno do B4 da HU290) e `agent.disableHealthChecks=true`.
- **V1. Reproduzir no 0.3.8** (AC11): `git archive 52b914c`, instalar no modo padrão e confirmar o CrashLoop com "Permission denied".
- **V2. Instalação limpa da branch** (AC9): nó sem estado e chart da branch no modo padrão. Conferir:
  - init `Completed` com código 0; `Running` e 0 restarts em 5 minutos;
  - no nó, dono e modo dos dois diretórios e dos arquivos;
  - `/proc/<pid do agent>/status` com `Uid` e `Gid` 61000, `Groups` sem 0 e `CapEff: 0000000000000000`;
  - log do agent sem "Permission denied".
- **V3. Provas de acesso** (SAC2). Pods de prova com o busybox, o security context e os mounts do render da branch, com e sem o grupo 0. Vítimas: um pod root com `drop: ALL` e um pod uid 65534, cada um com uma variável marcadora.
  - `/host/proc/1/root`, `/host/proc/1/environ`, e `environ` e `root` das vítimas: negados;
  - gravar em `cgroup.freeze` e `memory.max` da vítima root: negado;
  - `find /host/sys /host/proc/sys /host/var/log -writable`: vazio;
  - **controle:** o mesmo pod como root sem capability lê o `environ` da vítima root e grava o `cgroup.freeze` dela; descongelar em seguida;
  - registrar só "lido" ou "negado", nunca o conteúdo; apagar todos os pods.
- **V4. Confinamento do init** (SAC4):
  - os mounts do init no pod admitido (`kubectl get pod -o json`);
  - o symlink plantado pelo nó apontando para `/etc/hosts`, e o dono do `etc-hosts` do pod no nó depois do init;
  - o hardlink plantado pelo nó para um arquivo root de teste fora do estado: o init em `Init:Error` com a mensagem, e o arquivo continua root; depois, apagar o link;
  - o subdiretório 0000 de outro uid.
- **V5. Migração do modo privilegiado** (AC10): instalar o 0.3.8 com `agent.privileged=true`, esperar o `agent-id` e o `host-id`, guardar o sha256 dos dois no nó, e atualizar para a branch no modo padrão.
- **V6. Ida e volta** (AC10): da branch padrão para `agent.privileged=true`, esperar o agent gravar, e voltar ao padrão. Conferir dono da árvore e sha256 a cada etapa.
- **V7. Upgrade a partir do 0.3.8 padrão** (AC11, SAC3):
  1. `helm upgrade --reuse-values` com o chart da branch: falha com a mensagem do D4 (uid 0), e o DaemonSet continua com a revisão antiga;
  2. o mesmo com `--set podSecurityContext.runAsNonRoot=false`: falha pelo D4;
  3. `helm upgrade --reset-then-reuse-values`: passa, e o pod sobe como no V2.
- **V8. Coletor de logs** (AC12): `agent.collectors.logs.enabled=true` e um pod que escreve no stdout. Conferir `Groups` com 0, o fd aberto para `/var/log/pods/...` (visto do nó) e o modo 0640 root:root do arquivo de log.
- **V9. Modo privilegiado** (AC7): instalar com `agent.privileged=true` e confirmar que sobe como antes, sem init.
- **V10. Limpeza:**
  - `helm uninstall` e o namespace;
  - o container do k3s com seus volumes anônimos, a imagem reembalada, o kubeconfig e os temporários;
  - a imagem `rancher/k3s` fica; o busybox baixado sai, se o dev preferir.

---

## Resultado da validação no k3s local (2026-12-14, sobre `11dcb50`)

Todos os passos passaram. Um desvio de ambiente se aplica a todas as etapas, e o AC12 foi provado por outro caminho.

### Ambiente

- **Cluster:** `rancher/k3s:v1.37.3-k3s1` num container Docker privilegiado. Um nó, que é o próprio container, onde ficam os hostPaths. Docker Desktop, kernel 6.5 linuxkit, arm64. Traefik e metrics-server desligados.
- **Acesso:** kubeconfig isolado com a API em 127.0.0.1. Todo `kubectl` e todo `helm` passou por um wrapper que abortava se o contexto não fosse o do k3s local.
- **Charts:** o 0.3.8 de `git archive 52b914c` e a branch de `git archive 11dcb50`, os dois com `helm dependency build`. Helm v3.19.0.
- **Agent:** `enzotrevisan9/dodo-agent:0.3.4`, reembalada como arm64 com o mesmo filesystem e a mesma config. O binário é o mesmo, x86-64 (`e_machine` 0x3e).
- **Init e pods de prova:** busybox 1.38.0 pelo digest do D6, baixado pelo próprio k3s.
- **Values comuns:** `image` apontando para a reembalagem com `pullPolicy: Never`, `agent.ingestorEndpoint=localhost:50051`, `agent.disableHealthChecks=true` e `identity.mountHostMachineId=false`. O nó não tem `/etc/machine-id`, e assim o agent gera o `host-id` no diretório de identidade, o caminho que esta HU precisa exercitar.
- **Comandos no nó:** `docker exec` no container do k3s. Os hashes estão cortados em 12 caracteres e são só de valores de teste.

### Desvio de ambiente: `/tmp` para o Rosetta

O binário amd64 roda no nó arm64 sob o Rosetta do Docker Desktop. No modo padrão, o agent caía com exit 133 logo depois do inventário, com a asserção `Failed to create temporary file (ThreadContextFcntl.cpp:84 create_tempfile)`. Essa mensagem é do Rosetta, não do agent.

- **Prova isolada, no Docker e sem Kubernetes:** a mesma imagem, uid 61000, `--read-only` e `--cap-drop ALL`:
  - sem `/tmp` gravável, sai com 133 e a mesma asserção;
  - com `--tmpfs /tmp`, roda.
- **Por que a HU290 não viu:** ela validou com `agent.privileged=true`, que usa `readOnlyRootFilesystem: false`. O 0.3.8 já tinha o root read-only no modo padrão, então esta HU não muda isso.
- **Nos nós amd64 não há Rosetta.**
- **Contorno, só no teste:** todos os installs e upgrades da validação usaram um post-renderer que acrescenta um `emptyDir` em `/tmp` só no container `agent`. O diff do render com e sem ele é só esse mount e esse volume. O init não muda.

### Resultados

- **V1 (AC11):** o 0.3.8 padrão roda como uid 65534, porque o helper antigo troca o `runAsUser: 0` dos values por 65534. O pod fica em `Error` e CrashLoop, com `Error: IO error: Permission denied (os error 13)`. O resultado é o mesmo com e sem o `/tmp` do Rosetta.
- **V7 (AC11, SAC3),** a partir do release do V1:
  1. `--reuse-values` falha com a mensagem do D4 para `runAsUser` 0, que termina na dica do `--reset-then-reuse-values`;
  2. o mesmo com `--set podSecurityContext.runAsNonRoot=false`: mesma falha;
  3. com `runAsUser`, `runAsGroup` e `fsGroup` 61000 e a capability mantida, falha pela mensagem de capability do D4. É o terceiro caso do SAC3.

  Depois das três falhas, o release continua na revisão 1 (0.3.8) e o DaemonSet na geração 1.
  - Com `--reset-then-reuse-values`, o upgrade passa (revisão 2). Os dois diretórios, que o kubelet tinha criado 0:0 0755, ficam 61000:61000 0700. O pod fica `Running` com 0 restarts por mais de 5 minutos, sem "Permission denied" e sem linha `ERROR`.
- **V2 (AC9):** a instalação limpa num nó sem estado passa em tudo.
  - O init termina `Completed` com código 0. O pod fica `Running` com 0 restarts por 5m12s.
  - `/var/lib/aegis-agent` e `/var/lib/aegis-agent-identity` são 61000:61000 0700. O `find ! -user 61000 -o ! -group 61000` sai vazio.
  - `agent-id` é 61000 0644, `host-id` é 61000 0600, e o buffer e as subpastas são 61000.
  - O processo do agent tem:
    - `Uid` e `Gid` 61000;
    - `Groups: 61000`, o fsGroup, sem o 0;
    - `CapInh`, `CapPrm`, `CapEff`, `CapBnd` e `CapAmb` zerados;
    - `NoNewPrivs: 1` e `Seccomp: 2`.
  - O log não tem "Permission denied".
- **V3 (SAC2):** dois pods de prova com o security context e os mounts do render (sem o grupo 0 e com `supplementalGroups: [0]`), e duas vítimas: root com `drop: ALL` e uid 65534.
  - Nos dois pods de prova, com `CapEff` zero:
    - `/host/proc/1/root` e `/host/proc/1/environ`: negados;
    - `environ` e `root` das duas vítimas: negados;
    - gravar `cgroup.freeze` e `memory.max` da vítima root: negado.
  - **`-writable`:** o `find` do busybox não tem `-writable`, e o `test -w` dele só olha os bits de modo. Por isso a busca foi em duas etapas:
    1. listar o que os bits de modo deixam gravar para o uid e os grupos da prova, em `/host/sys`, `/host/proc/sys` e `/host/var/log`;
    2. para cada candidato, ver o mount no `mountinfo` e abrir para append sem gravar nada.
    - **Sem o grupo 0:** um candidato, `ns_last_pid` (0666).
    - **Com o grupo 0:** 19 candidatos, todos em `/host/sys`. São 15 arquivos `remove` do PCI (0220 root:root) e quatro parâmetros, com escrita para o grupo root, de um módulo do Docker Desktop. Mais o mesmo `ns_last_pid`.
    - Todos estão nos binds read-only (`/host/sys` ou `/host/proc`, `ro`), e o open dá `Read-only file system`. Nenhum candidato veio de submount gravável. Na prática, é o `find -writable` vazio.
  - **Controle:** o mesmo pod como root, sem capability:
    - lê o `environ` e o `root` da vítima root;
    - grava o `cgroup.freeze` dela (`frozen 1`, descongelada em seguida para `frozen 0`) e o `memory.max` (o mesmo valor);
    - não lê os da vítima 65534 nem os do pid 1.

    Isso reproduz o B-1 e o B-2 e prova que o teste detecta o acesso. Todos os pods foram apagados.
- **V4 (SAC4):**
  - **Mounts do init no pod admitido:** os três do render (`/state/agent`, `/state/identity` e o `no-sa-token` read-only no caminho do token), sem o `kube-api-access`, que só vai para o container `agent`. O security context é o do AC3.
  - **Symlink** plantado pelo nó em `/var/lib/aegis-agent`, apontando para `/etc/hosts`: depois do init, o próprio link é 61000. O `etc-hosts` do pod no nó continua 0:0 0644, e o `/etc/hosts` do nó também.
  - **Diretório 0000** de outro uid (1234), com um arquivo 0600 dentro: os dois ficam 61000, com os modos mantidos, e o init termina com 0.
  - **Hardlink** plantado pelo nó para um arquivo root 0600 fora do estado (`links=2`): o pod fica em `Init:Error`, com `prepare-state: these files have other hard links and keep their owner: /state/agent/hu293-hl`. O arquivo continua 0:0 0600. Sem o link, o pod seguinte sobe, com os mesmos sha256 de `agent-id` e `host-id`.
- **V5 (AC10):** o 0.3.8 com `agent.privileged=true` grava tudo como root (0:0). O upgrade para a branch no modo padrão:
  - deixa a árvore inteira 61000:61000, com o `find` vazio;
  - mantém o sha256 de `agent-id` (`6c0d32546571`) e de `host-id` (`8d74560f1b6c`);
  - deixa o pod `Running` com 0 restarts.
- **V6 (AC10):** a branch padrão passa para `agent.privileged=true`.
  - Fica sem init, roda como root com `CapEff` `000001ffffffffff`, e grava 215 arquivos 0:0 no buffer.
  - De volta ao padrão, o init entrega toda a árvore a 61000:61000. O `find` sai vazio, com 836 arquivos `.buf`.
  - O sha256 dos dois arquivos é o mesmo do V5 em todas as etapas, e o pod fica `Running` em todas.
- **V8 (AC12):** `agent.collectors.logs.enabled=true` e um pod que escreve uma linha marcadora por segundo no stdout.
  - O processo do agent tem `Groups: 0 61000` e `CapEff` zero.
  - O log do pod é 0640 root:root, dentro de `/var/log/pods`, que é 0750 root:root. Só o grupo 0 entra.
  - Em 2 minutos, nenhum "Permission denied" e nenhum `ERROR`.
  - **Desvio do texto do AC12:** o agent 0.3.4 não deixa o fd aberto. Em 50 amostras de `/proc/<pid>/fd`, a cada 0,1 s, nenhum fd para `/var/log/pods`; o coletor abre e lê a cada ciclo de 1 s. A prova de leitura é outra: a linha marcadora está em 38 arquivos do buffer `p3_log`, que o agent gravou como 61000 0600.
  - **Achado anterior a esta HU:** com o coletor ligado, o chart monta `/var/lib/docker/containers` com `hostPath` `type: Directory`, igual ao `main`. Num nó só com containerd, como o k3s, o diretório não existe e o pod não sobe. Para o V8, o diretório foi criado vazio no nó.
- **V9 (AC7):** a instalação nova da branch com `agent.privileged=true` sobe como antes:
  - sem init e sem o volume `no-sa-token`;
  - `privileged: true` e `readOnlyRootFilesystem: false`;
  - uid 0 com `CapEff` `000001ffffffffff`;
  - estado 0:0 e nenhum "Permission denied".
- **V10:** `helm uninstall`, namespace, o container do k3s com seus volumes anônimos (`docker rm -fv`), a imagem reembalada, o kubeconfig e as cópias dos charts foram removidos.
  - A `rancher/k3s` fica.
  - O busybox e a `enzotrevisan9/dodo-agent:0.3.4` original ficam no Docker local até o dev decidir.

### Observação para o T2

O T2 diz que o grupo 0 não dá escrita. Na verdade, o grupo 0 tem o bit de escrita em arquivos 0220 do sysfs, como o `remove` e o `rescan` do PCI, que agem no hardware sem checar capability. O que barra a escrita é só o bind read-only de `/host/sys`. Isso vale também para os submounts que o bind não cobre (cgroup2 e, nos nós reais, tracefs, debugfs e outros), desde que os arquivos deles continuem sem escrita para o grupo, como no V3.

Isso reforça o D7, que só dá o grupo 0 com o coletor de logs. Também sugere `recursiveReadOnly: IfPossible` nos mounts do host como defesa em profundidade, em card próprio (era a opção 2 de 2026-12-11).

---

## Resultado da implementação da versão 1 (2026-12-11)

> Registro histórico. Descreve o D1 da versão 1 (root sem capabilities), que a rodada 1 do review derrubou. Os helpers (D2, D3) continuam; values, testes do modo não privilegiado, README e versão mudam na versão 2.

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
B-1, B-2 e B-3 derrubaram o D1 da versão 1 (root sem capabilities com os mounts atuais). Em 2026-12-11 o dev recebeu três opções:
1. não-root com uid dedicado e initContainer para os diretórios de estado (recomendada);
2. root sem capabilities com `recursiveReadOnly` nos mounts do host;
3. mudança no `dodo_agent`.

**Em 2026-12-13 o dev escolheu a opção 1.** A versão 2 desta story detalha essa opção e reabre o Gate 2.

**O que fica da versão 1:**
- os helpers (D2, D3) e os testes deles;
- a medição do item 9;
- o AC8 (os outros charts), que só precisa ser refeito no fim.

**O que muda:**
- values, testes do modo não privilegiado, `daemonset.yaml`, README e versão;
- os achados A-2 a A-5 e B-4 entram nesta versão: D3, D11 e SAC6.

---

## Perguntas para o Gate 2 (versão 2)

- **Q1. Uid padrão 61000**, com gid e fsGroup iguais e configurável (D1, D14). Fica na faixa que o systemd deixa sem uso, e nenhum chart do repo nem imagem comum o usa. Alternativa: qualquer outro uid entre 60706 e 61183.
- **Q2. Downloads para a validação local** (V0):
  - `docker.io/library/busybox:1.38.0`, pelo digest do índice (`sha256:a46257e0…5fa4`): 1,9 MB comprimidos em arm64;
  - `docker.io/enzotrevisan9/dodo-agent:0.3.4`, a imagem que o `get.sh` instala: 9,3 MB comprimidos, só amd64, reembalada como na HU290.
- **Q3. Espelho da imagem do init.** Recomendação: virar subtask do card rBJ7TMo3 (imagem do agent numa conta pessoal do Docker Hub), que já trata de onde as imagens do chart vêm.
- **Q4. `agent.privileged` aceitando texto** (B-5, já existia: `"false"` renderiza o modo privilegiado). O mesmo vale para `agent.collectors.logs.enabled`: `--set-string ...=false` liga o grupo 0 e os mounts de logs (rodada 2, A-8). Recomendação: card próprio no Backlog, porque muda o branch privilegiado, que esta HU não toca.
- **Q5. Capabilities do init:** `CHOWN` e `DAC_OVERRIDE` (D5). A opção 1, como foi descrita em 2026-12-11, falava só em `CHOWN`. O `DAC_OVERRIDE` é o que permite consertar a árvore na volta do modo privilegiado e quando o uid muda. A alternativa só com `CHOWN` (D5, rejeitada a) troca dono e modo de todos os diretórios a cada início do pod.
- **Q6. Versão 0.4.0 no lugar da 0.3.9** (D12), porque o pod ganha uma imagem nova e o uid muda.

---

## Story History

- **#47 (`907b38c`, 2026-10-13):** corrigiu o `| default true` em booleanos dos helpers. Esta HU fecha o mesmo erro nos inteiros do `aegis.podSecurityContext`. O #47 não subiu a versão do `_library`, e esta HU segue o precedente (D12).
- **HU290 (`52b914c`, 2026-12-10):**
  - registrou o bug como B1 e o deixou para este card (Q1 dela);
  - o V6 confirmou o CrashLoop do modo padrão;
  - o T5 avisou que a correção do B1 armaria uma fuga por symlink na origem do hostPath da identidade, e a rodada 1 do review fechou isso com a origem irmã e o SAC7;
  - a suíte `security_context_test.yaml` nasceu lá, já prevendo esta mudança de expectativas;
  - o "NÃO fazer" dela vetava initContainer e `chown`. A escolha da opção 1 nesta HU substitui esse veto para o chart do agent.
- **Gate 1 (2026-12-11):** track Security-Critical aprovado, HU293.
- **Medição (2026-12-11):** a fuga por `/proc/1/root` com `SYS_PTRACE` (item 9) mudou a recomendação do Gate 1.
- **Gate 2 da versão 1 (2026-12-11):** aprovado com o D1 antigo (root sem capabilities). Os quatro cards do Q2 daquela versão foram criados no Backlog: SELinux (R1ZKgh81), `/var/log` (OYJl7sUU), diretórios de estado 0700 (mFDVq41C) e dica do `get.sh` (yQbqrJcW).
- **Implementação da versão 1 (2026-12-11):** commits `3408822` a `5b5be14`, não publicados. Resultado na seção acima.
- **Review adversarial, rodada 1 (2026-12-11):** B-1, B-2 e B-3 derrubaram o D1 antigo.
- **2026-12-13:**
  - o dev escolheu a opção 1;
  - merge do `main` (`b0e57ee`) na branch;
  - versão 2 desta story, com o Gate 2 reaberto.
- **2026-12-14:** Gate 2 da versão 2 aprovado; RED (`49a95bf`) e GREEN (`1eb7dd7` a `e817bfc`). Desvio registrado: o `host_identity_test.yaml` da HU290 proibia qualquer init container.
- **Review adversarial, rodada 2 (2026-12-14),** dois revisores independentes (A: segurança e kernel; B: Helm, testes e upgrade). Nenhum bloqueante. Corrigido com teste antes:
  - **grupos 0** (A-2, B-2): `runAsGroup` e `fsGroup` 0 passavam, com o grupo 0 sempre no agent. O D4 recusa;
  - **uid 65534** (A-1, B-3): `podSecurityContext` nulo, `false` ou `""` e `runAsUser` nulo caíam no nobody em silêncio. O D4 recusa;
  - **injeção pelos values do init** (A-3, B-4): imagem e `pullPolicy` sem aspas deixavam os values acrescentar campos ao init. Aspas e validação (D6);
  - **hardlink de processo do nó** (A-4): reproduzido no busybox, com o "sudoers" do nó virando 61000:61000. O init não entrega arquivo com outros links e falha (D5);
  - **`-0.0` no helper compartilhado** (B-1): as duas comparações com `toString` sobreviviam às mutações. Dois casos no `render-checks.sh`;
  - **fixture do 0.3.8** (B-6): passa a tirar o `stateInit`, como o `--reuse-values`;
  - **textos:** `--reuse-values` por versão (B-5, D8), T5 a T8, alvo do symlink no V4 (A-6), D10 (B-7) e o setuid (A-7).

  A sugestão do A-7 de limpar setuid com `-perm /6000` foi descartada: no busybox, root sem `FOWNER` recebe `EPERM` ao dar `chown` num setuid de outro dono, e o init falharia. Ficaram de fora o tag numérico (B-8, o digest fixa a imagem) e o trailer dos commits (B-8, o squash reescreve a mensagem). O A-8 entra no card do Q4.
- **2026-12-14:** Gate 3 aprovado pelo dev. Validação no k3s local, de V1 a V10, sobre `11dcb50`, com tudo passando; o resultado está na seção acima. Desvios e achados:
  - o binário amd64 sob o Rosetta pediu um `/tmp` gravável, que um post-renderer só do teste acrescentou;
  - o AC12 foi provado pelo buffer, porque o agent não deixa o fd do log aberto;
  - o hostPath `/var/lib/docker/containers` com `type: Directory`, anterior a esta HU, impede o coletor de logs em nós só com containerd;
  - o grupo 0 tem escrita nos arquivos 0220 do sysfs, barrada só pelo bind read-only (observação no T2).
