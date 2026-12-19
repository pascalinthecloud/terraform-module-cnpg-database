package integration

import (
	"testing"

	"github.com/stretchr/testify/assert"
)

// TestImageUpgrade pins an older PostgreSQL minor, then changes image_name to a newer
// one: CNPG must roll the instances and keep the data. The cluster also covers
// settings that only apply at creation (bootstrap database and owner) and the
// "switched off" values of the pod monitor and the anti-affinity.
func TestImageUpgrade(t *testing.T) {
	t.Parallel()
	ns := newNamespace(t, "img")
	name := uniqueName("img")
	s := newStack(t)

	vars := func(minor string) map[string]any {
		return map[string]any{"cluster": baseCluster(name, ns, map[string]any{
			"instances":          2,
			"image_name":         "ghcr.io/cloudnative-pg/postgresql:" + minor + "-system-trixie",
			"bootstrap_database": "boot",
			"bootstrap_owner":    "boot_owner",
			"enable_pod_monitor": false,
			"affinity":           map[string]any{"enable_pod_anti_affinity": false},
		})}
	}
	const version = "select split_part(current_setting('server_version'), ' ', 1)"

	s.apply(vars("18.6"))
	waitHealthy(t, ns, name, 2)
	assert.Equal(t, "18.6", mustPsql(t, ns, name, "postgres", version))
	assert.Equal(t, "boot_owner", mustPsql(t, ns, name, "postgres", "select pg_get_userbyid(datdba) from pg_database where datname = 'boot'"))
	assert.Equal(t, "false", get(t, ns, clusterKind, name, "{.spec.affinity.enablePodAntiAffinity}"))
	assert.False(t, exists(t, ns, "podmonitors.monitoring.coreos.com", name))
	mustPsql(t, ns, name, "boot", "create table keep as select 42 as answer")

	s.apply(vars("18.7"))
	eventuallySQL(t, ns, name, "postgres", version, "18.7")
	waitHealthy(t, ns, name, 2)
	eventuallySQL(t, ns, name, "postgres", "select count(*) from pg_stat_replication where state = 'streaming'", "1")
	assert.Equal(t, "42", mustPsql(t, ns, name, "boot", "select answer from keep"))
}
