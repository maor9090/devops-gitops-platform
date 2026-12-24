output "urls" {
  description = "Local endpoints."
  value = {
    argocd   = "http://localhost:${var.ports.argocd}"
    grafana  = "http://localhost:${var.ports.grafana}"
    gitea    = "http://localhost:${var.ports.gitea}"
    registry = "localhost:${var.ports.registry}"
  }
}
