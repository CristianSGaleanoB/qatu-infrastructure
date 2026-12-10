#!/usr/bin/env bash
# Post-deploy verification for the Qatu namespace.
# Reads the Terraform outputs and checks that every Deployment is available,
# every pod is Running and Ready, the images match the planned tags, the
# Services have the expected exposure, the endpoints answer HTTP 200, and each
# HPA reads CPU metrics with the planned limits.
set -euo pipefail

outputs_file=${1:-outputs.json}
[ -f "$outputs_file" ] || { echo "Outputs file not found: $outputs_file" >&2; exit 1; }

out() { jq -r "$1" "$outputs_file"; }
ns=$(out '.namespace.value')
backend_image=$(out '.backend_image.value')
frontend_image=$(out '.frontend_image.value')
frontend_url=$(out '.frontend_url.value')
backend_url=$(out '.backend_url.value')
api_url=$(out '.api_via_frontend_url.value')
failures=0

section() { printf '\n== %s\n' "$1"; }
fail() { echo "FAIL: $1"; failures=$((failures + 1)); }
pass() { echo "OK:   $1"; }

section "1. Resources created by Terraform"
kubectl -n "$ns" get deployments,services,pvc,configmaps,secrets -l app.kubernetes.io/managed-by=terraform

section "2. Rollout status"
for deploy in $(out '.deployments.value[]'); do
  if kubectl -n "$ns" rollout status "deployment/$deploy" --timeout=180s; then
    pass "deployment/$deploy available"
  else
    fail "deployment/$deploy not available"
  fi
done

section "3. Pods Running and Ready"
kubectl -n "$ns" get pods -o wide
# An HPA may be adding or removing pods right now: ignore the ones being deleted
# and give the new ones time to become Ready.
pod_states() {
  kubectl -n "$ns" get pods --field-selector=status.phase!=Succeeded -o json | jq -r '.items[] |
    select(.metadata.deletionTimestamp == null) |
    "\(.metadata.name) \(.status.phase) \(.status.containerStatuses[0].ready // false)"'
}
deadline=$((SECONDS + 120))
while pod_states | grep -qv ' Running true$' && [ "$SECONDS" -lt "$deadline" ]; do sleep 5; done
while read -r pod phase ready; do
  if [ "$phase" = "Running" ] && [ "$ready" = "true" ]; then
    pass "$pod is $phase and Ready"
  else
    fail "$pod phase=$phase ready=$ready"
  fi
done < <(pod_states)

section "4. Deployed images match the plan"
for pair in "backend:$backend_image" "frontend:$frontend_image"; do
  name=${pair%%:*}
  expected=${pair#*:}
  actual=$(kubectl -n "$ns" get deployment "$name" -o jsonpath='{.spec.template.spec.containers[0].image}')
  if [ "$actual" = "$expected" ]; then pass "$name image $actual"; else fail "$name image $actual, expected $expected"; fi
done

section "5. Service exposure"
kubectl -n "$ns" get services -o custom-columns=NAME:.metadata.name,TYPE:.spec.type,CLUSTER-IP:.spec.clusterIP,PORTS:.spec.ports[*].port,NODEPORT:.spec.ports[*].nodePort
for svc in $(jq -r '.services.value | keys[]' "$outputs_file"); do
  expected=$(jq -r --arg s "$svc" '.services.value[$s].type' "$outputs_file")
  actual=$(kubectl -n "$ns" get service "$svc" -o jsonpath='{.spec.type}')
  if [ "$actual" = "$expected" ]; then pass "service/$svc is $actual"; else fail "service/$svc is $actual, expected $expected"; fi
done

section "6. HTTP endpoints"
for url in "$frontend_url/" "$backend_url/" "$api_url"; do
  code=$(curl -s -o /dev/null -w '%{http_code}' --retry 5 --retry-delay 3 --retry-all-errors --max-time 10 "$url" || true)
  if [ "$code" = "200" ]; then pass "GET $url -> $code"; else fail "GET $url -> $code"; fi
done
echo
echo "Backend response:"
curl -s --max-time 10 "$backend_url/"
echo

section "7. Horizontal autoscaling"
for svc in $(jq -r '.autoscaling.value | keys[]' "$outputs_file"); do
  # A new HPA needs a few metric samples before it reports ScalingActive.
  if kubectl -n "$ns" wait --for=condition=ScalingActive "hpa/$svc" --timeout=180s; then
    pass "hpa/$svc reads CPU metrics"
  else
    fail "hpa/$svc has no CPU metrics (is metrics-server available?)"
  fi
  expected=$(jq -r --arg s "$svc" '.autoscaling.value[$s] | "\(.min_replicas)-\(.max_replicas) at \(.cpu_utilization)%"' "$outputs_file")
  actual=$(kubectl -n "$ns" get hpa "$svc" -o json |
    jq -r '.spec | "\(.minReplicas)-\(.maxReplicas) at \(.metrics[0].resource.target.averageUtilization)%"')
  if [ "$actual" = "$expected" ]; then pass "hpa/$svc scales $actual"; else fail "hpa/$svc scales $actual, expected $expected"; fi
done
kubectl -n "$ns" get hpa

section "Result"
if [ "$failures" -gt 0 ]; then
  echo "Verification failed with $failures error(s)."
  exit 1
fi
echo "Deployment verified: all checks passed."
