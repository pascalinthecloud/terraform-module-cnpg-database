# Copy client certificates to the namespaces of the applications, with the External
# Secrets Operator (cluster.client_certificate_sync).
#
# CNPG writes a certificate to the cluster namespace only. Terraform must not copy it:
# the private key would end up in the state, and the copy would be outdated after each
# renewal.
#
# The secrets are pushed from the cluster namespace, not pulled from the application's.
# Pulling needs credentials there that can read the CA secret, and RBAC cannot limit
# those to ca.crt: with ca.key, the application could sign a certificate for any role.
#
# All plain kubernetes_manifest: the typed service account resource of old provider
# versions waits for a token secret that Kubernetes no longer creates.

# The identity External Secrets uses to write to the application namespaces.
resource "kubernetes_manifest" "certificate_sync_service_account" {
  count = length(local.certificate_sync_databases) > 0 ? 1 : 0

  manifest = {
    apiVersion = "v1"
    kind       = "ServiceAccount"
    metadata = merge({
      name      = local.certificate_sync_name
      namespace = var.cluster.namespace
    }, local.manifest_labels)
    automountServiceAccountToken = false
  }
}

resource "kubernetes_manifest" "certificate_sync_role" {
  for_each = local.certificate_sync_namespaces

  manifest = {
    apiVersion = "rbac.authorization.k8s.io/v1"
    kind       = "Role"
    metadata = merge({
      name      = local.certificate_sync_remote_name
      namespace = each.value
    }, local.manifest_labels)
    rules = [
      {
        apiGroups     = [""]
        resources     = ["secrets"]
        resourceNames = sort([for db in local.certificate_sync_databases : "${db.name}-client-cert" if db.connection_secret_namespace == each.value])
        verbs         = ["get", "update", "patch", "delete"]
      },
      {
        # RBAC cannot restrict create by name.
        apiGroups = [""]
        resources = ["secrets"]
        verbs     = ["create"]
      },
    ]
  }
}

resource "kubernetes_manifest" "certificate_sync_role_binding" {
  for_each   = local.certificate_sync_namespaces
  depends_on = [kubernetes_manifest.certificate_sync_role, kubernetes_manifest.certificate_sync_service_account]

  manifest = {
    apiVersion = "rbac.authorization.k8s.io/v1"
    kind       = "RoleBinding"
    metadata = merge({
      name      = local.certificate_sync_remote_name
      namespace = each.value
    }, local.manifest_labels)
    roleRef = {
      apiGroup = "rbac.authorization.k8s.io"
      kind     = "Role"
      name     = local.certificate_sync_remote_name
    }
    subjects = [{
      kind      = "ServiceAccount"
      name      = local.certificate_sync_name
      namespace = var.cluster.namespace
    }]
  }
}

# One store per application namespace: a SecretStore writes to a single namespace.
resource "kubernetes_manifest" "certificate_sync_store" {
  for_each   = local.certificate_sync_namespaces
  depends_on = [kubernetes_manifest.certificate_sync_role_binding]

  manifest = {
    apiVersion = "external-secrets.io/v1"
    kind       = "SecretStore"
    metadata = merge({
      name      = "${local.certificate_sync_name}-${each.value}"
      namespace = var.cluster.namespace
    }, local.manifest_labels)
    spec = {
      provider = {
        kubernetes = {
          remoteNamespace = each.value
          server = {
            caProvider = {
              type = "ConfigMap"
              name = "kube-root-ca.crt"
              key  = "ca.crt"
            }
          }
          auth = {
            serviceAccount = {
              name = local.certificate_sync_name
            }
          }
        }
      }
    }
  }
}

# Two pushes into one target secret, because a PushSecret reads a single source: the
# certificate, and only ca.crt of the server CA (for sslmode=verify-full).
resource "kubernetes_manifest" "certificate_sync_push" {
  for_each = merge([
    for name, db in local.certificate_sync_databases : {
      "${name}-client-cert" = {
        namespace = db.connection_secret_namespace
        target    = "${name}-client-cert"
        source    = "${local.certificate_roles[db.owner]}-client-cert"
        keys      = ["tls.crt", "tls.key"]
      }
      "${name}-client-cert-ca" = {
        namespace = db.connection_secret_namespace
        target    = "${name}-client-cert"
        source    = "${var.cluster.name}-ca"
        keys      = ["ca.crt"]
      }
    }
  ]...)
  # Destroyed before the store and its permissions: External Secrets needs them to
  # delete the copy.
  depends_on = [kubernetes_manifest.certificate_sync_store, kubernetes_manifest.database_role]

  manifest = {
    apiVersion = "external-secrets.io/v1alpha1"
    kind       = "PushSecret"
    metadata = merge({
      name      = each.key
      namespace = var.cluster.namespace
    }, local.manifest_labels)
    spec = {
      deletionPolicy  = "Delete"
      updatePolicy    = "Replace"
      refreshInterval = "1h0m0s"
      secretStoreRefs = [{
        kind = "SecretStore"
        name = "${local.certificate_sync_name}-${each.value.namespace}"
      }]
      selector = {
        secret = {
          name = each.value.source
        }
      }
      # Not kubernetes.io/tls like the source: External Secrets writes key by key, and
      # the API server rejects a TLS secret that has only one of its two keys.
      # var.labels are not set on the copy: the provider can apply neither
      # template.metadata nor data[].metadata of this CRD.
      template = {
        type = "Opaque"
      }
      data = [for key in each.value.keys : {
        match = {
          secretKey = key
          remoteRef = {
            remoteKey = each.value.target
            property  = key
          }
        }
      }]
    }
  }
}
