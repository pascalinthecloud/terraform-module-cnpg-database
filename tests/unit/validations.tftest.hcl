# Input validation: every rule rejects a bad value at plan time, and the edge cases
# that must stay valid are accepted. No cluster needed: the provider is mocked.

mock_provider "kubernetes" {}

variables {
  databases = [{ name = "app", owner = "app_user", password = "password123" }]
  cluster   = { name = "unit", namespace = "unit" }
}

# --- databases ----------------------------------------------------------------

run "database_name_must_be_k8s_name" {
  command = plan
  variables {
    databases = [{ name = "My_App", owner = "app_user", password = "password123" }]
  }
  expect_failures = [var.databases]
}

run "database_owner_must_be_pg_identifier" {
  command = plan
  variables {
    databases = [{ name = "app", owner = "1-bad-owner", password = "password123" }]
  }
  expect_failures = [var.databases]
}

run "database_password_min_length" {
  command = plan
  variables {
    databases = [{ name = "app", owner = "app_user", password = "short" }]
  }
  expect_failures = [var.databases]
}

run "database_reclaim_policy_enum" {
  command = plan
  variables {
    databases = [{ name = "app", owner = "app_user", password = "password123", database_reclaim_policy = "keep" }]
  }
  expect_failures = [var.databases]
}

run "extension_ensure_enum" {
  command = plan
  variables {
    databases = [{
      name       = "app", owner = "app_user", password = "password123"
      extensions = [{ name = "pg_trgm", ensure = "installed" }]
    }]
  }
  expect_failures = [var.databases]
}

run "extension_names_unique" {
  command = plan
  variables {
    databases = [{
      name       = "app", owner = "app_user", password = "password123"
      extensions = [{ name = "pg_trgm" }, { name = "pg_trgm", ensure = "absent" }]
    }]
  }
  expect_failures = [var.databases]
}

run "database_names_unique" {
  command = plan
  variables {
    databases = [
      { name = "app", owner = "app_user", password = "password123" },
      { name = "app", owner = "other_user", password = "password456" },
    ]
  }
  expect_failures = [var.databases]
}

run "shared_owner_needs_one_password" {
  command = plan
  variables {
    databases = [
      { name = "app-a", owner = "shared_user", password = "password123" },
      { name = "app-b", owner = "shared_user", password = "password456" },
    ]
  }
  expect_failures = [var.databases]
}

run "shared_owner_same_password_is_valid" {
  command = plan
  variables {
    databases = [
      { name = "app-a", owner = "shared_user", password = "password123" },
      { name = "app-b", owner = "shared_user", password = "password123" },
    ]
  }
}

run "empty_database_list_is_valid" {
  command = plan
  variables {
    databases = []
  }
  assert {
    condition     = length(kubernetes_manifest.database) == 0 && length(kubernetes_manifest.cluster.manifest.spec.managed.roles) == 0
    error_message = "An empty database list must create no Database objects and no managed roles."
  }
}

# --- cluster ------------------------------------------------------------------

run "cluster_name_must_be_k8s_name" {
  command = plan
  variables {
    cluster = { name = "Unit_Cluster", namespace = "unit" }
  }
  expect_failures = [var.cluster]
}

run "cluster_namespace_must_be_k8s_name" {
  command = plan
  variables {
    cluster = { name = "unit", namespace = "Unit-NS" }
  }
  expect_failures = [var.cluster]
}

run "switchover_delay_positive" {
  command = plan
  variables {
    cluster = { name = "unit", namespace = "unit", switchover_delay = 0 }
  }
  expect_failures = [var.cluster]
}

run "smart_shutdown_timeout_not_negative" {
  command = plan
  variables {
    cluster = { name = "unit", namespace = "unit", smart_shutdown_timeout = -1 }
  }
  expect_failures = [var.cluster]
}

run "smart_shutdown_timeout_whole_seconds" {
  command = plan
  variables {
    cluster = { name = "unit", namespace = "unit", smart_shutdown_timeout = 1.5 }
  }
  expect_failures = [var.cluster]
}

run "image_name_needs_tag" {
  command = plan
  variables {
    cluster = { name = "unit", namespace = "unit", image_name = "ghcr.io/cloudnative-pg/postgresql" }
  }
  expect_failures = [var.cluster]
}

run "image_name_rejects_latest" {
  command = plan
  variables {
    cluster = { name = "unit", namespace = "unit", image_name = "ghcr.io/cloudnative-pg/postgresql:latest" }
  }
  expect_failures = [var.cluster]
}

run "image_name_accepts_digest" {
  command = plan
  variables {
    cluster = {
      name       = "unit"
      namespace  = "unit"
      image_name = "ghcr.io/cloudnative-pg/postgresql@sha256:0000000000000000000000000000000000000000000000000000000000000000"
    }
  }
}

run "image_name_accepts_registry_port_and_tag" {
  command = plan
  variables {
    cluster = { name = "unit", namespace = "unit", image_name = "registry.local:5000/postgresql:18.1-system-trixie" }
  }
}

run "affinity_type_enum" {
  command = plan
  variables {
    cluster = { name = "unit", namespace = "unit", affinity = { pod_anti_affinity_type = "always" } }
  }
  expect_failures = [var.cluster]
}

run "postgresql_parameters_reject_module_setting" {
  command = plan
  variables {
    cluster = { name = "unit", namespace = "unit", postgresql_parameters = { work_mem = "8MB" } }
  }
  expect_failures = [var.cluster]
}

# Also rejected while the setting itself is unset.
run "postgresql_parameters_reject_wal_timeout" {
  command = plan
  variables {
    cluster = { name = "unit", namespace = "unit", postgresql_parameters = { wal_sender_timeout = "30s" } }
  }
  expect_failures = [var.cluster]
}

