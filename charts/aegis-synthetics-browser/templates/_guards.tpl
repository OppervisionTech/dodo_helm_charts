{{/*
----------------------------------------------------------------------
aegis-synthetics-browser.guards — Fails the render when a value would open
the network of the browser (HU318). The runner opens addresses that clients
give. Its own proxy refuses private addresses, but a page that takes over
the browser does not have to use the proxy: then the NetworkPolicy is the
only barrier.
- networkPolicy.enabled and runner.allowPrivateTargets are true or false. A
  template `if` takes the text "false" as true, and a null as false.
- networkPolicy.privateRanges has the ranges in $required, as written there.
  --set on one item drops the others, and Kubernetes accepts the short list.
  More ranges are welcome.
- networkPolicy.publicPorts is a list of numbers. Without a port, the rule
  allows every port. Text could add fields to the rule.
- networkPolicy.aiCoreSelector has at least one label, and every label is
  text. An empty selector means every pod of the namespace, and the YAML
  merge key ("<<": {}) leaves it empty.
- runner.port is a number: it is the port of the ingress rule.
With networkPolicy.enabled false, only the booleans and runner.port are
checked.
What the values mean (CIDR, port range, labels) is left to the API server,
which refuses what is invalid.
Called on the first line of networkpolicy.yaml and deployment.yaml, outside
any `if`. Messages show the path and the kind of a value, never the value.
----------------------------------------------------------------------
*/}}
{{- define "aegis-synthetics-browser.guards" -}}
{{- range $path := list "networkPolicy.enabled" "runner.allowPrivateTargets" -}}
{{- $parent := splitList "." $path | first -}}
{{- $key := splitList "." $path | last -}}
{{- $node := index $.Values $parent -}}
{{- if not (kindIs "map" $node) -}}
{{- fail (printf "%s must be a map, got %s." $parent (include "aegis-synthetics-browser.kind" $node)) -}}
{{- end -}}
{{- $value := index $node $key -}}
{{- if not (kindIs "bool" $value) -}}
{{- fail (printf "%s must be true or false, got %s. Use --set %s=<true or false>, not --set-string, and no quotes in a values file." $path (include "aegis-synthetics-browser.kind" $value) $path) -}}
{{- end -}}
{{- end -}}
{{- if not (include "aegis-synthetics-browser.isNumber" .Values.runner.port) -}}
{{- fail (printf "runner.port must be a number, got %s." (include "aegis-synthetics-browser.kind" .Values.runner.port)) -}}
{{- end -}}
{{- $np := .Values.networkPolicy -}}
{{- if $np.enabled -}}
{{- $hint := "Write the whole list in a values file: --set on one item drops the default items." -}}
{{- if not (kindIs "slice" $np.privateRanges) -}}
{{- fail (printf "networkPolicy.privateRanges must be a list, got %s. %s" (include "aegis-synthetics-browser.kind" $np.privateRanges) $hint) -}}
{{- end -}}
{{- range $i, $range := $np.privateRanges -}}
{{- if not (kindIs "string" $range) -}}
{{- fail (printf "networkPolicy.privateRanges[%d] must be text, got %s. %s" $i (include "aegis-synthetics-browser.kind" $range) $hint) -}}
{{- end -}}
{{- end -}}
{{- $required := list "10.0.0.0/8" "172.16.0.0/12" "192.168.0.0/16" "169.254.0.0/16" "100.64.0.0/10" "127.0.0.0/8" -}}
{{- $missing := list -}}
{{- range $range := $required -}}
{{- if not (has $range $np.privateRanges) -}}
{{- $missing = append $missing $range -}}
{{- end -}}
{{- end -}}
{{- if $missing -}}
{{- fail (printf "networkPolicy.privateRanges must have %s. Without them the browser can reach the internal network. %s" (join ", " $missing) $hint) -}}
{{- end -}}
{{- if not (kindIs "slice" $np.publicPorts) -}}
{{- fail (printf "networkPolicy.publicPorts must be a list, got %s. %s" (include "aegis-synthetics-browser.kind" $np.publicPorts) $hint) -}}
{{- end -}}
{{- if empty $np.publicPorts -}}
{{- fail (printf "networkPolicy.publicPorts must have at least one port: without it, every port is allowed. %s" $hint) -}}
{{- end -}}
{{- range $i, $port := $np.publicPorts -}}
{{- if not (include "aegis-synthetics-browser.isNumber" $port) -}}
{{- fail (printf "networkPolicy.publicPorts[%d] must be a number, got %s. %s" $i (include "aegis-synthetics-browser.kind" $port) $hint) -}}
{{- end -}}
{{- end -}}
{{- if not (kindIs "map" $np.aiCoreSelector) -}}
{{- fail (printf "networkPolicy.aiCoreSelector must be a map of labels, got %s." (include "aegis-synthetics-browser.kind" $np.aiCoreSelector)) -}}
{{- end -}}
{{- if empty $np.aiCoreSelector -}}
{{- fail "networkPolicy.aiCoreSelector must have at least one label: without it, every pod of the namespace can call the runner." -}}
{{- end -}}
{{- range $label, $value := $np.aiCoreSelector -}}
{{- if not (kindIs "string" $value) -}}
{{- fail (printf "networkPolicy.aiCoreSelector has a label that is not text, got %s. Give it a text value or remove the label." (include "aegis-synthetics-browser.kind" $value)) -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- end }}

{{/* The kind of a value for a message: Go calls a null "invalid". */}}
{{- define "aegis-synthetics-browser.kind" -}}
{{- if kindIs "invalid" . }}null{{ else }}{{ kindOf . }}{{ end -}}
{{- end }}

{{/* "true" for a number: int64 from --set, float64 from a file. */}}
{{- define "aegis-synthetics-browser.isNumber" -}}
{{- if or (kindIs "float64" .) (kindIs "int64" .) }}true{{ end -}}
{{- end }}
