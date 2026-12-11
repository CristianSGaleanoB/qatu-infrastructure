mock_provider "kubernetes" {}

run "local_signal_contract" {
  command = plan

  variables {
    kubeconfig_path = "tests/fixtures/local-kubeconfig.yaml"
  }

  assert {
    condition     = kubernetes_namespace_v1.observability.metadata[0].name == "observability"
    error_message = "The observability namespace must not be the Qatu namespace."
  }

  assert {
    condition     = output.otlp_http_endpoint == "http://otel-collector.observability.svc.cluster.local:4318"
    error_message = "The backend and browser proxy need a stable collector endpoint."
  }

  assert {
    condition     = alltrue([for svc in kubernetes_service_v1.component : svc.spec[0].type == "ClusterIP"])
    error_message = "The observability services must not expose external ports."
  }

  assert {
    condition = (
      yamldecode(kubernetes_config_map_v1.component["prometheus"].data["prometheus.yaml"]).scrape_configs[0].dns_sd_configs[0].names == ["backend-metrics.qatu.svc.cluster.local"] &&
      yamldecode(kubernetes_config_map_v1.component["prometheus"].data["prometheus.yaml"]).scrape_configs[0].dns_sd_configs[0].type == "A" &&
      yamldecode(kubernetes_config_map_v1.component["prometheus"].data["prometheus.yaml"]).scrape_configs[0].dns_sd_configs[0].port == 9464 &&
      yamldecode(kubernetes_config_map_v1.component["prometheus"].data["prometheus.yaml"]).scrape_configs[0].dns_sd_configs[0].refresh_interval == "15s" &&
      !can(yamldecode(kubernetes_config_map_v1.component["prometheus"].data["prometheus.yaml"]).scrape_configs[0].static_configs) &&
      yamldecode(kubernetes_config_map_v1.component["prometheus"].data["prometheus.yaml"]).scrape_configs[0].metrics_path == "/metrics"
    )
    error_message = "Prometheus must discover one target per backend pod through DNS on the metrics Service."
  }

  assert {
    condition = (
      length(kubernetes_role_v1.alloy.rule) == 2 &&
      kubernetes_role_v1.alloy.metadata[0].namespace == "qatu" &&
      alltrue([for rule in kubernetes_role_v1.alloy.rule : alltrue([for resource in rule.resources : contains(["pods", "pods/log"], resource)])])
    )
    error_message = "Alloy must only read Pod metadata and logs in the application namespace."
  }

  assert {
    condition = (
      length(regexall("(?m)^\\s*label\\s*=", kubernetes_config_map_v1.component["alloy"].data["config.alloy"])) == 1 &&
      length(regexall("(?m)^\\s*label\\s*=\\s*\"app=backend\"\\s*$", kubernetes_config_map_v1.component["alloy"].data["config.alloy"])) == 1
    )
    error_message = "Alloy must discover backend pods only, without collecting raw frontend proxy logs."
  }

  assert {
    condition = (
      strcontains(kubernetes_config_map_v1.frontend_otlp.data["otlp.conf"], "${output.otlp_http_endpoint}/v1/traces") &&
      strcontains(kubernetes_config_map_v1.frontend_otlp.data["otlp.conf"], "/otel/v1/traces")
    )
    error_message = "The published browser path must rewrite to the Collector's trace path."
  }

  assert {
    condition = (
      jsondecode(kubernetes_config_map_v1.frontend_otlp.data["runtime.json"]).tracingEnabled &&
      strcontains(kubernetes_config_map_v1.frontend_otlp.data["otlp.conf"], "/qatu-observability-config.json") &&
      strcontains(kubernetes_config_map_v1.frontend_otlp.data["otlp.conf"], "application/json")
    )
    error_message = "The opt-in frontend proxy must expose an explicit JSON tracing flag."
  }

  assert {
    condition = (
      strcontains(kubernetes_config_map_v1.component["prometheus"].data["alerts.yaml"], "up{job=\"qatu-backend\"} == 0 or absent(up{job=\"qatu-backend\"})")
    )
    error_message = "The alert must also fire when the backend has no target at all."
  }

  assert {
    condition = (
      length(distinct([for panel in jsondecode(kubernetes_config_map_v1.component["grafana"].data["dashboard.json"]).panels : panel.id])) == length(jsondecode(kubernetes_config_map_v1.component["grafana"].data["dashboard.json"]).panels) &&
      contains(
        flatten([for panel in jsondecode(kubernetes_config_map_v1.component["grafana"].data["dashboard.json"]).panels : [for target in try(panel.targets, []) : target.expr]]),
        "min(max_over_time(up{job=\"qatu-backend\"}[1m]))"
      ) &&
      contains(
        flatten([for panel in jsondecode(kubernetes_config_map_v1.component["grafana"].data["dashboard.json"]).panels : [for target in try(panel.targets, []) : target.expr]]),
        "count(up{job=\"qatu-backend\"} == 1)"
      ) &&
      contains(
        flatten([for panel in jsondecode(kubernetes_config_map_v1.component["grafana"].data["dashboard.json"]).panels : [for target in try(panel.targets, []) : target.expr]]),
        "sum by (status_code) (rate(http_requests_total{job=\"qatu-backend\",route=\"/api/purchases\",method=\"POST\"}[$__rate_interval]))"
      )
    )
    error_message = "The dashboard needs unique panel ids, a per-pod aware availability panel, the pod count and the purchase rate."
  }

  assert {
    condition = alltrue([
      for panel in jsondecode(kubernetes_config_map_v1.component["grafana"].data["dashboard.json"]).panels :
      contains(
        [for source in yamldecode(kubernetes_config_map_v1.component["grafana"].data["datasources.yaml"]).datasources : source.uid],
        panel.datasource.uid
      )
    ])
    error_message = "Every provisioned Grafana panel must reference an existing datasource."
  }
}

run "custom_backend_target" {
  command = plan

  variables {
    kubeconfig_path         = "tests/fixtures/local-kubeconfig.yaml"
    qatu_namespace          = "qatu-local"
    backend_metrics_address = "custom.qatu-local.svc.cluster.local:8080"
  }

  assert {
    condition = (
      output.backend_metrics_target == "http://custom.qatu-local.svc.cluster.local:8080/metrics" &&
      yamldecode(kubernetes_config_map_v1.component["prometheus"].data["prometheus.yaml"]).scrape_configs[0].dns_sd_configs[0].names == ["custom.qatu-local.svc.cluster.local"] &&
      yamldecode(kubernetes_config_map_v1.component["prometheus"].data["prometheus.yaml"]).scrape_configs[0].dns_sd_configs[0].port == 8080 &&
      kubernetes_config_map_v1.frontend_otlp.metadata[0].namespace == "qatu-local" &&
      kubernetes_role_v1.alloy.metadata[0].namespace == "qatu-local"
    )
    error_message = "The isolated root must work with a custom application namespace and backend endpoint."
  }
}

run "reject_remote_kubeconfig" {
  command = plan

  variables {
    kubeconfig_path = "tests/fixtures/remote-kubeconfig.yaml"
  }

  expect_failures = [var.kubeconfig_path]
}
