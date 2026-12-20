# Shape of the Cluster manifest. The central rule: an optional setting that is
# unset is left OUT of the spec, never sent as null, because kubernetes_manifest
# sends an explicit null on update and the CNPG CRD rejects it.

mock_provider "kubernetes" {}

variables {
  databases = [{ name = "app", owner = "app_user", password = "password123" }]
  cluster   = { name = "unit", namespace = "unit" }
}

run "defaults" {
  command = plan

  assert {
    condition     = kubernetes_manifest.cluster.manifest.metadata.name == "unit" && kubernetes_manifest.cluster.manifest.metadata.namespace == "unit"
    error_message = "Cluster name/namespace not taken from var.cluster."
  }
  assert {
    condition     = kubernetes_manifest.cluster.manifest.spec.instances == 1
    error_message = "Default instances must be 1."
  }
  assert {
    condition     = kubernetes_manifest.cluster.manifest.spec.storage.storageClass == "longhorn" && kubernetes_manifest.cluster.manifest.spec.storage.size == "10Gi"
    error_message = "Default storage must be longhorn/10Gi."
  }
  assert {
    condition = length(setintersection(
      keys(kubernetes_manifest.cluster.manifest.spec),
      ["backup", "plugins", "walStorage", "switchoverDelay", "smartShutdownTimeout", "imageName", "priorityClassName", "affinity", "externalClusters"]
    )) == 0
    error_message = "Unset optional settings must be omitted from spec."
  }
  assert {
    condition     = kubernetes_manifest.cluster.manifest.spec.inheritedMetadata == null
    error_message = "inheritedMetadata must be null without inherited labels/annotations."
  }
  assert {
    condition     = !contains(keys(kubernetes_manifest.cluster.manifest.spec.resources), "limits")
    error_message = "resources.limits must be omitted when unset."
  }
  assert {
    condition     = kubernetes_manifest.cluster.manifest.spec.resources.requests.memory == "512Mi" && kubernetes_manifest.cluster.manifest.spec.resources.requests.cpu == "250m"
    error_message = "Default resource requests changed."
  }
  assert {
    condition     = kubernetes_manifest.cluster.manifest.spec.bootstrap.initdb.database == "postgres" && kubernetes_manifest.cluster.manifest.spec.bootstrap.initdb.owner == "postgres"
    error_message = "Default bootstrap must be initdb postgres/postgres."
  }
  assert {
    condition     = kubernetes_manifest.cluster.manifest.spec.monitoring.enablePodMonitor == true && length(kubernetes_manifest.pod_monitor) == 0
    error_message = "By default CNPG's own PodMonitor is enabled and no custom one is created."
  }
  assert {
    condition = kubernetes_manifest.cluster.manifest.spec.postgresql.parameters == {
      max_connections              = "100"
      shared_buffers               = "256MB"
      effective_cache_size         = "1GB"
      maintenance_work_mem         = "64MB"
      checkpoint_completion_target = "0.9"
      wal_buffers                  = "16MB"
      default_statistics_target    = "100"
      random_page_cost             = "1.1"
      effective_io_concurrency     = "200"
      work_mem                     = "2621kB"
      min_wal_size                 = "512MB"
      max_wal_size                 = "2GB"
      max_slot_wal_keep_size       = "10GB"
    }
    error_message = "Default PostgreSQL parameters changed: existing clusters would see a diff."
  }
}

run "optional_settings_set" {
  command = plan
  variables {
    cluster = {
      name                  = "unit"
      namespace             = "unit"
      instances             = 3
      storage_class         = "standard"
      storage_size          = "5Gi"
      switchover_delay      = 120
      image_name            = "ghcr.io/cloudnative-pg/postgresql:18.1-system-trixie"
      priority_class_name   = "tier-1"
      inherited_labels      = { team = "data" }
      inherited_annotations = { "example.com/owner" = "data" }
      resources = {
        requests = { memory = "1Gi", cpu = "500m" }
        limits   = { memory = "2Gi" }
      }
      postgresql_work_mem = "8MB"
    }
  }

  assert {
    condition     = kubernetes_manifest.cluster.manifest.spec.switchoverDelay == 120
    error_message = "switchoverDelay not set."
  }
  assert {
    condition     = kubernetes_manifest.cluster.manifest.spec.imageName == "ghcr.io/cloudnative-pg/postgresql:18.1-system-trixie"
    error_message = "imageName not set."
  }
  assert {
    condition     = kubernetes_manifest.cluster.manifest.spec.priorityClassName == "tier-1"
    error_message = "priorityClassName not set."
  }
  assert {
    condition     = kubernetes_manifest.cluster.manifest.spec.inheritedMetadata.labels.team == "data" && kubernetes_manifest.cluster.manifest.spec.inheritedMetadata.annotations["example.com/owner"] == "data"
    error_message = "inheritedMetadata not set."
  }
  assert {
    condition     = kubernetes_manifest.cluster.manifest.spec.resources.limits.memory == "2Gi"
    error_message = "resources.limits not set."
  }
  assert {
    condition     = kubernetes_manifest.cluster.manifest.spec.postgresql.parameters.work_mem == "8MB"
    error_message = "work_mem override not applied."
  }
  assert {
    condition     = kubernetes_manifest.cluster.manifest.spec.instances == 3 && kubernetes_manifest.cluster.manifest.spec.storage.size == "5Gi"
    error_message = "instances/storage overrides not applied."
  }
}

