# Specify how groups of pods are allowed to communicate.
#
# https://registry.terraform.io/providers/hashicorp/kubernetes/1.13.3/docs/resources/network_policy
#
resource "kubernetes_network_policy_v1" "allow_same_namespace" {
  metadata {
    name      = "allow-same-namespace"
    namespace = kubernetes_namespace_v1.platform_management_system.metadata[0].name
  }
  spec {
    pod_selector {}
    ingress {
      from {
        pod_selector {}
      }
    }
    egress {
      to {
        pod_selector {}
      }
    }
    policy_types = ["Ingress", "Egress"]
  }
}

# Specify how groups of pods are allowed to communicate.
#
# https://registry.terraform.io/providers/hashicorp/kubernetes/1.13.3/docs/resources/network_policy
#
resource "kubernetes_network_policy_v1" "allow_all_outbound" {
  metadata {
    name      = "allow-egress-to-internet-from-argo"
    namespace = kubernetes_namespace_v1.platform_management_system.metadata[0].name
  }
  spec {
    pod_selector {}
    egress {
      to {
        ip_block {
          cidr = "0.0.0.0/0"
        }
      }
    }
    policy_types = ["Egress"]
  }
}

# Let the Istio ingress gateway reach the Argo CD server when an ingress domain is set.
resource "kubernetes_network_policy_v1" "allow_ingress_from_istio_to_argocd_server" {
  count = var.argocd_ingress_domain != "" ? 1 : 0
  metadata {
    name      = "allow-ingress-from-istio-to-argocd-server"
    namespace = kubernetes_namespace_v1.platform_management_system.metadata[0].name
  }
  spec {
    pod_selector {
      match_labels = {
        "app.kubernetes.io/name" = "argocd-server"
      }
    }
    ingress {
      from {
        namespace_selector {
          match_labels = {
            "kubernetes.io/metadata.name" = "ingress-general-system"
          }
        }
      }
      # The server runs insecure (TLS ends at the gateway) and listens on 8080.
      ports {
        protocol = "TCP"
        port     = "8080"
      }
    }
    policy_types = ["Ingress"]
  }
}

### CCNP ###

# Policy to allow cluster-wide egress to kube-apiserver
resource "kubernetes_manifest" "allow_egress_to_apiserver_from_platform" {
  manifest = yamldecode(file("${path.module}/manifests/allow-egress-to-apiserver-from-platform.yaml"))
}

# Policy to allow egress to coredns and local dns cache.
# OpenStack adds the L7 DNS rule (Cilium DNS proxy) needed by toFQDNs policies.
resource "kubernetes_manifest" "gcp_egress_to_coredns" {
  manifest = yamldecode(file(var.k8s_provider == "openstack" ? "${path.module}/manifests/allow-egress-to-coredns-openstack.yaml" : "${path.module}/manifests/allow-egress-to-coredns.yaml"))
}

# Policy to allow egress to gke metadata and workload identity
# Layer 7 (dns-based filtering) network policies do not work in GCP
# https://docs.cloud.google.com/kubernetes-engine/docs/how-to/configure-cilium-network-policy
resource "kubernetes_manifest" "csp_egress_to_metadata" {
  manifest = yamldecode(file("${path.module}/manifests/allow-egress-to-metadata.yaml"))
}
