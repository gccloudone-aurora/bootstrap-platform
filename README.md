# Bootstrap

Installs Argo CD on an existing Kubernetes cluster and points it at the Aurora platform: the Argo CD operator and instance, five AppProjects, and an ApplicationSet that deploys the `aurora-platform` chart from a project repository's `config.yaml`. It runs standalone or as a module. Keep its Terraform state for as long as it manages these resources.

## Usage

```sh
cp terraform.tfvars.example terraform.tfvars   # then fill it in
terraform init
terraform plan
terraform apply
```

The cluster must exist and be reachable through `config_path` (default `~/.kube/config`) and `config_context`. One apply does everything, in this order:

1. Network policies for `platform-management-system`, including egress to the API server.
2. The Argo CD operator and instance (Helm releases, versions from `argocd_chart_versions`).
3. A job that waits until the Argo CD CRDs exist. It runs the `crd_wait_image` kubectl image; point it at a mirror if the cluster can't reach `registry.k8s.io`.
4. The AppProjects, the ApplicationSet and any `additional_applications`, from `charts/argocd-bootstrap`.

Every input is listed with an example value in `terraform.tfvars.example`.

### Tests

```sh
ruby tests/chart_test.rb                            # chart rendering
terraform test -filter=tests/bootstrap.tftest.hcl   # mocked plans, no credentials needed
```

CI runs both.

## Defaults and safeguards

