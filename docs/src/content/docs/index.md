---
title: CNPG Database Module
description: OpenTofu/Terraform module for PostgreSQL clusters and databases on CloudNativePG.
---

This module creates a PostgreSQL cluster on Kubernetes through the [CloudNativePG](https://cloudnative-pg.io/) (CNPG) operator, together with the databases, owners and secrets your applications need.

It manages:

- one CNPG `Cluster`, including storage, PostgreSQL parameters and pod placement
- any number of databases, each with an owner role, a password secret and an optional connection secret
- login with passwords or client certificates
- S3 backups and a backup schedule, through in-tree Barman Cloud or the Barman Cloud Plugin
- recovery of a new cluster from an existing backup, including point-in-time recovery

It does not install the CNPG operator, the Barman Cloud Plugin, the External Secrets Operator or the Kubernetes namespace.

:::caution[CloudNativePG 1.32]
CNPG 1.32 removes the built-in Barman Cloud support. This affects the module's default [backup method](./guides/backups/#choose-a-method), which you can switch to the plugin, and [recovery](./guides/recovery/), which currently works only up to CNPG 1.31.
:::

## Where to go next

- [Getting started](./getting-started/): create a first cluster and connect to it
- [Databases and secrets](./guides/databases/): owners, connection secrets, extensions
- [Authentication](./guides/authentication/): client certificates, `pg_hba` rules
- [Cluster configuration](./guides/cluster/): storage, parameters, availability, monitoring
- [Backups](./guides/backups/) and [Recovery](./guides/recovery/)
- [Inputs](./reference/inputs/) and [Outputs](./reference/outputs/)
