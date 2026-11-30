resource "kubernetes_config_map_v1" "frontend_proxy" {
  metadata {
    name      = "frontend-proxy"
    namespace = kubernetes_namespace_v1.qatu.metadata[0].name
    labels    = local.common_labels
  }

  # nginx serves the SPA and forwards API and upload requests to the backend
  # Service, so the browser only needs the frontend NodePort.
  data = {
    "default.conf" = <<-EOT
      server {
        listen 80;
        root /usr/share/nginx/html;
        index index.html;
        location /api/ {
          proxy_pass http://${kubernetes_service_v1.backend.metadata[0].name}:${var.backend_port};
          proxy_set_header Host $host;
          proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
        }
        location /uploads/ {
          proxy_pass http://${kubernetes_service_v1.backend.metadata[0].name}:${var.backend_port};
        }
        location / { try_files $uri $uri/ /index.html; }
      }
    EOT
  }
}

resource "kubernetes_service_v1" "frontend" {
  metadata {
    name      = "frontend"
    namespace = kubernetes_namespace_v1.qatu.metadata[0].name
    labels    = merge(local.common_labels, { app = "frontend" })
  }

  spec {
    type     = "NodePort"
    selector = { app = "frontend" }

    port {
      name        = "http"
      port        = 80
      target_port = 80
      node_port   = var.frontend_node_port
    }
  }
}

resource "kubernetes_deployment_v1" "frontend" {
  metadata {
    name      = "frontend"
    namespace = kubernetes_namespace_v1.qatu.metadata[0].name
    labels    = merge(local.common_labels, { app = "frontend" })
  }

  spec {
    replicas = var.frontend_replicas

    strategy {
      type = "RollingUpdate"
      rolling_update {
        max_unavailable = "0"
        max_surge       = "1"
      }
    }

    selector {
      match_labels = { app = "frontend" }
    }

    template {
      metadata {
        labels = merge(local.common_labels, {
          app       = "frontend"
          image-tag = var.frontend_image_tag
        })
        annotations = {
          "qatu/proxy-checksum" = sha256(kubernetes_config_map_v1.frontend_proxy.data["default.conf"])
        }
      }

      spec {
        image_pull_secrets {
          name = kubernetes_secret_v1.registry.metadata[0].name
        }

        container {
          name              = "frontend"
          image             = local.frontend_image_ref
          image_pull_policy = "IfNotPresent"

          port {
            container_port = 80
          }

          readiness_probe {
            http_get {
              path = "/"
              port = 80
            }
            initial_delay_seconds = 3
            period_seconds        = 5
          }

          liveness_probe {
            http_get {
              path = "/"
              port = 80
            }
            initial_delay_seconds = 15
            period_seconds        = 20
          }

          resources {
            requests = { cpu = "10m", memory = "32Mi" }
            limits   = { memory = "128Mi" }
          }

          volume_mount {
            name       = "proxy"
            mount_path = "/etc/nginx/conf.d/default.conf"
            sub_path   = "default.conf"
            read_only  = true
          }
        }

        volume {
          name = "proxy"
          config_map {
            name = kubernetes_config_map_v1.frontend_proxy.metadata[0].name
          }
        }
      }
    }
  }

  timeouts {
    create = var.rollout_timeout
    update = var.rollout_timeout
  }

  depends_on = [kubernetes_deployment_v1.backend]
}
