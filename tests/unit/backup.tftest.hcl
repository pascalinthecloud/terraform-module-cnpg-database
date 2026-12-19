# Backup: disabled, in-tree barmanObjectStore and the Barman Cloud Plugin.

mock_provider "kubernetes" {}

variables {
  databases = [{ name = "app", owner = "app_user", password = "password123" }]
  cluster   = { name = "unit", namespace = "unit" }
}

run "disabled_creates_nothing" {
  command = plan
  assert {
    condition = (
      length(kubernetes_secret_v1.backup_credentials) == 0 &&
      length(kubernetes_role_v1.backup_secret_reader) == 0 &&
      length(kubernetes_role_binding_v1.backup_secret_reader) == 0 &&
      length(kubernetes_manifest.scheduled_backup) == 0 &&
      length(kubernetes_manifest.object_store) == 0
    )
    error_message = "Disabled backups must create no backup resources."
  }
}

run "in_tree" {
  command = plan
  variables {
    backup = {
      enabled              = true
      s3_endpoint_url      = "http://s3.example:9000"
      s3_bucket_name       = "backups"
      s3_access_key_id     = "key"
      s3_secret_access_key = "secret"
      retention_policy     = "7d"
      schedule             = "0 0 3 * * *"
      jobs                 = 4
      data_compression     = "bzip2"
      target               = "primary"
      immediate            = true
    }
  }

  assert {
    condition     = !contains(keys(kubernetes_manifest.cluster.manifest.spec), "plugins")
    error_message = "In-tree mode must not register the plugin."
  }
  assert {
    condition = kubernetes_manifest.cluster.manifest.spec.backup.barmanObjectStore.destinationPath == "s3://backups/" && (
      kubernetes_manifest.cluster.manifest.spec.backup.barmanObjectStore.endpointURL == "http://s3.example:9000"
    )
    error_message = "barmanObjectStore destination/endpoint wrong."
  }
  assert {
    condition     = kubernetes_manifest.cluster.manifest.spec.backup.barmanObjectStore.serverName == "unit"
    error_message = "serverName must be the cluster name."
  }
  assert {
    condition = kubernetes_manifest.cluster.manifest.spec.backup.barmanObjectStore.s3Credentials.accessKeyId.name == "unit-backup-credentials" && (
      kubernetes_manifest.cluster.manifest.spec.backup.barmanObjectStore.s3Credentials.secretAccessKey.key == "ACCESS_SECRET_KEY"
    )
    error_message = "s3Credentials must reference the module's credentials secret."
  }
  assert {
    condition = kubernetes_manifest.cluster.manifest.spec.backup.barmanObjectStore.data == {
      compression         = "bzip2"
      jobs                = 4
      immediateCheckpoint = false
    }
    error_message = "barmanObjectStore.data wrong."
  }
  assert {
    condition     = kubernetes_manifest.cluster.manifest.spec.backup.retentionPolicy == "7d" && kubernetes_manifest.cluster.manifest.spec.backup.target == "primary"
    error_message = "retentionPolicy/target wrong."
  }
  assert {
    condition     = length(kubernetes_manifest.object_store) == 0
    error_message = "In-tree mode must not create an ObjectStore."
  }
  assert {
    condition = kubernetes_manifest.scheduled_backup[0].manifest.spec.method == "barmanObjectStore" && (
      !contains(keys(kubernetes_manifest.scheduled_backup[0].manifest.spec), "pluginConfiguration")
    )
    error_message = "ScheduledBackup must use barmanObjectStore without pluginConfiguration."
  }
  assert {
    condition = kubernetes_manifest.scheduled_backup[0].manifest.spec.schedule == "0 0 3 * * *" && (
      kubernetes_manifest.scheduled_backup[0].manifest.spec.immediate == true
    )
    error_message = "ScheduledBackup schedule/immediate wrong."
  }
  assert {
    condition = kubernetes_role_v1.backup_secret_reader[0].rule[0].resource_names == toset(["unit-backup-credentials"]) && (
      kubernetes_role_binding_v1.backup_secret_reader[0].subject[0].name == "unit"
    )
    error_message = "RBAC must let the cluster's ServiceAccount read only the credentials secret."
  }
  assert {
    condition     = nonsensitive(output.backup_destination_path) == "s3://backups/" && nonsensitive(output.scheduled_backup_name) == "unit-scheduled"
    error_message = "Backup outputs wrong."
  }
}

