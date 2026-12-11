# HU290 — Chart do aegis-agent persiste o host-id em nós sem machine-id

## Contexto

| Campo | Valor |
|-------|-------|
| Card | Trello, board Dodo Monitoring: "Chart do aegis-agent não persiste o host-id: identidade nova a cada restart em nós sem machine-id" (https://trello.com/c/KTlRfPBm) |
| Track | **Security-Critical**. Mexe na identidade do host, que o agent manda no enrollment e que o servidor usa para deduplicar hosts e contar vagas. Acrescenta um hostPath gravável ao DaemonSet |
| Repo | `dodo_helm_charts`, chart `charts/aegis-agent` (publicado em `oci://ghcr.io/oppervisiontech/charts/aegis-agent`) |
| Branch | `fix/HU290-agent-host-id`, a partir de `origin/main` (`acafce4`) |
| Outros repos | Nenhuma mudança (D1). Lidos só como referência: `dodo_agent` `develop` (`42f70c3`), `dodo_ingestor` `develop`, `dodo_query_api` `develop` e o DaemonSet do staging no `dodo_gitops` `main` |
| Origem | Review adversarial do `dodo_agent#84` (HU287, Story History) |
| Figma/Eraser | — |

---

## User Story

**Como** time de SRE/plataforma que instala o agent em Kubernetes pelo chart publicado (`get.sh --mode k8s` ou `helm install`)
**Quero** que o agent guarde a identidade do host num volume persistente do nó
**Para** que o restart do container num nó sem `/etc/machine-id` não apareça no servidor como host novo (vaga a mais e re-enrollment)

### Deve
- Persistir no chart o caminho da identidade do host. Hoje o caminho é `/var/lib/aegis/host-id`, fixo no agent. A alternativa seria torná-lo configurável e apontá-lo para o volume do chart (rejeitada no D1).
- Cobrir `identity.mountHostMachineId: false`, o caso dos nós sem `/etc/machine-id`.
- Ter um teste do chart (`helm template`) que garanta o volume no caminho da identidade.
- Conferir o legado na migração. O legado real é `/var/lib/aegis-agent/host-id`, não `/var/lib/aegis/machine-id` (D6).

### Não faz parte desta HU
- O uid que o chart renderiza no modo não privilegiado (B1). Vira card próprio (Q1).
- `buffer.hostPath` ignorado pelo template (B2) e `buffer.type: pvc` sem PVC (B3). Também viram card próprio (Q4).
- `agent-id`, certificados e buffer compartilhados entre dois releases no mesmo nó. Ficam com o card do D9 da HU287.
- Contar vagas por uma identidade de host verificada. É a HU284.
- Qualquer mudança no `dodo_agent`.

---

## Situação atual (medida em 2026-12-10)

### Chart (`acafce4`: chart 0.3.7, appVersion 0.3.4)
1. **Volume de estado.** É um hostPath fixo, `/var/lib/aegis-agent` (`DirectoryOrCreate`), montado em `/var/lib/aegis-agent` (`templates/daemonset.yaml:99-102`, `:189-197`). O configmap aponta para ele o `agent_id_path` (`configmap.yaml:58`), os certificados do self-enrollment (`:32-34`) e o buffer (`:42`, via `agent.bufferPath`).
2. **Nada está montado em `/var/lib/aegis`**, onde o agent grava a identidade gerada. O arquivo fica na camada gravável do container e se perde em todo restart do container: crash, probe, rollout, upgrade ou eviction.
3. **`identity.mountHostMachineId`** (padrão `true`; `values.yaml:136-140`, `daemonset.yaml:103-109` e `:183-188`) monta o `/etc/machine-id` do nó com `type: File`. Com `false`, o agent não vê machine-id nenhum: a imagem é `distroless/static-debian12`, que não traz `/etc/machine-id` nem `/var/lib/dbus/machine-id`. O V1 confirma isso pelo WARN.
4. **Security context renderizado** (`helm template`, Helm 3.19):
   - `agent.privileged: true` (o caso do `values-staging.yaml`): root, `privileged: true` e `readOnlyRootFilesystem: false`. O agent grava a identidade na camada do container.
   - `agent.privileged: false` (o padrão, e o que o `get.sh` instala): `readOnlyRootFilesystem: true`, `runAsNonRoot: true` e **uid/gid 65534**, embora o `values.yaml:41-44` peça `runAsUser: 0`. O `aegis.podSecurityContext` (`charts/_library/templates/_helpers.tpl:242`) usa `default 65534`, e o `default` do Sprig troca o 0 pelo padrão porque 0 é o valor zero. É a mesma classe de bug do #47, que corrigiu o `default true` em booleanos (**B1**).
   - Pela documentação do hostPath, o kubelet cria o diretório do `DirectoryOrCreate` com dono root e modo 0755. Com uid 65534, o agent não grava o `agent-id` (`src/main.rs:488-509` no `dodo_agent`) e não sobe, com ou sem machine-id. Isso não foi medido em cluster; o V6 confirma.
5. **Values sem efeito.** O `buffer.hostPath` (`values.yaml:144`, também nos values de staging e prod) não é usado pelo template, porque o caminho no nó é fixo (**B2**). O `buffer.type: pvc` referencia `<release>-buffer`, que o chart não cria, e põe uma PVC só para todos os pods do DaemonSet (**B3**).

### Agent (`dodo_agent` `develop`, `42f70c3`; as tags v0.3.0 a v0.3.6 têm a mesma ordem)
6. **Ordem de resolução** (`crates/agent-platform/src/common.rs:98-119`, chamada em `linux/mod.rs:237-246`):
   1. `DODO_HOST_ID`;
   2. `/etc/machine-id`;
   3. `/var/lib/dbus/machine-id`;
   4. o arquivo persistido `/var/lib/aegis/host-id` (`FALLBACK_HOST_ID_PATH`, `common.rs:44`);
   5. o legado `/var/lib/aegis-agent/host-id` (`LEGACY_HOST_ID_PATH`, `:45`), copiado para o persistido;
   6. um UUID v4 gerado e persistido.
7. **O caminho é fixo de propósito.** A HU287 ("NÃO fazer", nas Dev Notes) veta variável de ambiente ou campo de config para trocar o caminho do `host-id`. O contrato de instalação do agent diz "State and identity live in `/var/lib/aegis`" (`docs/installation-contract.md`).
8. **Falha ao persistir derruba o boot.** A geração cria o diretório e publica o arquivo (`common.rs:256-293`, `publish_new_file` em `:340`). O erro volta pelo `platform.info()?` (`src/main.rs:96`). Com `readOnlyRootFilesystem: true` e sem machine-id, o `create_dir_all("/var/lib/aegis")` dá EROFS e o agent não sobe.
9. **Origem do legado.**
   - Até a v0.2.x, o fallback era `/var/lib/aegis-agent/host-id`, que no chart cai no volume persistente.
   - O `dodo_agent#7` (`4e03613`, 2026-11-03, primeira tag v0.3.0) moveu o fallback para `/var/lib/aegis/host-id` e criou a migração do legado. O chart não acompanhou, e foi aí que a identidade saiu do volume.
   - O caminho `/var/lib/aegis/machine-id`, citado no card, nunca existiu no código do agent (`git log -S` e `git grep` em `develop`).
   - Nos nós onde um agent anterior à v0.3.0 rodou com o chart, o legado está no hostPath. O agent atual relê o legado a cada início e mantém a identidade.
   - Nos nós instalados já com v0.3.0 ou mais nova, não há legado, e a identidade muda a cada restart.
10. **Re-enrollment por troca de host.** O enrollment guarda o `host_id` registrado em `<certs>/host-id` (`crates/agent-transport/src/enrollment.rs:206-213`, `:279`). No chart, esse arquivo é `/var/lib/aegis-agent/certs/host-id` e persiste. Um `host_id` diferente no boot dispara um enrollment novo (`POST /v1/enroll` com a API key).
    - **Ressalva de versão (review, rodada 1).** Isso só existe na `develop` do `dodo_agent` (`8423bdc`), sem release.
    - O chart instala o `appVersion` 0.3.4. Da v0.3.0 à v0.3.6 não há `certs/host-id` nem re-enrollment na troca de host. Na v0.2.x o fallback ainda era `/var/lib/aegis-agent/host-id`, no volume `buffer`, e a identidade já persistia (item 9; review A, item 2 da rodada 2).
    - Com esses agents, o servidor mantém o `host_id` do primeiro enrollment até a renovação do certificado, enquanto os envelopes já mandam o id novo.

### Servidor (`dodo_ingestor` e `dodo_query_api`, `develop`)
11. **A vaga acompanha o `agent_id`.**
    - O registro é um upsert por `agent_id` que troca o `host_id` da linha (`dodo_ingestor`, `internal/postgres/client.go:183-191`).
    - A contagem de vagas, `COUNT(DISTINCT COALESCE(host_id, agent_id))` sobre os agents ativos (`client.go:447-450`), deixa de fora a linha do próprio agent (`:441`, `:485`). O uso no `dodo_query_api` conta igual (`internal/usage/usage.go:221`).
    - Como o chart persiste o `agent_id` no hostPath, um `host_id` novo move a vaga do agent em vez de ocupar outra. Isso vale também no limite do plano em modo enforce.
    - O que acontece a cada restart: um enrollment, e o host aparece com outro `host_id`. Séries, inventário e lista de hosts recomeçam, e o `host_id` anterior fica só no histórico. O enrollment por troca de host depende do `8423bdc` (develop); com agent 0.3.0 a 0.3.6, veja a ressalva do item 10.
    - Uma vaga fica presa só quando o `agent_id` também se perde, por exemplo com o diretório do nó apagado. Nesse caso, a linha antiga continua ativa, com o outro `host_id`.

### Staging (referência)
12. O DaemonSet do `dodo_gitops` (`clusters/staging/apps/aegis-agent/daemonset.yaml`) monta um hostPath só em `/var/lib/aegis`, com `agent_id`, certificados, buffer e `host-id`. Roda como root, com `readOnlyRootFilesystem: true` e `drop: ALL`, e não monta o machine-id. O caminho no nó fica sob o storage do k3s porque os nós usam SELinux, e `container_t` não grava em `var_lib_t`. Por isso o staging não é afetado.

### Testes e publicação
13. Nenhum chart tem teste hoje, mas o CI já tem o job `unittest` (`.github/workflows/helm-ci.yml:103-121`, helm-unittest v0.6.2). Ele roda `helm unittest` em todo chart que tem `tests/`, e o `make test` faz o mesmo.
14. O `helm-publish.yml` publica o `aegis-agent` a cada push para `main` que toca o chart e pula versão já publicada (`:48-53`). Sem bump de versão, a correção não chega ao GHCR.
15. O chart não tem `.helmignore`, então um `tests/` iria no pacote público.

---

## Decisões Técnicas

| # | Decisão | Justificativa | Referência |
|---|---------|---------------|------------|
| D1 | **Só chart. O `dodo_agent` não muda.** O chart monta um volume persistente no diretório onde o agent já grava a identidade (`/var/lib/aegis`) | O caminho fixo é contrato do agent (item 7), e a HU287 vetou torná-lo configurável. A migração do legado existe desde a v0.3.0. A correção chega a quem usa o chart publicado com o agent atual, sem release nova. Alternativa rejeitada: um `host_id_path` ou `DODO_HOST_ID_PATH` no agent. Seria mudança Security-Critical num repo público, contrariaria a HU287, exigiria release e bump do `appVersion` e só valeria para agents novos | `templates/daemonset.yaml` |
| D2 | **Volume próprio `host-identity`:** `hostPath` `/var/lib/aegis-agent-identity`, `type: DirectoryOrCreate`, montado em `/var/lib/aegis`, gravável, sem `subPath` e sem `mountPropagation`. Fica fora de qualquer `if`: vale com `mountHostMachineId` `true` ou `false`, `privileged` `true` ou `false` e `buffer.type` `hostPath` ou `pvc`. **A origem é irmã de `/var/lib/aegis-agent`, nunca dentro dele** (review B-1, rodada 1: a primeira versão usava `/var/lib/aegis-agent/host-identity`, trocado no `08d2584`) | Dentro da árvore do `buffer`, que o container grava, um container comprometido trocaria o diretório por um symlink, e o kubelet montaria o alvo, qualquer diretório do nó, no próximo início (T5, SAC7). Fora dela, trocar a origem exige root no nó. Não é `/var/lib/aegis` do nó, que é do agent instalado como serviço (D3). Entre os volumes possíveis num DaemonSet, o hostPath é o único que fica no nó e sobrevive à recriação do pod. Separado do `buffer`, ele continua no nó mesmo com `buffer.type: pvc`, e só o diretório da identidade aparece em `/var/lib/aegis`, sem a chave privada nem o buffer. Com o configmap do chart, o agent só grava em `/var/lib/aegis` o `host-id` e o temporário da publicação; `agent_id`, certificados e buffer vão para `/var/lib/aegis-agent`. Fica presente também com machine-id, porque um `/etc/machine-id` vazio no nó (imagem ainda não inicializada) passa no `type: File` e leva o agent para o fallback | `templates/daemonset.yaml` |
| D3 | **Alternativas de volume rejeitadas** | `subPath` do volume `buffer`: com `buffer.type: pvc`, a identidade iria para um volume visto por vários nós (T3), e `subPath` em volume gravável pelo container tem histórico de escape por symlink (CVE-2017-1002101, CVE-2021-25741). O mesmo volume `buffer` montado também em `/var/lib/aegis`, para unificar os caminhos: tem o mesmo acoplamento ao `pvc` e expõe certificados, chave e buffer num segundo caminho, onde cairia todo caminho padrão do agent que o configmap não sobrescreve. Mover o volume para `/var/lib/aegis` e trocar os caminhos do configmap: unificaria com Docker e staging, mas muda o `agent.bufferPath` (API de values) e os caminhos de quem já tem o chart, com mais risco de upgrade para o mesmo ganho; fica como refactor possível junto com o B2. hostPath `/var/lib/aegis` do nó: é o diretório do agent instalado como serviço pelo `get.sh` (chave privada, `agent_id`, buffer, dono `aegis-agent`, UMask 0077), e o pod leria e alteraria o estado de outra instalação. `emptyDir`: some com o pod. PVC por nó: o DaemonSet não tem `volumeClaimTemplates`; seriam necessários um provisionador local e uma PVC por nó, criadas fora do chart. `DODO_HOST_ID` pelo downward API (`spec.nodeName`): o nome do nó se repete entre clusters da mesma org (dois `worker-1` viram um host) e é reaproveitado quando o nó é recriado; além disso, o env vem antes do `/etc/machine-id` na precedência e trocaria a identidade de todos os nós que hoje usam o machine-id. Volume apontado para `/var/lib/aegis-agent/certs`, para que o `host-id` persistido seja o registro do enrollment e o upgrade não troque a identidade: acopla a identidade a um arquivo interno do enrollment, que o card do D9 da HU287 pode mudar. Origem dentro de `/var/lib/aegis-agent` (`/var/lib/aegis-agent/host-identity`, a primeira versão desta HU): fica numa árvore que o container grava, e um symlink no lugar do diretório faz o kubelet montar outro diretório do nó (B-1, T5) | — |
| D4 | **O caminho no nó é fixo, sem value, e o mesmo para todo release** | Um value permitiria apontar um hostPath gravável, montado num container root, para qualquer diretório do nó (`/etc`, `/root`). A base do chart já é fixa (`/var/lib/aegis-agent`, B2). A identidade fica ao lado dela, não sob ela (D2, B-1): backup, limpeza e reset do nó passam a cobrir dois diretórios, e o argumento anterior de "tudo num lugar só" deixa de valer. **Allowlists de hostPath:** o caminho novo fica fora do prefixo `/var/lib/aegis-agent`, que pode estar liberado em políticas do cluster (no Gatekeeper, o prefixo é comparado por componente do caminho). O README recomenda as duas entradas exatas, `/var/lib/aegis-agent` e `/var/lib/aegis-agent-identity`, nunca um pai comum como `/var/lib`, com `readOnly: false` no Gatekeeper, e descreve o sintoma (pod recusado na admissão, rollout parado) e o `helm upgrade --wait`. O PSP saiu do texto: foi removido no Kubernetes 1.25 (rodada 2). A identidade é do host, não da instalação: dois releases no mesmo nó devem mandar o mesmo `host_id`, e a publicação sem corrida da HU287 cobre dois agents iniciando juntos | SAC3 |
| D5 | **Permissões e security context não mudam.** Nada de `chmod`, `chown`, initContainer nem imagem extra | Com `privileged: true`, o agent roda como root (`spc_t` em nós com SELinux) e grava no hostPath. Com `privileged: false`, o `readOnlyRootFilesystem: true` continua: o volume é a exceção gravável, e isso elimina o EROFS do item 8. O uid 65534 do B1 não grava no diretório que o kubelet cria (root, 0755), assim como hoje já não grava em `/var/lib/aegis-agent`; a correção do uid é o card do Q1 e não depende desta HU. O arquivo nasce 0600 (HU287 D6). Em nós com SELinux enforcing, só o modo privilegiado grava sob `/var/lib`, limitação que o volume atual já tem | SAC4 |
| D6 | **Legado** | O legado que o agent migra é `/var/lib/aegis-agent/host-id` (item 9). O chart mantém o volume `buffer` em `/var/lib/aegis-agent`, então o agent continua vendo o legado e o copia para `/var/lib/aegis/host-id` no primeiro início, agora persistido no nó. O legado fica onde está, porque o agent não o apaga. O `mountPath` do `buffer` não muda | AC5 |
| D7 | **Upgrade sem migração automática e sem passo manual** | Veja "Impacto do upgrade", abaixo. A vaga não duplica (item 11), e a troca de identidade acontece uma vez por nó afetado. O passo manual opcional do Q2 saiu na rodada 1 do review (desvio do Gate 2; motivos em "Impacto do upgrade" e em "Review adversarial") | Q2 |
| D8 | **Teste com helm-unittest**, o primeiro teste de chart do repo: `charts/aegis-agent/tests/host_identity_test.yaml`. Casos: `mountHostMachineId` `true` e `false`; `privileged` `true` e `false`; `buffer.type: pvc`; `values-staging.yaml`; `values-prod.yaml`; values arbitrários para o SAC3; na rodada 1 do review, as combinações reais de instalação (AC3) e o SAC7. O `contains` usa o elemento exato, o que também prova que não há `subPath`, `readOnly` nem `mountPropagation` | O CI e o Makefile já rodam helm-unittest nos charts com `tests/` (item 13), então não precisa de job novo. O repo não usa `ct`, e um script com `yq`, como o `tests/staging-wiring.sh`, não roda no CI | `tests/` |
| D9 | **`.helmignore` no chart, com `/tests/`** | Sem ele, a suíte iria no pacote OCI público. É preciso conferir que o `helm unittest` continua achando a suíte e que o `helm package` não leva `tests/`. A âncora na raiz veio na rodada 1 do review (A, item 4): sem ela, o padrão casaria também `templates/tests/`, a convenção do `helm test` | Task 5 |
| D10 | **Chart de 0.3.7 para 0.3.8, com `appVersion` igual** | É correção sem mudança de values. O publish pula versão já publicada (item 14) | `Chart.yaml` |

### Impacto do upgrade (D7)

| Nó | Hoje (0.3.7) | Primeiro início com 0.3.8 | Depois |
|----|--------------|---------------------------|--------|
| Com `/etc/machine-id` montado (padrão) | Identidade = machine-id | Igual. O diretório novo fica vazio | Igual |
| Sem machine-id, `privileged: true`, com legado no nó (agent anterior à v0.3.0 já rodou ali) | Estável: o agent relê o legado a cada início | O agent copia o legado para o volume. Mesma identidade, sem enrollment | Estável |
| Sem machine-id, `privileged: true`, sem legado | Identidade nova a cada restart do container | Uma identidade nova, a última. Com agent que tenha o `8423bdc` (develop, sem release), um enrollment por troca de host. Com agent 0.3.0 a 0.3.6 (o `appVersion` padrão), sem enrollment: o servidor mantém o `host_id` do primeiro enrollment até a renovação do certificado, e os envelopes já mandam o novo | Estável |
| Sem machine-id, `privileged: false` | O agent não sobe (EROFS do item 8 e B1 no `agent-id`) | Continua sem subir por causa do B1 | Depende do card do Q1 |

- **Servidor** (item 11): no terceiro caso, com agent que tenha o `8423bdc`, o enrollment move a vaga do agent para o `host_id` novo. Enquanto o `agent_id` persistir, não sobra vaga a mais. O custo é um `POST /v1/enroll` por nó e o host com outro `host_id` uma última vez: séries e inventário recomeçam. Com agent 0.3.0 a 0.3.6 não há enrollment, e o `host_id` do servidor só muda na renovação do certificado (item 10).
- **Sem passo manual** (desvio do Q2, rodada 1 do review). O passo de copiar `/var/lib/aegis-agent/certs/host-id` para o caminho novo saiu do `values.yaml` e do README, por dois motivos:
  - com agent 0.3.0 a 0.3.6, `certs/host-id` não existe, então o `cp` falha, e não há re-enrollment na troca de host;
  - com qualquer versão, os comandos rodam como root no nó e seguem symlinks em caminhos que o container controla. Na demo do revisor B, `cp` e `chmod` gravaram em `authorized_keys` e copiaram `/etc/shadow` para um arquivo que o container lê.
  - Alternativa: um script defensivo, que recuse symlink e hard link, pode vir junto com a release do agent que trouxer a HU287 e o `8423bdc`.

---

## Threat Assessment (STRIDE)

| # | Ameaça | Cenário | Risco | Mitigação |
|---|--------|---------|-------|-----------|
| T1 | Spoofing | Quem grava no diretório da identidade no nó (root no nó, ou um pod com hostPath em `/var/lib/aegis-agent-identity` ou acima) planta o `host-id` de outro host. O agent passa a se apresentar como esse host. No registro, o servidor marca como `replaced` o agent legítimo da mesma org, API key e papel, e mistura a telemetria dos dois | Baixo (exige root no nó ou hostPath em outro pod) | Diretório criado pelo kubelet com root e 0755; arquivo 0600 (HU287 D6). Caminho fixo (D4). **Premissa do cluster, não mitigação do chart:** que outros namespaces não possam montar hostPath, por exemplo com Pod Security baseline ou restricted, que o Kubernetes não liga por padrão (review M-1). Risco residual aceito: o `host_id` é informado pelo agent (HU287 T6), e a identidade verificada é a HU284 |
| T2 | Spoofing | Identidade clonada. Uma imagem de nó (golden image, snapshot) feita de um nó que já rodou o agent leva `/var/lib/aegis-agent-identity` (identidade) e `/var/lib/aegis-agent` (`agent-id` e certificados) para todos os nós criados a partir dela, e todos viram um host só | Médio (erro operacional comum em autoscaling) | SAC6: o `values.yaml` diz onde a identidade fica e que o diretório não deve ir para imagem de nó nem ser copiado entre nós. O mesmo cuidado já vale hoje para o `agent-id` e os certificados |
| T3 | Spoofing / Tampering | A identidade vai para um volume visto por vários nós (`buffer.type: pvc` com RWX, ou um volume de rede), e todos os nós mandam o mesmo `host_id` | Alto, se a identidade seguisse o `buffer`; Médio com `pvc` e legado na PVC | D2: volume próprio, sempre hostPath. SAC1, com teste para `buffer.type: pvc`. **Resíduo (review A, item 6):** com `buffer.type: pvc`, o legado `/var/lib/aegis-agent/host-id` é lido da PVC, e a migração copia o mesmo id para o hostPath de cada nó, agora de forma persistente. O B3 (card dWOqAaJK) resolve, com o chart recusando `pvc`; esta HU não muda o comportamento do `pvc` |
| T4 | Tampering (hostPath compartilhado entre pods) | Outro pod monta o mesmo diretório: um segundo release do chart no mesmo nó, ou um workload com hostPath | Baixo | Dois releases compartilham a identidade de propósito, porque o host é o mesmo (D4), e a publicação sem corrida da HU287 cobre o início simultâneo. Um workload com hostPath arbitrário já controla o nó; impedir isso é premissa do cluster (Pod Security baseline ou restricted, que o Kubernetes não liga por padrão), não mitigação do chart (review M-1). O compartilhamento de `agent-id`, certificados e buffer entre releases já existe e fica no card do D9 da HU287 |
| T5 | Elevation of Privilege (hostPath) | Mais um hostPath gravável num container root: (a) um container comprometido grava no nó; (b) um symlink no lugar do diretório de origem faz o kubelet montar outro diretório do nó com escrita, porque ele segue o link ao resolver a origem; (c) escape por `subPath`; (d) `mountPropagation` expõe montagens ao nó | Baixo depois da rodada 1. Era Alto com a origem dentro do `buffer`, assim que o B1 fosse corrigido | (a) O acesso novo se limita ao diretório da identidade, que só guarda o `host-id`. (b) **Corrigido na rodada 1 (B-1).** A primeira versão punha a origem em `/var/lib/aegis-agent/host-identity`, dentro do `buffer`, que o container grava: o container podia renomear o diretório e pôr um symlink no lugar, e o kubelet montaria o alvo (`/etc`, `/root`) com escrita no próximo início. A análise anterior ("exige root no nó") estava errada; o próprio (a) admitia que o pai era gravável pelo container. Não era explorável hoje: no modo privilegiado o container já é root no nó, e o não privilegiado não sobe (B1). A correção do B1 (root sem capabilities) armaria o escape. Agora a origem é `/var/lib/aegis-agent-identity`, irmã do `buffer`: trocá-la exige gravar em `/var/lib`, ou seja, root no nó. O SAC7 recusa hostPath gravável aninhado com outro hostPath. Dentro do diretório, o agent com a HU287 só cria nomes novos (`create_new` e `link`), com até 128 bytes; isso vale a partir da release do agent com a HU287 (`0723c4d`, só na `develop`). Com agent 0.3.0 a 0.3.6, o `appVersion` padrão, a gravação é `create_new` seguido de `write_all`, sem publicação atômica (risco residual; T6). (c) e (d): sem `subPath` nem `mountPropagation` (SAC2). Caminho fixo (SAC3). Security context inalterado (SAC4) |
| T6 | Tampering | O `host-id` no nó é editado ou trocado por symlink, FIFO, diretório ou arquivo vazio | Baixo | A partir da release do agent com a HU287 (`0723c4d`, só na `develop`): HU287 D5 e D8, o boot falha fechado, com mensagem, sem gerar id novo (SAC5). **Com agent 0.3.0 a 0.3.6** (o `appVersion` do chart; review I-1): o arquivo vazio falha fechado ("persisted host identity is empty"); um diretório dá erro de IO; um symlink é seguido (`read_to_string`) e o conteúdo do alvo vira o `host_id`; um arquivo grande é lido inteiro e também vira o `host_id`; um FIFO trava a leitura. Isso fica como risco residual até a release com a HU287. Um arquivo de 0 bytes também aparece se o disco enche ou o processo morre entre o `create_new` e o `write_all`; o README diz como resolver. Apagar o arquivo gera outra identidade, um host novo que o agent não tem como detectar. Só root no nó, ou o próprio container do agent, consegue apagá-lo; um container comprometido já manda o `host_id` que quiser |
| T7 | Repudiation | A identidade muda sem deixar rastro | Baixo | Com esta HU, o WARN "generated a host identity" aparece uma vez por nó, no primeiro início. Um WARN depois disso indica perda ou adulteração. O enrollment registra o `host_id` no servidor. O AC4 verifica |
| T8 | Information Disclosure | O volume novo expõe dados do nó ou do agent | Baixo | Só o diretório da identidade aparece em `/var/lib/aegis` (D2). Certificados e chave continuam só em `/var/lib/aegis-agent`. O `host_id` não é segredo, porque vai em toda a telemetria, e o arquivo tem modo 0600. **Com agent 0.3.0 a 0.3.6:** um symlink no lugar do `host-id` é seguido, e o conteúdo do alvo sai como `host_id` na telemetria. Para isso é preciso gravar no diretório (root no nó, ou o container), e o link resolve dentro do container: só alcança o que o agent já lê. A release com a HU287 fecha isso (`O_NOFOLLOW`, limite de tamanho, conteúdo nunca ecoado) |
| T9 | Denial of Service (vagas) | Hoje, cada restart troca o `host_id` e dispara um enrollment com a API key. Se o `agent_id` também se perde, a linha antiga continua ativa e prende uma vaga; no limite do plano, em modo enforce, um host legítimo recebe "host limit reached" | Médio hoje, Baixo depois | D2: identidade estável, sem enrollment por restart. No upgrade: um enrollment por nó afetado, com a vaga movida, não duplicada (item 11), com agent que tenha o `8423bdc`; com 0.3.0 a 0.3.6, nenhum (item 10). Sem passo manual (D7). AC4 e AC7 |
| T10 | Denial of Service | O pod não sobe: há um arquivo no lugar do diretório (o `DirectoryOrCreate` recusa) ou a identidade é inválida (falha fechada, por design) | Baixo | Exige root no nó. As mensagens do kubelet e do agent dizem o caminho. Procedimento no V5 |

---

## Acceptance Criteria

### AC1 — Volume da identidade sem machine-id
**DADO** o chart com `identity.mountHostMachineId: false`
**QUANDO** o `daemonset.yaml` é renderizado
**ENTÃO**:
- o container `agent` tem o volumeMount `{name: host-identity, mountPath: /var/lib/aegis}`;
- o pod tem o volume `{name: host-identity, hostPath: {path: /var/lib/aegis-agent-identity, type: DirectoryOrCreate}}`;
- não há volume nem mount `machine-id`, de nenhum tipo (o teste compara só o nome; review A, item 7).

### AC2 — Volume da identidade com machine-id
**DADO** `identity.mountHostMachineId: true` (padrão)
**QUANDO** o `daemonset.yaml` é renderizado
**ENTÃO** o volume e o mount do AC1 estão presentes, e o mount `machine-id` continua em `/etc/machine-id` com `readOnly: true`

### AC3 — Todas as variantes
**DADO** cada uma destas configurações: `agent.privileged` `true` e `false`, `buffer.type: pvc`, `values-staging.yaml`, `values-prod.yaml` e, desde a rodada 1 do review (A, item 3), as flags do script de instalação (endpoint público na 443, `apiKey.secretName` e `enrollment.endpoint`), `tls.secretName`, o coletor de logs e `workflows.allowScripts`
**QUANDO** o `daemonset.yaml` é renderizado
**ENTÃO**:
- o volume e o mount do AC1 estão presentes e idênticos;
- há um único mount em `/var/lib/aegis` e nenhum mount dentro dele.

### AC4 — Restart não troca a identidade (Validação, V2)
**DADO** o chart desta HU num nó em que o container não vê machine-id (`mountHostMachineId: false`, `privileged: true`)
**QUANDO** o pod é apagado e recriado 3 vezes depois do primeiro início
**ENTÃO**:
- o hash de `/var/lib/aegis-agent-identity/host-id` no nó é o mesmo nas 3 vezes;
- o arquivo é regular, de root, com modo 0600;
- o WARN "generated a host identity" não aparece em nenhum desses 3 inícios.

### AC5 — Legado migrado (V3)
**DADO** um nó com `/var/lib/aegis-agent/host-id` válido e sem `/var/lib/aegis-agent-identity`
**QUANDO** o agent sobe com o chart desta HU
**ENTÃO**:
- `/var/lib/aegis-agent-identity/host-id` tem o mesmo conteúdo do legado (mesmo hash);
- o legado continua intacto;
- no restart seguinte, não sai o WARN de identidade gerada.

### AC6 — Com machine-id, nada muda (V4)
**DADO** um nó com `/etc/machine-id` e `mountHostMachineId: true`
**QUANDO** o agent sobe e reinicia
**ENTÃO** não sai o WARN de identidade gerada, e nenhum arquivo é criado em `/var/lib/aegis-agent-identity`

### AC7 — Upgrade a partir do 0.3.7 (V1 e V2; V7 opcional)
**DADO** o chart 0.3.7 instalado num nó sem machine-id visível, com `privileged: true`
**QUANDO** o release é atualizado para o chart desta HU e o pod é recriado depois
**ENTÃO**:
- no 0.3.7, cada início mostra o WARN (o bug reproduzido);
- depois do upgrade, só o primeiro início mostra o WARN;
- nós com legado de agent anterior à v0.3.0 mantêm a identidade (AC5).

O passo manual do Q2 saiu na rodada 1 do review (D7), e com ele o caso "com a mitigação manual" deste AC.

### AC8 — CI e pacote
**DADO** o PR
**QUANDO** o CI roda
**ENTÃO**:
- os jobs `yaml-lint`, `lint`, `template` (dev, qa e prod), `unittest` (agora com a suíte do `aegis-agent`) e `security-scan` passam;
- o `Chart.yaml` tem `version: 0.3.8`;
- `helm package charts/aegis-agent` gera um pacote sem `tests/`.

---

## Security Acceptance Criteria

### SAC1 — A identidade nunca sai do nó
**DADO** qualquer combinação de `agent.privileged`, `identity.mountHostMachineId` e `buffer.type`
**QUANDO** o chart é renderizado
**ENTÃO** o volume `host-identity` é um `hostPath` em `/var/lib/aegis-agent-identity`, nunca uma PVC, um `emptyDir` ou outro tipo

### SAC2 — Montagem mínima
**DADO** o render padrão
**QUANDO** o volume `host-identity` é inspecionado
**ENTÃO**:
- só o container `agent` o monta, uma única vez, em `/var/lib/aegis`;
- não há `subPath`, `subPathExpr`, `mountPropagation` nem `readOnly`;
- o pod não tem initContainer.

### SAC3 — Caminho no nó não configurável
**DADO** valores arbitrários em `buffer.hostPath`, `agent.bufferPath`, `nameOverride` e `fullnameOverride`, e outro nome de release e namespace
**QUANDO** o chart é renderizado
**ENTÃO** o caminho do volume continua `/var/lib/aegis-agent-identity`

### SAC4 — Nenhum privilégio novo
**DADO** o render de `main` e o da branch, para `privileged` `true` e `false` combinado com `mountHostMachineId` `true` e `false`
**QUANDO** os dois são comparados com `diff`
**ENTÃO**:
- a diferença se resume ao volume, ao mount, a comentários e ao label de versão do chart;
- o security context do pod e do container, as capabilities, o `readOnlyRootFilesystem`, o RBAC e a NetworkPolicy são idênticos.

Desde a rodada 1 do review (I-3), a suíte `security_context_test.yaml` fixa isso no CI, além do `diff`:
- a lista inteira de volumes e de mounts nas 4 combinações de `privileged` e `mountHostMachineId`;
- os padrões sem nenhum `set`;
- as rules do ClusterRole e o spec da NetworkPolicy;
- o token da ServiceAccount;
- `hostPID`, `hostIPC`, `hostNetwork`, `hostUsers` e `shareProcessNamespace` ausentes.

### SAC5 — Identidade adulterada falha fechada (V5, com imagem que tenha a HU287)

**Vale a partir da release do agent com a HU287** (`0723c4d`, só na `develop`). O chart instala o `appVersion` 0.3.4, e da v0.3.0 à v0.3.6 o agent segue o symlink: com essas versões, este SAC fica como risco residual (T6, T8). O V5 rodou com a imagem `sha-0e08c6d` da `develop`, que tem a HU287.

**DADO** o `host-id` no nó trocado por um symlink para outro arquivo do nó
**QUANDO** o pod é recriado
**ENTÃO**:
- o agent não sobe, e a mensagem cita o caminho e "symbolic link (refused)";
- nenhum arquivo de identidade novo é criado;
- o alvo do link não é alterado.

### SAC6 — Operador avisado
**DADO** o `values.yaml` publicado (`helm show values`)
**QUANDO** o operador lê o bloco `identity`
**ENTÃO** o comentário diz:
- onde a identidade fica no nó;
- que o diretório deve ser só do root;
- que ele não entra em imagem de nó nem é copiado entre nós;
- que apagá-lo cria um host novo no servidor;
- que o caminho fica fora do prefixo `/var/lib/aegis-agent` e precisa ser liberado em allowlists de hostPath;
- o que acontece no upgrade, com a ressalva do agent 0.3.0 a 0.3.6, e que não há passo manual (o passo do Q2 saiu na rodada 1 do review).

### SAC7 — Nenhum hostPath gravável aninhado com outro (review B-1, rodada 1)
**DADO** o chart com as combinações padrão, `privileged: true` sem machine-id, e o coletor de logs com `tls.secretName` e `workflows.allowScripts`
**QUANDO** o `daemonset.yaml` é renderizado
**ENTÃO**:
- os únicos mounts graváveis (sem `readOnly`, ou com `readOnly: false`) são `buffer` e `host-identity`;
- nenhuma origem de hostPath fica dentro de `/var/lib/aegis-agent` ou de `/var/lib/aegis-agent-identity`;
- nenhuma é ancestral delas (`/`, `/var`, `/var/lib`);
- nenhum outro volume usa a mesma origem;
- toda origem de hostPath é canônica: sem `//`, sem componente `.` ou `..` e sem barra no fim (review B, N-1, rodada 2).

O prefixo é comparado por componente: `/var/lib/aegis-agent-identity` é irmão de `/var/lib/aegis-agent`, não filho. O teste vê a forma escrita do caminho; um guard genérico no template (normalizar com `clean` e falhar por prefixo) fica para o card do B2.

---

## Tasks

1. **RED.** Criar `charts/aegis-agent/.helmignore` (com `tests/`) e a suíte `charts/aegis-agent/tests/host_identity_test.yaml`, cobrindo AC1 a AC3 e SAC1 a SAC3. Rodar `helm dependency build charts/aegis-agent && helm unittest charts/aegis-agent` e confirmar que falha por falta do volume. Registrar a saída no Story History. Commit `test(HU290): ...`. → AC1 a AC3, SAC1 a SAC3
2. **GREEN.** Adicionar o volume e o mount no `daemonset.yaml` (D2), com um comentário que cita o `FALLBACK_HOST_ID_PATH` do agent e esta HU. Commit `fix(HU290): ...`. → AC1 a AC3, SAC1 a SAC3
3. **Mutações de controle**, sem commit. Cada uma tem que derrubar pelo menos um teste:
   - `mountPath` errado;
   - `subPath` no mount;
   - mount condicionado ao `mountHostMachineId`;
   - volume dentro do `if` do `buffer.type`.
4. **Documentação e versão.** Comentário do bloco `identity` no `values.yaml` (SAC6, sem value novo) e `Chart.yaml` em 0.3.8 (D10). Commit `chore(HU290): ...`. → SAC6, AC8
5. **Checagens locais**:
   - `make yamllint`;
   - `make lint CHART=aegis-agent`;
   - `make template CHART=aegis-agent ENV=dev|qa|prod`;
   - `make test`;
   - o diff do SAC4, com um script descartável fora do repo;
   - `helm package charts/aegis-agent` e `tar tzf` no pacote, sem `tests/`.
   → AC8, SAC4
6. **Self-review e review adversarial** (checklist de segurança, buscar 3 ou mais achados). Gate 3.
7. **Validação**, que o dev roda (seção Validação). Resultado no Story History. → AC4 a AC7, SAC5
8. **PR para `main`** com o template, CI verde, aprovação e merge. O publish leva o 0.3.8 para o GHCR. → AC8
9. **Fechar**: card no Trello (subtasks, anexos e Done), cards do Q1 e do Q4 e nota de upgrade (sem passo manual desde a rodada 1 do review).

---

## Arquivos Envolvidos

**dodo_helm_charts** (lista fechada)
- `docs/stories/HU290-story.md` (este arquivo)
- `charts/aegis-agent/templates/daemonset.yaml` (volume e mount)
- `charts/aegis-agent/values.yaml` (só o comentário do bloco `identity`)
- `charts/aegis-agent/Chart.yaml` (versão 0.3.8)
- `charts/aegis-agent/tests/host_identity_test.yaml` (novo)
- `charts/aegis-agent/tests/security_context_test.yaml` (novo, acrescentado na implementação: guarda do SAC4 no helm-unittest)
- `charts/aegis-agent/.helmignore` (novo, com `/tests/` desde a rodada 1 do review)
- `README.md` (nota de upgrade e troubleshooting da identidade na seção do chart público; o repo não tem CHANGELOG nem README por chart)

Ficam como estão: `configmap.yaml`, `values-staging.yaml`, `values-prod.yaml`, `charts/_library`, CI e Makefile. Nenhum outro repo muda.

---

## Dev Notes

### Padrões a seguir
- O `mountPath` é `/var/lib/aegis` porque o agent grava em `FALLBACK_HOST_ID_PATH` (`crates/agent-platform/src/common.rs:44`). O comentário no template registra esse contrato em inglês neutro, sem nomes internos (review M-3); se o agent mudar o caminho, o chart acompanha na mesma release.
- O volume fica fora de qualquer `if`: não depende de `identity.mountHostMachineId`, de `agent.privileged` nem de `buffer.type`.
- Esboço da suíte (sintaxe do helm-unittest v0.6.2, a mesma do CI):

  ```yaml
  suite: aegis-agent host identity persisted on the node (HU290)
  templates:
    - templates/daemonset.yaml
  tests:
    - it: mounts the host identity directory without the node machine-id
      set:
        identity.mountHostMachineId: false
      asserts:
        - contains:
            path: spec.template.spec.containers[0].volumeMounts
            content:
              name: host-identity
              mountPath: /var/lib/aegis
        - contains:
            path: spec.template.spec.volumes
            content:
              name: host-identity
              hostPath:
                path: /var/lib/aegis-agent-identity
                type: DirectoryOrCreate
  ```

  Os demais casos repetem as duas asserções com `set` ou `values` (`../values-staging.yaml`, `../values-prod.yaml`). Também verificam o mount do `machine-id` no AC2 e a ausência de initContainer no SAC2.
- Rode `helm dependency build charts/aegis-agent` antes do `helm unittest`. O diretório `charts/aegis-agent/charts/` é ignorado pelo git.
- O `.yamllint.yml` ignora `charts/*/templates/`, mas não `charts/*/tests/`, então a suíte precisa passar no yamllint (indentação de 2 e sequências consistentes).
- O comentário do `values.yaml` fica em inglês, como o resto do arquivo, que é público.
- No log da migração do legado, o agent escreve o mesmo WARN "generated a host identity" (`common.rs:270-277`), embora não tenha gerado nada. Isso é esperado no AC5 e não conta como falha.
- Na Validação e no PR, registre só hashes e contagens. Nunca valores de identidade, nomes de nó, IPs ou endpoints.
- Commits separados (`test(HU290)`, `fix(HU290)`, `chore(HU290)`), com `Refs: HU290`.

### NÃO fazer (anti-patterns)
- `subPath`, `mountPropagation` ou `readOnly: true` no volume da identidade.
- Value para o caminho no nó (D4), ou caminho com o nome do release ou do namespace.
- initContainer, `chmod`, `chown` ou imagem extra (busybox) no chart.
- Montar o `/var/lib/aegis` do nó (D3).
- Pôr a origem de um hostPath gravável dentro de outro hostPath, ou acima dele (SAC7, B-1).
- Documentar passo manual que rode como root em caminhos que o container grava (D7).
- Mudar o `mountPath` do `buffer`, o `agent.bufferPath`, o `agent_id_path` ou os caminhos dos certificados.
- Pôr `DODO_HOST_ID` no chart.
- Mexer no security context. O B1 é outro card.
- Tocar `values-staging.yaml`, `values-prod.yaml`, `charts/_library` ou outros charts.

---

## Validação (o dev roda)

Use um cluster descartável, sem dados de cliente: kind, k3d ou uma VM. Um nó basta; com dois, o V3 fica independente do V2. Passe o contexto em todo comando e nunca use o contexto padrão do kubectl. O cluster pode até ter `/etc/machine-id` nos nós: com `mountHostMachineId: false`, o container não o vê, e para o agent é um nó sem machine-id.

```bash
CTX='<contexto-do-cluster-descartavel>'  # troque pelo contexto
NS=hu290
# Funções em vez de strings: funcionam igual em bash e zsh.
k() { kubectl --context "$CTX" -n "$NS" "$@"; }
h() { helm --kube-context "$CTX" -n "$NS" "$@"; }
# Sem backend: o agent resolve a identidade no boot, antes do transporte.
VALS=(--set identity.mountHostMachineId=false --set agent.privileged=true --set agent.disableHealthChecks=true)
# Comando no nó (pod de debug privilegiado; o disco do nó fica em /host).
node_sh() { kubectl --context "$CTX" -n "$NS" debug node/"$1" -q -it --profile=sysadmin --image=busybox:1.36 -- sh -c "$2"; }
warns() { k logs "$1" | grep -c 'generated a host identity'; }
```

- **V0. Imagem.** Use a que o `get.sh` instalaria: `image.repository` e `image.tag` da release atual do agent, v0.3.0 ou mais nova. Para o V5, use uma imagem com a HU287 (`develop` a partir de `0723c4d`).
- **V1. Reproduzir no 0.3.7** (AC7):
  1. Instale com `h install aegis-agent oci://ghcr.io/oppervisiontech/charts/aegis-agent --version 0.3.7 --create-namespace "${VALS[@]}"`, ou a partir de uma worktree de `origin/main`.
  2. Apague o pod duas vezes. Em cada pod novo, `warns <pod>` deve dar 1.
  3. Confira que `node_sh <no> 'ls -la /host/var/lib/aegis-agent /host/var/lib/aegis-agent-identity'` não mostra `host-id` e que `/var/lib/aegis-agent-identity` não existe.
- **V2. Upgrade** (AC4 e AC7):
  1. `helm dependency build charts/aegis-agent`.
  2. `h upgrade aegis-agent ./charts/aegis-agent "${VALS[@]}"`.
  3. Primeiro pod: `warns` dá 1. No nó, `stat -c '%U %a %F' /host/var/lib/aegis-agent-identity/host-id` dá `root 600 regular file`. Anote o `sha256sum` do arquivo.
  4. Apague o pod 3 vezes. Em cada pod, `warns` dá 0 e o hash é o mesmo.
- **V3. Legado** (AC5), num nó limpo ou depois de `h uninstall aegis-agent`:
  1. Prepare o nó com `node_sh <no> 'rm -rf /host/var/lib/aegis-agent-identity; printf hu290-legacy-test > /host/var/lib/aegis-agent/host-id; chmod 600 /host/var/lib/aegis-agent/host-id'`.
  2. Instale o chart da branch com `"${VALS[@]}"`.
  3. Confira que `sha256sum` de `/host/var/lib/aegis-agent-identity/host-id` é igual ao do legado e que o legado continua lá.
  4. O primeiro início mostra o WARN da migração. Num restart, `warns` dá 0.
- **V4. Com machine-id** (AC6):
  1. Num nó com `/etc/machine-id`, apague `/host/var/lib/aegis-agent-identity`.
  2. Instale com `--set identity.mountHostMachineId=true --set agent.privileged=true --set agent.disableHealthChecks=true`.
  3. Confira que `warns` dá 0 e que `/host/var/lib/aegis-agent-identity` fica vazio depois de um restart.
- **V5. Adulteração** (SAC5, imagem com a HU287):
  1. Guarde uma cópia: `cp` de `/host/var/lib/aegis-agent-identity/host-id` para `/host/tmp/hu290-host-id.bak`.
  2. Troque o arquivo por um symlink: `ln -sf /etc/hostname /host/var/lib/aegis-agent-identity/host-id`.
  3. Apague o pod. Ele deve falhar com "persisted host identity ... is a symbolic link (refused)", e `/host/etc/hostname` continua igual.
  4. Restaure a cópia (`rm` no link, `cp` e `chmod 600`). O pod volta com o mesmo hash.
- **V6. Modo não privilegiado** (confirma o B1, não é falha desta HU):
  1. Instale com `--set identity.mountHostMachineId=false --set agent.privileged=false`.
  2. O esperado é CrashLoop com permissão negada em `/var/lib/aegis-agent/agent-id`.
  3. Registre a mensagem para o card do Q1.
- **V7. Opcional: servidor**, com uma org de teste no staging e self-enrollment:
  1. Crie o Secret da API key e use o `enrollment.endpoint` do staging.
  2. Depois do V2, os restarts devem mostrar só o refresh do token, sem "starting enrollment".
  3. Na tabela `agents`, só leitura: o `host_id` do agent não muda entre restarts, e o número de hosts ativos é o mesmo antes e depois do upgrade.
  4. Use uma imagem com o `8423bdc` para ver o enrollment da troca de host; com 0.3.0 a 0.3.6 não há enrollment no upgrade, e o `host_id` do servidor só muda na renovação do certificado (item 10). O passo manual do Q2 saiu na rodada 1 do review.
- **V8. Limpeza**:
  1. `h uninstall aegis-agent`.
  2. Em cada nó, `rm -rf /host/var/lib/aegis-agent /host/var/lib/aegis-agent-identity`, só no cluster descartável.
  3. Apague os pods `node-debugger-*` e o namespace.

---

## Resultado da validação (k3s local, 2026-12-10)

Rodada pelo agente AI depois do Gate 3, de V1 a V6. O V7 fica com o dev (Q5).

**Nota da rodada 1 do review (B-1).** Esta validação rodou com a origem antiga, `/var/lib/aegis-agent/host-identity`; os caminhos de nó abaixo são os daquela execução. A correção muda só a origem do hostPath, para `/var/lib/aegis-agent-identity`, e não repeti o k3s. V2 a V5 continuam válidos porque:
- o agent só vê o `mountPath` `/var/lib/aegis`, que não mudou, e o volume continua `hostPath` com `DirectoryOrCreate`, criado pelo kubelet como root 0755;
- o legado do V3 é lido pelo volume `buffer`, em `/var/lib/aegis-agent/host-id`, que não muda;
- a recusa do symlink no V5 é do agent, sobre o arquivo dentro do mount;
- o render novo foi conferido pelos testes do chart (SAC1, SAC3 e SAC7).

O V6 também vale: o diretório novo nasce root 0755, como o antigo.

### Ambiente

- **Cluster:** k3s v1.37.3-k3s1 num container Docker privilegiado. Um nó, que é o próprio container, onde ficam os hostPaths. Traefik e metrics-server desligados.
- **Acesso:** kubeconfig isolado, com a API em 127.0.0.1. Todo `kubectl` e todo `helm` passou por um wrapper que abortava se o contexto não fosse o do k3s local.
- **Release:** `aegis-agent` no namespace `hu290`. O V1 usou o chart 0.3.7, de `git archive acafce4`. O V2 a V6 usaram o chart da branch, de `git archive` do HEAD. Os dois passaram por `helm dependency build`.
- **Imagem:** `ghcr.io/oppervisiontech/aegis-agent:sha-0e08c6d`, de `develop` com a HU287.
  - Ela só existe para amd64 e o nó é arm64. Usei uma reembalagem só para o teste, com o mesmo filesystem e a mesma config (User 0, `SSL_CERT_FILE`, `WORKDIR /`), marcada como arm64.
  - O binário do agent tem o mesmo sha256 do original (`050b648d74d6…`) e roda sob a emulação binfmt do kernel.
  - A imagem foi importada direto no containerd do k3s.
- **Sem servidor:** sem backend, sem Secret e sem API key. O agent resolve a identidade no boot, antes do transporte.
- **Values:** `agent.ingestorEndpoint=localhost:50051` (ver B4), `agent.privileged=true`, `agent.disableHealthChecks=true` e `identity.mountHostMachineId=false`, salvo onde o resultado diz outra coisa.
- **Diferenças do roteiro:**
  - Os comandos no nó rodaram com `docker exec` no container do k3s, no lugar de `kubectl debug node`.
  - "Restart" aqui é matar o processo do agent: o kubelet reinicia o container no mesmo pod. Fiz também as deleções de pod indicadas.
  - O WARN foi contado no log de cada início. Os hashes estão cortados em 12 caracteres e são só de valores de teste.

### Resultados

- **V1, chart 0.3.7: bug reproduzido.**
  - Cada início loga o WARN "no machine-id found: generated a host identity".
  - O `host-id` fica na camada do container, em `/var/lib/aegis/host-id`, root 600.
  - Num restart do container, ele mudou de `a78c73c244f6` para `09fc99268bb0`. O `agent-id` do hostPath ficou igual.
  - No nó não existe `host-identity`.
- **V2, upgrade para o 0.3.8 (revisão 2): passou.**
  - O mount `host-identity` aparece em `/var/lib/aegis`. O primeiro início loga 1 WARN.
  - No nó, o diretório é root:root 755 e o `host-id` é arquivo regular root 600, com hash `89426f6a19cb`, igual ao que o agent lê.
  - Em 3 restarts do container e 1 deleção do pod, o hash ficou o mesmo e o log teve 0 WARN.
  - O diretório só tem o `host-id`, sem arquivo temporário.
- **V3, legado: passou.**
  - Preparo: `uninstall`, `host-identity` apagado e um legado de teste com modo 600.
  - O `host-id` novo tem o mesmo hash do legado (`2da91e1427ce`), e o legado continua no lugar.
  - O primeiro início loga 1 WARN: a migração usa a mesma mensagem, com o caminho `/var/lib/aegis/host-id`.
  - Num restart, 0 WARN e o mesmo hash.
- **V4, com machine-id: passou.**
  - Preparo: `/etc/machine-id` de teste no nó (444), `host-identity` apagado, `mountHostMachineId=true`.
  - O agent vê o machine-id do nó (mesmo hash) e loga 0 WARN.
  - O `host-identity`, criado pelo kubelet como root 755, fica com 0 arquivos, também depois de um restart.
- **V5, adulteração (SAC5): passou.**
  - Partindo do legado migrado (`2da91e1427ce`), troquei o `host-id` por um symlink para `/etc/hostname` e matei o container.
  - O agent sai com código 1: "parse error: persisted host identity /var/lib/aegis/host-id is a symbolic link (refused): restore it, or set DODO_HOST_ID…".
  - O diretório só tem o symlink, e o `/etc/hostname` do nó não mudou.
  - Restaurei a cópia (`cp` e `chmod 600`) e apaguei o pod. O pod novo subiu com 0 restarts, o mesmo hash e 0 WARN.
- **V6, modo não privilegiado: o B1 se confirma.** Esse modo não sobe, nem antes nem depois desta HU.
  - Em todas as variantes abaixo, o pod roda com uid e gid 65534 e `readOnlyRootFilesystem: true`. Ele entra em CrashLoop (2 restarts em 25 s) e nunca fica pronto.
  - **a. Estado deixado pelos testes como root** (`host-id` root 600): "IO error: reading persisted host identity /var/lib/aegis/host-id: Permission denied (os error 13); it belongs to uid 0 with mode 0600: make it readable by the user the agent runs as (a manual run as root creates it root-only)".
  - **b. Nó limpo, sem machine-id:** "IO error: Permission denied (os error 13)". O kubelet cria `/var/lib/aegis-agent` e `host-identity` como root 755, e o `host-identity` fica vazio.
  - **c. Nó limpo, com machine-id**, que é a combinação padrão do chart (`privileged: false`, `mountHostMachineId: true`): "Permission denied (os error 13)". O agent não cria nada no hostPath, nem `agent-id` nem `buffer/`; só existe o `host-identity` vazio que o kubelet criou.
  - **d. Comparação com o chart 0.3.7, nó limpo, sem machine-id:** "IO error: Read-only file system (os error 30)". O fallback da identidade cai na raiz somente leitura.
  - **Não é regressão desta HU:** o modo já não subia antes, e o erro só muda de EROFS para EACCES.
  - **Roteiro × resultado:** o roteiro esperava permissão negada no `agent-id`. Isso se confirma na variante c; nas outras, a identidade falha antes.
  - As mensagens ficam registradas para o card do B1 (Q1).
- **V7, servidor: não rodado.** Fica com o dev, com uma org de teste no staging (Q5).
- **V8, limpeza: feita.**
  - Apagados: o container do k3s com seus volumes anônimos, a imagem de teste, o kubeconfig e os arquivos temporários.
  - A imagem `rancher/k3s` foi mantida.

### Achado novo: B4 (fora desta HU)

Agents a partir da v0.3.0 recusam upstream em texto puro fora de loopback: "validation error: plaintext upstream is only permitted on loopback", em `crates/agent-config/src/loader.rs`.

Sem `tls.secretName` e sem `apiKey.secretName`, o chart desliga o TLS e usa o endpoint padrão `aegis-ingestor:50051`. Essa combinação cai na recusa, e o pod entra em CrashLoop ao carregar a config, antes de resolver a identidade. Quem usa self-enrollment ou Secret estático não é afetado, porque o TLS fica ligado.

Na validação, contornei com `localhost:50051`, que o agent e o chart tratam como loopback. O B4 pede um card próprio: o chart deveria recusar ou documentar essa combinação.

### V2 e V4 repetidos com o caminho novo (rodada 2 do review, N-4)

Mesmo procedimento e mesmo ambiente da primeira execução:
- k3s v1.37.3-k3s1 em Docker, kubeconfig isolado e wrapper de guarda;
- a mesma reembalagem arm64 de `sha-0e08c6d`, com o mesmo ID de imagem e o binário com sha256 `050b648d74d6…`;
- `localhost:50051` por causa do B4;
- chart 0.3.7 de `acafce4` e chart da branch de `git archive` do `d659a9a`, com a origem `/var/lib/aegis-agent-identity`.

- **V2, upgrade do 0.3.7 para a branch: passou.**
  - No 0.3.7, o primeiro início loga 1 WARN, e o nó não tem `/var/lib/aegis-agent-identity` nem `/var/lib/aegis-agent/host-identity`.
  - Depois do upgrade (revisão 2), o pod tem o volume `host-identity` com hostPath `/var/lib/aegis-agent-identity` e `DirectoryOrCreate`, montado em `/var/lib/aegis`. O primeiro início loga 1 WARN.
  - No nó, `/var/lib/aegis-agent-identity` é root:root 755 e o `host-id` é arquivo regular root:root 600, com hash `ea1a63a44084`, igual ao que o agent lê. O caminho antigo não existe.
  - Em 3 restarts do container (restarts 1 a 3) e 1 deleção do pod, o hash ficou o mesmo e o log teve 0 WARN. O diretório só tem o `host-id`.
- **V4, com machine-id: passou.**
  - Preparo: `uninstall`, diretório da identidade apagado e `/etc/machine-id` de teste no nó (444, 33 bytes); install com `mountHostMachineId=true`.
  - O agent vê o machine-id do nó (mesmo hash `fa7ccd7d9cfd`) e loga 0 WARN.
  - `/var/lib/aegis-agent-identity`, criado pelo kubelet como root:root 755, fica com 0 arquivos, também depois de um restart (0 WARN).
- **Limpeza: feita.**
  - Apagados: o container com seus volumes anônimos, a imagem de teste, o kubeconfig e os temporários.
  - A imagem `rancher/k3s` foi mantida.

---

## Review adversarial

### Rodada 1 (PR `dodo_helm_charts#73`, 2026-12-10)

Dois revisores: A (correção) e B (segurança). A severidade segue a triagem da rodada. Cada teste novo foi provado com os scripts de mutação dos revisores, adaptados ao caminho novo e rodados contra a worktree.

**Bloqueante**
- **B-1 (B): hostPath da identidade dentro do hostPath gravável `buffer`.** Um container comprometido troca `/var/lib/aegis-agent/host-identity` por um symlink, e o kubelet monta o alvo com escrita no próximo início. Hoje não é explorável (B1), mas a correção do B1 armaria o escape. O T5(b) estava errado.
  - Decisão: origem em `/var/lib/aegis-agent-identity`, irmã do buffer, com `DirectoryOrCreate` e o mesmo `mountPath`; SAC7 novo; allowlists de hostPath avisadas; k3s não repetido (nota em "Resultado da validação").
  - Commits: `b0eab0f` (RED, 13 de 18 falham), `08d2584` (GREEN), `b244919` (values e README), `8fa0dea` (story).
  - Mutações de caminho antigo, outro caminho aninhado, mesmo caminho do buffer e `/var/lib`: derrubam 22 de 27 testes cada, entre eles os 3 do SAC7.

**Importantes**
- **I-1 (B) e item 2 (A): o chart instala o agent 0.3.4, sem a HU287 nem o `8423bdc`.**
  - Decisão: `appVersion` não muda neste PR.
  - A ressalva de versão vai para o item 10, o impacto do upgrade, T5, T6, T8, T9 e o SAC5, e o V5 fica registrado como rodado com imagem da `develop`.
  - O passo manual do Q2 sai do README e do `values.yaml`. **Desvio do Gate 2 (Q2)**, pelos motivos registrados em "Impacto do upgrade"; um script defensivo pode vir com a release do agent que trouxer a HU287 e o `8423bdc`.
  - Commits: `b244919` e `8fa0dea`.
- **I-3 (B): a suíte do SAC4 deixava passar 10 mutações.**
  - Decisão: `equal` nas listas inteiras de volumes e mounts nas 4 combinações, caso sem `set`, rules do ClusterRole, spec da NetworkPolicy, token da ServiceAccount, `hostUsers` e `shareProcessNamespace`.
  - Na reexecução, `!@.readOnly` do SAC7 não pegava `readOnly: false` (M2 e M9 passavam); o filtro foi corrigido.
  - Commits: `d59f2e6` e `b78e030`. As 10 mutações do B passavam com 15 de 15 testes e agora falham, de 1 a 8 testes cada.
- **Item 3 (A): faltavam as combinações reais de instalação.**
  - Decisão: casos com as flags do script de instalação (endpoints de exemplo), `tls.secretName`, coletor de logs e `workflows.allowScripts`; a âncora `&identity` exige um único mount em `/var/lib/aegis` e nenhum dentro dele.
  - Commit: `b925e4c`. As mutações `if-not-tls`, `if-not-apikey`, `if-no-workflows` e `volume-in-logs-if` passavam e agora falham; `dup-mountpath` e `shadow-file` caem também nesta suíte.

**Menores**
- **Item 4 (A): `.helmignore` sem âncora** tiraria `templates/tests/` do pacote. Decisão: `/tests/`. Commit: `09c3b08`, conferido numa cópia com `templates/tests/`.
- **Item 5 (A): `host-id` de 0 bytes** com agent 0.3.x (disco cheio ou morte entre `create_new` e `write_all`). Decisão: troubleshooting no README (apagar o arquivo vazio). Commit: `b244919`.
- **Item 6 (A): com `buffer.type: pvc`**, o legado vem da PVC e a migração copia o mesmo id para cada nó, agora de forma persistente. Decisão: registrado no T3; o B3 (card dWOqAaJK) resolve; o comportamento do `pvc` não muda. Commit: `8fa0dea`.
- **Item 7 (A): o AC1 comparava o elemento inteiro do `machine-id`.** Decisão: `notContains` só pelo nome, com `any: true`. Commit: `7cf3eeb`; a mutação `machineid-fileorcreate` passa a derrubar o teste do AC1.
- **M-1 (B): Pod Security não é padrão do Kubernetes.** Decisão: T1 e T4 tratam isso como premissa do cluster, não como mitigação do chart. Commit: `8fa0dea`.
- **M-3 (B): referências internas nos comentários do template publicado.** Decisão: inglês neutro. Commit: `bb9578c`. Só comentário: o helm-unittest não vê comentários, então não houve RED; o `helm template` mostrava 3 ocorrências e agora 0.

**Fora do escopo** (só registrados, sem mudança)
- Colisão de versão com o PR #66, que também sobe para 0.3.8, e o publish que pula em silêncio versão já publicada (item 14): a sessão principal resolve a versão na hora do merge.
- Imagem padrão `enzotrevisan9/dodo-agent`, de conta pessoal no Docker Hub: risco de cadeia de suprimento que já existia; pede card próprio.
- `values-staging.yaml` e `values-prod.yaml` no pacote público: já existia.

**Mutação viva:** `value-toggle` (A), que condiciona o mount a um value inexistente (`identity.persist`). Nenhum teste seta esse value. O SAC3 e o D4 proíbem criar o value, e o review pega quem o criar.

### Rodada 2 (2026-12-10)

Os dois revisores confirmaram o B-1 resolvido e não acharam nada bloqueante ou importante novo. Todos os achados abaixo são menores.

- **N-2 (B): testes de privilégio que ainda passavam.**
  - Decisão: o render guard fixa subjects e roleRef do ClusterRoleBinding. Com `workflows.allowScripts`, fixa também os labels de Pod Security restricted do Namespace, as rules do Role e o RoleBinding. Há `failedTemplate` para `kube-system`, `default` e o namespace do release.
  - Commit: `ff98439`. W1, W2, W3 e W6 passavam e agora falham.
  - W4 (Secret com `readOnly: false`) segue vivo, aceito como inócuo: o kubelet monta Secret só para leitura de qualquer forma.
- **Item 3 (A): values nunca variados.**
  - Decisão: o caso único do revisor A, com todas as outras configurações fora do padrão ao mesmo tempo.
  - Commit: `e0469af`. `if-np-enabled`, `if-sa-create`, `if-no-enrollmentca`, `if-k8s-collector` e `if-no-tolerations` passavam e agora falham.
- **N-1 (B): caminho não canônico.**
  - Decisão: o SAC7 recusa origem com `//`, com componente `.` ou `..`, ou com barra no fim.
  - Commit: `e406006`. S4, S5 e S6 passavam com a suíte do SAC7 sozinha; S11 passava até com a suíte completa. Agora as quatro falham, inclusive só com o SAC7.
  - O guard genérico no template (normalizar com `clean` e falhar por prefixo) fica para o card do B2.
- **N2 (A): nome da suíte do SAC4.**
  - Decisão: "aegis-agent host access and privileges (render guard)", com um cabeçalho que diz que a suíte é um snapshot de propósito e exige atualização consciente, com revisão de segurança.
  - Commit: `fc7144f`. Nenhuma asserção mudou.
- **Item 2 (A), N-3 (B) e N1 (A): documentação.** Commits `fbf0a32` (README e `values.yaml`) e `d659a9a` (story):
  - versões "agent 0.3.0 a 0.3.6": na 0.2.x o fallback já ficava no volume `buffer`;
  - aviso de que symlink, FIFO ou arquivo grande no `host-id` não são recusados até a release do agent com a HU287;
  - allowlist com as duas entradas exatas, nunca um pai comum, `readOnly: false` no Gatekeeper, Gatekeeper e Kyverno citados e o PSP fora;
  - sintoma, como conferir e `helm upgrade --wait`;
  - arquivo de 0 bytes: apagar só se continuar vazio ou com o pod parado no nó;
  - T2 com os dois diretórios.
- **M-2 (B): volume montado também com machine-id.**
  - Decisão: aceito, sem mudança. Um `/etc/machine-id` vazio no nó passa no `type: File` e leva o agent ao fallback (D2).
  - Com o B-1 corrigido, montar sempre custa um diretório vazio, root 0755, no nó.
- **`value-toggle` (A): aceito.** A mutação depende de um value que não existe.
  - Melhoria futura, fora do escopo: um `values.schema.json` com `additionalProperties: false` recusaria values desconhecidos como `identity.persist`.
- **N-4 (B): validação com o caminho novo.** V2 e V4 repetidos no k3s e aprovados. Commit: `7908502`; detalhes em "Resultado da validação".
- **Fora do PR:** o revisor A mostrou que o #66 já está superado pelo `main` (`780939f`). A colisão de versão fica com a sessão principal.

**Mutações no HEAD da entrega**, scripts dos revisores adaptados à worktree:
- A, rodada 1: 20 de 21 mortas. Viva: `value-toggle`.
- A, rodada 2: 39 de 40 mortas. Viva: `value-toggle`.
- B, rodada 1: 10 de 10 mortas.
- B, rodada 2, suíte completa: 17 de 18 mortas. Viva: W4, aceita.
- B, rodada 2, série S só com o SAC7: 10 de 11 mortas. Viva: S7, com o buffer em `/var/log`, mesma origem do `varlog` somente leitura. A suíte completa a mata pelo render guard. O SAC7 só conhece as origens fixas do chart; o guard genérico é do card do B2.

---

## Story History

- **2026-11-03, `dodo_agent#7` (`4e03613`, v0.3.0):** o fallback da identidade foi de `/var/lib/aegis-agent/host-id` para `/var/lib/aegis/host-id`, e o caminho antigo virou legado migrado. O chart não acompanhou (item 9).
- **2026-11-14, review de UX do `dodo_agent`:** registrou que, sem `/etc/machine-id` e sem volume em `/var/lib/aegis`, cada recriação gera um host novo. No staging, isso estava resolvido com hostPath.
- **2026-11-15, `dodo_helm_charts#61` (`89efbb9`):** criou o `identity.mountHostMachineId` (padrão `true`), que monta o machine-id do nó. Resolve os nós com machine-id; com `false`, a identidade continua na camada do container.
- **`dodo_helm_charts#47`:** corrigiu o `default true` em booleanos do `_helpers.tpl`. O `default 65534` do uid é da mesma classe e ficou (B1).
- **`dodo_ingestor` HU282 e HU283 (`develop`):** agent `replaced` por host e vagas contadas por host no registro. É a base do impacto do upgrade (item 11).
- **2026-12-10, HU287 (`dodo_agent#84`, `0723c4d`):** publicação da identidade sem corrida, leitura endurecida e falha no boot para identidade inválida. Vetou caminho configurável para o `host-id`. O review apontou a falta do volume no chart, e daí saiu este card.
- **2026-12-10, SPEC e THREAT da HU290 (esta story):**
  - Chart renderizado localmente (Helm 3.19) nas variantes de `privileged`, `mountHostMachineId` e `buffer.type`.
  - Protótipo descartável do volume, fora do repo: renderiza nas variantes e passa no `helm lint`.
  - Lidos o agent (`develop` e tags v0.3.x), o ingestor e o query_api (`develop`) e o DaemonSet do staging.
  - Achados B1 a B3. Nada implementado.
- **2026-12-10, Gate 2 aprovado pelo dev, com todas as recomendações:**
  - Q1: o B1 vira card próprio, Security-Critical e prioritário, criado à parte. Não é corrigido nesta HU.
  - Q2: nota de upgrade com o passo manual de copiar `/var/lib/aegis-agent/certs/host-id` para o caminho novo, sem card no agent. A nota vai no comentário do `identity` no `values.yaml` e no `README.md` do repo, onde fica a documentação do chart público (sem CHANGELOG nem README por chart). O `README.md` entra nos Arquivos Envolvidos.
  - Q3: sem value para mudar ou desligar o caminho.
  - Q4: B2 e B3 viram um card só, criado à parte, em que o chart passa a recusar `buffer.type: pvc`. Fora desta HU.
  - Q5: V1 a V6 obrigatórios e V7 recomendado, rodados pelo dev num cluster depois do Gate 3.
- **2026-12-10, implementação (Gate 3 pendente):**
  - Ambiente: Helm v3.17.0 e helm-unittest v0.6.2, as versões do CI, instalados fora do repo e sem mexer na configuração global. Os testes rodaram com o mesmo laço do job `unittest` (`helm dependency build` e `helm unittest` em cada chart com `tests/`).
  - RED (`8cebeef`, `tests/host_identity_test.yaml`): 11 de 11 testes falham nas asserções do volume e do mount `host-identity`, e as de controle passam (machine-id, PVC do buffer, um container, sem initContainer).
    - A primeira tentativa falhou pelo motivo errado, com erro de render: o `daemonset.yaml` inclui o `configmap.yaml` no `checksum/config`, e o helm-unittest só carrega os templates listados. A suíte passou a carregar os dois e a aplicar as asserções só no DaemonSet.
    - No v0.6.2, o `lengthEqual` com filtro JSONPath conta 0 mesmo quando o elemento existe. O SAC2 usa `contains` com `any: true` e `count: 1`, conferido numa cópia descartável (passa com o elemento, falha com `count: 2` e com nome ausente).
  - Guarda do security context (`cae330a`, `tests/security_context_test.yaml`): fixa o contexto renderizado hoje do pod e do container e a ausência de hostPID, hostIPC e hostNetwork, com `privileged` e `mountHostMachineId` em `true` e `false`. Não tem RED: passa antes da mudança (4 de 4). Mutações numa cópia descartável a derrubam: `readOnlyRootFilesystem: true` no modo privilegiado (2 de 4), `SYS_ADMIN` a mais (2 de 4) e `hostPID` (4 de 4). Ela fixa o uid 65534 do B1, e o card do B1 vai mudar esse valor de propósito.
  - GREEN (`7d60612`): volume e mount no `daemonset.yaml`; 15 de 15 testes. Mutações de controle derrubadas, cada uma por pelo menos um teste:
    - `mountPath` errado, `subPath`, `readOnly` e tipo `Directory`: 10 testes cada;
    - caminho por release: 10;
    - mount condicionado ao machine-id: 6;
    - volume dentro do `if` do buffer: 1;
    - segundo mount: 1.
  - `.helmignore` (`3605133`): antes, o `helm package` levava as duas suítes; depois, não leva, e o `helm unittest` continua achando as duas.
  - Documentação (`6b2cb83`): comentário do `identity` no `values.yaml` (SAC6, com a nota do Q2) e a nota de upgrade no `README.md`. O comentário "Buffer storage" voltou para cima do bloco `buffer`.
  - Versão (`923efd1`): chart 0.3.8, `appVersion` 0.3.4.
  - Checagens locais com Helm 3.17:
    - `yamllint -c .yamllint.yml charts/ values/`: ok, só os avisos antigos do `aegis-timescaledb`;
    - `helm lint`, `make lint CHART=aegis-agent` e `make test`: ok;
    - `helm template` com `values/values-{dev,qa,prod}.yaml`, como o job `template`: o volume e o mount aparecem nos três.
  - SAC4, `diff` do render de `main` (`acafce4`) contra a branch, com `privileged` e `mountHostMachineId` em `true` e `false` e com `buffer.type: pvc`:
    - aparecem o volume, o mount, os comentários, o label `helm.sh/chart` e o `checksum/config`;
    - o checksum muda porque o label de versão está no ConfigMap, cujo `data` é idêntico;
    - ClusterRole, ClusterRoleBinding, NetworkPolicy e ServiceAccount são idênticos fora os labels.
  - O `kubesec` do job `security-scan` não rodou localmente; no CI ele só gera aviso.
  - Desvios da story:
    - a guarda do SAC4 virou uma suíte própria no helm-unittest, além do `diff`;
    - a suíte carrega também o `configmap.yaml`;
    - o SAC2 usa `contains` com `any` e `count` no lugar de `lengthEqual`;
    - o `.helmignore` entrou num commit GREEN, não no RED;
    - o comentário "Buffer storage" mudou de lugar;
    - o SAC4 também vê o `checksum/config`, consequência do label de versão.
- **2026-12-10, Gate 3 aprovado pelo dev; validação V1 a V6 num k3s local** (detalhes em "Resultado da validação"):
  - o V1 reproduz o bug no 0.3.7, e o V2 a V5 passam;
  - o V6 confirma o B1 e mostra que o modo não privilegiado também não subia no 0.3.7;
  - apareceu um achado novo, o B4: TLS desligado com endpoint fora de loopback derruba o agent;
  - o V7 fica com o dev.
- **2026-12-10, review adversarial, rodada 1** (detalhes em "Review adversarial"):
  - B-1 corrigido: a origem da identidade sai de dentro do `buffer` para `/var/lib/aegis-agent-identity`, com o SAC7;
  - a ressalva da versão do agent foi registrada, e o passo manual do Q2 saiu (desvio do Gate 2);
  - as suítes foram endurecidas: 27 testes, as 10 mutações do B e 20 de 21 do A mortas;
  - `.helmignore` ancorado, troubleshooting do arquivo vazio, comentários neutros, T1, T3 e T4 ajustados;
  - três itens fora do escopo ficaram só registrados.
- **2026-12-10, review adversarial, rodada 2** (detalhes em "Review adversarial"):
  - B-1 confirmado resolvido pelos dois revisores; só achados menores;
  - render guard com bindings, Role e namespaces de workflow;
  - caso com todos os values fora do padrão e SAC7 com origem canônica;
  - suíte do SAC4 renomeada;
  - documentação de versões, allowlist e arquivo vazio;
  - V2 e V4 repetidos no k3s com o caminho novo;
  - M-2 e `value-toggle` aceitos;
  - 35 testes.

---

## Perguntas para o Gate 2

**Gate 2 aprovado pelo dev em 2026-12-10, com as recomendações de Q1 a Q5** (detalhes no Story History).

- **Q1. O B1 (uid 65534 no modo não privilegiado) entra nesta HU?**
  - **Recomendação: card próprio, Security-Critical e com prioridade alta.**
  - A correção muda o uid de toda instalação padrão do `get.sh`, de 65534 para 0.
  - Exige tirar o `runAsNonRoot: true` do container, que vem do helper da library compartilhada.
  - Pede uma STRIDE própria: root sem capabilities ou um initContainer de `chown`.
  - Se o V6 confirmar, a instalação padrão hoje não sobe.
  - Esta HU entrega a identidade persistente no modo privilegiado e deixa o modo não privilegiado pronto para quando o uid for corrigido.
- **Q2. Mitigação do upgrade: (a) nada; (b) nota de upgrade com o passo manual opcional; (c) card no `dodo_agent` para ler o `certs/host-id` como legado?** (Na rodada 1 do review, o passo manual saiu: desvio registrado em "Review adversarial".)
  - **Recomendação: (b).** A nota vai no comentário do `identity` no `values.yaml` (aparece no `helm show values`) e na descrição do PR.
  - Sem vaga a mais (item 11), o custo é um enrollment e uma quebra de série por nó afetado, uma vez só.
  - A opção (c) é uma mudança Security-Critical no repo público por um evento único. Vale reavaliar se a HU284 mudar a contagem de vagas.
- **Q3. Criar um value para desligar o volume ou mudar o caminho?**
  - **Recomendação: não (D4).**
  - Se um cliente precisar de outro caminho (SELinux, nó imutável), resolver no card do B2, com a base inteira configurável e restrita a prefixos permitidos, não só a identidade.
- **Q4. Abrir card para o B2 e o B3?**
  - **Recomendação: sim, um card só**: "volumes de estado do chart do agent".
  - Usar ou remover o `buffer.hostPath`.
  - Fazer o chart recusar `buffer.type: pvc` (`fail`) até existir um desenho por nó. Uma PVC RWX compartilhada daria o mesmo `agent-id` e os mesmos certificados a todos os nós.
- **Q5. Antes do merge, basta o cluster descartável (V1 a V6), ou também o V7 no staging com uma org de teste?**
  - **Recomendação: V1 a V6 obrigatórios e V7 recomendado.** O V7 é o único que mede o enrollment e a vaga.
