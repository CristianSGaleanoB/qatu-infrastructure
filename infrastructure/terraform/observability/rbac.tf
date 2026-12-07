resource "kubernetes_service_account_v1" "alloy" {
  metadata {
    name      = "alloy"
    namespace = kubernetes_namespace_v1.observability.metadata[0].name
  }
}

resource "kubernetes_role_v1" "alloy" {
  metadata {
    name      = "qatu-observability-logs"
    namespace = var.qatu_namespace
  }

  rule {
    api_groups = [""]
    resources  = ["pods"]
    verbs      = ["get", "list", "watch"]
  }

  rule {
    api_groups = [""]
    resources  = ["pods/log"]
    verbs      = ["get"]
  }
}

resource "kubernetes_role_binding_v1" "alloy" {
  metadata {
    name      = "qatu-observability-logs"
    namespace = var.qatu_namespace
  }

  role_ref {
    api_group = "rbac.authorization.k8s.io"
    kind      = "Role"
    name      = kubernetes_role_v1.alloy.metadata[0].name
  }

  subject {
    kind      = "ServiceAccount"
    name      = kubernetes_service_account_v1.alloy.metadata[0].name
    namespace = kubernetes_service_account_v1.alloy.metadata[0].namespace
  }
}
