# Owners that log in with a client certificate: the DatabaseRole, the pg_hba rules that
# make the certificate mandatory, and the copy into application namespaces.

mock_provider "kubernetes" {}

variables {
  cluster = { name = "unit", namespace = "unit" }
  databases = [
    { name = "legacy", owner = "legacy_user", password = "password123" },
    { name = "orders", owner = "orders_user", authentication = "certificate", connection_secret_namespace = "shop" },
    { name = "order-archive", owner = "orders_user", authentication = "certificate" },
  ]
}

run "password_only_is_unchanged" {
  command = plan
  variables {
    databases = [{ name = "legacy", owner = "legacy_user", password = "password123" }]
  }
  assert {
    condition     = keys(kubernetes_manifest.cluster.manifest.spec.postgresql) == ["parameters"]
    error_message = "pg_hba and pg_ident must be omitted when there are no rules."
  }
  assert {
    condition     = length(kubernetes_manifest.database_role) == 0 && length(output.client_certificate_secrets) == 0
    error_message = "No DatabaseRole without certificate owners (CNPG before 1.30 does not have it)."
  }
}

run "certificate_owner" {
  command = plan

  assert {
    condition     = [for r in kubernetes_manifest.cluster.manifest.spec.managed.roles : r.name] == ["legacy_user"]
    error_message = "Certificate owners must not be managed roles: CNPG would ignore their DatabaseRole."
  }
  assert {
    condition     = keys(kubernetes_manifest.database_role) == ["orders_user"]
    error_message = "One DatabaseRole per certificate owner, also with several databases."
  }
  assert {
    condition     = kubernetes_manifest.database_role["orders_user"].manifest.metadata.name == "unit.orders-user" && kubernetes_manifest.database_role["orders_user"].manifest.spec.name == "orders_user"
    error_message = "DatabaseRole must be named <cluster>.<owner>, and keep the owner as role name."
  }
  assert {
    condition     = kubernetes_manifest.database_role["orders_user"].manifest.spec.clientCertificate.enabled && kubernetes_manifest.database_role["orders_user"].manifest.spec.disablePassword
    error_message = "The role must get a certificate and lose its password."
  }
  assert {
    condition = kubernetes_manifest.cluster.manifest.spec.postgresql.pg_hba == [
      "hostssl all \"orders_user\" all cert",
      "hostnossl all \"orders_user\" all reject",
    ]
    error_message = "The certificate must be mandatory on all databases, and non-TLS rejected."
  }
  assert {
    condition     = keys(kubernetes_secret_v1.database_password) == ["legacy"]
    error_message = "No password secret for certificate owners."
  }
}

run "connection_details_without_password" {
  command = plan

  assert {
    condition     = toset(nonsensitive(keys(kubernetes_secret_v1.connection["orders"].data))) == toset(["host", "port", "database", "username", "uri"])
    error_message = "The connection secret of a certificate owner must not have a password key."
  }
  assert {
    condition     = nonsensitive(kubernetes_secret_v1.connection["orders"].data.uri) == "postgresql://orders_user@unit-rw.unit.svc.cluster.local:5432/orders?sslmode=verify-full"
    error_message = "Connection URI of a certificate owner wrong."
  }
  assert {
    condition     = nonsensitive(output.connection_uris) == [for n in ["legacy", "orders", "order-archive"] : nonsensitive(kubernetes_secret_v1.connection[n].data.uri)]
    error_message = "connection_uris must match the secrets, in the order of var.databases."
  }
}

run "sync_is_off_by_default" {
  command = plan

  assert {
    condition     = length(kubernetes_manifest.certificate_sync_push) == 0 && length(kubernetes_manifest.certificate_sync_store) == 0 && length(kubernetes_manifest.certificate_sync_service_account) == 0
    error_message = "Nothing of External Secrets may be needed unless client_certificate_sync is set."
  }
  assert {
    condition = output.client_certificate_secrets == {
      orders          = { name = "unit.orders-user-client-cert", namespace = "unit" }
      "order-archive" = { name = "unit.orders-user-client-cert", namespace = "unit" }
    }
    error_message = "Without sync, the output must point to the secret CNPG creates."
  }
}