run "smart_shutdown_timeout_set" {
  command = plan
  variables {
    cluster = { name = "unit", namespace = "unit", smart_shutdown_timeout = 30 }
  }
  assert {
    condition     = kubernetes_manifest.cluster.manifest.spec.smartShutdownTimeout == 30
    error_message = "smartShutdownTimeout not set."
  }
}

run "smart_shutdown_timeout_zero_is_not_unset" {
  command = plan
  variables {
    cluster = { name = "unit", namespace = "unit", smart_shutdown_timeout = 0 }
  }
  assert {
    condition     = try(kubernetes_manifest.cluster.manifest.spec.smartShutdownTimeout == 0, false)
    error_message = "smart_shutdown_timeout = 0 must reach the spec."
  }
}

# The "defaults" run above pins the full parameter map, so it also covers that
# both timeouts are left out when unset.
run "wal_timeouts_set" {
  command = plan
  variables {
    cluster = {
      name                            = "unit"
      namespace                       = "unit"
      postgresql_wal_sender_timeout   = "30s"
      postgresql_wal_receiver_timeout = "45s"
    }
  }
  assert {
    condition     = kubernetes_manifest.cluster.manifest.spec.postgresql.parameters.wal_sender_timeout == "30s" && kubernetes_manifest.cluster.manifest.spec.postgresql.parameters.wal_receiver_timeout == "45s"
    error_message = "WAL timeouts not passed to spec.postgresql.parameters."
  }
  assert {
    condition     = kubernetes_manifest.cluster.manifest.spec.postgresql.parameters.max_connections == "100"
    error_message = "Setting the WAL timeouts must keep the other parameters."
  }
}

run "wal_timeouts_independent" {
  command = plan
  variables {
    cluster = { name = "unit", namespace = "unit", postgresql_wal_sender_timeout = "30s" }
  }
  assert {
    condition     = kubernetes_manifest.cluster.manifest.spec.postgresql.parameters.wal_sender_timeout == "30s" && !contains(keys(kubernetes_manifest.cluster.manifest.spec.postgresql.parameters), "wal_receiver_timeout")
    error_message = "Setting only one timeout must leave the other one out."
  }
}

run "postgresql_parameters_merged" {
  command = plan
  variables {
    cluster = {
      name                            = "unit"
      namespace                       = "unit"
      postgresql_wal_sender_timeout   = "30s"
      postgresql_wal_receiver_timeout = "45s"
      postgresql_parameters = {
        "pg_stat_statements.track" = "top"
        track_io_timing            = "on"
      }
    }
  }
  assert {
    condition     = kubernetes_manifest.cluster.manifest.spec.postgresql.parameters["pg_stat_statements.track"] == "top" && kubernetes_manifest.cluster.manifest.spec.postgresql.parameters["track_io_timing"] == "on"
    error_message = "postgresql_parameters not passed to spec.postgresql.parameters."
  }
  # Every setting of the module is set here, so this also pins the list of names that
  # postgresql_parameters rejects: a new setting must be added to it.
  assert {
    condition     = setsubtract(keys(kubernetes_manifest.cluster.manifest.spec.postgresql.parameters), ["pg_stat_statements.track", "track_io_timing"]) == toset(local.postgresql_module_parameters)
    error_message = "local.postgresql_module_parameters must list exactly the parameters the module sets itself."
  }
}

run "wal_storage_size_only" {
  command = plan
  variables {
    cluster = { name = "unit", namespace = "unit", storage_class = "standard", wal_storage = { size = "20Gi" } }
  }
  assert {
    condition     = kubernetes_manifest.cluster.manifest.spec.walStorage == { storageClass = "standard", size = "20Gi", resizeInUseVolumes = true }
    error_message = "wal_storage without a class must use the cluster's storage_class."
  }
  assert {
    condition     = kubernetes_manifest.cluster.manifest.spec.storage.size == "10Gi"
    error_message = "wal_storage must not change the data volume."
  }
}

run "wal_storage_own_class" {
  command = plan
  variables {
    cluster = { name = "unit", namespace = "unit", storage_class = "standard", wal_storage = { size = "20Gi", storage_class = "fast" } }
  }
  assert {
    condition     = kubernetes_manifest.cluster.manifest.spec.walStorage == { storageClass = "fast", size = "20Gi", resizeInUseVolumes = true } && kubernetes_manifest.cluster.manifest.spec.storage.storageClass == "standard"
    error_message = "wal_storage.storage_class must apply to the WAL volume only."
  }
}

