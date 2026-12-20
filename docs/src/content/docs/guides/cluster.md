---
title: Cluster configuration
description: Storage, PostgreSQL parameters, availability, image and monitoring.
---

All settings on this page belong to the `cluster` object. The [inputs reference](../../reference/inputs/#cluster) lists every field and default.

## High availability

The default is a single instance, which has no failover. Use three instances for production:

```hcl
cluster = {
  name                = "postgres-prod"
  namespace           = "databases"
  instances           = 3
  priority_class_name = "database-critical"

  affinity = {
    topology_key           = "topology.kubernetes.io/zone"
    pod_anti_affinity_type = "required"
  }
}
```

- **`affinity`**: by default CNPG prefers to place instances on different nodes. If several nodes share a failure domain, such as VMs on one hypervisor, spread across a zone label instead. Changing `affinity` rolls the instances, replicas first and the primary last.
- **`required`** leaves an instance `Pending` when no suitable zone is free, for example while a zone is down for maintenance. Use it only with at least as many zones as instances.
- **Node-local storage:** an instance whose volume is bound to a node stays there until it is rebuilt, whatever the new rule says.
- **`priority_class_name`**: lets instances preempt lower-priority pods when a node is lost. The priority class must exist. Changing only the priority class does not roll the instances: running pods keep their old priority until they are recreated, for example by `kubectl cnpg restart <cluster>`.

## Storage

`storage_class` and `storage_size` define the data volume. By default WAL is on the same volume. `wal_storage` moves it to its own:

```hcl
storage_size = "50Gi"

wal_storage = {
  size          = "20Gi"
  storage_class = "fast-ssd" # optional, defaults to the cluster's storage_class
}
```

:::caution
`wal_storage` cannot be removed once set. Adding it to an existing cluster recreates the instance pods one by one.
:::

A separate WAL volume stops write bursts from competing with table data for I/O, and a WAL backlog can no longer fill the data volume. It does not help when both volumes share a saturated storage backend, or when the node's disk or network bandwidth is the limit.

Size it generously, because PostgreSQL stops when the WAL volume is full. It must hold `postgresql_max_slot_wal_keep_size` plus `postgresql_max_wal_size`, which is 12 GB with the defaults, plus a reserve: WAL that cannot be archived is kept without limit. CNPG rejects a WAL volume that is not larger than `postgresql_max_wal_size`.

`postgresql_max_slot_wal_keep_size` limits how much WAL is kept for an inactive replica. Setting it to `-1` removes the limit, so a replica that is down can fill the primary's disk.

## PostgreSQL parameters

Common parameters have their own `postgresql_*` setting. Everything else goes into `postgresql_parameters`:

```hcl
postgresql_shared_buffers  = "1GB"
postgresql_max_connections = "200"

postgresql_parameters = {
  "log_min_duration_statement"          = "500"
  "idle_in_transaction_session_timeout" = "10min"
}
```

The default `postgresql_shared_buffers` of 256 MB fits the default memory request of 512 Mi. Raise both together.

### pg_stat_statements

`pg_stat_statements` shows which queries are slow, without storing their parameter values. One parameter is enough to enable it:

```hcl
postgresql_parameters = {
  "pg_stat_statements.track" = "top"
}
```

CNPG then loads the library and creates the extension in every database that accepts connections. When the last `pg_stat_statements.*` parameter is removed, CNPG drops the extension again.

:::caution
Enabling or disabling `pg_stat_statements` restarts every instance, because it changes `shared_preload_libraries`. The primary is restarted in place: expect up to about 3 minutes without a primary while connections drain, unless [`smart_shutdown_timeout`](#shutdown) is `0`. Other parameters that PostgreSQL reads only at startup also restart the instances.
:::

### Rejected parameters

The module rejects parameters that have their own setting, and parameters that CNPG manages itself, such as `archive_command` or `shared_preload_libraries`.

## PostgreSQL image

```hcl
image_name = "ghcr.io/cloudnative-pg/postgresql:18.6-system-trixie"
```

Without `image_name`, CNPG writes its default image into the cluster once, at creation. The default depends on the operator version, including the PostgreSQL major version; CNPG 1.31 uses PostgreSQL 19. Later operator upgrades do not move an existing cluster to a newer minor version, so set `image_name` to control updates yourself.

In-tree backups (`method = "barmanObjectStore"`) and recovery need a `system` image, because only those contain the Barman Cloud tools.

A tag or digest is required, and `:latest` is rejected: CNPG only performs a rolling update when the image reference changes.

## Shutdown

Before PostgreSQL stops, it can wait for clients to disconnect by themselves. Connection pools rarely do, so the full timeout passes before the fast shutdown starts. When the primary restarts in place, for example during an operator upgrade, that wait is downtime.

```hcl
smart_shutdown_timeout = 0
```

- **Set it on existing clusters.** CNPG 1.31 changed the default from 180 to 0 seconds, but only for new clusters. Older clusters keep 180, even after an operator upgrade. Apply the setting before an operator upgrade to shorten its restarts.
- **Changing it does not restart the instances.** It applies the next time an instance stops.
- **With `0`, open connections are cut immediately** and running transactions are rolled back, so applications must reconnect.
- **Keep it below 1800.** CNPG skips the smart shutdown when the timeout is not shorter than `stopDelay`, which is 1800 seconds and not configurable in this module.

`switchover_delay` is the time the old primary gets to shut down during a switchover or failover, 3600 seconds by default. Until then, a hung primary blocks the promotion. A low value shortens the interruption but risks losing WAL that the old primary has not yet shipped.

## Replication timeouts

CNPG sets `wal_sender_timeout` and `wal_receiver_timeout` to 5 seconds. On network block storage, a standby whose volume stalls longer than that during a heavy WAL burst, such as a bulk load, is dropped by the primary. The primary logs `terminating walsender process due to replication timeout`, and the standby catches up from the much slower WAL archive while its replication slot keeps WAL on the primary. Raise the sender timeout to ride out such stalls:

```hcl
postgresql_wal_sender_timeout = "30s"
```

- This helps only with stalls shorter than the timeout, not with storage that is too slow for the load.
- With asynchronous replication, a longer value never delays commits. With synchronous replication, commits can wait up to the timeout for a hung standby.
- **Leave `postgresql_wal_receiver_timeout` unset unless you need it.** It is how a standby notices that the primary went silent, so it does not help a stalled standby. CNPG promotes a standby only after the WAL receivers of all standbys have stopped, so a longer value can delay failover after a node loss.

Both take effect on reload, without a restart.

## Resources

```hcl
resources = {
  requests = { memory = "2Gi", cpu = "500m" }
  limits   = { memory = "2Gi" }
}
```

No limits are set by default.

## Monitoring

`enable_pod_monitor` is on by default and lets CNPG create a `PodMonitor`. Without the Prometheus Operator CRDs, CNPG skips it and logs a warning. CNPG has deprecated this feature and will remove it in a future version.

If your Prometheus selects monitors by label, set the labels it expects:

```hcl
pod_monitor_labels = {
  release = "kube-prometheus-stack"
}
```

The module then creates its own `PodMonitor` with these labels and turns off the one from CNPG, regardless of `enable_pod_monitor`. This needs the Prometheus Operator CRDs to be installed.

## Manual changes

- A field changed with `kubectl` shows up in the next plan, but the apply stops with `There was a field manager conflict` instead of overwriting it. Set the field back to the configured value with `kubectl`, then apply again.
- Manual changes to `spec.postgresql.parameters`, `spec.resources.limits` and `spec.inheritedMetadata` are **not detected**. CNPG adds its own values there, so the module ignores differences. Changes made through the module are applied normally.

## Labels

The module's `labels` input applies to the objects the module creates. Use `inherited_labels` and `inherited_annotations` for what CNPG creates from the cluster, such as pods and volumes.
