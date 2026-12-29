mock_provider "kubernetes" {}
mock_provider "helm" {}

override_resource {
  target = kubernetes_secret_v1.argocd_registration_token
  values = {
    data = {
      token    = "test-token"
      "ca.crt" = "test-ca"
    }
  }
}

variables {
  k8s_provider   = "openstack"
  cluster_name   = "test-cluster"
  config_context = "test-context"
  git_username   = "test-user"
  git_token      = "test-token"
  git_url        = "https://github.com/example/platform.git"
  git_branch     = "main"
  git_path       = "platform/clusters/**/config.yaml"
}

run "plan_without_argocd_crds" {
  command = plan

  assert {
    condition     = yamldecode(helm_release.argocd_instance.values[0]).argocdInstance.metrics.serviceMonitor.enabled == false
    error_message = "ServiceMonitor creation must default off when monitoring CRDs are not guaranteed."
  }

  assert {
    condition     = length(kubernetes_manifest.csp_egress_to_metadata.manifest.spec.egress) == 2
    error_message = "The checkpoint metadata policy must remain unchanged on OpenStack."
  }

  assert {
    condition = (
      yamldecode(helm_release.argocd_bootstrap.values[0]).automation.enabled == false &&
      !contains(yamldecode(helm_release.argocd_bootstrap.values[0]).permissions.sourceRepos, "*") &&
      alltrue([for destination in yamldecode(helm_release.argocd_bootstrap.values[0]).permissions.destinations : destination.server != "*"])
    )
    error_message = "Defaults must restrict repository/cluster scope and automatic deployment."
  }

  assert {
    condition = (
      contains(yamldecode(file("${path.module}/manifests/allow-egress-to-apiserver-from-platform.yaml")).spec.egress[0].toEntities, "kube-apiserver") &&
      alltrue([
        for port in ["443", "6443"] :
        contains([
          for rule in yamldecode(file("${path.module}/manifests/allow-egress-to-apiserver-from-platform.yaml")).spec.egress[0].toPorts[0].ports :
          rule.port if rule.protocol == "TCP"
        ], port)
      ])
    )
    error_message = "API egress must allow both managed-cloud 443 and RKE2 6443, restricted to the kube-apiserver entity."
  }

  assert {
    condition = (
      yamldecode(helm_release.argo_operator.values[0]).operator.livenessProbe.initialDelaySeconds == 180 &&
      yamldecode(helm_release.argo_operator.values[0]).operator.livenessProbe.failureThreshold == 6 &&
      helm_release.argo_operator.timeout == 600
    )
    error_message = "The operator must have sufficient startup grace before liveness restarts it."
  }

  assert {
    condition = (
      helm_release.argocd_crds.chart == local.bootstrap_chart &&
      yamldecode(helm_release.argocd_crds.values[0]).phase == "readiness" &&
      yamldecode(helm_release.argocd_bootstrap.values[0]).phase == "resources"
    )
    error_message = "Bootstrap must use separate local Helm phases for readiness and custom resources."
  }

  assert {
    condition = yamldecode(helm_release.argocd_bootstrap.values[0]).git == {
      url    = var.git_url
      branch = var.git_branch
      path   = var.git_path
    }
    error_message = "Repository configuration must reach the bootstrap chart unchanged."
  }

  assert {
    condition     = yamldecode(helm_release.argocd_instance.values[0]).argocdInstance.argocdVaultPlugin.env.ARGOCD_ENV_AVP_TYPE == "kubernetessecret"
    error_message = "OpenStack must configure the vault plugin with the kubernetessecret backend."
  }

  assert {
    condition = (
      yamldecode(helm_release.argocd_instance.values[0]).argocdInstance.server.service.type == "ClusterIP" &&
      yamldecode(helm_release.argocd_instance.values[0]).argocdInstance.disableAdmin == false &&
      yamldecode(helm_release.argocd_instance.values[0]).argocdInstance.logLevel == "info"
    )
    error_message = "OpenStack must use internal service access and retain admin access until SSO is configured."
  }

  assert {
    condition = alltrue([
      for component in ["controller", "repo", "server", "redis", "applicationSet"] :
      alltrue([
        for budget in ["requests", "limits"] :
        length(yamldecode(helm_release.argocd_instance.values[0]).argocdInstance[component].resources[budget].cpu) > 0 &&
        length(yamldecode(helm_release.argocd_instance.values[0]).argocdInstance[component].resources[budget].memory) > 0
      ])
    ])
    error_message = "All OpenStack Argo CD components must define CPU and memory requests and limits."
  }

  assert {
    condition     = yamldecode(helm_release.argocd_instance.values[0]).argocdInstance.repo.extraRepoCommandArgs == ["--parallelismlimit", "2"]
    error_message = "OpenStack repo-server must limit manifest-generation parallelism to avoid OOM on large Helm indexes."
  }

  assert {
    condition     = kubernetes_manifest.gcp_egress_to_coredns.manifest.spec.egress[0].toPorts[0].rules.dns[0].matchPattern == "*"
    error_message = "OpenStack CoreDNS egress must send DNS through the Cilium DNS proxy so toFQDNs policies work."
  }
}

