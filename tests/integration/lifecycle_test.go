package integration

import (
	"fmt"
	"strings"
	"testing"
	"time"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
)

// TestLifecycleChanges takes one cluster through the day-2 changes a user makes:
// parameters (reload and restart), databases and extensions added and removed,
// a password rotation, an owner change, a shared owner losing its first database,
// metadata, scaling out and in. Every step must apply cleanly on the existing
// objects and leave an empty plan.
func TestLifecycleChanges(t *testing.T) {
	t.Parallel()
	ns := newNamespace(t, "life")
	name := uniqueName("life")
	s := newStack(t)

	cluster := func(extra map[string]any) map[string]any { return baseCluster(name, ns, extra) }

	// --- 1. initial ----------------------------------------------------------
	s.apply(map[string]any{
		"cluster":   cluster(nil),
		"databases": []any{db("main", "main_user", "password-v1", nil)},
	})
	waitHealthy(t, ns, name, 1)
	waitDatabaseApplied(t, ns, "main")
	eventuallyLogin(t, ns, name, "main_user", "password-v1", "main")

	// --- 2. parameters, new databases, extensions, metadata -------------------
	step2 := func() map[string]any {
		return map[string]any{
			"cluster": cluster(map[string]any{
				"postgresql_work_mem":               "8MB", // reload
				"postgresql_max_connections":        "120", // restart
				"postgresql_max_slot_wal_keep_size": "2GB", // reload
				"inherited_labels":                  map[string]string{"team": "data"},
				"inherited_annotations":             map[string]string{"example.com/owner": "data-team"},
			}),
			"labels": map[string]string{"stage": "two"},
			"databases": []any{
				db("main", "main_user", "password-v1", nil),
				db("ext", "ext_user", "password-ext", map[string]any{
					"database_reclaim_policy": "delete",
					"extensions": []any{
						map[string]any{"name": "pg_trgm"},
						map[string]any{"name": "hstore"},
					},
				}),
				db("kept", "kept_user", "password-kept", map[string]any{"database_reclaim_policy": "retain"}),
				// One owner, two databases: the role takes its password from sh-a.
				db("sh-a", "sh_user", "password-sh", nil),
				db("sh-b", "sh_user", "password-sh", nil),
			},
		}
	}
	s.apply(step2())

	t.Run("parameters applied", func(t *testing.T) {
		eventuallySQL(t, ns, name, "postgres", "show work_mem", "8MB")
		eventuallySQL(t, ns, name, "postgres", "show max_slot_wal_keep_size", "2GB")
		eventuallySQL(t, ns, name, "postgres", "show max_connections", "120") // after the restart
		waitHealthy(t, ns, name, 1)
	})

	t.Run("databases and extensions created", func(t *testing.T) {
		waitDatabaseApplied(t, ns, "ext")
		waitDatabaseApplied(t, ns, "kept")
		eventuallySQL(t, ns, name, "ext", "select string_agg(extname, ',' order by extname) from pg_extension where extname in ('pg_trgm','hstore')", "hstore,pg_trgm")
		eventuallyLogin(t, ns, name, "ext_user", "password-ext", "ext")
		waitDatabaseApplied(t, ns, "sh-b")
		eventuallyLogin(t, ns, name, "sh_user", "password-sh", "sh_b")
		assert.Equal(t, "sh-a-user-password",
			get(t, ns, clusterKind, name, `{.spec.managed.roles[?(@.name=="sh_user")].passwordSecret.name}`))
	})

	t.Run("inherited metadata on pods", func(t *testing.T) {
		eventually(t, 5*time.Minute, "inherited label on the primary pod", func() (bool, string) {
			v := get(t, ns, "pod", primaryPod(t, ns, name), "{.metadata.labels.team}")
			return v == "data", "team=" + v
		})
		assert.Equal(t, "data-team", get(t, ns, "pod", primaryPod(t, ns, name), `{.metadata.annotations.example\.com/owner}`))
		assert.Equal(t, "two", get(t, ns, clusterKind, name, "{.metadata.labels.stage}"))
	})

	// --- 3. password rotation, extension dropped, owner changed ---------------
	step3 := step2()
	step3["databases"] = []any{
		db("main", "main_user", "password-v2", nil),
		db("ext", "ext_user", "password-ext", map[string]any{
			"database_reclaim_policy": "delete",
			"extensions": []any{
				map[string]any{"name": "pg_trgm"},
				map[string]any{"name": "hstore", "ensure": "absent"},
			},
		}),
		db("kept", "kept_owner_new", "password-kept", map[string]any{"database_reclaim_policy": "retain"}),
		db("sh-a", "sh_user", "password-sh", nil),
		db("sh-b", "sh_user", "password-sh", nil),
	}
	s.apply(step3)

	t.Run("password rotated", func(t *testing.T) {
		eventuallyLogin(t, ns, name, "main_user", "password-v2", "main")
		assert.Error(t, psqlLogin(t, ns, name, "main_user", "password-v1", "main"), "old password must stop working")
		assert.Equal(t, "password-v2", secretValue(t, ns, "main-db-connection", "password"))
	})

	t.Run("extension dropped", func(t *testing.T) {
		eventuallySQL(t, ns, name, "ext", "select string_agg(extname, ',' order by extname) from pg_extension where extname in ('pg_trgm','hstore')", "pg_trgm")
	})

	t.Run("owner changed", func(t *testing.T) {
		eventuallySQL(t, ns, name, "postgres", "select pg_get_userbyid(datdba) from pg_database where datname = 'kept'", "kept_owner_new")
		eventuallyLogin(t, ns, name, "kept_owner_new", "password-kept", "kept")
		assert.Equal(t, "kept_owner_new", secretValue(t, ns, "kept-db-connection", "username"))
		// A role that drops out of the managed list is left alone by CNPG, not
		// dropped: the old owner keeps existing.
		assert.Equal(t, "1", mustPsql(t, ns, name, "postgres", "select count(*) from pg_roles where rolname = 'kept_user'"))
	})

	// --- 4. databases removed: reclaim policy delete vs retain ----------------
	step4 := step3
	step4["databases"] = []any{
		db("main", "main_user", "password-v2", nil),
		db("sh-b", "sh_user", "password-sh", nil), // sh-a, the role's password source, removed
	}
	s.apply(step4)

	t.Run("reclaim policies", func(t *testing.T) {
		eventuallySQL(t, ns, name, "postgres", "select count(*) from pg_database where datname = 'ext'", "0")
		assert.Equal(t, "1", mustPsql(t, ns, name, "postgres", "select count(*) from pg_database where datname = 'kept'"),
			"database_reclaim_policy = retain must keep the PostgreSQL database")
		assert.False(t, exists(t, ns, "secret", "ext-db-connection"))
		assert.False(t, exists(t, ns, "databases.postgresql.cnpg.io", "kept"))
	})

	t.Run("shared owner keeps working without its first database", func(t *testing.T) {
		assert.Equal(t, "sh-b-user-password",
			get(t, ns, clusterKind, name, `{.spec.managed.roles[?(@.name=="sh_user")].passwordSecret.name}`))
		assert.False(t, exists(t, ns, "secret", "sh-a-user-password"))
		time.Sleep(10 * time.Second) // let the operator reconcile the role with the new secret
		eventuallyLogin(t, ns, name, "sh_user", "password-sh", "sh_b")
		assert.Equal(t, "1", mustPsql(t, ns, name, "postgres", "select count(*) from pg_database where datname = 'sh_a'"),
			"sh-a has the default reclaim policy retain")
	})

	// --- 5. scale out ---------------------------------------------------------
	step5 := step4
	step5["cluster"] = cluster(map[string]any{
		"instances":                         2,
		"postgresql_work_mem":               "8MB",
		"postgresql_max_connections":        "120",
		"postgresql_max_slot_wal_keep_size": "2GB",
		"inherited_labels":                  map[string]string{"team": "data"},
		"inherited_annotations":             map[string]string{"example.com/owner": "data-team"},
	})
	s.apply(step5)

	t.Run("scaled out with streaming replica", func(t *testing.T) {
		waitHealthy(t, ns, name, 2)
		eventuallySQL(t, ns, name, "postgres", "select count(*) from pg_stat_replication where state = 'streaming'", "1")
		require.Equal(t, "2", get(t, ns, clusterKind, name, "{.status.instances}"))
	})

	// --- 6. back to defaults: every optional key is removed again -------------
	dbs := []any{db("main", "main_user", "password-v2", nil), db("sh-b", "sh_user", "password-sh", nil)}
	s.apply(map[string]any{
		"cluster":   cluster(map[string]any{"instances": 2}),
		"databases": dbs,
	})

	t.Run("defaults restored", func(t *testing.T) {
		eventuallySQL(t, ns, name, "postgres", "show work_mem", "2621kB")
		eventuallySQL(t, ns, name, "postgres", "show max_connections", "100")
		waitHealthy(t, ns, name, 2)
		assert.Equal(t, "", get(t, ns, clusterKind, name, "{.spec.inheritedMetadata}"))
	})

	// --- 7. scale in ----------------------------------------------------------
	s.apply(map[string]any{
		"cluster":   cluster(nil),
		"databases": dbs,
	})

	t.Run("scaled in", func(t *testing.T) {
		waitHealthy(t, ns, name, 1)
		eventually(t, 5*time.Minute, "one instance pod left", func() (bool, string) {
			pods := mustKubectl(t, "-n", ns, "get", "pods", "-l", "cnpg.io/cluster="+name+",cnpg.io/podRole=instance", "-o", "name")
			n := len(strings.Fields(pods))
			return n == 1, fmt.Sprintf("%d instance pods", n)
		})
		eventuallyLogin(t, ns, name, "main_user", "password-v2", "main")
	})
}
