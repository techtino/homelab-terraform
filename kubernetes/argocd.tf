# Argo CD deploys everything under gitops/ from the Git repository. OpenTofu
# keeps what has to exist before Argo CD can run (Cilium), what isn't in
# Kubernetes (OPNsense DNS records) and every Secret, so no credentials are
# stored in Git.
#
# The root Application syncs gitops/apps, which holds one Application per
# component (app of apps). Argo CD reads the pushed branch, not this working
# copy: push changes under gitops/ before expecting them in the cluster.

locals {
  gitops_repo_url = "https://github.com/techtino/homelab-terraform.git"
}

resource "kubernetes_namespace_v1" "argocd" {
  metadata {
    name = "argocd"
  }
}

resource "helm_release" "argocd" {
  name       = "argocd"
  namespace  = kubernetes_namespace_v1.argocd.metadata[0].name
  repository = "https://argoproj.github.io/argo-helm"
  chart      = "argo-cd"
  version    = "10.14.0"
  timeout    = 900

  values = [
    yamlencode({
      global = {
        domain = "argocd.${local.domain}"
      }

      configs = {
        params = {
          # Traefik terminates TLS (routes.tf).
          "server.insecure" = true
        }

        cm = {
          # The chart excludes EndpointSlice by default. The homelab chart
          # manages EndpointSlices for external services, so keep the other
          # default exclusions but allow EndpointSlice.
          "resource.exclusions" = <<-YAML
            - apiGroups:
                - ''
              kinds:
                - Endpoints
            - apiGroups:
                - coordination.k8s.io
              kinds:
                - Lease
            - apiGroups:
                - authentication.k8s.io
                - authorization.k8s.io
              kinds:
                - SelfSubjectReview
                - TokenReview
                - LocalSubjectAccessReview
                - SelfSubjectAccessReview
                - SelfSubjectRulesReview
                - SubjectAccessReview
            - apiGroups:
                - certificates.k8s.io
              kinds:
                - CertificateSigningRequest
            - apiGroups:
                - cert-manager.io
              kinds:
                - CertificateRequest
            - apiGroups:
                - cilium.io
              kinds:
                - CiliumIdentity
                - CiliumEndpoint
                - CiliumEndpointSlice
            - apiGroups:
                - kyverno.io
                - reports.kyverno.io
                - wgpolicyk8s.io
              kinds:
                - PolicyReport
                - ClusterPolicyReport
                - EphemeralReport
                - ClusterEphemeralReport
                - AdmissionReport
                - ClusterAdmissionReport
                - BackgroundScanReport
                - ClusterBackgroundScanReport
                - UpdateRequest
          YAML

          # Do not ignore EndpointSlice updates, since Argo CD manages them.
          "resource.customizations.ignoreResourceUpdates.discovery.k8s.io_EndpointSlice" = <<-YAML
            jsonPointers: []
          YAML
        }
      }

      # Only the built-in admin user is used.
      dex = {
        enabled = false
      }
    })
  ]

  depends_on = [helm_release.cilium]
}

resource "kubectl_manifest" "argocd_root" {
  yaml_body = yamlencode({
    apiVersion = "argoproj.io/v1alpha1"
    kind       = "Application"
    metadata = {
      name      = "root"
      namespace = kubernetes_namespace_v1.argocd.metadata[0].name
    }
    spec = {
      project = "default"
      source = {
        repoURL        = local.gitops_repo_url
        targetRevision = "main"
        path           = "gitops/apps"
      }
      destination = {
        server    = "https://kubernetes.default.svc"
        namespace = kubernetes_namespace_v1.argocd.metadata[0].name
      }
      syncPolicy = {
        automated = {
          prune    = true
          selfHeal = true
        }
      }
    }
  })

  depends_on = [
    helm_release.argocd,
    # Secrets and namespaces the Argo CD apps expect to exist.
    kubernetes_secret_v1.truenas_api_credentials,
    kubernetes_secret_v1.alertmanager_config,
    kubernetes_secret_v1.grafana_admin,
    kubernetes_secret_v1.basic_auth,
  ]
}
