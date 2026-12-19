package integration

import (
	"fmt"
	"strings"
	"testing"
	"time"

	"github.com/stretchr/testify/require"
)

// s3Admin runs an admin command of the test object store.
func s3Admin(t *testing.T, args ...string) {
	t.Helper()
	mustKubectl(t, append([]string{"-n", "s3", "exec", "deploy/s3", "-c", "versitygw", "--", "versitygw", "admin",
		"--access", s3AccessKey, "--secret", s3SecretKey, "--endpoint-url", "http://localhost:9000"}, args...)...)
}

// TestS3CredentialRotation replaces the S3 keys of a running cluster and revokes the
// old ones: archiving and backups must continue, in-tree and with the plugin.
func TestS3CredentialRotation(t *testing.T) {
	t.Parallel()
	ns := newNamespace(t, "rot")
	name := uniqueName("rot")
	s := newStack(t)

	newKey := func() string {
		key := uniqueName("key")
		s3Admin(t, "create-user", "--access", key, "--secret", key+"-secret", "--role", "admin")
		return key
	}
	apply := func(t *testing.T, method, key string) {
		s.in(t).apply(map[string]any{
			"cluster": baseCluster(name, ns, nil),
			"backup": s3Backup(method, map[string]any{
				"s3_access_key_id": key, "s3_secret_access_key": key + "-secret", "create_scheduled_backup": false,
			}),
		})
	}

	key := newKey()
	for _, method := range []string{"barmanObjectStore", "plugin"} {
		t.Run(method, func(t *testing.T) {
			apply(t, method, key)
			waitHealthy(t, ns, name, 1)
			if method == "plugin" {
				waitPluginSidecar(t, ns, name)
			}
			switchWAL(t, ns, name)

			old := key
			key = newKey()
			apply(t, method, key)
			s3Admin(t, "delete-user", "--access", old)

			switchWAL(t, ns, name)
			backup(t, ns, name, method)
		})
	}
}

// TestRetentionPolicy takes real backups, backdates them in the object store, and
// checks that a 1 day window deletes exactly the one that is no longer needed: the
// newest backup older than the window must stay, it covers the window's start.
func TestRetentionPolicy(t *testing.T) {
	t.Parallel()
	ns := newNamespace(t, "ret")
	name := uniqueName("ret")
	s := newStack(t)
	apply := func(method string) {
		s.apply(map[string]any{
			"cluster": baseCluster(name, ns, nil),
			"backup":  s3Backup(method, map[string]any{"retention_policy": "1d", "create_scheduled_backup": false}),
		})
		waitHealthy(t, ns, name, 1)
	}
	take := func(method string) string {
		return get(t, ns, "backups.postgresql.cnpg.io", backup(t, ns, name, method), "{.status.backupId}")
	}
	requireCatalog := func(want ...string) {
		t.Helper()
		eventually(t, 8*time.Minute, fmt.Sprintf("catalog = %v", want), func() (bool, string) {
			got := s3Python(t, ns, name, "print(' '.join(sorted(p['Prefix'].split('/')[2] for p in "+
				"s3.list_objects_v2(Bucket=bucket, Prefix=server + '/base/', Delimiter='/').get('CommonPrefixes', []))))")
			return got == strings.Join(want, " "), got
		})
	}

	// In-tree: enforced after each backup.
	apply("barmanObjectStore")
	b1, b2 := take("barmanObjectStore"), take("barmanObjectStore")
	backdate(t, ns, name, b1, 5)
	backdate(t, ns, name, b2, 3)
	requireCatalog(b1, b2)
	b3 := take("barmanObjectStore")
	requireCatalog(b2, b3)

	// Plugin: enforced periodically (30 minutes) and when the sidecar starts.
	apply("plugin")
	waitPluginSidecar(t, ns, name)
	b4 := take("plugin")
	backdate(t, ns, name, b3, 2)
	requireCatalog(b2, b3, b4)
	mustKubectl(t, "-n", ns, "delete", "pod", primaryPod(t, ns, name))
	waitHealthy(t, ns, name, 1)
	requireCatalog(b3, b4)
}

// backdate moves a base backup into the past by editing its backup.info.
func backdate(t *testing.T, ns, cluster, backupID string, days int) {
	t.Helper()
	require.NotEmpty(t, backupID)
	out := s3Python(t, ns, cluster, fmt.Sprintf(`
import re, datetime
key = server + '/base/%s/backup.info'
info = s3.get_object(Bucket=bucket, Key=key)['Body'].read().decode()
def back(m):
    return m.group(1) + (datetime.date.fromisoformat(m.group(2)) - datetime.timedelta(days=%d)).isoformat()
info, n = re.subn(r'(?m)^((?:begin|end)_time=)(\d{4}-\d\d-\d\d)', back, info)
s3.put_object(Bucket=bucket, Key=key, Body=info.encode())
print(n)`, backupID, days))
	require.Equal(t, "2", out, "begin_time and end_time must be rewritten")
}

// s3Python runs Python with boto3 (part of the operand image) on the primary, with
// s3, bucket and server (the cluster's folder) defined.
func s3Python(t *testing.T, ns, cluster, script string) string {
	t.Helper()
	pre := fmt.Sprintf("import boto3\ns3 = boto3.client('s3', endpoint_url=%q, aws_access_key_id=%q, aws_secret_access_key=%q, region_name='us-east-1')\nbucket, server = %q, %q\n",
		s3Endpoint, s3AccessKey, s3SecretKey, s3Bucket, cluster)
	return mustKubectl(t, "-n", ns, "exec", primaryPod(t, ns, cluster), "-c", "postgres", "--", "python3", "-c", pre+script)
}