run "in_tree_aws_endpoint_null" {
  command = plan
  variables {
    backup = { enabled = true, s3_bucket_name = "b", s3_access_key_id = "k", s3_secret_access_key = "s" }
  }
  assert {
    condition     = kubernetes_manifest.cluster.manifest.spec.backup.barmanObjectStore.endpointURL == null
    error_message = "An empty endpoint must map to null (AWS default)."
  }
}

run "plugin" {
  command = plan
  variables {
    backup = {
      enabled              = true
      method               = "plugin"
      s3_endpoint_url      = "http://s3.example:9000"
      s3_bucket_name       = "backups"
      s3_access_key_id     = "key"
      s3_secret_access_key = "secret"
      retention_policy     = "14d"
    }
  }

  assert {
    condition     = kubernetes_manifest.cluster.manifest.spec.backup == { target = "prefer-standby" }
    error_message = "Plugin mode must reduce spec.backup to the target."
  }
  assert {
    condition = kubernetes_manifest.cluster.manifest.spec.plugins == [{
      name          = "barman-cloud.cloudnative-pg.io"
      isWALArchiver = true
      parameters    = { barmanObjectName = "unit-backup", serverName = "unit" }
    }]
    error_message = "Plugin registration wrong."
  }
  assert {
    condition     = kubernetes_manifest.object_store[0].manifest.metadata.name == "unit-backup" && kubernetes_manifest.object_store[0].manifest.spec.retentionPolicy == "14d"
    error_message = "ObjectStore name/retention wrong."
  }
  assert {
    condition     = kubernetes_manifest.object_store[0].manifest.spec.configuration.destinationPath == "s3://backups/"
    error_message = "ObjectStore destination wrong."
  }
  assert {
    condition = kubernetes_manifest.scheduled_backup[0].manifest.spec.method == "plugin" && (
      kubernetes_manifest.scheduled_backup[0].manifest.spec.pluginConfiguration == { name = "barman-cloud.cloudnative-pg.io" }
    )
    error_message = "ScheduledBackup must use the plugin."
  }
  assert {
    condition     = output.backup_object_store_name == "unit-backup"
    error_message = "backup_object_store_name output wrong."
  }
}

run "no_scheduled_backup" {
  command = plan
  variables {
    backup = { enabled = true, s3_bucket_name = "b", s3_access_key_id = "k", s3_secret_access_key = "s", create_scheduled_backup = false }
  }
  assert {
    condition     = length(kubernetes_manifest.scheduled_backup) == 0 && length(kubernetes_secret_v1.backup_credentials) == 1
    error_message = "create_scheduled_backup = false must only skip the ScheduledBackup."
  }
}

run "compression_none_omitted_in_tree" {
  command = plan
  variables {
    backup = {
      enabled         = true, method = "barmanObjectStore", s3_bucket_name = "b", s3_access_key_id = "k", s3_secret_access_key = "s"
      wal_compression = "none", data_compression = "none"
    }
  }
  assert {
    condition     = !contains(keys(kubernetes_manifest.cluster.manifest.spec.backup.barmanObjectStore.wal), "compression") && !contains(keys(kubernetes_manifest.cluster.manifest.spec.backup.barmanObjectStore.data), "compression")
    error_message = "\"none\" must leave the compression key out: the CRD rejects it as a value."
  }
}

run "compression_none_omitted_plugin" {
  command = plan
  variables {
    backup = {
      enabled         = true, method = "plugin", s3_bucket_name = "b", s3_access_key_id = "k", s3_secret_access_key = "s"
      wal_compression = "none", data_compression = "none"
    }
  }
  assert {
    condition     = !contains(keys(kubernetes_manifest.object_store[0].manifest.spec.configuration.wal), "compression") && !contains(keys(kubernetes_manifest.object_store[0].manifest.spec.configuration.data), "compression")
    error_message = "\"none\" must leave the compression key out: the CRD rejects it as a value."
  }
}

run "default_schedule_is_daily" {
  command = plan
  variables {
    backup = { enabled = true, s3_bucket_name = "b", s3_access_key_id = "k", s3_secret_access_key = "s" }
  }
  assert {
    condition     = kubernetes_manifest.scheduled_backup[0].manifest.spec.schedule == "0 0 2 * * *"
    error_message = "The default must be 6-field cron: CNPG reads the 5-field \"0 2 * * *\" as every hour at minute 2."
  }
}
