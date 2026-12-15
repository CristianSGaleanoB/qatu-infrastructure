resource "kubernetes_config_map_v1" "frontend_proxy" {
  metadata {
    name      = "frontend-proxy"
    namespace = kubernetes_namespace_v1.qatu.metadata[0].name
    labels    = local.common_labels
  }

  # nginx serves the SPA and forwards API and upload requests to the backend
  # Service, so the browser only needs the frontend NodePort. Connections to the
  # backend are reused: one per request exhausts the pod's ports under load and
  # nginx answers 502. They are recycled every 100 requests to reach the pods the
  # HPA adds, and expire before the 5 s idle timeout of the Node.js server.
  #
  # With observability enabled the browser also gets its tracing flag and a
  # same-origin route to the collector (same limits as
  # observability/config/frontend-otlp.conf.tftpl). The collector is resolved
  # through the cluster DNS for every request, so nginx starts, and the shop
  # works, before the observability stack exists. The directive sits right
  # after a closing brace so the disabled output stays byte-identical.
  data = {
    "default.conf" = <<-EOT
      upstream backend {
        server ${kubernetes_service_v1.backend.metadata[0].name}:${var.backend_port};
        keepalive 32;
        keepalive_requests 100;
        keepalive_timeout 4s;
      }
      server {
        listen 80;
        proxy_http_version 1.1;
        proxy_set_header Connection "";
        root /usr/share/nginx/html;
        index index.html;
        location /api/ {
          proxy_pass http://backend;
          proxy_set_header Connection "";
          proxy_set_header Host $host;
          proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
        }
        location /uploads/ {
          proxy_pass http://backend;
        }%{if var.observability.enabled}
        resolver kube-dns.kube-system.svc.cluster.local valid=10s ipv6=off;
        location = /qatu-observability-config.json {
          default_type application/json;
          add_header Cache-Control "no-store" always;
          return 200 '{"tracingEnabled":true}';
        }
        location = /otel/v1/traces {
          if ($request_method != POST) { return 405; }
          client_max_body_size 512k;
          access_log off;
          proxy_connect_timeout 3s;
          proxy_read_timeout 10s;
          proxy_set_header Authorization "";
          proxy_set_header Cookie "";
          proxy_ssl_server_name on;
          set $otlp "${var.observability.otlp_endpoint}";
          proxy_pass $otlp/v1/traces;
        }%{endif}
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
    # No `replicas`: the HPA in autoscaling.tf owns the replica count.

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
            requests = { cpu = "50m", memory = "32Mi" }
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
