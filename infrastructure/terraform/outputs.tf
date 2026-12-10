data "kubernetes_nodes" "cluster" {}

locals {
  node_ip = one([
    for address in data.kubernetes_nodes.cluster.nodes[0].status[0].addresses :
    address.address if address.type == "InternalIP"
  ])
}

output "namespace" {
  description = "Namespace that holds the Qatu deployment."
  value       = kubernetes_namespace_v1.qatu.metadata[0].name
}

output "node_ip" {
  description = "InternalIP of the MicroK8s node, used to reach the NodePorts."
  value       = local.node_ip
}

output "backend_image" {
  description = "Backend image reference deployed by this apply."
  value       = local.backend_image_ref
}

output "backend_image_tag" {
  description = "Backend image tag deployed by this apply."
  value       = var.backend_image_tag
}

output "frontend_image" {
  description = "Frontend image reference deployed by this apply."
  value       = local.frontend_image_ref
}

output "frontend_image_tag" {
  description = "Frontend image tag deployed by this apply."
  value       = var.frontend_image_tag
}

output "frontend_url" {
  description = "Frontend endpoint (NodePort)."
  value       = "http://${local.node_ip}:${var.frontend_node_port}"
}

output "backend_url" {
  description = "Backend API endpoint (NodePort)."
  value       = "http://${local.node_ip}:${var.backend_node_port}"
}

output "api_via_frontend_url" {
  description = "Public backend API route (reads PostgreSQL) reached through the frontend nginx proxy."
  value       = "http://${local.node_ip}:${var.frontend_node_port}/api/categories"
}

output "services" {
  description = "Exposure of every Service: type, ClusterIP and NodePort."
  value = {
    for svc in [
      kubernetes_service_v1.frontend,
      kubernetes_service_v1.backend,
      kubernetes_service_v1.db,
      kubernetes_service_v1.mosquitto,
      ] : svc.metadata[0].name => {
      type       = svc.spec[0].type
      cluster_ip = svc.spec[0].cluster_ip
      ports      = [for p in svc.spec[0].port : { port = p.port, node_port = p.node_port }]
    }
  }
}

output "autoscaling" {
  description = "HPA limits applied to each service, used by the verify job."
  value       = var.autoscaling
}

output "deployments" {
  description = "Deployments managed by Terraform, used by the verify job."
  value = [
    kubernetes_deployment_v1.db.metadata[0].name,
    kubernetes_deployment_v1.mosquitto.metadata[0].name,
    kubernetes_deployment_v1.backend.metadata[0].name,
    kubernetes_deployment_v1.frontend.metadata[0].name,
  ]
}
