# Create password secrets for each database owner that logs in with a password
resource "kubernetes_secret_v1" "database_password" {
  for_each = { for db in local.password_databases : db.name => db }
  metadata {
    name      = "${each.value.name}-user-password"
    namespace = var.cluster.namespace
    labels = merge(
      var.labels,
      {
        "cnpg.io/reload" = "true"
      }
    )
  }
  type = "kubernetes.io/basic-auth"
  data = {
    username = each.value.owner
    password = each.value.password
  }
}

# Optionally create connection secrets for each database
resource "kubernetes_secret_v1" "connection" {
  for_each   = { for db in local.databases_for_iteration : db.name => db if db.create_connection_secret }
  depends_on = [kubernetes_manifest.database]
  metadata {
    name      = "${each.value.name}-db-connection"
    namespace = each.value.connection_secret_namespace != "" ? each.value.connection_secret_namespace : var.cluster.namespace
    labels    = var.labels
  }
  # Without a password for certificate owners. Their certificate is in a secret of its
  # own: reading it here would put the private key in the state.
  data = merge({
    host     = "${var.cluster.name}-rw.${var.cluster.namespace}.svc.cluster.local"
    port     = "5432"
    database = local.pg_database_names[each.key]
    username = each.value.owner
    uri      = local.connection_uris[each.key]
  }, each.value.authentication == "password" ? { password = each.value.password } : {})
}
