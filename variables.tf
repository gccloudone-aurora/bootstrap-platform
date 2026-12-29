variable "k8s_provider" {
  description = "The Kubernetes platform: azure, gcp, or openstack. OpenStack disables the vault plugin until a secrets backend is configured."
  type        = string
  validation {
    condition     = contains(["azure", "gcp", "openstack"], var.k8s_provider)
    error_message = "The k8s provider must be one of 'azure', 'gcp', or 'openstack'."
  }
}

### AZURE ###
variable "client_id" {
  description = "The Workload Identity Client ID. Set if bootstrapping for Azure."
  type        = string
  default     = ""
}

### GCP ###
variable "gcp_project_id" {
  description = "The GCP project ID where the management cluster is deployed."
  type        = string
  default     = ""
}

variable "cluster_name" {
  description = "The name of the kubernetes cluster. Used for setting up the initial cluster secret for ArgoCD registration."
  type        = string
}

variable "config_context" {
  description = "The Kubernetes config context"
  type        = string
}

variable "config_path" {
  description = "Path to the kubeconfig used by the Kubernetes and Helm providers."
  type        = string
  default     = "~/.kube/config"
}

variable "crd_wait_image" {
  description = "Pinned kubectl image used by the in-cluster CRD readiness job. Use a client version compatible with the target cluster."
  type        = string
  default     = "registry.k8s.io/kubectl:v1.36.3"
}

variable "git_token" {
  description = "Token (or password) for the project Git repository."
  type        = string

  sensitive = true
}

variable "git_username" {
  description = "Username for the project Git repository."
  type        = string
}

variable "git_url" {
  description = "HTTPS URL of the project Git repository (any Git server)."
  type        = string
}

variable "git_credentials_url" {
  description = "URL prefix the Git credentials apply to (an Argo CD repo-creds template), e.g. a Git server's organization URL so other repositories there can be read. Null applies them to git_url only."
  type        = string
  default     = null
}

variable "git_branch" {
  description = "Branch of the project Git repository."
  type        = string
}

variable "git_path" {
  description = "Path of config.yaml in the project Git repository."
  type        = string
}

variable "platform_chart_repository" {
  description = "Helm repository URL for the aurora-platform chart. Override to use a mirror, e.g. a GC Secure Artifacts Helm repository, when the cluster cannot reach GitHub Pages."
  type        = string
  default     = "https://gccloudone-aurora.github.io/aurora-platform-charts"
  validation {
    condition     = can(regex("^https://", var.platform_chart_repository))
    error_message = "The platform chart repository must be an https:// URL."
  }
}

variable "platform_chart_credentials" {
  description = "Optional username and password for platform_chart_repository. When set, the repository is registered in Argo CD with these credentials."
  type = object({
    username = string
    password = string
  })
  default   = null
  sensitive = true
}

variable "application_auto_sync" {
  description = "Enable automatic self-healing sync only after reviewing generated applications. Pruning remains disabled."
  type        = bool
  default     = false
}

variable "additional_applications" {
  description = "Extra root Argo CD Applications created next to the aurora-platform ApplicationSet, e.g. an app-of-apps for workloads. Each syncs a path of a Git repository; add the repository to project_permissions.source_repositories."
  type = list(object({
    name      = string
    repo_url  = string
    path      = string
    revision  = optional(string, "main")
    project   = optional(string, "aurora-app")
    namespace = optional(string)
  }))
  default  = []
  nullable = false
  validation {
    condition     = alltrue([for app in var.additional_applications : can(regex("^[a-z0-9]([-a-z0-9]*[a-z0-9])?$", app.name))])
    error_message = "Application names must be lowercase DNS labels."
  }
}

variable "project_permissions" {
  description = "Explicit AppProject repository, destination, and cluster-resource allowlists. Null repositories use the configured Git repository and platform chart repository."
  type = object({
    source_repositories = optional(list(string))
    destinations = optional(list(object({
      server    = string
      namespace = string
      })), [
      { server = "https://kubernetes.default.svc", namespace = "*" },
      { server = "https://kubernetes.default.svc.cluster.local", namespace = "*" },
    ])
    cluster_resources = optional(list(object({
      group = string
      kind  = string
    })), [{ group = "*", kind = "*" }])
  })
  default  = {}
  nullable = false

  validation {
    condition     = length(var.project_permissions.destinations) > 0
    error_message = "At least one explicit destination must be configured."
  }
}

