#!/usr/bin/env bash
# Runs inside the tools container: applies the Qatu Terraform configuration with
# a state that belongs to this machine, never the shared GitLab state.
set -euo pipefail

work=/state/terraform
mkdir -p "$work"
cp -r /repo/infrastructure/terraform/*.tf /repo/infrastructure/terraform/.terraform.lock.hcl \
  /repo/infrastructure/terraform/sql "$work/"
printf 'terraform {\n  backend "local" {}\n}\n' > "$work/backend_override.tf"
cd "$work"

# Public pages and the catalogue only need a well-formed key. Login needs the
# real service account, passed with FIREBASE_ADMIN_JSON.
if [ -s /state/firebase-admin.json ]; then
  TF_VAR_firebase_admin_json=$(cat /state/firebase-admin.json)
else
  key=$(openssl genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:2048 2>/dev/null)
  TF_VAR_firebase_admin_json=$(jq -n --arg key "$key" \
    '{type: "service_account", project_id: "qatu-local", client_email: "local@qatu-local.invalid", private_key: $key}')
  (umask 077; printf '%s' "$TF_VAR_firebase_admin_json" > /state/firebase-admin.json)
fi
export TF_VAR_firebase_admin_json

# The images are already loaded in the node, so the pull secret is never used.
export TF_VAR_registry_username=local TF_VAR_registry_password=unused

# Without tags in the environment (qatu-local.sh observability) keep the ones
# that the last apply deployed.
for app in backend frontend; do
  var="TF_VAR_${app}_image_tag"
  if [ -z "${!var:-}" ]; then
    tag=$(jq -er ".${app}_image_tag.value" /state/outputs.json) || {
      echo "No ${app} image tag: run qatu-local.sh up first." >&2
      exit 1
    }
    export "$var=$tag"
  fi
done

# Settings that outlive one command: qatu-local.sh observability turns the
# telemetry of the application on, and a later "up" must not turn it off.
if [ -f /state/settings.env ]; then
  # shellcheck source=/dev/null
  . /state/settings.env
fi
if [ "${QATU_OBSERVABILITY:-}" = true ]; then
  export TF_VAR_observability='{ enabled = true }'
fi
terraform init -no-color >/dev/null
terraform apply -auto-approve -no-color
terraform output -json > /state/outputs.json
