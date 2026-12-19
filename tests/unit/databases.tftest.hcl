# Database objects, password and connection secrets, and the outputs derived from them.

mock_provider "kubernetes" {}

variables {
  cluster = { name = "unit", namespace = "unit" }
  databases = [
    { name = "my-app", owner = "my_app_user", password = "password123" },
    { name = "custom", owner = "custom_user", password = "password456", pg_database_name = "custom_prod", database_reclaim_policy = "delete" },
    { name = "elsewhere", owner = "other_user", password = "password789", connection_secret_namespace = "apps" },
    { name = "nosecret", owner = "nosecret_user", password = "password000", create_connection_secret = false },
  ]
}

run "database_objects" {
  command = plan

  assert {
    condition     = kubernetes_manifest.database["my-app"].manifest.spec.name == "my_app"
    error_message = "Hyphens in the object name must become underscores in the PostgreSQL name."
  }
  assert {
    condition     = kubernetes_manifest.database["custom"].manifest.spec.name == "custom_prod"
    error_message = "pg_database_name must override the PostgreSQL name."
  }
  assert {
    condition     = kubernetes_manifest.database["my-app"].manifest.spec.databaseReclaimPolicy == "retain" && kubernetes_manifest.database["custom"].manifest.spec.databaseReclaimPolicy == "delete"
    error_message = "Reclaim policy: default retain, override delete."
  }
  assert {
    condition     = kubernetes_manifest.database["my-app"].manifest.spec.cluster.name == "unit" && kubernetes_manifest.database["my-app"].manifest.metadata.namespace == "unit"
    error_message = "Database must reference the cluster in its namespace."
  }
  assert {
    condition     = !contains(keys(kubernetes_manifest.database["my-app"].manifest.spec), "extensions")
    error_message = "spec.extensions must be omitted without extensions."
  }
}

run "password_secrets" {
  command = plan

  assert {
    condition     = kubernetes_secret_v1.database_password["my-app"].metadata[0].name == "my-app-user-password"
    error_message = "Password secret name changed."
  }
  assert {
    condition     = kubernetes_secret_v1.database_password["my-app"].type == "kubernetes.io/basic-auth"
    error_message = "Password secret must be basic-auth (required by CNPG managed roles)."
  }
  assert {
    condition     = kubernetes_secret_v1.database_password["my-app"].metadata[0].labels["cnpg.io/reload"] == "true"
    error_message = "Password secret must carry cnpg.io/reload so CNPG picks up password changes."
  }
  assert {
    condition     = nonsensitive(kubernetes_secret_v1.database_password["custom"].data.username) == "custom_user"
    error_message = "Password secret username must be the owner."
  }
}

run "connection_secrets" {
  command = plan

  assert {
    condition     = toset(keys(kubernetes_secret_v1.connection)) == toset(["my-app", "custom", "elsewhere"])
    error_message = "create_connection_secret = false must skip the connection secret."
  }
  assert {
    condition     = kubernetes_secret_v1.connection["elsewhere"].metadata[0].namespace == "apps" && kubernetes_secret_v1.connection["my-app"].metadata[0].namespace == "unit"
    error_message = "connection_secret_namespace must place the secret; default is the cluster namespace."
  }
  assert {
    condition     = nonsensitive(kubernetes_secret_v1.connection["custom"].data.uri) == "postgresql://custom_user:password456@unit-rw.unit.svc.cluster.local:5432/custom_prod"
    error_message = "Connection URI wrong."
  }
  assert {
    condition     = nonsensitive(kubernetes_secret_v1.connection["my-app"].data.host) == "unit-rw.unit.svc.cluster.local" && nonsensitive(kubernetes_secret_v1.connection["my-app"].data.database) == "my_app"
    error_message = "Connection host/database wrong."
  }
}

run "outputs" {
  command = plan

  assert {
    condition     = nonsensitive(output.database_names) == ["my_app", "custom_prod", "elsewhere", "nosecret"]
    error_message = "database_names output wrong."
  }
  assert {
    condition     = output.connection_host == "unit-rw.unit.svc.cluster.local" && output.connection_port == "5432"
    error_message = "connection_host/port output wrong."
  }
  assert {
    condition     = output.backup_object_store_name == null && output.recovery_enabled == false && output.recovery_source_server_name == null
    error_message = "Backup/recovery outputs must be empty by default."
  }
}

run "extensions" {
  command = plan
  variables {
    databases = [{
      name = "app", owner = "app_user", password = "password123"
      extensions = [
        { name = "pg_trgm" },
        { name = "hstore", ensure = "absent" },
        { name = "postgis", version = "3.5.0", schema = "gis" },
      ]
    }]
  }
  assert {
    condition = kubernetes_manifest.database["app"].manifest.spec.extensions == [
      { name = "pg_trgm", ensure = "present" },
      { name = "hstore", ensure = "absent" },
      { name = "postgis", ensure = "present", version = "3.5.0", schema = "gis" },
    ]
    error_message = "Extensions must default ensure to present and leave unset version/schema out."
  }
}

run "uri_encodes_special_password" {
  command = plan
  variables {
    databases = [{ name = "app", owner = "app_user", password = "p@ss:w/rd #1+%?" }]
  }
  assert {
    condition     = nonsensitive(kubernetes_secret_v1.connection["app"].data.uri) == "postgresql://app_user:p%40ss%3Aw%2Frd%20%231%2B%25%3F@unit-rw.unit.svc.cluster.local:5432/app"
    error_message = "The password must be percent-encoded in the URI (space as %20, not +)."
  }
  assert {
    condition     = nonsensitive(kubernetes_secret_v1.connection["app"].data.password) == "p@ss:w/rd #1+%?"
    error_message = "The password key must stay raw."
  }
  assert {
    condition     = nonsensitive(output.connection_uris[0]) == nonsensitive(kubernetes_secret_v1.connection["app"].data.uri)
    error_message = "connection_uris output must match the secret."
  }
}

run "uri_plain_password_unchanged" {
  command = plan
  variables {
    databases = [{ name = "app", owner = "app_user", password = "Plain-Pass_1.2~x" }]
  }
  assert {
    condition     = nonsensitive(kubernetes_secret_v1.connection["app"].data.uri) == "postgresql://app_user:Plain-Pass_1.2~x@unit-rw.unit.svc.cluster.local:5432/app"
    error_message = "Unreserved characters must not be encoded, so existing URIs do not change."
  }
}
