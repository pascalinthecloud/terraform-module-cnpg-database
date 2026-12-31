---
title: Inputs
description: All module inputs with types and defaults.
---

| Input | Description | Default |
| --- | --- | --- |
| [`cluster`](#cluster) | Cluster configuration | `{}` |
| [`databases`](#databases) | Databases to create (sensitive) | `[]` |
| [`backup`](#backup) | S3 backups (sensitive) | `{}` |
| [`recovery`](#recovery) | Creation from an existing backup (sensitive) | `{}` |
| `labels` | Labels for the objects the module creates | `{}` |

"CNPG default" means the module leaves the field out.

## cluster

### General

| Field | Type | Default | Description |
| --- | --- | --- | --- |
| `name` | string | `default-cluster` | Cluster name |
| `namespace` | string | `default` | Existing namespace |
| `instances` | number | `1` | Number of PostgreSQL instances |
| `image_name` | string | CNPG default | PostgreSQL image with a tag or digest |
| `bootstrap_database` | string | `postgres` | Database created at initialization |
| `bootstrap_owner` | string | `postgres` | Owner of that database |
| `inherited_labels` | map(string) | `{}` | Labels for objects CNPG creates |
| `inherited_annotations` | map(string) | `{}` | Annotations for objects CNPG creates |

### Storage and resources

| Field | Type | Default | Description |
| --- | --- | --- | --- |
| `storage_class` | string | `longhorn` | Storage class of the data volume |
| `storage_size` | string | `10Gi` | Size of the data volume |
| `wal_storage.size` | string | required in `wal_storage` | Size of the WAL volume |
| `wal_storage.storage_class` | string | `storage_class` | Storage class of the WAL volume |
| `resources.requests.memory` | string | `512Mi` | Memory request |
| `resources.requests.cpu` | string | `250m` | CPU request |
| `resources.limits.memory` | string | none | Memory limit |
| `resources.limits.cpu` | string | none | CPU limit |

### Availability

| Field | Type | Default | Description |
| --- | --- | --- | --- |
| `affinity.enable_pod_anti_affinity` | bool | CNPG default (`true`) | Spread instances |
| `affinity.topology_key` | string | CNPG default (`kubernetes.io/hostname`) | Node label to spread across |
| `affinity.pod_anti_affinity_type` | string | CNPG default (`preferred`) | `preferred` or `required` |
| `priority_class_name` | string | none | Priority class of the instance pods |
| `switchover_delay` | number | CNPG default (`3600`) | Seconds, greater than 0 |
| `smart_shutdown_timeout` | number | CNPG default | Whole seconds, 0 or more |

### Monitoring

| Field | Type | Default | Description |
| --- | --- | --- | --- |
| `enable_pod_monitor` | bool | `true` | Let CNPG create a `PodMonitor` (deprecated in CNPG) |
| `pod_monitor_labels` | map(string) | `{}` | Create a `PodMonitor` with these labels instead |

### PostgreSQL

| Field | Type | Default |
| --- | --- | --- |
| `postgresql_max_connections` | string | `100` |
| `postgresql_shared_buffers` | string | `256MB` |
| `postgresql_effective_cache_size` | string | `1GB` |
| `postgresql_maintenance_work_mem` | string | `64MB` |
| `postgresql_work_mem` | string | `2621kB` |
| `postgresql_checkpoint_completion_target` | string | `0.9` |
| `postgresql_wal_buffers` | string | `16MB` |
| `postgresql_min_wal_size` | string | `512MB` |
| `postgresql_max_wal_size` | string | `2GB` |
| `postgresql_max_slot_wal_keep_size` | string | `10GB` |
| `postgresql_default_statistics_target` | string | `100` |
| `postgresql_random_page_cost` | string | `1.1` |
| `postgresql_effective_io_concurrency` | string | `200` |
| `postgresql_wal_sender_timeout` | string | CNPG default (`5s`) |
| `postgresql_wal_receiver_timeout` | string | CNPG default (`5s`) |
| `postgresql_parameters` | map(string) | `{}` |
| `postgresql_pg_hba` | list(string) | `[]` |
| `postgresql_pg_ident` | list(string) | `[]` |

### Authentication

| Field | Type | Default | Description |
| --- | --- | --- | --- |
| `client_certificate_sync` | bool | `false` | Copy client certificates to `connection_secret_namespace`; needs the [External Secrets Operator](../../guides/authentication/#applications-in-other-namespaces) |

## databases

A list of objects:

| Field | Type | Default | Description |
| --- | --- | --- | --- |
| `name` | string | required | Kubernetes object name, unique in the list |
| `owner` | string | required | PostgreSQL role: letters, digits and underscores |
| `password` | string | required unless `authentication` is `certificate` | At least 8 characters |
| `authentication` | string | `password` | `password` or [`certificate`](../../guides/authentication/#client-certificates) |
| `pg_database_name` | string | `name` with `_` for `-` | PostgreSQL database name |
| `database_reclaim_policy` | string | `retain` | `retain` or `delete` |
| `create_connection_secret` | bool | `true` | Create `<name>-db-connection` |
| `connection_secret_namespace` | string | cluster namespace | Namespace of the connection secret |
| `extensions[].name` | string | required in `extensions` | Extension name, unique per database |
| `extensions[].ensure` | string | `present` | `present` or `absent` |
| `extensions[].version` | string | image default | Extension version |
| `extensions[].schema` | string | extension default | Existing schema for the extension's objects |

## backup

| Field | Type | Default | Description |
| --- | --- | --- | --- |
| `enabled` | bool | `false` | Enable backups |
| `method` | string | `barmanObjectStore` | `barmanObjectStore` or `plugin` |
| `s3_bucket_name` | string | `""` | Required when enabled |
| `s3_access_key_id` | string | `""` | Required when enabled |
| `s3_secret_access_key` | string | `""` | Required when enabled |
| `s3_endpoint_url` | string | `""` | Empty for AWS S3 |
| `retention_policy` | string | `30d` | Number plus `d`, `w` or `m` |
| `schedule` | string | `0 0 2 * * *` | Cron with six fields |
| `create_scheduled_backup` | bool | `true` | Create the `ScheduledBackup` |
| `immediate` | bool | `false` | Take a backup when the schedule is created |
| `target` | string | `prefer-standby` | `prefer-standby` or `primary` |
| `jobs` | number | `2` | Parallel uploads, 1 to 8 |
| `wal_compression` | string | `gzip` | `gzip`, `bzip2`, `snappy` or `none` |
| `data_compression` | string | `gzip` | `gzip`, `bzip2`, `snappy` or `none` |

## recovery

| Field | Type | Default | Description |
| --- | --- | --- | --- |
| `enabled` | bool | `false` | Create the cluster from a backup |
| `source_server_name` | string | `""` | Required when enabled |
| `s3_bucket_name` | string | `""` | Required when enabled |
| `s3_endpoint_url` | string | `""` | Empty for AWS S3 |
| `credentials_secret` | string | `""` | Existing secret, instead of the two keys |
| `s3_access_key_id` | string | `""` | Required without `credentials_secret` |
| `s3_secret_access_key` | string | `""` | Required without `credentials_secret` |
| `wal_max_parallel` | number | `2` | Parallel WAL downloads, at least 1 |
| `backup_id` | string | none | Base backup to start from |
| `target_time` | string | none | Stop at a timestamp |
| `target_lsn` | string | none | Stop at a WAL position |
| `target_name` | string | none | Stop at a named restore point |
| `target_xid` | string | none | Stop at a transaction ID |
| `target_immediate` | bool | none | Stop at the first consistent state |
| `target_exclusive` | bool | CNPG default (`false`) | Stop just before the target |
| `target_tli` | string | none | `latest` or a positive integer |
