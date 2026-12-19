# Create databases from the list
resource "kubernetes_manifest" "database" {
  for_each   = { for db in local.databases_for_iteration : db.name => db }
  depends_on = [kubernetes_manifest.cluster]

  lifecycle {
    precondition {
      condition     = length([for db in local.databases_for_iteration : db.name]) == length(distinct([for db in local.databases_for_iteration : db.name]))
      error_message = "All database names in var.databases must be unique. Duplicate names would cause a duplicate key error in the for_each map."
    }
  }

  manifest = {
    apiVersion = "postgresql.cnpg.io/v1"
    kind       = "Database"
    # labels omitted when empty, see local.manifest_labels
    metadata = merge({
      name      = each.value.name
      namespace = var.cluster.namespace
    }, local.manifest_labels)
    spec = merge(
      {
        cluster = {
          name = var.cluster.name
        }
        name                  = each.value.pg_database_name != null && each.value.pg_database_name != "" ? each.value.pg_database_name : replace(each.value.name, "-", "_")
        owner                 = each.value.owner
        databaseReclaimPolicy = each.value.database_reclaim_policy
      },
      # spec.extensions: omitted when the list is empty, so databases without
      # extensions keep their manifest and get no diff. Unset fields are left out
      # too: an explicit null would be sent to the API server. Selected by index
      # so each shape keeps its own type.
      [
        {},
        {
          extensions = [
            for ext in each.value.extensions : {
              for k, v in {
                name    = ext.name
                ensure  = ext.ensure
                version = ext.version
                schema  = ext.schema
              } : k => v if v != null
            }
          ]
        },
      ][length(each.value.extensions) > 0 ? 1 : 0],
    )
  }
}
