resource "kubernetes_config_map_v1" "mosquitto" {
  metadata {
    name      = "mosquitto-config"
    namespace = kubernetes_namespace_v1.qatu.metadata[0].name
    labels    = local.common_labels
  }

  # Lab broker: reachable only inside the cluster (ClusterIP), no authentication.
  data = {
    "mosquitto.conf" = <<-EOT
      listener 1883
      protocol mqtt
      listener 9001
      protocol websockets
      allow_anonymous true
      persistence false
    EOT
  }
}

resource "kubernetes_service_v1" "mosquitto" {
  metadata {
    name      = "mosquitto"
    namespace = kubernetes_namespace_v1.qatu.metadata[0].name
    labels    = merge(local.common_labels, { app = "mosquitto" })
  }

  spec {
    type     = "ClusterIP"
    selector = { app = "mosquitto" }

    port {
      name        = "mqtt"
      port        = 1883
      target_port = 1883
    }
    port {
      name        = "websocket"
      port        = 9001
      target_port = 9001
    }
  }
}

resource "kubernetes_deployment_v1" "mosquitto" {
  metadata {
    name      = "mosquitto"
    namespace = kubernetes_namespace_v1.qatu.metadata[0].name
    labels    = merge(local.common_labels, { app = "mosquitto" })
  }

  spec {
    replicas = 1

    selector {
      match_labels = { app = "mosquitto" }
    }

    template {
      metadata {
        labels = merge(local.common_labels, { app = "mosquitto" })
        annotations = {
          "qatu/config-checksum" = sha256(kubernetes_config_map_v1.mosquitto.data["mosquitto.conf"])
        }
      }

      spec {
        container {
          name  = "mosquitto"
          image = var.mosquitto_image

          port {
            container_port = 1883
          }
          port {
            container_port = 9001
          }

          readiness_probe {
            tcp_socket {
              port = 1883
            }
            initial_delay_seconds = 3
            period_seconds        = 10
          }

          resources {
            requests = { cpu = "10m", memory = "16Mi" }
            limits   = { memory = "64Mi" }
          }

          volume_mount {
            name       = "config"
            mount_path = "/mosquitto/config/mosquitto.conf"
            sub_path   = "mosquitto.conf"
            read_only  = true
          }
        }

        volume {
          name = "config"
          config_map {
            name = kubernetes_config_map_v1.mosquitto.metadata[0].name
          }
        }
      }
    }
  }

  timeouts {
    create = var.rollout_timeout
    update = var.rollout_timeout
  }
}
