
output "database_names" {
  description = "Names of the created databases in PostgreSQL"
  value       = [for db in var.databases : db.pg_database_name != null && db.pg_database_name != "" ? db.pg_database_name : replace(db.name, "-", "_")]
  sensitive   = true
}

output "owner_usernames" {
  description = "Usernames of the database owners"
  value       = [for db in var.databases : db.owner]
  sensitive   = true
}

output "password_secret_names" {
  description = "Names of the Kubernetes secrets containing the database passwords"
  value       = [for s in kubernetes_secret_v1.database_password : s.metadata[0].name]
}

output "client_certificate_secrets" {
  description = "Secret with the client certificate (tls.crt, tls.key) of each database whose owner logs in with one, by database name: the copy in connection_secret_namespace (which also has ca.crt) with client_certificate_sync, else the original in the cluster namespace"
  value = {
    for db in local.certificate_databases : db.name => (
      contains(keys(local.certificate_sync_databases), db.name)
      ? { name = "${db.name}-client-cert", namespace = db.connection_secret_namespace }
      : { name = "${local.certificate_roles[db.owner]}-client-cert", namespace = var.cluster.namespace }
    )
  }
}

output "connection_secret_names" {
  description = "Names of the Kubernetes secrets containing connection details"
  value       = [for s in kubernetes_secret_v1.connection : s.metadata[0].name]
}

output "connection_host" {
  description = "Database connection hostname"
  value       = "${var.cluster.name}-rw.${var.cluster.namespace}.svc.cluster.local"
}

output "connection_port" {
  description = "Database connection port"
  value       = "5432"
}

output "connection_uris" {
  description = "Full PostgreSQL connection URIs for each database. Without a password for owners that log in with a certificate"
  value       = [for db in local.databases_for_iteration : local.connection_uris[db.name]]
  sensitive   = true
}

# ============================================
# Backup Outputs
# ============================================

output "backup_enabled" {
  description = "Whether backups are configured for this cluster"
  value       = var.backup.enabled
  sensitive   = true
}

output "backup_secret_name" {
  description = "Name of the Kubernetes secret containing backup credentials"
  value       = var.backup.enabled ? kubernetes_secret_v1.backup_credentials[0].metadata[0].name : null
  sensitive   = true
}

output "scheduled_backup_name" {
  description = "Name of the ScheduledBackup resource"
  value       = var.backup.enabled && var.backup.create_scheduled_backup ? "${var.cluster.name}-scheduled" : null
  sensitive   = true
}

output "backup_destination_path" {
  description = "S3 destination path for backups"
  value       = var.backup.enabled ? "s3://${var.backup.s3_bucket_name}/" : null
  sensitive   = true
}

output "backup_object_store_name" {
  description = "Name of the Barman Cloud Plugin ObjectStore (null unless backup.method = \"plugin\")"
  value       = local.backup_plugin ? local.object_store_name : null
}

# ============================================
# Recovery Outputs
# ============================================

output "recovery_enabled" {
  description = "Whether the cluster was bootstrapped from an object store instead of initdb"
  value       = local.recovery_enabled
}

output "recovery_source_server_name" {
  description = "serverName in the object store the cluster was recovered from (null unless recovery is enabled)"
  value       = local.recovery_enabled ? local.recovery_source_name : null
}

output "recovery_credentials_secret_name" {
  description = "Name of the Kubernetes secret holding the credentials for the source object store (null unless recovery is enabled)"
  value       = local.recovery_enabled ? local.recovery_secret_name : null
}
