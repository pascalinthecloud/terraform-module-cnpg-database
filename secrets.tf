# Create password secrets for each database owner
resource "kubernetes_secret_v1" "database_password" {
  for_each = { for db in local.databases_for_iteration : db.name => db }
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
  data = {
    host     = "${var.cluster.name}-rw.${var.cluster.namespace}.svc.cluster.local"
    port     = "5432"
    database = each.value.pg_database_name != null && each.value.pg_database_name != "" ? each.value.pg_database_name : replace(each.value.name, "-", "_")
    username = each.value.owner
    password = each.value.password
    # The password is percent-encoded: '@', ':', '/', '#', '?' or '%' in it would
    # otherwise break the URI. urlencode() writes a space as '+', which libpq reads
    # as a literal plus, so spaces become %20 (a real '+' is already %2B by then).
    uri = "postgresql://${each.value.owner}:${replace(urlencode(each.value.password), "+", "%20")}@${var.cluster.name}-rw.${var.cluster.namespace}.svc.cluster.local:5432/${each.value.pg_database_name != null && each.value.pg_database_name != "" ? each.value.pg_database_name : replace(each.value.name, "-", "_")}"
  }
}
