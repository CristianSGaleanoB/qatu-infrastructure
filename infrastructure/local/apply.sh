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
terraform init -no-color >/dev/null
terraform apply -auto-approve -no-color
terraform output -json > /state/outputs.json
