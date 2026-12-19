package integration

import (
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
)

// TestDrift changes the module's objects with kubectl, like someone would in an
// incident: the next plan must show it, and it must be possible to get back to the configuration.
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

	patch := func(t *testing.T, p string) {
		t.Helper()
		mustKubectl(t, "-n", ns, "patch", clusterKind, name, "--type=merge", "-p", p)
	}

	// The apply refuses to overwrite a field someone else now owns (server-side
	// apply). Undoing the manual change resolves it. Documented in the README.
	t.Run("cluster setting", func(t *testing.T) {
		s := s.in(t)
		patch(t, `{"spec":{"switchoverDelay":90}}`)
		s.requireDrift("switchoverDelay")
		require.ErrorContains(t, s.applyE(vars), "field manager conflict")
		patch(t, `{"spec":{"switchoverDelay":60}}`)
		s.apply(vars)
	})

	// Known limitation, documented in the README: spec.postgresql.parameters is in
	// computed_fields (CNPG adds its defaults there), which hides manual edits too.
	// If this starts failing, the drift has become visible: update the README.
	t.Run("PostgreSQL parameter is not detected", func(t *testing.T) {
		patch(t, `{"spec":{"postgresql":{"parameters":{"work_mem":"16MB"}}}}`)
		s.in(t).requireNoChanges()
		patch(t, `{"spec":{"postgresql":{"parameters":{"work_mem":"2621kB"}}}}`)
	})

	t.Run("edited and deleted secrets", func(t *testing.T) {
		s := s.in(t)
		mustKubectl(t, "-n", ns, "patch", "secret", "app-user-password", "--type=merge", "-p", `{"stringData":{"password":"changed-by-hand"}}`)
		mustKubectl(t, "-n", ns, "delete", "secret", "app-db-connection")
		s.requireDrift("secrets")
		s.apply(vars)
		assert.Equal(t, "password-app", secretValue(t, ns, "app-user-password", "password"))
		assert.True(t, exists(t, ns, "secret", "app-db-connection"))
		eventuallyLogin(t, ns, name, "app_user", "password-app", "app")
	})

	t.Run("deleted Database object", func(t *testing.T) {
		s := s.in(t)
		mustPsql(t, ns, name, "app", "create table keep as select 42 as answer")
		mustKubectl(t, "-n", ns, "delete", "databases.postgresql.cnpg.io", "app")
		s.requireDrift("Database object")
		s.apply(vars)
		waitDatabaseApplied(t, ns, "app")
		assert.Equal(t, "42", mustPsql(t, ns, name, "app", "select answer from keep"), "reclaim policy retain keeps the data")
	})
}
