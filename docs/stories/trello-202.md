# Logs de pods no containerd — 15/12/2026

[Cartão 202](https://trello.com/c/DWBcZdQK) · Base main d7aaab0 · Chart 0.5.0

O kubelet verifica cada hostPath antes de iniciar o pod. No k3s descartável
v1.32.5+k3s1, a versão 0.4.0 com logs ligados produziu FailedMount para
dockercontainers. O nó não tinha /var/lib/docker/containers.

O DaemonSet mantém os caminhos de logs CRI. Para seguir links adicionais até
arquivos Docker, configure agent.collectors.logs.mountDockerContainers=true.
A opção continua subordinada a logs.enabled. O volume Docker permanece
Directory e somente leitura. Instruções de upgrade no README.

## Verificação

- Helm 3.18.6 e helm-unittest 0.6.2. Antes da alteração, dois dos quatro novos
  testes falharam. Depois, 98 testes passaram em cinco suítes, além de lint,
  scripts/render-checks.sh e empacotamento.
- Para reproduzir, use um k3s descartável sem o diretório Docker. Renderize com
  agent.collectors.logs.enabled=true, identity.mountHostMachineId=false e
  agent.disableHealthChecks=true. Aplique primeiro a versão anterior e observe
  os eventos do pod. Aplique a nova com agent.ingestorEndpoint=localhost:50051
  para isolar o problema de transporte do cartão 165. A imagem 0.3.4 iniciou
  com o coletor logs registrado e o diretório Docker permaneceu ausente.
- Em uma segunda rodada, uma sonda BusyBox com as montagens e o UID 61000
  do DaemonSet leu arquivos 0640 pelos links em /host/var/log/containers.
  O primeiro apontava para um arquivo em /var/log/pods. No modo Docker,
  o arquivo intermediário era outro link até /var/lib/docker/containers.
  O kubelet removeu a primeira fixture de pod fictício durante o rollout.
  O teste Docker passou com o link intermediário em um diretório de pod ativo.
- O teste usou containerd com links Docker simulados. Não houve envio ao
  ingestor, instalação em nó Docker real ou alteração de staging.
