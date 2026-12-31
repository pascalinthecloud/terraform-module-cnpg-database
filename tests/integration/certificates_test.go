package integration

import (
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
)

func certDB(name, owner string, extra map[string]any) map[string]any {
	d := map[string]any{"name": name, "owner": owner, "authentication": "certificate"}
	for k, v := range extra {
		d[k] = v
	}
	return d
}

// certSource is a secret mounted into the client pod, limited to some of its keys.
type certSource struct {
	secret string
	keys   []string
}

// psqlPod runs a query from a client pod in ns, with the given secrets mounted in
// /certs, the way an application would. It returns the output and whether psql succeeded.
func psqlPod(t *testing.T, ns, image, conninfo string, sources ...certSource) (string, bool) {
	t.Helper()
	pod := uniqueName("cert-client")
	projected := []any{}
	for _, s := range sources {
		items := []any{}
		for _, k := range s.keys {
			items = append(items, map[string]any{"key": k, "path": k})
		}
		projected = append(projected, map[string]any{"secret": map[string]any{"name": s.secret, "items": items}})
	}
	manifest := map[string]any{
		"apiVersion": "v1", "kind": "Pod",
		"metadata": map[string]any{"name": pod, "namespace": ns},
		"spec": map[string]any{
			"restartPolicy": "Never",
			// The files belong to root: libpq accepts a group-readable key only then.
			"securityContext": map[string]any{"runAsUser": 26, "runAsGroup": 26, "fsGroup": 26},
			"containers": []any{map[string]any{
				"name": "psql", "image": image,
				"command":      []any{"psql", conninfo, "-XtAc", "select 'user=' || current_user"},
				"env":          []any{map[string]any{"name": "PGCONNECT_TIMEOUT", "value": "10"}},
				"volumeMounts": []any{map[string]any{"name": "certs", "mountPath": "/certs"}},
			}},
			"volumes": []any{map[string]any{"name": "certs", "projected": map[string]any{"defaultMode": 0o440, "sources": projected}}},
		},
	}
	b, err := json.Marshal(manifest)
	require.NoError(t, err)
	f := filepath.Join(t.TempDir(), "pod.json")
	require.NoError(t, os.WriteFile(f, b, 0o600))
	mustKubectl(t, "apply", "-f", f)
	defer func() { _, _ = kubectl("-n", ns, "delete", "pod", pod, "--wait=false") }()
	eventually(t, 3*time.Minute, "pod "+pod+" finished", func() (bool, string) {
		phase := get(t, ns, "pod", pod, "{.status.phase}")
		return phase == "Succeeded" || phase == "Failed", "phase=" + phase
	})
	return mustKubectl(t, "-n", ns, "logs", pod), get(t, ns, "pod", pod, "{.status.phase}") == "Succeeded"
}

const certFiles = "&sslcert=/certs/tls.crt&sslkey=/certs/tls.key&sslrootcert=/certs/ca.crt"

func waitSecret(t *testing.T, ns, name string, keys ...string) {
	t.Helper()
	eventually(t, 5*time.Minute, fmt.Sprintf("secret %s/%s with %v", ns, name, keys), func() (bool, string) {
		data := get(t, ns, "secret", name, "{.data}")
		for _, k := range keys {
			if !strings.Contains(data, `"`+k+`"`) {
				return false, "missing " + k
			}
		}
		return true, ""
	})
}

func secretKeys(t *testing.T, ns, name string) []string {
	t.Helper()
	return strings.Fields(mustKubectl(t, "-n", ns, "get", "secret", name, "-o", "go-template={{range $k, $v := .data}}{{$k}} {{end}}"))
}

func (s *stack) requireNoPrivateKeyInState() {
	s.t.Helper()
	b, err := os.ReadFile(filepath.Join(s.dir, "terraform.tfstate"))
	require.NoError(s.t, err)
	assert.NotContains(s.t, string(b), "PRIVATE KEY")
	assert.NotContains(s.t, string(b), "LS0tLS1CRUdJTi", "base64 of a PEM block")
}

