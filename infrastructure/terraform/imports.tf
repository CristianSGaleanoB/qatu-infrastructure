# One-time adoption of the qatu namespace that was created with kubectl
# (k8s/deploy-local.sh). Terraform takes ownership of the existing objects
# instead of deleting and recreating them. Remove this file after the first
# successful apply; the imports are then recorded in the state.

import {
  to = kubernetes_namespace_v1.qatu
  id = "qatu"
}

import {
  to = kubernetes_secret_v1.db_credentials
  id = "qatu/db-credentials"
}

import {
  to = kubernetes_secret_v1.firebase_admin
  id = "qatu/firebase-admin"
}

import {
  to = kubernetes_config_map_v1.db_init
  id = "qatu/db-init"
}

import {
  to = kubernetes_config_map_v1.mosquitto
  id = "qatu/mosquitto-config"
}

import {
  to = kubernetes_config_map_v1.frontend_proxy
  id = "qatu/frontend-proxy"
}

import {
  to = kubernetes_persistent_volume_claim_v1.postgres_data
  id = "qatu/postgres-data"
}

import {
  to = kubernetes_persistent_volume_claim_v1.backend_uploads
  id = "qatu/backend-uploads"
}

import {
  to = kubernetes_service_v1.db
  id = "qatu/db"
}

import {
  to = kubernetes_service_v1.mosquitto
  id = "qatu/mosquitto"
}

import {
  to = kubernetes_service_v1.backend
  id = "qatu/backend"
}

import {
  to = kubernetes_service_v1.frontend
  id = "qatu/frontend"
}

import {
  to = kubernetes_deployment_v1.db
  id = "qatu/db"
}

import {
  to = kubernetes_deployment_v1.mosquitto
  id = "qatu/mosquitto"
}

import {
  to = kubernetes_deployment_v1.backend
  id = "qatu/backend"
}

import {
  to = kubernetes_deployment_v1.frontend
  id = "qatu/frontend"
}
