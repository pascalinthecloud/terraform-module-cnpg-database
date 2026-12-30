# Log in with a client certificate instead of a password, from an application in another
# namespace. Needs CloudNativePG 1.30 or later and the External Secrets Operator.

terraform {
  required_providers {
    kubernetes = {
      source  = "hashicorp/kubernetes"
      version = ">= 2.8"
    }
  }
}

# Configure providers (adjust to your environment)
provider "kubernetes" {
  config_path = "~/.kube/config"
}

module "database" {
  source = "../.."

  cluster = {
    name          = "shared-postgres-dev"
    namespace     = "databases-dev"
    storage_class = "longhorn"

    # Copy the certificate to connection_secret_namespace. Leave it out if the
    # application runs in the cluster namespace: External Secrets is not needed then.
    client_certificate_sync = true
  }

  databases = [{
    name                        = "orders"
    owner                       = "orders_user"
    authentication              = "certificate" # no password
    connection_secret_namespace = "shop-dev"    # must exist
  }]
}

# Host, port, database, username and a URI without a password
output "connection_secret_names" {
  description = "Names of the connection secrets"
  value       = module.database.connection_secret_names
}

# { orders = { name = "orders-client-cert", namespace = "shop-dev" } }, with the keys
# tls.crt, tls.key and ca.crt
output "client_certificate_secrets" {
  description = "Secret with the client certificate of each database"
  value       = module.database.client_certificate_secrets
}
