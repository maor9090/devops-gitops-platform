variable "name" {
  description = "Prefix for the cluster, containers and volumes."
  type        = string
  default     = "vdp"
}

variable "network_name" {
  description = "Existing Docker network, created by platform.sh and also used by kind."
  type        = string
  default     = "vdp"
}

variable "node_image" {
  description = "kind node image, pinned by digest."
  type        = string
  default     = "kindest/node:v1.36.4@sha256:099e049362a1526b2db71494e1947aae99bd16290d7c895f2b7ea312e3cbfaed"

  validation {
    condition     = can(regex("@sha256:[0-9a-f]{64}$", var.node_image))
    error_message = "node_image must be pinned by digest."
  }
}

variable "kubeconfig_path" {
  description = "Where to write the kubeconfig. Kept inside the project so ~/.kube/config is untouched."
  type        = string
}

variable "ca_path" {
  description = "Where to write the registry CA certificate for the toolbox."
  type        = string
}

variable "ports" {
  description = "Host ports. Every one binds to 127.0.0.1."
  type = object({
    argocd   = number
    grafana  = number
    gitea    = number
    registry = number
  })
}

variable "gitops_repo_url" {
  description = "Repository Argo CD reconciles from, as seen from inside the cluster."
  type        = string
  default     = "http://git.local:3000/platform/delivery.git"
}

variable "cosign_public_key" {
  description = "PEM public key that admission trusts for workload images."
  type        = string

  validation {
    condition     = startswith(var.cosign_public_key, "-----BEGIN PUBLIC KEY-----")
    error_message = "cosign_public_key must be a PEM public key."
  }
}

variable "grafana_admin_password" {
  description = "Grafana admin password."
  type        = string
  sensitive   = true
}