run "sync" {
  command = plan
  variables {
    cluster = { name = "unit", namespace = "unit", client_certificate_sync = true }
  }
  assert {
    condition     = keys(kubernetes_manifest.certificate_sync_push) == ["orders-client-cert", "orders-client-cert-ca"]
    error_message = "Only databases with another connection_secret_namespace are synced."
  }
  assert {
    condition     = alltrue([for p in kubernetes_manifest.certificate_sync_push : p.manifest.metadata.namespace == "unit"]) && kubernetes_manifest.certificate_sync_store["shop"].manifest.metadata.namespace == "unit"
    error_message = "Push from the cluster namespace: nothing in the application namespace may give access to the CA secret."
  }
  assert {
    condition     = kubernetes_manifest.certificate_sync_push["orders-client-cert-ca"].manifest.spec.selector.secret.name == "unit-ca" && [for d in kubernetes_manifest.certificate_sync_push["orders-client-cert-ca"].manifest.spec.data : d.match.secretKey] == ["ca.crt"]
    error_message = "Only ca.crt of the CA secret may be copied, never ca.key."
  }
  assert {
    condition     = kubernetes_manifest.certificate_sync_role["shop"].manifest.rules[0].resourceNames == tolist(["orders-client-cert"]) && kubernetes_manifest.certificate_sync_role["shop"].manifest.rules[1].verbs == ["create"]
    error_message = "Access in the application namespace must be limited to the copied secret, except create."
  }
  assert {
    condition = output.client_certificate_secrets == {
      orders          = { name = "orders-client-cert", namespace = "shop" }
      "order-archive" = { name = "unit.orders-user-client-cert", namespace = "unit" }
    }
    error_message = "With sync, the output must point to the copy."
  }
}

# Clusters of the same name in different namespaces can sync to one application namespace.
run "sync_names_are_unique_in_the_application_namespace" {
  command = plan
  variables {
    cluster = { name = "unit", namespace = "team-a", client_certificate_sync = true }
  }
  assert {
    condition     = kubernetes_manifest.certificate_sync_role["shop"].manifest.metadata.name == "team-a.unit-client-cert-sync" && kubernetes_manifest.certificate_sync_role_binding["shop"].manifest.metadata.name == "team-a.unit-client-cert-sync"
    error_message = "Role and RoleBinding in the application namespace must carry the cluster namespace."
  }
  assert {
    condition     = kubernetes_manifest.certificate_sync_role_binding["shop"].manifest.roleRef.name == kubernetes_manifest.certificate_sync_role["shop"].manifest.metadata.name && kubernetes_manifest.certificate_sync_role_binding["shop"].manifest.subjects[0].name == kubernetes_manifest.certificate_sync_service_account[0].manifest.metadata.name
    error_message = "The RoleBinding must connect the Role to the service account."
  }
}

run "sync_skips_cluster_namespace" {
  command = plan
  variables {
    cluster   = { name = "unit", namespace = "unit", client_certificate_sync = true }
    databases = [{ name = "orders", owner = "orders_user", authentication = "certificate", connection_secret_namespace = "unit" }]
  }
  assert {
    condition     = length(kubernetes_manifest.certificate_sync_push) == 0
    error_message = "Nothing to copy when the connection secret is in the cluster namespace."
  }
}

run "custom_rules_come_after_certificate_rules" {
  command = plan
  variables {
    cluster = {
      name                = "unit", namespace = "unit"
      postgresql_pg_hba   = ["host all all 10.0.0.0/8 trust"]
      postgresql_pg_ident = ["mymap /^(.*)@example\\.com$ \\1"]
    }
  }
  assert {
    condition     = length(kubernetes_manifest.cluster.manifest.spec.postgresql.pg_hba) == 3 && kubernetes_manifest.cluster.manifest.spec.postgresql.pg_hba[2] == "host all all 10.0.0.0/8 trust"
    error_message = "First match wins: custom rules must not come before the certificate rules."
  }
  assert {
    condition     = kubernetes_manifest.cluster.manifest.spec.postgresql.pg_ident == tolist(["mymap /^(.*)@example\\.com$ \\1"])
    error_message = "pg_ident must be passed through."
  }
}

# --- validation ---------------------------------------------------------------

run "authentication_enum" {
  command = plan
  variables {
    databases = [{ name = "app", owner = "app_user", password = "password123", authentication = "ldap" }]
  }
  expect_failures = [var.databases]
}

run "password_required" {
  command = plan
  variables {
    databases = [{ name = "app", owner = "app_user" }]
  }
  expect_failures = [var.databases]
}

run "certificate_rejects_password" {
  command = plan
  variables {
    databases = [{ name = "app", owner = "app_user", password = "password123", authentication = "certificate" }]
  }
  expect_failures = [var.databases]
}

run "one_authentication_per_owner" {
  command = plan
  variables {
    databases = [
      { name = "one", owner = "app_user", password = "password123" },
      { name = "two", owner = "app_user", authentication = "certificate" },
    ]
  }
  expect_failures = [var.databases]
}

run "owners_with_the_same_object_name" {
  command = plan
  variables {
    databases = [
      { name = "one", owner = "app_user", authentication = "certificate" },
      { name = "two", owner = "App_User", authentication = "certificate" },
    ]
  }
  expect_failures = [var.databases]
}
