locals {
  loopback_api_pattern = "^https://(?:127[.]0[.]0[.]1|localhost):[0-9]{1,5}$"
  kubeconfig           = sensitive(try(yamldecode(file(var.kubeconfig_path)), null))

  namespace      = "observability"
  config_dir     = "${path.module}/config"
  dns_suffix     = "${local.namespace}.svc.cluster.local"
  otlp_endpoint  = "http://otel-collector.${local.dns_suffix}:4318"
  backend_target = coalesce(var.backend_metrics_address, "backend-metrics.${var.qatu_namespace}.svc.cluster.local:9464")
  # The variable validation guarantees host:port. Prometheus resolves the host
  # through DNS, so a headless Service gives one target per backend pod.
  backend_host = regex("^(.+):[0-9]+$", local.backend_target)[0]
  backend_port = tonumber(regex("^.+:([0-9]+)$", local.backend_target)[0])

  # The memory limit also counts the cached pages of the executable. Below the size
  # of a large binary (Grafana and its plugins, Alloy, the Collector) the kernel
  # evicts and reads them again without end, which saturates a slow disk.
  components = {
    prometheus = {
      image     = "prom/prometheus:v3.15.1"
      args      = ["--config.file=/etc/qatu/prometheus.yaml", "--storage.tsdb.path=/data", "--storage.tsdb.retention.time=24h", "--storage.tsdb.retention.size=512MB"]
      http_port = 9090
      storage   = "/data"
      ready     = "/-/ready"
      memory    = "512Mi"
      config = {
        "prometheus.yaml" = templatefile("${local.config_dir}/prometheus.yaml.tftpl", { backend_host = local.backend_host, backend_port = local.backend_port })
        "alerts.yaml"     = file("${local.config_dir}/alerts.yaml")
      }
    }
    alertmanager = {
      image     = "prom/alertmanager:v0.30.1"
      args      = ["--config.file=/etc/qatu/alertmanager.yaml", "--storage.path=/data", "--cluster.listen-address="]
      http_port = 9093
      storage   = "/data"
      ready     = "/-/ready"
      memory    = "128Mi"
      config    = { "alertmanager.yaml" = file("${local.config_dir}/alertmanager.yaml") }
    }
    alert-webhook = {
      image     = "python:3.13-alpine"
      command   = ["python", "-u", "/etc/qatu/webhook.py"]
      http_port = 8080
      ready     = "/healthz"
      memory    = "64Mi"
      config    = { "webhook.py" = file("${local.config_dir}/webhook.py") }
    }
    grafana = {
      image     = "grafana/grafana:13.3.2"
      http_port = 3000
      storage   = "/var/lib/grafana"
      ready     = "/api/health"
      memory    = "1536Mi"
      mounts = {
        "datasources.yaml" = "/etc/grafana/provisioning/datasources/qatu.yaml"
        "dashboards.yaml"  = "/etc/grafana/provisioning/dashboards/qatu.yaml"
        "dashboard.json"   = "/etc/qatu/dashboards/qatu.json"
      }
      env = {
        GF_AUTH_ANONYMOUS_ENABLED                  = "true"
        GF_AUTH_ANONYMOUS_ORG_ROLE                 = "Viewer"
        GF_AUTH_BASIC_ENABLED                      = "false"
        GF_AUTH_DISABLE_LOGIN_FORM                 = "true"
        GF_SECURITY_DISABLE_INITIAL_ADMIN_CREATION = "true"
        GF_ANALYTICS_REPORTING_ENABLED             = "false"
        GF_ANALYTICS_CHECK_FOR_UPDATES             = "false"
        # Anonymous viewers need Explore to inspect Loki logs and Tempo traces.
        GF_USERS_VIEWERS_CAN_EDIT = "true"
      }
      config = {
        "datasources.yaml" = file("${local.config_dir}/grafana-datasources.yaml")
        "dashboards.yaml"  = file("${local.config_dir}/grafana-dashboards.yaml")
        "dashboard.json"   = file("${local.config_dir}/qatu-dashboard.json")
      }
    }
    loki = {
      image     = "grafana/loki:3.7.11"
      args      = ["-config.file=/etc/qatu/loki.yaml"]
      http_port = 3100
      storage   = "/data"
      ready     = "/ready"
      memory    = "512Mi"
      config    = { "loki.yaml" = file("${local.config_dir}/loki.yaml") }
    }
    alloy = {
      image   = "grafana/alloy:v1.22.0"
      args    = ["run", "--server.http.listen-addr=0.0.0.0:12345", "--storage.path=/data", "/etc/qatu/config.alloy"]
      probe   = 12345
      ready   = "/-/ready"
      storage = "/data"
      memory  = "512Mi"
      config = {
        "config.alloy" = templatefile("${local.config_dir}/config.alloy.tftpl", { qatu_namespace = var.qatu_namespace })
      }
    }
    tempo = {
      image     = "grafana/tempo:2.10.10"
      args      = ["-config.file=/etc/qatu/tempo.yaml"]
      http_port = 3200
      otlp_port = 4317
      storage   = "/data"
      ready     = "/ready"
      memory    = "512Mi"
      config    = { "tempo.yaml" = file("${local.config_dir}/tempo.yaml") }
    }
    otel-collector = {
      image     = "otel/opentelemetry-collector-contrib:0.160.0"
      args      = ["--config=/etc/qatu/otel-collector.yaml"]
      otlp_port = 4318
      probe     = 13133
      ready     = "/"
      memory    = "512Mi"
      config    = { "otel-collector.yaml" = file("${local.config_dir}/otel-collector.yaml") }
    }
  }

  labels = {
    for name in keys(local.components) : name => {
      "app.kubernetes.io/name"    = name
      "app.kubernetes.io/part-of" = "qatu-observability"
    }
  }
  service_ports = {
    for name, component in local.components : name => merge(
      try(component.http_port, null) == null ? {} : { http = component.http_port },
      try(component.otlp_port, null) == null ? {} : { otlp = component.otlp_port }
    )
  }
}
