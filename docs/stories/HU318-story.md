# HU318 — `aegis-synthetics-browser`: values que abrem a rede do navegador

## Contexto

| Campo | Valor |
|-------|-------|
| Card | Trello, board Dodo Monitoring: "NetworkPolicy do aegis-synthetics-browser: lista vazia libera a rede interna" (https://trello.com/c/6LxkLFyP) |
| Track | **Security-Critical** (Gate 1 aprovado em 2026-12-16). É a barreira de rede de um serviço que abre URLs informadas por clientes |
| Repo | `dodo_helm_charts`: chart `charts/aegis-synthetics-browser` |
| Branch | `fix/HU318-synthetics-browser-networkpolicy`, a partir de `main` (`9ce62ba`) |
| Outros repos | Nenhuma mudança |
| Origem | Medição da HU316. O template deste chart é próprio, e a guarda da `_library` não o cobre |

---

## User Story

**Como** time de engenharia da Oppervision
**Quero** que o chart `aegis-synthetics-browser` recuse values que enfraquecem a NetworkPolicy ou ligam alvos privados por engano
**Para** que um ajuste de values não dê ao navegador dos testes sintéticos acesso à rede interna do cluster

### Deve
- Falhar no render quando `privateRanges` estiver vazia, nula, com item nulo ou sem uma das seis faixas padrão (D2).
- Falhar no render quando `publicPorts` não for uma lista de números (D3).
- Falhar no render quando `aiCoreSelector` estiver vazio ou nulo (D4).
- Aceitar `runner.allowPrivateTargets` e `networkPolicy.enabled` só como `true` ou `false` (D5).
- Manter o render padrão sem mudança, fora a versão do chart (AC1).

### Não faz parte desta HU
- **Ligar o runner no staging.** Os manifestos do `dodo_gitops` estão corretos e continuam fora do kustomization.
- **Booleanos em texto nos outros charts:** card YGXRnxVS.
- **Mudar o `server.py`** do runner, no `dodo_ai_core`.
- **Faixas novas na lista padrão.** O operador acrescenta as do cluster dele.

---

## Situação atual (medida em 2026-12-16, `9ce62ba`, Helm 3.19.0, k3s v1.37.3 local)

1. O runner tem **duas barreiras** contra o acesso à rede interna:
   - **Proxy próprio** (`dodo_ai_core`, `synthetics_browser/server.py:29-40`): resolve o nome, recusa endereço que não é público e conecta no endereço que verificou. Com `SYNTHETICS_ALLOW_PRIVATE_TARGETS=true`, só recusa link-local.
   - **NetworkPolicy deste chart.** É a única que resta se o Chromium for comprometido por uma página, porque um processo comprometido não precisa usar o proxy.
2. O chart não valida nada, e os values padrão estão corretos.
3. O runner não está ligado em nenhum ambiente conhecido. O risco é de um ajuste futuro.

### O que cada value provoca

"Tráfego" são 3 conexões por caminho, a partir de um pod com os labels do runner, com controle sem política antes e depois. O endereço "público" é da faixa de documentação, criado no nó.

| # | Values | Resultado | Prova |
|---|--------|-----------|-------|
| M1 | Padrão do chart | Só endereço público na porta 80 passa. Pod, nó, porta 9999 e entrada bloqueados | Tráfego: 3/3 no permitido, 0/3 no resto |
| M2 | `privateRanges` nula ou `[]` | **Pods e nó alcançáveis** em 80 e 443 | Tráfego 3/3 |
| M3 | `--set networkPolicy.privateRanges[0]=10.0.0.0/8` | O `--set` troca a lista, e as outras cinco faixas saem, inclusive `169.254.0.0/16` (metadados da nuvem). **O nó, em 172.x, fica alcançável** | Tráfego 3/3 |
| M4 | `publicPorts` nula ou `[]` | **Todas as portas** de endereços públicos | Tráfego 3/3 na 9999 |
| M5 | `--set networkPolicy.publicPorts[1]=null` | Regras sem porta: **todo o TCP** para endereços públicos | Tráfego 3/3 na 9999 |
| M6 | `publicPorts: ["80, endPort: 65535"]` | O template escreve o texto sem aspas, e ele vira outro campo: **portas 80 a 65535** | Tráfego 3/3 na 9999 |
| M7 | `aiCoreSelector` nulo, ou com a única chave nula | **Qualquer pod do namespace** chega à porta do runner. O token ainda é exigido | Tráfego 3/3 |
| M8 | `runner.allowPrivateTargets` como texto, `"false"` ou `"no"` | O `if` do template trata texto como verdadeiro e **liga os alvos privados** no proxy. A NetworkPolicy ainda bloqueia | Render |
| M9 | `--set networkPolicy.enabled=null` | **Nenhuma NetworkPolicy**, sem aviso | Render |
| M10 | `privateRanges` com item nulo ou vazio, em texto, ou com faixa IPv6 | A API recusa | API |
| M11 | `--set networkPolicy.publicPorts=443` | Regras para as portas 0 a 442. **A API recusa** pela porta 0. Vindo de arquivo, falha no render | API e render |
| M12 | `aiCoreSelector: {}` num arquivo de values | O Helm junta com o padrão: nada muda | Render |

**Correção em relação ao Gate 1:** o caso M11 foi apresentado como abertura, pelo que o render mostrava. A API recusa essa política. Ele continua no escopo só pela mensagem, que hoje não ajuda.

---

## Decisões Técnicas

| # | Decisão | Justificativa |
|---|---------|---------------|
| D1 | **Guarda no próprio chart:** `templates/_guards.tpl`, com o helper `aegis-synthetics-browser.guards`, chamado na primeira linha de `networkpolicy.yaml` e de `deployment.yaml`, fora de qualquer `if` | O template e os values são só deste chart. Nome com o prefixo do chart, porque nomes de template são globais no Helm (HU316, A1) |
| D2 | **`privateRanges` precisa ser lista e conter as seis faixas padrão,** comparadas como texto. Pode ter outras. A mensagem diz quais faltam | M3 é uma lista válida e curta, que uma checagem de "vazio" não pega. Rejeitado: o chart somar as seis em silêncio, porque o operador que tirou uma faixa não saberia que ela continua (Q1) |
| D3 | **`publicPorts` precisa ser lista não vazia, com todo item numérico.** Texto é recusado, inclusive `"443"` | Cobre M4, M5, M6 e M11. Com número, nada pode ser injetado. A faixa de 1 a 65535 fica com a API. **`runner.port` também precisa ser número** (achado A2): nula, a regra de entrada fica sem porta; em texto, injeta campos |
| D4 | **`aiCoreSelector` precisa ser mapa não vazio, com todo valor em texto** | M7. A chave de merge do YAML (`"<<": {}`) passava como label e deixava o seletor vazio (achado A1). O conteúdo dos labels fica com a API |
| D5 | **`runner.allowPrivateTargets` e `networkPolicy.enabled` só aceitam `true` ou `false`** | M8 e M9. Mesma regra da HU313 no `aegis-agent` (Q3) |
| D6 | **Com `networkPolicy.enabled: false`, as listas não são validadas.** Os dois booleanos e a `runner.port` são sempre | Igual à HU316 (AC7): desligar é escolha explícita |
| D7 | **As seis faixas são exigidas também com `allowPrivateTargets: true`** | Uma regra só, fácil de explicar. Num cluster de desenvolvimento que precise de alvos privados, o operador desliga a NetworkPolicy de propósito, e o proxy continua recusando link-local (Q2) |
| D8 | **Mensagens em inglês, com o caminho do value e a correção.** Mostram o tipo e a posição, nunca o valor recebido. As faixas que faltam podem aparecer, porque são constantes do chart | Mesmo padrão da HU316 (SAC4) |
| D9 | **Chart de 0.1.0 para 0.2.0, `appVersion` igual** | Um render que passava pode falhar. Este chart não é publicado: o `helm-publish.yml` só trata o `aegis-agent` (Q4) |

---

## Threat Assessment (STRIDE)

| # | Ameaça | Cenário | Risco | Mitigação |
|---|--------|---------|-------|-----------|
| T1 | Elevation of Privilege (movimento lateral) | Uma página explora o Chromium. Sem as faixas na exceção, o processo comprometido alcança serviços do cluster, o nó e os metadados da nuvem (M2, M3) | **Alto** | D2, SAC1 |
| T2 | Information Disclosure (SSRF) | Um cliente cadastra uma URL interna. Com `allowPrivateTargets` ligado por engano, o proxy aceita. Se a exceção também estiver incompleta, o teste lê a rede interna (M8 com M2 ou M3) | **Alto** | D2, D5, SAC1, SAC3 |
| T3 | Information Disclosure (saída) | Com todas as portas públicas abertas, um navegador comprometido envia dados ou participa de ataque a terceiros por qualquer porta (M4 a M6) | Médio | D3, SAC2 |
| T4 | Tampering (injeção no manifesto) | Um texto em `publicPorts` acrescenta campos à regra de rede (M6) | Médio | D3, SAC2 |
| T5 | Spoofing | Outro pod do namespace chama o runner no lugar do `dodo_ai_core` (M7). O token ainda barra, mas a barreira de rede some | Médio | D4, SAC1 |
| T6 | Repudiation | O Helm termina com sucesso, e nada registra que a política abriu ou sumiu (M9) | Médio | Falha no render, com o caminho do value (D5, D8) |
| T7 | Denial of Service (upgrade) | Um release com lista curta passa a falhar no `helm upgrade` | Baixo: nenhum ambiente usa o chart hoje | Falha antes de aplicar. Mensagem com a correção (D8) |
| T8 | Information Disclosure (mensagem) | O erro mostra faixas ou labels do ambiente no log de CI | Baixo | D8, SAC4 |

**Riscos residuais:**
- Cluster com rede de pods, serviços ou nós fora das seis faixas, por exemplo com endereço público: o operador precisa acrescentar a faixa. O comentário do `values.yaml` passa a dizer isso.
- A porta 53 sai para os pods com o label do kube-dns em qualquer namespace. É o comportamento atual.
- A NetworkPolicy só vale com um CNI que a aplique.
- `runner.tokenSecretKey` entra sem aspas no `deployment.yaml`: um texto com quebras de linha injeta a variável de alvos privados. Só de propósito, por quem já pode ligar `allowPrivateTargets`.
- Num chart pai, `nameOverride: aegis-ai-core` no runner, no mesmo release do `aegis-ai-core`, soma a política de saída do ai-core à dele.
- Os manifestos do `dodo_gitops` foram gerados uma vez a partir do chart. Uma edição direta lá não passa por esta guarda.

---

## Acceptance Criteria

### AC1 — O render padrão não muda
- **DADO** o chart com os values padrão e com cada `values/values-*.yaml`
- **QUANDO** comparo o render da `main` (`9ce62ba`) com o da branch
- **ENTÃO** só muda a versão do chart (label `helm.sh/chart`) e o horário da anotação `deploy-timestamp`.

### AC2 — `privateRanges`
- **DADO** a lista nula, `[]`, em texto, com item nulo ou sem qualquer uma das seis faixas, uma por vez
- **ENTÃO** o render falha, citando `networkPolicy.privateRanges` e as faixas que faltam;
- **E** falha com `--set networkPolicy.privateRanges[0]=10.0.0.0/8` (M3);
- **E** as seis faixas em outra ordem, com uma a mais, renderizam como escritas.

### AC3 — `publicPorts`
- **DADO** a lista nula, `[]`, número, texto ou mapa, ou com item nulo, texto (inclusive M6) ou mapa
- **ENTÃO** o render falha, citando `networkPolicy.publicPorts` e a posição do item;
- **E** `runner.port` nula ou em texto também falha;
- **E** `[443]` e `[80, 443, 8443]` renderizam só essas portas, por arquivo e por `--set`.

### AC4 — `aiCoreSelector`
- **DADO** o seletor nulo, em texto, em lista ou com a única chave nula
- **ENTÃO** o render falha, citando `networkPolicy.aiCoreSelector`;
- **E** falha com a chave `<<` ou com um label que não é texto;
- **E** um label a mais se soma ao padrão, porque o Helm junta os mapas. Para trocar o padrão, é preciso anular a chave dele.

### AC5 — Booleanos
- **DADO** `runner.allowPrivateTargets` ou `networkPolicy.enabled` em texto, número, lista, mapa ou nulo
- **ENTÃO** o render falha, citando o value;
- **E** `true` e `false` funcionam como hoje.

### AC6 — NetworkPolicy desligada
- **DADO** `networkPolicy.enabled: false` e listas vazias
- **ENTÃO** o render passa, sem NetworkPolicy;
- **E** `runner.allowPrivateTargets` em texto continua recusado.

### AC7 — Documentação e versão
- **ENTÃO** o `values.yaml` explica que as seis faixas são obrigatórias, que `--set` num item troca a lista e que outras faixas do cluster devem ser acrescentadas; o chart vai para 0.2.0.

### AC8 — k3s local
- **DADO** um k3s descartável com o chart padrão instalado
- **QUANDO** faço `helm upgrade` com M2, M3, M5 e M7
- **ENTÃO** o Helm recusa, e a revisão, a NetworkPolicy e o tráfego ficam iguais;
- **E** com uma faixa a mais na lista, o endereço dela passa a ser bloqueado.

---

## Security Acceptance Criteria

- **SAC1 — A rede interna nunca abre por lista vazia ou incompleta.** Para M2, M3 e M7, nenhum manifesto é gerado.
- **SAC2 — Só portas escritas como número.** Para M4, M5 e M6, nenhum manifesto é gerado.
- **SAC3 — Alvos privados só com `true`.** Nenhum outro valor de `runner.allowPrivateTargets` gera `SYNTHETICS_ALLOW_PRIVATE_TARGETS`.
- **SAC4 — Mensagem sem valores.** Um CIDR, um label e um texto marcadores, passados em cada campo, não aparecem em nenhum erro do chart. Um aviso do próprio Helm ("cannot overwrite table") pode mostrar labels, fora do alcance do chart.
- **SAC5 — Falha fechada no upgrade.** Provado no AC8.

---

## Tasks

1. **RED:** `charts/aegis-synthetics-browser/tests/guards_test.yaml` e casos com nulo e `--set` no `scripts/render-checks.sh`. Commit `test(HU318)`. → AC2 a AC6, SAC1 a SAC4
2. **GREEN:** `_guards.tpl` e as duas chamadas. Commit `fix(HU318)`. → AC2 a AC6
3. **Render sem mudança.** → AC1
4. **Docs e versão.** → AC7
5. **Local:** lint, `yamllint`, `shellcheck`, suítes e mutações de controle.
6. **Review adversarial** (2 revisores).
7. **k3s local.** → AC8, SAC5
8. Gate 3, PR, CI e merge na `main`. Nenhum chart é publicado.

## Arquivos Envolvidos

| Arquivo | Mudança |
|---------|---------|
| `charts/aegis-synthetics-browser/templates/_guards.tpl` | novo: guarda dos values |
| `charts/aegis-synthetics-browser/templates/networkpolicy.yaml` | chama a guarda |
| `charts/aegis-synthetics-browser/templates/deployment.yaml` | chama a guarda |
| `charts/aegis-synthetics-browser/tests/guards_test.yaml` | novo |
| `charts/aegis-synthetics-browser/tests/deployment_guard_test.yaml` | novo (achado B3 do review) |
| `charts/aegis-synthetics-browser/values.yaml` | comentários do `networkPolicy` e do `allowPrivateTargets` |
| `charts/aegis-synthetics-browser/Chart.yaml` | 0.2.0 |
| `scripts/render-checks.sh` | casos com nulo e `--set` |
| `docs/stories/HU318-story.md` | esta story |

Nenhum outro arquivo muda.

---

## Dev Notes

### Padrões a seguir
- `kindIs` antes de ler qualquer campo, como em `aegis.networkPolicyGuards` (HU316) e `aegis-agent.booleanGuards` (HU313). Nunca `default`, que esconde nulo e vazio.
- Número chega como `int64` pelo `--set` e como `float64` por arquivo. Testar os dois.
- O helm-unittest descarta chaves nulas: caso com nulo vai no `render-checks.sh`.
- No `render-checks.sh`, os marcadores de valor da HU316 (`198.51.100.x`, `marker-label`) servem para o SAC4.

### NÃO fazer
- Completar a lista em silêncio.
- Validar formato de CIDR ou faixa de porta no chart: a API já recusa.
- Mudar a `_library` ou outro chart.
- Subir o k3s de teste com os dados no disco do Docker quando ele estiver cheio: o nó fica com `disk-pressure` e não agenda pods. Usar `--tmpfs` para `/var/lib/rancher` e `/var/lib/kubelet`.

---

## Perguntas para o Gate 2

> **Gate 2 aprovado em 2026-12-16 com as quatro recomendações.**

1. **Recusar a lista sem as seis faixas, ou o chart completar sozinho?** Recomendo recusar: o operador vê o engano.
2. **Exigir as seis faixas também com `allowPrivateTargets: true`?** Recomendo sim. Quem precisa de alvo privado em desenvolvimento desliga a NetworkPolicy de propósito.
3. **Incluir `networkPolicy.enabled` (M9), que não estava nos seis casos do Gate 1?** Recomendo sim. É a mesma checagem do `allowPrivateTargets`, e sem ela um nulo tira a política inteira.
4. **Versão 0.2.0?** Recomendo sim, pelo critério das HUs anteriores.

---

## Story History

- **HU313:** booleanos só como `true` ou `false` no `aegis-agent`.
- **HU316:** guarda de NetworkPolicy na `_library`, que não cobre este chart. A Q4 dela separou este card.
- **2026-12-16, Gate 1:** aprovado pelo dev como Security-Critical, com seis casos. A US foi apresentada como HU317. Esse número já estava em uso numa branch do `dodo_ai_core`, e ela passou a ser HU318.
- **2026-12-16, Gate 2:** aprovado pelo dev com as recomendações. Q1: recusar a lista incompleta. Q2: exigir as seis faixas sempre. Q3: incluir `networkPolicy.enabled`. Q4: 0.2.0.
- **2026-12-16, review adversarial:** dois revisores, nenhum bloqueante. Achados corrigidos com teste, salvo os dois que viraram risco residual (`tokenSecretKey` e `nameOverride`).
  - **A1 (importante):** a chave de merge do YAML no `aiCoreSelector` passava na guarda e deixava o seletor vazio. Todo label agora precisa ser texto.
  - **A2:** `runner.port` nula ou em texto abria ou injetava a regra de entrada. Agora precisa ser número.
  - **B1 (importante):** o teste do render padrão não comparava a política inteira, e quatro mudanças no template que abririam a rede passavam. Agora compara o `spec` todo.
  - **B2 (importante):** booleano como número só era testado por `--set`. Agora também por arquivo, como lista e como mapa.
  - **B3:** a chamada da guarda no `deployment.yaml` não tinha teste. Ganhou uma suíte própria.
  - **B4:** a story e o `values.yaml` não diziam que o Helm soma um label novo ao padrão. Corrigido.
- **2026-12-16, AC8 no k3s local (v1.37.3, Helm 3.19.0), depois apagado.** Três conexões por caminho.
  - Sem política (controle): 3/3 em todos.
  - Chart 0.2.0 padrão: só os endereços públicos na porta 80 passam. Pod, nó, porta 9999 e entrada com 0/3.
  - Upgrade com M2, M3, M5 e M7: os quatro recusados. Revisão 1, `resourceVersion` da NetworkPolicy e tráfego iguais aos de antes (SAC5).
  - Com uma faixa a mais na lista, o endereço dela passa de 3/3 para 0/3, e o outro endereço público continua com 3/3.
- **2026-12-16, Gate 3:** aprovado pelo dev.
