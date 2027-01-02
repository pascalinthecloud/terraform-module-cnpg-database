# Terraform Module: CloudNative-PG Database

OpenTofu/Terraform module for PostgreSQL on Kubernetes with the
[CloudNativePG](https://cloudnative-pg.io/) operator: a cluster, its databases and owners,
and the secrets applications need to connect.

**Documentation: [pascalinthecloud.github.io/terraform-module-cnpg-database](https://pascalinthecloud.github.io/terraform-module-cnpg-database/)**

## Features

- 🔐 Automatic password secret creation with hot-reload support
- 📜 Client certificates instead of passwords, issued and renewed by the operator
- 📦 Database and user provisioned declaratively
- 🔌 Connection details secret for easy application integration
- 🧩 PostgreSQL extensions per database, created by the operator (e.g. pgvector)
- ⚙️ Storage, separate WAL volume, PostgreSQL parameters, pod placement and timeouts
- 💾 S3 backups through in-tree Barman Cloud or the Barman Cloud Plugin
- 🔄 Restore and Point-in-Time Recovery (PITR) from an object store
- ✅ Input validation that catches mistakes at plan time

## Usage

Requires the CloudNativePG operator (1.25 or later, 1.30 for client certificates) in your Kubernetes cluster and an
existing namespace.

```hcl
module "my_app_database" {
  source = "github.com/pascalinthecloud/terraform-module-cnpg-database?ref=v0.8.0" # x-release-please-version

  databases = [{
    name     = "my-app"
    owner    = "my_app_user"
    password = var.database_password
  }]

  cluster = {
    name      = "shared-postgres-prod"
    namespace = "databases-prod"
  }
}
```

The connection details end up in the secret `my-app-db-connection`. See
[Getting started](https://pascalinthecloud.github.io/terraform-module-cnpg-database/getting-started/) for the full walkthrough.

> [!WARNING]
> CloudNativePG 1.32 removes its in-tree Barman Cloud support. Switch backups to
> `backup.method = "plugin"` before upgrading the operator; recovery needs CloudNativePG
> 1.31 or earlier for now. See [Backups](https://pascalinthecloud.github.io/terraform-module-cnpg-database/guides/backups/#choose-a-method) and
> [Recovery](https://pascalinthecloud.github.io/terraform-module-cnpg-database/guides/recovery/).

## Documentation

- [Databases and secrets](https://pascalinthecloud.github.io/terraform-module-cnpg-database/guides/databases/): owners, connection secrets, extensions
- [Authentication](https://pascalinthecloud.github.io/terraform-module-cnpg-database/guides/authentication/): client certificates, `pg_hba` rules
- [Cluster configuration](https://pascalinthecloud.github.io/terraform-module-cnpg-database/guides/cluster/): high availability, storage, parameters,
  image, timeouts, monitoring
- [Backups](https://pascalinthecloud.github.io/terraform-module-cnpg-database/guides/backups/) and [Recovery](https://pascalinthecloud.github.io/terraform-module-cnpg-database/guides/recovery/)
- [Inputs](https://pascalinthecloud.github.io/terraform-module-cnpg-database/reference/inputs/) and [Outputs](https://pascalinthecloud.github.io/terraform-module-cnpg-database/reference/outputs/), also
  generated below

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
| [kubernetes_manifest.certificate_sync_push](https://registry.terraform.io/providers/hashicorp/kubernetes/latest/docs/resources/manifest) | resource |
| [kubernetes_manifest.certificate_sync_role](https://registry.terraform.io/providers/hashicorp/kubernetes/latest/docs/resources/manifest) | resource |
| [kubernetes_manifest.certificate_sync_role_binding](https://registry.terraform.io/providers/hashicorp/kubernetes/latest/docs/resources/manifest) | resource |
| [kubernetes_manifest.certificate_sync_service_account](https://registry.terraform.io/providers/hashicorp/kubernetes/latest/docs/resources/manifest) | resource |
| [kubernetes_manifest.certificate_sync_store](https://registry.terraform.io/providers/hashicorp/kubernetes/latest/docs/resources/manifest) | resource |
| [kubernetes_manifest.cluster](https://registry.terraform.io/providers/hashicorp/kubernetes/latest/docs/resources/manifest) | resource |
| [kubernetes_manifest.database](https://registry.terraform.io/providers/hashicorp/kubernetes/latest/docs/resources/manifest) | resource |
| [kubernetes_manifest.database_role](https://registry.terraform.io/providers/hashicorp/kubernetes/latest/docs/resources/manifest) | resource |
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
| <a name="input_cluster"></a> [cluster](#input\_cluster) | CloudNative-PG cluster configuration object | <pre>object({<br/>    name                                    = optional(string, "default-cluster")<br/>    namespace                               = optional(string, "default")<br/>    instances                               = optional(number, 1)<br/>    storage_class                           = optional(string, "longhorn") # Override with your cluster's available storage class<br/>    storage_size                            = optional(string, "10Gi")<br/>    inherited_labels                        = optional(map(string), {})<br/>    inherited_annotations                   = optional(map(string), {})<br/>    postgresql_max_connections              = optional(string, "100")<br/>    postgresql_shared_buffers               = optional(string, "256MB")<br/>    postgresql_effective_cache_size         = optional(string, "1GB")<br/>    postgresql_maintenance_work_mem         = optional(string, "64MB")<br/>    postgresql_checkpoint_completion_target = optional(string, "0.9")<br/>    postgresql_wal_buffers                  = optional(string, "16MB")<br/>    postgresql_default_statistics_target    = optional(string, "100")<br/>    postgresql_random_page_cost             = optional(string, "1.1")<br/>    postgresql_effective_io_concurrency     = optional(string, "200")<br/>    postgresql_work_mem                     = optional(string, "2621kB")<br/>    postgresql_min_wal_size                 = optional(string, "512MB")<br/>    postgresql_max_wal_size                 = optional(string, "2GB")<br/>    postgresql_max_slot_wal_keep_size       = optional(string, "10GB")   # Cap WAL kept for an inactive replication slot; -1 (unlimited) lets a down replica fill the primary and halt it<br/>    postgresql_wal_sender_timeout           = optional(string)           # wal_sender_timeout: primary drops a standby connection that sends no reply for this long; null = CNPG default (5s). Reload only, no restart<br/>    postgresql_wal_receiver_timeout         = optional(string)           # wal_receiver_timeout: standby drops a primary connection that sends nothing for this long; null = CNPG default (5s). Raising it can delay failover: CNPG waits for all WAL receivers to stop. Reload only, no restart<br/>    postgresql_parameters                   = optional(map(string), {})  # any other PostgreSQL parameter, e.g. { "pg_stat_statements.track" = "top" }; not for the postgresql_* settings above or parameters CNPG manages itself<br/>    postgresql_pg_hba                       = optional(list(string), []) # spec.postgresql.pg_hba: client authentication rules, first match wins. Placed after the rules the module adds for certificate owners, before CNPG's default (password for everyone). Reload only, no restart<br/>    postgresql_pg_ident                     = optional(list(string), []) # spec.postgresql.pg_ident: user name maps for pg_hba rules with map=... Reload only, no restart<br/>    client_certificate_sync                 = optional(bool, false)      # copy the client certificates to connection_secret_namespace with the External Secrets Operator, which must be installed<br/>    bootstrap_database                      = optional(string, "postgres")<br/>    bootstrap_owner                         = optional(string, "postgres")<br/>    enable_pod_monitor                      = optional(bool, true)<br/>    pod_monitor_labels                      = optional(map(string), {})<br/>    switchover_delay                        = optional(number) # spec.switchoverDelay: seconds the old primary gets to shut down on a switchover/failover; null = CNPG default (3600)<br/>    smart_shutdown_timeout                  = optional(number) # spec.smartShutdownTimeout: seconds to wait for clients to disconnect before the fast shutdown, 0 = do not wait; null = CNPG default at creation (0 since CNPG 1.31, 180 before), existing clusters keep theirs. No restart<br/>    image_name                              = optional(string) # spec.imageName: PostgreSQL operand image, e.g. ghcr.io/cloudnative-pg/postgresql:18.6-system-trixie; null = CNPG default, fixed at creation<br/>    priority_class_name                     = optional(string) # spec.priorityClassName for the instance pods; null = no class (priority 0)<br/>    # spec.walStorage: separate volume for WAL. null = WAL stays on the data volume. Cannot be removed once set.<br/>    wal_storage = optional(object({<br/>      size          = string           # must hold max_slot_wal_keep_size + max_wal_size plus a reserve: PostgreSQL stops when it is full<br/>      storage_class = optional(string) # null = storage_class of the cluster<br/>    }))<br/>    # spec.affinity: instance pod placement. null = CNPG default (preferred anti-affinity on kubernetes.io/hostname).<br/>    affinity = optional(object({<br/>      enable_pod_anti_affinity = optional(bool)   # null = CNPG default (true)<br/>      topology_key             = optional(string) # e.g. topology.kubernetes.io/zone; null = kubernetes.io/hostname<br/>      pod_anti_affinity_type   = optional(string) # "preferred" or "required"; null = preferred<br/>    }))<br/>    resources = optional(object({<br/>      requests = optional(object({<br/>        memory = optional(string, "512Mi")<br/>        cpu    = optional(string, "250m")<br/>      }), {})<br/>      limits = optional(object({<br/>        memory = optional(string)<br/>        cpu    = optional(string)<br/>      }), null)<br/>    }), {})<br/>  })</pre> | `{}` | no |
| <a name="input_databases"></a> [databases](#input\_databases) | List of databases to create. Each object must have name and owner, plus a password unless<br/>authentication is "certificate".<br/>If the list is empty, the cluster will be created with no managed database users.<br/>Users can manually add roles to the cluster or add databases through this module later. | <pre>list(object({<br/>    name                        = string<br/>    owner                       = string<br/>    password                    = optional(string)             # required with authentication = "password", must be unset with "certificate"<br/>    authentication              = optional(string, "password") # "password", or "certificate": CNPG issues a TLS client certificate for the owner (needs CNPG 1.30)<br/>    database_reclaim_policy     = optional(string, "retain")<br/>    pg_database_name            = optional(string, "")<br/>    create_connection_secret    = optional(bool, true)<br/>    connection_secret_namespace = optional(string, "")<br/>    # spec.extensions of the Database object: extensions the operator creates (or<br/>    # drops) in this database as superuser. Each must ship in the operand image.<br/>    # [] = none, and the key is left out of the spec.<br/>    extensions = optional(list(object({<br/>      name    = string<br/>      ensure  = optional(string, "present") # "present" or "absent"<br/>      version = optional(string)            # null = default_version of the control file, never updated<br/>      schema  = optional(string)            # null = the control file's schema, else the default creation schema<br/>    })), [])<br/>  }))</pre> | `[]` | no |
| <a name="input_labels"></a> [labels](#input\_labels) | Additional labels to add to all resources | `map(string)` | `{}` | no |
| <a name="input_recovery"></a> [recovery](#input\_recovery) | Bootstrap the cluster from an existing Barman object store instead of initdb - a DRP restore<br/>or a clone of another cluster. When enabled, spec.bootstrap.recovery plus spec.externalClusters<br/>replace spec.bootstrap.initdb, and var.cluster.bootstrap\_database/bootstrap\_owner are ignored.<br/><br/>Recovery only happens once, when the cluster is first created: changing these values afterwards<br/>does not re-run it, the cluster has to be destroyed and created again. Keep the recovery block<br/>for the lifetime of the restored cluster: CNPG rejects switching spec.bootstrap of an existing<br/>cluster back to initdb, so disabling recovery makes the apply fail.<br/><br/>Leave every target\_* and backup\_id unset to recover to the end of the WAL archive.<br/><br/>The restored cluster keeps the roles, passwords and databases of the source. Combine it with<br/>databases = [] so the module does not create Database objects or reset owner passwords on<br/>restored data. | <pre>object({<br/>    enabled = optional(bool, false)<br/><br/>    # serverName of the source cluster inside the object store - the folder the source<br/>    # archived into, which is the source cluster's own name unless it was overridden.<br/>    source_server_name = optional(string, "")<br/><br/>    # Source object store. The credentials only need read access.<br/>    s3_bucket_name       = optional(string, "")<br/>    s3_endpoint_url      = optional(string, "")<br/>    s3_access_key_id     = optional(string, "")<br/>    s3_secret_access_key = optional(string, "")<br/>    # Use an existing secret (keys ACCESS_KEY_ID / ACCESS_SECRET_KEY) instead of the<br/>    # access keys above, e.g. the backup credentials secret of the source cluster.<br/>    credentials_secret = optional(string, "")<br/><br/>    wal_max_parallel = optional(number, 2)<br/><br/>    # spec.bootstrap.recovery.recoveryTarget - at most one of these<br/>    target_time      = optional(string) # e.g. "2026-11-13 09:30:00+00"<br/>    target_lsn       = optional(string)<br/>    target_name      = optional(string)<br/>    target_xid       = optional(string)<br/>    target_tli       = optional(string) # target timeline: "latest" or a positive integer<br/>    target_immediate = optional(bool)   # stop as soon as a consistent state is reached<br/>    target_exclusive = optional(bool)   # CRD field "exclusive"; false (the CNPG default) is meaningful<br/>    backup_id        = optional(string)<br/>  })</pre> | `{}` | no |

## Outputs

| Name | Description |
|------|-------------|
| <a name="output_backup_destination_path"></a> [backup\_destination\_path](#output\_backup\_destination\_path) | S3 destination path for backups |
| <a name="output_backup_enabled"></a> [backup\_enabled](#output\_backup\_enabled) | Whether backups are configured for this cluster |
| <a name="output_backup_object_store_name"></a> [backup\_object\_store\_name](#output\_backup\_object\_store\_name) | Name of the Barman Cloud Plugin ObjectStore (null unless backup.method = "plugin") |
| <a name="output_backup_secret_name"></a> [backup\_secret\_name](#output\_backup\_secret\_name) | Name of the Kubernetes secret containing backup credentials |
| <a name="output_client_certificate_secrets"></a> [client\_certificate\_secrets](#output\_client\_certificate\_secrets) | Secret with the client certificate (tls.crt, tls.key) of each database whose owner logs in with one, by database name: the copy in connection\_secret\_namespace (which also has ca.crt) with client\_certificate\_sync, else the original in the cluster namespace |
| <a name="output_connection_host"></a> [connection\_host](#output\_connection\_host) | Database connection hostname |
| <a name="output_connection_port"></a> [connection\_port](#output\_connection\_port) | Database connection port |
| <a name="output_connection_secret_names"></a> [connection\_secret\_names](#output\_connection\_secret\_names) | Names of the Kubernetes secrets containing connection details |
| <a name="output_connection_uris"></a> [connection\_uris](#output\_connection\_uris) | Full PostgreSQL connection URIs for each database. Without a password for owners that log in with a certificate |
| <a name="output_database_names"></a> [database\_names](#output\_database\_names) | Names of the created databases in PostgreSQL |
| <a name="output_owner_usernames"></a> [owner\_usernames](#output\_owner\_usernames) | Usernames of the database owners |
| <a name="output_password_secret_names"></a> [password\_secret\_names](#output\_password\_secret\_names) | Names of the Kubernetes secrets containing the database passwords |
| <a name="output_recovery_credentials_secret_name"></a> [recovery\_credentials\_secret\_name](#output\_recovery\_credentials\_secret\_name) | Name of the Kubernetes secret holding the credentials for the source object store (null unless recovery is enabled) |
| <a name="output_recovery_enabled"></a> [recovery\_enabled](#output\_recovery\_enabled) | Whether the cluster was bootstrapped from an object store instead of initdb |
| <a name="output_recovery_source_server_name"></a> [recovery\_source\_server\_name](#output\_recovery\_source\_server\_name) | serverName in the object store the cluster was recovered from (null unless recovery is enabled) |
| <a name="output_scheduled_backup_name"></a> [scheduled\_backup\_name](#output\_scheduled\_backup\_name) | Name of the ScheduledBackup resource |
<!-- END_TF_DOCS -->

## Development

```bash
make test-unit            # no cluster needed
make kind-up && make test-integration && make kind-down
make docs-check           # reference pages list every input and output
```

See [Development](https://pascalinthecloud.github.io/terraform-module-cnpg-database/development/) for the test setup. The documentation site lives
in [docs/](docs/): `cd docs && npm ci && npm run dev` serves a local preview.

## License

MIT

## Author

Pascal Toepke
