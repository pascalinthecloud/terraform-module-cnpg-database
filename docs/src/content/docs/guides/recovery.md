---
title: Recovery
description: Restore or clone a cluster from a Barman object store.
---

Recovery creates a **new** cluster from the backups of an existing one. Use it to restore after data loss or to clone a cluster.

:::caution[Not available with CNPG 1.32]
The module recovers through CNPG's built-in Barman Cloud support, which CNPG 1.32 removes. Recovery therefore needs CNPG 1.31 or earlier, even if your backups use the plugin. Backups from both methods can be restored, because they have the same format.
:::

```hcl
module "restored" {
  source = "github.com/pascalinthecloud/terraform-module-cnpg-database?ref=v0.8.0" # x-release-please-version

  cluster = {
    name         = "postgres-prod-restored"
    namespace    = "databases"
    instances    = 3
    storage_size = "50Gi"
    image_name   = "ghcr.io/cloudnative-pg/postgresql:18.6-system-trixie"
  }

  databases = []

  recovery = {
    enabled            = true
    source_server_name = "postgres-prod"
    s3_bucket_name     = "postgres-backups"
    s3_endpoint_url    = "https://s3.example.com"
    credentials_secret = "postgres-prod-backup-credentials"
  }
}
```

- **Use a new cluster name, and leave backups off for a drill.** With backups enabled, the restored cluster archives under its own name. If that is the source's name, it overwrites the source's backups. The module rejects this only when both use the same bucket.
- **Set `image_name` to the source's PostgreSQL major version.** A backup cannot be restored into another major version, and the CNPG default may be newer. Use a `system` image.
- **Keep `databases = []`.** The restored cluster already contains the source's databases, roles and passwords. Listing databases would reset owner passwords on the restored data.
- **`source_server_name`** is the source's folder in the bucket, normally the source cluster's name.
- **`bootstrap_database` and `bootstrap_owner`** are ignored.

## Credentials

Set either `credentials_secret` or both `s3_access_key_id` and `s3_secret_access_key`. Read access is enough.

An existing secret must be in the new cluster's namespace and have the keys `ACCESS_KEY_ID` and `ACCESS_SECRET_KEY`. In the source's namespace you can reuse its `<cluster>-backup-credentials` secret.

## Point-in-time recovery

Without a target, the cluster recovers to the end of the WAL archive. To stop earlier, set one target:

```hcl
recovery = {
  # ...
  target_time = "2026-11-13 09:30:00+00"
}
```

| Setting | Stops at | Needs `backup_id` |
| --- | --- | --- |
| `target_time` | A timestamp; include the time zone | No |
| `target_lsn` | A WAL position | No |
| `target_name` | A named restore point | Yes |
| `target_xid` | A transaction ID | Yes |
| `target_immediate` | The first consistent state after the base backup | Yes |

`backup_id` is the `.status.backupId` of a `Backup` object. It can also be combined with `target_time` or `target_lsn`.

Two options can be combined with a target:

- `target_exclusive = true` stops just before the target instead of just after it.
- `target_tli` selects the timeline: `latest` or a positive integer.

If no transaction exists after `target_time`, the recovery fails. In that case, leave the target out.

## After the recovery

Recovery runs once, when the cluster is created.

- Changing `recovery` later does not repeat it. To recover again, destroy the restored cluster and create it anew.
- Keep the `recovery` block for the lifetime of the cluster. CNPG rejects the change back to a normal bootstrap, so removing the block makes the apply fail. The cluster and its data are not affected, and putting the block back makes the plan clean again.

To follow the recovery, watch the cluster with `kubectl get clusters.postgresql.cnpg.io <name> -n <namespace> -w`. The restore log is in the `<name>-full-recovery` job, or since CNPG 1.31 in an init container of the instance pod. `kubectl describe` on the cluster shows the recovery target it used.

Check the data, then point your applications to the new cluster. Because `databases` is empty, the module creates no connection secrets for it.

To remove a drill cluster, delete the module block and apply. Its volumes are deleted with it.
