---
title: Authentication
description: Log in with a password or a client certificate, and add your own pg_hba rules.
---

Each owner in `databases` logs in with a password (the default) or with a TLS client certificate:

```hcl
databases = [
  {
    name     = "reports"
    owner    = "reports_user"
    password = var.reports_password
  },
  {
    name           = "orders"
    owner          = "orders_user"
    authentication = "certificate"
  }
]
```

[Databases and secrets](../databases/#owners-and-passwords) covers passwords. The rest of this page is about certificates and custom rules.

## Client certificates

With `authentication = "certificate"`, CNPG issues a certificate for the owner, signed by the cluster's own CA, and renews it. There is no password to rotate, and the private key is never in the OpenTofu/Terraform state.

This needs CNPG 1.30 or later. `password` must be left out, and all databases of one owner must use the same `authentication`, because the owner is one role.

The certificate is mandatory for that owner, on every database of the cluster:

- a TLS connection without the owner's certificate is refused
- a connection without TLS is refused
- the role has no password

### Secrets

| Secret | Namespace | Keys |
| --- | --- | --- |
| `<cluster>.<owner>-client-cert` | cluster namespace | `tls.crt`, `tls.key` |
| `<cluster>-ca` | cluster namespace | `ca.crt` to verify the server, and the CA's private key `ca.key` |
| `<name>-db-connection` | `connection_secret_namespace` | `host`, `port`, `database`, `username`, `uri`; no `password` |

In the first name, the owner is in lowercase with `-` for `_`. The [`client_certificate_secrets`](../../reference/outputs/#connection) output gives the secret to use for each database.

:::danger
Whoever has `ca.key` can create a certificate for any owner. Never copy or mount the whole `<cluster>-ca` secret, only its `ca.crt`.
:::

### Connect an application

The `uri` ends with `?sslmode=verify-full`. Add the paths of the mounted files, as libpq parameters or as environment variables:

```yaml
spec:
  securityContext:
    runAsUser: 1000
    fsGroup: 1000
  containers:
    - name: app
      image: example/app
      env:
        - name: DATABASE_URL
          valueFrom:
            secretKeyRef:
              name: orders-db-connection
              key: uri
        - name: PGSSLCERT
          value: /certs/tls.crt
        - name: PGSSLKEY
          value: /certs/tls.key
        - name: PGSSLROOTCERT
          value: /certs/ca.crt
      volumeMounts:
        - name: certs
          mountPath: /certs
          readOnly: true
  volumes:
    - name: certs
      projected:
        defaultMode: 0440
        sources:
          - secret:
              name: shared-postgres.orders-user-client-cert
          - secret:
              name: shared-postgres-ca
              items:
                - key: ca.crt
                  path: ca.crt
```

- **`defaultMode: 0440` is required** for clients based on libpq. They refuse a private key that others can read, with an error about the permissions of the file.
- The `PGSSL*` variables work for libpq-based clients. Other drivers have their own settings for the three files, and some need the key in another format.

### Renewal

Certificates are valid for 90 days and are renewed 7 days before they expire, unless the CNPG operator is configured differently. Each renewal replaces the private key as well.

Kubernetes updates the mounted files, but many connection pools read them only at startup. Open connections keep working; new ones fail once the old certificate has expired. Make sure the application reloads the files, or restart it regularly.

### Applications in other namespaces

CNPG creates the certificate in the cluster namespace, and a pod can only mount secrets of its own. With `client_certificate_sync`, the module has the [External Secrets Operator](https://external-secrets.io/) (ESO) copy it:

```hcl
cluster = {
  name                    = "shared-postgres"
  namespace               = "databases"
  client_certificate_sync = true
}

databases = [{
  name                        = "orders"
  owner                       = "orders_user"
  authentication              = "certificate"
  connection_secret_namespace = "shop"
}]
```

The namespace `shop` then has `orders-db-connection` and `orders-client-cert`. The second one contains `tls.crt`, `tls.key` and `ca.crt`, so the pod needs no other secret.

- ESO must be installed before you run `plan`. The module does not install it. The tests use the ESO version in [tests/versions.sh](https://github.com/pascalinthecloud/terraform-module-cnpg-database/blob/main/tests/versions.sh). The module uses ESO's `PushSecret`, which is still an alpha API: check it when you upgrade ESO.
- The copy is refreshed every hour. That is enough for renewals. [Revoking](#revoke-a-certificate) shows how to refresh it right away.
- The module creates a service account in the cluster namespace that can write to `shop`. It can read, change and delete only the copied secrets, but it can create secrets with any name, because Kubernetes cannot restrict that.
- Nothing in `shop` gets access to the secrets of the cluster namespace.
- Turning the sync off, or removing the database, deletes the copy.
- The copy does not get the module's `labels`.

With another tool, leave `client_certificate_sync` off and copy the secrets yourself. Copy only `ca.crt` from the CA secret.

### Switch an owner from a password

Replace `password` with `authentication = "certificate"` and apply. The role, its databases and their data stay, and PostgreSQL does not restart.

:::caution
The password stops working in the same apply. Open connections stay, but new ones fail until the application uses the certificate.
:::

The role is also reset to the module's settings: attributes and memberships that were granted by hand are lost. To go back, set a password again.

### Revoke a certificate

CNPG has no revocation lists: a certificate that was issued stays valid until it expires. Deleting its secret only makes CNPG issue another one.

To revoke certificates, for example after a private key leaked, replace the CA:

```sh
kubectl delete secret shared-postgres-ca -n databases
```

CNPG creates a new CA and reissues every certificate of the cluster, including the server's. The old client certificates are refused from then on, so **all** applications that use certificates need their new files, including `ca.crt`. With `client_certificate_sync`, refresh both copies of each database right away instead of waiting up to an hour:

```sh
kubectl annotate pushsecret orders-client-cert orders-client-cert-ca -n databases \
  force-sync="$(date +%s)" --overwrite
```

## Custom rules

`postgresql_pg_hba` and `postgresql_pg_ident` add lines to PostgreSQL's [`pg_hba.conf`](https://www.postgresql.org/docs/current/auth-pg-hba-conf.html) and [`pg_ident.conf`](https://www.postgresql.org/docs/current/auth-username-maps.html):

```hcl
cluster = {
  # ...
  postgresql_pg_hba = [
    "hostssl reports reports_user 10.0.0.0/8 scram-sha-256",
    "host    reports reports_user all        reject",
  ]
}
```

The first matching rule decides, in this order:

1. CNPG's own rules, for replication and its connection pooler
2. the module's rules for owners with a certificate, so your rules cannot weaken or relax them
3. `postgresql_pg_hba`
4. CNPG's default: a password from anywhere, with or without TLS

Changes take effect on reload, without a restart.

### No password logins at all

To allow nothing but certificates on the whole cluster, close the default rule:

```hcl
postgresql_pg_hba = ["host all all all reject"]
```

This also locks out owners with a password, and the `postgres` superuser over the network. `kubectl cnpg psql` and `kubectl exec` keep working, because they use the local socket.
