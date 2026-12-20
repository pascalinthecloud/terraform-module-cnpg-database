# Terraform Module: CloudNative-PG Database

Terraform module for creating PostgreSQL databases in CloudNative-PG clusters with automatic user and secret management.

## Features

- 🔐 Automatic password secret creation with hot-reload support
- 📦 Database and user provisioned declaratively
- 🔌 Connection details secret for easy application integration
- 🧩 PostgreSQL extensions per database, created by the operator (e.g. pgvector)
- 🏷️ Customizable labels for all resources
- ✅ Input validation for security best practices
- 💾 S3-based backup configuration with CloudNativePG/Barman
- 📅 Automated scheduled backups with retention policies
- 🔄 Restore and Point-in-Time Recovery (PITR) from an object store

## Prerequisites

- CloudNative-PG operator 1.25 or later installed in your Kubernetes cluster (1.26 or later
  for `databases[].extensions`)
- For `backup.method = "plugin"`: the
  [Barman Cloud Plugin](https://cloudnative-pg.io/plugin-barman-cloud/)
- For `cluster.pod_monitor_labels`: the PodMonitor CRD of the Prometheus Operator. Without
  these labels the CRD is optional: CloudNativePG skips its own PodMonitor if it is missing

## Usage

### Basic Example

```hcl
module "my_app_database" {
  source = "github.com/pascalinthecloud/terraform-module-cnpg-database"

  databases = [{
    name     = "my-app"
    owner    = "my_app_user"
    password = var.database_password # Use a secure variable or secret manager
  }]

  cluster = {
    name      = "shared-postgres-prod"
    namespace = "databases-prod"
  }
}
```

### Complete Example with Labels

```hcl
module "my_app_database" {
  source = "github.com/pascalinthecloud/terraform-module-cnpg-database"

  databases = [{
    name     = "my-app"
    owner    = "my_app_user"
    password = var.database_password
  }]

  cluster = {
    name      = "shared-postgres-prod"
    namespace = "databases-prod"
  }

  labels = {
    app         = "my-app"
    environment = "production"
    managed-by  = "terraform"
  }
}
```

### Custom PostgreSQL Database Name

```hcl
module "my_app_database" {
  source = "github.com/pascalinthecloud/terraform-module-cnpg-database"

  databases = [{
    name             = "my-app"
    pg_database_name = "myapp_production" # Custom PostgreSQL database name
    owner            = "my_app_user"
    password         = var.database_password
  }]

  cluster = {
    name      = "shared-postgres-prod"
    namespace = "databases-prod"
  }
}
```

### Connection Secret in Different Namespace

```hcl
module "my_app_database" {
  source = "github.com/pascalinthecloud/terraform-module-cnpg-database"

  databases = [{
    name                        = "my-app"
    owner                       = "my_app_user"
    password                    = var.database_password
    connection_secret_namespace = "my-app-namespace" # Deploy connection secret to app namespace
  }]

  cluster = {
    name      = "shared-postgres-prod"
    namespace = "databases-prod"
  }
}
```

### PostgreSQL Extensions

The operator creates the listed extensions in the database as superuser (`Database`
`spec.extensions`, CloudNativePG 1.26 or later), so the owner role needs no
superuser rights for `CREATE EXTENSION`. The extension has to ship in the operand
image: the `standard` and `system` images of CloudNativePG carry pgvector, the
`minimal` image does not.

```hcl
module "my_app_database" {
  source = "github.com/pascalinthecloud/terraform-module-cnpg-database"

  databases = [{
    name     = "my-app"
    owner    = "my_app_user"
    password = var.database_password
    extensions = [
      { name = "vector" }, # pgvector, default version of the image
    ]
  }]

  cluster = {
    name       = "shared-postgres-prod"
    namespace  = "databases-prod"
    image_name = "ghcr.io/cloudnative-pg/postgresql:18.7-standard-trixie"
  }
}
```

`extensions` is left out of the `Database` spec when empty, so existing callers
get no diff. Adding an extension does not restart the instances. Set
`ensure = "absent"` to drop one: removing the entry only stops the operator from
managing it, the extension stays in the database. Without `version` the operator
installs the default version of the control file once and leaves it there when a
newer image brings a newer one; set `version` to run `ALTER EXTENSION ... UPDATE`.

### With S3 Backups Enabled

```hcl
module "my_app_database" {
  source = "github.com/pascalinthecloud/terraform-module-cnpg-database"

  databases = [{
    name     = "my-app"
    owner    = "my_app_user"
    password = var.database_password
  }]

  cluster = {
    name      = "shared-postgres-prod"
    namespace = "databases-prod"
  }

  # Enable S3 backups
  backup = {
    enabled              = true
    s3_endpoint_url      = "https://s3.amazonaws.com"  # Or your S3-compatible endpoint
    s3_bucket_name       = "my-postgres-backups"
    s3_access_key_id     = var.s3_access_key_id
    s3_secret_access_key = var.s3_secret_access_key
    retention_policy     = "30d"
    schedule             = "0 0 2 * * *"  # Daily at 2 AM UTC (CNPG uses 6-field cron: leading seconds)
    target               = "prefer-standby"
    wal_compression      = "gzip"
    data_compression     = "gzip"
  }

  labels = {
    app         = "my-app"
    environment = "production"
  }
}
```

### Backups via the Barman Cloud Plugin

CloudNativePG deprecated its in-tree Barman Cloud support in 1.26 and removes it in
1.32. Set `backup.method = "plugin"` to use the
[Barman Cloud Plugin](https://cloudnative-pg.io/plugin-barman-cloud/) instead
(the plugin must be installed in the cluster). The default stays
`"barmanObjectStore"`, so existing configurations produce no diff.

```hcl
  backup = {
    enabled              = true
    method               = "plugin"
    s3_endpoint_url      = "https://s3.amazonaws.com"
    s3_bucket_name       = "my-postgres-backups"
    s3_access_key_id     = var.s3_access_key_id
    s3_secret_access_key = var.s3_secret_access_key
    retention_policy     = "30d"
    schedule             = "0 0 2 * * *" # CNPG uses 6-field cron (leading seconds)
  }
```

In plugin mode the module creates an `ObjectStore` named `<cluster>-backup`
(the retention policy lives there), registers the plugin as the cluster's WAL
archiver with `serverName` = cluster name, reduces `spec.backup` on the Cluster to
just `target`, and switches the `ScheduledBackup` to `method: plugin`.

**Migrating an existing cluster:** changing `method` from `"barmanObjectStore"`
to `"plugin"` is the single atomic switch described in the
[upstream migration guide](https://cloudnative-pg.io/plugin-barman-cloud/docs/migration/).
The destination path and server name are unchanged, so the WAL archive and backup
catalog continue in place. The switch triggers a rolling restart of the
instances, because the plugin injects a sidecar.

### Instance Placement and Priority

By default CNPG prefers to put each instance on a different node
(`kubernetes.io/hostname`). If several nodes share a failure domain, such as VMs
on one hypervisor, spread over a zone label instead. Set a PriorityClass so the
instances can preempt less important pods when a node or zone is lost:

```hcl
module "my_app_database" {
  source = "github.com/pascalinthecloud/terraform-module-cnpg-database"

  cluster = {
    name      = "shared-postgres-prod"
    namespace = "databases-prod"
    instances = 3

    priority_class_name = "my-tier-1" # an existing PriorityClass

    affinity = {
      topology_key           = "topology.kubernetes.io/zone"
      pod_anti_affinity_type = "preferred" # or "required"
    }
  }
}
```

Both are left out of the `Cluster` spec when unset. Changing `affinity` rolls
the instances, replicas first and the primary last. Changing only
`priority_class_name` does not: CNPG (checked on 1.30) leaves the priority class
out of its pod comparison, so running instances keep their old priority until
they are recreated, by another rollout or a restart
(`kubectl cnpg restart <cluster>`).

The affinity only places pods: with node-local storage, an instance whose volume
is already bound to a node stays there until it is rebuilt.

`"required"` leaves an instance Pending when no zone is free, for example while
one zone is down for maintenance. Only use it with at least as many zones as
instances.

Changing `cluster.name` or `cluster.namespace` **replaces the cluster**: it is destroyed with its
volumes and an empty one is created.

### Shutdown Timeout

Before PostgreSQL stops, it can wait for clients to disconnect by themselves (a smart
shutdown). Connection pools rarely do, so the full timeout passes before the fast
shutdown starts. When the primary is restarted in place, for example during an operator
upgrade, that wait is downtime. `smart_shutdown_timeout` sets it in seconds, and `0`
skips it:

```hcl
  cluster = {
    # ...
    smart_shutdown_timeout = 0
  }
```

- **Set it explicitly on existing clusters.** CloudNativePG 1.31 changed the default from
  180 to 0, but only for new clusters. Clusters created before that keep the 180 stored in
  their spec, also after an operator upgrade. To shorten the restarts of an operator
  upgrade, apply the setting before it.
- **Changing it does not restart the instances.** It applies the next time one is stopped.
- **With `0`, open connections are cut right away** and running transactions are rolled
  back, so applications must reconnect.
- **Keep it below 1800.** CloudNativePG skips the smart shutdown when the timeout is not
  shorter than `stopDelay` (1800s by default, not configurable in this module).

It is left out of the `Cluster` spec when unset.

### Replication Timeouts

CloudNativePG sets `wal_sender_timeout` and `wal_receiver_timeout` to 5s. On
network block storage, a standby whose volume stalls for longer than that during a
heavy WAL burst (bulk loads) gets dropped by the primary, which logs
`terminating walsender process due to replication timeout`. The standby then catches
up from the much slower WAL archive while its replication slot keeps WAL on the
primary. Raise the sender timeout to ride out such stalls:

```hcl
  cluster = {
    # ...
    postgresql_wal_sender_timeout = "30s"
  }
```

This only helps with stalls shorter than the timeout, not with storage that is too
slow for the load. With asynchronous replication a longer value never delays commits.
With synchronous replication, commits can wait up to the timeout for a hung
synchronous standby.

**Leave `postgresql_wal_receiver_timeout` unset unless you need it.** It does not help
with a stalled standby: it is how a standby notices that the *primary* went silent.
CloudNativePG promotes a standby only once the WAL receivers of all standbys have
stopped, so after a node loss or network failure a longer value can delay the failover.

Both are left out of the `Cluster` spec when unset, so the CNPG default applies.
They take effect on reload, with no restart.

### Additional PostgreSQL Parameters

`postgresql_parameters` sets any PostgreSQL parameter that has no `postgresql_*` setting of
its own. For example, `pg_stat_statements` shows which queries are slow, and it stores
them without the values of their parameters:

```hcl
  cluster = {
    # ...
    postgresql_parameters = {
      "pg_stat_statements.track" = "top"
    }
  }
```

CloudNativePG [manages this extension itself](https://cloudnative-pg.io/documentation/current/postgresql_conf/#shared-preload-libraries):
as soon as a `pg_stat_statements.*` parameter is set, it loads the library and creates the
extension in every database that accepts connections. When the last such parameter is
removed, it drops the extension again. Do not also list it in `databases[].extensions`.

- **Enabling or disabling `pg_stat_statements` restarts every instance**, because it changes
  `shared_preload_libraries`. The primary is restarted in place: expect up to about
  3 minutes without it while open connections are drained, unless
  [`smart_shutdown_timeout`](#shutdown-timeout) is 0. Other parameters that PostgreSQL only reads at startup restart the
  instances too.
- **Rejected at plan time:** parameters with their own `postgresql_*` setting (use that
  instead), and parameters CloudNativePG manages itself, such as `shared_preload_libraries`,
  `listen_addresses`, `port` and `archive_command`.

### Separate WAL Volume

By default WAL shares a volume with the table data. During heavy write bursts the two
compete for I/O, and a WAL backlog can fill the data volume. `wal_storage` gives each
instance a second volume for WAL only:

```hcl
  cluster = {
    # ...
    wal_storage = {
      size          = "20Gi"
      storage_class = "fast-ssd" # optional, defaults to cluster.storage_class
    }
  }
```

- **It is permanent.** CloudNativePG rejects removing `walStorage` from an existing
  cluster, so the apply fails if you unset it again.
- **Adding it to an existing cluster recreates the instance pods** in a rolling update,
  with a brief interruption of the primary.
- **Size it generously.** PostgreSQL stops when the WAL volume is full. It must hold
  `postgresql_max_slot_wal_keep_size` (default 10GB) plus `postgresql_max_wal_size`
  (default 2GB), plus a reserve: WAL that cannot be archived is kept without a limit.
  CloudNativePG also rejects a volume that is not larger than `postgresql_max_wal_size`.
- **It does not help** when both volumes share a saturated storage backend, or when the
  node's disk or network bandwidth is the limit.

<!-- BEGIN_TF_DOCS -->
## Requirements

| Name | Version |
|------|---------|
| <a name="requirement_terraform"></a> [terraform](#requirement\_terraform) | >= 1.9.0 |
| <a name="requirement_kubernetes"></a> [kubernetes](#requirement\_kubernetes) | >= 2.8 |

## Providers

| Name | Version |
|------|---------|
| <a name="provider_kubernetes"></a> [kubernetes](#provider\_kubernetes) | >= 2.8 |

## Modules

No modules.

## Resources

| Name | Type |
|------|------|
| [kubernetes_manifest.cluster](https://registry.terraform.io/providers/hashicorp/kubernetes/latest/docs/resources/manifest) | resource |
| [kubernetes_manifest.database](https://registry.terraform.io/providers/hashicorp/kubernetes/latest/docs/resources/manifest) | resource |
| [kubernetes_manifest.object_store](https://registry.terraform.io/providers/hashicorp/kubernetes/latest/docs/resources/manifest) | resource |
| [kubernetes_manifest.pod_monitor](https://registry.terraform.io/providers/hashicorp/kubernetes/latest/docs/resources/manifest) | resource |
| [kubernetes_manifest.scheduled_backup](https://registry.terraform.io/providers/hashicorp/kubernetes/latest/docs/resources/manifest) | resource |
| [kubernetes_role_binding_v1.backup_secret_reader](https://registry.terraform.io/providers/hashicorp/kubernetes/latest/docs/resources/role_binding_v1) | resource |
| [kubernetes_role_binding_v1.recovery_secret_reader](https://registry.terraform.io/providers/hashicorp/kubernetes/latest/docs/resources/role_binding_v1) | resource |
| [kubernetes_role_v1.backup_secret_reader](https://registry.terraform.io/providers/hashicorp/kubernetes/latest/docs/resources/role_v1) | resource |
| [kubernetes_role_v1.recovery_secret_reader](https://registry.terraform.io/providers/hashicorp/kubernetes/latest/docs/resources/role_v1) | resource |
| [kubernetes_secret_v1.backup_credentials](https://registry.terraform.io/providers/hashicorp/kubernetes/latest/docs/resources/secret_v1) | resource |
| [kubernetes_secret_v1.connection](https://registry.terraform.io/providers/hashicorp/kubernetes/latest/docs/resources/secret_v1) | resource |
| [kubernetes_secret_v1.database_password](https://registry.terraform.io/providers/hashicorp/kubernetes/latest/docs/resources/secret_v1) | resource |
| [kubernetes_secret_v1.recovery_credentials](https://registry.terraform.io/providers/hashicorp/kubernetes/latest/docs/resources/secret_v1) | resource |

## Inputs

| Name | Description | Type | Default | Required |
|------|-------------|------|---------|:--------:|
| <a name="input_backup"></a> [backup](#input\_backup) | Backup configuration for S3-based backups using Barman | <pre>object({<br/>    enabled                 = optional(bool, false)<br/>    s3_endpoint_url         = optional(string, "")<br/>    s3_bucket_name          = optional(string, "")<br/>    s3_access_key_id        = optional(string, "")<br/>    s3_secret_access_key    = optional(string, "")<br/>    retention_policy        = optional(string, "30d")<br/>    schedule                = optional(string, "0 0 2 * * *") # 6-field cron, leading seconds: daily at 02:00 UTC<br/>    wal_compression         = optional(string, "gzip")<br/>    data_compression        = optional(string, "gzip")<br/>    jobs                    = optional(number, 2)<br/>    target                  = optional(string, "prefer-standby")<br/>    create_scheduled_backup = optional(bool, true)<br/>    immediate               = optional(bool, false)<br/>    # "barmanObjectStore" = in-tree Barman Cloud (deprecated in CNPG 1.26, removed in 1.32)<br/>    # "plugin"            = Barman Cloud Plugin (barman-cloud.cloudnative-pg.io), which must be installed<br/>    method = optional(string, "barmanObjectStore")<br/>  })</pre> | `{}` | no |
| <a name="input_cluster"></a> [cluster](#input\_cluster) | CloudNative-PG cluster configuration object | <pre>object({<br/>    name                                    = optional(string, "default-cluster")<br/>    namespace                               = optional(string, "default")<br/>    instances                               = optional(number, 1)<br/>    storage_class                           = optional(string, "longhorn") # Override with your cluster's available storage class<br/>    storage_size                            = optional(string, "10Gi")<br/>    inherited_labels                        = optional(map(string), {})<br/>    inherited_annotations                   = optional(map(string), {})<br/>    postgresql_max_connections              = optional(string, "100")<br/>    postgresql_shared_buffers               = optional(string, "256MB")<br/>    postgresql_effective_cache_size         = optional(string, "1GB")<br/>    postgresql_maintenance_work_mem         = optional(string, "64MB")<br/>    postgresql_checkpoint_completion_target = optional(string, "0.9")<br/>    postgresql_wal_buffers                  = optional(string, "16MB")<br/>    postgresql_default_statistics_target    = optional(string, "100")<br/>    postgresql_random_page_cost             = optional(string, "1.1")<br/>    postgresql_effective_io_concurrency     = optional(string, "200")<br/>    postgresql_work_mem                     = optional(string, "2621kB")<br/>    postgresql_min_wal_size                 = optional(string, "512MB")<br/>    postgresql_max_wal_size                 = optional(string, "2GB")<br/>    postgresql_max_slot_wal_keep_size       = optional(string, "10GB")  # Cap WAL kept for an inactive replication slot; -1 (unlimited) lets a down replica fill the primary and halt it<br/>    postgresql_wal_sender_timeout           = optional(string)          # wal_sender_timeout: primary drops a standby connection that sends no reply for this long; null = CNPG default (5s). Reload only, no restart<br/>    postgresql_wal_receiver_timeout         = optional(string)          # wal_receiver_timeout: standby drops a primary connection that sends nothing for this long; null = CNPG default (5s). Raising it can delay failover: CNPG waits for all WAL receivers to stop. Reload only, no restart<br/>    postgresql_parameters                   = optional(map(string), {}) # any other PostgreSQL parameter, e.g. { "pg_stat_statements.track" = "top" }; not for the postgresql_* settings above or parameters CNPG manages itself<br/>    bootstrap_database                      = optional(string, "postgres")<br/>    bootstrap_owner                         = optional(string, "postgres")<br/>    enable_pod_monitor                      = optional(bool, true)<br/>    pod_monitor_labels                      = optional(map(string), {})<br/>    switchover_delay                        = optional(number) # spec.switchoverDelay: seconds the old primary gets to shut down on a switchover/failover; null = CNPG default (3600)<br/>    smart_shutdown_timeout                  = optional(number) # spec.smartShutdownTimeout: seconds to wait for clients to disconnect before the fast shutdown, 0 = do not wait; null = CNPG default at creation (0 since CNPG 1.31, 180 before), existing clusters keep theirs. No restart<br/>    image_name                              = optional(string) # spec.imageName: PostgreSQL operand image, e.g. ghcr.io/cloudnative-pg/postgresql:18.6-system-trixie; null = CNPG default, fixed at creation<br/>    priority_class_name                     = optional(string) # spec.priorityClassName for the instance pods; null = no class (priority 0)<br/>    # spec.walStorage: separate volume for WAL. null = WAL stays on the data volume. Cannot be removed once set.<br/>    wal_storage = optional(object({<br/>      size          = string           # must hold max_slot_wal_keep_size + max_wal_size plus a reserve: PostgreSQL stops when it is full<br/>      storage_class = optional(string) # null = storage_class of the cluster<br/>    }))<br/>    # spec.affinity: instance pod placement. null = CNPG default (preferred anti-affinity on kubernetes.io/hostname).<br/>    affinity = optional(object({<br/>      enable_pod_anti_affinity = optional(bool)   # null = CNPG default (true)<br/>      topology_key             = optional(string) # e.g. topology.kubernetes.io/zone; null = kubernetes.io/hostname<br/>      pod_anti_affinity_type   = optional(string) # "preferred" or "required"; null = preferred<br/>    }))<br/>    resources = optional(object({<br/>      requests = optional(object({<br/>        memory = optional(string, "512Mi")<br/>        cpu    = optional(string, "250m")<br/>      }), {})<br/>      limits = optional(object({<br/>        memory = optional(string)<br/>        cpu    = optional(string)<br/>      }), null)<br/>    }), {})<br/>  })</pre> | `{}` | no |
| <a name="input_databases"></a> [databases](#input\_databases) | List of databases to create. Each object must have name, owner, password, and database\_reclaim\_policy.<br/>If the list is empty, the cluster will be created with no managed database users.<br/>Users can manually add roles to the cluster or add databases through this module later. | <pre>list(object({<br/>    name                        = string<br/>    owner                       = string<br/>    password                    = string<br/>    database_reclaim_policy     = optional(string, "retain")<br/>    pg_database_name            = optional(string, "")<br/>    create_connection_secret    = optional(bool, true)<br/>    connection_secret_namespace = optional(string, "")<br/>    # spec.extensions of the Database object: extensions the operator creates (or<br/>    # drops) in this database as superuser. Each must ship in the operand image.<br/>    # [] = none, and the key is left out of the spec.<br/>    extensions = optional(list(object({<br/>      name    = string<br/>      ensure  = optional(string, "present") # "present" or "absent"<br/>      version = optional(string)            # null = default_version of the control file, never updated<br/>      schema  = optional(string)            # null = the control file's schema, else the default creation schema<br/>    })), [])<br/>  }))</pre> | `[]` | no |
| <a name="input_labels"></a> [labels](#input\_labels) | Additional labels to add to all resources | `map(string)` | `{}` | no |
| <a name="input_recovery"></a> [recovery](#input\_recovery) | Bootstrap the cluster from an existing Barman object store instead of initdb - a DRP restore<br/>or a clone of another cluster. When enabled, spec.bootstrap.recovery plus spec.externalClusters<br/>replace spec.bootstrap.initdb, and var.cluster.bootstrap\_database/bootstrap\_owner are ignored.<br/><br/>Recovery only happens once, when the cluster is first created: changing these values afterwards<br/>does not re-run it, the cluster has to be destroyed and created again. Keep the recovery block<br/>for the lifetime of the restored cluster: CNPG rejects switching spec.bootstrap of an existing<br/>cluster back to initdb, so disabling recovery makes the apply fail.<br/><br/>Leave every target\_* and backup\_id unset to recover to the end of the WAL archive.<br/><br/>The restored cluster keeps the roles, passwords and databases of the source. Combine it with<br/>databases = [] so the module does not create Database objects or reset owner passwords on<br/>restored data. | <pre>object({<br/>    enabled = optional(bool, false)<br/><br/>    # serverName of the source cluster inside the object store - the folder the source<br/>    # archived into, which is the source cluster's own name unless it was overridden.<br/>    source_server_name = optional(string, "")<br/><br/>    # Source object store. The credentials only need read access.<br/>    s3_bucket_name       = optional(string, "")<br/>    s3_endpoint_url      = optional(string, "")<br/>    s3_access_key_id     = optional(string, "")<br/>    s3_secret_access_key = optional(string, "")<br/>    # Use an existing secret (keys ACCESS_KEY_ID / ACCESS_SECRET_KEY) instead of the<br/>    # access keys above, e.g. the backup credentials secret of the source cluster.<br/>    credentials_secret = optional(string, "")<br/><br/>    wal_max_parallel = optional(number, 2)<br/><br/>    # spec.bootstrap.recovery.recoveryTarget - at most one of these<br/>    target_time      = optional(string) # e.g. "2026-11-13 09:30:00+00"<br/>    target_lsn       = optional(string)<br/>    target_name      = optional(string)<br/>    target_xid       = optional(string)<br/>    target_tli       = optional(string) # target timeline: "latest" or a positive integer<br/>    target_immediate = optional(bool)   # stop as soon as a consistent state is reached<br/>    target_exclusive = optional(bool)   # CRD field "exclusive"; false (the CNPG default) is meaningful<br/>    backup_id        = optional(string)<br/>  })</pre> | `{}` | no |

## Outputs

| Name | Description |
|------|-------------|
| <a name="output_backup_destination_path"></a> [backup\_destination\_path](#output\_backup\_destination\_path) | S3 destination path for backups |
| <a name="output_backup_enabled"></a> [backup\_enabled](#output\_backup\_enabled) | Whether backups are configured for this cluster |
| <a name="output_backup_object_store_name"></a> [backup\_object\_store\_name](#output\_backup\_object\_store\_name) | Name of the Barman Cloud Plugin ObjectStore (null unless backup.method = "plugin") |
| <a name="output_backup_secret_name"></a> [backup\_secret\_name](#output\_backup\_secret\_name) | Name of the Kubernetes secret containing backup credentials |
| <a name="output_connection_host"></a> [connection\_host](#output\_connection\_host) | Database connection hostname |
| <a name="output_connection_port"></a> [connection\_port](#output\_connection\_port) | Database connection port |
| <a name="output_connection_secret_names"></a> [connection\_secret\_names](#output\_connection\_secret\_names) | Names of the Kubernetes secrets containing connection details |
| <a name="output_connection_uris"></a> [connection\_uris](#output\_connection\_uris) | Full PostgreSQL connection URIs for each database |
| <a name="output_database_names"></a> [database\_names](#output\_database\_names) | Names of the created databases in PostgreSQL |
| <a name="output_owner_usernames"></a> [owner\_usernames](#output\_owner\_usernames) | Usernames of the database owners |
| <a name="output_password_secret_names"></a> [password\_secret\_names](#output\_password\_secret\_names) | Names of the Kubernetes secrets containing the database passwords |
| <a name="output_recovery_credentials_secret_name"></a> [recovery\_credentials\_secret\_name](#output\_recovery\_credentials\_secret\_name) | Name of the Kubernetes secret holding the credentials for the source object store (null unless recovery is enabled) |
| <a name="output_recovery_enabled"></a> [recovery\_enabled](#output\_recovery\_enabled) | Whether the cluster was bootstrapped from an object store instead of initdb |
| <a name="output_recovery_source_server_name"></a> [recovery\_source\_server\_name](#output\_recovery\_source\_server\_name) | serverName in the object store the cluster was recovered from (null unless recovery is enabled) |
| <a name="output_scheduled_backup_name"></a> [scheduled\_backup\_name](#output\_scheduled\_backup\_name) | Name of the ScheduledBackup resource |
<!-- END_TF_DOCS -->

## Backup Configuration

This module supports S3-based backups using CloudNativePG's Barman integration.

### Prerequisites for Backups

1. **S3-Compatible Storage**: AWS S3, MinIO, or other S3-compatible storage
2. **S3 Bucket**: Pre-created bucket for storing backups
3. **S3 Credentials**: Access key ID and secret access key

### Backup Features

- **Continuous WAL Archiving**: Write-Ahead Logs continuously archived to S3
- **Scheduled Backups**: Automated backups based on cron schedule
- **Retention Policies**: Automatic cleanup of old backups
- **Compression**: Configurable compression (gzip, bzip2, snappy) or none
- **PITR**: Point-in-Time Recovery support

### Backup Configuration

The `backup` object accepts the following properties:

| Property | Description | Default | Required |
|----------|-------------|---------|----------|
| `enabled` | Enable S3 backups | `false` | No |
| `method` | `"barmanObjectStore"` (in-tree, removed in CloudNativePG 1.32) or `"plugin"` (Barman Cloud Plugin) | `"barmanObjectStore"` | No |
| `s3_endpoint_url` | S3 endpoint URL (empty for AWS S3) | `""` | When enabled |
| `s3_bucket_name` | S3 bucket name | `""` | When enabled |
| `s3_access_key_id` | S3 access key ID | `""` | When enabled |
| `s3_secret_access_key` | S3 secret access key | `""` | When enabled |
| `retention_policy` | Retention policy (e.g., "30d") | `"30d"` | No |
| `schedule` | 6-field cron schedule (leading seconds) | `"0 0 2 * * *"` | No |
| `wal_compression` | WAL compression: `gzip`, `bzip2`, `snappy` or `none` | `"gzip"` | No |
| `data_compression` | Data compression: `gzip`, `bzip2`, `snappy` or `none` | `"gzip"` | No |
| `jobs` | Parallel backup jobs (1 to 8) | `2` | No |
| `target` | Backup target instance: `primary` or `prefer-standby` | `"prefer-standby"` | No |
| `create_scheduled_backup` | Create ScheduledBackup resource | `true` | No |
| `immediate` | Take immediate backup on creation | `false` | No |

### What Gets Created for Backups

When `backup.enabled = true`, the module creates:

1. **Kubernetes Secret**: Stores S3 credentials securely
2. **RBAC Role**: Allows cluster service account to read backup credentials
3. **RBAC RoleBinding**: Binds the role to the cluster's service account
4. **Backup Config**: the Barman object store in the cluster spec, or with `method = "plugin"` an
   `ObjectStore` resource and the plugin entry in the cluster spec
5. **ScheduledBackup Resource**: Creates automated backup schedule (if `create_scheduled_backup = true`)

### Backup Schedule Examples

CloudNativePG schedules use **6-field cron** with a leading seconds field
(`sec min hour day month weekday`). A 5-field expression is read with the fields
shifted, so `"0 2 * * *"` runs hourly at minute 2, not daily at 02:00.

```hcl
# Daily at 2 AM UTC
backup = {
  schedule = "0 0 2 * * *"
}

# Every 6 hours
backup = {
  schedule = "0 0 */6 * * *"
}

# Weekly on Sunday at 3 AM
backup = {
  schedule = "0 0 3 * * 0"
}

# Monthly on the 1st at 1 AM
backup = {
  schedule = "0 0 1 1 * *"
}
```

### Monitoring Backups

Check backup status:

```bash
# List all backups
kubectl get backups -n <namespace>

# Check scheduled backup
kubectl get scheduledbackup -n <namespace>

# Describe backup details
kubectl describe backup <backup-name> -n <namespace>

# View cluster backup status
kubectl describe cluster <cluster-name> -n <namespace>
```

### Restore and Point-in-Time Recovery (PITR)

`recovery` bootstraps a **new** cluster from an object store instead of `initdb`: the module
writes `spec.bootstrap.recovery` plus the matching `spec.externalClusters` entry and CloudNativePG
fetches the base backup and replays WAL. Use it to rehearse a restore (DRP), to clone a cluster, or
to actually recover one.

Recovery is a one-time bootstrap. CloudNativePG reads it while the cluster is created and never
again - to restore again, the cluster has to be destroyed and recreated.

**Keep the `recovery` block for as long as the restored cluster exists.** Removing it would switch
`spec.bootstrap` back to `initdb`, which CloudNativePG rejects on an existing cluster ("Only one
bootstrap method can be specified at a time"). The failed apply leaves the cluster and its data
alone; putting the block back makes the plan clean again.

Recovery still reads the object store through CloudNativePG's in-tree Barman Cloud support, also
for backups taken with the plugin. CloudNativePG 1.32 removes that support.

```hcl
module "restore" {
  source = "github.com/pascalinthecloud/terraform-module-cnpg-database?ref=v0.6.0"

  # No Database objects and no managed roles: the restored data already carries
  # the source cluster's databases, owners and passwords.
  databases = []

  cluster = {
    name          = "postgres-cluster-prod-restore" # must differ from the source
    namespace     = "cnpg-system"
    instances     = 1
    storage_class = "csi-cinder-classic-luks"
    storage_size  = "20Gi"
    # Same PostgreSQL major as the source; a restore cannot cross major versions.
    image_name = "ghcr.io/cloudnative-pg/postgresql:18.6-system-trixie"
  }

  recovery = {
    enabled            = true
    source_server_name = "postgres-cluster-prod" # the folder in the bucket
    s3_bucket_name     = "my-backup-bucket"
    s3_endpoint_url    = "https://s3.example.net/"
    # Either an existing secret with ACCESS_KEY_ID / ACCESS_SECRET_KEY ...
    credentials_secret = "postgres-cluster-prod-backup-credentials"
    # ... or s3_access_key_id + s3_secret_access_key, which the module puts into
    # a "<cluster name>-recovery-credentials" secret of its own.
  }

  # backup is left disabled on purpose: see the warning below.
}
```

Point in time instead of "end of the WAL archive":

```hcl
recovery = {
  enabled            = true
  source_server_name = "postgres-cluster-prod"
  s3_bucket_name     = "my-backup-bucket"
  credentials_secret = "postgres-cluster-prod-backup-credentials"
  target_time        = "2026-11-13 09:30:00+00"
}
```

At most one target may be set - `target_time`, `target_lsn`, `target_name`, `target_xid` or
`target_immediate = true` (stop as soon as the base backup is consistent). `backup_id` picks the
base backup to start from (`.status.backupId` of the `Backup`); it is required with `target_name`,
`target_xid` and `target_immediate`, and optional otherwise. It may be combined with a target, as may `target_tli` (the timeline,
`"latest"` or a number). With none of them set, recovery replays to the end of the WAL archive.

`target_immediate = false` is not a target - it is simply left out. `target_exclusive` maps to the
CRD field `exclusive` and is passed through either way: `true` stops *before* the target, `false`
(the CloudNativePG default) includes it.

> ⚠️ **Never let a restored cluster archive into the folder it recovered from.** With `backup`
> enabled the cluster archives under `serverName = cluster.name`, so a restored cluster must carry a
> different name than `recovery.source_server_name` - otherwise it overwrites the source's own
> backup catalog. The module refuses that combination, but only when both point at the same bucket;
> the safe default for a restore drill is to leave `backup.enabled = false`.

Things worth knowing:

- **Same major version.** The operand image must be the same PostgreSQL major as the source.
- **Credentials.** Read access to the object store is enough.
- **Watch it come up:** `kubectl get cluster <name> -n <ns> -w`, and the `<name>-full-recovery` job
  holds the restore log (CloudNativePG 1.31 and later: an init container of the instance pod). `kubectl describe cluster` shows the recovery target it used.
- **Clean up a drill cluster** by removing the module block and applying - the PVCs go with it.

See the [CloudNativePG recovery documentation](https://cloudnative-pg.io/documentation/current/recovery/)
for the full picture.

## Connection Details Secret

When `create_connection_secret = true` (default), the module creates a secret with the following keys:

- `host` - Database hostname
- `port` - Database port (5432)
- `database` - Database name
- `username` - Database username
- `password` - Database password
- `uri` - Full connection URI

Example usage in a pod:

```yaml
env:
  - name: DATABASE_HOST
    valueFrom:
      secretKeyRef:
        name: my-app-db-connection
        key: host
  - name: DATABASE_URL
    valueFrom:
      secretKeyRef:
        name: my-app-db-connection
        key: uri
```

## How It Works

1. **Password Secret**: Creates a `kubernetes.io/basic-auth` secret with the `cnpg.io/reload` label for hot password updates
2. **Cluster**: Creates the CloudNative-PG `Cluster` with one managed role per database owner
3. **Database**: Creates a CloudNative-PG `Database` resource per database, which triggers its creation
4. **Connection Secret**: Optionally creates a connection details secret for application use

The CloudNative-PG operator reconciles the managed role in the cluster and creates the database with the specified owner.

## Security Best Practices

- Always use a secure method to provide passwords (e.g., Terraform variables with encryption, secret managers)
- Never commit passwords to version control
- Use strong passwords (minimum 8 characters enforced by validation)
- Consider using Kubernetes RBAC to restrict access to password secrets

## Manual Changes to the Cluster

- A field changed with `kubectl` shows up in the next plan, but the apply stops with
  `There was a field manager conflict` instead of overwriting it. Set the field back to the
  configured value with `kubectl`, then apply again.
- **Not detected:** manual changes to `spec.postgresql.parameters`, `spec.resources.limits` and
  `spec.inheritedMetadata`. CloudNativePG adds its own values there, so the module has to ignore
  differences. Changes made through the module are applied normally.

## Testing

The module has two test suites (see the [Makefile](Makefile)):

- **Unit tests** ([tests/unit](tests/unit)): `terraform test` / `tofu test` with a mocked
  Kubernetes provider. They check every input validation and the exact shape of the
  generated manifests, including that unset options are left out of the spec. No
  cluster needed; they run in seconds.

  ```bash
  make test-unit            # TF=terraform or TF=tofu
  ```

- **Integration tests** ([tests/integration](tests/integration)): Go and
  [Terratest](https://terratest.gruntwork.io/) against a local
  [kind](https://kind.sigs.k8s.io/) cluster with CloudNativePG, the Barman Cloud Plugin,
  cert-manager, the PodMonitor CRD and an S3-compatible object store
  ([versitygw](https://github.com/versity/versitygw)). Every scenario runs in its own
  namespace, checks the result in Kubernetes and in PostgreSQL, and requires an empty
  plan after each apply. The scenarios cover databases and secrets, day-2 changes
  (parameters, extensions, password rotation, reclaim policies, scaling), every
  optional Cluster setting being set and removed again, a PostgreSQL minor upgrade, the
  in-tree → plugin → disabled backup path, a full restore and every kind of recovery target, and an upgrade from the last release
  that must not change existing objects. They also rotate and revoke S3 keys, enforce the
  retention policy on backdated backups, and change objects by hand to check for drift.

  ```bash
  make kind-up              # needs Docker; kubeconfig goes to .kind/kubeconfig
  make test-integration     # RUN=TestRecovery for one test, KEEP_ON_FAILURE=1 to debug
  make kind-down
  ```

  Upgrading the operator under a running cluster affects the whole kind cluster, so that test
  only runs on request, on a cluster with the older version:

  ```bash
  CNPG_VERSION=1.30.3 make kind-up
  make test-integration RUN=TestOperatorUpgrade OPERATOR_UPGRADE_TO=1.31.0
  ```

  `CNPG_VERSION=1.30.3 make kind-up` installs another operator version. The versions of
  the test environment are pinned in [tests/versions.sh](tests/versions.sh).

CI ([.github/workflows/tests.yaml](.github/workflows/tests.yaml)) runs the unit tests with
Terraform and OpenTofu, and the integration tests against the last two CloudNativePG
minor releases, an operator upgrade between them, and the oldest supported Terraform and
Kubernetes provider versions.

## License

MIT

## Author

Pascal Toepke
