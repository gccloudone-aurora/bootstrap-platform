locals {
  bootstrap_chart = "${path.module}/charts/argocd-bootstrap"
  bootstrap_chart_revision = sha256(jsonencode([
    for path in sort(fileset(local.bootstrap_chart, "**")) :
    filesha256("${local.bootstrap_chart}/${path}")
  ]))
}

resource "helm_release" "argocd_crds" {
  name        = "argocd-crds"
  chart       = local.bootstrap_chart
  namespace   = kubernetes_namespace_v1.platform_management_system.metadata[0].name
  atomic      = true
  timeout     = 900
  max_history = 2

  values = [yamlencode({
    phase         = "readiness"
    chartRevision = local.bootstrap_chart_revision
    readiness = {
      image = var.crd_wait_image
    }
  })]

  depends_on = [helm_release.argocd_instance]
}

resource "helm_release" "argocd_bootstrap" {
  name        = "argocd-bootstrap"
  chart       = local.bootstrap_chart
  namespace   = kubernetes_namespace_v1.platform_management_system.metadata[0].name
  atomic      = true
  timeout     = 600
  max_history = 2

  values = [yamlencode({
    phase         = "resources"
    chartRevision = local.bootstrap_chart_revision
    automation = {
      enabled = var.application_auto_sync
    }
    permissions = {
      sourceRepos = coalesce(var.project_permissions.source_repositories, [
        var.git_url,
        var.platform_chart_repository,
      ])
      destinations             = var.project_permissions.destinations
      clusterResourceWhitelist = var.project_permissions.cluster_resources
    }
    platformChart = {
      repository = var.platform_chart_repository
    }
    applications = [for app in var.additional_applications : {
      name      = app.name
      repoURL   = app.repo_url
      path      = app.path
      revision  = app.revision
      project   = app.project
      namespace = app.namespace
    }]
    git = {
      url    = var.git_url
      branch = var.git_branch
      path   = var.git_path
    }
  })]

  depends_on = [
    helm_release.argocd_crds,
    kubernetes_secret_v1.cluster_bootstrap,
    kubernetes_secret_v1.project_aurora_mgmt,
    kubernetes_secret_v1.project_aurora_mgmt_repo_creds,
    kubernetes_secret_v1.platform_chart_repository,
  ]
}
