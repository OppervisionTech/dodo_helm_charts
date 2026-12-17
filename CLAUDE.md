# dodo_helm_charts — Chart Helm do agent

> **Stack**: Helm 3
> **Fase**: MVP
> **Referência**: chart que o cliente instala para rodar o agent em Kubernetes

---

## Responsabilidade

O chart `aegis-agent`, que o cliente instala (`get.sh --mode k8s` do `dodo_agent`, ou `helm install` do registry OCI no GHCR), e a `_library` de que ele depende. Também guarda o RBAC de referência da remediação (`remediation/rbac-reference.yaml`), que o dashboard indica ao cliente (Integrações > Kubernetes).

**O deploy dos serviços da plataforma não é feito daqui.** Ele vive no `dodo_gitops` (manifestos aplicados pelo Flux, ADR-001 do `dodo_wiki`). Mudança de deploy de serviço vai só para lá. Os charts de serviço e de infraestrutura saíram na HU325 (ADR-005); a tag `service-charts-final` os guarda.

---

## Conteúdo

| Caminho | O que é |
|---------|---------|
| `charts/aegis-agent` | DaemonSet do agent, publicado em `oci://ghcr.io/oppervisiontech/charts/aegis-agent` pelo `helm-publish.yml` |
| `charts/_library` | Helpers compartilhados, empacotados dentro do `aegis-agent` |
| `remediation/rbac-reference.yaml` | RBAC que o cliente aplica no próprio cluster para a remediação; nada aqui o instala |
| `scripts/render-checks.sh` | Checagens de render que o helm-unittest não expressa |
| `tests/fixtures/library-probe` | Chart só de teste para os helpers da `_library`; nunca publicado |

---

## Convenções

- `helm lint`, `helm-unittest` e `scripts/render-checks.sh` em CI
- Values por ambiente no próprio chart (`values-staging.yaml`, `values-prod.yaml`)
- Sem secrets em plain text: o chart só referencia Secrets pelo nome
- Resource limits definidos para todo container
- Health checks (liveness + readiness)
- Network policies restritivas
- RBAC com ServiceAccounts de mínimo privilégio
- Mudança em `charts/aegis-agent` sobe o `version` do `Chart.yaml`: uma versão publicada não é sobrescrita


---

## Oppervision Flow

Este repo segue o **Oppervision Flow** (6 fases). Documentação completa na raiz do projeto:

- **Metodologia**: `docs/flow/overview.md`
- **Templates**: `docs/templates/` (story file, PR, threat model, review checklist)
- **Referência completa**: `CLAUDE.md` raiz — Seções 5 a 7

### Fases

```
0. REFINE → 1. SPEC → 2. THREAT → 3. IMPLEMENT → 4. REVIEW → 5. DELIVER
```

### Track padrão: Full

HUs deste repo seguem o track Full por padrão:

```
SPEC → THREAT (se aplicável) → IMPLEMENT → REVIEW → DELIVER
```

- Se a HU toca em auth, input do usuário, dados sensíveis ou APIs externas → escalar para **Security-Critical**
- Bug fixes isolados (< 3 arquivos) podem usar track **Quick**

### Regras inegociáveis

- **Toda feature começa com uma US no Trello** (board Dodo Monitoring, formato CQPD: Como/Quero/Para/Deve)
- **Story file obrigatório** antes de escrever código (`docs/templates/story.md`)
- **Threat assessment (STRIDE)** se a HU for Security-Critical
- **PR usa template padrão** (`docs/templates/pr-template.md`)
- **Review checklist** por stack (`docs/templates/review-checklist.md`)
- **Nada fica para "depois"** — cada HU é completa ou não entra no sprint

---

## Git Workflow

### Main-First Strategy

- `main` é **sempre production-ready**
- Features SEMPRE criam branch a partir de `main`
- PR direto para `main` (sem develop, staging, etc.)
- Squash merge para manter histórico limpo

### Branch Naming

```
feat/HU{N}-descricao-curta
fix/HU{N}-descricao-curta
refactor/HU{N}-descricao-curta
```

### Commits

```
tipo(escopo): descrição curta

Corpo opcional com contexto.

Refs: HU{N}
```

Tipos: `feat`, `fix`, `refactor`, `test`, `docs`, `ci`, `chore`

### Antes de abrir PR

1. `git fetch origin && git rebase origin/main`
2. CI passa (lint, test, build)
3. Story file atualizado com decisões técnicas
4. Self-review pelo dev
