#!/usr/bin/env bash
# Runs inside the tools container: applies the observability Terraform root to
# the local cluster with a state that belongs to this machine, never the shared
# GitLab state.
set -euo pipefail

root=/repo/infrastructure/terraform/observability
work=/state/observability
mkdir -p "$work"
rm -rf "$work/config"
cp -r "$root"/*.tf "$root/.terraform.lock.hcl" "$root/config" "$work/"

# The root only accepts a private, single-context kubeconfig named
# qatu-observability-local whose API server is a loopback HTTPS address. The
# k3s API listens on 127.0.0.1 in the node network the tools container shares.
(
  umask 077
  kubectl --kubeconfig /state/kubeconfig config view --minify --flatten > "$work/kubeconfig"
)
kubectl --kubeconfig "$work/kubeconfig" config rename-context "$(kubectl --kubeconfig "$work/kubeconfig" config current-context)" qatu-observability-local >/dev/null

export TF_VAR_kubeconfig_path="$work/kubeconfig"
TF_VAR_qatu_namespace=$(jq -r '.namespace.value' /state/outputs.json)
export TF_VAR_qatu_namespace

cd "$work"
terraform init -no-color -backend-config="path=$work/terraform.tfstate" >/dev/null
terraform apply -auto-approve -no-color
