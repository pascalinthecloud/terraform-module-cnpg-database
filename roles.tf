# Owners that log in with a client certificate. CNPG issues it from the cluster's client
# CA, stores it in the secret <DatabaseRole name>-client-cert and renews it. The rules
# that make it mandatory are in local.certificate_pg_hba. Needs CNPG 1.30.
resource "kubernetes_manifest" "database_role" {
  for_each = local.certificate_roles
  # After the cluster: an owner that had a password must be gone from spec.managed.roles
  # first, CNPG gives that list precedence over a DatabaseRole.
  depends_on = [kubernetes_manifest.cluster]

  manifest = {
    apiVersion = "postgresql.cnpg.io/v1"
    kind       = "DatabaseRole"
    # labels omitted when empty, see local.manifest_labels
    metadata = merge({
      name      = each.value
      namespace = var.cluster.namespace
    }, local.manifest_labels)
    spec = {
      cluster = {
        name = var.cluster.name
      }
      name    = each.key
      login   = true
      inherit = true
      # Removes the password of an owner that had one. CNPG 1.31 prefers
      # password.mode = "setNull", which 1.30 does not have.
      disablePassword = true
      # The role owns databases: keep it when the object is deleted, the same as for
      # password owners.
      databaseRoleReclaimPolicy = "retain"
      clientCertificate = {
        enabled = true
      }
    }
  }
}
