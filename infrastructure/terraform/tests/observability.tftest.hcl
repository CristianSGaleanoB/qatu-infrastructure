# Cluster-free checks of the opt-in telemetry: the providers are mocked.
mock_provider "kubernetes" {
  override_data {
    target = data.kubernetes_nodes.cluster
    values = {
      nodes = [{
        metadata = []
        spec     = []
        status = [{
          addresses = [{ type = "InternalIP", address = "192.0.2.10" }]
        }]
      }]
    }
  }
}

mock_provider "random" {}

variables {
  backend_image_tag   = "test"
  frontend_image_tag  = "test"
  registry_username   = "ci"
  registry_password   = "placeholder"
  firebase_admin_json = "{}"
}

run "disabled_by_default_changes_nothing" {
  command = plan

  assert {
    condition     = length(kubernetes_service_v1.backend_metrics) == 0
    error_message = "Without observability there is no metrics Service."
  }

  assert {
    condition = (
      length(kubernetes_deployment_v1.backend.spec[0].template[0].spec[0].container[0].port) == 1 &&
      !contains(
        [for env in kubernetes_deployment_v1.backend.spec[0].template[0].spec[0].container[0].env : env.name],
        "OBSERVABILITY_METRICS_PORT"
      ) &&
      !contains(
        [for env in kubernetes_deployment_v1.backend.spec[0].template[0].spec[0].container[0].env : env.name],
        "OTEL_EXPORTER_OTLP_ENDPOINT"
      )
    )
    error_message = "Without observability the backend keeps its single port and gets no telemetry variable."
  }

  assert {
    condition = (
      !strcontains(kubernetes_config_map_v1.frontend_proxy.data["default.conf"], "/qatu-observability-config.json") &&
      !strcontains(kubernetes_config_map_v1.frontend_proxy.data["default.conf"], "/otel/v1/traces") &&
      !strcontains(kubernetes_config_map_v1.frontend_proxy.data["default.conf"], "resolver")
    )
    error_message = "Without observability the nginx configuration must not expose the telemetry routes."
  }

  # Any byte of difference changes the proxy checksum and rolls the frontend of
  # clusters that never enable the telemetry. Update it with the configuration.
  assert {
    condition     = sha256(kubernetes_config_map_v1.frontend_proxy.data["default.conf"]) == "85aac89ddd94ce43e0290b9576da294ac948577837920ca44e3db496385821c4"
    error_message = "Without observability the nginx configuration must stay byte-identical."
  }
}

run "enabled_exposes_per_pod_metrics_and_browser_tracing" {
  command = plan

  variables {
    observability = { enabled = true }
  }

  assert {
    condition = (
      length(kubernetes_service_v1.backend_metrics) == 1 &&
      kubernetes_service_v1.backend_metrics[0].metadata[0].name == "backend-metrics" &&
      kubernetes_service_v1.backend_metrics[0].spec[0].cluster_ip == "None" &&
      kubernetes_service_v1.backend_metrics[0].spec[0].selector["app"] == "backend" &&
      kubernetes_service_v1.backend_metrics[0].spec[0].port[0].name == "metrics" &&
      kubernetes_service_v1.backend_metrics[0].spec[0].port[0].port == 9464
    )
    error_message = "A headless Service must select every backend pod on the metrics port."
  }

  assert {
    condition = (
      one([for env in kubernetes_deployment_v1.backend.spec[0].template[0].spec[0].container[0].env : env.value if env.name == "OBSERVABILITY_METRICS_PORT"]) == "9464" &&
      one([for env in kubernetes_deployment_v1.backend.spec[0].template[0].spec[0].container[0].env : env.value if env.name == "OTEL_EXPORTER_OTLP_ENDPOINT"]) == "http://otel-collector.observability.svc.cluster.local:4318"
    )
    error_message = "The backend needs the metrics port and the collector endpoint."
  }

  assert {
    condition = anytrue([
      for port in kubernetes_deployment_v1.backend.spec[0].template[0].spec[0].container[0].port :
      port.name == "metrics" && port.container_port == 9464
    ])
    error_message = "The backend container must declare the named metrics port."
  }

  assert {
    condition = (
      strcontains(kubernetes_config_map_v1.frontend_proxy.data["default.conf"], "location = /qatu-observability-config.json {") &&
      strcontains(kubernetes_config_map_v1.frontend_proxy.data["default.conf"], "return 200 '{\"tracingEnabled\":true}';") &&
      strcontains(kubernetes_config_map_v1.frontend_proxy.data["default.conf"], "location = /otel/v1/traces {") &&
      strcontains(kubernetes_config_map_v1.frontend_proxy.data["default.conf"], "if ($request_method != POST) { return 405; }") &&
      strcontains(kubernetes_config_map_v1.frontend_proxy.data["default.conf"], "client_max_body_size 512k;") &&
      strcontains(kubernetes_config_map_v1.frontend_proxy.data["default.conf"], "access_log off;") &&
      strcontains(kubernetes_config_map_v1.frontend_proxy.data["default.conf"], "proxy_set_header Authorization \"\";") &&
      strcontains(kubernetes_config_map_v1.frontend_proxy.data["default.conf"], "proxy_set_header Cookie \"\";")
    )
    error_message = "The nginx configuration must serve the tracing flag and proxy POST traces with the same limits as the overlay."
  }

  assert {
    condition = (
      strcontains(kubernetes_config_map_v1.frontend_proxy.data["default.conf"], "resolver kube-dns.kube-system.svc.cluster.local valid=10s") &&
      strcontains(kubernetes_config_map_v1.frontend_proxy.data["default.conf"], "set $otlp \"http://otel-collector.observability.svc.cluster.local:4318\";") &&
      strcontains(kubernetes_config_map_v1.frontend_proxy.data["default.conf"], "proxy_pass $otlp/v1/traces;")
    )
    error_message = "The collector must be resolved at request time, so the frontend starts without it."
  }

  assert {
    condition     = length(regexall("proxy_pass http://backend;", kubernetes_config_map_v1.frontend_proxy.data["default.conf"])) == 2
    error_message = "The API and upload routes must keep using the keepalive upstream."
  }
}

run "enabled_honours_custom_endpoint_and_port" {
  command = plan

  variables {
    observability = {
      enabled       = true
      otlp_endpoint = "http://collector.telemetry.svc.cluster.local:4318"
      metrics_port  = 9100
    }
  }

  assert {
    condition = (
      kubernetes_service_v1.backend_metrics[0].spec[0].port[0].port == 9100 &&
      strcontains(kubernetes_config_map_v1.frontend_proxy.data["default.conf"], "set $otlp \"http://collector.telemetry.svc.cluster.local:4318\";")
    )
    error_message = "The observability variable must drive the Service port and the proxy target."
  }
}

run "rejects_endpoint_with_trailing_slash" {
  command = plan

  variables {
    observability = { enabled = true, otlp_endpoint = "http://otel-collector.observability.svc.cluster.local:4318/" }
  }

  expect_failures = [var.observability]
}

run "rejects_endpoint_without_scheme" {
  command = plan

  variables {
    observability = { enabled = true, otlp_endpoint = "otel-collector:4318" }
  }

  expect_failures = [var.observability]
}

run "rejects_privileged_metrics_port" {
  command = plan

  variables {
    observability = { enabled = true, metrics_port = 80 }
  }

  expect_failures = [var.observability]
}

run "rejects_metrics_port_equal_to_backend_port" {
  command = plan

  variables {
    observability = { enabled = true, metrics_port = 3000 }
  }

  expect_failures = [kubernetes_service_v1.backend_metrics]
}
