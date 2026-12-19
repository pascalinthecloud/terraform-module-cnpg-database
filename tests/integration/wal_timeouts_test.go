package integration

import (
	"strings"
	"testing"
	"time"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
)

// TestWALTimeouts sets and unsets the replication timeouts on a running two-instance
// cluster. Both must reach the primary and the standby by reload, without restarting
// PostgreSQL, and unsetting them must bring back CNPG's 5s.
func TestWALTimeouts(t *testing.T) {
	t.Parallel()
	ns := newNamespace(t, "waltmo")
	name := uniqueName("waltmo")
	s := newStack(t)

	vars := func(extra map[string]any) map[string]any {
		cluster := map[string]any{"instances": 2}
		for k, v := range extra {
			cluster[k] = v
		}
		return map[string]any{"cluster": baseCluster(name, ns, cluster), "databases": []any{}}
	}
	// query runs SQL on one given instance, not only on the primary.
	query := func(t *testing.T, pod, sql string) (string, error) {
		t.Helper()
		return kubectl("-n", ns, "exec", pod, "-c", "postgres", "--",
			"psql", "-U", "postgres", "-XtAq", "-v", "ON_ERROR_STOP=1", "-c", sql)
	}

	s.apply(vars(nil))
	waitHealthy(t, ns, name, 2)

	pods := strings.Fields(mustKubectl(t, "-n", ns, "get", "pods", "-l", "cnpg.io/cluster="+name+",cnpg.io/podRole=instance",
		"-o", "jsonpath={.items[*].metadata.name}"))
	require.Len(t, pods, 2)
	started := map[string]string{}
	for _, p := range pods {
		out, err := query(t, p, "select pg_postmaster_start_time()")
		require.NoError(t, err)
		started[p] = out
	}

	requireTimeouts := func(t *testing.T, sender, receiver string) {
		t.Helper()
		want := sender + "|" + receiver
		for _, p := range pods {
			eventually(t, 3*time.Minute, "WAL timeouts "+want+" on "+p, func() (bool, string) {
				out, err := query(t, p, "select current_setting('wal_sender_timeout'), current_setting('wal_receiver_timeout')")
				if err != nil {
					return false, err.Error()
				}
				return out == want, out
			})
		}
		waitHealthy(t, ns, name, 2)
		for _, p := range pods {
			out, err := query(t, p, "select pg_postmaster_start_time()")
			require.NoError(t, err)
			assert.Equal(t, started[p], out, "%s: PostgreSQL was restarted, a reload must be enough", p)
		}
		eventuallySQL(t, ns, name, "postgres", "select count(*) from pg_stat_replication where state = 'streaming'", "1")
	}

	t.Run("unset keeps the CNPG default", func(t *testing.T) { requireTimeouts(t, "5s", "5s") })

	s.apply(vars(map[string]any{
		"postgresql_wal_sender_timeout":   "30s",
		"postgresql_wal_receiver_timeout": "45s",
	}))
	t.Run("set on both instances by reload", func(t *testing.T) { requireTimeouts(t, "30s", "45s") })

	s.apply(vars(nil))
	t.Run("unset again", func(t *testing.T) { requireTimeouts(t, "5s", "5s") })
}
