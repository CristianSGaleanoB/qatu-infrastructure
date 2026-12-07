terraform {
  required_version = ">= 1.9.0, < 2.0.0"

  required_providers {
    kubernetes = {
      source  = "hashicorp/kubernetes"
      version = "= 2.38.0"
    }
  }

  # Never attach the lab to the HTTP backend used by the parent Terraform root.
  backend "local" {}
}

provider "kubernetes" {
  config_path    = abspath(var.kubeconfig_path)
  config_context = "qatu-observability-local"
  # Pin the provider host even when other Kubernetes environment variables exist.
  host = try(nonsensitive(regex(local.loopback_api_pattern, local.kubeconfig.clusters[0].cluster.server)), "https://127.0.0.1:65535")
}