run "repo_resource_override_keeps_parallelism" {
  command = plan
  variables {
    argocd_resources = {
      repo = {
        requests = { cpu = "500m", memory = "1Gi" }
        limits   = { cpu = "2", memory = "4Gi" }
      }
    }
  }
  assert {
    condition = (
      yamldecode(helm_release.argocd_instance.values[0]).argocdInstance.repo.resources.limits.memory == "4Gi" &&
      yamldecode(helm_release.argocd_instance.values[0]).argocdInstance.repo.extraRepoCommandArgs == ["--parallelismlimit", "2"]
    )
    error_message = "Repo resource overrides must keep the parallelism limit."
  }
}

run "repo_mount_sa_token_off_by_default" {
  command = plan
  assert {
    condition     = yamldecode(helm_release.argocd_instance.values[0]).argocdInstance.repo.mountSAToken == false
    error_message = "The repo-server token must not be mounted unless asked for."
  }
}

run "repo_mount_sa_token_opt_in" {
  command = plan
  variables {
    argocd_repo_mount_sa_token = true
  }
  assert {
    condition     = yamldecode(helm_release.argocd_instance.values[0]).argocdInstance.repo.mountSAToken == true
    error_message = "argocd_repo_mount_sa_token must reach the instance chart."
  }
}

run "azure_network_policies" {
  command = plan
  variables {
    k8s_provider = "azure"
    client_id    = "test-azure-client"
  }
  assert {
    condition = (
      length(kubernetes_manifest.csp_egress_to_metadata.manifest.spec.egress) == 2
      && yamldecode(helm_release.argocd_instance.values[0]).argocdInstance.repo.serviceAccountAnnotations["azure.workload.identity/client-id"] == "test-azure-client"
    )
    error_message = "Azure must retain the checkpoint metadata policy and workload identity settings."
  }
}

run "gcp_network_policies" {
  command = plan
  variables {
    k8s_provider   = "gcp"
    gcp_project_id = "test-gcp-project"
  }
  assert {
    condition = (
      length(kubernetes_manifest.csp_egress_to_metadata.manifest.spec.egress) == 2 &&
      yamldecode(helm_release.argocd_instance.values[0]).argocdInstance.repo.serviceAccountAnnotations["iam.gke.io/gcp-service-account"] == "argocd-repo-server@test-gcp-project.iam.gserviceaccount.com"
    )
    error_message = "GCP must retain its workload-identity metadata endpoints."
  }
  assert {
    condition     = !can(kubernetes_manifest.gcp_egress_to_coredns.manifest.spec.egress[0].toPorts[0].rules.dns)
    error_message = "GCP must not use L7 DNS rules; they do not work on GKE Dataplane V2."
  }
}

run "prepare_entra_sso" {
  command = plan
  variables {
    sso = {
      enabled       = true
      tenant_id     = "test-tenant"
      client_id     = "test-client"
      client_secret = "test-secret"
      admin_group   = "test-admin-group"
    }
  }
  assert {
    condition = (
      yamldecode(helm_release.argocd_instance.values[0]).argocdInstance.oidcAuthSP.tenantID == "test-tenant" &&
      yamldecode(helm_release.argocd_instance.values[0]).argocdInstance.adminSecurityGroup == "test-admin-group" &&
      yamldecode(helm_release.argocd_instance.values[0]).argocdInstance.disableAdmin == false
    )
    error_message = "SSO settings must reach the chart without disabling the fallback admin."
  }
}

run "reject_premature_admin_disable" {
  command = plan
  variables {
    sso = { disable_admin = true }
  }
  expect_failures = [var.sso]
}

run "reject_incomplete_sso" {
  command = plan
  variables {
    sso = { enabled = true }
  }
  expect_failures = [var.sso]
}

run "monitoring_opt_in" {
  command = plan
  variables {
    argocd_service_monitor_enabled = true
  }
  assert {
    condition     = yamldecode(helm_release.argocd_instance.values[0]).argocdInstance.metrics.serviceMonitor.enabled == true
    error_message = "Explicit monitoring opt-in must reach the instance chart."
  }
}

