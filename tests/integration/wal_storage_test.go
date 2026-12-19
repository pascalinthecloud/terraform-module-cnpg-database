package integration

import (
	"strings"
	"testing"
	"time"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
)

// requireWALVolume checks that every instance has a WAL volume and really writes to it.
func requireWALVolume(t *testing.T, ns, cluster string, instances int) {
	t.Helper()
	pods := strings.Fields(mustKubectl(t, "-n", ns, "get", "pods", "-l", "cnpg.io/cluster="+cluster+",cnpg.io/podRole=instance",
		"-o", "jsonpath={.items[*].metadata.name}"))
	require.Len(t, pods, instances)
	for _, p := range pods {
		assert.Equal(t, "Bound", get(t, ns, "pvc", p+"-wal", "{.status.phase}"), p)
		assert.Equal(t, "3Gi", get(t, ns, "pvc", p+"-wal", "{.spec.resources.requests.storage}"), p)
		assert.Equal(t, "standard", get(t, ns, "pvc", p+"-wal", "{.spec.storageClassName}"), p)
		assert.Equal(t, p+"-wal", get(t, ns, "pod", p, `{.spec.volumes[?(@.name=="pg-wal")].persistentVolumeClaim.claimName}`), p)
		target := mustKubectl(t, "-n", ns, "exec", p, "-c", "postgres", "--", "readlink", "-f", "/var/lib/postgresql/data/pgdata/pg_wal")
		assert.Equal(t, "/var/lib/postgresql/wal/pg_wal", target, "%s: pg_wal must be on the WAL volume", p)
	}
}

// TestWALStorageAtCreation creates a two-instance cluster with a WAL volume.
func TestWALStorageAtCreation(t *testing.T) {
	t.Parallel()
	ns := newNamespace(t, "walnew")
	name := uniqueName("walnew")
	s := newStack(t)

	s.apply(map[string]any{
		"cluster": baseCluster(name, ns, map[string]any{
			"instances":   2,
			"wal_storage": map[string]any{"size": "3Gi", "storage_class": "standard"},
		}),
		"databases": []any{db("app", "app_user", "password-app", nil)},
	})
	waitHealthy(t, ns, name, 2)
	requireWALVolume(t, ns, name, 2)
	eventuallyLogin(t, ns, name, "app_user", "password-app", "app")
}

// TestWALStorageAddedLater adds a WAL volume to a running cluster: the data must
// survive. Removing it again must be refused, and must not replace the cluster.
func TestWALStorageAddedLater(t *testing.T) {
	t.Parallel()
	ns := newNamespace(t, "waladd")
	name := uniqueName("waladd")
	s := newStack(t)

	vars := func(extra map[string]any) map[string]any {
		cluster := map[string]any{"instances": 2}
		for k, v := range extra {
			cluster[k] = v
		}
		return map[string]any{
			"cluster":   baseCluster(name, ns, cluster),
			"databases": []any{db("app", "app_user", "password-app", nil)},
		}
	}
	withWAL := map[string]any{"wal_storage": map[string]any{"size": "3Gi"}}

	s.apply(vars(nil))
	waitHealthy(t, ns, name, 2)
	waitDatabaseApplied(t, ns, "app")
	mustPsql(t, ns, name, "app", "create table t as select generate_series(1, 100000) as i")
	uid := get(t, ns, clusterKind, name, "{.metadata.uid}")

	s.apply(vars(withWAL))
	for _, i := range []string{"1", "2"} {
		pod := name + "-" + i
		eventually(t, 10*time.Minute, pod+" recreated with a WAL volume", func() (bool, string) {
			if !exists(t, ns, "pod", pod) {
				return false, "pod is gone"
			}
			claim, err := kubectl("-n", ns, "get", "pod", pod, "-o", `jsonpath={.spec.volumes[?(@.name=="pg-wal")].persistentVolumeClaim.claimName}`)
			if err != nil {
				return false, err.Error()
			}
			return claim == pod+"-wal", "claim=" + claim
		})
	}
	waitHealthy(t, ns, name, 2)

	requireSurvived := func(t *testing.T) {
		t.Helper()
		assert.Equal(t, uid, get(t, ns, clusterKind, name, "{.metadata.uid}"), "the cluster must not be replaced")
		requireWALVolume(t, ns, name, 2)
		eventuallySQL(t, ns, name, "app", "select count(*) from t", "100000")
		eventuallySQL(t, ns, name, "postgres", "select count(*) from pg_stat_replication where state = 'streaming'", "1")
	}
	t.Run("added to a running cluster", func(t *testing.T) {
		requireSurvived(t)
		s.in(t).requireNoChanges()
	})

	t.Run("removal is refused", func(t *testing.T) {
		err := s.in(t).applyE(vars(nil))
		require.Error(t, err)
		assert.Contains(t, err.Error(), "walStorage cannot be disabled once configured")
		requireSurvived(t)
	})

	t.Run("setting it again recovers", func(t *testing.T) {
		s.in(t).apply(vars(withWAL))
		requireSurvived(t)
	})
}
