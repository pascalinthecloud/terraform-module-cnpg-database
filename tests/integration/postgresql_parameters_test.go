package integration

import (
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
)

// TestPostgreSQLParameters adds extra parameters to a running cluster and removes them
// again. spec.postgresql.parameters is in computed_fields, so this also checks that
// the plan still shows such a change. pg_stat_statements.* makes CNPG load the library
// (a restart) and create the extension; removing it must undo both.
func TestPostgreSQLParameters(t *testing.T) {
	t.Parallel()
	ns := newNamespace(t, "params")
	name := uniqueName("params")
	s := newStack(t)

	vars := func(params map[string]string) map[string]any {
		extra := map[string]any{"instances": 2}
		if params != nil {
			extra["postgresql_parameters"] = params
		}
		return map[string]any{
			"cluster":   baseCluster(name, ns, extra),
			"databases": []any{db("app", "app_user", "password-app", nil)},
		}
	}
	const extensions = "select count(*) from pg_extension where extname = 'pg_stat_statements'"
	inSpec := func(t *testing.T, param string) string {
		t.Helper()
		return get(t, ns, clusterKind, name, "{.spec.postgresql.parameters."+param+"}")
	}

	s.apply(vars(nil))
	waitHealthy(t, ns, name, 2)
	waitDatabaseApplied(t, ns, "app")
	require.Equal(t, "0", mustPsql(t, ns, name, "app", extensions))
	mustPsql(t, ns, name, "app", "create table keep as select 42 as answer")

	with := vars(map[string]string{
		"pg_stat_statements.track": "all", // not the default, so SHOW proves it arrived
		"track_io_timing":          "on",
	})

	t.Run("added", func(t *testing.T) {
		s := s.in(t)
		s.writeVars(with)
		s.requireDrift("added parameters")
		s.apply(with)

		eventuallySQL(t, ns, name, "app", extensions, "1")
		eventuallySQL(t, ns, name, "app", "show pg_stat_statements.track", "all")
		eventuallySQL(t, ns, name, "app", "show track_io_timing", "on")
		waitHealthy(t, ns, name, 2)
		// Statements are recorded, with constants replaced.
		mustPsql(t, ns, name, "app", "select answer from keep where answer = 42")
		assert.Equal(t, "1", mustPsql(t, ns, name, "app",
			"select count(*) from pg_stat_statements where query = 'select answer from keep where answer = $1'"))
		assert.Equal(t, "64MB", mustPsql(t, ns, name, "app", "show shared_buffers"), "the module's own parameters are kept")
	})

	t.Run("removed", func(t *testing.T) {
		s := s.in(t)
		s.writeVars(vars(nil))
		s.requireDrift("removed parameters")
		s.apply(vars(nil))

		assert.Empty(t, inSpec(t, `pg_stat_statements\.track`))
		assert.Empty(t, inSpec(t, "track_io_timing"))
		eventuallySQL(t, ns, name, "app", extensions, "0")
		eventuallySQL(t, ns, name, "app", "show shared_preload_libraries", "")
		eventuallySQL(t, ns, name, "app", "show track_io_timing", "off")
		waitHealthy(t, ns, name, 2)
		assert.Equal(t, "42", mustPsql(t, ns, name, "app", "select answer from keep"))
	})
}