- **Sync:** generated applications need a manual sync. Set `application_auto_sync = true` after reviewing them. Pruning stays off either way.
- **Project permissions:** `project_permissions` limits source repositories to the Git repository and the platform chart repository, and destinations to the local cluster. Cluster resources are allowed broadly, because the platform charts need many kinds. Narrow `cluster_resources` once you know which ones your charts use.
- **Network policies:** pods in `platform-management-system` may talk to each other and reach any outbound address. Cluster-wide Cilium policies allow DNS to CoreDNS, the cloud metadata endpoint, and the API server (TCP 443 and RKE2's 6443, `kube-apiserver` entity only). The API server policy is created before the operator. On OpenStack the CoreDNS policy also inspects DNS (an L7 rule), which lets Cilium `toFQDNs` policies work in every namespace.
- **ServiceMonitor:** `argocd_service_monitor_enabled` defaults to false, even where a chart version would turn it on. Enable it only once the Prometheus Operator and the `servicemonitors.monitoring.coreos.com` CRD are installed; this module doesn't install them.
- **Access:** the server Service is `ClusterIP` (`argocd_server_service_type`) and there is no Ingress. Set `argocd_ingress_domain` to a hostname (see [Accessing Argo CD](#accessing-argo-cd)) or put another ingress with TLS in front before exposing it any other way.
- **Images:** the operator, Argo CD, Redis and AVP images come from quay.io, docker.io and ghcr.io. Set `argocd_image_mirror.registry` (e.g. `artifacts-artefacts.devops.cloud-nuage.canada.ca/ssc-aurora-docker`) to pull them through a mirror with the same paths aurora-platform uses with `global.container.registry`: `<registry>/argoprojlabs/argocd-operator`, `<registry>/argoproj/argocd`, `<registry>/redis` and `<registry>/gccloudone-aurora/argocd-repo-server`. Add `hardened = true` (like `global.container.hardened`) to use the hardened (Chainguard) operator, Argo CD and Redis images instead: `<registry>/ssc-spc.gc.ca/argocd-operator`, `/argocd` and `/redis`. `repository` (the hardened images' path, default `ssc-spc.gc.ca`) and `redis_version` are optional; the image tags stay the chart defaults.
- **Resources:** `argocd_resources` overrides CPU and memory per component. The defaults are a starting point; tune them to observed usage and the number of applications.
- **Repo-server token:** `argocd_repo_mount_sa_token` (default false) mounts the repo-server's service account token, which AVP's `kubernetessecret` backend needs (`argocd-instance` 0.28.0 or later). Grant that account read access only to the Secret holding the AVP values.
- **SSO:** `sso` configures Entra ID OIDC with an admin group. It's off by default. Local admin can only be disabled with SSO on and `access_verified = true`. The chart has no read-only group mapping or generic OIDC; adding those needs a chart change.

## Mirroring the platform chart

The ApplicationSet installs `aurora-platform` from `https://gccloudone-aurora.github.io/aurora-platform-charts` by default. A cluster without internet access can use a mirror, such as the GC Secure Artifacts virtual Helm repository `ssc-aurora-helm`:

```hcl
platform_chart_repository  = "https://artifacts-artefacts.devops.cloud-nuage.canada.ca/artifactory/api/helm/ssc-aurora-helm"
platform_chart_credentials = { username = "<reader>", password = "<token>" }
```

The mirror is added to the AppProject's source repositories (unless `project_permissions` lists them) and, when credentials are set, registered in Argo CD. The Git repository holding `config.yaml` must still be reachable from the cluster.

## Git credentials for other repositories

`git_username` and `git_token` are registered as an Argo CD credential template for `git_url`. To use the same credentials for every repository on a Git server or under an organization, set a URL prefix:

```hcl
git_credentials_url = "https://<git-server>/<org>/"
```

## Additional root Applications

`additional_applications` adds root Argo CD Applications next to the ApplicationSet, for example an app of apps for workloads. Each one syncs a path of a Git repository, with automated sync and self-heal but no prune, so removing something from Git leaves it running.

```hcl
additional_applications = [{
  name     = "workloads"
  repo_url = "https://<git-server>/<org>/<repo>.git"
  path     = "argocd/<cluster_name>"
  # optional: revision (default "main"), project (default "aurora-app"),
  # namespace (default "platform-management-system")
}]
```

Add each `repo_url` to `project_permissions.source_repositories`, and check that the Git credentials cover it (see `git_credentials_url`).

## Accessing Argo CD

Without an ingress, use a port-forward and the generated admin password:

```sh
kubectl -n platform-management-system port-forward svc/argocd-server 8080:80
kubectl -n platform-management-system get secret argocd-cluster \
  -o go-template='{{index .data "admin.password" | base64decode}}'; echo
```

Then open http://localhost:8080 and sign in as `admin`.

To serve the UI on a hostname, set `argocd_ingress_domain`:

```hcl
argocd_ingress_domain = "argocd.<ingress-domain>"   # hostname only, no https://
```

The instance chart then sets the Argo CD server host and creates an Ingress (class `ingress-istio-controller`) and a cert-manager `Certificate` named `argocd-server-tls`. The module adds a network policy that lets `ingress-general-system` reach `argocd-server` on TCP 8080. cert-manager's CRDs must exist before you set it, so on a new cluster apply without a domain first and add it once the platform is running. The `Certificate` uses the chart's `letsencrypt` ClusterIssuer; where that issuer doesn't exist the gateway's own certificate has to cover the hostname.

## Providers and secrets

`k8s_provider` selects the platform: `openstack`, `azure` or `gcp`. The module sets the matching Argo CD instance values (`local.argocd_values` in `argocd.tf`), including the Argo CD Vault Plugin (AVP) backend. To add a platform, extend the variable's validation and `local.argocd_values`.

### OpenStack

The Vault Plugin is disabled, because there is no secrets backend yet; configure one before turning it on. No workload identity is set up. The instance logs at `info`, keeps local admin until SSO is configured and tested, and limits the repo server to two concurrent manifest generations: large Artifactory Helm indexes (about 50 MB each) ran it out of memory at the chart default of 10.

### Azure

Set `client_id` to the Workload Identity client ID. The repo server gets the `azure.workload.identity/use` label and client ID annotation, and the Vault Plugin reads from Azure Key Vault (`AVP_TYPE=azurekeyvault`).

### GCP

Set `gcp_project_id`. The repo server's service account is annotated for the Google service account `argocd-repo-server@<gcp_project_id>.iam.gserviceaccount.com`, and the Vault Plugin reads from Secret Manager (`AVP_TYPE=gcpsecretmanager`). Grant that service account access through Workload Identity: bind it to the `argocd-repo-server` Kubernetes service account, or grant the Kubernetes service account directly when the node pool uses `GKE_METADATA`.
