---
title: Databases and secrets
description: Define databases, owners, connection secrets and extensions.
---

Each entry in `databases` creates a CNPG `Database`, a managed owner role and a password secret. An owner can also log in with a [client certificate](../authentication/#client-certificates) instead of a password.

```hcl
databases = [
  {
    name                        = "orders"
    owner                       = "orders_user"
    password                    = var.orders_password
    connection_secret_namespace = "shop"
  },
  {
    name             = "web-analytics"
    owner            = "analytics_user"
    password         = var.analytics_password
    pg_database_name = "analytics"
  }
]
```

## Names

`name` is the Kubernetes object name: lowercase letters, digits and hyphens. It must be unique in the list.

The PostgreSQL database gets the same name with hyphens replaced by underscores, so `example-app` becomes `example_app`. Set `pg_database_name` to choose another one.

## Owners and passwords

The owner is a PostgreSQL login role. Several databases can share an owner, but they must then use the same password, because it is one role with one password. Passwords need at least 8 characters.

To change a password, change it in the module and apply. The password secret carries the `cnpg.io/reload` label, so CNPG updates the role without restarting PostgreSQL.

Passwords are stored in the OpenTofu/Terraform state. Use an encrypted backend with restricted access, never commit passwords to version control, and restrict who can read the secrets in the cluster namespace.

## Connection secrets

Each database gets a secret named `<name>-db-connection`, unless you set `create_connection_secret = false`.

| Key | Value |
| --- | --- |
| `host` | `<cluster>-rw.<namespace>.svc.cluster.local` |
| `port` | `5432` |
| `database` | PostgreSQL database name |
| `username` | Owner |
| `password` | Password, unencoded. Missing for owners with a certificate |
| `uri` | `postgresql://…` with the password percent-encoded, or without one for owners with a certificate |

The host is the read-write service, which follows the primary after a failover.

Set `connection_secret_namespace` to create the secret in the application's namespace, which must already exist.

## Extensions

The operator can create extensions as superuser, so the owner does not need elevated rights:

```hcl
extensions = [
  { name = "pg_trgm" },
  { name = "vector" },
  { name = "hstore", ensure = "absent" }
]
```

- The extension must be included in the PostgreSQL image. The `standard` and `system` images contain pgvector; the `minimal` image does not. Set a suitable [`image_name`](../../guides/cluster/#postgresql-image) if needed.
- Adding an extension does not restart the instances.
- `ensure = "absent"` drops the extension from the database. Removing the entry from the list leaves the extension installed.
- `schema` must name a schema that already exists in the database. The module does not create schemas.
- Without `version`, the extension is installed at the image's default version and is not updated later, not even when a newer image brings a newer version. Set `version` to update it with `ALTER EXTENSION ... UPDATE`.
- Do not list `pg_stat_statements` here. CNPG manages it through [PostgreSQL parameters](../../guides/cluster/#postgresql-parameters).

## Deleting a database

`database_reclaim_policy` decides what happens to the data when the `Database` object is removed:

- `retain` (default): the PostgreSQL database stays in the cluster
- `delete`: the PostgreSQL database is dropped with its data
