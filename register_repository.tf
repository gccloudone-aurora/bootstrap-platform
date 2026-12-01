# Mechanism to inject containers with sensitive information.
#
# https://registry.terraform.io/providers/hashicorp/kubernetes/latest/docs/resources/secret
#
resource "kubernetes_secret_v1" "project_aurora_mgmt" {
  metadata {
    name      = "project-aurora-mgmt"
    namespace = kubernetes_namespace_v1.platform_management_system.metadata[0].name
    labels = {
      "argocd.argoproj.io/secret-type" = "repository"
    }
  }

  type = "Opaque"

  data = {
    "type" = "git"
    "url"  = var.git_url
  }
}

# Mechanism to inject containers with sensitive information.
#
# https://registry.terraform.io/providers/hashicorp/kubernetes/latest/docs/resources/secret
#
resource "kubernetes_secret_v1" "project_aurora_mgmt_repo_creds" {
  metadata {
    name      = "project-aurora-mgmt-repo-creds"
    namespace = kubernetes_namespace_v1.platform_management_system.metadata[0].name
    labels = {
      "argocd.argoproj.io/secret-type" = "repo-creds"
    }
  }

  type = "Opaque"

  data = {
    "type"     = "git"
    "url"      = coalesce(var.git_credentials_url, var.git_url)
    "password" = var.git_token
    "username" = var.git_username
  }
}
# Argo CD Helm repository credentials for the aurora-platform chart, only when
# platform_chart_credentials is set (for example an authenticated mirror).
#
# https://registry.terraform.io/providers/hashicorp/kubernetes/latest/docs/resources/secret
#
resource "kubernetes_secret_v1" "platform_chart_repository" {
  count = var.platform_chart_credentials == null ? 0 : 1
  metadata {
    name      = "aurora-platform-chart-repository"
    namespace = kubernetes_namespace_v1.platform_management_system.metadata[0].name
    labels = {
      "argocd.argoproj.io/secret-type" = "repository"
    }
  }
  type = "Opaque"
  data = {
    "type"     = "helm"
    "name"     = "aurora-platform"
    "url"      = var.platform_chart_repository
    "username" = var.platform_chart_credentials.username
    "password" = var.platform_chart_credentials.password
  }
}