run "postgresql_parameters_reject_cnpg_managed" {
  command = plan
  variables {
    cluster = { name = "unit", namespace = "unit", postgresql_parameters = { shared_preload_libraries = "pg_stat_statements" } }
  }
  expect_failures = [var.cluster]
}

run "postgresql_parameters_ignore_case" {
  command = plan
  variables {
    cluster = { name = "unit", namespace = "unit", postgresql_parameters = { Work_Mem = "8MB" } }
  }
  expect_failures = [var.cluster]
}

run "postgresql_parameters_reject_null_value" {
  command = plan
  variables {
    cluster = { name = "unit", namespace = "unit", postgresql_parameters = { track_io_timing = null } }
  }
  expect_failures = [var.cluster]
}

# --- backup -------------------------------------------------------------------

run "backup_requires_bucket_and_keys" {
  command = plan
  variables {
    backup = { enabled = true, s3_bucket_name = "b", s3_access_key_id = "k" }
  }
  expect_failures = [var.backup]
}

run "backup_retention_format" {
  command = plan
  variables {
    backup = { enabled = true, s3_bucket_name = "b", s3_access_key_id = "k", s3_secret_access_key = "s", retention_policy = "30" }
  }
  expect_failures = [var.backup]
}

run "backup_retention_not_checked_when_disabled" {
  command = plan
  variables {
    backup = { enabled = false, retention_policy = "nonsense" }
  }
}

run "backup_method_enum" {
  command = plan
  variables {
    backup = { method = "volumeSnapshot" }
  }
  expect_failures = [var.backup]
}

run "backup_wal_compression_enum" {
  command = plan
  variables {
    backup = { wal_compression = "zstd" }
  }
  expect_failures = [var.backup]
}

run "backup_data_compression_enum" {
  command = plan
  variables {
    backup = { data_compression = "lz4" }
  }
  expect_failures = [var.backup]
}

run "backup_jobs_range" {
  command = plan
  variables {
    backup = { jobs = 9 }
  }
  expect_failures = [var.backup]
}

run "backup_target_enum" {
  command = plan
  variables {
    backup = { target = "standby" }
  }
  expect_failures = [var.backup]
}

# --- recovery -----------------------------------------------------------------

run "recovery_requires_source_server_name" {
  command = plan
  variables {
    databases = []
    recovery  = { enabled = true, s3_bucket_name = "b", credentials_secret = "creds" }
  }
  expect_failures = [var.recovery]
}

run "recovery_requires_bucket" {
  command = plan
  variables {
    databases = []
    recovery  = { enabled = true, source_server_name = "src", credentials_secret = "creds" }
  }
  expect_failures = [var.recovery]
}

run "recovery_requires_credentials" {
  command = plan
  variables {
    databases = []
    recovery  = { enabled = true, source_server_name = "src", s3_bucket_name = "b", s3_access_key_id = "k" }
  }
  expect_failures = [var.recovery]
}

run "recovery_at_most_one_target" {
  command = plan
  variables {
    databases = []
    recovery = {
      enabled     = true, source_server_name = "src", s3_bucket_name = "b", credentials_secret = "creds"
      target_time = "2026-11-13 09:30:00+00", target_lsn = "0/3000000"
    }
  }
  expect_failures = [var.recovery]
}

run "recovery_immediate_false_is_not_a_target" {
  command = plan
  variables {
    databases = []
    recovery = {
      enabled     = true, source_server_name = "src", s3_bucket_name = "b", credentials_secret = "creds"
      target_time = "2026-11-13 09:30:00+00", target_immediate = false
    }
  }
}

run "recovery_wal_max_parallel_min" {
  command = plan
  variables {
    databases = []
    recovery = {
      enabled          = true, source_server_name = "src", s3_bucket_name = "b", credentials_secret = "creds"
      wal_max_parallel = 0
    }
  }
  expect_failures = [var.recovery]
}

run "recovery_must_not_archive_into_source_folder" {
  command = plan
  variables {
    databases = []
    cluster   = { name = "src", namespace = "unit" }
    recovery  = { enabled = true, source_server_name = "src", s3_bucket_name = "b", credentials_secret = "creds" }
    backup    = { enabled = true, s3_bucket_name = "b", s3_access_key_id = "k", s3_secret_access_key = "s" }
  }
  expect_failures = [var.recovery]
}

run "recovery_into_same_bucket_other_folder_is_valid" {
  command = plan
  variables {
    databases = []
    cluster   = { name = "restored", namespace = "unit" }
    recovery  = { enabled = true, source_server_name = "src", s3_bucket_name = "b", credentials_secret = "creds" }
    backup    = { enabled = true, s3_bucket_name = "b", s3_access_key_id = "k", s3_secret_access_key = "s" }
  }
}

run "recovery_target_name_needs_backup_id" {
  command = plan
  variables {
    databases = []
    recovery = {
      enabled     = true, source_server_name = "src", s3_bucket_name = "b", credentials_secret = "creds"
      target_name = "mark"
    }
  }
  expect_failures = [var.recovery]
}

run "recovery_target_xid_needs_backup_id" {
  command = plan
  variables {
    databases = []
    recovery = {
      enabled    = true, source_server_name = "src", s3_bucket_name = "b", credentials_secret = "creds"
      target_xid = "750"
    }
  }
  expect_failures = [var.recovery]
}

run "recovery_target_immediate_needs_backup_id" {
  command = plan
  variables {
    databases = []
    recovery = {
      enabled          = true, source_server_name = "src", s3_bucket_name = "b", credentials_secret = "creds"
      target_immediate = true
    }
  }
  expect_failures = [var.recovery]
}
