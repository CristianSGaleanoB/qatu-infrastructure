#!/usr/bin/env bash
# Runs the k6 load and samples both HPAs until they return to the minimum.
# Fails if a service never scaled above its minimum.
# Usage: run.sh <frontend-url> [results-dir]   (needs k6, kubectl and jq)
# LOAD_SCRIPT selects another k6 script (default: hpa.js next to this file). The
# script reads its extra settings from exported environment variables, which k6
# exposes as __ENV.
set -euo pipefail

base_url=${1:?Usage: run.sh <frontend-url> [results-dir]}
results=${2:-results}
ns=${NAMESPACE:-qatu}
cooldown_limit=${COOLDOWN_LIMIT_SECONDS:-420}
here=$(cd "$(dirname "$0")" && pwd)
mkdir -p "$results"
csv="$results/hpa.csv"
echo "time,service,cpu_percent,current_replicas,desired_replicas,ready_replicas" > "$csv"

# One line per service: measured CPU, replicas, and pods able to serve traffic.
sample() {
  local now ready
  now=$(date +%T)
  for svc in backend frontend; do
    ready=$(kubectl -n "$ns" get deployment "$svc" -o jsonpath='{.status.readyReplicas}')
    kubectl -n "$ns" get hpa "$svc" -o json | jq -r --arg t "$now" --arg s "$svc" --arg r "${ready:-0}" \
      '[$t, $s, (.status.currentMetrics[0].resource.current.averageUtilization // ""),
        .status.currentReplicas, .status.desiredReplicas, $r] | @csv' | tr -d '"' | tee -a "$csv"
  done
}

at_minimum() {
  kubectl -n "$ns" get hpa backend frontend -o json |
    jq -e 'all(.items[]; .status.currentReplicas == .spec.minReplicas)' >/dev/null
}

save_events() {
  kubectl -n "$ns" get events --field-selector involvedObject.kind=HorizontalPodAutoscaler \
    --sort-by=.lastTimestamp > "$results/events.txt"
}

k6 run --quiet --no-color -e BASE_URL="$base_url" "${LOAD_SCRIPT:-$here/hpa.js}" > "$results/k6.txt" 2>&1 &
load_pid=$!
trap 'kill "$load_pid" 2>/dev/null || true' EXIT

while kill -0 "$load_pid" 2>/dev/null; do sample || true; sleep 10; done
load_status=0
wait "$load_pid" || load_status=$?
echo "load finished at $(date +%T) (k6 exit $load_status)"

deadline=$((SECONDS + cooldown_limit))
until at_minimum; do
  if [ "$SECONDS" -ge "$deadline" ]; then
    save_events
    echo "The HPAs did not return to the minimum in ${cooldown_limit}s" >&2
    exit 1
  fi
  sample || true
  sleep 10
done
sample
save_events

for svc in backend frontend; do
  minimum=$(kubectl -n "$ns" get hpa "$svc" -o jsonpath='{.spec.minReplicas}')
  peak=$(awk -F, -v s="$svc" '$2 == s && $4 > max { max = $4 } END { print max + 0 }' "$csv")
  echo "$svc: peak of $peak replicas, minimum $minimum"
  if [ "$peak" -le "$minimum" ]; then
    echo "$svc never scaled above its minimum" >&2
    exit 1
  fi
done
exit "$load_status"