// TestClientCertificates: owners that log in with a certificate, from the cluster
// namespace and, through the synced copy, from the namespace of an application.
func TestClientCertificates(t *testing.T) {
	t.Parallel()
	ns := newNamespace(t, "cert")
	appsNs := newNamespace(t, "cert-apps")
	name := uniqueName("cert")
	s := newStack(t)

	vars := map[string]any{
		"cluster": baseCluster(name, ns, map[string]any{
			"client_certificate_sync": true,
			// Would let both owners in without a certificate if it came first.
			"postgresql_pg_hba": []any{"host all shop_user,Local_User all trust"},
		}),
		"labels": map[string]string{"app": "integration"},
		"databases": []any{
			certDB("shop", "shop_user", map[string]any{"connection_secret_namespace": appsNs}),
			certDB("local", "Local_User", nil),
			db("legacy", "legacy_user", "password-legacy", nil),
		},
	}
	s.apply(vars)
	waitHealthy(t, ns, name, 1)
	for _, d := range []string{"shop", "local", "legacy"} {
		waitDatabaseApplied(t, ns, d)
	}

	shopCert, localCert, ca := name+".shop-user-client-cert", name+".local-user-client-cert", name+"-ca"
	waitSecret(t, ns, shopCert, "tls.crt", "tls.key")
	waitSecret(t, ns, localCert, "tls.crt", "tls.key")
	waitSecret(t, appsNs, "shop-client-cert", "tls.crt", "tls.key", "ca.crt")
	eventuallySQL(t, ns, name, "postgres", "select count(*) from pg_hba_file_rules where auth_method = 'cert' and user_name && array['shop_user','Local_User']", "2")

	image := get(t, ns, clusterKind, name, "{.status.image}")
	pair := []string{"tls.crt", "tls.key"}
	caOnly := certSource{ca, []string{"ca.crt"}}
	localURI := secretValue(t, ns, "local-db-connection", "uri")

	t.Run("login from the application namespace with the synced secret", func(t *testing.T) {
		uri := secretValue(t, appsNs, "shop-db-connection", "uri")
		out, ok := psqlPod(t, appsNs, image, uri+certFiles, certSource{"shop-client-cert", []string{"tls.crt", "tls.key", "ca.crt"}})
		assert.True(t, ok, out)
		assert.Contains(t, out, "user=shop_user")
	})

	t.Run("login from the cluster namespace", func(t *testing.T) {
		out, ok := psqlPod(t, ns, image, localURI+certFiles, certSource{localCert, pair}, caOnly)
		assert.True(t, ok, out)
		assert.Contains(t, out, "user=Local_User")
	})

	t.Run("no login without a certificate", func(t *testing.T) {
		out, ok := psqlPod(t, ns, image, localURI+"&sslrootcert=/certs/ca.crt", caOnly)
		assert.False(t, ok, out)
		assert.Contains(t, out, "requires a valid client certificate")
	})

	t.Run("no login with the certificate of another owner", func(t *testing.T) {
		out, ok := psqlPod(t, ns, image, localURI+certFiles, certSource{shopCert, pair}, caOnly)
		assert.False(t, ok, out)
		assert.Contains(t, out, "certificate authentication failed")
	})

	t.Run("no login without TLS", func(t *testing.T) {
		out, ok := psqlPod(t, ns, image, strings.Replace(localURI, "verify-full", "disable", 1), caOnly)
		assert.False(t, ok, out)
		assert.Contains(t, out, "pg_hba.conf rejects connection")
	})

	t.Run("password owners are not affected", func(t *testing.T) {
		eventuallyLogin(t, ns, name, "legacy_user", "password-legacy", "legacy")
		assert.Error(t, psqlLogin(t, ns, name, "legacy_user", "wrong-password", "legacy"))
	})

	t.Run("no private key leaves the cluster namespace or enters the state", func(t *testing.T) {
		s.in(t).requireNoPrivateKeyInState()
		assert.ElementsMatch(t, []string{"tls.crt", "tls.key", "ca.crt"}, secretKeys(t, appsNs, "shop-client-cert"))
		assert.NotContains(t, secretValue(t, appsNs, "shop-client-cert", "ca.crt"), "PRIVATE KEY")
		sa := "system:serviceaccount:" + ns + ":" + name + "-client-cert-sync"
		for _, secret := range [][2]string{{ns, ca}, {ns, shopCert}, {appsNs, "shop-db-connection"}} {
			out, _ := kubectl("auth", "can-i", "get", "secret/"+secret[1], "-n", secret[0], "--as", sa)
			assert.True(t, strings.HasPrefix(out, "no"), "%s must not read %v: %s", sa, secret, out)
		}
	})

	t.Run("a new certificate reaches the application namespace", func(t *testing.T) {
		before := secretValue(t, appsNs, "shop-client-cert", "tls.crt")
		mustKubectl(t, "-n", ns, "delete", "secret", shopCert)
		waitSecret(t, ns, shopCert, "tls.crt", "tls.key")
		after := secretValue(t, ns, shopCert, "tls.crt")
		require.NotEqual(t, before, after)
		// Without waiting for the hourly refresh, as documented.
		mustKubectl(t, "-n", ns, "annotate", "pushsecret", "shop-client-cert", "force-sync="+uniqueName("x"), "--overwrite")
		eventually(t, 3*time.Minute, "renewed certificate copied", func() (bool, string) {
			return secretValue(t, appsNs, "shop-client-cert", "tls.crt") == after, "still the old one"
		})
		assert.Equal(t, secretValue(t, ns, shopCert, "tls.key"), secretValue(t, appsNs, "shop-client-cert", "tls.key"))
		s.in(t).requireNoChanges()
	})

	// The documented way to revoke certificates: CNPG has no revocation lists.
	t.Run("a new CA revokes the old certificates", func(t *testing.T) {
		dir := t.TempDir()
		args := []string{"-n", ns, "create", "secret", "generic", "old-cert"}
		for _, k := range pair {
			f := filepath.Join(dir, k)
			require.NoError(t, os.WriteFile(f, []byte(secretValue(t, ns, localCert, k)+"\n"), 0o600))
			args = append(args, "--from-file="+f)
		}
		mustKubectl(t, args...)
		out, ok := psqlPod(t, ns, image, localURI+certFiles, certSource{"old-cert", pair}, caOnly)
		require.True(t, ok, out)
		oldCA, oldCert := secretValue(t, ns, ca, "ca.crt"), secretValue(t, ns, localCert, "tls.crt")

		mustKubectl(t, "-n", ns, "delete", "secret", ca)
		waitSecret(t, ns, ca, "ca.crt", "ca.key")
		require.NotEqual(t, oldCA, secretValue(t, ns, ca, "ca.crt"))
		eventually(t, 5*time.Minute, "certificate signed by the new CA", func() (bool, string) {
			return secretValue(t, ns, localCert, "tls.crt") != oldCert, "still the old one"
		})
		eventually(t, 5*time.Minute, "login with the new certificate", func() (bool, string) {
			out, ok := psqlPod(t, ns, image, localURI+certFiles, certSource{localCert, pair}, caOnly)
			return ok, out
		})
		out, ok = psqlPod(t, ns, image, localURI+certFiles, certSource{"old-cert", pair}, caOnly)
		assert.False(t, ok, "the old certificate must be refused: "+out)
		waitHealthy(t, ns, name, 1)
		s.in(t).requireNoChanges()
	})

	t.Run("turning the sync off deletes the copy", func(t *testing.T) {
		vars["cluster"].(map[string]any)["client_certificate_sync"] = false
		s.in(t).apply(vars)
		assert.False(t, exists(t, appsNs, "secret", "shop-client-cert"))
		assert.True(t, exists(t, ns, "secret", shopCert), "the original stays")
	})
}

