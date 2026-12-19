package integration

import (
	"strings"
	"testing"
	"time"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
)

// TestBackupMethods walks the supported backup path of an existing cluster:
// in-tree barmanObjectStore, then the documented one-step migration to the Barman
// Cloud Plugin, then backups disabled. WAL archiving and a base backup must work in
// each mode, and every switch must apply on the existing Cluster.
func TestBackupMethods(t *testing.T) {
	t.Parallel()
	ns := newNamespace(t, "bkp")
	name := uniqueName("bkp")
	s := newStack(t)

	base := map[string]any{
		// Two instances, so target = prefer-standby really backs up from the standby.
		"cluster":   baseCluster(name, ns, map[string]any{"instances": 2}),
		"databases": []any{db("app", "app_user", "password-app", nil)},
	}
	with := func(backup map[string]any) map[string]any {
		v := map[string]any{"backup": backup}
		for k, x := range base {
			v[k] = x
		}
		return v
	}

	// --- 1. in-tree barmanObjectStore, immediate scheduled backup -------------
	s.apply(with(s3Backup("barmanObjectStore", map[string]any{"immediate": true, "retention_policy": "7d"})))
	waitHealthy(t, ns, name, 2)

	t.Run("in-tree archiving and scheduled backup", func(t *testing.T) {
		switchWAL(t, ns, name)
		eventually(t, 10*time.Minute, "immediate scheduled backup", func() (bool, string) {
			list, _ := kubectl("-n", ns, "get", "backups.postgresql.cnpg.io", "-l", "cnpg.io/scheduled-backup="+name+"-scheduled",
				"-o", "jsonpath={.items[*].status.phase}")
			return list == "completed", "phases=" + list
		})
		assert.Equal(t, "barmanObjectStore", get(t, ns, "scheduledbackups.postgresql.cnpg.io", name+"-scheduled", "{.spec.method}"))
		// On demand, now that the standby is ready: the immediate backup above may have
		// started before it existed and then falls back to the primary.
		requireFromStandby(t, ns, name, backup(t, ns, name, "barmanObjectStore"))
		// "0 0 0 * * *" (leading seconds) is daily at midnight.
		next := get(t, ns, "scheduledbackups.postgresql.cnpg.io", name+"-scheduled", "{.status.nextScheduleTime}")
		assert.Contains(t, next, "T00:00:00Z")
		assert.True(t, exists(t, ns, "role.rbac.authorization.k8s.io", name+"-backup-secret-reader"))
	})

	// --- 2. migrate to the plugin --------------------------------------------
	s.apply(with(s3Backup("plugin", map[string]any{"immediate": true, "retention_policy": "7d"})))

	t.Run("plugin archiving and on-demand backup", func(t *testing.T) {
		assert.True(t, exists(t, ns, "objectstores.barmancloud.cnpg.io", name+"-backup"))
		assert.Equal(t, "", get(t, ns, clusterKind, name, "{.spec.backup.barmanObjectStore}"))
		assert.Equal(t, "barman-cloud.cloudnative-pg.io", get(t, ns, clusterKind, name, "{.spec.plugins[0].name}"))
		// The plugin injects a sidecar: wait for the rollout before using it.
		eventually(t, 10*time.Minute, "plugin sidecar on the primary", func() (bool, string) {
			c := get(t, ns, "pod", primaryPod(t, ns, name), "{.spec.initContainers[*].name} {.spec.containers[*].name}")
			return strings.Contains(c, "plugin-barman-cloud"), "containers=" + c
		})
		waitHealthy(t, ns, name, 2)
		switchWAL(t, ns, name)
		requireFromStandby(t, ns, name, backup(t, ns, name, "plugin"))
		assert.Equal(t, "plugin", get(t, ns, "scheduledbackups.postgresql.cnpg.io", name+"-scheduled", "{.spec.method}"))
	})

	// --- 3. backups disabled --------------------------------------------------
	s.apply(base)

	t.Run("backup configuration removed", func(t *testing.T) {
		assert.Equal(t, "", get(t, ns, clusterKind, name, "{.spec.backup}"))
		assert.Equal(t, "", get(t, ns, clusterKind, name, "{.spec.plugins}"))
		assert.False(t, exists(t, ns, "objectstores.barmancloud.cnpg.io", name+"-backup"))
		assert.False(t, exists(t, ns, "scheduledbackups.postgresql.cnpg.io", name+"-scheduled"))
		assert.False(t, exists(t, ns, "secret", name+"-backup-credentials"))
		waitHealthy(t, ns, name, 2)
		eventuallyLogin(t, ns, name, "app_user", "password-app", "app")
	})

	// --- 4. and straight back on with the plugin -----------------------------
	// A fresh serverName folder is not needed: the plugin continues the archive.
	s.apply(with(s3Backup("plugin", map[string]any{"create_scheduled_backup": false, "wal_compression": "none", "data_compression": "none"})))
	waitHealthy(t, ns, name, 2)
	t.Run("re-enabled without a ScheduledBackup", func(t *testing.T) {
		assert.False(t, exists(t, ns, "scheduledbackups.postgresql.cnpg.io", name+"-scheduled"))
		switchWAL(t, ns, name)
		backup(t, ns, name, "plugin") // uncompressed
	})
}

// requireFromStandby checks that a completed Backup ran on a standby, which is
// what target = prefer-standby (the module's default) asks for.
func requireFromStandby(t *testing.T, ns, cluster, backupName string) {
	t.Helper()
	pod := get(t, ns, "backups.postgresql.cnpg.io", backupName, "{.status.instanceID.podName}")
	require.NotEmpty(t, pod, "backup %s reports no instance", backupName)
	require.NotEqual(t, primaryPod(t, ns, cluster), pod, "backup %s ran on the primary", backupName)
}
