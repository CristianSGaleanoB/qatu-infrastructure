resource "kubernetes_namespace_v1" "observability" {
  metadata {
    name = local.namespace
    labels = {
      "app.kubernetes.io/part-of"          = "qatu-observability"
      "pod-security.kubernetes.io/enforce" = "baseline"
    }
  }
}

resource "kubernetes_config_map_v1" "component" {
  for_each = local.components

  metadata {
    name      = each.key
    namespace = kubernetes_namespace_v1.observability.metadata[0].name
    labels    = local.labels[each.key]
  }

  data = each.value.config
}

resource "kubernetes_config_map_v1" "frontend_otlp" {
  metadata {
    name      = "qatu-observability-proxy"
    namespace = var.qatu_namespace
  }

  data = {
    "otlp.conf"    = templatefile("${local.config_dir}/frontend-otlp.conf.tftpl", { otlp_endpoint = local.otlp_endpoint })
    "runtime.json" = jsonencode({ tracingEnabled = true })
  }
}

resource "kubernetes_deployment_v1" "component" {
  for_each = local.components

  metadata {
    name      = each.key
    namespace = kubernetes_namespace_v1.observability.metadata[0].name
    labels    = local.labels[each.key]
  }

  spec {
    replicas = 1

    strategy {
      # Avoid duplicate scrapes or concurrent writers on config rollouts.
      type = "Recreate"
    }

    selector {
      match_labels = local.labels[each.key]
    }

    template {
      metadata {
        labels = local.labels[each.key]
        annotations = {
          "qatu/config-sha256" = sha256(jsonencode(each.value.config))
        }
      }

      spec {
        service_account_name            = each.key == "alloy" ? kubernetes_service_account_v1.alloy.metadata[0].name : null
        automount_service_account_token = each.key == "alloy"

        security_context {
          fs_group = 10001
          seccomp_profile {
            type = "RuntimeDefault"
          }
        }

        container {
          name    = each.key
          image   = each.value.image
          args    = try(each.value.args, null)
          command = try(each.value.command, null)

          security_context {
            allow_privilege_escalation = false
            capabilities {
              drop = ["ALL"]
            }
          }

          dynamic "port" {
            for_each = local.service_ports[each.key]
            content {
              name           = port.key
              container_port = port.value
            }
          }

          dynamic "env" {
            for_each = try(each.value.env, {})
            content {
              name  = env.key
              value = env.value
            }
          }

          resources {
            requests = {
              cpu    = "25m"
              memory = "32Mi"
            }
            limits = {
              memory = each.value.memory
            }
          }

          dynamic "readiness_probe" {
            for_each = try(each.value.ready, null) == null ? [] : [each.value.ready]
            content {
              http_get {
                path = readiness_probe.value
                port = try(each.value.probe, each.value.http_port)
              }
              period_seconds  = 5
              timeout_seconds = 2
            }
          }

          dynamic "volume_mount" {
            for_each = try(each.value.mounts, {})
            content {
              name       = "config"
              mount_path = volume_mount.value
              sub_path   = volume_mount.key
              read_only  = true
            }
          }

          dynamic "volume_mount" {
            for_each = try(each.value.mounts, null) == null ? ["/etc/qatu"] : []
            content {
              name       = "config"
              mount_path = volume_mount.value
              read_only  = true
            }
          }

          dynamic "volume_mount" {
            for_each = try(each.value.storage, null) == null ? [] : [each.value.storage]
            content {
              name       = "data"
              mount_path = volume_mount.value
            }
          }
        }

        volume {
          name = "config"
          config_map {
            name = kubernetes_config_map_v1.component[each.key].metadata[0].name
          }
        }

        dynamic "volume" {
          for_each = try(each.value.storage, null) == null ? [] : ["data"]
          content {
            name = volume.value
            empty_dir {
              size_limit = "1Gi"
            }
          }
        }
      }
    }
  }

  # A fresh Grafana runs its database migrations before reporting ready,
  # which can exceed the provider's 10-minute default on a slow lab disk.
  timeouts {
    create = "20m"
    update = "20m"
  }
}

resource "kubernetes_service_v1" "component" {
  for_each = { for name, ports in local.service_ports : name => ports if length(ports) > 0 }

  metadata {
    name      = each.key
    namespace = kubernetes_namespace_v1.observability.metadata[0].name
    labels    = local.labels[each.key]
  }

  spec {
    type     = "ClusterIP"
    selector = local.labels[each.key]

    dynamic "port" {
      for_each = each.value
      content {
        name        = port.key
        port        = port.value
        target_port = port.key
      }
    }
  }
}