// TestSwitchAuthentication moves an owner from a password to a certificate and back.
func TestSwitchAuthentication(t *testing.T) {
	t.Parallel()
	ns := newNamespace(t, "certsw")
	name := uniqueName("certsw")
	s := newStack(t)
	vars := map[string]any{
		"cluster":   baseCluster(name, ns, nil),
		"databases": []any{db("app", "app_user", "password-app", nil)},
	}
	s.apply(vars)
	waitHealthy(t, ns, name, 1)
	waitDatabaseApplied(t, ns, "app")
	eventuallyLogin(t, ns, name, "app_user", "password-app", "app")
	mustPsql(t, ns, name, "app", "create table keep as select 42 as answer; alter table keep owner to app_user")
	pod := get(t, ns, "pod", primaryPod(t, ns, name), "{.metadata.uid}")
	hasPassword := "select rolpassword is not null from pg_authid where rolname = 'app_user'"

	vars["databases"] = []any{certDB("app", "app_user", nil)}
	s.apply(vars)
	cert := name + ".app-user-client-cert"
	waitSecret(t, ns, cert, "tls.crt", "tls.key")
	eventuallySQL(t, ns, name, "postgres", hasPassword, "f")
	eventuallySQL(t, ns, name, "postgres", "select count(*) from pg_hba_file_rules where auth_method = 'cert' and 'app_user' = any(user_name)", "1")
	assert.Error(t, psqlLogin(t, ns, name, "app_user", "password-app", "app"), "the password must stop working")
	out, ok := psqlPod(t, ns, get(t, ns, clusterKind, name, "{.status.image}"),
		secretValue(t, ns, "app-db-connection", "uri")+certFiles,
		certSource{cert, []string{"tls.crt", "tls.key"}}, certSource{name + "-ca", []string{"ca.crt"}})
	assert.True(t, ok, out)
	assert.NotContains(t, secretKeys(t, ns, "app-db-connection"), "password")
	assert.False(t, exists(t, ns, "secret", "app-user-password"))
	s.requireNoPrivateKeyInState()

	vars["databases"] = []any{db("app", "app_user", "password-new", nil)}
	s.apply(vars)
	eventuallyLogin(t, ns, name, "app_user", "password-new", "app")
	eventually(t, 2*time.Minute, "certificate secret deleted", func() (bool, string) {
		return !exists(t, ns, "secret", cert), "still there"
	})
	assert.Equal(t, "42 app_user", mustPsql(t, ns, name, "app", "select answer || ' ' || (select tableowner from pg_tables where tablename = 'keep') from keep"))
	assert.Equal(t, pod, get(t, ns, "pod", primaryPod(t, ns, name), "{.metadata.uid}"), "switching must not restart the instance")
}
