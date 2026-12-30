# Create the PostgreSQL cluster with managed roles
resource "kubernetes_manifest" "cluster" {
  depends_on = [kubernetes_secret_v1.database_password, kubernetes_manifest.object_store, kubernetes_secret_v1.recovery_credentials]

  # Ignore server-side defaults added by CNPG operator
  computed_fields = [
    "spec.postgresql.parameters",
    "spec.resources.limits",
    "spec.inheritedMetadata",
  ]

  manifest = {
    apiVersion = "postgresql.cnpg.io/v1"
    kind       = "Cluster"
    # labels omitted when empty, see local.manifest_labels
    metadata = merge({
      name      = var.cluster.name
      namespace = var.cluster.namespace
    }, local.manifest_labels)
    # spec is merged from fragments so that optional sections are omitted rather than
    # set to null: for an existing object kubernetes_manifest sends an explicit null,
    # which the CNPG CRD rejects ("spec.backup in body must be of type object").
    spec = merge({
      instances = var.cluster.instances

      # Inherited metadata for PVCs and other resources
      inheritedMetadata = length(var.cluster.inherited_labels) > 0 || length(var.cluster.inherited_annotations) > 0 ? {
        labels      = length(var.cluster.inherited_labels) > 0 ? var.cluster.inherited_labels : null
        annotations = length(var.cluster.inherited_annotations) > 0 ? var.cluster.inherited_annotations : null
      } : null

      # Resources
      resources = merge(
        {
          requests = var.cluster.resources.requests
        },
        var.cluster.resources.limits != null ? { limits = var.cluster.resources.limits } : {}
      )

      # Storage using configurable storage class
      storage = {
        storageClass = var.cluster.storage_class
        size         = var.cluster.storage_size
      }

      # PostgreSQL configuration
      postgresql = merge({
        parameters = merge(
          {
            max_connections              = var.cluster.postgresql_max_connections
            shared_buffers               = var.cluster.postgresql_shared_buffers
            effective_cache_size         = var.cluster.postgresql_effective_cache_size
            maintenance_work_mem         = var.cluster.postgresql_maintenance_work_mem
            checkpoint_completion_target = var.cluster.postgresql_checkpoint_completion_target
            wal_buffers                  = var.cluster.postgresql_wal_buffers
            default_statistics_target    = var.cluster.postgresql_default_statistics_target
            random_page_cost             = var.cluster.postgresql_random_page_cost
            effective_io_concurrency     = var.cluster.postgresql_effective_io_concurrency
            work_mem                     = var.cluster.postgresql_work_mem
            min_wal_size                 = var.cluster.postgresql_min_wal_size
            max_wal_size                 = var.cluster.postgresql_max_wal_size
            max_slot_wal_keep_size       = var.cluster.postgresql_max_slot_wal_keep_size
          },
          # wal_sender_timeout / wal_receiver_timeout: omitted unless set, so CNPG keeps
          # its 5s default. A 5s sender timeout drops a standby whose disk stalls briefly
          # under a heavy WAL burst; it then falls back to the (slow) archive and its slot
          # holds WAL on the primary. With asynchronous replication a longer value never delays
          # commits. With synchronous replication, commits can wait up to this long
          # for a hung synchronous standby.
          # The receiver timeout does not help there, and raising it can delay failover:
          # CNPG promotes a standby only once all WAL receivers have stopped.
          var.cluster.postgresql_wal_sender_timeout != null ? { wal_sender_timeout = var.cluster.postgresql_wal_sender_timeout } : {},
          var.cluster.postgresql_wal_receiver_timeout != null ? { wal_receiver_timeout = var.cluster.postgresql_wal_receiver_timeout } : {},
          # Everything else. The validation of var.cluster keeps this from overriding
          # a parameter set above.
          var.cluster.postgresql_parameters,
        )
        },
        # Omitted when empty, so clusters without such rules get no diff.
        length(local.pg_hba) > 0 ? { pg_hba = local.pg_hba } : {},
        length(var.cluster.postgresql_pg_ident) > 0 ? { pg_ident = var.cluster.postgresql_pg_ident } : {},
      )

      # Monitoring
      # When custom pod_monitor_labels are set, disable the auto-generated PodMonitor
      # and create a custom one (see below) with the desired labels instead.
      monitoring = {
        enablePodMonitor = length(var.cluster.pod_monitor_labels) > 0 ? false : var.cluster.enable_pod_monitor
      }

      # Managed roles - define users based on distinct database owners. Owners that log in
      # with a certificate are DatabaseRole objects instead (roles.tf); listed here as
      # well, CNPG would ignore the DatabaseRole.
      managed = {
        roles = [for owner in local.password_owners : {
          name    = owner
          ensure  = "present"
          login   = true
          inherit = true
          passwordSecret = {
            # Use the first database name associated with this owner.
            # This is safe because 'owner' comes from the databases list, so at least one database exists per owner.
            name = "${element([for db in local.password_databases : db.name if db.owner == owner], 0)}-user-password"
          }
        }]
      }

      },
      # spec.bootstrap: initdb for a new, empty cluster; recovery when the cluster is
      # restored from an object store. Recovery needs spec.externalClusters as well, so
      # both keys come from the same fragment. Selected by index so each shape keeps
      # its own type. Recovery is a one-time bootstrap: CNPG only reads it while
      # creating the cluster, never again.
      [
        {
          bootstrap = {
            initdb = {
              database = var.cluster.bootstrap_database
              owner    = var.cluster.bootstrap_owner
            }
          }
        },
        {
          bootstrap = {
            recovery = merge(
              { source = local.recovery_source_name },
              # recoveryTarget omitted entirely = recover to the end of the WAL archive
              length(local.recovery_target) > 0 ? { recoveryTarget = local.recovery_target } : {},
            )
          }
          externalClusters = [
            {
              name = local.recovery_source_name
              barmanObjectStore = {
                destinationPath = "s3://${var.recovery.s3_bucket_name}/"
                endpointURL     = var.recovery.s3_endpoint_url != "" ? var.recovery.s3_endpoint_url : null
                # The folder inside the bucket, i.e. the source cluster's serverName.
                serverName = local.recovery_source_name

                s3Credentials = {
                  accessKeyId = {
                    name = local.recovery_secret_name
                    key  = "ACCESS_KEY_ID"
                  }
                  secretAccessKey = {
                    name = local.recovery_secret_name
                    key  = "ACCESS_SECRET_KEY"
                  }
                }

                wal = {
                  maxParallel = var.recovery.wal_max_parallel
                }
              }
            }
          ]
        },
      ][local.recovery_enabled ? 1 : 0],
      # spec.walStorage: omitted unless set, so WAL stays on the data volume. Adding it
      # to an existing cluster recreates the instance pods one by one; CNPG rejects
      # removing it again. resizeInUseVolumes is the CRD default (true), spelled out
      # because the provider otherwise fails with "inconsistent result after apply" when
      # the section is added to an existing cluster. Selected by index so each shape
      # keeps its own type.
      [
        {},
        {
          walStorage = {
            storageClass = try(coalesce(var.cluster.wal_storage.storage_class, var.cluster.storage_class), null)
            size         = try(var.cluster.wal_storage.size, null)

            resizeInUseVolumes = true
          }
        },
      ][var.cluster.wal_storage != null ? 1 : 0],
      # spec.switchoverDelay: omitted unless set, so CNPG keeps its default (3600 s).
      # While it runs, a wedged old primary holds the primary lease and blocks the
      # failover target from promoting.
      var.cluster.switchover_delay != null ? { switchoverDelay = var.cluster.switchover_delay } : {},
      # spec.smartShutdownTimeout: omitted unless set; 0 is a real value (skip the smart
      # shutdown). CNPG writes its default into the spec once, at creation, so clusters
      # created before 1.31 keep 180 until it is set here. Changing it does not restart
      # the instances: it is only read when one is stopped.
      var.cluster.smart_shutdown_timeout != null ? { smartShutdownTimeout = var.cluster.smart_shutdown_timeout } : {},
      # spec.imageName: omitted unless set, so CNPG picks its default. That default
      # is written once, at creation: operator upgrades never move an existing
      # cluster to a newer PostgreSQL minor, so pin it to control minor upgrades.
      var.cluster.image_name != null ? { imageName = var.cluster.image_name } : {},
      # spec.priorityClassName: omitted unless set. Lets the instances preempt
      # lower-priority pods when a node is lost, instead of staying Pending.
      # Setting or changing it alone does NOT roll the instances: CNPG (1.30)
      # leaves priorityClassName out of its pod spec comparison. Running pods
      # keep their old priority until they are recreated (any other rollout,
      # a restart, a rebuild).
      var.cluster.priority_class_name != null ? { priorityClassName = var.cluster.priority_class_name } : {},
      # spec.affinity: omitted unless set, so CNPG keeps its default (preferred
      # anti-affinity on kubernetes.io/hostname). Unset fields are left out too.
      # With node-local storage an existing instance stays on its node: the new rule
      # only applies when an instance is rebuilt. Selected by index so each
      # shape keeps its own type.
      [
        {},
        {
          affinity = {
            for k, v in {
              enablePodAntiAffinity = try(var.cluster.affinity.enable_pod_anti_affinity, null)
              topologyKey           = try(var.cluster.affinity.topology_key, null)
              podAntiAffinityType   = try(var.cluster.affinity.pod_anti_affinity_type, null)
            } : k => v if v != null
          }
        },
      ][var.cluster.affinity != null ? 1 : 0],
      # spec.backup: omitted when backups are disabled; plugin mode keeps only the
      # target (the configuration lives in the ObjectStore); in-tree mode carries the
      # full barmanObjectStore block. Selected by index so each shape keeps its own type.
      [
        {},
        { backup = { target = var.backup.target } },
        {
          backup = {
            barmanObjectStore = {
              # S3 destination
              destinationPath = "s3://${var.backup.s3_bucket_name}/"
              endpointURL     = var.backup.s3_endpoint_url != "" ? var.backup.s3_endpoint_url : null
              serverName      = var.cluster.name

              # S3 credentials reference
              s3Credentials = {
                accessKeyId = {
                  name = local.backup_secret_name
                  key  = "ACCESS_KEY_ID"
                }
                secretAccessKey = {
                  name = local.backup_secret_name
                  key  = "ACCESS_SECRET_KEY"
                }
              }

              # WAL (Write-Ahead Log) configuration
              wal = merge({
                # WAL upload parallelism is intentionally limited to 2 to avoid excessive I/O/CPU pressure
                # and to follow CNPG/Barman recommendations. Data backup parallelism is configured separately
                # via var.backup.jobs in the "data" block below.
                maxParallel = 2
              }, local.backup_wal_compression)

              # Data backup configuration
              data = merge({
                jobs                = var.backup.jobs
                immediateCheckpoint = false
              }, local.backup_data_compression)
            }

            # Retention policy
            retentionPolicy = var.backup.retention_policy

            # Backup target
            target = var.backup.target
          }
        },
      ][local.backup_spec_index],
      # spec.plugins: the Barman Cloud Plugin as WAL archiver (backup.method = "plugin").
      # serverName pinned to the cluster name = the same object-store folder the
      # in-tree integration wrote to, so the WAL archive and backup catalog continue.
      [
        {},
        {
          plugins = [{
            name          = local.barman_plugin_name
            isWALArchiver = true
            parameters = {
              barmanObjectName = local.object_store_name
              serverName       = var.cluster.name
            }
          }]
        },
      ][local.backup_plugin ? 1 : 0],
    )
  }
}

# Custom PodMonitor with additional labels (e.g. for Prometheus Operator discovery)
# Created when pod_monitor_labels is set, replacing the CNPG auto-generated PodMonitor.
resource "kubernetes_manifest" "pod_monitor" {
  count = length(var.cluster.pod_monitor_labels) > 0 ? 1 : 0

  depends_on = [kubernetes_manifest.cluster]

  manifest = {
    apiVersion = "monitoring.coreos.com/v1"
    kind       = "PodMonitor"
    metadata = {
      name      = var.cluster.name
      namespace = var.cluster.namespace
      labels    = merge(var.labels, var.cluster.pod_monitor_labels)
    }
    spec = {
      selector = {
        matchLabels = {
          "cnpg.io/cluster" = var.cluster.name
        }
      }
      podMetricsEndpoints = [
        {
          port = "metrics"
        }
      ]
    }
  }
}