run "inherited_labels_only" {
  command = plan
  variables {
    cluster = { name = "unit", namespace = "unit", inherited_labels = { team = "data" } }
  }
  assert {
    condition     = kubernetes_manifest.cluster.manifest.spec.inheritedMetadata.annotations == null
    error_message = "inheritedMetadata.annotations must be null when only labels are set."
  }
}

run "affinity_partial_fields_omitted" {
  command = plan
  variables {
    cluster = { name = "unit", namespace = "unit", affinity = { topology_key = "topology.kubernetes.io/zone" } }
  }
  assert {
    condition     = kubernetes_manifest.cluster.manifest.spec.affinity == { topologyKey = "topology.kubernetes.io/zone" }
    error_message = "Unset affinity fields must be left out."
  }
}

run "affinity_all_fields" {
  command = plan
  variables {
    cluster = {
      name     = "unit", namespace = "unit"
      affinity = { enable_pod_anti_affinity = false, topology_key = "kubernetes.io/hostname", pod_anti_affinity_type = "required" }
    }
  }
  assert {
    condition = kubernetes_manifest.cluster.manifest.spec.affinity == {
      enablePodAntiAffinity = false
      topologyKey           = "kubernetes.io/hostname"
      podAntiAffinityType   = "required"
    }
    error_message = "affinity fields not mapped (false must be kept)."
  }
}

run "pod_monitor_custom_labels" {
  command = plan
  variables {
    cluster = { name = "unit", namespace = "unit", pod_monitor_labels = { release = "prometheus" } }
    labels  = { app = "unit" }
  }
  assert {
    condition     = kubernetes_manifest.cluster.manifest.spec.monitoring.enablePodMonitor == false
    error_message = "CNPG's PodMonitor must be disabled when custom labels are set."
  }
  assert {
    condition     = length(kubernetes_manifest.pod_monitor) == 1
    error_message = "A custom PodMonitor must be created."
  }
  assert {
    condition     = kubernetes_manifest.pod_monitor[0].manifest.metadata.labels == tomap({ app = "unit", release = "prometheus" })
    error_message = "PodMonitor labels must merge var.labels and pod_monitor_labels."
  }
  assert {
    condition     = kubernetes_manifest.pod_monitor[0].manifest.spec.selector.matchLabels["cnpg.io/cluster"] == "unit"
    error_message = "PodMonitor must select the cluster's pods."
  }
}

run "pod_monitor_disabled" {
  command = plan
  variables {
    cluster = { name = "unit", namespace = "unit", enable_pod_monitor = false }
  }
  assert {
    condition     = kubernetes_manifest.cluster.manifest.spec.monitoring.enablePodMonitor == false && length(kubernetes_manifest.pod_monitor) == 0
    error_message = "enable_pod_monitor = false must disable monitoring without a custom PodMonitor."
  }
}

run "managed_roles_one_per_owner" {
  command = plan
  variables {
    databases = [
      { name = "app-a", owner = "shared_user", password = "password123" },
      { name = "app-b", owner = "shared_user", password = "password123" },
      { name = "app-c", owner = "other_user", password = "password456" },
    ]
  }
  assert {
    condition     = [for r in kubernetes_manifest.cluster.manifest.spec.managed.roles : r.name] == ["shared_user", "other_user"]
    error_message = "One managed role per distinct owner, in first-seen order."
  }
  assert {
    condition     = kubernetes_manifest.cluster.manifest.spec.managed.roles[0].passwordSecret.name == "app-a-user-password"
    error_message = "A shared owner must use the password secret of its first database."
  }
  assert {
    condition     = alltrue([for r in kubernetes_manifest.cluster.manifest.spec.managed.roles : r.login && r.inherit && r.ensure == "present"])
    error_message = "Managed roles must be login/inherit/present."
  }
}

run "empty_labels_omitted" {
  command = plan
  variables {
    backup = { enabled = true, method = "plugin", s3_bucket_name = "b", s3_access_key_id = "k", s3_secret_access_key = "s" }
  }
  assert {
    condition = alltrue([
      !contains(keys(kubernetes_manifest.cluster.manifest.metadata), "labels"),
      !contains(keys(kubernetes_manifest.database["app"].manifest.metadata), "labels"),
      !contains(keys(kubernetes_manifest.scheduled_backup[0].manifest.metadata), "labels"),
      !contains(keys(kubernetes_manifest.object_store[0].manifest.metadata), "labels"),
    ])
    error_message = "Empty labels must be left out of kubernetes_manifest metadata: the API server returns {} as null and the apply fails."
  }
}

run "labels_on_cluster" {
  command = plan
  variables {
    labels = { app = "unit", env = "test" }
  }
  assert {
    condition     = kubernetes_manifest.cluster.manifest.metadata.labels == tomap({ app = "unit", env = "test" })
    error_message = "var.labels not applied to the Cluster."
  }
}
