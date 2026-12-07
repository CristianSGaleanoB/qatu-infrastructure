#!/usr/bin/env bash
# Exercise the deployment script without Docker, MicroK8s or real credentials.
set -euo pipefail

test_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
deploy_script="$test_dir/../deploy-local.sh"
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
mkdir "$scratch/bin"
export MOCK_LOG="$scratch/calls.log"
export PATH="$scratch/bin:$PATH"

cat > "$scratch/bin/docker" <<'STUB'
#!/usr/bin/env bash
printf 'docker %s\n' "$*" >> "$MOCK_LOG"
if [[ "${1:-}" == save ]]; then printf 'mock-image'; fi
STUB

cat > "$scratch/bin/openssl" <<'STUB'
#!/usr/bin/env bash
printf '0123456789abcdef\n'
STUB

cat > "$scratch/bin/microk8s" <<'STUB'
#!/usr/bin/env bash
printf 'microk8s %s\n' "$*" >> "$MOCK_LOG"
if [[ "$*" == *'get secret '* && "${MOCK_SECRETS:-}" == present ]]; then
  printf 'secret/existing\n'
fi
if [[ "$*" == *'get secret '* && "${MOCK_SECRETS:-}" == error ]]; then
  exit 1
fi
if [[ "$*" == *'get pvc postgres-data'* && "${MOCK_PVC:-}" == present ]]; then
  printf 'persistentvolumeclaim/postgres-data\n'
fi
if [[ "$*" == *'get configmap qatu-observability-proxy'* && "${MOCK_PROXY:-}" == missing ]]; then
  exit 1
fi
if [[ "$*" == *'--dry-run=client'* ]]; then printf 'kind: Mock\n'; fi
if [[ "$*" == *' apply -f -'* || "$*" == *' ctr image import -'* ]]; then cat >/dev/null; fi
STUB
chmod +x "$scratch/bin/docker" "$scratch/bin/openssl" "$scratch/bin/microk8s"

cat > "$scratch/web.env" <<'CONFIG'
VITE_FIREBASE_API_KEY=example
VITE_FIREBASE_AUTH_DOMAIN=example.invalid
VITE_FIREBASE_PROJECT_ID=example
VITE_FIREBASE_APP_ID=example
CONFIG
printf '{}\n' > "$scratch/admin.json"

# Normal first deployment reaches every rollout and creates both Secrets.
: > "$MOCK_LOG"
if ! bash "$deploy_script" "$scratch/web.env" "$scratch/admin.json" > "$scratch/output" 2>&1; then
  cat "$scratch/output" >&2
  exit 1
fi
grep -q 'create secret generic db-credentials' "$MOCK_LOG"
grep -q 'create secret generic firebase-admin' "$MOCK_LOG"
grep -q 'rollout status deployment/db' "$MOCK_LOG"
grep -q 'rollout status deployment/backend' "$MOCK_LOG"
grep -q 'rollout status deployment/frontend' "$MOCK_LOG"
grep -q 'apply -f .*qatu.yaml' "$MOCK_LOG"
if grep -q 'qatu-observability-proxy\|apply -k' "$MOCK_LOG"; then
  echo 'FAIL: the default deployment must not enable observability' >&2
  exit 1
fi

# Observability only uses the overlay after confirming the Terraform proxy config.
: > "$MOCK_LOG"
MOCK_SECRETS=present bash "$deploy_script" "$scratch/web.env" "$scratch/admin.json" --observability > "$scratch/output" 2>&1 || {
  cat "$scratch/output" >&2
  exit 1
}
grep -q 'get configmap qatu-observability-proxy' "$MOCK_LOG"
grep -q 'apply -k .*observability' "$MOCK_LOG"
if grep -q 'apply -f .*qatu.yaml' "$MOCK_LOG"; then
  echo 'FAIL: the overlay must not be followed by a conflicting base apply' >&2
  exit 1
fi

: > "$MOCK_LOG"
if MOCK_PROXY=missing bash "$deploy_script" "$scratch/web.env" "$scratch/admin.json" --observability > "$scratch/output" 2>&1; then
  echo 'FAIL: the overlay requires its Terraform proxy configuration' >&2
  exit 1
fi
grep -q 'Apply the local observability Terraform root' "$scratch/output"
if grep -q 'docker build\|apply -k' "$MOCK_LOG"; then
  echo 'FAIL: the overlay should fail before building or deploying' >&2
  exit 1
fi

# Repeated deployments preserve both existing Secrets.
: > "$MOCK_LOG"
MOCK_SECRETS=present bash "$deploy_script" "$scratch/web.env" "$scratch/admin.json" > "$scratch/output" 2>&1
if grep -q 'create secret generic' "$MOCK_LOG"; then
  echo 'FAIL: existing Secrets should not be replaced' >&2
  exit 1
fi

# API failures must not be mistaken for a missing Secret.
: > "$MOCK_LOG"
if MOCK_SECRETS=error bash "$deploy_script" "$scratch/web.env" "$scratch/admin.json" > "$scratch/output" 2>&1; then
  echo 'FAIL: Secret lookup errors should stop deployment' >&2
  exit 1
fi
if grep -q 'create secret generic\|apply -f .*qatu.yaml' "$MOCK_LOG"; then
  echo 'FAIL: deployment continued after a Secret lookup error' >&2
  exit 1
fi

# A surviving database volume must never receive a newly generated password.
: > "$MOCK_LOG"
if MOCK_PVC=present bash "$deploy_script" "$scratch/web.env" "$scratch/admin.json" > "$scratch/output" 2>&1; then
  echo 'FAIL: existing PVC without its Secret should stop deployment' >&2
  exit 1
fi
grep -q 'Database PVC exists but its password Secret is missing' "$scratch/output"
if grep -q 'create secret generic db-credentials\|apply -f .*qatu.yaml' "$MOCK_LOG"; then
  echo 'FAIL: deployment changed the database after the guard' >&2
  exit 1
fi

echo 'PASS: first deployment, opt-in observability, Secret preservation, API failure and PVC guard'
