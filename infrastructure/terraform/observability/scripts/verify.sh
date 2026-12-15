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
# A new target needs one DNS refresh and one scrape (15 s each), so wait for it.
backend_up() {
  "${kube[@]}" get --raw "$proxy/http:prometheus:http/proxy/api/v1/query?query=up%7Bjob%3D%22qatu-backend%22%7D" |
    jq -e '.status == "success" and any(.data.result[]; .value[1] == "1")' >/dev/null
}
deadline=$((SECONDS + 120))
until backend_up; do
  if [ "$SECONDS" -ge "$deadline" ]; then
    echo 'Prometheus has no backend target that is up.' >&2
    exit 1
  fi
  sleep 5
done
dashboard=$("${kube[@]}" get --raw "$proxy/http:grafana:http/proxy/api/dashboards/uid/qatu-overview")
jq -e '.dashboard.uid == "qatu-overview" and
  ([.dashboard.panels[].id] | contains([1, 2, 3, 4, 5, 6, 7]))' <<<"$dashboard" >/dev/null
"${kube[@]}" get --raw "$proxy/http:loki:http/proxy/ready" >/dev/null
# Evaluate the provisioned queries even when the lab has no application traffic.
# Grafana normally expands the rate window; one minute covers four scrape intervals.
while IFS=$'\t' read -r source expression; do
  case "$source" in
    prometheus) endpoint="prometheus:http/proxy/api/v1/query" ;;
    loki) endpoint="loki:http/proxy/loki/api/v1/query_range" ;;
    *) echo "Unexpected dashboard datasource: $source" >&2; exit 1 ;;
  esac
  "${kube[@]}" get --raw "$proxy/http:$endpoint?query=$expression" |
    jq -e '.status == "success"' >/dev/null
done < <(jq -r '.dashboard.panels[] | .datasource.type as $source | .targets[] |
  [$source, (.expr | split("$__rate_interval") | join("1m") | @uri)] | @tsv' <<<"$dashboard")
"${kube[@]}" get --raw "$proxy/http:tempo:http/proxy/ready" >/dev/null
"${kube[@]}" get --raw "$proxy/http:alertmanager:http/proxy/-/ready" >/dev/null
printf '%s\n' "Observed: eight rollouts, Qatu metrics scrape, Grafana dashboard, Loki/Tempo readiness and Alertmanager status."
