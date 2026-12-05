#!/usr/bin/env bash
# Local single-node lab deployment. Never run this with production credentials.
set -euo pipefail
umask 077

if [ "$#" -lt 2 ] || [ "$#" -gt 3 ] || { [ "$#" -eq 3 ] && [ "$3" != "--observability" ]; }; then
  echo "Usage: bash deploy-local.sh WEB_CONFIG_FILE FIREBASE_ADMIN_JSON [--observability]" >&2
  exit 2
fi
web_config=$1
admin_json=$2
script_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
workspace_dir=$(cd -- "$script_dir/../../.." && pwd)
frontend_dir="$workspace_dir/frontend"
backend_dir="$workspace_dir/backend"

for path in "$web_config" "$admin_json" "$frontend_dir/Dockerfile" "$backend_dir/Dockerfile"; do
  if [ ! -f "$path" ]; then
    echo "Required file not found: $path" >&2
    exit 1
  fi
done

for command in docker microk8s openssl; do
  command -v "$command" >/dev/null || { echo "Missing command: $command" >&2; exit 1; }
done

# Only source a configuration file you created and trust: it is a shell script.
set -a
# shellcheck source=/dev/null
source "$web_config"
set +a
for var in VITE_FIREBASE_API_KEY VITE_FIREBASE_AUTH_DOMAIN VITE_FIREBASE_PROJECT_ID VITE_FIREBASE_APP_ID; do
  if [ -z "${!var:-}" ]; then
    echo "Missing web configuration: $var" >&2
    exit 1
  fi
done

microk8s status --wait-ready >/dev/null
if [ "$#" -eq 3 ]; then
  microk8s kubectl -n qatu get configmap qatu-observability-proxy >/dev/null || {
    echo "Apply the local observability Terraform root before enabling instrumentation." >&2
    exit 1
  }
fi
docker build -t qatu-backend:lab4 "$backend_dir"
docker build -t qatu-frontend:lab4 \
  --build-arg "VITE_FIREBASE_API_KEY=${VITE_FIREBASE_API_KEY}" \
  --build-arg "VITE_FIREBASE_AUTH_DOMAIN=${VITE_FIREBASE_AUTH_DOMAIN}" \
  --build-arg "VITE_FIREBASE_PROJECT_ID=${VITE_FIREBASE_PROJECT_ID}" \
  --build-arg "VITE_FIREBASE_APP_ID=${VITE_FIREBASE_APP_ID}" \
  --build-arg "VITE_FIREBASE_STORAGE_BUCKET=${VITE_FIREBASE_STORAGE_BUCKET:-}" \
  --build-arg "VITE_FIREBASE_MESSAGING_SENDER_ID=${VITE_FIREBASE_MESSAGING_SENDER_ID:-}" \
  --build-arg "VITE_FIREBASE_MEASUREMENT_ID=${VITE_FIREBASE_MEASUREMENT_ID:-}" \
  "$frontend_dir"
docker save qatu-backend:lab4 qatu-frontend:lab4 | microk8s ctr image import -

microk8s kubectl create namespace qatu --dry-run=client -o yaml | microk8s kubectl apply -f -
microk8s kubectl -n qatu create configmap db-init \
  --from-file=01-types.sql="$backend_dir/src/scripts/types.sql" \
  --from-file=02-tables.sql="$backend_dir/src/scripts/qatu_db_tables.sql" \
  --dry-run=client -o yaml | microk8s kubectl apply -f -

db_secret=$(microk8s kubectl -n qatu get secret db-credentials --ignore-not-found -o name)
if [ -z "$db_secret" ]; then
  existing_pvc=$(microk8s kubectl -n qatu get pvc postgres-data --ignore-not-found -o name)
  if [ -n "$existing_pvc" ]; then
    echo "Database PVC exists but its password Secret is missing; recover the original credentials before proceeding." >&2
    exit 1
  fi
  temp_dir=$(mktemp -d)
  trap 'rm -f -- "$temp_dir/password"; rmdir -- "$temp_dir"' EXIT
  openssl rand -hex 24 | tr -d '\n' > "$temp_dir/password"
  microk8s kubectl -n qatu create secret generic db-credentials --from-file=password="$temp_dir/password"
fi
firebase_secret=$(microk8s kubectl -n qatu get secret firebase-admin --ignore-not-found -o name)
if [ -z "$firebase_secret" ]; then
  microk8s kubectl -n qatu create secret generic firebase-admin --from-file=firebase-admin-sdk.json="$admin_json"
else
  echo "Existing firebase-admin Secret preserved; update it deliberately when rotating credentials."
fi

if [ "$#" -eq 3 ]; then
  microk8s kubectl apply -k "$script_dir/../observability/qatu-overlay"
else
  microk8s kubectl apply -f "$script_dir/qatu.yaml"
fi
microk8s kubectl -n qatu rollout restart deployment/backend deployment/frontend
microk8s kubectl -n qatu rollout status deployment/db --timeout=180s
microk8s kubectl -n qatu rollout status deployment/backend --timeout=180s
microk8s kubectl -n qatu rollout status deployment/frontend --timeout=180s
microk8s kubectl -n qatu get pods,services
echo "Frontend NodePort: 30080; backend NodePort: 30300; MQTT is internal only."
