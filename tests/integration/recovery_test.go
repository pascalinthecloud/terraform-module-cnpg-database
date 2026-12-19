package integration

import (
	"testing"
	"time"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
)

// TestRecovery backs up a source cluster with the plugin and restores it twice:
// to the end of the WAL archive (in another namespace, with the module creating
// the credentials secret) and to a point in time (next to the source, reusing its
// backup credentials secret).
func TestRecovery(t *testing.T) {
	t.Parallel()
	srcNs := newNamespace(t, "rec-src")
	restoreNs := newNamespace(t, "rec-dst")
	src := uniqueName("src")

	// --- source cluster with data, a base backup and archived WAL -------------
	source := newStack(t)
	source.apply(map[string]any{
		"cluster":   baseCluster(src, srcNs, nil),
		"databases": []any{db("app", "app_user", "password-app", nil)},
		"backup":    s3Backup("plugin", map[string]any{"create_scheduled_backup": false}),
	})
	waitHealthy(t, srcNs, src, 1)
	waitDatabaseApplied(t, srcNs, "app")
	eventually(t, 10*time.Minute, "plugin sidecar on the source primary", func() (bool, string) {
		ok := get(t, srcNs, clusterKind, src, `{.status.conditions[?(@.type=="ContinuousArchiving")].status}`)
		return ok == "True", "ContinuousArchiving=" + ok
	})

	mustPsql(t, srcNs, src, "app", "create table marks (label text primary key, at timestamptz default clock_timestamp())")
	mustPsql(t, srcNs, src, "app", "insert into marks (label) values ('before-backup')")
	backup(t, srcNs, src, "plugin")
	mustPsql(t, srcNs, src, "app", "insert into marks (label) values ('after-backup')")
	switchWAL(t, srcNs, src)

	// The point in time to restore to: after 'after-backup', before 'after-target'.
	time.Sleep(2 * time.Second)
	target := mustPsql(t, srcNs, src, "postgres", "select to_char(now() at time zone 'utc', 'YYYY-MM-DD HH24:MI:SS.US') || '+00'")
	time.Sleep(2 * time.Second)
	mustPsql(t, srcNs, src, "app", "insert into marks (label) values ('after-target')")
	switchWAL(t, srcNs, src)

	t.Run("full restore", func(t *testing.T) {
		t.Parallel()
		dst := uniqueName("full")
		s := newStack(t)
		s.apply(map[string]any{
			"cluster": baseCluster(dst, restoreNs, nil),
			"recovery": map[string]any{
				"enabled":              true,
				"source_server_name":   src,
				"s3_bucket_name":       s3Bucket,
				"s3_endpoint_url":      s3Endpoint,
				"s3_access_key_id":     s3AccessKey,
				"s3_secret_access_key": s3SecretKey,
			},
			// The restored cluster archives into its own folder of the same bucket.
			"backup": s3Backup("plugin", map[string]any{"create_scheduled_backup": false}),
		})
		waitHealthy(t, restoreNs, dst, 1)

		assert.Equal(t, "after-backup,after-target,before-backup",
			mustPsql(t, restoreNs, dst, "app", "select string_agg(label, ',' order by label) from marks"))
		assert.True(t, exists(t, restoreNs, "secret", dst+"-recovery-credentials"))
		// Roles and passwords come with the data.
		eventuallyLogin(t, restoreNs, dst, "app_user", "password-app", "app")
		// The restored cluster archives on its own.
		switchWAL(t, restoreNs, dst)
	})

	t.Run("point in time restore", func(t *testing.T) {
		t.Parallel()
		dst := uniqueName("pitr")
		s := newStack(t)
		s.apply(map[string]any{
			"cluster": baseCluster(dst, srcNs, nil),
			"recovery": map[string]any{
				"enabled":            true,
				"source_server_name": src,
				"s3_bucket_name":     s3Bucket,
				"s3_endpoint_url":    s3Endpoint,
				"credentials_secret": src + "-backup-credentials",
				"target_time":        target,
				"target_exclusive":   false,
			},
		})
		waitHealthy(t, srcNs, dst, 1)

		assert.Equal(t, "after-backup,before-backup",
			mustPsql(t, srcNs, dst, "app", "select string_agg(label, ',' order by label) from marks"),
			"restore to %s must stop before 'after-target'", target)
		assert.False(t, exists(t, srcNs, "secret", dst+"-recovery-credentials"), "credentials_secret must be reused")
		require.Equal(t, "", get(t, srcNs, clusterKind, dst, "{.spec.bootstrap.initdb}"))
	})
}