run "resource_overrides" {
  command = plan
  variables {
    argocd_server_service_type = "NodePort"
    argocd_resources = {
      server = {
        requests = { cpu = "200m", memory = "256Mi" }
        limits   = { cpu = "1", memory = "512Mi" }
      }
    }
  }
  assert {
    condition = (
      yamldecode(helm_release.argocd_instance.values[0]).argocdInstance.server.service.type == "NodePort" &&
      yamldecode(helm_release.argocd_instance.values[0]).argocdInstance.server.resources.requests.cpu == "200m"
    )
    error_message = "Resource overrides must preserve server exposure settings."
  }
}
run "no_ingress_domain_by_default" {
  command = plan
  assert {
    condition = (
      yamldecode(helm_release.argocd_instance.values[0]).argocdInstance.ingressDomain == "" &&
      length(kubernetes_network_policy_v1.allow_ingress_from_istio_to_argocd_server) == 0
    )
    error_message = "Without an ingress domain the instance must get no host and no gateway network policy."
  }
}
run "ingress_domain_opt_in" {
  command = plan
  variables {
    argocd_ingress_domain = "argocd.example.ca"
  }
  assert {
    condition = (
      yamldecode(helm_release.argocd_instance.values[0]).argocdInstance.ingressDomain == "argocd.example.ca" &&
      length(kubernetes_network_policy_v1.allow_ingress_from_istio_to_argocd_server) == 1
    )
    error_message = "An ingress domain must reach the instance chart and allow the ingress gateway in."
  }
}
run "reject_ingress_domain_url" {
  command = plan
  variables {
    argocd_ingress_domain = "https://argocd.example.ca/"
  }
  expect_failures = [var.argocd_ingress_domain]
}
run "default_platform_chart_repository" {
  command = plan
  assert {
    condition = (
      yamldecode(helm_release.argocd_bootstrap.values[0]).platformChart.repository == "https://gccloudone-aurora.github.io/aurora-platform-charts" &&
      length(kubernetes_secret_v1.platform_chart_repository) == 0
    )
    error_message = "By default the platform chart comes from GitHub Pages and no repository credential is created."
  }
}
run "mirrored_platform_chart_repository" {
  command = plan
  variables {
    platform_chart_repository  = "https://artifacts.example.test/artifactory/api/helm/aurora"
    platform_chart_credentials = { username = "reader", password = "secret" }
  }
  assert {
    condition = (
      yamldecode(helm_release.argocd_bootstrap.values[0]).platformChart.repository == "https://artifacts.example.test/artifactory/api/helm/aurora" &&
      contains(yamldecode(helm_release.argocd_bootstrap.values[0]).permissions.sourceRepos, "https://artifacts.example.test/artifactory/api/helm/aurora") &&
      length(kubernetes_secret_v1.platform_chart_repository) == 1
    )
    error_message = "A mirrored chart repository must be used by the ApplicationSet, allowed in the AppProject, and registered with credentials."
  }
}
run "reject_non_https_platform_chart_repository" {
  command = plan
  variables {
    platform_chart_repository = "http://insecure.example.test/charts"
  }
  expect_failures = [var.platform_chart_repository]
}

run "default_git_credentials_scope" {
  command = plan
  assert {
    condition     = kubernetes_secret_v1.project_aurora_mgmt_repo_creds.data.url == var.git_url
    error_message = "Without git_credentials_url the credentials must apply to git_url only."
  }
  assert {
    condition     = yamldecode(helm_release.argocd_bootstrap.values[0]).applications == []
    error_message = "No extra Applications by default."
  }
}

run "credentials_prefix_and_additional_applications" {
  command = plan
  variables {
    git_credentials_url = "http://git.example.com/org/"
    additional_applications = [{
      name     = "workloads"
      repo_url = "http://git.example.com/org/workloads.git"
      path     = "argocd/mgmt"
    }]
  }
  assert {
    condition     = kubernetes_secret_v1.project_aurora_mgmt_repo_creds.data.url == "http://git.example.com/org/"
    error_message = "git_credentials_url must set the repo-creds URL prefix."
  }
  assert {
    condition = (
      yamldecode(helm_release.argocd_bootstrap.values[0]).applications[0].repoURL == "http://git.example.com/org/workloads.git" &&
      yamldecode(helm_release.argocd_bootstrap.values[0]).applications[0].project == "aurora-app" &&
      yamldecode(helm_release.argocd_bootstrap.values[0]).applications[0].revision == "main"
    )
    error_message = "additional_applications must reach the chart with project and revision defaults."
  }
}

run "reject_invalid_application_name" {
  command = plan
  variables {
    additional_applications = [{ name = "Bad_Name", repo_url = "http://x/y.git", path = "." }]
  }
  expect_failures = [var.additional_applications]
}

