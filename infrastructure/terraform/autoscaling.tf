# Horizontal autoscaling for the stateless tiers. PostgreSQL and Mosquitto stay
# at one replica because they keep state in a single volume or in memory.
#
# The HPA is the only owner of the replica count: the Deployments do not set
# `replicas`, so a later `terraform apply` does not undo a scaling decision.
resource "kubernetes_horizontal_pod_autoscaler_v2" "app" {
  for_each = var.autoscaling

  metadata {
    name      = each.key
    namespace = kubernetes_namespace_v1.qatu.metadata[0].name
    labels    = merge(local.common_labels, { app = each.key })
  }

  spec {
    min_replicas = each.value.min_replicas
    max_replicas = each.value.max_replicas

    scale_target_ref {
      api_version = "apps/v1"
      kind        = "Deployment"
      name        = each.key
    }

    metric {
      type = "Resource"
      resource {
        name = "cpu"
        target {
          type                = "Utilization"
          average_utilization = each.value.cpu_utilization
        }
      }
    }

    behavior {
      # React to a spike at once, but add at most two pods every 15 seconds.
      scale_up {
        stabilization_window_seconds = 0
        select_policy                = "Max"
        policy {
          type           = "Pods"
          value          = 2
          period_seconds = 15
        }
      }

      # Wait for a sustained drop and remove one pod at a time to avoid flapping.
      scale_down {
        stabilization_window_seconds = 60
        select_policy                = "Max"
        policy {
          type           = "Pods"
          value          = 1
          period_seconds = 15
        }
      }
    }
  }

  depends_on = [kubernetes_deployment_v1.backend, kubernetes_deployment_v1.frontend]
}
