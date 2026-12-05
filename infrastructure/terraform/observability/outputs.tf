output "observability_namespace" {
  description = "Namespace containing the local observability workloads."
  value       = local.namespace
}

output "otlp_http_endpoint" {
  description = "In-cluster OTLP HTTP base endpoint for application SDKs; SDKs append /v1/traces."
  value       = local.otlp_endpoint
}

output "browser_trace_path" {
  description = "Same-origin URL enabled by the optional local application overlay."
  value       = "/otel/v1/traces"
}

output "service_endpoints" {
  description = "ClusterIP HTTP endpoints (not reachable from outside Kubernetes without port forwarding)."
  value = {
    for name, ports in local.service_ports : name => "http://${name}.${local.dns_suffix}:${ports.http}"
    if contains(keys(ports), "http")
  }
}

output "backend_metrics_target" {
  description = "Prometheus target for the instrumented backend."
  value       = "http://${local.backend_target}/metrics"
}
