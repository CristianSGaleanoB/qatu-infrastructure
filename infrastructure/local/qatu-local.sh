#!/usr/bin/env bash
# Qatu with autoscaling on a disposable local Kubernetes cluster (k3s in Docker).
# Only needs Docker and Bash. See README.md in this directory.
set -euo pipefail

usage() {
  cat >&2 <<'USAGE'
Usage: qatu-local.sh <command>
  up            create the cluster, deploy Qatu with Terraform and verify it
  test          run the load test and record how the HPAs scale
  checkout-test run the purchase load test (seed, tokens, load, integrity check, rates)
  checkout-clean  delete the data seeded by checkout-test
  observability deploy Prometheus, Grafana, Loki, Tempo and Alertmanager, turn on the telemetry
                of Qatu and publish Grafana (3000), Prometheus (9090) and Alertmanager (9093)
                on 127.0.0.1
  kubectl ...   run kubectl against the local cluster
  down          delete the cluster, its data and its Terraform state

Optional variables for "up":
  BACKEND_IMAGE_TAG, FRONTEND_IMAGE_TAG   image tags to deploy (default: the Activity 7 release)
  FIREBASE_ADMIN_JSON                     service account file, needed only to log in

Variables for "checkout-test":
  FIREBASE_WEB_API_KEY                    required: public Firebase web API key (VITE_FIREBASE_API_KEY)
  PEAK_VISITORS, PEAK_BUYERS              virtual users at the peak (default 60 and 30)
  BUYERS, FLASH_STOCK                     seeded buyers and flash-sale stock (default 50 and 200)
USAGE
  exit 2
}

# Git Bash on Windows rewrites container paths unless this is set.
export MSYS_NO_PATHCONV=1
name=qatu-local
tools=qatu-local-tools
forwarder=qatu-local-forward
release=actividad-7-entrega
registry=registry.gitlab.com/jala-university1/cohort-3/es.cssa-366.ga.t2.26.m3/sb/falco
cd "$(dirname "${BASH_SOURCE[0]}")/../.."
repo=$(pwd -W 2>/dev/null || pwd)

# Shares the network of the node, so it reaches the API and the NodePorts.
run_tools() {
  docker run --rm -i --network "container:$name" -v "$name:/state" -v "$repo:/repo" "$tools" "$@"
}

require_cluster() {
  [ "$(docker inspect -f '{{.State.Running}}' "$name" 2>/dev/null)" = "true" ] || {
    echo "The local cluster is not running. Start it with: qatu-local.sh up" >&2
    exit 1
  }
}

load_image() {
  docker image inspect "$1" >/dev/null 2>&1 || docker pull "$1" || {
    echo "Cannot pull $1. Run 'docker login registry.gitlab.com' with a token that has read_registry." >&2
    exit 1
  }
  docker save "$1" | docker exec -i "$name" ctr images import - >/dev/null
}

# Applies the Qatu root. The image tags and the observability setting come from
# the environment or from what the last apply left in /state.
apply_qatu() {
  docker run --rm --network "container:$name" -v "$name:/state" -v "$repo:/repo:ro" \
    -e TF_VAR_backend_image_tag -e TF_VAR_frontend_image_tag "$tools" bash infrastructure/local/apply.sh
}

up() {
  export TF_VAR_backend_image_tag=${BACKEND_IMAGE_TAG:-$release}
  export TF_VAR_frontend_image_tag=${FRONTEND_IMAGE_TAG:-$release}

  docker build -q -t "$tools" "$repo/infrastructure/local" >/dev/null
  if docker inspect "$name" >/dev/null 2>&1; then
    docker start "$name" >/dev/null
  else
    # k3s already includes metrics-server and a storage class.
    docker run -d --name "$name" --hostname "$name" --privileged --tmpfs /run --tmpfs /var/run \
      -v "$name:/state" -e K3S_KUBECONFIG_OUTPUT=/state/kubeconfig \
      -p 127.0.0.1:30080:30080 -p 127.0.0.1:30300:30300 \
      rancher/k3s:v1.32.13-k3s1 server --data-dir /state/k3s --disable traefik >/dev/null
  fi
  echo "Waiting for the cluster..."
  # After a restart the API still reports the Ready condition of the previous run,
  # so wait first for containerd, which load_image needs.
  timeout 240 bash -c "until docker exec $name ctr version >/dev/null 2>&1; do sleep 2; done"
  run_tools timeout 240 bash -c "until kubectl wait --for=condition=Ready node/$name --timeout=10s >/dev/null 2>&1; do sleep 3; done"

  load_image "$registry/backend:$TF_VAR_backend_image_tag"
  load_image "$registry/frontend:$TF_VAR_frontend_image_tag"
  if [ -n "${FIREBASE_ADMIN_JSON:-}" ]; then
    run_tools sh -c 'umask 077; cat > /state/firebase-admin.json' < "$FIREBASE_ADMIN_JSON"
  fi

  apply_qatu
  run_tools bash infrastructure/terraform/scripts/verify.sh /state/outputs.json
  echo "Open http://localhost:30080"
}

