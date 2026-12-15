locals {
  # Environment of the metrics listener and the trace exporter; empty unless
  # var.observability.enabled, so the default plan is unchanged.
  backend_observability_env = var.observability.enabled ? {
    OBSERVABILITY_METRICS_PORT  = tostring(var.observability.metrics_port)
    OTEL_EXPORTER_OTLP_ENDPOINT = var.observability.otlp_endpoint
  } : {}
}

resource "kubernetes_persistent_volume_claim_v1" "backend_uploads" {
  metadata {
    name      = "backend-uploads"
    namespace = kubernetes_namespace_v1.qatu.metadata[0].name
    labels    = local.common_labels
  }

  spec {
    access_modes = ["ReadWriteOnce"]
    resources {
      requests = {
        storage = var.uploads_storage
      }
    }
  }

  wait_until_bound = false
}

resource "kubernetes_service_v1" "backend" {
  metadata {
    name      = "backend"
    namespace = kubernetes_namespace_v1.qatu.metadata[0].name
    labels    = merge(local.common_labels, { app = "backend" })
  }

  spec {
    type     = "NodePort"
    selector = { app = "backend" }

    port {
      name        = "http"
      port        = var.backend_port
      target_port = var.backend_port
      node_port   = var.backend_node_port
    }
  }
}

# Headless: DNS returns the address of every ready backend pod, so Prometheus
# scrapes each pod the HPA adds instead of one load-balanced address.
resource "kubernetes_service_v1" "backend_metrics" {
  count = var.observability.enabled ? 1 : 0

  metadata {
    name      = "backend-metrics"
    namespace = kubernetes_namespace_v1.qatu.metadata[0].name
    labels    = merge(local.common_labels, { app = "backend-metrics" })
  }

  spec {
    cluster_ip = "None"
    selector   = { app = "backend" }

    port {
      name        = "metrics"
      port        = var.observability.metrics_port
      target_port = "metrics"
    }
  }

  lifecycle {
    precondition {
      condition     = var.observability.metrics_port != var.backend_port
      error_message = "observability.metrics_port must differ from backend_port."
    }
  }
}

resource "kubernetes_deployment_v1" "backend" {
  metadata {
    name      = "backend"
    namespace = kubernetes_namespace_v1.qatu.metadata[0].name
    labels    = merge(local.common_labels, { app = "backend" })
  }

  spec {
    # No `replicas`: the HPA in autoscaling.tf owns the replica count.

    # ReadWriteOnce uploads volume: the old pod must stop before the new one starts.
    strategy {
      type = "Recreate"
    }

    selector {
      match_labels = { app = "backend" }
    }

    template {
      metadata {
        labels = merge(local.common_labels, {
          app       = "backend"
          image-tag = var.backend_image_tag
        })
      }

      spec {
        image_pull_secrets {
          name = kubernetes_secret_v1.registry.metadata[0].name
        }

        # Avoids the crash loop seen when the backend starts before PostgreSQL.
        init_container {
          name    = "wait-for-db"
          image   = var.postgres_image
          command = ["sh", "-c", "until pg_isready -h db -p 5432 -U ${var.db_user}; do echo waiting for db; sleep 2; done"]
        }

        container {
          name              = "backend"
          image             = local.backend_image_ref
          image_pull_policy = "IfNotPresent"

          port {
            container_port = var.backend_port
          }
          dynamic "port" {
            for_each = var.observability.enabled ? [var.observability.metrics_port] : []
            content {
              name           = "metrics"
              container_port = port.value
            }
          }

          env {
            name  = "NODE_ENV"
            value = "production"
          }
          env {
            name  = "PORT"
            value = tostring(var.backend_port)
          }
          env {
            name  = "DB_HOST"
            value = kubernetes_service_v1.db.metadata[0].name
          }
          env {
            name  = "DB_PORT"
            value = "5432"
          }
          env {
            name  = "DB_NAME"
            value = var.db_name
          }
          env {
            name  = "DB_USER"
            value = var.db_user
          }
          env {
            name = "DB_PASSWORD"
            value_from {
              secret_key_ref {
                name = kubernetes_secret_v1.db_credentials.metadata[0].name
                key  = "password"
              }
            }
          }
          env {
            name  = "MQTT_BROKER_URL"
            value = "mqtt://${kubernetes_service_v1.mosquitto.metadata[0].name}:1883"
          }
          dynamic "env" {
            for_each = local.backend_observability_env
            content {
              name  = env.key
              value = env.value
            }
          }

          readiness_probe {
            http_get {
              path = "/"
              port = var.backend_port
            }
            initial_delay_seconds = 5
            period_seconds        = 5
          }

          liveness_probe {
            http_get {
              path = "/"
              port = var.backend_port
            }
            initial_delay_seconds = 30
            period_seconds        = 20
            failure_threshold     = 3
          }

          resources {
            requests = { cpu = "100m", memory = "128Mi" }
            limits   = { memory = "512Mi" }
          }

          volume_mount {
            name       = "uploads"
            mount_path = "/app/uploads"
          }
          volume_mount {
            name       = "firebase"
            mount_path = "/app/firebase-admin-sdk.json"
            sub_path   = "firebase-admin-sdk.json"
            read_only  = true
          }
        }

        volume {
          name = "uploads"
          persistent_volume_claim {
            claim_name = kubernetes_persistent_volume_claim_v1.backend_uploads.metadata[0].name
          }
        }
        volume {
          name = "firebase"
          secret {
            secret_name = kubernetes_secret_v1.firebase_admin.metadata[0].name
          }
        }
      }
    }
  }

  timeouts {
    create = var.rollout_timeout
    update = var.rollout_timeout
  }

  depends_on = [kubernetes_deployment_v1.db, kubernetes_deployment_v1.mosquitto]
}
