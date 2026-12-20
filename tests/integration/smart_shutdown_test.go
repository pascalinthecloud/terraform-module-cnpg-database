package integration

import (
	"testing"
	"time"

	"github.com/stretchr/testify/assert"
)

// TestSmartShutdownTimeout changes the timeout on a running cluster that has the old
// CNPG default of 180 s in its spec. 0 must reach the spec instead of counting as
// unset, and neither setting nor removing the timeout may restart the instance.
func TestSmartShutdownTimeout(t *testing.T) {
	t.Parallel()
	ns := newNamespace(t, "smartsd")
	name := uniqueName("smartsd")
	s := newStack(t)

	vars := func(extra map[string]any) map[string]any {
		return map[string]any{"cluster": baseCluster(name, ns, extra), "databases": []any{}}
	}
	timeout := func() string { return get(t, ns, clusterKind, name, "{.spec.smartShutdownTimeout}") }

	s.apply(vars(map[string]any{"smart_shutdown_timeout": 180}))
	waitHealthy(t, ns, name, 1)
	assert.Equal(t, "180", timeout())

	pod := primaryPod(t, ns, name)
	uid := get(t, ns, "pod", pod, "{.metadata.uid}")
	started := mustPsql(t, ns, name, "postgres", "select pg_postmaster_start_time()")
	requireNotRestarted := func(t *testing.T) {
		t.Helper()
		time.Sleep(15 * time.Second) // give the operator time to start a rollout, if it wants one
		waitHealthy(t, ns, name, 1)
		assert.Equal(t, uid, get(t, ns, "pod", pod, "{.metadata.uid}"), "the pod was recreated")
		assert.Equal(t, started, mustPsql(t, ns, name, "postgres", "select pg_postmaster_start_time()"), "PostgreSQL was restarted")
	}

	s.apply(vars(map[string]any{"smart_shutdown_timeout": 0}))
	t.Run("zero is set without a restart", func(t *testing.T) {
		assert.Equal(t, "0", timeout())
		requireNotRestarted(t)
	})

	s.apply(vars(map[string]any{"smart_shutdown_timeout": 45}))
	assert.Equal(t, "45", timeout())

	s.apply(vars(nil))
	t.Run("removed again without a restart", func(t *testing.T) {
		// The operator fills in its own default: 0 since 1.31, 180 before.
		assert.Contains(t, []string{"0", "180"}, timeout())
		requireNotRestarted(t)
	})
}
