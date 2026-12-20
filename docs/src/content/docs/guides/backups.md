---
title: Backups
description: Back up a cluster to S3 with in-tree Barman Cloud or the Barman Cloud Plugin.
---

With backups enabled, the cluster archives WAL continuously to an S3 bucket and takes scheduled base backups. Together they allow [point-in-time recovery](../../guides/recovery/).

```hcl
backup = {
  enabled              = true
  method               = "plugin"
  s3_bucket_name       = "postgres-backups"
  s3_endpoint_url      = "https://s3.example.com" # leave out for AWS S3
  s3_access_key_id     = var.s3_access_key_id
  s3_secret_access_key = var.s3_secret_access_key
  retention_policy     = "30d"
  schedule             = "0 0 2 * * *"
}
```

The bucket must exist. Backups are stored in a folder named after the cluster.

## Choose a method

| `method` | Requires | Status |
| --- | --- | --- |
| `barmanObjectStore` (default) | A `system` [PostgreSQL image](../../guides/cluster/#postgresql-image) | Deprecated in CNPG 1.26, removed in 1.32 |
| `plugin` | The [Barman Cloud Plugin](https://cloudnative-pg.io/plugin-barman-cloud/) | Recommended for new clusters |

The plugin needs CNPG 1.30 or later and cert-manager. It must be installed in the same namespace as the CNPG operator.

### Move to the plugin

Switch before you upgrade the operator to CNPG 1.32:

1. Install the Barman Cloud Plugin.
2. Set `method = "plugin"` and apply.
3. Check that WAL archiving works and that a new backup completes.
4. Update dashboards and alerts that use backup metrics, because the plugin has its own metric names.

:::caution
Step 2 triggers a rolling update of the instances. Plan it for a quiet period.
:::

The plugin writes to the same folder in the bucket, so the existing WAL archive and backup catalog continue. The rolling update happens because the plugin adds a sidecar container to each instance.

## What the module creates

- A secret `<cluster>-backup-credentials` with the S3 keys, and a role that lets the cluster read it
- With `method = "plugin"`: an `ObjectStore` named `<cluster>-backup`, which also holds the retention policy
- A `ScheduledBackup` named `<cluster>-scheduled`, unless `create_scheduled_backup = false`

## Schedule

`schedule` is a cron expression with **six** fields: `second minute hour day month weekday`.

| Schedule | Runs |
| --- | --- |
| `0 0 2 * * *` | Daily at 02:00 UTC |
| `0 0 */6 * * *` | Every 6 hours |
| `0 0 3 * * 0` | Sundays at 03:00 UTC |
| `0 0 1 1 * *` | On the 1st of each month at 01:00 UTC |

:::caution
A five-field expression is read with the fields shifted: `0 2 * * *` runs every hour at minute 2, not daily at 02:00.
:::

- `immediate = true` also takes a backup as soon as the schedule is created.
- `create_scheduled_backup = false` keeps WAL archiving but creates no schedule. Take base backups another way, because WAL alone cannot be restored.

## Retention

`retention_policy` is a number followed by `d`, `w` or `m`, for example `30d`, `4w` or `6m`.

## Performance

- `target = "prefer-standby"` (default) runs backups on a replica when one is available. Use `primary` to always back up from the primary.
- `jobs` sets the number of parallel uploads for base backups, from 1 to 8.
- `wal_compression` and `data_compression` accept `gzip` (default), `bzip2`, `snappy` or `none`.

## Check backups

```sh
kubectl get scheduledbackups.postgresql.cnpg.io,backups.postgresql.cnpg.io -n databases
kubectl describe clusters.postgresql.cnpg.io postgres-prod -n databases
```

A completed backup does not prove that it can be restored. Test a [recovery](../../guides/recovery/) into a separate cluster regularly.
