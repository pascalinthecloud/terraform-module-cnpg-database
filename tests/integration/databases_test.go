package integration

import (
	"fmt"
	"testing"

	"github.com/stretchr/testify/assert"
)

// TestDatabasesAndSecrets: several databases on one cluster, a shared owner, a
// custom PostgreSQL name, a connection secret in another namespace and one without.
// Applications must be able to log in with the credentials the module hands out.
// A password with every character that has a meaning in a URI.
const oddPassword = "p@ss:w/rd #1+%?&="

func TestDatabasesAndSecrets(t *testing.T) {
	t.Parallel()
	ns := newNamespace(t, "dbs")
	appsNs := newNamespace(t, "dbs-apps")
	name := uniqueName("dbs")
	s := newStack(t)

	vars := map[string]any{
		"cluster": baseCluster(name, ns, nil),
		"labels":  map[string]string{"app": "integration", "suite": "databases"},
		"databases": []any{
			db("app-one", "app_one_user", oddPassword, nil),
			db("app-two", "shared_user", "password-two", map[string]any{"pg_database_name": "custom_two"}),
			db("app-three", "shared_user", "password-two", map[string]any{"connection_secret_namespace": appsNs}),
			db("app-four", "app_four_user", "password-four", map[string]any{"create_connection_secret": false}),
		},
	}
	s.apply(vars)
	waitHealthy(t, ns, name, 1)

	for _, d := range []string{"app-one", "app-two", "app-three", "app-four"} {
		waitDatabaseApplied(t, ns, d)
	}

	t.Run("databases exist with their owners", func(t *testing.T) {
		got := mustPsql(t, ns, name, "postgres",
			"select string_agg(datname || ':' || pg_get_userbyid(datdba), ',' order by datname) from pg_database where datname in ('app_one','custom_two','app_three','app_four')")
		assert.Equal(t, "app_four:app_four_user,app_one:app_one_user,app_three:shared_user,custom_two:shared_user", got)
	})

	t.Run("one managed role per owner", func(t *testing.T) {
		got := mustPsql(t, ns, name, "postgres",
			"select string_agg(rolname, ',' order by rolname) from pg_roles where rolname in ('app_one_user','shared_user','app_four_user')")
		assert.Equal(t, "app_four_user,app_one_user,shared_user", got)
	})

	t.Run("owners can log in with their passwords", func(t *testing.T) {
		eventuallyLogin(t, ns, name, "app_one_user", oddPassword, "app_one")
		eventuallyLogin(t, ns, name, "shared_user", "password-two", "custom_two")
		eventuallyLogin(t, ns, name, "shared_user", "password-two", "app_three")
		eventuallyLogin(t, ns, name, "app_four_user", "password-four", "app_four")
		assert.Error(t, psqlLogin(t, ns, name, "app_one_user", "wrong-password", "app_one"))
	})

	t.Run("connection secrets", func(t *testing.T) {
		host := fmt.Sprintf("%s-rw.%s.svc.cluster.local", name, ns)
		assert.Equal(t, host, secretValue(t, ns, "app-one-db-connection", "host"))
		assert.Equal(t, "app_one", secretValue(t, ns, "app-one-db-connection", "database"))
		assert.Equal(t, fmt.Sprintf("postgresql://shared_user:password-two@%s:5432/custom_two", host),
			secretValue(t, ns, "app-two-db-connection", "uri"))

		assert.True(t, exists(t, appsNs, "secret", "app-three-db-connection"), "secret in connection_secret_namespace")
		assert.False(t, exists(t, ns, "secret", "app-three-db-connection"), "secret only in connection_secret_namespace")
		assert.False(t, exists(t, ns, "secret", "app-four-db-connection"), "create_connection_secret = false")
	})

	t.Run("connection URI works from a client pod", func(t *testing.T) {
		// Through the -rw service, the way an application connects.
		uri := secretValue(t, ns, "app-two-db-connection", "uri")
		out := runPod(t, ns, get(t, ns, clusterKind, name, "{.status.image}"),
			"psql", uri, "-XtAc", "select current_database() || ':' || current_user")
		assert.Contains(t, out, "custom_two:shared_user")

		// The percent-encoded password in the URI must still log in.
		uri = secretValue(t, ns, "app-one-db-connection", "uri")
		out = runPod(t, ns, get(t, ns, clusterKind, name, "{.status.image}"),
			"psql", uri, "-XtAc", "select current_user")
		assert.Contains(t, out, "app_one_user")
	})

	t.Run("labels on the module's objects", func(t *testing.T) {
		assert.Equal(t, "integration", get(t, ns, clusterKind, name, "{.metadata.labels.app}"))
		assert.Equal(t, "databases", get(t, ns, "databases.postgresql.cnpg.io", "app-one", "{.metadata.labels.suite}"))
		assert.Equal(t, "true", get(t, ns, "secret", "app-one-user-password", `{.metadata.labels.cnpg\.io/reload}`))
	})

	t.Run("default PostgreSQL parameters reach the server", func(t *testing.T) {
		assert.Equal(t, "10GB", mustPsql(t, ns, name, "postgres", "show max_slot_wal_keep_size"))
		assert.Equal(t, "2621kB", mustPsql(t, ns, name, "postgres", "show work_mem"))
		assert.Equal(t, "100", mustPsql(t, ns, name, "postgres", "show max_connections"))
	})
}

// TestEmptyDatabaseList: a cluster without managed databases, to which databases
// are added later.
func TestEmptyDatabaseList(t *testing.T) {
	t.Parallel()
	ns := newNamespace(t, "empty")
	name := uniqueName("empty")
	s := newStack(t)

	s.apply(map[string]any{"cluster": baseCluster(name, ns, nil)})
	waitHealthy(t, ns, name, 1)
	assert.Contains(t, []string{"", "[]"}, get(t, ns, clusterKind, name, "{.spec.managed.roles}"), "no managed roles")

	s.apply(map[string]any{
		"cluster":   baseCluster(name, ns, nil),
		"databases": []any{db("late", "late_user", "password-late", nil)},
	})
	waitDatabaseApplied(t, ns, "late")
	eventuallyLogin(t, ns, name, "late_user", "password-late", "late")
}