run "public_images_by_default" {
  command = plan

  assert {
    condition = (
      !can(yamldecode(helm_release.argo_operator.values[0]).operator.image) &&
      !can(yamldecode(helm_release.argocd_instance.values[0]).argocdInstance.imageRegistry) &&
      !can(yamldecode(helm_release.argocd_instance.values[0]).argocdInstance.redis.imageRegistry) &&
      yamldecode(helm_release.argocd_instance.values[0]).argocdInstance.argocdVaultPlugin.imageRegistry.host == "ghcr.io"
    )
    error_message = "Without a mirror the operator, Argo CD, Redis and AVP must keep their public registries."
  }
}

run "image_mirror" {
  command = plan

  variables {
    argocd_image_mirror = {
      registry = "artifacts.example.ca/aurora-docker"
    }
    argocd_resources = {
      redis = {
        requests = { cpu = "50m", memory = "64Mi" }
        limits   = { cpu = "200m", memory = "128Mi" }
      }
    }
  }

  assert {
    condition = (
      yamldecode(helm_release.argo_operator.values[0]).operator.image.repository == "artifacts.example.ca/aurora-docker/argoprojlabs/argocd-operator" &&
      yamldecode(helm_release.argo_operator.values[0]).operator.livenessProbe.initialDelaySeconds == 180
    )
    error_message = "The operator image must come from the mirror and keep the probe overrides."
  }

  assert {
    condition = (
      yamldecode(helm_release.argocd_instance.values[0]).argocdInstance.imageRegistry.host == "artifacts.example.ca/aurora-docker" &&
      yamldecode(helm_release.argocd_instance.values[0]).argocdInstance.imageRegistry.repository == "" &&
      yamldecode(helm_release.argocd_instance.values[0]).argocdInstance.image.name == "argoproj/argocd" &&
      yamldecode(helm_release.argocd_instance.values[0]).argocdInstance.redis.imageRegistry.repository == "" &&
      yamldecode(helm_release.argocd_instance.values[0]).argocdInstance.redis.image.name == "redis" &&
      yamldecode(helm_release.argocd_instance.values[0]).argocdInstance.redis.resources.requests.cpu == "50m" &&
      yamldecode(helm_release.argocd_instance.values[0]).argocdInstance.argocdVaultPlugin.imageRegistry.host == "artifacts.example.ca/aurora-docker" &&
      yamldecode(helm_release.argocd_instance.values[0]).argocdInstance.argocdVaultPlugin.imageRegistry.repository == "gccloudone-aurora" &&
      yamldecode(helm_release.argocd_instance.values[0]).argocdInstance.argocdVaultPlugin.env.ARGOCD_ENV_AVP_TYPE == "kubernetessecret"
    )
    error_message = "Without hardened, Argo CD and Redis must use their upstream paths through the mirror, keeping resource overrides and AVP settings."
  }
}

run "image_mirror_hardened" {
  command = plan

  variables {
    argocd_image_mirror = {
      registry = "artifacts.example.ca/aurora-docker"
      hardened = true
    }
  }

  assert {
    condition     = yamldecode(helm_release.argo_operator.values[0]).operator.image.repository == "artifacts.example.ca/aurora-docker/ssc-spc.gc.ca/argocd-operator"
    error_message = "With hardened, the operator must use the hardened image through the mirror."
  }

  assert {
    condition = (
      yamldecode(helm_release.argocd_instance.values[0]).argocdInstance.imageRegistry.host == "artifacts.example.ca/aurora-docker" &&
      yamldecode(helm_release.argocd_instance.values[0]).argocdInstance.imageRegistry.repository == "ssc-spc.gc.ca" &&
      yamldecode(helm_release.argocd_instance.values[0]).argocdInstance.image.name == "argocd" &&
      yamldecode(helm_release.argocd_instance.values[0]).argocdInstance.redis.imageRegistry.repository == "ssc-spc.gc.ca" &&
      yamldecode(helm_release.argocd_instance.values[0]).argocdInstance.redis.image.name == "redis" &&
      yamldecode(helm_release.argocd_instance.values[0]).argocdInstance.argocdVaultPlugin.imageRegistry.repository == "gccloudone-aurora"
    )
    error_message = "With hardened, Argo CD and Redis must use the hardened images through the mirror; AVP stays on its own image."
  }
}

run "reject_image_mirror_url" {
  command = plan

  variables {
    argocd_image_mirror = {
      registry = "https://artifacts.example.ca/aurora-docker/"
    }
  }

  expect_failures = [var.argocd_image_mirror]
}
