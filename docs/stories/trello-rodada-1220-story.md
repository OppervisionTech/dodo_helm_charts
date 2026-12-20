# Rodada 2026-12-20: buffer, /var/log, submounts, namespaces do nó, SELinux e lint

Cards do board Dodo Monitoring: dWOqAaJK, OYJl7sUU, gng5n3mM, 6cQVpQWz, R1ZKgh81, zhoP6cXS.
Chart `aegis-agent` 0.9.0 → 0.10.0. Tudo medido ou testado localmente; o que
não foi, está marcado como hipótese.

## Decisões

| ID | Decisão | Motivo |
|----|---------|--------|
| D1 | **O buffer fica fixo em `/var/lib/aegis-agent`.** `buffer.type` diferente de `hostPath` e `buffer.hostPath` fora de `null`, `/var/lib/aegis-agent` e do padrão antigo `/var/lib/aegis-agent/buffer` são recusados no render. | O card pedia respeitar o valor. Preferi recusar: o caminho no nó é fixo por desenho (SAC3), todo release existente carrega o padrão antigo via `--reuse-values`, e um caminho livre num DaemonSet root reabre o risco de hostPath gravável (`/`, `/var`, `/etc`). Se um cliente precisar de outro caminho, vira card com lista de prefixos permitidos. |
| D2 | **`/var/log` do nó só é montado com `agent.collectors.logs.enabled`.** | Só o coletor de logs lê `/host/var/log`. O coletor de segurança está desligado e não lê. Antes o volume entrava sempre. |
| D3 | **`recursiveReadOnly: IfPossible` fixo no template**, sem value novo, em proc, sys, varlog, varlogpods e dockercontainers. | `readOnly` não é recursivo. Medido (K8s 1.33, containerd 2.3): com só `readOnly`, `/host/sys/fs/cgroup`, `kernel/tracing`, `kernel/debug`, `kernel/config` e `fs/fuse/connections` ficam `rw`; com o campo, todos `ro`. `IfPossible` não derruba o pod em runtime sem suporte. |
| D4 | **`agent.hostPID` e `agent.hostNetwork`, ambos `false` por padrão.** | Ver a medição. Ligar muda o que o agent enxerga e o que o protege; fica a cargo de quem instala. |
| D5 | **Com `hostNetwork`, o servidor de probe escuta em `127.0.0.1` e as probes têm `host: 127.0.0.1`.** `health.type` precisa ser `http` (ou as probes desligadas). | No namespace do nó, `0.0.0.0` abriria `/healthz` e as métricas a todas as interfaces. Probe `grpc` não aceita `host`. |
| D6 | **SELinux: relabel documentado, sem `spc_t` e sem `seLinuxOptions`.** | Um tipo próprio exigiria política instalada no nó. O `container_file_t` nos dois diretórios resolve com `semanage`/`restorecon`. **Hipótese, não validada**: não havia nó com SELinux enforcing. |
| D7 | **`helm lint` não basta:** `scripts/helm-lint.sh` trata o `[INFO] Fail:` como erro. | Reproduzido no Helm 3.17.0 (o do CI) e no 4.3.0: `fail` com os values padrão vira INFO e o lint sai 0, mesmo com `--strict`. |

## Medições (minikube, K8s 1.33.1, containerd 2.3.4, uid 61000, sem capabilities)

| | pod padrão | `hostPID` + `hostNetwork` |
|---|---|---|
| processos em `/proc` | 5 | 40 |
| interfaces | `eth0`, `lo` | `docker0`, `eth0`, `lo`, veths do nó |
| `/proc/1/cmdline`, `stat`, `status` | do próprio pod | do `systemd` do nó, legíveis |
| `/proc/1/environ`, `exe`, `fd`, `io` | do próprio pod | **Permission denied** |
| hostname | nome do pod | nome do nó |
| portas do nó | não vê | vê `10010`, `2379`, `2380`, ... |

Consequência: com `hostPID` o agent lê nome e linha de comando de todos os
processos do nó, mas **não** resolve o processo por trás de uma porta (precisa
de `/proc/<pid>/fd`, que exige root ou `SYS_PTRACE`). Isso é limite do modo não
privilegiado e continua como estava.

Instalação do chart com as duas chaves ligadas: o DaemonSet sobe, as probes vão
a `127.0.0.1`, e o pod só ficou `0/1` porque o enrollment contra o staging
devolveu 401 (chave de API de teste). Não é efeito do chart.

## STRIDE (6cQVpQWz)

| # | Ameaça | Cenário | Mitigação |
|---|--------|---------|-----------|
| T1 | Information disclosure | `hostPID` traz a linha de comando de todos os workloads do nó (senhas em argumentos) ao agent e à telemetria | Desligado por padrão; `redaction_patterns` do agent; documentado no values e no README |
| T2 | Elevation / bypass | `hostNetwork` tira o pod do alcance da NetworkPolicy, inclusive a do chart | Desligado por padrão; documentado; o egress do agent passa a depender do firewall do nó |
| T3 | Information disclosure | Probe server em `0.0.0.0` na rede do nó expõe `/healthz` e métricas | D5: escuta em `127.0.0.1` |
| T4 | Denial of service | Porta de probe ocupada no nó: o agent não sobe | `agent.port` configurável; a falha aparece no pod, sem afetar o nó |
| T5 | Tampering | Submounts graváveis de `/host/sys` | D3 |
| T6 | Spoofing | Pod que não usa o DNS do cluster na rede do nó | `dnsPolicy: ClusterFirstWithHostNet` |

## Verificação

- `helm unittest charts/aegis-agent`: 379 testes. `scripts/render-checks.sh` passa, com os 2 casos novos do lint.
- Mutação: tirar `recursiveReadOnly` do sys derruba os testes novos.
- minikube: instalação com `hostPID`, `hostNetwork` e coletor de logs: DaemonSet criado, probes em `127.0.0.1`; desinstalado ao fim.
- **Não validado:** SELinux enforcing (D6); `recursiveReadOnly` em runtime sem suporte; nó com kernel < 5.12.