load_test() {
  require_cluster
  # shellcheck disable=SC2016 # expanded inside the container
  run_tools bash -c 'bash infrastructure/load-tests/run.sh "$(jq -r .frontend_url.value /state/outputs.json)" infrastructure/load-tests/results'
  echo "Results in infrastructure/load-tests/results"
}

# The purchase test needs real logins, so it also forwards its variables. -e NAME
# copies the value from this shell without printing it.
checkout_env=(-e FIREBASE_WEB_API_KEY -e PEAK_VISITORS -e PEAK_BUYERS -e BUYERS -e FLASH_STOCK)

checkout_test() {
  require_cluster
  [ -n "${FIREBASE_WEB_API_KEY:-}" ] || {
    echo "Set FIREBASE_WEB_API_KEY to the public Firebase web API key (VITE_FIREBASE_API_KEY of the frontend)." >&2
    exit 1
  }
  # shellcheck disable=SC2016 # expanded inside the container
  docker run --rm -i --network "container:$name" -v "$name:/state" -v "$repo:/repo" "${checkout_env[@]}" "$tools" \
    bash -c 'NAMESPACE=$(jq -r .namespace.value /state/outputs.json) bash infrastructure/load-tests/checkout.sh "$(jq -r .frontend_url.value /state/outputs.json)" infrastructure/load-tests/results/checkout'
}

checkout_clean() {
  require_cluster
  # shellcheck disable=SC2016 # expanded inside the container
  run_tools bash -c 'ns=$(jq -r .namespace.value /state/outputs.json)
    kubectl -n "$ns" exec -i deploy/db -- sh -c "psql -v ON_ERROR_STOP=1 -q -U \"\$POSTGRES_USER\" -d \"\$POSTGRES_DB\"" < infrastructure/load-tests/cleanup.sql'
  echo "Seeded checkout data deleted."
}

observability() {
  require_cluster
  run_tools test -s /state/outputs.json || {
    echo "Qatu is not deployed. Run 'qatu-local.sh up' first." >&2
    exit 1
  }
  docker build -q -t "$tools" "$repo/infrastructure/local" >/dev/null

  echo "Deploying the observability stack (the node pulls its images, about 5 minutes the first time)..."
  run_tools bash infrastructure/local/observability.sh

  echo "Turning on the telemetry of Qatu..."
  # The tags that are deployed stay: apply.sh reads them from /state/outputs.json.
  unset TF_VAR_backend_image_tag TF_VAR_frontend_image_tag
  run_tools sh -c 'echo QATU_OBSERVABILITY=true > /state/settings.env'
  apply_qatu

  run_tools env TF_VAR_kubeconfig_path=/state/observability/kubeconfig \
    bash infrastructure/terraform/observability/scripts/verify.sh

  # This container, not the cluster, publishes the ports, so "up" does not need
  # them free. It reaches the API through the address of the node on the Docker
  # bridge; the API certificate covers "localhost". kubectl port-forward ends when
  # its pod is replaced, so each one is restarted for as long as this runs.
  docker rm -f "$forwarder" >/dev/null 2>&1 || true
  node_ip=$(docker inspect -f '{{.NetworkSettings.IPAddress}}' "$name")
  # shellcheck disable=SC2016 # expanded inside the container
  docker run -d --name "$forwarder" -v "$name:/state" -e "API=https://$node_ip:6443" \
    -p 127.0.0.1:3000:3000 -p 127.0.0.1:9090:9090 -p 127.0.0.1:9093:9093 "$tools" bash -c '
    forward() {
      while true; do
        kubectl --kubeconfig /state/kubeconfig --server "$API" --tls-server-name localhost \
          -n observability port-forward --address 0.0.0.0 "svc/$1" "$2:$2" || true
        sleep 2
      done
    }
    forward grafana 3000 &
    forward prometheus 9090 &
    forward alertmanager 9093 &
    wait' >/dev/null
  # shellcheck disable=SC2016 # expanded inside the container
  docker exec "$forwarder" timeout 60 bash -c 'for url in http://127.0.0.1:3000/api/health http://127.0.0.1:9090/-/ready http://127.0.0.1:9093/-/ready; do
    until curl -fs -o /dev/null "$url"; do sleep 2; done
  done' || {
    echo "The forwarded ports do not answer; see: docker logs $forwarder" >&2
    exit 1
  }

  cat <<URLS
Grafana       http://127.0.0.1:3000/d/qatu-overview
Prometheus    http://127.0.0.1:9090
Alertmanager  http://127.0.0.1:9093
URLS
}

case "${1:-}" in
  up) up ;;
  test) load_test ;;
  checkout-test) checkout_test ;;
  checkout-clean) checkout_clean ;;
  observability) observability ;;
  kubectl) require_cluster; run_tools "$@" ;;
  down)
    docker rm -f "$forwarder" >/dev/null 2>&1 || true
    docker rm -f "$name" >/dev/null 2>&1 || true
    docker volume rm "$name" >/dev/null 2>&1 || true
    echo "Local cluster deleted."
    ;;
  *) usage ;;
esac
