locals {
  # metadata.labels for kubernetes_manifest resources: left out when var.labels is
  # empty, because the API server returns an empty map as null and the provider then
  # fails the apply with "Provider produced inconsistent result after apply".
  manifest_labels = length(var.labels) > 0 ? { labels = var.labels } : {}

  # Create a non-sensitive version of databases for use in for_each
  # This is required because for_each keys cannot be sensitive values
  # Note: The passwords remain sensitive when used in the secret data blocks
  databases_for_iteration = nonsensitive(var.databases)

  # Name of each database in PostgreSQL
  pg_database_names = {
    for db in local.databases_for_iteration : db.name =>
    db.pg_database_name != null && db.pg_database_name != "" ? db.pg_database_name : replace(db.name, "-", "_")
  }

  # The password is percent-encoded: '@', ':', '/', '#', '?' or '%' in it would
  # otherwise break the URI. urlencode() writes a space as '+', which libpq reads
  # as a literal plus, so spaces become %20 (a real '+' is already %2B by then).
  # With a certificate the URI has no password; the client adds the paths of its
  # certificate files (sslcert, sslkey, sslrootcert).
  connection_uris = {
    for db in local.databases_for_iteration : db.name => join("", [
      "postgresql://${db.owner}",
      db.authentication == "password" ? ":${replace(urlencode(db.password), "+", "%20")}" : "",
      "@${var.cluster.name}-rw.${var.cluster.namespace}.svc.cluster.local:5432/${local.pg_database_names[db.name]}",
      db.authentication == "certificate" ? "?sslmode=verify-full" : "",
    ])
  }

  # Authentication belongs to the owner's role. Password owners are inline managed roles
  # of the Cluster, certificate owners are DatabaseRole objects: only those can have CNPG
  # issue a certificate.
  password_databases    = [for db in local.databases_for_iteration : db if db.authentication == "password"]
  certificate_databases = [for db in local.databases_for_iteration : db if db.authentication == "certificate"]
  password_owners       = distinct([for db in local.password_databases : db.owner])

  # Owner => DatabaseRole name. Named after the owner, not after its first database, so
  # reordering var.databases does not replace the role and its certificate. Prefixed with
  # the cluster name because clusters in one namespace can have owners of the same name,
  # with a dot, which neither part can contain: with a hyphen, owner "a_b" of cluster "pg"
  # and owner "b" of cluster "pg-a" would get the same name.
  certificate_roles = {
    for owner in distinct([for db in local.certificate_databases : db.owner]) :
    owner => "${var.cluster.name}.${trim(lower(replace(owner, "_", "-")), "-")}"
  }

  # Rules that make the certificate mandatory. They cover every database, not only the
  # owner's, and non-TLS connections as well: otherwise a broad rule in
  # postgresql_pg_hba could let the owner in without a certificate. Quoted, so that an
  # owner called "all" or "replication" is not read as a keyword.
  certificate_pg_hba = flatten([
    for owner in keys(local.certificate_roles) : [
      "hostssl all \"${owner}\" all cert",
      "hostnossl all \"${owner}\" all reject",
    ]
  ])
  pg_hba = concat(local.certificate_pg_hba, var.cluster.postgresql_pg_hba)

  # Databases whose certificate is copied to another namespace, see certificate_sync.tf.
  certificate_sync_databases = {
    for db in local.certificate_databases : db.name => db
    if var.cluster.client_certificate_sync && !contains(["", var.cluster.namespace], db.connection_secret_namespace)
  }
  certificate_sync_namespaces = toset([for db in local.certificate_sync_databases : db.connection_secret_namespace])
  certificate_sync_name       = "${var.cluster.name}-client-cert-sync"
  # In the application namespaces: clusters of the same name in different namespaces can
  # sync to the same one.
  certificate_sync_remote_name = "${var.cluster.namespace}.${local.certificate_sync_name}"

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

  # Parameters with their own cluster.postgresql_* setting, rejected in
  # cluster.postgresql_parameters. Keep in sync with spec.postgresql.parameters in
  # cluster.tf (checked by the unit tests).
  postgresql_module_parameters = [
    "max_connections",
    "shared_buffers",
    "effective_cache_size",
    "maintenance_work_mem",
    "checkpoint_completion_target",
    "wal_buffers",
    "default_statistics_target",
    "random_page_cost",
    "effective_io_concurrency",
    "work_mem",
    "min_wal_size",
    "max_wal_size",
    "max_slot_wal_keep_size",
    "wal_sender_timeout",
    "wal_receiver_timeout",
  ]

  # Parameters CNPG manages itself and refuses in the spec: FixedConfigurationParameters
  # in pkg/postgres/configuration.go of CNPG 1.31, the same as in 1.30.
  postgresql_fixed_parameters = [
    "allow_system_table_mods",
    "archive_cleanup_command",
    "archive_command",
    "archive_mode",
    "bonjour",
    "bonjour_name",
    "cluster_name",
    "config_file",
    "data_directory",
    "data_sync_retry",
    "event_source",
    "external_pid_file",
    "hba_file",
    "hot_standby",
    "ident_file",
    "jit_provider",
    "listen_addresses",
    "log_destination",
    "log_directory",
    "log_file_mode",
    "log_filename",
    "logging_collector",
    "log_rotation_age",
    "log_rotation_size",
    "log_truncate_on_rotation",
    "pg_failover_slots.primary_dsn",
    "pg_failover_slots.standby_slot_names",
    "port",
    "primary_conninfo",
    "primary_slot_name",
    "promote_trigger_file",
    "recovery_end_command",
    "recovery_min_apply_delay",
    "recovery_target",
    "recovery_target_action",
    "recovery_target_inclusive",
    "recovery_target_lsn",
    "recovery_target_name",
    "recovery_target_time",
    "recovery_target_timeline",
    "recovery_target_xid",
    "restart_after_crash",
    "restore_command",
    "shared_preload_libraries",
    "ssl",
    "ssl_ca_file",
    "ssl_cert_file",
    "ssl_crl_file",
    "ssl_dh_params_file",
    "ssl_key_file",
    "ssl_passphrase_command",
    "ssl_passphrase_command_supports_reload",
    "ssl_prefer_server_ciphers",
    "stats_temp_directory",
    "synchronized_standby_slots",
    "synchronous_standby_names",
    "syslog_facility",
    "syslog_ident",
    "syslog_sequence_numbers",
    "syslog_split_messages",
    "temp_tablespaces",
    "unix_socket_directories",
    "unix_socket_group",
    "unix_socket_permissions",
  ]
}