variable "sso" {
  description = "Optional Entra OIDC settings supported by the pinned instance chart. Leave disabled until the application and group claims are configured."
  type = object({
    enabled         = optional(bool, false)
    tenant_id       = optional(string, "")
    client_id       = optional(string, "")
    client_secret   = optional(string, "")
    admin_group     = optional(string, "")
    disable_admin   = optional(bool, false)
    access_verified = optional(bool, false)
  })
  default   = {}
  sensitive = true
  nullable  = false

  validation {
    condition = !var.sso.enabled || alltrue([
      for value in [var.sso.tenant_id, var.sso.client_id, var.sso.client_secret, var.sso.admin_group] :
      length(trimspace(value)) > 0
    ])
    error_message = "Enabling SSO requires tenant ID, client ID, client secret, and an admin group."
  }

  validation {
    condition     = !var.sso.disable_admin || (var.sso.enabled && var.sso.access_verified)
    error_message = "Disable local admin only after SSO is enabled and group access has been verified."
  }
}

variable "argocd_resources" {
  description = "Optional resource-budget overrides for controller, repo, server, redis, and applicationSet."
  type = map(object({
    requests = map(string)
    limits   = map(string)
  }))
  default = {}

  validation {
    condition = alltrue([
      for component, budget in var.argocd_resources :
      contains(["controller", "repo", "server", "redis", "applicationSet"], component) &&
      can(budget.requests.cpu) && can(budget.requests.memory) &&
      can(budget.limits.cpu) && can(budget.limits.memory)
    ])
    error_message = "Each supported component must specify CPU and memory requests and limits."
  }
}

variable "argocd_server_service_type" {
  description = "Server Service type. Configure trusted ingress and TLS before exposing it beyond port-forward access."
  type        = string
  default     = "ClusterIP"

  validation {
    condition     = contains(["ClusterIP", "NodePort", "LoadBalancer"], var.argocd_server_service_type)
    error_message = "Server service type must be ClusterIP, NodePort, or LoadBalancer."
  }
}

variable "argocd_ingress_domain" {
  description = "Hostname for the Argo CD UI, e.g. argocd.example.ca (no scheme or path). Empty (the default) creates no Ingress. When set, the instance chart creates an Ingress (class ingress-istio-controller) and a cert-manager Certificate, so cert-manager must already be installed."
  type        = string
  default     = ""
  nullable    = false
  validation {
    condition     = var.argocd_ingress_domain == "" || can(regex("^([a-z0-9]([-a-z0-9]*[a-z0-9])?\\.)+[a-z0-9]([-a-z0-9]*[a-z0-9])?$", var.argocd_ingress_domain))
    error_message = "The ingress domain must be a lowercase hostname without a scheme, port, or path, e.g. argocd.example.ca."
  }
}
variable "argocd_image_mirror" {
  description = "Pull the operator, Argo CD, Redis and AVP images from a mirror instead of quay.io, docker.io and ghcr.io, the way aurora-platform does with global.container.registry and global.container.hardened. registry is the mirror's host and path, e.g. artifacts-artefacts.devops.cloud-nuage.canada.ca/ssc-aurora-docker. With hardened false (the default) the upstream images come through the mirror; with hardened true the operator, Argo CD and Redis use the hardened (Chainguard) images at <registry>/<repository>/argocd-operator, /argocd and /redis. Null (the default) keeps the public images."
  type = object({
    registry      = string
    hardened      = optional(bool, false)
    repository    = optional(string, "ssc-spc.gc.ca")
    redis_version = optional(string)
  })
  default = null
  validation {
    condition     = var.argocd_image_mirror == null || can(regex("^[a-z0-9.-]+(:[0-9]+)?(/[a-z0-9._-]+)*$", var.argocd_image_mirror.registry))
    error_message = "registry must be a host with an optional path, without https:// or a trailing slash."
  }
}

variable "argocd_chart_versions" {
  description = "Exact operator and instance chart versions. Validate rendered values and compatibility before upgrading."
  type = object({
    operator = string
    instance = string
  })
  default = {
    operator = "0.0.14"
    instance = "0.31.0"
  }

  validation {
    condition     = alltrue([for version in values(var.argocd_chart_versions) : can(regex("^[0-9]+\\.[0-9]+\\.[0-9]+(-[0-9A-Za-z.-]+)?$", version))])
    error_message = "Chart versions must be exact versions, not version ranges."
  }
}

variable "argocd_service_monitor_enabled" {
  description = "Create ServiceMonitor resources only when Prometheus Operator and its CRDs are already installed."
  type        = bool
  default     = false
}

variable "argocd_repo_mount_sa_token" {
  description = "Mount the repo-server's service account token, which AVP's kubernetessecret backend needs (argocd-instance 0.28.0 or later)."
  type        = bool
  default     = false
}
