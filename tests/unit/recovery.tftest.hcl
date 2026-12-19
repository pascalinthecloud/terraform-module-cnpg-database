# Recovery bootstrap (spec.bootstrap.recovery + spec.externalClusters).

mock_provider "kubernetes" {}

variables {
  databases = []
  cluster   = { name = "restored", namespace = "unit" }
  recovery = {
    enabled              = true
    source_server_name   = "source"
    s3_bucket_name       = "backups"
    s3_endpoint_url      = "http://s3.example:9000"
    s3_access_key_id     = "key"
    s3_secret_access_key = "secret"
  }
}

run "end_of_archive" {
  command = plan

  assert {
    condition     = kubernetes_manifest.cluster.manifest.spec.bootstrap == { recovery = { source = "source" } }
    error_message = "Without a target, recovery must have no recoveryTarget and no initdb."
  }
  assert {
    condition     = length(kubernetes_manifest.cluster.manifest.spec.externalClusters) == 1 && kubernetes_manifest.cluster.manifest.spec.externalClusters[0].name == "source"
    error_message = "externalClusters must hold the source."
  }
  assert {
    condition = kubernetes_manifest.cluster.manifest.spec.externalClusters[0].barmanObjectStore.destinationPath == "s3://backups/" && (
      kubernetes_manifest.cluster.manifest.spec.externalClusters[0].barmanObjectStore.serverName == "source"
    )
    error_message = "Source object store destination/serverName wrong."
  }
  assert {
    condition     = kubernetes_manifest.cluster.manifest.spec.externalClusters[0].barmanObjectStore.s3Credentials.accessKeyId.name == "restored-recovery-credentials"
    error_message = "Recovery must use the module-created credentials secret."
  }
  assert {
    condition     = length(kubernetes_secret_v1.recovery_credentials) == 1 && length(kubernetes_role_v1.recovery_secret_reader) == 1
    error_message = "Recovery credentials secret and RBAC must be created."
  }
  assert {
    condition     = output.recovery_enabled && output.recovery_source_server_name == "source" && output.recovery_credentials_secret_name == "restored-recovery-credentials"
    error_message = "Recovery outputs wrong."
  }
}

run "existing_credentials_secret" {
  command = plan
  variables {
    recovery = {
      enabled            = true
      source_server_name = "source"
      s3_bucket_name     = "backups"
      credentials_secret = "source-backup-credentials"
    }
  }
  assert {
    condition     = length(kubernetes_secret_v1.recovery_credentials) == 0 && length(kubernetes_role_v1.recovery_secret_reader) == 0
    error_message = "An existing credentials secret must not create a secret or RBAC."
  }
  assert {
    condition     = kubernetes_manifest.cluster.manifest.spec.externalClusters[0].barmanObjectStore.s3Credentials.secretAccessKey.name == "source-backup-credentials"
    error_message = "credentials_secret must be referenced."
  }
  assert {
    condition     = kubernetes_manifest.cluster.manifest.spec.externalClusters[0].barmanObjectStore.endpointURL == null
    error_message = "An empty endpoint must map to null."
  }
}

run "pitr_target_time" {
  command = plan
  variables {
    recovery = {
      enabled            = true
      source_server_name = "source"
      s3_bucket_name     = "backups"
      credentials_secret = "creds"
      target_time        = "2026-11-13 09:30:00+00"
      target_exclusive   = false
      target_immediate   = false
      target_tli         = "latest"
      backup_id          = "20261113T000000"
    }
  }
  assert {
    condition = kubernetes_manifest.cluster.manifest.spec.bootstrap.recovery.recoveryTarget == {
      targetTime = "2026-11-13 09:30:00+00"
      exclusive  = false
      targetTLI  = "latest"
      backupID   = "20261113T000000"
    }
    error_message = "recoveryTarget must keep exclusive=false and drop targetImmediate=false."
  }
}

run "pitr_each_target_key" {
  command = plan
  variables {
    recovery = {
      enabled    = true, source_server_name = "source", s3_bucket_name = "backups", credentials_secret = "creds"
      target_lsn = "0/3000060"
    }
  }
  assert {
    condition     = kubernetes_manifest.cluster.manifest.spec.bootstrap.recovery.recoveryTarget == { targetLSN = "0/3000060" }
    error_message = "target_lsn must map to targetLSN."
  }
}

run "pitr_immediate" {
  command = plan
  variables {
    recovery = {
      enabled          = true, source_server_name = "source", s3_bucket_name = "backups", credentials_secret = "creds"
      target_immediate = true, backup_id = "20261113T000000"
    }
  }
  assert {
    condition     = kubernetes_manifest.cluster.manifest.spec.bootstrap.recovery.recoveryTarget == { targetImmediate = true, backupID = "20261113T000000" }
    error_message = "target_immediate = true must map to targetImmediate."
  }
}

run "recovery_with_own_backups" {
  command = plan
  variables {
    backup = { enabled = true, method = "plugin", s3_bucket_name = "backups", s3_access_key_id = "k", s3_secret_access_key = "s" }
  }
  assert {
    condition     = kubernetes_manifest.cluster.manifest.spec.plugins[0].parameters.serverName == "restored"
    error_message = "The restored cluster must archive under its own name."
  }
}
