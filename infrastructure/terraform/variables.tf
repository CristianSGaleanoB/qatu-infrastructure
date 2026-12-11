variable "kubeconfig_path" {
  description = "Kubeconfig used to reach the MicroK8s API server."
  type        = string
  default     = "~/.kube/config"
}

variable "kube_context" {
  description = "Kubeconfig context. Null uses the current context."
  type        = string
  default     = null
}

variable "namespace" {
  description = "Namespace that holds every Qatu resource."
  type        = string
  default     = "qatu"
}

variable "environment" {
  description = "Environment label applied to every resource."
  type        = string
  default     = "lab"
}

# --- Images -----------------------------------------------------------------

variable "registry_server" {
  description = "Container registry that hosts the application images."
  type        = string
  default     = "registry.gitlab.com"
}

variable "backend_image" {
  description = "Backend image repository, without tag."
  type        = string
  default     = "registry.gitlab.com/jala-university1/cohort-3/es.cssa-366.ga.t2.26.m3/sb/falco/backend"
}

variable "backend_image_tag" {
  description = "Backend image tag published by the backend CI pipeline."
  type        = string

  validation {
    condition     = can(regex("^[A-Za-z0-9_][A-Za-z0-9_.-]{0,127}$", var.backend_image_tag))
    error_message = "backend_image_tag must be a valid OCI tag."
  }
}

variable "frontend_image" {
  description = "Frontend image repository, without tag."
  type        = string
  default     = "registry.gitlab.com/jala-university1/cohort-3/es.cssa-366.ga.t2.26.m3/sb/falco/frontend"
}

variable "frontend_image_tag" {
  description = "Frontend image tag published by the frontend CI pipeline."
  type        = string

  validation {
    condition     = can(regex("^[A-Za-z0-9_][A-Za-z0-9_.-]{0,127}$", var.frontend_image_tag))
    error_message = "frontend_image_tag must be a valid OCI tag."
  }
}

variable "mosquitto_image" {
  description = "MQTT broker image."
  type        = string
  default     = "eclipse-mosquitto:2"
}

variable "postgres_image" {
  description = "PostgreSQL image."
  type        = string
  default     = "postgres:16-alpine"
}

# --- Registry credentials ---------------------------------------------------

variable "registry_username" {
  description = "Registry user the cluster uses to pull images (gitlab-ci-token in the pipeline)."
  type        = string
  sensitive   = true
}

variable "registry_password" {
  description = "Registry password; the pipeline passes the short-lived CI_JOB_TOKEN of the deploy job."
  type        = string
  sensitive   = true
}

# --- Ports and sizing -------------------------------------------------------

variable "backend_port" {
  description = "Port the backend container listens on."
  type        = number
  default     = 3000
}

variable "backend_node_port" {
  description = "NodePort that exposes the backend API."
  type        = number
  default     = 30300

  validation {
    condition     = var.backend_node_port >= 30000 && var.backend_node_port <= 32767
    error_message = "NodePorts must be in the 30000-32767 range."
  }
}

variable "frontend_node_port" {
  description = "NodePort that exposes the frontend."
  type        = number
  default     = 30080

  validation {
    condition     = var.frontend_node_port >= 30000 && var.frontend_node_port <= 32767
    error_message = "NodePorts must be in the 30000-32767 range."
  }
}

variable "autoscaling" {
  description = <<-EOT
    HPA limits and average CPU target (percent of the CPU request) per service.
    The backend pods share the ReadWriteOnce uploads volume, which works while
    they run on one node; a multi-node cluster needs a ReadWriteMany volume.
  EOT
  type = object({
    backend  = object({ min_replicas = number, max_replicas = number, cpu_utilization = number })
    frontend = object({ min_replicas = number, max_replicas = number, cpu_utilization = number })
  })
  default = {
    backend  = { min_replicas = 1, max_replicas = 5, cpu_utilization = 60 }
    frontend = { min_replicas = 1, max_replicas = 4, cpu_utilization = 60 }
  }

  validation {
    condition = alltrue([
      for limits in values(var.autoscaling) :
      limits.min_replicas >= 1 && limits.max_replicas >= limits.min_replicas && limits.cpu_utilization > 0
    ])
    error_message = "Each service needs min_replicas >= 1, max_replicas >= min_replicas and a positive cpu_utilization."
  }
}

variable "postgres_storage" {
  description = "Size of the PostgreSQL volume."
  type        = string
  default     = "2Gi"
}

variable "uploads_storage" {
  description = "Size of the backend uploads volume."
  type        = string
  default     = "1Gi"
}

# --- Application configuration ----------------------------------------------

variable "db_name" {
  description = "PostgreSQL database name."
  type        = string
  default     = "qatu"
}

variable "db_user" {
  description = "PostgreSQL user."
  type        = string
  default     = "qatu"
}

variable "firebase_admin_json" {
  description = "Firebase Admin service account JSON mounted into the backend."
  type        = string
  sensitive   = true
}

variable "rollout_timeout" {
  description = "Maximum time Terraform waits for each Deployment to become available."
  type        = string
  default     = "5m"
}
