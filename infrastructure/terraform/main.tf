locals {
  backend_image_ref  = "${var.backend_image}:${var.backend_image_tag}"
  frontend_image_ref = "${var.frontend_image}:${var.frontend_image_tag}"

  common_labels = {
    "app.kubernetes.io/part-of"    = "qatu"
    "app.kubernetes.io/managed-by" = "terraform"
    "qatu/environment"             = var.environment
  }
}

resource "kubernetes_namespace_v1" "qatu" {
  metadata {
    name   = var.namespace
    labels = local.common_labels
  }
}

# Pull secret for the private GitLab Container Registry. The pipeline fills it
# with the job token of the deploy job, so no long-lived credential is stored.
resource "kubernetes_secret_v1" "registry" {
  metadata {
    name      = "gitlab-registry"
    namespace = kubernetes_namespace_v1.qatu.metadata[0].name
    labels    = local.common_labels
  }

  type = "kubernetes.io/dockerconfigjson"

  data = {
    ".dockerconfigjson" = jsonencode({
      auths = {
        (var.registry_server) = {
          username = var.registry_username
          password = var.registry_password
          auth     = base64encode("${var.registry_username}:${var.registry_password}")
        }
      }
    })
  }
}

# The database password is generated once and kept in the remote state only.
resource "random_password" "db" {
  length  = 32
  special = false
}

resource "kubernetes_secret_v1" "db_credentials" {
  metadata {
    name      = "db-credentials"
    namespace = kubernetes_namespace_v1.qatu.metadata[0].name
    labels    = local.common_labels
  }

  data = {
    password = random_password.db.result
  }
}

resource "kubernetes_secret_v1" "firebase_admin" {
  metadata {
    name      = "firebase-admin"
    namespace = kubernetes_namespace_v1.qatu.metadata[0].name
    labels    = local.common_labels
  }

  data = {
    "firebase-admin-sdk.json" = var.firebase_admin_json
  }
}
