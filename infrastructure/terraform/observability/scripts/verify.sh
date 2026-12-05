#!/usr/bin/env bash
# Read-only checks for an explicitly provisioned disposable lab.
set -euo pipefail

: "${TF_VAR_kubeconfig_path:?Set TF_VAR_kubeconfig_path to the isolated lab kubeconfig}"
kube=(kubectl --kubeconfig "$TF_VAR_kubeconfig_path" --context qatu-observability-local)
api_url=$("${kube[@]}" config view --minify -o 'jsonpath={.clusters[0].cluster.server}')
if [[ ! "$api_url" =~ ^https://(127\.0\.0\.1|localhost):[0-9]{1,5}$ ]]; then
  echo 'The verify target must be the disposable local cluster.' >&2
  exit 1
fi

for component in prometheus grafana loki alloy tempo otel-collector alertmanager alert-webhook; do
  "${kube[@]}" -n observability rollout status "deployment/$component" --timeout=120s
done

# Service proxy requests keep the checks inside the lab; no exposed endpoints.
proxy="/api/v1/namespaces/observability/services"
"${kube[@]}" get --raw "$proxy/http:prometheus:http/proxy/api/v1/query?query=up%7Bjob%3D%22qatu-backend%22%7D" |
  jq -e '.status == "success" and any(.data.result[]; .value[1] == "1")' >/dev/null
"${kube[@]}" get --raw "$proxy/http:grafana:http/proxy/api/dashboards/uid/qatu-overview" |
  jq -e '.dashboard.uid == "qatu-overview"' >/dev/null
"${kube[@]}" get --raw "$proxy/http:loki:http/proxy/ready" >/dev/null
"${kube[@]}" get --raw "$proxy/http:tempo:http/proxy/ready" >/dev/null
"${kube[@]}" get --raw "$proxy/http:alertmanager:http/proxy/-/ready" >/dev/null
printf '%s\n' "Observed: eight rollouts, Qatu metrics scrape, Grafana dashboard, Loki/Tempo readiness and Alertmanager status."
