---
title: Getting started
description: Create a PostgreSQL cluster with one database and connect to it.
---

## Requirements

- OpenTofu or Terraform 1.9.0 or later
- The `hashicorp/kubernetes` provider, 2.8 or later
- A Kubernetes cluster with the [CloudNativePG operator](https://cloudnative-pg.io/) installed: 1.25 or later, 1.26 or later for [database extensions](../guides/databases/#extensions), 1.30 or later for [client certificates](../guides/authentication/#client-certificates)
- An existing namespace for the database cluster
- A storage class. The default is `longhorn`; set `storage_class` if yours has another name.

The module uses `kubernetes_manifest`, so the Kubernetes API must be reachable and the CNPG CRDs must be installed when you run `plan`, not only at `apply`.

## Create a cluster

```hcl
provider "kubernetes" {
  config_path = "~/.kube/config"
}

variable "database_password" {
  type      = string
  sensitive = true
}

module "database" {
  source = "github.com/pascalinthecloud/terraform-module-cnpg-database?ref=v0.8.0" # x-release-please-version

  cluster = {
    name          = "shared-postgres-dev"
    namespace     = "databases-dev"
    instances     = 1
    storage_class = "longhorn"
    storage_size  = "10Gi"
  }

  databases = [
    {
      name     = "example-app"
      owner    = "example_app_user"
      password = var.database_password
    }
  ]
}
```

`?ref=` pins the module to a release, so that upgrades are deliberate.

```sh
export TF_VAR_database_password='<at least 8 characters>'
tofu init
tofu apply
```

:::danger
Changing `cluster.name` or `cluster.namespace` later **replaces the cluster**: it is destroyed together with its volumes, and an empty one is created.
:::

## Check the result

```sh
kubectl get clusters.postgresql.cnpg.io,databases.postgresql.cnpg.io -n databases-dev
```

The cluster is ready when its status is `Cluster in healthy state`. The example creates:

| Object | Name |
| --- | --- |
| `Cluster` | `shared-postgres-dev` |
| `Database` | `example-app` (PostgreSQL database `example_app`) |
| Password secret | `example-app-user-password` |
| Connection secret | `example-app-db-connection` |

## Connect an application

The connection secret contains `host`, `port`, `database`, `username`, `password` and `uri`. Reference it from your workload:

```yaml
env:
  - name: DATABASE_URL
    valueFrom:
      secretKeyRef:
        name: example-app-db-connection
        key: uri
```

A pod can only read secrets in its own namespace. See [Databases and secrets](../guides/databases/#connection-secrets) for applications in other namespaces.
