# HU320 — NetworkPolicy: recusar label sem valor ou que não é texto

## Contexto

| Campo | Valor |
|-------|-------|
| Card | Trello, board Dodo Monitoring, criado na lista Bugs (https://trello.com/c/WhrxbCfu) |
| Track | **Security-Critical** (Gate 1 aprovado em 2026-12-16). É a guarda de rede de um agent que roda em todos os nós do cliente |
| Repo | `dodo_helm_charts`: helper `aegis.networkPolicyGuards` em `charts/_library` e chart `charts/aegis-agent` |
| Branch | `fix/HU320-networkpolicy-label-texto`, a partir de `main` (`396c2a2`, chart 0.8.0) |
| Outros repos | Nenhuma mudança |
| Origem | Review da HU318, que achou a chave de merge do YAML. A medição desta story achou o label em branco |

---

## User Story

**Como** time de engenharia da Oppervision, que distribui o agent por um chart público
**Quero** que a guarda da NetworkPolicy recuse `matchLabels` com label sem valor ou que não é texto
**Para** que um label esquecido em branco não abra a entrada do agent

### Deve
- Falhar no render quando um valor de `matchLabels` for nulo ou não for texto, em `podSelector` e `namespaceSelector`, no egress e no ingress (D1).
- Falhar quando `matchLabels` não for um mapa (D2).
- Manter sem mudança o render das regras válidas, inclusive a de label com texto vazio, `""` (D3).

### Não faz parte desta HU
- Validar o formato de labels, CIDRs e portas: a API já recusa (HU316, D6).
- `aegis-synthetics-browser`: já corrigido na HU318.

---

## Situação atual (medida em 2026-12-16)

Chart `aegis-agent` 0.8.0 baixado do registro público, Helm 3.19.0, k3s v1.37.3 local. São 3 conexões por caminho, entre um pod com os labels do agent e outro pod do mesmo namespace. Os controles sem política deram 3/3 no começo e no fim, e o chart padrão deu 0/3.

A guarda da HU316 confere se `matchLabels` está vazio, mas não olha os valores dentro dele.

| # | Values, no egress e no ingress | Instalação nova | Upgrade a partir do padrão |
|---|---|---|---|
| M1 | `podSelector: {matchLabels: {app: }}` (em branco) | Grava `app: ""`. Fechado, 0/3 | **O label some do ingress, que vira `podSelector: {}`: entrada 3/3.** Egress fechado |
| M2 | `namespaceSelector: {matchLabels: {team: }}` | Grava `team: ""`. Fechado, 0/3 | **Ingress vira `namespaceSelector: {}`: todos os namespaces.** Entrada 3/3 |
| M3 | Um label válido e outro em branco | Os dois ficam. Fechado, 0/3 | **O label em branco some do ingress:** fica só o primeiro, e a regra alcança mais pods. Entrada 3/3 |
| M4 | `matchLabels: {"<<": {}}`, também com `[]` ou `[{}]` | **Seletor vazio: saída e entrada 3/3** | **Igual** |
| M5 | Label com número, booleano ou mapa; `matchLabels` em lista ou texto | A API recusa | A API recusa |
| M6 | `app: ""`, texto vazio de propósito | Casa com pods cujo label é vazio | Não medido. O nulo não aparece, então não há o que sumir |

**Por que o upgrade é diferente:** no upgrade, o Helm envia só a diferença. O ingress não existe no chart padrão, então entra como campo novo, e o label nulo some no caminho. O egress já existe como lista, é trocado inteiro, e o nulo vira texto vazio. A explicação é inferida do que foi gravado; o resultado foi medido.

**Gravidade:**
- M1 a M3 acontecem por descuido: basta deixar o valor em branco no arquivo, no caminho mais comum, que é acrescentar uma regra de entrada num release existente.
- M4 exige escrever a chave `<<` entre aspas ou em JSON.
- No card, o bug foi descrito só com M4, como algo que só acontece de propósito. Isso estava errado.

**Values do repo:** todos os `matchLabels` em `charts/*/values*.yaml` têm texto. Nenhum é afetado.

---

## Decisões Técnicas

| # | Decisão | Justificativa |
|---|---------|---------------|
| D1 | **Todo valor de `matchLabels` precisa ser texto.** A checagem entra no `aegis.networkPolicyGuards`, ao lado da de `matchExpressions` | Cobre M1 a M4 com uma regra. Vale para os 22 charts do helper |
| D2 | **`matchLabels` precisa ser mapa** | A checagem percorre o mapa. Lista e texto a API já recusa, e aqui ganham uma mensagem clara |
| D3 | **Texto vazio (`""`) continua aceito** | É um label válido no Kubernetes, e quem escreve as aspas escolheu isso (Q1) |
| D4 | **A mensagem da checagem de label mostra o caminho e o tipo, sem o nome nem o valor do label** | O nome de um label pode identificar um cliente. Exceção que já existia: um label escrito direto no seletor, sem o nível `matchLabels`, é tratado como chave desconhecida, e o nome aparece se for só letras (HU316, D7). O valor nunca aparece |
| D5 | **`aegis-agent` de 0.8.0 para 0.9.0, `appVersion` igual** | Um upgrade que passava pode falhar e exigir ação. Mesmo critério das HU313, HU314 e HU316 (Q2) |
| D6 | **README:** nota curta de upgrade para 0.9.0, dizendo como conferir um release que já tem a regra | Quem está no 0.8.0 pode estar com a entrada aberta sem saber |
| D7 | **Os dois helpers mudam de nome:** `aegis.networkPolicyGuardsV2` e `aegis.networkPolicyMapV2`. O nome muda sempre que a regra mudar | Nomes de template são globais no Helm. Num chart pai com a `_library` do 0.8.0, a guarda antiga substituía a nova, e o label em branco voltava a passar (achado A1) |

---

## Threat Assessment (STRIDE)

| # | Ameaça | Cenário | Risco | Mitigação |
|---|--------|---------|-------|-----------|
| T1 | Information Disclosure e DoS (entrada) | O operador acrescenta uma regra de entrada e esquece o valor do label. Qualquer pod do namespace, ou de todos os namespaces, chega às portas do agent (M1, M2) | **Médio** | D1, SAC1 |
| T2 | Tampering (política enfraquecida) | Um dos labels some e a regra alcança mais pods do que o escrito. O YAML parece certo na revisão (M3) | Médio | D1, SAC1 |
| T3 | Elevation of Privilege (movimento lateral) | Com a chave `<<`, um agent comprometido alcança todos os pods do namespace (M4) | Médio: exige uma escrita incomum | D1, SAC1 |
| T4 | Repudiation | O Helm termina com sucesso, sem registro da abertura | Médio | Falha no render, com o caminho (D4) |
| T5 | Denial of Service (upgrade) | Um release com label em branco passa a falhar no `helm upgrade` | Baixo | Falha antes de aplicar, e os pods continuam. Mensagem e README (D6) |
| T6 | Information Disclosure (mensagem) | O erro mostra labels do cliente no log de CI | Baixo | D4, SAC2 |
| T7 | Spoofing | Não se aplica: nada muda em identidade ou autenticação | — | — |

**Riscos residuais:**
- Um release que já foi aplicado com label em branco continua aberto até o próximo upgrade. O README diz como conferir.
- Os da HU316: chart pai com `_library` antiga nos outros charts, chave repetida no YAML e CNI que não aplica NetworkPolicy.
- Um caractere de controle (`\x7f`) num texto da lista faz o `toYaml` do Helm devolver vazio: a lista toda some sem erro. A política fica mais fechada, não mais aberta. Já era assim.
- `nameOverride: "null"` vira nulo no seletor da própria política, que passa a valer para mais pods. Também restringe mais, e já era assim. A correção toca os labels dos 22 charts.
- `endPort` acima do limite de 32 bits muda de valor no upgrade, num simulador (não medido na API). O intervalo gravado não é maior que o escrito.
- Formas válidas que a guarda recusa, com mensagem clara: `values: []` com `Exists` e `matchLabels: {}` ao lado de `matchExpressions` (HU316, D3).

---

## Acceptance Criteria

### AC1 — O render válido não muda
- **DADO** os 22 charts do helper, com os values do repo
- **QUANDO** comparo o render da `main` (`396c2a2`) com o da branch
- **ENTÃO** só muda a versão do `aegis-agent`, o `checksum/config` que depende dela e o horário do deploy.

### AC2 — Label que não é texto é recusado
- **DADO** `matchLabels` com um valor nulo, `{}`, `[]`, `[{}]`, número, booleano ou mapa, sozinho ou ao lado de um label válido, em `podSelector` e `namespaceSelector`, no egress e no ingress
- **ENTÃO** o render falha, citando o caminho até `matchLabels` e o tipo recebido;
- **E** falha também com `--set` de um label nulo, e num chart pai com a `_library` do 0.8.0 (D7).

### AC3 — `matchLabels` que não é mapa
- **DADO** `matchLabels` em lista ou texto
- **ENTÃO** o render falha, dizendo que precisa ser um mapa.

### AC4 — Labels válidos continuam aceitos
- **DADO** um ou mais labels em texto, inclusive `""`, `"1"` e `"true"` entre aspas
- **ENTÃO** a regra sai igual à que foi escrita.

### AC5 — Documentação e versão
- **ENTÃO** o README tem a nota de 0.9.0, e só o `aegis-agent` muda de versão.

### AC6 — k3s local
- **DADO** o chart da branch instalado com o padrão
- **QUANDO** faço `helm upgrade` com M1, M2, M3 e M4
- **ENTÃO** o Helm recusa, e a revisão, a NetworkPolicy e o tráfego ficam iguais;
- **E** uma regra com label válido libera só o pod que tem esse label.

**Resultado (2026-12-16, k3s local, tráfego TCP real, 3 tentativas por medida):**
- Sem política, o tráfego passa (3/3) no começo e no fim do teste. O bloqueio vem da política.
- Label em branco em `podSelector` e em `namespaceSelector`, `"<<": {}` e label válido junto com um em branco: recusados na instalação nova e no upgrade.
- Depois de cada recusa no upgrade, a revisão do release e o `resourceVersion` da NetworkPolicy são os mesmos, e o tráfego segue bloqueado (0/3).
- Label válido: o pod que tem o label passa (3/3), e um terceiro pod, sem ele, não (0/3).
- Release 0.8.0 já aberto por um label em branco: a entrada estava liberada para qualquer pod (3/3). O 0.9.0 recusa o mesmo arquivo e, com o label corrigido, fecha a entrada (0/3).

---

## Security Acceptance Criteria

- **SAC1 — Um label escrito nunca some.** Para M1 a M4, nenhum manifesto é gerado.
- **SAC2 — Mensagem sem valores.** Um nome e um valor de label marcadores não aparecem no erro.
- **SAC3 — Falha fechada no upgrade.** Provado no AC6.

---

## Tasks

1. **RED:** casos no `scripts/render-checks.sh` (nulos, `--set`) e em `network_policy_test.yaml`. Commit `test(HU320)`. → AC2 a AC4, SAC1, SAC2
2. **GREEN:** checagem no `aegis.networkPolicyGuards`. Commit `fix(HU320)`. → AC2 a AC4
3. **Render sem mudança.** → AC1
4. **README e versão.** → AC5
5. Lint, suítes e mutações de controle.
6. Review adversarial (2 revisores).
7. k3s local. → AC6, SAC3
8. Gate 3, PR, CI e merge na `main`, que publica o chart 0.9.0.

## Arquivos Envolvidos

| Arquivo | Mudança |
|---------|---------|
| `charts/_library/templates/_helpers.tpl` | checagem de `matchLabels` na guarda, e os nomes novos (D7) |
| `charts/aegis-agent/templates/networkpolicy.yaml` | chama a guarda pelo nome novo (achado A1, fora da lista aprovada no Gate 2) |
| `charts/aegis-agent/tests/network_policy_test.yaml` | casos novos |
| `scripts/render-checks.sh` | casos novos |
| `charts/aegis-agent/Chart.yaml` | 0.9.0 |
| `README.md` | nota de upgrade |
| `docs/stories/HU320-story.md` | esta story |

Nenhum outro arquivo muda.

---

## Dev Notes

- Depois de editar `charts/_library`, rodar `helm dependency build --skip-refresh` nos charts testados.
- O helm-unittest descarta chaves nulas: caso com nulo vai no `render-checks.sh`.
- No teste de tráfego, o cliente precisa ser um Deployment próprio. Um pod solto com os labels do agent é adotado e apagado pelo DaemonSet.
- **Testar sempre a instalação nova e o upgrade.** O mesmo arquivo dá políticas diferentes nos dois caminhos.

---

## Perguntas para o Gate 2

> **Gate 2 aprovado em 2026-12-16 com as duas recomendações.**

1. **Continuar aceitando texto vazio, `app: ""`?** Recomendo sim. É válido no Kubernetes, e as aspas mostram a intenção.
2. **Versão 0.9.0, e não 0.8.1?** Recomendo 0.9.0: um upgrade que hoje passa pode falhar, e esse é o critério das versões anteriores.

---

## Story History

- **HU316** (0.8.0): criou a guarda. Conferia `matchLabels` vazio, mas não os valores.
- **HU318:** o review achou a chave de merge do YAML no `aegis-synthetics-browser`, que já exige texto.
- **2026-12-16, Gate 1:** aprovado pelo dev como Security-Critical.
- **2026-12-16, Gate 2:** aprovado pelo dev com as recomendações. Q1: `""` aceito. Q2: 0.9.0.
- **2026-12-16, review adversarial:** dois revisores, nenhum bloqueante. O revisor A fez cerca de 5.400 renders com valores estranhos e não achou política mais larga com o chart sozinho.
  - **A1 (importante):** num chart pai com a `_library` do 0.8.0, a guarda antiga substituía a nova. Corrigido com os nomes novos (D7).
  - **B1 (importante):** o comando do README não achava a NetworkPolicy com `nameOverride`. Agora usa o nome do release.
  - **B2 (importante):** cinco mudanças que reabririam o label nulo passavam nos testes, como checar só a primeira regra. Um caso com a regra completa cobre todas.
  - Os demais, menores, foram corrigidos ou viraram risco residual.
- **2026-12-16, AC6:** passou na versão final, com os nomes novos da guarda.
- **2026-12-16, mutações na versão final:** 26 de 26 pegas pelos testes, com o controle sem mutação verde. Inclui as cinco do revisor B e a volta aos nomes antigos da guarda.
