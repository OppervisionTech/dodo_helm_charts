# HU325 — O dodo_helm_charts fica só com o chart do agent; os charts de serviço legados saem

## Contexto

| Campo | Valor |
|-------|-------|
| Card | Trello, board Dodo Monitoring (https://trello.com/c/qmIwqDPX) |
| Track | **Full Flow** (Gate 1 aprovado em 2026-12-17). Decisão com ADR, vários repos. O chart que o cliente instala e o pipeline que o publica não mudam (AC1, AC2); se isso mudar, a HU vira Security-Critical |
| Repo | `dodo_helm_charts` |
| Branch | `refactor/HU325-charts-de-servico-legados`, a partir de `main` (`acc2381`) |
| Outros repos | `dodo_wiki` (ADR-005), `dodo_dashboard` (link do RBAC), `dodo_gitops` (referências aos charts), `dodo_devops_templates` (workflows da DigitalOcean), `dodo_product` (mapa de repos), `dev-env-docker-compose` (modo minikube, conforme Q3) |
| Origem | Fechamento da HU324 (card UTRz0Szf, PR #85): o merge não chega ao staging, que roda com os manifestos do `dodo_gitops` |

---

## User Story

**Como** time de engenharia da Oppervision
**Quero** que o `dodo_helm_charts` tenha só o que alguém instala: o chart `aegis-agent`, a `_library` de que ele depende e o manifesto de RBAC de referência da remediação
**Para** parar de manter duas vezes cada mudança de deploy (chart e `dodo_gitops`) e deixar claro onde cada mudança precisa ser feita

### Deve
- Registrar a decisão no ADR-005 do `dodo_wiki` (D1).
- Criar a tag `service-charts-final` antes de remover os 24 charts de serviço e de infraestrutura (D2).
- Manter o render do `aegis-agent` idêntico e não publicar versão nova dele (AC1, AC2).
- Manter na CI a cobertura dos helpers da `_library` que o agent usa, com um chart de teste no lugar dos charts removidos (D4, AC3).
- Tirar do repo, da CI e dos docs tudo o que só servia aos charts removidos (D5, D6).
- Levar o RBAC de referência para um caminho próprio, com o mesmo conteúdo, e a tela de integração com Kubernetes do dashboard passar a mostrar um link para ele (D7).
- Remover as referências aos charts no `dodo_gitops` e os workflows da DigitalOcean no `dodo_devops_templates` (D8, D9).
- Atualizar o mapa de repos no `dodo_product` e no CLAUDE.md da raiz (D10).

### Não faz parte desta HU
- Apagar os `cd.yml.disabled` e `ci.yml.disabled` dos 13 repos de serviço (Q2): cada merge na `develop` é promovido para a `staging` e o `cd-local.yml` reconstrói e reimplanta o serviço. Eles chamam o `reusable-build-push-ghcr.yml`, que fica; nenhum chama os workflows da D9.
- Comentários desatualizados que citam os charts em outros repos de serviço (`dodo_query_api`: `deployments/schemas/postgresql.sql:710`, `internal/integrations/verifiers/kubernetes.go:26`; `dodo_ai_core`: `src/dodo_ai_core/config/settings.py:136-137`). Mudá-los dispara build e redeploy no staging; entram na próxima mudança desses arquivos.
- Os `values-prod.yaml` dos charts de serviço: parte deles não tem equivalente no `dodo_gitops` (por exemplo `DODO_EMBEDDING_STRICT_MODE: "true"` no ai-core). Ficam na tag (D2) como insumo das US de produção.
- Os campos de texto da `_library` escritos crus (card 9Ri0ohmy): segue no Backlog, agora só para os campos que o `aegis-agent` usa.
- Qualquer mudança no `dodo_gitops` que afete o que roda no staging.
- Instalação self-hosted da plataforma: se entrar no roadmap, parte da tag (D2) ou do `dodo_gitops`.

---

## Situação atual (medida em 2026-12-17)

- **Quem instala o quê:**
  - o staging não tem release Helm dos `aegis-*`. Roda com os manifestos do `dodo_gitops` (`clusters/staging/apps/<app>`), gerados uma vez por `scripts/migrate-from-helm.py`. O ADR-001 do `dodo_wiki` (2026-10-14) decidiu "serviços próprios sem Helm", e a proposta de produção (ADR-003/004, PR #1 do `dodo_wiki`) segue o mesmo layout;
  - o `aegis-agent` é publicado em `oci://ghcr.io/oppervisiontech/charts/aegis-agent` pelo `helm-publish.yml` (só em mudança de `charts/aegis-agent/**`). O `get.sh --mode k8s` do `dodo_agent` instala dele, e o `release.yml` do `dodo_agent` abre o PR de bump do chart;
  - o README do repo já diz que o único chart em uso é o `aegis-agent`.
- **O que sai:** 24 charts além do `aegis-agent` e da `_library`. São 17 de serviço (ai-core, alerts, cert-worker, cmdb-worker, dashboard, dashboard-bff, health-monitor, holmes, ingestor, log-worker, metric-worker, otel-worker, portal, portal-bff, query-api, security-orchestrator, synthetics-browser) e 7 de infraestrutura (clickhouse, falco, kafka, kong, postgresql, redis, timescaledb).
- **Manutenção dupla:** 42 commits na `main` desde 2026-10-14, 19 deles no `aegis-agent`. As HUs 313 a 324 endureceram charts que nenhum ambiente instala, e as mesmas mudanças de serviço foram feitas de novo no `dodo_gitops`.
- **Fora dos charts, sem uso:**
  - `values/values-{dev,qa,prod}.yaml`: chaves por chart (`aegis-agent:`, `aegis-ingestor:` …), que só um chart guarda-chuva leria. A CI passa esses arquivos para cada chart, que ignora as chaves;
  - `scripts/deploy.sh` e `docs/deploy-guide.md`: deploy no cluster da DigitalOcean, que não existe mais;
  - `scripts/seed-topology-infra.yaml`: Job de seed da topologia (2026-06) no namespace da DigitalOcean, que nada referencia;
  - `tests/staging-wiring.sh`: confere a fiação de 15 charts de serviço com `values-staging.yaml`;
  - `security/`: jobs de kube-bench e kube-hunter e um relatório de 2026-06-02, que nenhum repo instala;
  - `docs/superpowers/`: desenho e plano de 2026-05 dos ConfigMaps de staging nos charts.
- **`_library`:** o `aegis-agent` usa 20 dos 25 defines. Os 5 sem consumidor depois da remoção são `aegis.booleanGuardsV2`, `aegis.booleanAtV2` (HU324), `aegis.secretRef`, `aegis.serviceAccount` e `aegis.dbCredsEnv` (este só aparece num exemplo em comentário).
- **`scripts/render-checks.sh` (1868 linhas):**
  - usa charts de serviço em 86 linhas: o ingestor para os caminhos dos helpers que as guardas do agent barram antes (root, capabilities, nulos), e redis, query-api, kong, kafka, portal-bff, synthetics-browser e ai-core nas checagens das HUs 316, 318, 323 e 324;
  - o `aegis-ingestor:50051` que aparece nas checagens de TLS do agent é nome de endpoint, não o chart, e fica.
- **CI (`helm-ci.yml`):**
  - só roda se mudar `charts/**` ou `values/**`; um PR que muda só `scripts/render-checks.sh` não roda a CI;
  - o job `template` passa os `values/` globais;
  - o `lint` adiciona o repo do Falco.
- **Fora do repo** (branch padrão de todos os 49 repos da org, clonados ou lidos pela API):
  - `dodo_dashboard` (branches `develop` e `staging`): `app/integrations/kubernetes/page.tsx` mostra ao cliente o caminho `dodo_helm_charts/charts/aegis-ai-core/remediation-rbac-template.yaml` como texto, sem link, lido de `messages/{pt-BR,en-US}.json`. A `main` desatualizada do `dodo_portal` tem um cartão antigo com o mesmo caminho, que a release do ADR-004 substitui;
  - `dodo_gitops`: `README.md:47` (histórico da migração), `clusters/staging/apps/synthetics-browser/README.md` ("Generated from …") e `scripts/migrate-from-helm.py` (migração única, já feita);
  - `dodo_devops_templates`: `reusable-helm-deploy.yml`, `reusable-build-push.yml` e `reusable-build-push-deploy.yml`, do cluster e do registry da DigitalOcean. Nas branches `develop` e `staging` ninguém os chama. Só as `main` desatualizadas de 13 serviços, que a release do ADR-004 substitui pela `staging`. Os `cd.yml.disabled` das branches ativas chamam o `reusable-build-push-ghcr.yml`, que fica;
  - `dev-env-docker-compose` (privado): `setup-minikube.sh` instala os charts de serviço com `values/values-dev.yaml` num minikube local, e `k8s-local/test-all.sh:29` renderiza `charts/aegis-ingestor`. Na `main` o último commit é de 2026-09-02, mas a `develop` recebeu o PR #6 (`feat/local-minikube`) em 2026-12-05 a 07, que mexeu nos dois arquivos: o modo está em uso;
  - `dodo_product`: `CLAUDE.md:179,212` e `backlog/fase-09-deploy.md` descrevem os charts como o deploy;
  - `dodo_helm_charts_infra` (privado): Kong, KIC e cert-manager para o cluster da DigitalOcean. Último push em 2026-08-08.

---

## Decisões Técnicas

| # | Decisão | Justificativa | Referência |
|---|---------|---------------|------------|
| D1 | O `dodo_helm_charts` fica como o repo do chart do agent: `charts/aegis-agent`, `charts/_library`, o RBAC de referência, `docs/stories` e a CI. ADR-005 no `dodo_wiki` | O chart do agent é produto (o cliente instala); o deploy da plataforma é o `dodo_gitops` (ADR-001). Mover o agent para o `dodo_agent` mudaria o caminho de publicação de um artefato do cliente e o bump do `release.yml`, sem ganho que pague o risco | ADR-001, `helm-publish.yml`, `dodo_agent/get.sh:23` |
| D2 | Tag anotada `service-charts-final` no último commit da `main` com os 24 charts, criada e enviada antes do merge | Recupera os charts com `git checkout` para um self-hosted ou para consulta, sem manter código morto na `main` | — |
| D3 | Remover da `_library` os 5 defines sem consumidor e as checagens deles. Os 20 que o agent usa não mudam nem um byte | Código sem consumidor, empacotado no chart público do cliente, exigiria um chart de teste só para ele | `charts/_library/templates/_helpers.tpl` |
| D4 | As checagens dos helpers que o agent usa e que hoje rodam em charts de serviço passam a rodar em `tests/fixtures/library-probe/`, um chart mínimo fora de `charts/` que inclui esses helpers com defaults iguais aos do ingestor | Mantém a cobertura dos caminhos que as guardas do agent barram antes (root, capabilities, nulo em `runAsNonRoot`, chart pai com `_library` antiga). Fora de `charts/`, não é lintado, empacotado nem publicado como produto | `scripts/render-checks.sh:843-880,1338-1412` |
| D5 | Sai do repo: os 24 charts, `values/`, `scripts/deploy.sh`, `scripts/seed-topology-infra.yaml`, `tests/staging-wiring.sh`, `docs/deploy-guide.md`, `docs/superpowers/` e `security/`. As `docs/stories` ficam, porque os cards do Trello apontam para elas | Instruções que levariam alguém a fazer deploy pelo caminho morto. Tudo fica na tag (D2) | — |
| D6 | CI e Makefile só com o que fica: o filtro passa a incluir `scripts/**`, `tests/**` e `.github/**`; o `template` renderiza o agent com `values.yaml`, `values-staging.yaml` e `values-prod.yaml`; sai o repo do Falco | Hoje um PR que muda só o `render-checks.sh` passa sem CI | `.github/workflows/helm-ci.yml:24-31` |
| D7 | O RBAC de referência vai para `remediation/rbac-reference.yaml`, com os mesmos objetos. O cabeçalho deixa de falar "this chart". O dashboard mostra um link para o arquivo na `main` do GitHub, em vez do caminho em texto | Sem o chart do ai-core, o caminho antigo ficaria numa pasta de chart que não existe. O repo é público, então o link abre para o cliente | `charts/aegis-ai-core/remediation-rbac-template.yaml`, `dodo_dashboard/app/integrations/kubernetes/page.tsx:146` |
| D8 | `dodo_gitops`: sai `scripts/migrate-from-helm.py`; o `README.md` e o README do synthetics-browser apontam para a tag | A migração foi única e o script quebraria sem os charts. Nada muda no que o Flux aplica | `dodo_gitops/README.md:47` |
| D9 | `dodo_devops_templates`: saem `reusable-helm-deploy.yml`, `reusable-build-push.yml` e `reusable-build-push-deploy.yml` | Miram o cluster e o registry da DigitalOcean. Só as `main` desatualizadas de 13 serviços os chamam; os `cd.yml.disabled` das branches ativas usam o `reusable-build-push-ghcr.yml`. Sem eles, um push numa dessas `main` falha na hora em vez de tentar o deploy | Plano da migração |
| D10 | `dodo_product` (`CLAUDE.md`) e o CLAUDE.md da raiz descrevem o `dodo_helm_charts` como o repo do chart do agent e o `dodo_gitops` como o deploy. O `backlog/fase-09-deploy.md` é histórico e ganha só uma nota no topo | Agentes e devs leem esses mapas primeiro | `dodo_product/CLAUDE.md:179,212` |
| D11 | Arquivar o `dodo_helm_charts_infra` no GitHub, depois do ADR aprovado e com OK explícito na hora | Só tinha o deploy da DigitalOcean. Arquivado, continua legível | — |

### Riscos

| Risco | Mitigação |
|-------|-----------|
| A remoção muda o que o cliente instala | AC1 e AC2: render do agent idêntico nas combinações de values do repo e do `get.sh`, os 20 defines idênticos byte a byte, nenhum arquivo de `charts/aegis-agent/` alterado, então o `helm-publish.yml` não dispara |
| A CI perde cobertura dos helpers da `_library` | AC3: as mutações das HUs 316, 320 e 323 nos helpers que ficam continuam mortas pelo `render-checks.sh` novo |
| Alguém ainda usa um chart de serviço | Levantamento acima (49 repos, branches padrão, `develop` e `staging`). O modo minikube do `dev-env-docker-compose` usa os charts e teve commits em 2026-12; o merge do `dodo_helm_charts` espera Q3. A tag recupera qualquer chart |
| O dashboard mostra um caminho que não existe entre os dois merges | O PR do `dodo_helm_charts` entra antes do PR do dashboard. Só existe staging, e o intervalo é o da promoção |

---

## Acceptance Criteria

### AC1 — O render do aegis-agent não muda
- **DADO** a `main` antes (`acc2381`) e a branch da HU325
- **QUANDO** renderizo o `aegis-agent` com os defaults, com `values-staging.yaml`, com `values-prod.yaml` e com os `--set` que o `get.sh` passa (com e sem `tls.secretName`)
- **ENTÃO** a saída é idêntica byte a byte, o `helm-unittest` do agent passa e `git diff main -- charts/aegis-agent` é vazio

### AC2 — Os helpers que o agent usa não mudam
- **DADO** os defines que o agent inclui, direta ou indiretamente
- **QUANDO** comparo o corpo de cada um antes e depois
- **ENTÃO** os 20 são idênticos, e só os 5 da D3 saíram da `_library`

### AC3 — A CI continua cobrindo a _library
- **DADO** o `render-checks.sh` novo, com o chart `library-probe`
- **QUANDO** rodo as mutações das HUs 316, 320 e 323 que tocam os helpers que ficam
- **ENTÃO** todas morrem, o controle sem mutação passa, e cada checagem removida está listada na story como "removida com o chart" ou "movida para o probe" (render-checks ou helm-unittest)

### AC4 — A CI roda e passa com o que fica
- **DADO** um PR que muda só `scripts/render-checks.sh`
- **QUANDO** a CI roda
- **ENTÃO** os jobs `yaml-lint`, `lint`, `template`, `unittest` e `security-scan` rodam e passam, sem referência a `values/` nem ao repo do Falco

### AC5 — Nenhuma referência a chart removido fora das stories
- **DADO** a branch da HU325
- **QUANDO** procuro pelos nomes dos 24 charts em `README.md`, `CLAUDE.md`, `Makefile`, `.github/`, `scripts/` e `tests/`
- **ENTÃO** não acho nenhum, a não ser nomes de host nas checagens de TLS do agent

### AC6 — A tag recupera os charts
- **DADO** a tag `service-charts-final` no GitHub
- **QUANDO** faço checkout dela e rodo `helm template` em cada um dos 24 charts
- **ENTÃO** todos renderizam como na `main` de antes

### AC7 — O RBAC de referência
- **DADO** o arquivo antigo e `remediation/rbac-reference.yaml`
- **QUANDO** comparo os objetos com `yq`
- **ENTÃO** são iguais, e o dashboard no staging mostra um link que abre o arquivo (HTTP 200)

### AC8 — O staging não muda
- **DADO** o PR do `dodo_gitops`
- **QUANDO** comparo `kustomize build` de cada app em `clusters/staging` antes e depois
- **ENTÃO** a saída é idêntica e o Flux continua `Ready` depois do merge

### AC9 — Nenhum workflow ativo chama o deploy antigo
- **DADO** os três workflows removidos do `dodo_devops_templates`
- **QUANDO** procuro chamadas a eles nas branches `develop` e `staging` dos 49 repos da org
- **ENTÃO** não acho nenhuma

---

## Tasks

1. ADR-005 no `dodo_wiki` (rascunho no Gate 2, merge depois da aprovação) — D1
2. RED: script de comparação do render do agent e dos defines (AC1, AC2), rodando contra a `main` — AC1, AC2
3. Chart `tests/fixtures/library-probe` e as checagens do ingestor movidas para ele; mutações das HUs 316/320/323 — D4, AC3
4. Tag `service-charts-final` — D2, AC6
5. Remover os 24 charts e os arquivos da D5; remover os 5 defines e as checagens deles — D3, D5, AC1, AC2, AC5
6. CI, Makefile, `.pre-commit-config.yaml`, README e CLAUDE.md do repo — D6, AC4, AC5
7. RBAC para `remediation/` — D7, AC7
8. PRs nos outros repos: `dodo_dashboard`, `dodo_gitops`, `dodo_devops_templates`, `dodo_product` e, conforme Q3, `dev-env-docker-compose` — D7 a D10, AC7 a AC9
9. Review adversarial (2 revisores), Gate 3, PRs
10. Depois do merge: arquivar o `dodo_helm_charts_infra` com OK; card huczInhb fechado como "não se aplica"; card 5T8iso60 recebe a nota de que os `values-prod.yaml` da tag são insumo das US de produção (não fecha só porque o staging não usa os charts); card 9Ri0ohmy restrito ao agent — D11

---

## Arquivos Envolvidos

**dodo_helm_charts**
- `charts/aegis-*/` exceto `aegis-agent`: removidos (24)
- `charts/_library/templates/_helpers.tpl`: sem os 5 defines da D3
- `remediation/rbac-reference.yaml`: novo, vindo de `charts/aegis-ai-core/remediation-rbac-template.yaml`
- `tests/fixtures/library-probe/`: novo, com a suíte `tests/library_test.yaml`
- `scripts/render-checks.sh`: checagens movidas para o probe ou removidas
- `.github/workflows/helm-ci.yml`, `.github/workflows/helm-publish.yml` (só o comentário), `Makefile`, `.pre-commit-config.yaml`, `.gitignore`, `.helmignore`, `README.md`, `CLAUDE.md`
- `values/`, `scripts/deploy.sh`, `scripts/seed-topology-infra.yaml`, `tests/staging-wiring.sh`, `docs/deploy-guide.md`, `docs/superpowers/`, `security/`: removidos
- `docs/stories/HU325-story.md`

**Outros repos**
- `dodo_wiki`: `adr/ADR-005-dodo-helm-charts-so-chart-do-agent.md`, `README.md` (índice)
- `dodo_dashboard`: `app/integrations/kubernetes/page.tsx`, `page.test.tsx`, `messages/pt-BR.json`, `messages/en-US.json`
- `dodo_gitops`: `README.md`, `clusters/staging/apps/synthetics-browser/README.md`, `scripts/migrate-from-helm.py` (removido)
- `dodo_devops_templates`: os três workflows da D9 (removidos)
- `dodo_product`: `CLAUDE.md`, `backlog/fase-09-deploy.md` (nota no topo)
- `dev-env-docker-compose`: `setup-minikube.sh`, conforme Q3
- CLAUDE.md da raiz do workspace (fora do git)

---

## Dev Notes

- O `render()` do `render-checks.sh` recebe o nome do chart e monta `charts/<nome>`; o probe precisa de um caminho fora de `charts/`.
- O `helm-publish.yml` só dispara em `charts/aegis-agent/**`. A HU não toca nesse diretório; a próxima versão do agent leva a `_library` sem os 5 defines, com o mesmo render (AC2). Nesse bump, a `_library` vai para 0.2.0, com nota de upgrade: quem embrulha o agent num chart pai e chamava um dos 5 defines passa a ter erro de template.
- O `dodo_dashboard` segue o gitflow do ADR-004: branch da `develop`, PR na `develop`.
- O `dodo_gitops` é trunk-based: o merge na `main` é aplicado pelo Flux. O PR só mexe em README e em script, fora dos `kustomization.yaml` (AC8).
- O repo é público: sem host, IP ou nome de cliente nos arquivos novos.

---

## Resultados (2026-12-17)

- **RED** (`3780139`): as checagens da `_library` apontadas para o probe, que ainda não existia: 37 falhas, nenhuma fora do probe.
- **GREEN** (`5733443`): `render-checks.sh` com rc 0.
- **Depois da remoção:**
  - `render-checks.sh` com rc 0 e 537 checagens ok (antes 985: o laço da HU323 rodava em cerca de 22 charts e agora roda no probe), 48 delas no probe; 1336 linhas, antes 1868;
  - helm-unittest do agent: 342 de 342; do probe: 21 de 21;
  - `make test`, `make lint-all`, `make template-all`, `make yamllint`, shellcheck e actionlint limpos;
  - o job `template` da CI, simulado localmente nas três entradas da matriz, renderiza.
- **AC1:** 8 combinações iguais, 0 diferentes, todas com rc 0. São defaults, `values-staging`, `values-prod`, os `--set` do `get.sh` com e sem `tls.secretName`, privileged, NetworkPolicy desligada e métricas desligadas. Só a anotação `deploy-timestamp` do `values-prod` (hora do render) é normalizada. `git diff acc2381 -- charts/aegis-agent` é vazio.
- **AC2:** 20 defines usados pelo agent, todos iguais. Saíram só os 5 da D3.
- **AC3:**
  - 18 mutações nos helpers que ficam, mais o controle: 18 mortas, controle vivo.
  - Dez delas só morrem pelo probe: oito pelo `render-checks.sh` (root sem `runAsNonRoot: false`, capacidade em root, `runAsNonRoot` em texto, as duas mensagens que mostrariam o valor, nulo aceito, pai que não é mapa e mensagem do `booleanV1` com o valor) e duas só pela suíte helm-unittest do probe (`serviceAccountName` sem o default `default`, anotação de scrape sem olhar `metrics.enabled`). O helm-unittest do agent não pega nenhuma delas.
  - Para onde foram as checagens: as do `render-checks.sh` que usavam o ingestor foram para o probe; os casos de library da suíte helm-unittest do ingestor (HUs 323 e 324: guardas de booleano, ServiceAccount com `create: false`, scrape com `metrics.enabled: false`, `runAsNonRoot` em texto) foram para `tests/fixtures/library-probe/tests/library_test.yaml`; os casos só do ingestor (HPA, PDB, enrollment, RUM) e as checagens de synthetics (HU318) e da V2 (HU324) saíram com os charts.
  - Na primeira rodada, a mutação que tira a chamada do `booleanV1` em `aegis.containerSecurityContext` sobreviveu: ver Story History.
- **AC5:** nenhum dos 24 nomes nos arquivos que ficam, fora os nomes de host nas checagens de TLS do agent e um comentário no fixture `charts/aegis-agent/tests/values/chart-0.5.0-values-staging.yaml`. Mexer nele mudaria `charts/aegis-agent/` e publicaria uma versão do chart.
- **AC6:** a tag `service-charts-final` aponta para `acc2381`. Os 23 charts com dependência só local renderizam a partir dela. O `aegis-falco` depende do chart oficial do Falco, que exigiria download; não foi renderizado.
- **AC7:**
  - Os objetos do RBAC são iguais pelo `yq` (Namespace, ServiceAccount, ClusterRole, ClusterRoleBinding).
  - O teste do link no dashboard (`ac73b53`) e a mudança (`c6228ff`) ainda não rodaram: falta `node_modules` da `develop` (ver Q5).
  - O HTTP 200 do link só pode ser conferido depois do merge.
- **AC8:** `kustomize build` idêntico nos 20 apps de `clusters/staging/apps`; `make validate` do `dodo_gitops` ok. Depois do merge do `dodo_gitops` #98 (2026-12-18, `7dc11fb`), todas as Kustomizations do Flux aplicaram a revisão e estão `Ready` (a `arc-runners` já estava suspensa).
- **AC4:** o `security-scan` deixou de engolir erro de render (`|| true`): um chart que não renderiza falha o job. Os achados do kubesec continuam só como aviso, como antes.
- **AC9:** repetida em 2026-12-18, antes do merge do `dodo_devops_templates` #8: nos 49 repos não arquivados, branches `develop` e `staging`, nenhum arquivo de `.github/workflows/` (inclusive os `.disabled`) cita os três workflows removidos. #8 mergeado (`023514e`).
- **PRs** (Gate 3 aprovado em 2026-12-17; tag `service-charts-final` no GitHub):
  - `dodo_helm_charts` #86 (este repo);
  - `dodo_dashboard` #183 (`ac73b53`, `c6228ff`), depois do #86;
  - `dodo_gitops` #98 (`af8882a`), mergeado em 2026-12-18;
  - `dodo_devops_templates` #8 (`bd744d5`, `ff4c701`), mergeado em 2026-12-18;
  - `dodo_product` #2 (`6b4eafb`), mergeado na `develop` em 2026-12-18;
  - `dodo_wiki` #2 (`eec182d`, `3bda471`, `dce4601`), mergeado em 2026-12-18 com o ADR-005 como "proposto".

## Perguntas para o Gate 2

- **Q1:** Concorda em remover os 5 defines sem consumidor da `_library` (D3), inclusive o `booleanGuardsV2` da HU324? A alternativa é mantê-los com o probe cobrindo, o que mantém ~450 linhas de checagem para código sem uso.
- **Q2:** Concorda em deixar os `cd.yml.disabled`/`ci.yml.disabled` dos 13 serviços fora desta HU? Apagá-los custaria 13 builds e redeploys no staging.
- **Q3:** O modo minikube do `dev-env-docker-compose` está em uso (commits de 2026-12-05 a 07 na `develop`). Opções: (b, recomendada) os charts de serviço vão para o `dev-env-docker-compose` como charts só de ambiente local; (a) o `setup-minikube.sh` e o `test-all.sh` leem os charts da tag; (c) um overlay local do `dodo_gitops` substitui os charts, numa US própria. O merge do `dodo_helm_charts` espera essa resposta.
- **Q4:** O dev responsável pelos charts de serviço concorda com o ADR-005?
- **Q5 (Gate 3):** rodar `npm ci` na worktree do `dodo_dashboard` para executar o teste do link, ou deixar a CI do PR validar.

---

## Story History

- **2026-12-17:** Gate 1 aprovado como Full Flow, com a direção de manter só o chart do agent, a `_library` e o RBAC de referência, e alinhar com o time antes do Gate 2.
- **2026-12-17 (implementação):** o link do RBAC muda no `dodo_dashboard`, não no `dodo_portal`. O levantamento leu só a branch padrão de cada repo. No portal, o cartão existe só na `main` desatualizada; na `develop` e na `staging`, a tela fica no dashboard.
- **2026-12-17 (implementação):** o chart pai com `aegis.labels` antigo passou a embrulhar o `aegis-agent`, que é o que um cliente embrulharia. Com isso, a guarda própria do agent escondeu a chamada do `booleanV1` em `aegis.containerSecurityContext`, e a mutação que a tira sobreviveu. O mesmo chart pai passou a rodar também com o probe (`readOnlyRootFilesystem` e `allowDNS` em texto); a mutação morreu.
- **2026-12-17 (implementação):** `serviceAccount.annotations` saiu da lista `LIB_NON_BOOLEANS` (só o `aegis.serviceAccount` removido o lia) e fica na `NON_BOOLEANS` do agent, cujo template o lê.
- **2026-12-17:** Gate 2 aprovado com Q1 (remover os 5 defines) e Q2 (os `.disabled` ficam fora). Q3 e Q4 aguardam o dev responsável pelos charts de serviço.
- **2026-12-17:** levantamento corrigiu dois números do card: são 24 charts além do agent (não 23), e nenhum workflow que roda chama o deploy da DigitalOcean (a primeira versão do card dizia 10 repos).
- **2026-12-17 (review adversarial):** dois revisores. Achados aplicados: suíte helm-unittest no probe (as mutações de `serviceAccountName` e da anotação de scrape sobreviviam), `security-scan` sem `|| true` no render, `make deps` como pré-requisito, "portal" trocado por "dashboard" e sem referências internas no RBAC público, comentário do `helm-publish.yml`, e correções do levantamento: o modo minikube está em uso na `develop`, os `.disabled` chamam o workflow do GHCR, são 13 `main` desatualizadas, e os `values-prod` dos serviços ficam na tag como insumo da produção.
- **Antes:** HUs 290 a 324 endureceram os charts; as mudanças dos 24 charts ficam na tag `service-charts-final`.
