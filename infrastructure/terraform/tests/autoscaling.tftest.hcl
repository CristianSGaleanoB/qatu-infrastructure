# Cluster-free checks: the providers are mocked, so no kubeconfig is needed.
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

run "both_services_scale_on_cpu" {
  command = plan

  assert {
    condition     = toset(keys(kubernetes_horizontal_pod_autoscaler_v2.app)) == toset(["backend", "frontend"])
    error_message = "The backend and the frontend need one HPA each."
  }

  assert {
    condition = alltrue([
      for name, hpa in kubernetes_horizontal_pod_autoscaler_v2.app :
      hpa.spec[0].scale_target_ref[0].kind == "Deployment" && hpa.spec[0].scale_target_ref[0].name == name
    ])
    error_message = "Each HPA must target the Deployment with its own name."
  }

  assert {
    condition = alltrue([
      for hpa in kubernetes_horizontal_pod_autoscaler_v2.app :
      hpa.spec[0].metric[0].resource[0].name == "cpu" && hpa.spec[0].metric[0].resource[0].target[0].type == "Utilization"
    ])
    error_message = "Scaling must be based on CPU utilization."
  }

  assert {
    condition = alltrue([
      for deployment in [kubernetes_deployment_v1.backend, kubernetes_deployment_v1.frontend] :
      can(deployment.spec[0].template[0].spec[0].container[0].resources[0].requests["cpu"])
    ])
    error_message = "CPU utilization is computed against the CPU request, so every scaled container needs one."
  }
}

run "proxy_reuses_backend_connections" {
  command = plan

  assert {
    condition = (
      strcontains(kubernetes_config_map_v1.frontend_proxy.data["default.conf"], "keepalive_requests 100;") &&
      length(regexall("proxy_pass http://backend;", kubernetes_config_map_v1.frontend_proxy.data["default.conf"])) == 2
    )
    error_message = "Both proxied routes must use the keepalive upstream, or nginx runs out of ports under load."
  }
}

run "limits_are_configurable" {
  command = plan

  variables {
    autoscaling = {
      backend  = { min_replicas = 2, max_replicas = 3, cpu_utilization = 70 }
      frontend = { min_replicas = 1, max_replicas = 2, cpu_utilization = 80 }
    }
  }

  assert {
    condition = (
      kubernetes_horizontal_pod_autoscaler_v2.app["backend"].spec[0].min_replicas == 2 &&
      kubernetes_horizontal_pod_autoscaler_v2.app["backend"].spec[0].max_replicas == 3 &&
      kubernetes_horizontal_pod_autoscaler_v2.app["backend"].spec[0].metric[0].resource[0].target[0].average_utilization == 70
    )
    error_message = "The autoscaling variable must drive the HPA."
  }
}

run "rejects_inverted_limits" {
  command = plan

  variables {
    autoscaling = {
      backend  = { min_replicas = 4, max_replicas = 2, cpu_utilization = 60 }
      frontend = { min_replicas = 1, max_replicas = 2, cpu_utilization = 60 }
    }
  }

  expect_failures = [var.autoscaling]
}
