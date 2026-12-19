package integration

import (
	"testing"

	"github.com/stretchr/testify/assert"
)

// TestDrift changes the module's objects with kubectl, like someone would in an
// incident: the next plan must show it and an apply must restore the configuration.
func TestDrift(t *testing.T) {
	t.Parallel()
	ns := newNamespace(t, "drift")
	name := uniqueName("drift")
	s := newStack(t)
	vars := map[string]any{
		"cluster":   baseCluster(name, ns, map[string]any{"switchover_delay": 60}),
		"databases": []any{db("app", "app_user", "password-app", nil)},
	}
	s.apply(vars)
	waitHealthy(t, ns, name, 1)
	waitDatabaseApplied(t, ns, "app")

	t.Run("cluster setting", func(t *testing.T) {
		mustKubectl(t, "-n", ns, "patch", clusterKind, name, "--type=merge", "-p", `{"spec":{"switchoverDelay":90}}`)
		s.requireDrift("switchoverDelay")
		s.apply(vars)
		assert.Equal(t, "60", get(t, ns, clusterKind, name, "{.spec.switchoverDelay}"))
	})

	t.Run("PostgreSQL parameter", func(t *testing.T) {
		mustKubectl(t, "-n", ns, "patch", clusterKind, name, "--type=merge", "-p", `{"spec":{"postgresql":{"parameters":{"work_mem":"16MB"}}}}`)
		s.requireDrift("work_mem")
		s.apply(vars)
		eventuallySQL(t, ns, name, "postgres", "show work_mem", "2621kB")
	})

	t.Run("edited and deleted secrets", func(t *testing.T) {
		mustKubectl(t, "-n", ns, "patch", "secret", "app-user-password", "--type=merge", "-p", `{"stringData":{"password":"changed-by-hand"}}`)
		mustKubectl(t, "-n", ns, "delete", "secret", "app-db-connection")
		s.requireDrift("secrets")
		s.apply(vars)
		assert.Equal(t, "password-app", secretValue(t, ns, "app-user-password", "password"))
		assert.True(t, exists(t, ns, "secret", "app-db-connection"))
		eventuallyLogin(t, ns, name, "app_user", "password-app", "app")
	})

	t.Run("deleted Database object", func(t *testing.T) {
		mustPsql(t, ns, name, "app", "create table keep as select 42 as answer")
		mustKubectl(t, "-n", ns, "delete", "databases.postgresql.cnpg.io", "app")
		s.requireDrift("Database object")
		s.apply(vars)
		waitDatabaseApplied(t, ns, "app")
		assert.Equal(t, "42", mustPsql(t, ns, name, "app", "select answer from keep"), "reclaim policy retain keeps the data")
	})
}
