---
title: Outputs
description: All module outputs.
---

Outputs marked sensitive are hidden in the CLI. Show one with `tofu output <name>` after exporting it from your root module.

## Connection

| Output | Description | Sensitive |
| --- | --- | --- |
| `connection_host` | Host name of the read-write service | No |
| `connection_port` | Port, always `5432` | No |
| `connection_uris` | Connection URI of each database, including the password if the owner has one | Yes |
| `connection_secret_names` | Names of the connection secrets | No |
| `password_secret_names` | Names of the password secrets | No |
| `client_certificate_secrets` | `name` and `namespace` of the client certificate secret, by database name: the synced copy if there is one, else the original | No |
| `database_names` | PostgreSQL database names | Yes |
| `owner_usernames` | Database owners | Yes |

## Backup

| Output | Description | Sensitive |
| --- | --- | --- |
| `backup_enabled` | Whether backups are configured | Yes |
| `backup_secret_name` | Secret with the backup credentials, or `null` | Yes |
| `scheduled_backup_name` | Name of the `ScheduledBackup`, or `null` | Yes |
| `backup_destination_path` | S3 path of the backups, or `null` | Yes |
| `backup_object_store_name` | Name of the plugin's `ObjectStore`, or `null` with another method | No |

## Recovery

All three are `null` or `false` unless recovery is enabled.

| Output | Description | Sensitive |
| --- | --- | --- |
| `recovery_enabled` | Whether the cluster was created from a backup | No |
| `recovery_source_server_name` | Source folder in the object store | No |
| `recovery_credentials_secret_name` | Secret with the source credentials | No |
