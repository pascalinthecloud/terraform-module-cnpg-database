locals {
  # metadata.labels for kubernetes_manifest resources: left out when var.labels is
  # empty, because the API server returns an empty map as null and the provider then
  # fails the apply with "Provider produced inconsistent result after apply".
  manifest_labels = length(var.labels) > 0 ? { labels = var.labels } : {}

  # Create a non-sensitive version of databases for use in for_each
  # This is required because for_each keys cannot be sensitive values
  # Note: The passwords remain sensitive when used in the secret data blocks
  databases_for_iteration = nonsensitive(var.databases)

  # Backup mode. nonsensitive() because var.backup is sensitive (it carries S3 keys)
  # and these booleans drive count/conditionals; they contain no secret material.
  backup_in_tree = nonsensitive(var.backup.enabled && var.backup.method == "barmanObjectStore")
  backup_plugin  = nonsensitive(var.backup.enabled && var.backup.method == "plugin")

  # 0 = backups disabled, 1 = plugin, 2 = in-tree barmanObjectStore
  backup_spec_index = local.backup_in_tree ? 2 : (local.backup_plugin ? 1 : 0)

  # Via a conditional (not a bare [0] index) because the in-tree spec fragment is
  # evaluated even when unused, and the secret doesn't exist with backups disabled.
  backup_secret_name = nonsensitive(var.backup.enabled) ? kubernetes_secret_v1.backup_credentials[0].metadata[0].name : ""

  # "none" = key left out: the CRDs only accept real algorithms, unset means uncompressed.
  # nonsensitive() only in the condition: on the value it would change the sensitivity
  # recorded in the state and show existing clusters an update in the plan.
  backup_wal_compression  = nonsensitive(var.backup.wal_compression) != "none" ? { compression = var.backup.wal_compression } : {}
  backup_data_compression = nonsensitive(var.backup.data_compression) != "none" ? { compression = var.backup.data_compression } : {}

  barman_plugin_name = "barman-cloud.cloudnative-pg.io"
  object_store_name  = "${var.cluster.name}-backup"

  # Recovery mode. nonsensitive() because var.recovery is sensitive (it carries S3 keys)
  # and these drive count/index expressions; they contain no secret material.
  recovery_enabled       = nonsensitive(var.recovery.enabled)
  recovery_create_secret = nonsensitive(var.recovery.enabled && var.recovery.credentials_secret == "")

  # Name of the external cluster in spec.externalClusters and of the folder in the
  # object store. nonsensitive() so it can be used as a map key / resource name.
  recovery_source_name = nonsensitive(var.recovery.source_server_name)

  # Via a conditional (not a bare [0] index) because the recovery spec fragment is
  # evaluated even when unused, and the secret doesn't exist with recovery disabled.
  recovery_secret_name = (local.recovery_create_secret
    ? kubernetes_secret_v1.recovery_credentials[0].metadata[0].name
    : nonsensitive(var.recovery.credentials_secret)
  )

  # spec.bootstrap.recovery.recoveryTarget: only the keys that were set. An explicit
  # null would be sent to the API server and rejected by the CRD.
  #
  # The CRD field is "exclusive", not "targetExclusive", and false is a meaningful
  # value there (it is also the CNPG default), so it is passed through whenever it
  # was set. targetImmediate on the other hand is a target: false means "no such
  # target", so it is left out entirely - otherwise it would also count against the
  # "at most one target" rule.
  recovery_target = merge(
    var.recovery.backup_id != null ? { backupID = var.recovery.backup_id } : {},
    var.recovery.target_time != null ? { targetTime = var.recovery.target_time } : {},
    var.recovery.target_lsn != null ? { targetLSN = var.recovery.target_lsn } : {},
    var.recovery.target_name != null ? { targetName = var.recovery.target_name } : {},
    var.recovery.target_xid != null ? { targetXID = var.recovery.target_xid } : {},
    var.recovery.target_tli != null ? { targetTLI = var.recovery.target_tli } : {},
    var.recovery.target_immediate == true ? { targetImmediate = true } : {},
    var.recovery.target_exclusive != null ? { exclusive = var.recovery.target_exclusive } : {},
  )
}
