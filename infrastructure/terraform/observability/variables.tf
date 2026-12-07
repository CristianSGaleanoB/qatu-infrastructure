variable "kubeconfig_path" {
  description = "Path to the dedicated, single-context kubeconfig copied from the disposable local cluster."
  type        = string
  nullable    = false

  validation {
    condition = try(alltrue([
      for cfg in [sensitive(yamldecode(file(var.kubeconfig_path)))] : (
        length(cfg.clusters) == 1 &&
        length(cfg.contexts) == 1 &&
        length(cfg.users) == 1 &&
        cfg["current-context"] == "qatu-observability-local" &&
        cfg.contexts[0].name == "qatu-observability-local" &&
        cfg.contexts[0].context.cluster == cfg.clusters[0].name &&
        cfg.contexts[0].context.user == cfg.users[0].name &&
        can(regex(local.loopback_api_pattern, cfg.clusters[0].cluster.server)) &&
        try(cfg.clusters[0].cluster["proxy-url"], "") == "" &&
        !can(cfg.users[0].user.exec) &&
        !can(cfg.users[0].user["auth-provider"])
      )
    ]), false)
    error_message = "Use a single-context kubeconfig named qatu-observability-local from a disposable cluster. Only an HTTPS loopback API with no proxy or external auth helper is accepted."
  }
}

variable "qatu_namespace" {
  description = "Existing local application namespace; owned by the Qatu deployment, not this root."
  type        = string
  default     = "qatu"

  validation {
    condition     = can(regex("^[a-z]([a-z0-9-]{0,61}[a-z0-9])?$", var.qatu_namespace)) && var.qatu_namespace != "observability"
    error_message = "The application namespace must be a Kubernetes DNS label other than observability."
  }
}

variable "backend_metrics_address" {
  description = "Service name and port for Prometheus scraping; null resolves backend-metrics.<qatu_namespace>.svc.cluster.local:9464."
  type        = string
  default     = null

  validation {
    condition     = var.backend_metrics_address == null || can(regex("^[a-z0-9][a-z0-9.-]*:[0-9]{1,5}$", var.backend_metrics_address))
    error_message = "Use a DNS name followed by a port, without a scheme or path."
  }
}
