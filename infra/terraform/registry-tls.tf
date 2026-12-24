# Private CA for the registry. Every client verifies TLS against it, so nothing
# in the platform runs with an "allow insecure registry" switch.

resource "tls_private_key" "ca" {
  algorithm   = "ECDSA"
  ecdsa_curve = "P256"
}

resource "tls_self_signed_cert" "ca" {
  private_key_pem       = tls_private_key.ca.private_key_pem
  is_ca_certificate     = true
  validity_period_hours = 24 * 365
  allowed_uses          = ["cert_signing", "crl_signing"]

  subject {
    common_name = "${var.name} registry CA"
  }
}

resource "tls_private_key" "registry" {
  algorithm   = "ECDSA"
  ecdsa_curve = "P256"
}

resource "tls_cert_request" "registry" {
  private_key_pem = tls_private_key.registry.private_key_pem
  dns_names       = ["registry.local", "localhost"]

  subject {
    common_name = "registry.local"
  }
}

resource "tls_locally_signed_cert" "registry" {
  cert_request_pem      = tls_cert_request.registry.cert_request_pem
  ca_private_key_pem    = tls_private_key.ca.private_key_pem
  ca_cert_pem           = tls_self_signed_cert.ca.cert_pem
  validity_period_hours = 24 * 365
  allowed_uses          = ["digital_signature", "server_auth"]
}

# For cosign and trivy in the toolbox.
resource "local_file" "ca" {
  filename = var.ca_path
  content  = tls_self_signed_cert.ca.cert_pem
}

# For containerd on the node. kind has no field for this, so it is copied in.
resource "terraform_data" "node_trust" {
  triggers_replace = [kind_cluster.this.id, tls_self_signed_cert.ca.cert_pem]

  provisioner "local-exec" {
    interpreter = ["bash", "-c"]
    environment = {
      NODE = "${kind_cluster.this.name}-control-plane"
      CA   = tls_self_signed_cert.ca.cert_pem
    }
    command = <<-EOT
      set -euo pipefail
      dir=/etc/containerd/certs.d/registry.local:5000
      docker exec "$NODE" mkdir -p "$dir"
      printf '%s' "$CA" | docker exec -i "$NODE" sh -c "cat > $dir/ca.crt"
      printf 'server = "https://registry.local:5000"\nca = "%s/ca.crt"\n' "$dir" |
        docker exec -i "$NODE" sh -c "cat > $dir/hosts.toml"
    EOT
  }
}

# For Kyverno, which fetches signatures and attestations from the registry.
resource "kubernetes_config_map_v1" "registry_ca" {
  metadata {
    name      = "registry-ca"
    namespace = kubernetes_namespace_v1.kyverno.metadata[0].name
  }
  data = {
    "ca-certificates.crt" = tls_self_signed_cert.ca.cert_pem
  }
}