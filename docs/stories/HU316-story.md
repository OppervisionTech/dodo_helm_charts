# HU316 — NetworkPolicy dos charts: recusar regra vazia, nula ou com chave errada

## Contexto

| Campo | Valor |
|-------|-------|
| Card | Trello, board Dodo Monitoring: "NetworkPolicy do chart aegis-agent: entrada nula no egress pode liberar toda a saída" (https://trello.com/c/HHakyezG) |
| Track | **Security-Critical** (Gate 1 aprovado em 2026-12-16). É o controle de rede de um agent que roda em todos os nós do cliente |
| Repo | `dodo_helm_charts`: helper `aegis.networkPolicy` em `charts/_library` e chart `charts/aegis-agent` |
| Branch | `fix/HU316-networkpolicy-regra-vazia`, a partir de `main` (`751a899`, chart 0.7.0). O repo não tem `develop` |
| Outros repos | Nenhuma mudança |
| Origem | Review adversarial da HU314, em 2026-12-15 |

---

## User Story

**Como** time de engenharia da Oppervision, que distribui o agent por um chart público
**Quero** que o chart recuse regra nula, vazia ou com chave desconhecida em `networkPolicy.egress` e `networkPolicy.ingress`
**Para** que um ajuste de values nunca transforme a NetworkPolicy em "libera tudo" sem ninguém perceber

### Deve
- Falhar no render, com a posição da regra e o que fazer, quando uma regra não restringe nada (D1, D2).
- Recusar chave desconhecida ou escrita sem valor dentro da regra, porque o Kubernetes a descarta e a regra fica mais larga do que o autor escreveu (D3).
- Continuar aceitando as formas usuais de regra válida, inclusive a que libera tudo de forma explícita (D4). Algumas formas que a API aceita são recusadas de propósito (D3).
- Valer para todos os charts que usam o helper, sem mudar o render atual de nenhum (D1, AC1).

### Não faz parte desta HU
- **`aegis-synthetics-browser`**: tem template próprio e values próprios. Fica em card separado (Q4).
- **Booleanos em texto nos outros charts** (`networkPolicy.enabled`, `allowDNS`): card YGXRnxVS.
- **Regra de DNS do helper**, que libera a porta 53 para qualquer destino. É o comportamento atual e documentado.
- **Julgar se uma regra válida é larga demais.** `cidr: 0.0.0.0/0` é escolha explícita do operador.
- `aegis-kong` e `aegis-falco`: não geram NetworkPolicy pelo helper.

---

## Situação atual (medida em 2026-12-16, `751a899`, Helm 3.19.0, k3s v1.37.3 local)

1. O helper faz `toYaml` das listas sem validar (`charts/_library/templates/_helpers.tpl:368-384`). 22 charts o usam.
2. O Kubernetes grava regra nula como `{}`, e regra `{}` libera qualquer destino e porta.
3. **O Helm aceita.** `helm install` termina com sucesso. Com chave desconhecida, mostra só um aviso ("unknown field").
4. O `values.yaml` já não ensina `--set networkPolicy.egress[1]=null` (corrigido na HU314), mas o `--set` continua possível.

### O que cada forma vira

"Tráfego" é um pod com os labels do agent tentando uma porta que o padrão bloqueia (3 tentativas, com controle sem política antes de cada caso). "API" é o que o servidor guardaria, por dry-run no servidor.

| # | Values | Resultado | Prova |
|---|--------|-----------|-------|
| M1 | Padrão do chart | Saída e entrada bloqueadas | Tráfego 0/3 e 0/3 |
| M2 | `--set networkPolicy.egress[1]=null` | Duas regras `{}`: **toda a saída liberada**, e a regra do gRPC some | Tráfego 3/3 |
| M3 | `--set networkPolicy.egress[2].ports[0].port=8443` (tentativa de acrescentar uma regra) | As regras 0 e 1 viram `{}`: **toda a saída liberada** | API |
| M4 | `egress: [{}]`, `[{ports: []}]`, `[{to: []}]` | **Toda a saída liberada** | Tráfego 3/3 |
| M5 | `egress: [{port: 443}]` (faltou `ports`) | Chave descartada, regra `{}`: **toda a saída liberada** | Tráfego 3/3 |
| M6 | `ports: [null]`, `[{protocol: TCP}]` ou `[{prot: 443}]` | **Todo o TCP de saída liberado** | Tráfego 3/3 nas duas primeiras; API na terceira |
| M7 | `ingress: [null]`, `[{}]` ou `--set networkPolicy.ingress[0]=null` | **Toda a entrada liberada** | Tráfego 3/3 |
| M8 | `to: [...]` com `ports: []` | Todas as portas daquele destino | API |
| M9 | `ports: [443]` com `to: []`, com `too:` ou com `from:` no egress | Porta 443 para **qualquer destino** | API |
| M10 | `ipBlock` com `expect:` (no lugar de `except`) ou `except: null` | A exceção some: `0.0.0.0/0` **inclui as redes internas** | API |
| M11 | `podSelector: {matchLabel: ...}` ou `{matchLabels: null}` | `podSelector: {}`: **todos os pods** do namespace | API |
| M12 | Destino com `podSelecter:` e `namespaceSelector` | Todos os pods do namespace escolhido | API |
| M13 | `endport` no lugar de `endPort` | Só a primeira porta da faixa (mais restrito) | API |
| M14 | `to: [null]` ou `[{}]`; porta em texto numérico ou vazia; `except[0]` nulo | A API recusa | API |
| M15 | Lista que é texto ou mapa | Falha no YAML ou na API | Helm e API |
| M16 | `egress: []` ou `null` | Só o DNS; com `allowDNS: false`, nada | API |

5. **Valores de hoje:** 127 regras nos `values*.yaml` do repo. Todas têm `ports` com `port` inteiro e `protocol`; uma tem também `to` com `podSelector`. Nenhuma está vazia ou tem chave fora do padrão.
6. **Testes:** só o `aegis-agent` tem helm-unittest. O `scripts/render-checks.sh` roda na CI com o Helm real e já testa outros charts. O helm-unittest descarta chaves nulas, então os casos com `null` precisam do `render-checks.sh`.
7. **Staging:** não instala o agent por este chart. A validação é no k3s local.

---

## Decisões Técnicas

| # | Decisão | Justificativa |
|---|---------|---------------|
| D1 | **Guarda na `_library`:** helper `aegis.networkPolicyGuards`, chamado no início do `aegis.networkPolicy` | Um ponto só protege os 22 charts. O `networkpolicy.yaml` do `aegis-agent` chama a guarda também por conta própria (achado A1 do review). Rejeitado: guarda só no agent, que deixa a mesma falha em 21 charts (Q3) |
| D2 | **Regra que não restringe nada é recusada:** item nulo, `{}`, que não é mapa, ou sem `ports` e sem `to`/`from` | São as formas M2 a M5 e M7. Todas saem de engano, e o efeito é o oposto do que uma NetworkPolicy promete |
| D3 | **Toda chave escrita precisa ser conhecida e ter valor.** Listas fechadas:<br>- regra de egress: `to`, `ports`; de ingress: `from`, `ports`;<br>- porta: `port` (obrigatória), `protocol`, `endPort`;<br>- destino ou origem: `ipBlock`, `podSelector`, `namespaceSelector`;<br>- `ipBlock`: `cidr` (obrigatória), `except`;<br>- seletor: `matchLabels`, `matchExpressions`;<br>- expressão: `key` e `operator` (obrigatórias), `values`, sem item nulo (achado A2).<br>Única exceção ao "ter valor": `podSelector: {}` e `namespaceSelector: {}`, que no Kubernetes significam "todos" de propósito | Cobre M6 e M8 a M13 com uma regra fácil de explicar. Chave desconhecida é descartada pela API, e a regra fica mais larga sem erro. Custo: um campo novo do Kubernetes exige uma linha na lista. Esses campos são estáveis no `networking.k8s.io/v1` (Q1) |
| D4 | **Liberar tudo continua possível, de forma explícita:** `to: [{ipBlock: {cidr: 0.0.0.0/0}}]` (e `::/0` em IPv6), sem `ports`, ou `networkPolicy.enabled: false` | Quem quer abrir escreve isso, e a intenção fica visível na revisão (Q2) |
| D5 | **`egress` e `ingress` só podem ser lista, nulo ou ausente.** Nulo, ausente e `[]` continuam iguais a hoje: nenhuma regra, tudo fechado | M16 já falha para o lado seguro. Texto e mapa (M15) passam a ter mensagem do chart no lugar de erro de YAML |
| D6 | **O conteúdo dos valores fica com a API:** formato de CIDR, número de porta, labels e operadores | A API já recusa o que é inválido (M14). Repetir isso no chart cria duas fontes da verdade |
| D7 | **Mensagem em inglês (chart público), com o caminho e a posição,** por exemplo `networkPolicy.egress[1]`, o motivo e a correção: repetir a lista inteira num arquivo de values, porque `--set` num item troca a lista padrão do chart. A forma de liberar tudo só aparece quando algo é nulo ou vazio. Mostra o nome da chave só quando são letras (até 32), nunca valores: sem o espaço, `cidr:10.0.0.0/8` vira uma chave (achado A4) | O caso M3 só se entende sabendo que o `--set` troca a lista. Valores podem trazer faixas de rede do cliente |
| D8 | **`aegis-agent` de 0.7.0 para 0.8.0, `appVersion` igual.** A `_library` fica em 0.1.0, como nas HUs anteriores | Um upgrade que passava pode falhar e exigir ação: sobe o minor, como nas HU293, HU313 e HU314. A dependência é `file://`; mudar a versão da `_library` mexeria em todos os `Chart.lock` sem efeito (Q5) |
| D9 | **README e `values.yaml`:** nota de upgrade para 0.8.0, o jeito certo de mudar regras e o exemplo do D4 | O upgrade com regra vazia passa a falhar |

---

## Threat Assessment (STRIDE)

| # | Ameaça | Cenário | Risco | Mitigação |
|---|--------|---------|-------|-----------|
| T1 | Information Disclosure (saída) | Uma regra vazia libera toda a saída do agent, que lê processos, métricas e, com o coletor ligado, logs do nó. Um agent comprometido manda isso para qualquer destino (M2 a M5) | **Alto** | D2, SAC1 |
| T2 | Elevation of Privilege (movimento lateral) | Com a saída aberta, um agent comprometido alcança a rede interna do cluster e o endpoint de metadados da nuvem (M2, M10) | **Alto** | D2, D3, SAC1, SAC2 |
| T3 | Information Disclosure e DoS (entrada) | Ingress vazio expõe as portas do pod do agent, inclusive health e métricas, a qualquer origem com rota até ele (M7) | Médio | D2, SAC1 |
| T4 | Tampering (política enfraquecida) | Um erro de digitação tira a restrição, e a revisão não percebe porque o YAML parece certo (M8 a M12) | Médio | D3, SAC2 |
| T5 | Repudiation | O Helm termina com sucesso, e não fica registro de que a política abriu | Médio | O render falha com o caminho da regra (D7, SAC4) |
| T6 | Denial of Service (upgrade) | Release com regra vazia passa a falhar no `helm upgrade` | Médio, só no primeiro upgrade | A falha vem no render, antes de aplicar, e os pods continuam. Mensagem (D7) e README (D9). SAC5 |
| T7 | Information Disclosure (mensagem) | O erro do render mostra faixas de rede ou labels do cliente em log de CI | Baixo | D7, SAC4 |
| T8 | Elevation of Privilege (contorno) | Post-renderer, patch do Kustomize ou edição direta no cluster | Baixo | Fora do alcance do chart. Resíduo do operador |
| T9 | Spoofing | Não se aplica: nada muda em identidade ou autenticação | — | — |

**Riscos residuais:**
- A NetworkPolicy só vale com um CNI que a aplique. O chart não tem como conferir isso.
- Nomes de template são globais no Helm. Num chart pai com uma `_library` antiga, os charts internos podem perder a guarda. O `aegis-agent`, que é o chart público, se protege (achado A1).
- Chave repetida no mesmo mapa do YAML: vale a última, e o chart não vê a outra. O README sugere o `yamllint`.
- O `helm-ci.yml` só roda quando `charts/` ou `values/` mudam: um PR que mexa só em `scripts/` não roda o `render-checks.sh`. Já era assim antes desta HU.
- Erro no nome da própria lista (`networkPolicy.egres`): o chart mantém as regras padrão.

---

## Acceptance Criteria

### AC1 — O render válido não muda
- **DADO** os 22 charts que usam o helper, com os values padrão e com cada `values-*.yaml` do repo
- **QUANDO** comparo o render do `main` (`751a899`) com o da branch
- **ENTÃO** só mudam a versão do `aegis-agent` (label `helm.sh/chart`, e por causa dele o `checksum/config`) e o horário da anotação `deploy-timestamp`.

### AC2 — Regra que não restringe nada é recusada
- **DADO** `egress` ou `ingress` com um item nulo, `{}`, texto, `{ports: []}`, `{to: []}` ou `{from: []}`
- **QUANDO** renderizo
- **ENTÃO** falha, citando a lista e a posição do item;
- **E** falha também com `--set networkPolicy.egress[1]=null` (M2) e `--set networkPolicy.egress[2].ports[0].port=8443` (M3).

### AC3 — Chave desconhecida ou sem valor é recusada
- **DADO** cada caso de M5, M6 e M8 a M13, no egress e, quando existir, no ingress
- **QUANDO** renderizo
- **ENTÃO** falha, citando o caminho até a chave e as chaves aceitas naquele nível.

### AC4 — Tipo da lista
- **DADO** `egress` ou `ingress` como texto, número, booleano ou mapa
- **ENTÃO** o render falha, dizendo que precisa ser uma lista;
- **E** nulo, ausente e `[]` renderizam como hoje.

### AC5 — Regras válidas continuam aceitas
- **DADO** regras com: só `ports`; só `to` ou `from`; os dois; porta com nome; `endPort`; `ipBlock` com e sem `except`; `podSelector: {}`; `namespaceSelector: {}`; `matchExpressions`; `cidr: 0.0.0.0/0` sem `ports`
- **ENTÃO** o render passa, e a regra sai igual à que foi escrita.

### AC6 — Todos os charts do helper
- **QUANDO** rodo o `render-checks.sh`
- **ENTÃO** cada chart que chama `aegis.networkPolicy` recusa uma regra nula no egress e uma no ingress. A lista de charts sai dos próprios templates, para um chart novo entrar sozinho.

### AC7 — NetworkPolicy desligada
- **DADO** `networkPolicy.enabled: false` e uma regra nula
- **ENTÃO** o render passa, sem NetworkPolicy, como hoje.

### AC8 — Documentação e versão
- **ENTÃO** o README tem a nota de upgrade para 0.8.0, e o `values.yaml` explica que `--set` num item tira as regras padrão, com o exemplo explícito do D4;
- **E** só o `aegis-agent` muda de versão.

### AC9 — k3s local
- **DADO** um k3s descartável, com kubeconfig próprio
- **QUANDO** instalo o chart padrão e depois faço `helm upgrade` com `--set networkPolicy.egress[1]=null`
- **ENTÃO** o Helm falha, a revisão e a NetworkPolicy não mudam, e o tráfego bloqueado continua bloqueado;
- **E** uma regra válida para a porta de teste libera só essa porta.

---

## Security Acceptance Criteria

- **SAC1 — Nunca aberto em silêncio.** Para toda forma de M2 a M7, no egress e no ingress, nenhum manifesto é gerado.
- **SAC2 — Restrição escrita não some.** Para todo caso de M8 a M12, nenhum manifesto é gerado.
- **SAC3 — Abertura nunca vem de regra nula, vazia ou com chave descartada.** Uma política larga só sai de um valor escrito pelo operador, como um CIDR amplo, ou de `networkPolicy.enabled` desligado. Nos outros charts, `enabled` nulo ou em texto vazio também desliga a política: é o card YGXRnxVS.
- **SAC4 — Mensagem sem valores.** O erro traz caminho, posição e o nome da chave, se for só letras (até 32). Um CIDR e um label marcadores não aparecem na saída.
- **SAC5 — Falha fechada no upgrade.** Provado no AC9: revisão, `resourceVersion` da NetworkPolicy e tráfego iguais aos de antes.

---

## Tasks

1. **RED:** `charts/aegis-agent/tests/network_policy_test.yaml` e casos no `scripts/render-checks.sh` (nulos, `--set` por posição, laço dos 22 charts). Conferir que falham porque o render passa. Commit `test(HU316)`. → AC2 a AC7, SAC1 a SAC4
2. **GREEN:** `aegis.networkPolicyGuards` na `_library`, chamado pelo `aegis.networkPolicy`. Commit `fix(HU316)`. → AC2 a AC7
3. **Render sem mudança:** comparar `main` e branch nos 22 charts. → AC1
4. **Docs e versão:** `values.yaml`, README e `Chart.yaml`. → AC8
5. **Local:** `helm lint`, `yamllint`, `shellcheck`, helm-unittest, `render-checks.sh` e mutações de controle (tirar cada checagem e ver um teste falhar).
6. **Review adversarial** (2 revisores) e Gate 3.
7. **k3s local.** → AC9, SAC5
8. PR, CI e merge na `main`, que publica o chart 0.8.0.

## Arquivos Envolvidos

| Arquivo | Mudança |
|---------|---------|
| `charts/_library/templates/_helpers.tpl` | helper novo e a chamada no `aegis.networkPolicy` |
| `charts/aegis-agent/templates/networkpolicy.yaml` | chama a guarda também no chart (achado A1, fora da lista aprovada no Gate 2) |
| `charts/aegis-agent/tests/network_policy_test.yaml` | novo |
| `scripts/render-checks.sh` | casos com nulo e laço dos charts |
| `charts/aegis-agent/values.yaml` | comentário do `networkPolicy` |
| `charts/aegis-agent/Chart.yaml` | 0.8.0 |
| `README.md` | nota de upgrade |
| `docs/stories/HU316-story.md` | esta story |

Nenhum outro arquivo muda.

---

## Dev Notes

### Padrões a seguir
- `kindIs` antes de ler qualquer campo, como em `aegis.securityId` e `aegis-agent.booleanGuards`. Nunca `default`, que esconde nulo e vazio.
- Comentários do helper e mensagens em inglês, no estilo do `_helpers.tpl`.
- Caso com nulo vai no `render-checks.sh`, com o Helm real.
- No teste de tráfego, aplicar só a NetworkPolicy. Um pod com os labels do agent no mesmo namespace do DaemonSet é adotado e apagado por ele, e todo teste passa a dar "bloqueado".
- Todo caso de tráfego precisa de controle: sem política passa, com o padrão bloqueia.

### NÃO fazer
- Descartar a regra vazia e seguir. O operador continuaria sem saber que a regra dele não existe.
- `values.schema.json`: é desligado por `--skip-schema-validation` (HU313, D7).
- Mudar o render de regra válida, inclusive a ordem das chaves.
- Validar CIDR, portas ou labels no chart (D6).
- Usar o contexto padrão do `kubectl` no k3s local.

---

## Perguntas para o Gate 2

> **Gate 2 aprovado em 2026-12-16 com as cinco recomendações.**

1. **Recusar chave desconhecida ou sem valor em todos os níveis da regra (D3), ou só a regra inteira vazia (D2)?** Recomendo todos os níveis: sem isso, `expect` no lugar de `except` continua abrindo as redes internas (M10).
2. **Recusar também o `{}` escrito de propósito?** Recomendo sim. Quem quer liberar tudo tem a forma explícita do D4.
3. **Guarda na `_library`, valendo para os 22 charts?** Recomendo sim. Nenhum value atual do repo é recusado, e o AC1 prova isso.
4. **`aegis-synthetics-browser` em card separado?** Recomendo sim. O template é outro, e lá o efeito depende dos values próprios: com `privateRanges` vazio, o navegador alcança as redes internas; com `publicPorts` vazio, todas as portas públicas; com `aiCoreSelector` nulo, qualquer pod do namespace entra.
5. **Versão 0.8.0?** Recomendo sim, pelo mesmo critério das HUs anteriores.

---

## Story History

- **HU293** (chart 0.4.0): guardas com `fail` e nota de upgrade; `_library` sem mudança de versão.
- **HU313** (0.6.0): booleanos só como `true` ou `false`; `networkPolicy.enabled` nulo já é recusado no agent.
- **HU314** (0.7.0): tirou do `values.yaml` a dica do `egress[1]=null`; o review dela achou este problema.
- **2026-12-16, Gate 1:** aprovado pelo dev como Security-Critical, depois da prova no k3s local.
- **2026-12-16, Gate 2:** aprovado pelo dev com as recomendações. Q1: todos os níveis. Q2: `{}` recusado. Q3: guarda na `_library`. Q4: `aegis-synthetics-browser` em card próprio. Q5: 0.8.0.
- **2026-12-16, review adversarial:** dois revisores, nenhum bloqueante. Todos os achados abaixo foram corrigidos com teste, salvo os que viraram risco residual.
  - **A1 (importante):** num chart pai com uma `_library` antiga, a guarda sumia. O `aegis-agent` passou a chamá-la por conta própria, o que muda a D1.
  - **A2 (importante):** erro de digitação ou nulo em `matchExpressions` alargava a regra. Entrou na D3.
  - **A3 (importante, texto):** o SAC3 prometia mais do que o chart garante. Reescrito.
  - **A4:** uma chave como `cidr:10.0.0.0/8` mostrava o valor na mensagem. Só nomes com letras aparecem (D7).
  - **B1 (importante):** o exemplo IPv6 do README não era YAML válido sem aspas. O `render-checks.sh` passou a renderizar o exemplo.
  - **B2 (importante):** quatro mudanças que abririam a política passavam nos testes, e o SAC4 só estava provado para um tipo de mensagem. Casos novos para todas.
  - **B3:** a lista de charts do `render-checks.sh` podia perder um chart em silêncio. Agora é comparada com os charts que têm `networkPolicy` nos values.
  - **B4:** a mensagem dizia "regra mais larga" também quando não era, e não listava as chaves aceitas em `ports: [443]`. Corrigida.
- **2026-12-16, AC9 no k3s local (v1.37.3, Helm 3.19.0), depois apagado.** Três conexões por caminho; a entrada é de outro namespace até o pod.
  - Sem política (controle): saída 3/3 nas duas portas de teste (8443 e 9999), entrada 3/3.
  - Chart 0.8.0 padrão: 0/3 em tudo.
  - Upgrade com `egress[1]=null`, `egress[2].ports[0].port=8443` e `ingress[0]=null`: os três falham. Revisão 1, `resourceVersion` da NetworkPolicy e tráfego iguais aos de antes (SAC5).
  - Regra válida para a 8443: 8443 com 3/3, 9999 e entrada com 0/3.
  - Contraprova, chart 0.7.0 com `egress[1]=null`: o upgrade termina com sucesso e a saída abre, 3/3 nas duas portas.
- **2026-12-16, Gate 3:** aprovado pelo dev.
