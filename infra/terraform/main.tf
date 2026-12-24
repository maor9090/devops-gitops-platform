# Terraform owns what has to exist before GitOps can run: registry, git server,
# cluster, trust root and Argo CD. Argo CD owns everything after that.
#
# platform.sh creates the Docker network first, because the toolbox container that
# runs Terraform is attached to it.

# --- Image registry -----------------------------------------------------------

resource "docker_image" "registry" {
  name         = "registry:3@sha256:b16f50434f3fc0f545c4b340b166b0d80f229c027859729bff1407396d006586"
  keep_locally = true
}

resource "docker_volume" "registry" {
  name = "${var.name}-registry"
}

resource "docker_container" "registry" {
  name    = "${var.name}-registry"
  image   = docker_image.registry.image_id
  restart = "unless-stopped"

  env = [
    "REGISTRY_HTTP_TLS_CERTIFICATE=/certs/tls.crt",
    "REGISTRY_HTTP_TLS_KEY=/certs/tls.key",
  ]

  upload {
    file    = "/certs/tls.crt"
    content = tls_locally_signed_cert.registry.cert_pem
  }

  upload {
    file    = "/certs/tls.key"
    content = tls_private_key.registry.private_key_pem
  }

  networks_advanced {
    name    = var.network_name
    aliases = ["registry.local"]
  }

  ports {
    internal = 5000
    external = var.ports.registry
    ip       = "127.0.0.1"
  }

  volumes {
    volume_name    = docker_volume.registry.name
    container_path = "/var/lib/registry"
  }
}

# --- Git server ---------------------------------------------------------------

resource "docker_image" "gitea" {
  name         = "gitea/gitea:28.5.0-rootless@sha256:90653821ae0010ec43d8cc186521dc4a967f24c48b28cece3200468e5409da06"
  keep_locally = true
}

resource "docker_volume" "gitea" {
  name = "${var.name}-gitea"
}

resource "docker_container" "gitea" {
  name    = "${var.name}-gitea"
  image   = docker_image.gitea.image_id
  restart = "unless-stopped"

  env = [
    "GITEA__database__DB_TYPE=sqlite3",
    "GITEA__security__INSTALL_LOCK=true",
    "GITEA__service__DISABLE_REGISTRATION=true",
    "GITEA__server__ROOT_URL=http://localhost:${var.ports.gitea}/",
    "GITEA__actions__ENABLED=false",
  ]

  networks_advanced {
    name    = var.network_name
    aliases = ["git.local"]
  }

  ports {
    internal = 3000
    external = var.ports.gitea
    ip       = "127.0.0.1"
  }

  volumes {
    volume_name    = docker_volume.gitea.name
    container_path = "/var/lib/gitea"
  }
}

# --- Cluster ------------------------------------------------------------------

resource "kind_cluster" "this" {
  name            = var.name
  node_image      = var.node_image
  kubeconfig_path = var.kubeconfig_path
  wait_for_ready  = true

  kind_config {
    kind        = "Cluster"
    api_version = "kind.x-k8s.io/v1alpha4"

    node {
      role = "control-plane"

      extra_port_mappings {
        container_port = 30080
        host_port      = var.ports.argocd
        listen_address = "127.0.0.1"
      }
      extra_port_mappings {
        container_port = 30081
        host_port      = var.ports.grafana
        listen_address = "127.0.0.1"
      }
    }
  }
}

# --- Trust root and secrets ---------------------------------------------------

# The signing key lives outside the GitOps repo. Someone who can merge a manifest
# change therefore cannot swap the key that admission trusts.
resource "kubernetes_namespace_v1" "kyverno" {
  metadata {
    name = "kyverno"
  }
}

resource "kubernetes_config_map_v1" "cosign_public_key" {
  metadata {
    name      = "cosign-public-key"
    namespace = kubernetes_namespace_v1.kyverno.metadata[0].name
  }
  data = {
    "cosign.pub" = var.cosign_public_key
  }
}

resource "kubernetes_namespace_v1" "monitoring" {
  metadata {
    name = "monitoring"
  }
}

resource "kubernetes_secret_v1" "grafana_admin" {
  metadata {
    name      = "grafana-admin"
    namespace = kubernetes_namespace_v1.monitoring.metadata[0].name
  }
  data = {
    "admin-user"     = "admin"
    "admin-password" = var.grafana_admin_password
  }
}

# --- GitOps engine ------------------------------------------------------------

resource "helm_release" "argocd" {
  name             = "argocd"
  namespace        = "argocd"
  create_namespace = true
  repository       = "https://argoproj.github.io/argo-helm"
  chart            = "argo-cd"
  version          = "10.20.14"
  timeout          = 900
  values           = [file("${path.module}/values/argocd.yaml")]
}

resource "helm_release" "root_app" {
  name      = "root-app"
  namespace = "argocd"
  chart     = "${path.module}/charts/root-app"

  set = [{
    name  = "repoURL"
    value = var.gitops_repo_url
  }]

  depends_on = [
    helm_release.argocd,
    kubernetes_config_map_v1.cosign_public_key,
    kubernetes_config_map_v1.registry_ca,
    terraform_data.node_trust,
    kubernetes_secret_v1.grafana_admin,
  ]
}
